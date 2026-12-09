import SwiftUI

/// Arc's selection fill uses a 12 pt continuous corner. The 36 pt fill is
/// centered in a 40 pt row; the 41 pt row stride stays unchanged.
enum SidebarRowVisuals {
    static let height: CGFloat = 36
    static let corner: CGFloat = 12
    // The selection uses the small shadow and TabCellShadowSelected.
    static let selectedShadowOpacity = 0.20
    static let selectedShadowRadius: CGFloat = 1
    static let selectedShadowOffset: CGFloat = 1

    static func background(fill: Color, selectedShadow: Bool) -> some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(fill)
            .frame(height: height)
            .shadow(color: selectedShadow ? .black.opacity(selectedShadowOpacity) : .clear,
                    radius: selectedShadowRadius, y: selectedShadowOffset)
    }
}

/// Arc's highlight ring: 2 pt, 12 pt continuous corner, semantic
/// maxContrastColor. The reveal request is not animated.
struct SidebarRevealRing: NSViewRepresentable {
    let color: Color
    var radius: CGFloat = 12
    func makeNSView(context: Context) -> NSView {
        let view = RingView()
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.layer?.borderWidth = 2
        view.layer?.cornerRadius = radius
        view.layer?.cornerCurve = .continuous
        view.layer?.borderColor = NSColor(color).cgColor
        CATransaction.commit()
    }
    private final class RingView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Arc's SidebarCellButtonCloseContentView draws two 14 × 2 pt layers,
/// radius 1, rotated ±π/4. Group opacity keeps the crossing uniformly dark.
struct SidebarTabCloseGlyph: View {
    let isDark: Bool
    var isDeselect = false
    var body: some View {
        SidebarTabCloseGlyphRepresentable(isDark: isDark, isDeselect: isDeselect)
            .frame(width: 14, height: 14)
            .allowsHitTesting(false)
    }
}

private struct SidebarTabCloseGlyphRepresentable: NSViewRepresentable {
    let isDark: Bool
    let isDeselect: Bool
    func makeNSView(context: Context) -> SidebarTabCloseGlyphView {
        let view = SidebarTabCloseGlyphView()
        view.configure(isDark: isDark, isDeselect: isDeselect)
        return view
    }
    func updateNSView(_ view: SidebarTabCloseGlyphView, context: Context) {
        view.configure(isDark: isDark, isDeselect: isDeselect)
    }
}

/// Arc's line-layer delegate provides the transform spring, rather than an
/// animation transaction on the entire row. Color and group opacity snap.
final class SidebarTabCloseGlyphView: NSView, CALayerDelegate {
    let firstLine = CALayer()
    let secondLine = CALayer()
    private var isDark = false
    private var isDeselect = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for line in [firstLine, secondLine] {
            layer?.addSublayer(line)
            line.delegate = self
        }
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 14, height: 14) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(isDark: Bool, isDeselect: Bool) {
        self.isDark = isDark
        self.isDeselect = isDeselect
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        for line in [firstLine, secondLine] {
            line.bounds = CGRect(x: 0, y: 0, width: 14, height: 2)
            line.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            line.position = CGPoint(x: bounds.midX, y: bounds.midY)
            line.cornerRadius = 1
        }
    }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let color = (isDark ? NSColor.white : NSColor.black).cgColor
        firstLine.backgroundColor = color
        secondLine.backgroundColor = color
        layer?.opacity = isDark ? 0.592 : 0.565
        CATransaction.commit()
        firstLine.transform = isDeselect ? CATransform3DIdentity : CATransform3DMakeRotation(-.pi / 4, 0, 0, 1)
        secondLine.transform = isDeselect ? CATransform3DIdentity : CATransform3DMakeRotation(.pi / 4, 0, 0, 1)
    }

    func action(for layer: CALayer, forKey event: String) -> (any CAAction)? {
        guard (layer === firstLine || layer === secondLine), event == "transform" else { return NSNull() }
        // Damping ratio .6, response .3 seconds.
        let animation = CASpringAnimation(keyPath: event)
        let frequency = 2 * Double.pi / 0.3
        animation.stiffness = animation.mass * frequency * frequency
        animation.damping = 2 * 0.6 * animation.mass * frequency
        animation.duration = animation.settlingDuration
        return animation
    }
}

/// Arc SlashView: a 4 × 15 pt path, from (1,1) to (3,14) in AppKit's
/// bottom-up coordinates, with a 2 pt round stroke. TabCellSlash alpha = 0.3.
struct SidebarPinnedSlash: View {
    let isDark: Bool
    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 1, y: 14))
            path.addLine(to: CGPoint(x: 3, y: 1))
        }
        .stroke(isDark ? Color.white.opacity(0.3) : Color.black.opacity(0.3),
                style: StrokeStyle(lineWidth: 2, lineCap: .round))
        .frame(width: 4, height: 15)
        .accessibilityLabel("Navigated away from pinned page")
    }
}
