import AppKit
import SwiftUI

/// A background belongs to an active window if that window, or an ancestor,
/// is key or main. ControlActiveState is not equivalent: a Chromium child can
/// own the keyboard while the surrounding browser remains the main document
/// window.
@MainActor
final class WindowThemeActivity: ObservableObject {
    @Published private(set) var isActive = true
    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []

    init() {
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    static func isActive(_ window: NSWindow?) -> Bool {
        var ancestor = window
        while let candidate = ancestor {
            if candidate.isKeyWindow || candidate.isMainWindow { return true }
            ancestor = candidate.parent
        }
        return false
    }

    func attach(to window: NSWindow?) {
        self.window = window
        refresh()
    }

    func refresh() {
        let active = Self.isActive(window)
        if active != isActive { isActive = active }
    }
}

private struct WindowThemeActiveKey: EnvironmentKey {
    static let defaultValue = true
}
extension EnvironmentValues {
    var windowThemeActive: Bool {
        get { self[WindowThemeActiveKey.self] }
        set { self[WindowThemeActiveKey.self] = newValue }
    }
}

struct WindowThemeActivityAttachment: NSViewRepresentable {
    let activity: WindowThemeActivity
    func makeNSView(context: Context) -> Attachment { Attachment(activity: activity) }
    func updateNSView(_ view: Attachment, context: Context) { view.updateWindow() }

    final class Attachment: NSView {
        let activity: WindowThemeActivity
        init(activity: WindowThemeActivity) { self.activity = activity; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateWindow()
        }
        func updateWindow() {
            // Avoid publishing ObservableObject changes in a SwiftUI view update.
            // A floating panel can also be reattached to a parent without its
            // content view changing windows, so refresh after root-view updates.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.activity.attach(to: self.window)
            }
        }
    }
}

/// Arc's translucent window background. The system material supplies the
/// tint, blur and inactive fallback beneath the gradient. A bare
/// CABackdropLayer cannot replace this material stack.
final class WindowThemeBackdrop: NSVisualEffectView {
    struct Configuration: Equatable {
        var vibrant: Bool
        var dark: Bool
        var style: String?

        var material: NSVisualEffectView.Material {
            let raw: Int
            switch style {
            case "light": raw = 1
            case "dark": raw = 2
            case "auto": raw = 12
            default: raw = dark ? 2 : 1
            }
            return NSVisualEffectView.Material(rawValue: raw) ?? .underWindowBackground
        }
    }

    private(set) var transitionForeground: NSVisualEffectView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        blendingMode = .behindWindow
        state = .followsWindowActiveState
        isEmphasized = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(vibrant: Bool, dark: Bool, style: String?) {
        isHidden = !vibrant
        // Raw values 1 and 2 are Arc's intentionally appearance-specific legacy
        // materials; 12 is its automatic style. Keep them rather than substituting
        // a modern semantic material with different tint/opacity behavior.
        material = Configuration(vibrant: vibrant, dark: dark, style: style).material
        appearance = nil
        transitionForeground?.isHidden = true
    }

    /// Arc keeps the source material in its background frame and places the
    /// destination material over it at the pager's progress. Equal materials
    /// share the one background frame. The child effect is Crack's frame-hosting
    /// adaptation; both effects sample behind the same browser window.
    func configureTransition(from: Configuration, to: Configuration, progress: Double) {
        let progress = min(1, max(0, progress))
        if progress <= 0 || from == to {
            configure(vibrant: from.vibrant, dark: from.dark, style: from.style)
            return
        }
        if progress >= 1 {
            configure(vibrant: to.vibrant, dark: to.dark, style: to.style)
            return
        }
        material = from.material
        appearance = nil
        isHidden = !from.vibrant && !to.vibrant
        guard from.material != to.material else {
            transitionForeground?.isHidden = true
            return
        }
        let foreground: NSVisualEffectView
        if let existing = transitionForeground {
            foreground = existing
        } else {
            foreground = NSVisualEffectView(frame: bounds)
            foreground.autoresizingMask = [.width, .height]
            foreground.blendingMode = .behindWindow
            foreground.state = .followsWindowActiveState
            foreground.isEmphasized = true
            addSubview(foreground)
            transitionForeground = foreground
        }
        foreground.frame = bounds
        foreground.material = to.material
        foreground.appearance = nil
        foreground.alphaValue = progress
        foreground.isHidden = false
    }
}
