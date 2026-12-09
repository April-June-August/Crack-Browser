import AppKit
import SwiftUI

/// Per-owner native host for Arc's modal item switcher. The key monitor is
/// installed only after normal shortcut dispatch has accepted the command.
@MainActor
final class TabSwitcherController {
    private final class Panel: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    private weak var ownerWindow: NSWindow?
    private let panel: NSWindow
    private let host: NSHostingView<AnyView>
    private let bindings: () -> (forward: Shortcut?, backward: Shortcut?)
    private let onComplete: (UUID?, Bool) -> Void
    private let onClose: (UUID) -> Void
    private var palette: SpacePalette
    private var presentationTimer: Timer?
    private var eventMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var preparingPresentation = false
    private(set) var session: TabSwitcherSession
    private(set) var items: [TabSwitcherItem]
    private(set) var isActive = true
    var isVisible: Bool { panel.isVisible }
    var panelFrame: NSRect { panel.frame }
    #if CRACK_SIDEBAR_LAB
    var testingPanelDiagnostics: [String: Any] {
        ["windowNumber": panel.windowNumber, "level": panel.level.rawValue,
         "x": panel.frame.minX, "y": panel.frame.minY,
         "width": panel.frame.width, "height": panel.frame.height]
    }
    #endif

    init(ownerWindow: NSWindow, items: [TabSwitcherItem], focusedItemID: UUID?,
         requestedAt: Date, palette: SpacePalette,
         bindings: @escaping () -> (forward: Shortcut?, backward: Shortcut?),
         onComplete: @escaping (UUID?, Bool) -> Void, onClose: @escaping (UUID) -> Void) {
        self.ownerWindow = ownerWindow
        self.items = items
        self.palette = palette
        self.bindings = bindings
        self.onComplete = onComplete
        self.onClose = onClose
        session = TabSwitcherSession(entries: items.map { .init(id: $0.id, isHidden: $0.isHidden) },
            focusedItemID: focusedItemID, requestedAt: requestedAt.timeIntervalSinceReferenceDate)
        panel = Panel(contentRect: .zero, styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: 3)
        panel.hasShadow = false
        panel.isRestorable = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.setAccessibilityIdentifier("tabSwitcher")
        host = NSHostingView(rootView: AnyView(EmptyView()))
        panel.contentView = host
    }

    func start() {
        guard isActive, eventMonitor == nil else { return }
        let shortcuts = bindings()
        // Arc reads class/global flags, including for menu/programmatic entry.
        guard TabSwitcherInput.waitsForModifierRelease(modifiers: NSEvent.modifierFlags,
            forward: shortcuts.forward, backward: shortcuts.backward) else { finish(select: true); return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.isActive else { return event }
            return self.handle(event) ? nil : event
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(select: false) }
        })
        if let ownerWindow {
            for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
                observers.append(center.addObserver(forName: name, object: ownerWindow, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.reposition() }
                })
            }
            observers.append(center.addObserver(forName: NSWindow.willCloseNotification,
                                                object: ownerWindow, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish(select: false) }
            })
        }
        let remaining = TabSwitcherInput.remainingDelay(requestedAt: session.requestedAt,
            now: Date.timeIntervalSinceReferenceDate)
        if remaining == 0 { present() }
        else {
            presentationTimer = Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.present() }
            }
        }
    }

    /// Also called by the CEF adapter if an engine callback is delivered
    /// directly rather than through NSApplication's local monitor.
    @discardableResult
    func handle(_ event: NSEvent) -> Bool {
        guard isActive else { return false }
        let shortcuts = bindings()
        switch TabSwitcherInput.action(for: event, forward: shortcuts.forward, backward: shortcuts.backward) {
        case .next: session.move(forward: true); render()
        case .previous: session.move(forward: false); render()
        case .cancel: finish(select: false)
        case .finish: finish(select: true)
        case .closeFocused: if let id = session.focusedItemID { onClose(id) }
        case .swallow: break
        case .pass: return false
        }
        return true
    }

    func update(items: [TabSwitcherItem], palette: SpacePalette) {
        guard isActive else { return }
        self.items = items
        self.palette = palette
        session.entries = items.map { .init(id: $0.id, isHidden: $0.isHidden) }
        render()
    }

    func rebuild(items: [TabSwitcherItem], focusedItemID: UUID?, palette: SpacePalette) {
        guard isActive else { return }
        self.items = items
        self.palette = palette
        session.rebuild(entries: items.map { .init(id: $0.id, isHidden: $0.isHidden) },
                        focusedItemID: focusedItemID)
        render()
    }

    func updateSnapshot(tabID: UUID, image: NSImage) {
        guard isActive else { return }
        for index in items.indices {
            for component in items[index].components.indices where items[index].components[component].id == tabID {
                items[index].components[component].snapshot = image
                items[index].components[component].templateTitle = nil
            }
        }
        render()
    }

    func cancel() { finish(select: false) }

    func advance(forward: Bool) {
        guard isActive else { return }
        session.move(forward: forward)
        render()
    }

    private func present() {
        guard isActive, let ownerWindow else { return }
        presentationTimer?.invalidate()
        presentationTimer = nil
        preparingPresentation = true
        render()
        ownerWindow.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        guard isActive else { preparingPresentation = false; return }
        session.present()
        preparingPresentation = false
    }

    private func render() {
        guard isActive, session.isPresented || preparingPresentation else { return }
        reposition()
        host.rootView = AnyView(TabSwitcherView(items: items, focusedItemID: session.focusedItemID,
            palette: palette, viewportWidth: max(0, panel.frame.width
                - TabSwitcherLayout.shadowInsets.left - TabSwitcherLayout.shadowInsets.right),
            onHover: { [weak self] id in
                guard let self, self.isActive else { return }
                self.session.hover(id)
                self.render()
            }, onClick: { [weak self] id in
                guard let self, self.isActive else { return }
                self.session.hover(id)
                self.finish(select: true)
            }).focusEffectDisabled())
    }

    private func reposition() {
        guard session.isPresented || preparingPresentation, let ownerWindow else { return }
        let size = TabSwitcherLayout.panelSize(itemCount: TabSwitcherLayout.viewportItemCount(items))
        var frame = NSRect(x: ownerWindow.frame.midX - size.width / 2,
                           y: ownerWindow.frame.midY - size.height / 2, width: size.width, height: size.height)
        if let screen = ownerWindow.screen {
            let available = screen.visibleFrame.insetBy(dx: 40, dy: 40)
            // Arc clamps origin using the requested size before reducing size.
            frame.origin.x = max(min(frame.minX, available.maxX - size.width), available.minX)
            frame.origin.y = max(min(frame.minY, available.maxY - size.height), available.minY)
            frame.size.width = min(size.width, available.width)
            frame.size.height = min(size.height, available.height)
        }
        panel.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    private func finish(select: Bool) {
        guard isActive else { return }
        isActive = false
        presentationTimer?.invalidate()
        presentationTimer = nil
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor); self.eventMonitor = nil }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        panel.close()
        onComplete(session.focusedItemID, select)
    }
}
