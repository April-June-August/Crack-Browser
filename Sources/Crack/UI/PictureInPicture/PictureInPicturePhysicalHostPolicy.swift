import Foundation
import CoreGraphics
import QuartzCore

/// The PiP host layer's visual layout, kept separate from the logical
/// contentFrame used by gesture geometry and persisted WindowPosition.
/// Coordinates are unflipped AppKit points. No Chromium top-left/Retina pixel
/// conversion belongs here. This layer does not own a window, monitor or timer.
enum PictureInPicturePhysicalHostPolicy {
    struct Matrix4x4: Equatable {
        /// Exact CATransform3D field order, with no anchor/center translations
        /// precomposed: m11,m12,m13,m14,m21,...,m44. Native column-vector adapters
        /// must preserve that semantic transform rather than transpose twice.
        let elements: [Double]

        init?(_ elements: [Double]) {
            guard elements.count == 16, elements.allSatisfy(\.isFinite) else { return nil }
            self.elements = elements
        }

        init?(_ transform: CATransform3D) {
            self.init([transform.m11, transform.m12, transform.m13, transform.m14,
                transform.m21, transform.m22, transform.m23, transform.m24,
                transform.m31, transform.m32, transform.m33, transform.m34,
                transform.m41, transform.m42, transform.m43, transform.m44].map(Double.init))
        }

        var caTransform: CATransform3D {
            CATransform3D(m11: elements[0], m12: elements[1], m13: elements[2], m14: elements[3],
                m21: elements[4], m22: elements[5], m23: elements[6], m24: elements[7],
                m31: elements[8], m32: elements[9], m33: elements[10], m34: elements[11],
                m41: elements[12], m42: elements[13], m43: elements[14], m44: elements[15])
        }

        /// Matrix maps the local z=0 video plane to homogeneous x/y/w. Taking a
        /// 4x4 inverse with output z=0 would invert the wrong plane after tilt.
        /// This 3x3 is row-major for conventional column-vector 2D arithmetic.
        var planeHomography: [Double] {
            [elements[0], elements[4], elements[12],
             elements[1], elements[5], elements[13],
             elements[3], elements[7], elements[15]]
        }

        var planeDeterminant: Double {
            let h = planeHomography
            return h[0] * (h[4] * h[8] - h[5] * h[7])
                - h[1] * (h[3] * h[8] - h[5] * h[6])
                + h[2] * (h[3] * h[7] - h[4] * h[6])
        }

        /// Project a point relative to the layer's center. No viewport or screen
        /// origin is included in this matrix. A perspective horizon returns nil.
        func projectPlanePoint(_ point: CGPoint) -> CGPoint? {
            guard finite(point) else { return nil }
            let x = Double(point.x), y = Double(point.y)
            let w = x * elements[3] + y * elements[7] + elements[15]
            guard w.isFinite, w != 0 else { return nil }
            let output = CGPoint(x: (x * elements[0] + y * elements[4] + elements[12]) / w,
                y: (x * elements[1] + y * elements[5] + elements[13]) / w)
            return finite(output) ? output : nil
        }

        /// Exact inverse of the projected z=0 plane, using two linear equations.
        /// This mathematical adapter does not invent a front-face/opacity/hit
        /// acceptance rule; the caller still applies its actual control bounds.
        func unprojectPlanePoint(_ projected: CGPoint) -> CGPoint? {
            guard finite(projected), planeDeterminant.isFinite, planeDeterminant != 0 else { return nil }
            let u = Double(projected.x), v = Double(projected.y)
            let a = elements[0] - u * elements[3]
            let b = elements[4] - u * elements[7]
            let c = elements[1] - v * elements[3]
            let d = elements[5] - v * elements[7]
            let e = u * elements[15] - elements[12]
            let f = v * elements[15] - elements[13]
            let determinant = a * d - b * c
            guard determinant.isFinite, determinant != 0 else { return nil }
            let point = CGPoint(x: (e * d - b * f) / determinant,
                                y: (a * f - e * c) / determinant)
            return finite(point) ? point : nil
        }
    }

    struct Plan: Equatable {
        /// Input used by the pan/scroll/pinch policies and position persistence.
        let logicalFrame: CGRect
        /// Visual content frame in AppKit screen coordinates, before empty margin.
        let grownFrame: CGRect
        /// Desired actual NSWindow frame, including temporary empty margin.
        let windowFrame: CGRect
        /// ARCUI content view frame in that physical window's unflipped space.
        let contentFrameInWindow: CGRect
        /// Bounds for points passed to contentPoint/projectContentPoint methods.
        let contentBounds: CGRect
        /// Native normalizes this with placement-preserving layer.position math.
        let anchorPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)
        let growthScale: CGFloat
        let angleRadians: Double
        let transform: Matrix4x4

        var layerPositionInWindow: CGPoint {
            CGPoint(x: contentFrameInWindow.midX, y: contentFrameInWindow.midY)
        }

        /// Native doesn't force window.frame while the window is in live resize.
        func shouldSetWindowFrame(currentFrame: CGRect, isLiveResize: Bool) -> Bool {
            !isLiveResize && currentFrame != windowFrame
        }

        /// Input is in grown content-view bounds, output in physical window-local
        /// AppKit coordinates. Center the plane once, then apply the bare matrix.
        func projectContentPointToWindow(_ contentPoint: CGPoint) -> CGPoint? {
            guard finite(contentPoint) else { return nil }
            let centered = CGPoint(x: contentPoint.x - contentBounds.midX,
                                   y: contentPoint.y - contentBounds.midY)
            guard let point = transform.projectPlanePoint(centered) else { return nil }
            let position = layerPositionInWindow
            let windowPoint = CGPoint(x: point.x + position.x, y: point.y + position.y)
            return finite(windowPoint) ? windowPoint : nil
        }

        /// Inverse point projection for hit testing. It returns a
        /// coordinate, including outside bounds; it does not choose product hits.
        func contentPoint(forWindowPoint windowPoint: CGPoint) -> CGPoint? {
            guard finite(windowPoint) else { return nil }
            let position = layerPositionInWindow
            let centered = CGPoint(x: windowPoint.x - position.x, y: windowPoint.y - position.y)
            guard let point = transform.unprojectPlanePoint(centered) else { return nil }
            let content = CGPoint(x: point.x + contentBounds.midX, y: point.y + contentBounds.midY)
            return finite(content) ? content : nil
        }

        func projectContentPointToScreen(_ contentPoint: CGPoint) -> CGPoint? {
            guard let point = projectContentPointToWindow(contentPoint) else { return nil }
            let screen = CGPoint(x: windowFrame.minX + point.x, y: windowFrame.minY + point.y)
            return finite(screen) ? screen : nil
        }

        func contentPoint(forScreenPoint screenPoint: CGPoint) -> CGPoint? {
            guard finite(screenPoint) else { return nil }
            return contentPoint(forWindowPoint: CGPoint(x: screenPoint.x - windowFrame.minX,
                                                        y: screenPoint.y - windowFrame.minY))
        }
    }

    /// Scalars are the actual scalar-spring values, not a synthesized gesture
    /// progress. Preserve finite spring overshoot rather than clamping to0...1.
    /// Raw anchor(0,0) uses the logical center in native growth. Rotation follows
    /// the native CATransform3DRotate call, including its original axis inputs.
    /// fullbleedScreenFrame is nonnil only when actual fullbleed state is true.
    static func make(logicalFrame: CGRect, anchorInContent rawAnchor: CGPoint,
                     percentEngaged: CGFloat, percentDragged: CGFloat, scrollAxis: CGPoint,
                     reduceMotion: Bool, fullbleedScreenFrame: CGRect? = nil) -> Plan? {
        guard valid(logicalFrame), finite(rawAnchor), percentEngaged.isFinite,
              percentDragged.isFinite, finite(scrollAxis),
              fullbleedScreenFrame.map(valid) ?? true else { return nil }
        let maximumDimension = max(logicalFrame.width, logicalFrame.height)
        let growth = min(CGFloat(0.05), 24 / maximumDimension)
        let scale = 1 + percentEngaged * growth
        let anchor = rawAnchor == .zero
            ? CGPoint(x: logicalFrame.width / 2, y: logicalFrame.height / 2) : rawAnchor
        let fraction = CGPoint(x: anchor.x / logicalFrame.width, y: anchor.y / logicalFrame.height)
        let width = logicalFrame.width * scale, height = logicalFrame.height * scale
        let absolute = CGPoint(x: logicalFrame.minX + anchor.x, y: logicalFrame.minY + anchor.y)
        let x1 = absolute.x - width * fraction.x
        let x2 = absolute.x + width * (1 - fraction.x)
        let y1 = absolute.y - height * fraction.y
        let y2 = absolute.y + height * (1 - fraction.y)
        let grown = CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1))
        guard valid(grown) else { return nil }
        let margin: CGFloat = percentEngaged > 0 ? 30 : 0
        let window = fullbleedScreenFrame ?? grown.insetBy(dx: -margin, dy: -margin)
        let contentFrame = fullbleedScreenFrame == nil
            ? CGRect(x: margin, y: margin, width: grown.width, height: grown.height)
            : CGRect(x: grown.minX - window.minX, y: grown.minY - window.minY,
                     width: grown.width, height: grown.height)
        let sizeFactor = min(1, 100 / pow(Double(max(grown.width, grown.height) / 2), 1.06))
        let angle = sizeFactor * (-Double.pi / 2) * Double(percentEngaged * percentDragged)
        var matrix = CATransform3DIdentity
        if !reduceMotion {
            matrix.m34 = -0.0025
            matrix = CATransform3DRotate(matrix, CGFloat(angle), scrollAxis.x, scrollAxis.y, 0)
        }
        guard valid(window), valid(contentFrame), angle.isFinite,
              let transform = Matrix4x4(matrix) else { return nil }
        return Plan(logicalFrame: logicalFrame, grownFrame: grown, windowFrame: window,
            contentFrameInWindow: contentFrame, contentBounds: CGRect(origin: .zero, size: grown.size),
            growthScale: scale, angleRadians: reduceMotion ? 0 : angle, transform: transform)
    }

    private static func finite(_ point: CGPoint) -> Bool { point.x.isFinite && point.y.isFinite }
    private static func valid(_ rect: CGRect) -> Bool {
        finite(rect.origin) && rect.width.isFinite && rect.height.isFinite && rect.width > 0 && rect.height > 0
    }
}
