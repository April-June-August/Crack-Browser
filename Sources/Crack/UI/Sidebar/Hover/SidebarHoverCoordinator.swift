import AppKit

/// One owner per sidebar window. This is deliberately not Observable: a hover
/// transition calls only the previous and next row, never the whole list.
@MainActor
final class SidebarHoverCoordinator {
    let tooltipController = SidebarTooltipController()
    weak var scrollOverlay: NSView?
    private let rows = NSHashTable<SidebarRowInteractionView>.weakObjects()
    private let occluders = NSHashTable<NSView>.weakObjects()
    private var wasOccluded = false
    private weak var window: NSWindow?
    private weak var candidate: SidebarRowInteractionView?
    private weak var hoveredRow: SidebarRowInteractionView?
    private var hoveredItemID: UUID?
    private var hoveredCallback: ((Bool) -> Void)?
    private var hoveredLeadingCallback: ((Bool) -> Void)?
    private var hoveredBodyCallback: ((Bool) -> Void)?
    private var hoveredLeadingModifiersCallback: ((NSEvent.ModifierFlags) -> Void)?
    private var modifierFlags = NSEvent.modifierFlags
    private var deliveredLeadingModifiers: NSEvent.ModifierFlags?
    private var isLeadingHovered = false
    private var isBodyHovered = false
    private var needsGeometryScan = false
    private var scheduled = false
    private var pointerInOtherWindow = false
    private var monitor: Any?
    private var observations: [NSObjectProtocol] = []
    private let pointerLocation: @MainActor (NSWindow) -> NSPoint?
    #if CRACK_SIDEBAR_LAB
    var didDeliverHover: ((UUID, Bool) -> Void)?
    #endif

    init(pointerLocation: @escaping @MainActor (NSWindow) -> NSPoint? = { window in
        let owner = SidebarHoverCoordinator.browserWindow(for: window)
        guard NSApp.isActive, window.isVisible, owner.isVisible,
              !owner.isMiniaturized, window.attachedSheet == nil, owner.attachedSheet == nil,
              SidebarHoverCoordinator.sharesFocusFamily(window, NSApp.keyWindow ?? NSApp.mainWindow) else { return nil }
        return window.mouseLocationOutsideOfEventStream
    }) {
        self.pointerLocation = pointerLocation
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        for token in observations { NotificationCenter.default.removeObserver(token) }
    }

    /// Chromium owns a child key window; the floating sidebar is another child.
    /// Both still belong to the same browser window and must keep sidebar hover.
    static func browserWindow(for window: NSWindow) -> NSWindow {
        var root = window
        while let parent = root.parent { root = parent }
        return root
    }

    static func sharesFocusFamily(_ window: NSWindow, _ keyWindow: NSWindow?) -> Bool {
        guard let keyWindow else { return false }
        return browserWindow(for: window) === browserWindow(for: keyWindow)
    }

    func register(_ row: SidebarRowInteractionView) {
        guard let rowWindow = row.window else { return }
        rows.add(row)
        if window !== rowWindow { observe(rowWindow) }
        geometryDidChange()
    }

    func unregister(_ row: SidebarRowInteractionView) {
        rows.remove(row)
        if candidate === row { candidate = nil }
        if rows.count == 0 { stopObserving(); window = nil }
        geometryDidChange()
    }

    /// SwiftUI content drawn above the rows, such as the expanded download
    /// shelf. Arc's rows sit below those cells in its hit-tested hierarchy, so
    /// a covered row neither hovers nor shows its tooltip.
    func addOccluder(_ view: NSView) {
        occluders.add(view)
        geometryDidChange()
    }

    func removeOccluder(_ view: NSView) {
        guard occluders.contains(view) else { return }
        occluders.remove(view)
        geometryDidChange()
    }

    private func isOccluded(at point: NSPoint, in window: NSWindow) -> Bool {
        occluders.allObjects.contains { view in
            view.window === window && !view.isHiddenOrHasHiddenAncestor
                && view.convert(view.bounds, to: nil).contains(point)
        }
    }

    func pointerMoved(over row: SidebarRowInteractionView) {
        tooltipController.pointerMoved()
        // AppKit can deliver old enter/exit messages after the pointer has
        // already crossed several rows. Use the current pointer, not that
        // message's historic coordinates.
        guard let window, let point = pointerLocation(window),
              isEligible(row, at: point) else { validatePointer(); return }
        pointerInOtherWindow = false
        candidate = row
        schedule()
    }

    func validatePointer() { schedule() }

    /// Regional reset hover changes immediately when Command changes even if
    /// the pointer remains still, as Arc's RegionHoverState.modifierFlags does.
    func modifiersChanged(_ value: NSEvent.ModifierFlags) {
        modifierFlags = value
        schedule()
    }

    /// Shared by the native monitor and the event-routing regression harness.
    func handleEvent(_ event: NSEvent) {
        modifierFlags = event.modifierFlags
        if event.type == .mouseMoved { tooltipController.pointerMoved() }
        // Arc keeps the row-title tooltip while stationary modifier changes
        // replace the pinned-icon action caption. Route that event through
        // hover state without adding a tooltip dismissal here; the tooltip's
        // own monitor likewise observes flagsChanged only for controls that
        // explicitly require no modifiers. Ordinary input still suppresses it.
        else if event.type != .flagsChanged { tooltipController.cancelUntilPointerMoves() }
        // Keyboard events belong to the key window, which can be CEF's page
        // child or the address panel while the pointer remains over this row.
        // Only pointer events establish which window the pointer is in. Focus
        // and visibility are still checked by pointerLocation in reconcile().
        if event.type != .flagsChanged && event.type != .keyDown {
            pointerInOtherWindow = event.window !== window
        }
        if event.type == .scrollWheel || event.type == .leftMouseUp { geometryDidChange() }
        else { validatePointer() }
    }

    func geometryDidChange() {
        tooltipController.cancelUntilPointerMoves()
        needsGeometryScan = true
        schedule()
    }

    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in self?.reconcile() }
    }

    /// Also used by the native regression harness with an injected pointer.
    /// Calls made by layout/dismantle only schedule this, so SwiftUI state is
    /// never changed from inside updateNSView or updateTrackingAreas.
    func reconcile() {
        scheduled = false
        // Leaving an occluder exposes a row without any row geometry change.
        let scan = needsGeometryScan || wasOccluded
        needsGeometryScan = false
        wasOccluded = false
        defer { candidate = nil }
        guard let window, let point = pointerLocation(window) else {
            transition(to: nil)
            tooltipController.dismiss()
            return
        }
        if pointerInOtherWindow {
            transition(to: nil)
            tooltipController.pointerLeft()
            return
        }
        if let scrollOverlay, scrollOverlay.window === window,
           let parent = scrollOverlay.superview, scrollOverlay.hitTest(parent.convert(point, from: nil)) != nil {
            transition(to: nil)
            tooltipController.dismiss()
            return
        }
        if isOccluded(at: point, in: window) {
            wasOccluded = true
            transition(to: nil)
            tooltipController.pointerLeft()
            return
        }

        var next: SidebarRowInteractionView?
        if let candidate, isEligible(candidate, at: point) { next = candidate }
        if next == nil, let hoveredRow, isEligible(hoveredRow, at: point) { next = hoveredRow }
        // Pointer motion is O(1). Only a coalesced geometry/scroll change may
        // search registered rows, to handle a stationary mouse over moving rows.
        if next == nil && scan { next = rows.allObjects.first { isEligible($0, at: point) } }
        transition(to: next)
        let leading = next?.containsLeadingHover(at: point) ?? false
        if leading != isLeadingHovered {
            isLeadingHovered = leading
            hoveredLeadingCallback?(leading)
            deliveredLeadingModifiers = nil
        }
        if leading, deliveredLeadingModifiers != modifierFlags {
            deliveredLeadingModifiers = modifierFlags
            hoveredLeadingModifiersCallback?(modifierFlags)
        }
        let body = next.map { $0.onBodyHover != nil && $0.containsBodyHover(at: point) } ?? false
        if body != isBodyHovered {
            isBodyHovered = body
            hoveredBodyCallback?(body)
        }
        tooltipController.track(next, at: point)
    }

    private func isEligible(_ row: SidebarRowInteractionView, at point: NSPoint) -> Bool {
        rows.contains(row) && row.hoverCoordinator === self && row.window === window && row.containsHover(at: point)
    }

    private func transition(to row: SidebarRowInteractionView?) {
        guard hoveredRow !== row || hoveredItemID != row?.itemID else {
            hoveredCallback = row?.onHover
            hoveredLeadingCallback = row?.onLeadingHover
            hoveredBodyCallback = row?.onBodyHover
            hoveredLeadingModifiersCallback = row?.onLeadingModifiersChanged
            return
        }
        let previous = hoveredCallback
        if isLeadingHovered { hoveredLeadingCallback?(false) }
        if isBodyHovered { hoveredBodyCallback?(false) }
        isLeadingHovered = false
        isBodyHovered = false
        deliveredLeadingModifiers = nil
        #if CRACK_SIDEBAR_LAB
        let previousID = hoveredItemID
        #endif
        hoveredRow = row
        hoveredItemID = row?.itemID
        hoveredCallback = row?.onHover
        hoveredLeadingCallback = row?.onLeadingHover
        hoveredBodyCallback = row?.onBodyHover
        hoveredLeadingModifiersCallback = row?.onLeadingModifiersChanged
        previous?(false)
        #if CRACK_SIDEBAR_LAB
        if let previousID { didDeliverHover?(previousID, false) }
        #endif
        hoveredCallback?(true)
        #if CRACK_SIDEBAR_LAB
        if let id = row?.itemID { didDeliverHover?(id, true) }
        #endif
    }

    private func observe(_ newWindow: NSWindow) {
        stopObserving()
        window = newWindow
        pointerInOtherWindow = false
        let center = NotificationCenter.default
        let focusNotifications = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                                  NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification]
        for name in focusNotifications + [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.willCloseNotification] {
            observations.append(center.addObserver(forName: name,
                                                    object: focusNotifications.contains(name) ? nil : newWindow,
                                                    queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pointerInOtherWindow = false
                    self?.geometryDidChange()
                }
            })
        }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observations.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pointerInOtherWindow = false
                    self?.geometryDidChange()
                }
            })
        }
        // NSClipView normally posts these already. Observe once per window,
        // not once for every row in the document.
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            observations.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let clip = note.object as? NSClipView,
                          clip.window === self.window else { return }
                    self.geometryDidChange()
                }
            })
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged,
            .rightMouseDragged, .otherMouseDragged, .scrollWheel, .leftMouseUp, .leftMouseDown, .rightMouseDown, .keyDown, .flagsChanged]) { [weak self] event in
            self?.handleEvent(event)
            return event
        }
    }

    private func stopObserving() {
        tooltipController.cancelUntilPointerMoves()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        for token in observations { NotificationCenter.default.removeObserver(token) }
        observations.removeAll()
    }
}

/// Passive marker for SwiftUI content that covers sidebar rows. It never takes
/// clicks; the coordinator only reads its window frame.
final class SidebarHoverOccluderView: NSView {
    weak var coordinator: SidebarHoverCoordinator? {
        didSet {
            guard coordinator !== oldValue else { return }
            oldValue?.removeOccluder(self)
            if window != nil { coordinator?.addOccluder(self) }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { coordinator?.removeOccluder(self) } else { coordinator?.addOccluder(self) }
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        if window != nil { coordinator?.geometryDidChange() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if window != nil { coordinator?.geometryDidChange() }
    }
}
