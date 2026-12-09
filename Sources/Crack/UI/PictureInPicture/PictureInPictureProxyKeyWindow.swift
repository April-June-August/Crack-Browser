import AppKit

/// Process-shared keyboard panel, as in Arc. It is intentionally distinct from
/// both the visible PiP window and the source tab.
@MainActor
final class PictureInPictureProxyKeyWindow: NSPanel {
    static let shared = PictureInPictureProxyKeyWindow()

    private weak var activeContentWindow: NSWindow?
    private var ownerID: UUID?
    private var keyHandler: ((NSEvent) -> Bool)?
    private var keyMonitor: Any?
    private let preflightedKeyEvents = NSHashTable<NSEvent>(options: [.weakMemory, .objectPointerPersonality])

    private init() {
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        isFloatingPanel = true
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        level = .floating
        acceptsMouseMovedEvents = false
        isMovableByWindowBackground = false
        NotificationCenter.default.addObserver(self, selector: #selector(appDidResignActive),
            name: NSApplication.didResignActiveNotification, object: NSApp)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.dispatchMonitoredKeyEvent(event) == true }
            return handled ? nil : event
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeMain: Bool { true }
    override var canBecomeKey: Bool { true }

    /// The supplied handler must recheck its captured source/session and consume only keys
    /// whose action it actually handles. No key mapping is guessed.
    func bind(ownerID: UUID, contentWindow: NSWindow, keyHandler: @escaping (NSEvent) -> Bool) {
        self.ownerID = ownerID
        activeContentWindow = contentWindow
        self.keyHandler = keyHandler
    }

    /// Invoke at the content activation boundaries (inside mouseDown and accepted
    /// precision-scroll Began), not automatically on every update.
    func activate(ownerID: UUID, contentWindow: NSWindow,
                  keyHandler: @escaping (NSEvent) -> Bool) {
        bind(ownerID: ownerID, contentWindow: contentWindow, keyHandler: keyHandler)
        if !NSApplication.shared.isActive { NSApplication.shared.activate(ignoringOtherApps: true) }
        order(.above, relativeTo: 0)
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let origin = screen?.frame.origin ?? .zero
        let desired = CGRect(origin: origin, size: CGSize(width: 10, height: 10))
        if frame != desired { setFrame(desired, display: true) }
        if !contentWindow.isMainWindow {
            makeKey()
            contentWindow.makeMain()
        }
    }

    /// Old async teardown must not clear a newer presentation. Native proxy
    /// lifetime itself remains process-shared.
    func invalidate(ownerID: UUID) {
        guard self.ownerID == ownerID else { return }
        self.ownerID = nil
        activeContentWindow = nil
        keyHandler = nil
    }

    func isBound(to ownerID: UUID) -> Bool {
        self.ownerID == ownerID && activeContentWindow != nil && keyHandler != nil
    }

    /// Called by the application before AppKit's menu-equivalent stage. An
    /// unhandled event remains unhandled when the local monitor later sees the
    /// same object; it must not invoke a source callback twice.
    func preflightKeyEvent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.window === self else { return false }
        let handled = dispatchKeyEvent(event)
        preflightedKeyEvents.add(event)
        return handled
    }

    func dispatchMonitoredKeyEvent(_ event: NSEvent) -> Bool {
        if preflightedKeyEvents.contains(event) {
            preflightedKeyEvents.remove(event)
            return false
        }
        return dispatchKeyEvent(event)
    }

    /// Preserves all unhandled events. The shared monitor never consumes keys
    /// from the source browser or another application/window.
    func dispatchKeyEvent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.window === self,
              activeContentWindow != nil, ownerID != nil, let keyHandler else { return false }
        return keyHandler(event)
    }

    @objc private func appDidResignActive() { close() }
}
