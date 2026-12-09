import Foundation
import CoreGraphics

/// Arc's stored PiP window position. Keep associated values unlabeled: Arc
/// stores them as _0/_1/_2 in LastPiPPosition.
enum PictureInPictureWindowPosition: Codable, Equatable {
    enum Corner: Codable, CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
    }
    case screen(Corner, CGSize?, Int?)
    case offscreen(Corner, CGSize?, Int?)
    case absolute(CGRect)
}

/// The PiP window's size limits.
enum PictureInPictureWindowGeometry {
    static func aspect(_ size: CGSize) -> CGFloat? {
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        return size.width / size.height
    }

    static func defaultSize(aspect: CGFloat) -> CGSize {
        CGSize(width: 320, height: 320 / aspect)
    }

    static func minimumSize(aspect: CGFloat) -> CGSize {
        let width = max(224, 126 * aspect)
        return CGSize(width: width, height: width / aspect)
    }

    static func maximumSize(aspect: CGFloat, screenFrame: CGRect, visibleFrame: CGRect) -> CGSize {
        let width = max(224, screenFrame.width * 0.617)
        let height = max(126, visibleFrame.height - 20)
        let fittedWidth = min(width, height * aspect)
        return CGSize(width: fittedWidth, height: fittedWidth / aspect)
    }

    static func fittedSize(_ proposed: CGSize, aspect: CGFloat,
                           screenFrame: CGRect, visibleFrame: CGRect) -> CGSize {
        let minimum = minimumSize(aspect: aspect)
        let maximum = maximumSize(aspect: aspect, screenFrame: screenFrame, visibleFrame: visibleFrame)
        // Native uses area after aspect fitting to choose its min/max result.
        let proposedWidth = min(proposed.width, proposed.height * aspect)
        let width = min(maximum.width, max(minimum.width, proposedWidth))
        return CGSize(width: width, height: width / aspect)
    }

    static func frame(corner: PictureInPictureWindowPosition.Corner, size: CGSize,
                      visibleFrame: CGRect) -> CGRect {
        let usable = visibleFrame.insetBy(dx: 10, dy: 10)
        let left = corner == .topLeft || corner == .bottomLeft
        let top = corner == .topLeft || corner == .topRight
        return CGRect(x: left ? usable.minX : usable.maxX - size.width,
                      y: top ? usable.maxY - size.height : usable.minY,
                      width: size.width, height: size.height)
    }

    static func position(frame: CGRect, screens: [CGRect]) -> PictureInPictureWindowPosition {
        for (index, visible) in screens.enumerated() {
            for corner in PictureInPictureWindowPosition.Corner.allCases {
                if frame == self.frame(corner: corner, size: frame.size, visibleFrame: visible) {
                    return .screen(corner, frame.size, index)
                }
            }
        }
        return .absolute(frame)
    }

    /// Corners are tried first, screens second, and a match requires
    /// exact equality after area-fitting and edge rounding. This is not a
    /// nearest-corner heuristic or the older persistence encoder above.
    static func currentCorner(frame: CGRect, aspect: CGFloat,
                              screens: [PictureInPicturePresentationScreen]) -> PictureInPictureWindowPosition.Corner? {
        guard PictureInPicturePresentationPlan.finite(frame), !frame.isEmpty,
              aspect.isFinite, aspect > 0 else { return nil }
        for corner in PictureInPictureWindowPosition.Corner.allCases {
            for screen in screens {
                guard PictureInPicturePresentationPlan.finite(screen.frame), !screen.frame.isEmpty,
                      PictureInPicturePresentationPlan.finite(screen.visibleFrame),
                      screen.visibleFrame.width > 20, screen.visibleFrame.height > 20 else { continue }
                let size = PictureInPicturePanPolicy.boundedSize(frame.size, aspect: aspect, screen: screen)
                let candidate = roundedFrame(self.frame(corner: corner, size: size,
                                                        visibleFrame: screen.visibleFrame))
                if frame == candidate { return corner }
            }
        }
        return nil
    }

    static func roundedFrame(_ frame: CGRect) -> CGRect {
        let x = frame.minX.rounded(.toNearestOrAwayFromZero)
        let y = frame.minY.rounded(.toNearestOrAwayFromZero)
        return CGRect(x: x, y: y,
                      width: frame.maxX.rounded(.toNearestOrAwayFromZero) - x,
                      height: frame.maxY.rounded(.toNearestOrAwayFromZero) - y)
    }

    static func constrainedOrigin(_ frame: CGRect, visibleFrame: CGRect) -> CGRect {
        let bounds = visibleFrame.insetBy(dx: 10, dy: 10)
        let dx = max(0, bounds.minX - frame.minX) - max(0, frame.maxX - bounds.maxX)
        let dy = max(0, bounds.minY - frame.minY) - max(0, frame.maxY - bounds.maxY)
        return frame.offsetBy(dx: dx, dy: dy)
    }

    /// The frame the content takes when the video changes its own size while it
    /// is shown: the new shape at the largest size that fits inside the current
    /// frame, about the frame's center. A result whose area is below the
    /// smallest size's takes the smallest size, one whose area is above the
    /// largest size's takes the largest, about the same center. The frame is
    /// then moved back inside the screen's inset visible area and its edges are
    /// rounded. nil when a size is unusable.
    static func refittedFrame(_ frame: CGRect, contentSize: CGSize,
                              screenFrame: CGRect, visibleFrame: CGRect) -> CGRect? {
        guard let aspect = aspect(contentSize), PictureInPicturePresentationPlan.finite(frame),
              frame.width > 0, frame.height > 0 else { return nil }
        let scale = min(frame.width / contentSize.width, frame.height / contentSize.height)
        var size = CGSize(width: contentSize.width * scale, height: contentSize.height * scale)
        let area = size.width * size.height
        let minimum = minimumSize(aspect: aspect)
        let maximum = maximumSize(aspect: aspect, screenFrame: screenFrame, visibleFrame: visibleFrame)
        if area < minimum.width * minimum.height { size = minimum }
        if maximum.width * maximum.height < area { size = maximum }
        let placed = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                            width: size.width, height: size.height)
        let result = roundedFrame(constrainedOrigin(placed, visibleFrame: visibleFrame))
        guard PictureInPicturePresentationPlan.finite(result), result.width > 0, result.height > 0 else { return nil }
        return result
    }

    /// The frame, in the content's coordinates, of the view that draws the
    /// video. As in Arc it does not follow the window: it is 1.333 times the
    /// largest size the content may take, with rounded edges, and only the
    /// scale of its layers follows the content.
    static func videoViewFrame(maximumContentSize: CGSize) -> CGRect {
        roundedFrame(CGRect(x: 0, y: 0, width: maximumContentSize.width * 1.333,
                            height: maximumContentSize.height * 1.333))
    }

    /// The scale that makes a video view of `videoViewSize` cover `bounds`: the
    /// larger of the two ratios. nil when a size is unusable.
    static func videoViewScale(bounds: CGSize, videoViewSize: CGSize) -> CGFloat? {
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0,
              videoViewSize.width.isFinite, videoViewSize.height.isFinite,
              videoViewSize.width > 0, videoViewSize.height > 0 else { return nil }
        return max(bounds.width / videoViewSize.width, bounds.height / videoViewSize.height)
    }
}
