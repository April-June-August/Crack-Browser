import AppKit
import SwiftUI

/// Arc's Manage card has a separate shadow view behind its theme view. Its
/// explicit contour remains stable when the theme or row alpha changes.
struct ManagedSpaceCardBackground: NSViewRepresentable {
    let dark: Bool

    func makeNSView(context: Context) -> ManagedSpaceCardShadowView {
        let view = ManagedSpaceCardShadowView(frame: .zero)
        view.configure(dark: dark)
        return view
    }

    func updateNSView(_ view: ManagedSpaceCardShadowView, context: Context) {
        view.configure(dark: dark)
    }
}

final class ManagedSpaceCardShadowView: NSView {
    static let cornerRadius: CGFloat = 12
    static let shadowRadius: CGFloat = 12
    static let shadowOffset = CGSize(width: 0, height: 1)
    static let shadowOpacity: Float = 0.15
    // The shadow's cutout mask expands, not its blur radius.
    static let maskExtent = shadowRadius * 3.75 + max(abs(shadowOffset.width), abs(shadowOffset.height))

    let shadowLayer = CALayer()
    let backgroundLayer = CAShapeLayer()
    let shadowMaskLayer = CAShapeLayer()
    private var configuredDark: Bool?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = false
        layer?.masksToBounds = false
        layer?.addSublayer(shadowLayer)
        layer?.addSublayer(backgroundLayer)
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = Self.shadowOpacity
        shadowLayer.shadowRadius = Self.shadowRadius
        shadowLayer.shadowOffset = Self.shadowOffset
        shadowLayer.mask = shadowMaskLayer
        shadowMaskLayer.fillRule = .evenOdd
        shadowMaskLayer.fillColor = NSColor.black.cgColor
        // Native mask/shadow layers have no rectangular fill bounds. Their
        // paths alone define the contour, including the transparent center.
        shadowMaskLayer.backgroundColor = NSColor.black.cgColor
        backgroundLayer.cornerRadius = Self.cornerRadius
        backgroundLayer.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(dark: Bool) {
        guard configuredDark != dark else { return }
        configuredDark = dark
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Original EaselBackground asset values, also used by the native card.
        backgroundLayer.fillColor = NSColor(srgbRed: dark ? 0 : 1, green: dark ? 0 : 1,
                                            blue: dark ? 0 : 1,
                                            alpha: dark ? 0.5 : 0.8500000238418579).cgColor
        CATransaction.commit()
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale = window?.backingScaleFactor ?? 1
        for current in [layer, shadowLayer, backgroundLayer, shadowMaskLayer] {
            current?.contentsScale = scale
        }
        let contour = Self.path(in: bounds)
        shadowLayer.shadowPath = contour
        backgroundLayer.frame = bounds
        backgroundLayer.path = contour
        let mask = CGMutablePath()
        mask.addPath(contour)
        mask.addPath(Self.path(in: bounds.insetBy(dx: -Self.maskExtent, dy: -Self.maskExtent)))
        shadowMaskLayer.path = mask
        CATransaction.commit()
    }

    static func path(in rect: CGRect) -> CGPath {
        // SwiftUI's own rounded Path converted to CGPath; its default continuous
        // corner curve is not a circular Bezier guess.
        Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous).cgPath
    }
}
