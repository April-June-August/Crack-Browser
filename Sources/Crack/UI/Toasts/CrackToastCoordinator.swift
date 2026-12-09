import AppKit
import SwiftUI

/// Own one instance per browser window. All supported toast types share the
/// reducer's replacement policy, native host and animation lifecycle. Only the
/// shortcut branch accepts acknowledged, engine-consumed input.
@MainActor
final class CrackToastCoordinator {
    typealias Payload = ConsumedShortcutToastPayload
    typealias Result = ConsumedShortcutQueue<ObjectIdentifier>.Result

    private final class Entry {
        let id: UUID
        let content: CrackToastContent
        let window: NSWindow
        let lifecycle: CrackToastLifecycle
        let activate: (() -> Void)?
        let windowScoped: Bool
        var removedFromState = false
        init(id: UUID, content: CrackToastContent, window: NSWindow, lifecycle: CrackToastLifecycle,
             windowScoped: Bool, activate: (() -> Void)? = nil) {
            self.id = id
            self.content = content
            self.window = window
            self.lifecycle = lifecycle
            self.windowScoped = windowScoped
            self.activate = activate
        }
    }

    private weak var ownerWindow: NSWindow?
    private weak var contentAnchor: NSView?
    private var theme: SpaceTheme
    private let contentPanelHeight: () -> CGFloat
    private let currentPayload: (NSMenuItem) -> Payload?
    private let performAction: (NSMenuItem) -> Void
    private let editShortcut: (String) -> Void
    private var queue = ConsumedShortcutQueue<ObjectIdentifier>()
    // Retain the queued menu object while its identifier is stored. This also
    // prevents a deallocated object's address from becoming another menu's ID.
    private var queuedMenuItem: NSMenuItem?
    private var entries: [UUID: Entry] = [:]
    private var scrollMonitor: Any?
    private var observers: [NSObjectProtocol] = []

    /// `currentPayload` must reconstruct the *current* menu title/binding. It is
    /// intentionally supplied by the menu owner, rather than cached here.
    init(ownerWindow: NSWindow, contentAnchor: NSView, theme: SpaceTheme,
         contentPanelHeight: @escaping () -> CGFloat = { 0 },
         currentPayload: @escaping (NSMenuItem) -> Payload?,
         performAction: @escaping (NSMenuItem) -> Void,
         editShortcut: @escaping (String) -> Void) {
        self.ownerWindow = ownerWindow
        self.contentAnchor = contentAnchor
        self.theme = theme
        self.contentPanelHeight = contentPanelHeight
        self.currentPayload = currentPayload
        self.performAction = performAction
        self.editShortcut = editShortcut
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification,
                                             object: ownerWindow, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidate() }
        })
    }

    /// This transports a real ACK already checked by the owner. The enabled
    /// value is the Arc-compatible snapshot taken before menu.update().
    @discardableResult
    func acknowledgedConsumed(menuItem: NSMenuItem, payload: Payload,
                              priority: KeyBindingPriority, isRawKeyDown: Bool,
                              hasModifiers: Bool, enabled: Bool, eligible: Bool = true) -> Result {
        guard ownerWindow != nil, contentAnchor?.window != nil else { return .ignore }
        let result = queue.acknowledgedConsumed(menuItem: ObjectIdentifier(menuItem), priority: priority,
            isRawKeyDown: isRawKeyDown, hasModifiers: hasModifiers, enabled: enabled, eligible: eligible)
        switch result {
        case .ignore:
            break
        case .showPrompt:
            queuedMenuItem = menuItem
            show(.consumedShortcut(payload))
        case .performAction:
            queuedMenuItem = nil
            // Arc's effect holds a weak menu reference and dispatches later.
            // It does not itself remove the toast on the second press.
            DispatchQueue.main.async { [weak self, weak menuItem] in
                guard let self, let menuItem else { return }
                self.performAction(menuItem)
            }
        }
        return result
    }

    /// Select the source for a subsequent new prompt. Arc stores location's
    /// WindowContentID per toast: a second ACK from another pane must not move
    /// an existing toast to that pane.
    func update(contentAnchor: NSView, theme: SpaceTheme) {
        self.contentAnchor = contentAnchor
        update(theme: theme)
    }

    /// Redraw the visible toasts in the new theme. Their frames stay where
    /// they were shown.
    func update(theme: SpaceTheme) {
        self.theme = theme
        for entry in entries.values { installContent(in: entry) }
    }

    /// Equivalent to the reducer's removeAllToasts event. Ordinary key presses
    /// do not automatically call this; callers must preserve that distinction.
    func removeAllToasts() {
        for entry in Array(entries.values) { removeFromState(entry) }
    }

    /// Owner destruction is immediate resource cleanup, not another user-facing
    /// dismissal animation. AppKit cannot retain an orphaned child host.
    func invalidate() {
        for entry in entries.values {
            entry.window.parent?.removeChildWindow(entry.window)
            entry.window.orderOut(nil)
            entry.window.close()
        }
        entries.removeAll()
        queue = ConsumedShortcutQueue()
        queuedMenuItem = nil
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor); self.scrollMonitor = nil }
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        ownerWindow = nil
        contentAnchor = nil
    }

    /// WindowViewController.ToastLayoutDelegate in the normal `spaces` layout:
    /// use the upper half of contentContainerView after subtracting an active
    /// content panel's height. This is the host frame, not the toast card size.
    static func hostFrame(contentScreenRect: NSRect, contentPanelHeight: CGFloat = 0) -> NSRect {
        let halfHeight = (contentScreenRect.height - contentPanelHeight) * 0.5
        return NSRect(x: contentScreenRect.minX, y: contentScreenRect.minY + halfHeight,
                      width: contentScreenRect.width, height: halfHeight)
    }

    /// Arc's separate fallback when no content-specific frame is supplied
    /// (including the `home` layout). Browser-content callers use hostFrame.
    static func fallbackHostFrame(windowScreenRect: NSRect) -> NSRect {
        NSRect(x: windowScreenRect.maxX - 600, y: windowScreenRect.maxY - 600, width: 600, height: 600)
    }

    #if CRACK_SIDEBAR_LAB
    var testingHostWindows: [NSWindow] { entries.values.map(\.window) }
    var testingQueuedMenuItem: NSMenuItem? { queuedMenuItem }
    var testingActiveToastCount: Int { entries.values.filter { !$0.removedFromState }.count }
    var testingActiveContents: [CrackToastContent] { entries.values.filter { !$0.removedFromState }.map(\.content) }
    #endif

    func show(_ content: CrackToastContent, activate: (() -> Void)? = nil) {
        guard let ownerWindow, let contentAnchor,
              let contentScreenRect = contentScreenRect(for: contentAnchor) else { return }
        show(content, ownerWindow: ownerWindow, windowScoped: false,
             frame: Self.hostFrame(contentScreenRect: contentScreenRect, contentPanelHeight: contentPanelHeight()),
             activate: activate)
    }

    /// Arc WindowToast.Location.window has no WindowContentID or content
    /// frame. Keep the host attached to the owning window, including while
    /// deletion retires and replaces that window's selected content.
    func showWindowToast(_ content: CrackToastContent, activate: (() -> Void)? = nil) {
        guard let ownerWindow else { return }
        show(content, ownerWindow: ownerWindow, windowScoped: true,
             frame: Self.fallbackHostFrame(windowScreenRect: ownerWindow.frame), activate: activate)
    }

    /// Remove every toast the predicate accepts, like a reducer event.
    func removeToasts(where matches: (CrackToastContent) -> Bool) {
        for entry in Array(entries.values) where matches(entry.content) { removeFromState(entry) }
    }

    /// The host's frame is set once, here. Like Arc's, it is a child window
    /// that AppKit carries along when the owner moves, but it is not laid out
    /// again when the owner or the page resizes, for example when the window
    /// leaves fullscreen while the toast is still visible.
    private func show(_ content: CrackToastContent, ownerWindow: NSWindow,
                      windowScoped: Bool, frame: NSRect, activate: (() -> Void)?) {
        let id = UUID()
        let window = ConsumedShortcutToastWindow(contentRect: frame,
                                                 styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        let lifecycle = CrackToastLifecycle(onDismiss: {}, onRemove: { [weak self] in
            self?.finishRemoval(id)
        })
        // A toast with an action is removed when it is clicked.
        var tap = activate
        if let activate, content.removesWhenActivated {
            tap = { [weak self] in
                if let self, let entry = self.entries[id] { self.removeFromState(entry) }
                activate()
            }
        }
        let entry = Entry(id: id, content: content, window: window, lifecycle: lifecycle,
                          windowScoped: windowScoped, activate: tap)
        // Showing a toast appends the new ID before removing every other ID. Old
        // windows may animate out while the new window enters, but their
        // business-state removals happen now.
        entries[id] = entry
        installContent(in: entry)
        ownerWindow.addChildWindow(window, ordered: .above)
        // Installing the hosting controller sizes the window to the hosting
        // view, which is still empty at this point; place the host after it.
        window.setFrame(frame, display: false)
        window.orderFront(nil)
        for previous in Array(entries.values) where previous.id != id { removeFromState(previous) }
        installScrollMonitorIfNeeded()
    }

    private func installContent(in entry: Entry) {
        let actionID = entry.content.shortcut?.actionID
        let edit: (() -> Void)? = actionID.map { id in
            { [weak self] in self?.editShortcut(id) }
        }
        let view = CrackToastView(lifecycle: entry.lifecycle,
            content: entry.content,
            theme: theme, editShortcut: edit, activate: entry.activate, windowScoped: entry.windowScoped)
            .frame(width: entry.window.frame.width, height: entry.window.frame.height, alignment: .topTrailing)
        // Keep the hosting controller when updating theme so SwiftUI preserves
        // accessory appearance/hover state and doesn't restart the lifecycle.
        if let controller = entry.window.contentViewController as? NSHostingController<AnyView> {
            controller.rootView = AnyView(view.focusEffectDisabled())
        } else {
            entry.window.contentViewController = NSHostingController(rootView: AnyView(view.focusEffectDisabled()))
        }
    }

    private func removeFromState(_ entry: Entry) {
        guard !entry.removedFromState else { return }
        entry.removedFromState = true
        clearQueueIfMatching(entry.content)
        entry.lifecycle.dismiss()
    }

    private func finishRemoval(_ id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        entry.window.close()
        entry.window.parent?.removeChildWindow(entry.window)
        // The timer/gesture path delivers its reducer event only after the
        // one-second close callback. Explicit removeToast already did it.
        if !entry.removedFromState { clearQueueIfMatching(entry.content) }
        if entries.isEmpty, let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
    }

    private func clearQueueIfMatching(_ content: CrackToastContent) {
        guard let removed = content.shortcut else { return }
        let matches = queuedMenuItem.flatMap(currentPayload) == removed
        queue.promptRemoved(matchesQueuedShortcut: matches)
        if queue.queuedMenuItem == nil { queuedMenuItem = nil }
    }

    private func contentScreenRect(for contentAnchor: NSView?) -> NSRect? {
        guard let contentAnchor, let window = contentAnchor.window else { return nil }
        return window.convertToScreen(contentAnchor.convert(contentAnchor.bounds, to: nil))
    }

    private func installScrollMonitorIfNeeded() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated {
                // Arc's scroll stream observes but does not consume the event.
                // Each lifecycle filters it through its own hover state.
                self?.entries.values.forEach { $0.lifecycle.scrollObserved() }
            }
            return event
        }
    }

    deinit {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        for token in observers { NotificationCenter.default.removeObserver(token) }
        // The owner normally calls invalidate via willClose. Also release
        // children if a coordinator is replaced while its owner stays alive.
        let windows = entries.values.map(\.window)
        DispatchQueue.main.async {
            for window in windows {
                window.parent?.removeChildWindow(window)
                window.orderOut(nil)
                window.close()
            }
        }
    }
}

/// Arc's toast window overrides. The host is deliberately allowed beyond the
/// screen edge; constraining it moves its top-right toast away from the
/// requested content anchor.
private final class ConsumedShortcutToastWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
