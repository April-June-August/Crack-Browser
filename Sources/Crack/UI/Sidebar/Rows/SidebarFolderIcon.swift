import AppKit
import QuartzCore
import SwiftUI

/// Arc's folder icon states, including its two partial-expansion appearances.
enum SidebarFolderIconState: Int, CaseIterable {
    case collapsed, expanded, peekedOpen, peekedClosed

    var showsEllipsis: Bool { rawValue > 1 }
    var isOpen: Bool { self == .expanded || self == .peekedOpen }

    func transform(front: Bool) -> CATransform3D {
        let index = rawValue
        var result = CATransform3DIdentity
        result.m34 = -1 / 350
        result = CATransform3DTranslate(result, [0, 3, 1.5, 0][index], 0, 0)
        result = CATransform3DRotate(result, [0, 32, 16, 0][index] * .pi / 180, 0, 1, 0)
        return CATransform3DRotate(result, (front ? [0, -30, -15, 0] : [0, 28, 14, 0])[index] * .pi / 180, 1, 0, 0)
    }
}

struct SidebarFolderIcon: NSViewRepresentable {
    let state: SidebarFolderIconState
    let image: NSImage?
    let stroke: NSColor
    let backFill: NSColor
    let frontFill: NSColor

    func makeNSView(context: Context) -> SidebarFolderIconView {
        let view = SidebarFolderIconView()
        view.configure(state: state, image: image, stroke: stroke, backFill: backFill, frontFill: frontFill, animated: false)
        return view
    }

    func updateNSView(_ view: SidebarFolderIconView, context: Context) {
        view.configure(state: state, image: image, stroke: stroke, backFill: backFill, frontFill: frontFill, animated: true)
    }
}

/// Native layers retain their presentation values when a folder transition is
/// interrupted. Arc enables ordinary Core Animation actions for state changes;
/// its icon has no custom duration, timing function, or spring action.
final class SidebarFolderIconView: NSView {
    private let back = CAShapeLayer()
    private let frontContainer = CALayer()
    private let front = CAShapeLayer()
    private let frontShading = CAGradientLayer()
    private let backShading = CAGradientLayer()
    private let backShadingMask = CAShapeLayer()
    private let ellipsis = CALayer()
    private let customIcon = CALayer()
    private let ellipsisMask = CALayer()
    private let customIconMask = CALayer()
    private(set) var state = SidebarFolderIconState.collapsed
    private var hasConfigured = false
    private var iconImage: NSImage?
    private var strokeColor = NSColor.labelColor

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(back)
        layer?.addSublayer(frontContainer)
        back.addSublayer(backShading)
        backShading.mask = backShadingMask
        frontContainer.addSublayer(front)
        front.addSublayer(customIcon)
        front.addSublayer(ellipsis)
        front.addSublayer(frontShading)
        for target in [back, frontContainer] {
            target.anchorPoint = CGPoint(x: 0, y: 1)
            target.masksToBounds = false
        }
        front.masksToBounds = false
        frontShading.masksToBounds = true
        frontShading.colors = [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.withAlphaComponent(0.15).cgColor]
        frontShading.locations = [0, 1]
        frontShading.startPoint = CGPoint(x: 0.1, y: 0)
        frontShading.endPoint = CGPoint(x: 0.9, y: 1)
        backShading.colors = [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.withAlphaComponent(0.37).cgColor]
        backShading.locations = [0, 1]
        backShading.startPoint = .zero
        backShading.endPoint = CGPoint(x: 0.6, y: 1)
        ellipsisMask.contentsGravity = .resizeAspect
        customIconMask.contentsGravity = .resizeAspect
        ellipsis.mask = ellipsisMask
        customIcon.mask = customIconMask
    }

    required init?(coder: NSCoder) { nil }

    func configure(state: SidebarFolderIconState, image: NSImage?, stroke: NSColor, backFill: NSColor, frontFill: NSColor, animated: Bool) {
        let changed = self.state != state
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        back.strokeColor = stroke.cgColor
        front.strokeColor = stroke.cgColor
        back.fillColor = backFill.cgColor
        front.fillColor = frontFill.cgColor
        ellipsis.backgroundColor = stroke.cgColor
        customIcon.backgroundColor = stroke.cgColor
        if !hasConfigured || strokeColor != stroke || iconImage !== image {
            strokeColor = stroke
            iconImage = image
            let symbol = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .heavy, scale: .small))
            ellipsisMask.contents = cgImage(symbol)
            customIconMask.contents = cgImage(image)
        }
        CATransaction.commit()
        self.state = state
        if changed || !hasConfigured { applyState(animated: animated && hasConfigured) }
        hasConfigured = true
        needsLayout = true
    }

    #if CRACK_SIDEBAR_LAB
    /// Whether the last state change was applied with Core Animation actions.
    private(set) var labLastStateAnimated: Bool?
    #endif

    private func applyState(animated: Bool) {
        #if CRACK_SIDEBAR_LAB
        labLastStateAnimated = animated
        #endif
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        back.transform = state.transform(front: false)
        frontContainer.transform = state.transform(front: true)
        frontShading.opacity = state.isOpen ? 1 : 0
        backShading.opacity = state.isOpen ? 1 : 0.2
        ellipsis.opacity = state.showsEllipsis ? 1 : 0
        customIcon.opacity = state.showsEllipsis ? 0 : 1
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        // Rounds to the backing pixel grid.
        let scale = window?.backingScaleFactor ?? 1
        func aligned(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let width = bounds.width, height = bounds.height
        guard width > 0, height > 0 else { return }
        let radius = (width / 7).rounded()
        let top = aligned((height * 0.25).rounded())
        let notch = floor(top / 1.5)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: radius, y: 0))
        path.line(to: NSPoint(x: aligned(width * 0.42), y: 0))
        path.line(to: NSPoint(x: aligned(width * 0.58), y: notch))
        path.line(to: NSPoint(x: width - radius, y: notch))
        path.appendArc(withCenter: NSPoint(x: width - radius, y: notch + radius), radius: radius, startAngle: 270, endAngle: 0, clockwise: false)
        path.line(to: NSPoint(x: width, y: height - radius))
        path.appendArc(withCenter: NSPoint(x: width - radius, y: height - radius), radius: radius, startAngle: 0, endAngle: 90, clockwise: false)
        path.line(to: NSPoint(x: radius, y: height))
        path.appendArc(withCenter: NSPoint(x: radius, y: height - radius), radius: radius, startAngle: 90, endAngle: 180, clockwise: false)
        path.line(to: NSPoint(x: 0, y: radius))
        path.appendArc(withCenter: NSPoint(x: radius, y: radius), radius: radius, startAngle: 180, endAngle: 270, clockwise: false)
        path.close()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        back.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        back.position = CGPoint(x: bounds.minX, y: bounds.maxY)
        back.path = path.cgPath
        back.lineWidth = aligned(1.25)
        backShading.frame = back.bounds
        backShadingMask.frame = backShading.bounds
        backShadingMask.path = path.cgPath
        frontContainer.bounds = CGRect(x: 0, y: 0, width: width, height: height - top)
        frontContainer.position = CGPoint(x: bounds.minX, y: bounds.maxY)
        front.frame = frontContainer.bounds
        front.path = NSBezierPath(roundedRect: front.bounds, xRadius: radius, yRadius: radius).cgPath
        front.lineWidth = aligned(1.25)
        frontShading.frame = front.bounds
        frontShading.cornerRadius = radius
        let symbolSize = min(front.bounds.width, front.bounds.height)
        ellipsis.frame = CGRect(x: front.bounds.midX - symbolSize / 2, y: front.bounds.midY - symbolSize / 2, width: symbolSize, height: symbolSize)
        let customSize = min(front.bounds.width - 2.5, front.bounds.height - 2.5)
        customIcon.frame = CGRect(x: front.bounds.midX - customSize / 2, y: front.bounds.midY - customSize / 2, width: customSize, height: customSize)
        ellipsisMask.frame = ellipsis.bounds
        customIconMask.frame = customIcon.bounds
        for target in [back, frontContainer, front, frontShading, backShading, ellipsis, customIcon, ellipsisMask, customIconMask] { target.contentsScale = scale }
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    private func cgImage(_ image: NSImage?) -> CGImage? {
        image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

}
