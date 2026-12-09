import AppKit

struct SidebarTooltipContent: Equatable {
    var title: String
    var subtitle: String?
    var foreground: NSColor
    var isDark: Bool
    var background: NSColor? = nil
    var secondaryForeground: NSColor? = nil
    var keys: [String] = []
    var keyForeground: NSColor? = nil
    var keyBackground: NSColor? = nil
    var keyTitle: NSColor? = nil
    var border: NSColor? = nil
    var profile: String? = nil
    var profileIcon: NSImage? = nil
    var theme: SidebarTooltipTheme? = nil
    var isSpaceDockItem: Bool = false
}

struct SidebarTooltipTheme: Equatable {
    struct Colors: Equatable {
        let title: NSColor
        let keyForeground: NSColor
        let keyBackground: NSColor
        let background: NSColor
        let keyTitle: NSColor
    }

    let light: Colors
    let dark: Colors
}

extension SidebarTooltipContent {
    init(title: String, appearance: NSAppearance) {
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        self.init(title: title, foreground: isDark ? .white : .black, isDark: isDark,
                  border: isDark ? NSColor.white.withAlphaComponent(0.1) : nil)
    }
}

/// Uses the row coordinator for the virtual list and a shared controller for
/// native and SwiftUI controls. Only the active controller owns input monitors.
@MainActor
final class SidebarTooltipController {
    // Tab cells use 1.5 seconds. Ordinary view attachments use 0.45 seconds.
    nonisolated static let idleDelay: TimeInterval = 1.5
    nonisolated static let controlDelay: TimeInterval = 0.45
    private static let windows = NSMapTable<NSWindow, WindowTooltips>.weakToStrongObjects()
    private weak var anchorView: NSView?
    private weak var owner: NSWindow?
    private var attachment: SidebarTooltipAnchor = .cursor
    private var content: SidebarTooltipContent?
    private var location: NSPoint?
    private var eligibility: ((NSPoint) -> Bool)?
    private var allowsNonKeyWindow = false
    private var timer: Timer?
    private var suppressed = false
    private var monitor: Any?
    private var observations: [NSObjectProtocol] = []
    private let focusCheck: ((NSWindow) -> Bool)?

    init(focusCheck: ((NSWindow) -> Bool)? = nil) {
        self.focusCheck = focusCheck
    }

    @MainActor private final class WindowTooltips {
        let controls = SidebarTooltipController()
        var presentation: Presentation?
        var lastDismissedAt: TimeInterval?
    }

    @MainActor private final class Presentation {
        weak var tracker: SidebarTooltipController?
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        let surface = NSView()
        private var animationID = 0

        init() {
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .statusBar
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = true
            panel.collectionBehavior = [.transient, .fullScreenAuxiliary]
            surface.wantsLayer = true
            surface.layer?.opacity = 0
            panel.contentView = surface
        }

        func fade(to opacity: Float, duration: TimeInterval, completion: (() -> Void)? = nil) {
            animationID &+= 1
            let id = animationID
            guard let layer = surface.layer, duration > 0 else { completion?(); return }
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = layer.presentation()?.opacity ?? layer.opacity
            animation.toValue = opacity
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let completion {
                CATransaction.setCompletionBlock {
                    MainActor.assumeIsolated {
                        if self.animationID == id { completion() }
                    }
                }
            }
            layer.opacity = opacity
            layer.add(animation, forKey: "tooltipOpacity")
            CATransaction.commit()
        }

        func close() {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        observations.forEach { NotificationCenter.default.removeObserver($0) }
    }

    var isScheduled: Bool { timer != nil }
    var isPresented: Bool { activePresentation?.panel.isVisible == true }

    private var activePresentation: Presentation? {
        guard let owner, let presentation = Self.windows.object(forKey: owner)?.presentation,
              presentation.tracker === self else { return nil }
        return presentation
    }

    private static func tooltips(in owner: NSWindow) -> WindowTooltips {
        if let state = windows.object(forKey: owner) { return state }
        let state = WindowTooltips()
        windows.setObject(state, forKey: owner)
        return state
    }

    static func forControls(in window: NSWindow) -> SidebarTooltipController {
        tooltips(in: SidebarHoverCoordinator.browserWindow(for: window)).controls
    }

    /// The controller `forControls(in:)` already made for this window, if any.
    /// Unlike `forControls(in:)` it never registers the window, so it is safe
    /// while the window is being deallocated.
    static func existingControls(in window: NSWindow) -> SidebarTooltipController? {
        windows.object(forKey: SidebarHoverCoordinator.browserWindow(for: window))?.controls
    }

    func pointerMoved() { suppressed = false }

    func track(_ row: SidebarRowInteractionView?, at point: NSPoint?) {
        guard let row, let point, row.tooltip != nil,
              row.acceptsTooltip(at: point) else { pointerLeft(); return }
        track(row, at: point, content: row.tooltip, attachment: .cursor, delay: Self.idleDelay) { [weak row] point in
            row?.acceptsTooltip(at: point) == true
        }
    }

    func track(_ view: NSView, at point: NSPoint, content: SidebarTooltipContent?,
               attachment: SidebarTooltipAnchor, delay: TimeInterval, requiresNoModifiers: Bool = false,
               allowsNonKeyWindow: Bool = false,
               isEligible: @escaping (NSPoint) -> Bool) {
        // Overlapping tracking areas both receive mouse motion. A nested
        // control (the shelf row's Cancel button) is above its containing
        // cell, so it keeps the tooltip while the pointer remains inside it.
        if let current = anchorView, current !== view, current.window === view.window,
           eligibility?(point) == true {
            let inner = current.convert(current.bounds, to: nil), outer = view.convert(view.bounds, to: nil)
            if inner != outer && outer.contains(inner) { return }
        }
        guard !suppressed, let window = view.window, let content, !content.title.isEmpty,
              (!requiresNoModifiers || NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty),
              isEligible(point) else { dismiss(from: view); return }

        let state = Self.tooltips(in: SidebarHoverCoordinator.browserWindow(for: window))
        if anchorView === view, self.attachment == attachment {
            if self.content != content {
                self.content = content
                if let presentation = activePresentation, !updatePanel(presentation) { dismiss(); return }
            }
            guard location != point, activePresentation == nil else { return }
            timer?.invalidate()
        } else {
            if attachment == .cursor { pointerLeft() }
            else { stopTracking() }
            anchorView = view
            self.attachment = attachment
            self.content = content
            eligibility = isEligible
            self.allowsNonKeyWindow = allowsNonKeyWindow
            observe(window, requiresNoModifiers: requiresNoModifiers)
        }
        location = point

        // Arc keeps its window controller through the fade. View anchors can
        // take it over immediately. A cursor anchor waits for a mouse stop and
        // can only schedule once that window controller has been released.
        if state.presentation != nil {
            if attachment != .cursor { present() }
            else {
                schedule(after: 0.08) { controller in
                    guard state.presentation == nil else { return }
                    controller.scheduleIdle(delay, in: state)
                }
            }
            return
        }
        scheduleIdle(delay, in: state)
    }

    private func scheduleIdle(_ delay: TimeInterval, in state: WindowTooltips) {
        let recentCursorDismissal = attachment == .cursor && state.lastDismissedAt.map {
            ProcessInfo.processInfo.systemUptime - $0 < 0.6
        } == true
        let idle = recentCursorDismissal ? 0.01 : delay
        guard idle > 0 else { present(); return }
        schedule(after: idle) { $0.present() }
    }

    private func schedule(after delay: TimeInterval, _ action: @escaping (SidebarTooltipController) -> Void) {
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timer = nil
                action(self)
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func cancelUntilPointerMoves() {
        suppressed = true
        dismiss(fadeDuration: 0.1)
    }

    func dismiss(from view: NSView) {
        guard anchorView === view else { return }
        dismiss()
    }

    func pointerLeft(from view: NSView? = nil) {
        if let view, anchorView !== view { return }
        dismiss(keepForHandoff: true)
    }

    func dismiss(fadeDuration: TimeInterval? = nil, keepForHandoff: Bool = false) {
        if let owner, let state = Self.windows.object(forKey: owner), let presentation = activePresentation {
            if presentation.panel.isVisible { state.lastDismissedAt = ProcessInfo.processInfo.systemUptime }
            presentation.tracker = nil
            if !keepForHandoff { state.presentation = nil }
            presentation.fade(to: 0, duration: fadeDuration ?? (attachment == .cursor ? 0.1 : 0.3)) { [weak state] in
                if state?.presentation === presentation { state?.presentation = nil }
                presentation.close()
            }
        }
        stopTracking()
    }

    private func stopTracking() {
        timer?.invalidate()
        timer = nil
        anchorView = nil
        content = nil
        location = nil
        eligibility = nil
        owner = nil
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        observations.forEach { NotificationCenter.default.removeObserver($0) }
        observations.removeAll()
    }

    private func observe(_ window: NSWindow, requiresNoModifiers: Bool) {
        let owner = SidebarHoverCoordinator.browserWindow(for: window)
        self.owner = owner
        var mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel, .keyDown]
        if requiresNoModifiers { mask.insert(.flagsChanged) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.cancelUntilPointerMoves()
            return event
        }
        let center = NotificationCenter.default
        for (name, object) in [
            (NSApplication.didResignActiveNotification, nil as NSObject?),
            (NSWindow.willCloseNotification, owner),
            (NSWindow.willMiniaturizeNotification, owner),
            (NSWindow.willBeginSheetNotification, owner),
            (NSWindow.didMoveNotification, window),
            (NSWindow.didResizeNotification, window),
        ] {
            observations.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            })
        }
        observations.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let owner = self.owner,
                      !self.allowsNonKeyWindow,
                      !SidebarHoverCoordinator.sharesFocusFamily(owner, note.object as? NSWindow) else { return }
                self.dismiss()
            }
        })
    }

    private func present() {
        timer = nil
        guard let view = anchorView, let window = view.window, let owner,
              eligibility?(window.mouseLocationOutsideOfEventStream) == true,
              focusCheck?(window) ?? (NSApp.isActive && NSEvent.pressedMouseButtons == 0
                  && owner.isVisible && !owner.isMiniaturized && window.attachedSheet == nil && owner.attachedSheet == nil
                  && (allowsNonKeyWindow || SidebarHoverCoordinator.sharesFocusFamily(window, NSApp.keyWindow ?? NSApp.mainWindow)))
        else { dismiss(); return }

        let state = Self.tooltips(in: owner)
        guard attachment != .cursor || state.presentation == nil else { return }
        let presentation = state.presentation ?? Presentation()
        guard updatePanel(presentation) else { dismiss(fadeDuration: 0); return }
        if let previous = presentation.tracker, previous !== self { previous.stopTracking() }
        presentation.tracker = self
        state.presentation = presentation
        let panel = presentation.panel
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        if !panel.isVisible { panel.orderFront(nil) }
        presentation.fade(to: 1, duration: 0.05)
    }

    private func updatePanel(_ presentation: Presentation) -> Bool {
        guard let anchorView, let window = anchorView.window, var content, let location else { return false }
        let panel = presentation.panel
        // The application appearance is independent of the Space's appearance.
        panel.appearance = content.theme == nil ? nil : NSApp.effectiveAppearance
        if let theme = content.theme {
            let dark = panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let colors = dark ? theme.dark : theme.light
            content.isDark = dark
            content.foreground = colors.title
            content.background = colors.background
            content.keyForeground = colors.keyForeground
            content.keyBackground = colors.keyBackground
            content.keyTitle = colors.keyTitle
            content.border = dark ? NSColor.white.withAlphaComponent(0.1) : nil
        }
        // The configured clipping shape is kept for the card. The placement result
        // only changes the anchor, which the standard renderer never reads, so a
        // fallback position keeps the configured anchor's corners.
        let card = SidebarTooltipCard(content: content, anchor: attachment)
        let size = card.faceSize
        let rect = window.convertToScreen(anchorView.convert(anchorView.bounds, to: nil))
        let cursor = window.convertPoint(toScreen: location)
        let screen = window.screen?.frame ?? window.frame
        guard let (_, frame) = Self.placement(for: size, preferred: attachment, view: rect,
            cursor: cursor, window: window.frame, screen: screen) else { return false }
        panel.setFrame(frame.insetBy(dx: -SidebarTooltipCard.shadowOutset, dy: -SidebarTooltipCard.shadowOutset),
                       display: false)
        card.frame = presentation.surface.bounds
        card.autoresizingMask = [.width, .height]
        presentation.surface.subviews = [card]
        panel.displayIfNeeded()
        return true
    }

    static func placement(for size: NSSize, preferred: SidebarTooltipAnchor, view: NSRect,
                          cursor: NSPoint, window: NSRect, screen: NSRect) -> (SidebarTooltipAnchor, NSRect)? {
        let visibleWindow = window.intersection(screen)
        let preferredFrame = frame(for: size, anchor: preferred, view: view, cursor: cursor, screen: visibleWindow)
        if screen.contains(preferredFrame) { return (preferred, preferredFrame) }

        let alternatives: [SidebarTooltipAnchor] = [.top, .bottom, .leading, .trailing,
                                                      .topLeading, .topTrailing, .bottomLeading, .bottomTrailing]
        func distance(_ frame: NSRect) -> CGFloat {
            hypot(frame.midX - preferredFrame.midX, frame.midY - preferredFrame.midY)
        }
        return alternatives.map { anchor in
            (anchor, frame(for: size, anchor: anchor, view: view, cursor: cursor, screen: visibleWindow))
        }.filter { screen.contains($0.1) }.min { distance($0.1) < distance($1.1) }
    }

    static func frame(for size: NSSize, anchor: SidebarTooltipAnchor, view: NSRect,
                      cursor: NSPoint, screen: NSRect) -> NSRect {
        let safe = screen.insetBy(dx: 8, dy: 0)
        var origin = NSPoint(x: view.midX - size.width / 2, y: view.midY - size.height / 2)
        switch anchor {
        case .top: origin.y = view.maxY + 4
        case .bottom: origin.y = view.minY - size.height - 4
        case .leading: origin.x = view.minX - size.width - 4
        case .trailing: origin.x = view.maxX + 4
        case .topLeading: origin = NSPoint(x: view.minX + 6 - size.width, y: view.maxY - 6)
        case .topTrailing: origin = NSPoint(x: view.maxX - 6, y: view.maxY - 6)
        case .bottomLeading: origin = NSPoint(x: view.minX + 6 - size.width, y: view.minY + 6 - size.height)
        case .bottomTrailing: origin = NSPoint(x: view.maxX - 6, y: view.minY + 6 - size.height)
        case .cursor: origin = NSPoint(x: cursor.x + 12, y: cursor.y - size.height - 12)
        }
        if anchor == .top || anchor == .bottom {
            origin.x = max(safe.minX, min(origin.x, safe.maxX - size.width))
        }
        return NSRect(origin: origin, size: size)
    }

}

/// A passive tracking area attached to the same view as the visible control.
final class SidebarTooltipTrackingView: NSView {
    var content: SidebarTooltipContent? {
        didSet { if content != oldValue { refresh() } }
    }
    var unthemedTitle: String? {
        didSet { if unthemedTitle != oldValue { refresh() } }
    }
    var attachment: SidebarTooltipAnchor = .bottomTrailing
    var delay = SidebarTooltipController.controlDelay
    var allowsNonKeyWindow = false
    var requiresNoModifiers = false
    private weak var controller: SidebarTooltipController?
    private var tracking: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if unthemedTitle != nil { refresh() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeInActiveApp, .mouseEnteredAndExited,
                                                         .mouseMoved, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        guard let window, event.window === window else { return }
        let controller = SidebarTooltipController.forControls(in: window)
        self.controller = controller
        controller.pointerMoved()
        track(at: event.locationInWindow, using: controller)
    }

    override func mouseExited(with event: NSEvent) {
        controller?.pointerLeft(from: self)
        controller = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { dismiss() }
        super.viewWillMove(toWindow: newWindow)
    }

    func dismiss() {
        controller?.dismiss(from: self)
        controller = nil
    }

    private func refresh() {
        guard let window, let controller else { return }
        // Content and appearance can change outside mouse events, including
        // while a closing popup is deallocated. By then the popup has left its
        // browser window, and a deallocating window cannot be registered.
        guard SidebarTooltipController.existingControls(in: window) === controller else { dismiss(); return }
        track(at: window.mouseLocationOutsideOfEventStream, using: controller)
    }

    private func track(at point: NSPoint, using controller: SidebarTooltipController) {
        let effectiveContent = content ?? unthemedTitle.map { SidebarTooltipContent(title: $0, appearance: effectiveAppearance) }
        controller.track(self, at: point, content: effectiveContent, attachment: attachment, delay: delay,
                         requiresNoModifiers: requiresNoModifiers, allowsNonKeyWindow: allowsNonKeyWindow) { [weak self] point in
            guard let self, !self.isHiddenOrHasHiddenAncestor else { return false }
            return self.visibleRect.contains(self.convert(point, from: nil))
        }
    }
}
