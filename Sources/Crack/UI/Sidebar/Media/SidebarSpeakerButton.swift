import AppKit
import SwiftUI

/// Arc's independent 24-point audibility control. It intentionally uses
/// NSButton's event tracking rather than the row's selection/drag recognizer.
struct SidebarSpeakerButton: NSViewRepresentable {
    let isMuted: Bool
    let palette: SpacePalette
    var hitTarget: SidebarSpeakerHitTarget? = nil
    let action: () -> Void

    func makeNSView(context: Context) -> SidebarSpeakerNativeButton {
        let button = SidebarSpeakerNativeButton()
        updateNSView(button, context: context)
        return button
    }

    func updateNSView(_ button: SidebarSpeakerNativeButton, context: Context) {
        button.configure(isMuted: isMuted, palette: palette, hitTarget: hitTarget, action: action)
    }
}

/// A non-observed weak reference resolves synchronously during native view
/// creation, so the overlay can pass input through before the next SwiftUI turn.
final class SidebarSpeakerHitTarget {
    weak var view: NSView?
}

final class SidebarSpeakerNativeButton: NSButton {
    var onPress: (() -> Void)?
    fileprivate let content = SidebarSpeakerContentHost(rootView: SidebarSpeakerGlyph(isMuted: false, isDark: false))
    fileprivate var effectiveAppearanceOverride = false {
        didSet {
            guard oldValue != effectiveAppearanceOverride else { return }
            appearance = NSAppearance(named: effectiveAppearanceOverride ? .darkAqua : .aqua)
            needsDisplay = true
        }
    }
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    private var displayedHighlight = false

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        target = self
        action = #selector(pressed)
        wantsLayer = true
        content.wantsLayer = true
        // Only the ideal size is consumed; the button positions its content.
        content.sizingOptions = [.intrinsicContentSize]
        addSubview(content)
    }

    required init?(coder: NSCoder) { nil }

    func configure(isMuted: Bool, palette: SpacePalette, hitTarget: SidebarSpeakerHitTarget?,
                   action: @escaping () -> Void) {
        hitTarget?.view = self
        onPress = action
        content.rootView = SidebarSpeakerGlyph(isMuted: isMuted, isDark: palette.isDark)
        effectiveAppearanceOverride = palette.isDark
        let label = isMuted ? "Unmute this tab" : "Mute this tab"
        setArcTooltip(label, palette: palette)
        setAccessibilityLabel(label)
        setAccessibilityRole(.button)
        needsLayout = true
    }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 24) }
    override var wantsUpdateLayer: Bool { true }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }

    /// The button sizes its content to the hosting view's intrinsicContentSize and
    /// centers it (no extra offset for the speaker). The speaker icon's slash
    /// therefore spans the icon's ideal frame, not the 24-point button.
    override func layout() {
        super.layout()
        let size = content.intrinsicContentSize
        let width = size.width.isFinite && size.width > 0 ? size.width : bounds.width
        let height = size.height.isFinite && size.height > 0 ? size.height : bounds.height
        content.frame = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: NSTrackingArea.Options(rawValue: 0x223), owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    // Native speaker factory leaves both of these handlers unset. In
    // particular, a right click on this button does not run the mute action.
    override func rightMouseDown(with event: NSEvent) {}
    override func menu(for event: NSEvent) -> NSMenu? { nil }

    override func updateLayer() {
        let bundle = Bundle(url: CrackIconResources.root.appendingPathComponent("ARCUI_ARCUI.bundle"))
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = 6
            layer?.cornerCurve = .continuous
            let fill = NSColor(named: isHighlighted ? "GrayA5" : "GrayA4", bundle: bundle) ?? .clear
            layer?.backgroundColor = (hovered || isHighlighted ? fill : .clear).cgColor
        }
        guard displayedHighlight != isHighlighted, let buttonLayer = layer else { return }
        displayedHighlight = isHighlighted
        // The button's own layer scales to .95 about its bounds center while
        // highlighted (key "press_animation").
        let scale: CGFloat = isHighlighted ? 0.95 : 1
        let transform = CGAffineTransform(translationX: bounds.midX, y: bounds.midY)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -bounds.midX, y: -bounds.midY)
        let targetTransform = CATransform3DMakeAffineTransform(transform)
        // Damping ratio .6, response .3, and the spring's settlingDuration.
        let spring = CASpringAnimation(keyPath: "transform")
        spring.mass = 1
        spring.stiffness = pow(2 * .pi / 0.3, 2)
        spring.damping = 4 * .pi * 0.6 / 0.3
        spring.fromValue = NSValue(caTransform3D: buttonLayer.presentation()?.transform ?? buttonLayer.transform)
        spring.toValue = NSValue(caTransform3D: targetTransform)
        spring.duration = spring.settlingDuration
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        buttonLayer.transform = targetTransform
        CATransaction.commit()
        buttonLayer.add(spring, forKey: "press_animation")
    }

    @objc private func pressed() { onPress?() }
}

private final class SidebarSpeakerContentHost: NSHostingView<SidebarSpeakerGlyph> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct SidebarSpeakerGlyph: View {
    let isMuted: Bool
    let isDark: Bool
    private var baseAnimation: Animation {
        .spring(response: 0.3, dampingFraction: 0.6, blendDuration: 0)
            .delay(isMuted ? 0.6 * 0.12 : 0)
    }
    private var slashAnimation: Animation {
        .spring(response: isMuted ? 0.3 : 0.25, dampingFraction: isMuted ? 0.65 : 0.7, blendDuration: 0)
            .delay(isMuted ? 0.6 * 0.12 : 0)
    }

    var body: some View {
        ZStack {
            Image(systemName: "speaker")
                .clipShape(SidebarSpeakerSlash(progress: isMuted ? 1 : 0, isClipShape: true),
                           style: FillStyle(eoFill: true, antialiased: true))
                .offset(x: isMuted ? 0 : -4)
                .animation(baseAnimation, value: isMuted)
            ZStack {
                wave(0, mutedOffset: 2)
                wave(1, mutedOffset: 3)
                wave(2, mutedOffset: 4)
            }
            SidebarSpeakerSlash(progress: isMuted ? 1 : 0, isClipShape: false)
                .animation(slashAnimation, value: isMuted)
        }
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(isDark ? Color.white.opacity(0.592) : Color.black.opacity(0.565))
        .accessibilityHidden(true)
    }

    private func wave(_ index: Int, mutedOffset: CGFloat) -> some View {
        SidebarSpeakerWave(index: index)
            .frame(width: 8, height: 12)
            .offset(x: isMuted ? mutedOffset : 5)
            .opacity(isMuted ? 0 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.6, blendDuration: 0)
                .delay(0.6 * (Double(index) * 0.05 + (isMuted ? 0 : 0.1))), value: isMuted)
    }
}

private struct SidebarSpeakerSlash: Shape {
    var progress: CGFloat
    let isClipShape: Bool
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func path(in rect: CGRect) -> Path {
        let thickness = rect.maxX * 3.5 / (isClipShape ? 20 : 40)
        let overhang = isClipShape ? thickness / 4.5 : 0
        let slash = CGRect(x: -overhang, y: -thickness / 2,
                           width: 2 * overhang + progress * sqrt(2) * rect.width, height: thickness)
        var path = Path()
        path.addRoundedRect(in: slash, cornerSize: CGSize(width: thickness / 2, height: thickness / 2),
                            style: .circular, transform: CGAffineTransform(rotationAngle: .pi / 4))
        if isClipShape { path.addRect(rect) }
        return path
    }
}

/// The original three filled Bezier paths, normalized to the native 8×12 frame.
private struct SidebarSpeakerWave: Shape {
    let index: Int
    func path(in rect: CGRect) -> Path {
        let startX: [CGFloat] = [0.30312, 0.62393, 0.94385]
        let curves: [[[CGFloat]]] = [
            [
                [0.1915, 0.32037, 0.30312, 0.43928, 0.2627, 0.3731],
                [0.07373, 0.31623, 0.15986, 0.29659, 0.10449, 0.29607],
                [0.08428, 0.38293, 0.04473, 0.33536, 0.05439, 0.35863],
                [0.15283, 0.50959, 0.1291, 0.41757, 0.15283, 0.46151],
                [0.08428, 0.63626, 0.15283, 0.55767, 0.1291, 0.60162],
                [0.07373, 0.70244, 0.05439, 0.66004, 0.04473, 0.68331],
                [0.1915, 0.6983, 0.10449, 0.72312, 0.15986, 0.7226],
                [0.30312, 0.50959, 0.2627, 0.64608, 0.30312, 0.57991]
            ],
            [
                [0.41299, 0.18336, 0.62393, 0.38551, 0.54834, 0.27022],
                [0.29609, 0.1813, 0.37783, 0.16113, 0.32686, 0.16062],
                [0.3084, 0.24747, 0.26709, 0.20043, 0.275, 0.22576],
                [0.47363, 0.50959, 0.41475, 0.3183, 0.47363, 0.40929],
                [0.3084, 0.77171, 0.47363, 0.60938, 0.41475, 0.70088],
                [0.29609, 0.83789, 0.275, 0.79343, 0.26709, 0.81825],
                [0.41299, 0.83531, 0.32686, 0.85805, 0.37783, 0.85805],
                [0.62393, 0.50959, 0.54834, 0.74896, 0.62393, 0.63368]
            ],
            [
                [0.63975, 0.05618, 0.94385, 0.33536, 0.8331, 0.17509],
                [0.52725, 0.05463, 0.60547, 0.03447, 0.55537, 0.03602],
                [0.53691, 0.12081, 0.49824, 0.07324, 0.50352, 0.10013],
                [0.79356, 0.50959, 0.70303, 0.22317, 0.79356, 0.36018],
                [0.53691, 0.89838, 0.79356, 0.65901, 0.70303, 0.79601],
                [0.52725, 0.96404, 0.50352, 0.91906, 0.49824, 0.94595],
                [0.63975, 0.96301, 0.55537, 0.98317, 0.60547, 0.98472],
                [0.94385, 0.50959, 0.8331, 0.84358, 0.94385, 0.68382]
            ]
        ]
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * rect.width, y: y * rect.height) }
        var path = Path()
        path.move(to: point(startX[index], 0.50959))
        for c in curves[index] {
            path.addCurve(to: point(c[0], c[1]), control1: point(c[2], c[3]), control2: point(c[4], c[5]))
        }
        if index == 0 { path.closeSubpath() }
        return path
    }
}
