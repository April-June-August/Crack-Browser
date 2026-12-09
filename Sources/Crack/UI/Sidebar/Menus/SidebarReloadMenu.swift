import AppKit
import SwiftUI

/// The developer reload options are an AppKit context menu anchored to the
/// arrow's actual mouse-up event, as in BrowserNavigationButtons.
struct SidebarReloadMenu: NSViewRepresentable {
    let mode: DeveloperReloadMode?
    let palette: SpacePalette
    var enabled = true
    let performAction: (String) -> Void
    @Environment(KeyBindingRegistry.self) private var bindings

    func makeCoordinator() -> SidebarReloadMenuCoordinator { SidebarReloadMenuCoordinator() }

    func makeNSView(context: Context) -> SidebarReloadOptionsControl {
        let view = SidebarReloadOptionsControl()
        view.controller = context.coordinator
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SidebarReloadOptionsControl,
                      context: Context) -> CGSize? {
        // AppKit's image-driven fittingSize exceeds Arc's native size; the SwiftUI
        // bridge must preserve the control's 14 × 32 size.
        nsView.intrinsicContentSize
    }

    func updateNSView(_ view: SidebarReloadOptionsControl, context: Context) {
        context.coordinator.mode = mode
        context.coordinator.reloadShortcut = bindings.validShortcut(for: "reload")
        context.coordinator.forceReloadShortcut = bindings.validShortcut(for: "hardReload")
        context.coordinator.performAction = performAction
        view.isEnabled = enabled
        view.isDark = palette.isDark
        view.setArcTooltip("Refresh options", palette: palette)
        view.needsDisplay = true
    }

    static func dismantleNSView(_ view: SidebarReloadOptionsControl, coordinator: SidebarReloadMenuCoordinator) {
        view.controller = nil
        coordinator.performAction = nil
    }
}

@MainActor final class SidebarReloadMenuCoordinator: NSObject {
    var mode: DeveloperReloadMode?
    var reloadShortcut: Shortcut?
    var forceReloadShortcut: Shortcut?
    var performAction: ((String) -> Void)?

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        add("Reload", action: "selectReloadMode", shortcut: reloadShortcut,
            checked: mode == .reload, to: menu)
        add("Refresh (Ignore Cache)", action: "selectForceReloadMode", shortcut: forceReloadShortcut,
            checked: mode == .forceReload, to: menu)
        menu.addItem(.separator())
        add("Clear Cookies and Refresh", action: "clearCookies", to: menu)
        return menu
    }

    private func add(_ title: String, action: String, shortcut: Shortcut? = nil,
                     checked: Bool = false, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: #selector(selectItem(_:)), keyEquivalent: shortcut?.key ?? "")
        item.keyEquivalentModifierMask = shortcut?.flags ?? []
        item.target = self
        item.representedObject = action
        item.state = checked ? .on : .off
        menu.addItem(item)
    }

    @objc private func selectItem(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? String else { return }
        performAction?(action)
    }
}

/// Arc's separate WindowControlButton has an unconfigured chevron.down image
/// in an NSImageView pinned 1.5 pt from each side, a 14 × 32 pt target, and a
/// 6 pt layer radius. Its hover background remains GrayA4 while pressed.
@MainActor final class SidebarReloadOptionsControl: NSControl {
    weak var controller: SidebarReloadMenuCoordinator? {
        didSet {
            if controller == nil { cancelMouseGesture() }
            else { refreshWindowDragLease() }
        }
    }
    var isDark = false
    private let imageView = SidebarReloadOptionsImageView()
    private var tracking: NSTrackingArea?
    private var hovered = false
    private var pressed = false
    private var gestureActive = false
    private var gestureCancelled = false
    private weak var leasedWindow: NSWindow?
    private var leaseObservers: [NSObjectProtocol] = []
    private var windowClosing = false
    private var refreshingLease = false
    private var diagnosticMonitor: Any?
    private var diagnosticMoveObserver: NSObjectProtocol?
    private var diagnosticGesture = false
    private var diagnosticDragCount = 0

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 14, height: 32) }
    override var isEnabled: Bool {
        didSet {
            if isEnabled { refreshWindowDragLease() }
            else { cancelMouseGesture() }
        }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        imageView.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.setAccessibilityElement(false)
        addSubview(imageView)
        NSLayoutConstraint.activate([
            // SwiftUI assigns the outer frame directly. Supply AppKit's
            // native fixed width too, so its child constraints compress the
            // default symbol into the 1.5 pt insets instead of overflowing.
            widthAnchor.constraint(equalToConstant: 14),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1.5),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1.5),
            imageView.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Refresh options button")
        setAccessibilityIdentifier("navigationBarReloadOptionsButton")
    }

    required init?(coder: NSCoder) { return nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        cancelMouseGesture()
        leaseObservers.forEach { NotificationCenter.default.removeObserver($0) }
        leaseObservers.removeAll()
        stopDiagnostics()
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowClosing = false
        installLeaseObservers()
        refreshWindowDragLease()
        // SwiftUI may attach this view before its final frame is assigned.
        DispatchQueue.main.async { [weak self] in self?.refreshWindowDragLease() }
        guard SidebarReloadArrowTrace.enabled, let window else { return }
        diagnosticMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self, weak window] event in
            MainActor.assumeIsolated {
                guard let self, let window, event.window === window else { return event }
                if event.type == .leftMouseDown {
                    self.diagnosticGesture = self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                    self.diagnosticDragCount = 0
                }
                if self.diagnosticGesture {
                    self.diagnosticDragCount += event.type == .leftMouseDragged ? 1 : 0
                    if event.type != .leftMouseDragged || self.diagnosticDragCount <= 3 {
                        SidebarReloadArrowTrace.record("monitor.\(event.type)", control: self, event: event,
                                                       includeHit: event.type != .leftMouseDragged)
                    }
                    if event.type == .leftMouseUp { self.diagnosticGesture = false }
                }
                return event
            }
        }
        diagnosticMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                SidebarReloadArrowTrace.record("window.didMove", control: self, captureStack: true)
            }
        }
        SidebarReloadArrowTrace.record("trace.installed", control: self, includeHit: true)
    }

    override func viewDidHide() {
        super.viewDidHide()
        cancelMouseGesture()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        refreshWindowDragLease()
    }

    private func stopDiagnostics() {
        if let diagnosticMonitor { NSEvent.removeMonitor(diagnosticMonitor); self.diagnosticMonitor = nil }
        if let diagnosticMoveObserver {
            NotificationCenter.default.removeObserver(diagnosticMoveObserver)
            self.diagnosticMoveObserver = nil
        }
        diagnosticGesture = false
    }

    private func installLeaseObservers() {
        guard let window else { return }
        for name in [NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification,
                     NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didBecomeMainNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.didUpdateNotification, NSWindow.didMoveNotification] {
            leaseObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if note.name == NSWindow.willCloseNotification { self.windowClosing = true }
                    if note.name == NSWindow.willCloseNotification || note.name == NSWindow.willMiniaturizeNotification {
                        self.cancelMouseGesture()
                    } else { self.refreshWindowDragLease() }
                }
            })
        }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didUnhideNotification,
                     NSApplication.didResignActiveNotification, NSApplication.didHideNotification] {
            leaseObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if note.name == NSApplication.didResignActiveNotification || note.name == NSApplication.didHideNotification {
                        self.cancelMouseGesture()
                    } else { self.refreshWindowDragLease() }
                }
            })
        }
    }

    private func cancelMouseGesture() {
        let visualChanged = gestureActive || pressed || hovered
        if gestureActive { gestureCancelled = true }
        gestureActive = false
        pressed = false
        hovered = false
        releaseWindowDragLease()
        if visualChanged { needsDisplay = true }
    }

    private func releaseWindowDragLease() {
        guard let leasedWindow else { return }
        self.leasedWindow = nil
        SidebarReloadWindowDragLease.release(owner: self, window: leasedWindow)
        SidebarReloadArrowTrace.record("hover.lease.release", control: self)
    }

    private func refreshWindowDragLease() {
        guard !refreshingLease else { return }
        refreshingLease = true
        defer { refreshingLease = false }
        guard let window, !windowClosing, window.isVisible, !window.isMiniaturized,
              !isHiddenOrHasHiddenAncestor, isEnabled, controller != nil,
              NSApp?.isActive == true, NSApp?.isHidden != true else {
            cancelMouseGesture()
            return
        }
        let point = window.mouseLocationOutsideOfEventStream
        let local = convert(point, from: nil)
        guard let content = window.contentView else { cancelMouseGesture(); return }
        var hit = content.hitTest(content.convert(point, from: nil))
        var isActualHit = false
        while let current = hit {
            if current === self { isActualHit = true; break }
            hit = current.superview
        }
        let inside = bounds.contains(local) && visibleRect.contains(local) && isActualHit
        guard gestureActive || inside else { releaseWindowDragLease(); return }
        if leasedWindow !== window {
            releaseWindowDragLease()
            leasedWindow = window
            SidebarReloadWindowDragLease.acquire(owner: self, window: window)
            SidebarReloadArrowTrace.record("hover.lease.acquire", control: self, includeHit: true)
        } else if window.isMovable {
            SidebarReloadWindowDragLease.acquire(owner: self, window: window)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(next)
        tracking = next
        refreshWindowDragLease()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true; needsDisplay = true
        refreshWindowDragLease()
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false; needsDisplay = true
        if !gestureActive { releaseWindowDragLease() }
    }

    override func updateLayer() {
        layer?.cornerRadius = 6
        layer?.masksToBounds = false
        let gray: CGFloat = isDark ? 1 : 0
        let hoverAlpha = CGFloat(Float(isDark ? 0.077 : 0.071))
        layer?.backgroundColor = hovered && isEnabled
            ? NSColor(calibratedWhite: gray, alpha: hoverAlpha).cgColor : NSColor.clear.cgColor
        let foreground = pressed ? (isDark ? 0.923 : 0.91) : (isDark ? 0.592 : 0.565)
        imageView.contentTintColor = NSColor(calibratedWhite: gray, alpha: CGFloat(Float(foreground)))
        imageView.alphaValue = isEnabled ? 1 : 0.2
    }

    override func mouseDown(with event: NSEvent) {
        SidebarReloadArrowTrace.record("control.mouseDown", control: self, event: event,
                                       includeHit: true, captureStack: true)
        // WindowControlButton routes Control-click to onRightClick, which the
        // reload arrow does not set. Ordinary down only begins its press state.
        guard isEnabled else { super.mouseDown(with: event); return }
        gestureCancelled = false
        gestureActive = true
        refreshWindowDragLease()
        defer {
            gestureActive = false
            pressed = false
            if let window, window.isVisible, NSApp?.isActive == true {
                hovered = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
            } else {
                hovered = false
            }
            needsDisplay = true
            refreshWindowDragLease()
            SidebarReloadArrowTrace.record("control.mouseDown.return", control: self, event: event, includeHit: true)
        }
        if !event.modifierFlags.contains(.control) {
            pressed = true
            needsDisplay = true
        }
        guard let window else { return }
        // Consume this represented control's gesture synchronously, as a
        // native button does. Returning after down lets the SwiftUI/titlebar
        // bridge turn a later drag into a background-window move. Keep the
        // real release event and the inside/cancel decision below.
        while gestureActive, self.window === window, window.isVisible, NSApp?.isActive == true,
              isEnabled, controller != nil {
            guard let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                              until: Date(timeIntervalSinceNow: 0.1),
                                              inMode: .eventTracking, dequeue: true) else {
                // Only an actual up event may commit. If it was lost after
                // release, leave tracking without opening a menu.
                if NSEvent.pressedMouseButtons & 1 == 0 { break }
                continue
            }
            guard next.windowNumber == window.windowNumber else {
                NSApp?.postEvent(next, atStart: true)
                break
            }
            guard gestureActive, self.window === window, window.isVisible, NSApp?.isActive == true,
                  isEnabled, controller != nil else { break }
            if next.type == .leftMouseUp {
                SidebarReloadArrowTrace.record("tracking.mouseUp", control: self, event: next, includeHit: true)
            }
            // Tracking owns these events instead of the host; maintain the
            // same enter/exit hover state while the pointer is held.
            hovered = bounds.contains(convert(next.locationInWindow, from: nil))
            needsDisplay = true
            if next.type == .leftMouseUp {
                mouseUp(with: next)
                break
            }
            mouseDragged(with: next)
        }
    }

    override func mouseDragged(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        SidebarReloadArrowTrace.record("control.mouseUp", control: self, event: event, includeHit: true)
        pressed = false
        let wasCancelled = gestureCancelled
        gestureCancelled = false
        gestureActive = false
        needsDisplay = true
        refreshWindowDragLease()
        guard !wasCancelled else { return }
        guard isEnabled, !event.modifierFlags.contains(.control) else {
            super.mouseUp(with: event)
            return
        }
        guard bounds.contains(convert(event.locationInWindow, from: nil)), let controller else { return }
        defer {
            if let window {
                hovered = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
            }
            needsDisplay = true
        }
        NSMenu.popUpContextMenu(controller.makeMenu(), with: event, for: self)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let controller else { return false }
        // AX has no physical mouse-up event. Keep its fallback anchored to
        // the same view rather than synthesizing an unrelated event.
        controller.makeMenu().popUp(positioning: nil, at: NSPoint(x: bounds.minX, y: bounds.maxY), in: self)
        return true
    }
}

/// Crack's represented NSControl owns mouse input; its decorative child must not
/// intercept the press/release sequence used to anchor the native context menu.
private final class SidebarReloadOptionsImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A represented control can overlap its replacement during SwiftUI updates.
/// Share one captured native policy per window until its last owner leaves.
@MainActor private enum SidebarReloadWindowDragLease {
    private final class Entry {
        weak var window: NSWindow?
        let wasMovable: Bool
        var owners: Set<ObjectIdentifier> = []
        init(window: NSWindow) { self.window = window; wasMovable = window.isMovable }
    }
    private static var entries: [ObjectIdentifier: Entry] = [:]

    static func acquire(owner: NSView, window: NSWindow) {
        entries = entries.filter { $0.value.window != nil }
        let key = ObjectIdentifier(window)
        let entry = entries[key] ?? Entry(window: window)
        entry.owners.insert(ObjectIdentifier(owner))
        entries[key] = entry
        if window.isMovable { window.isMovable = false }
    }

    static func release(owner: NSView, window: NSWindow) {
        let key = ObjectIdentifier(window)
        guard let entry = entries[key], entry.window === window else { return }
        entry.owners.remove(ObjectIdentifier(owner))
        if entry.owners.isEmpty {
            entries.removeValue(forKey: key)
            window.isMovable = entry.wasMovable
        }
    }
}

/// Opt-in isolated-build diagnostics only. No titles, URLs or input text are
/// recorded, and the monitor never changes or consumes an event.
@MainActor private enum SidebarReloadArrowTrace {
    static let enabled: Bool = {
        let environment = ProcessInfo.processInfo.environment
        return environment["CRACK_NAV_ARROW_TRACE"] == "1"
            && (environment["CRACK_DATA_DIR"] != nil
                || Bundle.main.object(forInfoDictionaryKey: "CRACKIsolatedDataSubdirectory") != nil)
    }()
    private static var sequence = 0

    static func record(_ phase: String, control: SidebarReloadOptionsControl, event: NSEvent? = nil,
                       includeHit: Bool = false, captureStack: Bool = false) {
        guard enabled, sequence < 256 else { return }
        sequence += 1
        let window = control.window
        var entry: [String: Any] = [
            "sequence": sequence, "phase": phase,
            "uptime": ProcessInfo.processInfo.systemUptime,
            "windowClass": window.map { String(describing: type(of: $0)) } ?? "nil",
            "windowNumber": window?.windowNumber ?? -1,
            "windowID": window?.identifier?.rawValue ?? "nil",
            "windowFrame": window.map { NSStringFromRect($0.frame) } ?? "nil",
            "windowIsMovable": window?.isMovable ?? false,
            "windowIsMovableByBackground": window?.isMovableByWindowBackground ?? false,
            "windowVisible": window?.isVisible ?? false,
            "appActive": NSApp?.isActive ?? false,
            "controlInWindow": NSStringFromRect(control.convert(control.bounds, to: nil)),
            "controlMouseDownCanMoveWindow": control.mouseDownCanMoveWindow,
            "currentEventType": NSApp?.currentEvent.map { Int($0.type.rawValue) } ?? -1
        ]
        if let event {
            entry["eventType"] = Int(event.type.rawValue)
            entry["eventWindowNumber"] = event.windowNumber
            entry["eventNumber"] = event.eventNumber
            entry["eventLocationInWindow"] = NSStringFromPoint(event.locationInWindow)
            entry["eventModifiers"] = event.modifierFlags.rawValue
        }
        if includeHit, let window, let content = window.contentView {
            let point = event?.locationInWindow ?? window.mouseLocationOutsideOfEventStream
            var view = content.hitTest(content.convert(point, from: nil))
            var chain: [[String: Any]] = []
            while let current = view, chain.count < 16 {
                chain.append([
                    "class": String(describing: type(of: current)),
                    "identity": String(describing: Unmanaged.passUnretained(current).toOpaque()),
                    "inWindow": NSStringFromRect(current.convert(current.bounds, to: nil)),
                    "mouseDownCanMoveWindow": current.mouseDownCanMoveWindow
                ])
                view = current.superview
            }
            entry["hitChain"] = chain
        }
        if captureStack { entry["stack"] = Array(Thread.callStackSymbols.prefix(14)) }
        if let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]),
           let line = String(data: data, encoding: .utf8) {
            NSLog("CRACK_NAV_ARROW_TRACE %@", line)
        }
    }
}
