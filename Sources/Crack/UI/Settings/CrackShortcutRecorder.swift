import AppKit
import SwiftUI

/// Arc's shortcut input guards. Preview changes and committed bindings have
/// separate lifetimes.
enum ShortcutRecordingPolicy {
    enum Outcome: Equatable {
        case preview(Shortcut)
        case cancel
        case traverse
        case clear
        case rejectAndContinue
        case rejectAndFinish
        case commit(Shortcut)
        case forward
    }

    static func outcome(for event: NSEvent) -> Outcome {
        let flags = NSEvent.ModifierFlags(rawValue: event.modifierFlags.rawValue & 0xff1e0000)
        if event.type == .flagsChanged { return .preview(Shortcut("", flags)) }
        guard event.type == .keyDown else { return .forward }
        if flags.isEmpty {
            if event.specialKey == .tab { return .traverse }
            if event.keyCode == 53 { return .cancel }
            if [.delete, .deleteForward, .backspace].contains(event.specialKey) { return .clear }
        }
        if flags.subtracting(.shift).isEmpty {
            let code = event.specialKey?.rawValue ?? 0
            guard code >= NSEvent.SpecialKey.f1.rawValue, code <= NSEvent.SpecialKey.f35.rawValue else {
                return .rejectAndContinue
            }
        }
        guard let shortcut = recordedShortcut(from: event, flags: flags) else { return .forward }
        if KeyboardShortcutRouting.isReservedForRecording(shortcut) { return .rejectAndFinish }
        return .commit(shortcut)
    }

    private static func recordedShortcut(from event: NSEvent, flags: NSEvent.ModifierFlags) -> Shortcut? {
        guard let characters = CrackKeyboardCharacters.keyEquivalent(for: event), !characters.isEmpty else { return nil }
        return Shortcut(characters, flags)
    }
}

/// The app's explicit appearance controls Arc's white/alpha branch. Named
/// asset colors keep their separate native appearance resolution.
@MainActor
enum ShortcutRecorderPalette {
    static func usesDarkApplicationBranch(_ name: NSAppearance.Name?) -> Bool {
        name == .darkAqua
    }

    static let gray10 = asset("Gray10")
    static let gray4 = asset("Gray4")
    static let gray7 = asset("Gray7")

    private static let assetBundle: Bundle = {
        let root = ProcessInfo.processInfo.environment["CRACK_ASSETS"].map(URL.init(fileURLWithPath:))
            ?? Bundle.main.resourceURL!.appendingPathComponent("CrackAssets")
        guard let bundle = Bundle(url: root.appendingPathComponent("ARCUI_ARCUI.bundle")) else {
            preconditionFailure("Missing bundled ARCUI color assets")
        }
        return bundle
    }()

    private static func asset(_ name: String) -> NSColor {
        guard let color = NSColor(named: NSColor.Name(name), bundle: assetBundle) else {
            preconditionFailure("Missing ARCUI color asset: \(name)")
        }
        return color
    }
}

struct CrackShortcutRecorder: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    let actionID: String
    let shortcut: Shortcut?
    let selected: Bool
    let conflicting: Bool
    var onSelect: () -> Void
    var onPreview: (Shortcut?) -> Void
    var onCommit: (Shortcut?) -> Void

    func makeNSView(context: Context) -> ShortcutInputView { ShortcutInputView() }

    func updateNSView(_ view: ShortcutInputView, context: Context) {
        if view.actionID != actionID { view.stopRecording() }
        view.actionID = actionID
        view.shortcut = shortcut
        view.isRowSelected = selected
        view.isConflicting = conflicting
        view.isEnabled = isEnabled
        if !isEnabled { view.stopRecording() }
        view.onSelect = onSelect
        view.onPreview = onPreview
        view.onCommit = onCommit
        view.refresh()
    }

    static func dismantleNSView(_ view: ShortcutInputView, coordinator: ()) {
        view.stopRecording()
    }
}

@MainActor
final class ShortcutInputView: NSView {
    var actionID = ""
    var shortcut: Shortcut?
    var isRowSelected = false
    var isConflicting = false
    var isEnabled = true
    var onSelect: () -> Void = {}
    var onPreview: (Shortcut?) -> Void = { _ in }
    var onCommit: (Shortcut?) -> Void = { _ in }
    private let label = RecorderLabel(labelWithString: "")
    private let focusBorderLayer = CALayer()
    private var eventMonitor: Any?
    private var hovered = false
    private var tracking: NSTrackingArea?
    private var recording: Bool { window?.firstResponder === self }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(focusBorderLayer)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(windowResigned),
                                               name: NSWindow.didResignKeyNotification, object: nil)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Change shortcut")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
    }

    override var acceptsFirstResponder: Bool { isEnabled }
    override var intrinsicContentSize: NSSize {
        let size = label.intrinsicContentSize
        return NSSize(width: size.width + 20, height: size.height + 10)
    }

    override func mouseDown(with event: NSEvent) {
        onSelect()
        window?.makeFirstResponder(self)
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder(), isEnabled else { return false }
        removeMonitor()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        refresh()
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        removeMonitor()
        onPreview(nil)
        // AppKit changes window.firstResponder after this callback returns.
        refresh(isRecording: false)
        return true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { stopRecording() }
        super.viewWillMove(toWindow: newWindow)
    }

    @objc private func windowResigned(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        stopRecording()
    }

    func stopRecording() {
        if recording { window?.makeFirstResponder(nil) }
        removeMonitor()
        onPreview(nil)
        refresh(isRecording: false)
    }

    private func removeMonitor() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        switch ShortcutRecordingPolicy.outcome(for: event) {
        case .preview(let shortcut):
            onPreview(shortcut)
            return nil
        case .cancel:
            stopRecording()
            return nil
        case .traverse:
            stopRecording()
            return event
        case .clear:
            onPreview(nil)
            onCommit(nil)
            stopRecording()
            return nil
        case .rejectAndContinue:
            NSSound.beep()
            return nil
        case .rejectAndFinish:
            onPreview(nil)
            NSSound.beep()
            stopRecording()
            return nil
        case .commit(let shortcut):
            onPreview(nil)
            onCommit(shortcut)
            stopRecording()
            return nil
        case .forward:
            stopRecording()
            return event
        }
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; refresh() }
    override func mouseExited(with event: NSEvent) { hovered = false; refresh() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        focusBorderLayer.frame = bounds
        CATransaction.commit()
    }

    func refresh(isRecording: Bool? = nil) {
        let focused = isRecording ?? recording
        let dark = ShortcutRecorderPalette.usesDarkApplicationBranch(NSApp.appearance?.name)
        label.stringValue = shortcut?.display.isEmpty == false ? shortcut!.display : "---"
        let tint: NSColor = isConflicting ? .systemRed : .controlAccentColor
        // NSApp.appearance?.name is checked exactly; nil is not Dark Aqua.
        // Gray10/4/7 are dynamic named assets, independent of this explicit flag.
        label.textColor = focused ? tint : (dark ? .white.withAlphaComponent(0.8) : ShortcutRecorderPalette.gray10)
        let border: NSColor
        if focused { border = tint }
        else if hovered { border = tint.withAlphaComponent(0.4) }
        else if !dark { border = ShortcutRecorderPalette.gray4 }
        else if isRowSelected { border = .white.withAlphaComponent(0.1) }
        else { border = ShortcutRecorderPalette.gray7 }
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        // Representable updates can arrive outside AppKit's updateLayer drawing
        // context. Resolve native asset CGColors in this view's appearance.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = border.cgColor
            layer?.backgroundColor = NSColor.white.withAlphaComponent(dark ? (focused ? 0.8 : 0.1) : 1).cgColor
            focusBorderLayer.borderColor = tint.cgColor
        }
        focusBorderLayer.borderWidth = focused ? 1 : 0
        focusBorderLayer.cornerRadius = 6
        focusBorderLayer.cornerCurve = .continuous
        focusBorderLayer.opacity = 0
        updateFocusPulse(focused: focused && isEnabled)
        invalidateIntrinsicContentSize()
        setAccessibilityValue(shortcut?.display ?? "No shortcut")
        needsDisplay = true
    }

    /// Four repeating basic animations, delayed .5 s; the shared ease-out-cubic
    /// timing is (.22, 1, .36, 1).
    private func updateFocusPulse(focused: Bool) {
        focusBorderLayer.removeAllAnimations()
        guard focused, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let start = CACurrentMediaTime() + 0.5
        let timing = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        for (key, from, to) in [("transform.scale.x", 1.0, 1.175),
                                 ("transform.scale.y", 1.0, 1.4),
                                 ("opacity", 1.0, 0.0),
                                 ("cornerRadius", 6.0, 7.0)] {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = from
            animation.toValue = to
            animation.duration = 1.5
            animation.beginTime = start
            animation.timingFunction = timing
            animation.repeatDuration = .infinity
            focusBorderLayer.add(animation, forKey: key)
        }
    }

    private final class RecorderLabel: NSTextField {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
