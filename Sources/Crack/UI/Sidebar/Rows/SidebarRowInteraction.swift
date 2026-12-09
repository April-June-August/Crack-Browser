import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Arc's insertion feedback publisher removes consecutive duplicate indexes.
/// Crack includes the container identity because one surface holds two sections.
struct SidebarDragInsertion: Equatable {
    let parent: UUID
    let index: Int
}

struct SidebarDragFeedback {
    private(set) var last: SidebarDragInsertion?
    mutating func visit(_ insertion: SidebarDragInsertion) -> Bool {
        guard insertion != last else { return false }
        last = insertion
        return true
    }
    mutating func reset() { last = nil }
}

/// The title branch is captured before mouse-down changes the active tab.
struct SidebarRowTitleClick {
    let isEligible: () -> Bool
    let contains: (NSPoint) -> Bool
    let perform: () -> Bool
}

/// Keeps row presses and drag-source tracking in AppKit. SwiftUI still draws
/// the row and its controls, and receives the native drop data.
struct SidebarRowInteraction: NSViewRepresentable {
    let itemID: UUID
    let title: String
    let hoverCoordinator: SidebarHoverCoordinator
    var enabled = true
    var hoverWhileDisabled = false
    /// Re-clicking the current tab must not move keyboard focus out of its
    /// content. Changing selection still uses the ordinary selection lifecycle.
    var preservesKeyWindowOnClick = false
    var ignoredLeadingWidth: CGFloat = 0
    var leadingVerticalInset: CGFloat = 0
    var tracksLeadingButton = false
    var onLeadingClick: ((NSEvent) -> Void)?
    var allowsControlLeadingClick = false
    var onLeadingHover: ((Bool) -> Void)?
    var onBodyHover: ((Bool) -> Void)?
    var onLeadingModifiersChanged: ((NSEvent.ModifierFlags) -> Void)?
    var onLeadingPressed: ((Bool) -> Void)?
    var leadingHoverReferenceView: NSView?
    var ignoredInlineControl: (() -> NSView?)?
    var tooltip: SidebarTooltipContent?
    var tooltipIncludesLeading = false
    var ignoredTrailingWidth: CGFloat = 0
    var ignoredTrailingOffset: CGFloat = 0
    var icon: NSImage?
    /// Arc snapshots an independently rendered cell. Crack's window-backed
    /// SwiftUI snapshot also contains the sidebar behind its transparent
    /// corners, so restore the cell's silhouette before handing it to AppKit.
    var dragImageShape: SidebarDragImageShape?
    /// Read the latest selected state after prepare, before drag dimming is
    /// published. Source bounds remain the native cancel-return geometry.
    var initialDragImage: ((CGSize) -> NSImage?)?
    /// Favorites entering the list use its stateful row renderer. AppKit keeps
    /// ownership of the drag session and its original cancel-return anchor.
    var listDragImage: ((CGSize) -> NSImage?)?
    var pressFeedback = false
    var titleClick: SidebarRowTitleClick?
    /// A specialized control may handle selection at press time. A true result
    /// suppresses the release click while retaining the ordinary drag tracker.
    var onMouseDown: ((NSEvent) -> Bool)?
    var onPrepareDrag: (() -> Void)?
    var makeContextMenu: (() -> NSMenu?)?
    let onClick: (NSEvent) -> Void
    let onHover: (Bool) -> Void
    let onDragStart: () -> Void
    let onDragEnd: () -> Void

    func makeNSView(context: Context) -> SidebarRowInteractionView {
        let view = SidebarRowInteractionView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: SidebarRowInteractionView, context: Context) {
        view.itemID = itemID
        view.title = title
        view.enabled = enabled
        view.hoverWhileDisabled = hoverWhileDisabled
        view.preservesKeyWindowOnClick = preservesKeyWindowOnClick
        view.ignoredLeadingWidth = ignoredLeadingWidth
        view.leadingVerticalInset = leadingVerticalInset
        view.tracksLeadingButton = tracksLeadingButton
        view.onLeadingClick = onLeadingClick
        view.allowsControlLeadingClick = allowsControlLeadingClick
        view.onLeadingHover = onLeadingHover
        view.onBodyHover = onBodyHover
        view.onLeadingModifiersChanged = onLeadingModifiersChanged
        view.onLeadingPressed = onLeadingPressed
        view.leadingHoverReferenceView = leadingHoverReferenceView
        view.ignoredInlineControl = ignoredInlineControl
        view.tooltip = tooltip
        view.tooltipIncludesLeading = tooltipIncludesLeading
        view.ignoredTrailingWidth = ignoredTrailingWidth
        view.ignoredTrailingOffset = ignoredTrailingOffset
        view.icon = icon
        view.dragImageShape = dragImageShape
        view.initialDragImage = initialDragImage
        view.listDragImage = listDragImage
        view.pressFeedback = pressFeedback
        view.titleClick = titleClick
        view.onMouseDown = onMouseDown
        view.onPrepareDrag = onPrepareDrag
        view.makeContextMenu = makeContextMenu
        view.onClick = onClick
        view.onHover = onHover
        view.onDragStart = onDragStart
        view.onDragEnd = onDragEnd
        view.useHoverCoordinator(hoverCoordinator)
    }

    static func dismantleNSView(_ view: SidebarRowInteractionView, coordinator: ()) {
        view.useHoverCoordinator(nil)
        view.cancelPress()
        view.makeContextMenu = nil
    }
}

class SidebarRowInteractionView: NSView, NSDraggingSource, SidebarDragImageSource {
    static let dragThreshold: CGFloat = 4

    var itemID = UUID() {
        didSet {
            if oldValue != itemID { cancelPress(); hoverCoordinator?.geometryDidChange() }
        }
    }
    var hoverWhileDisabled = false
    var title = ""
    var enabled = true {
        didSet { if oldValue != enabled { hoverCoordinator?.geometryDidChange() } }
    }
    var preservesKeyWindowOnClick = false
    var ignoredLeadingWidth: CGFloat = 0
    var leadingVerticalInset: CGFloat = 0
    var tracksLeadingButton = false
    private var trackingLeadingButton = false
    var onLeadingClick: ((NSEvent) -> Void)?
    var allowsControlLeadingClick = false
    var onLeadingHover: ((Bool) -> Void)?
    var onBodyHover: ((Bool) -> Void)?
    var onLeadingModifiersChanged: ((NSEvent.ModifierFlags) -> Void)?
    var onLeadingPressed: ((Bool) -> Void)?
    private var leadingPressed = false {
        didSet { if leadingPressed != oldValue { onLeadingPressed?(leadingPressed) } }
    }
    weak var leadingHoverReferenceView: NSView?
    var ignoredInlineControl: (() -> NSView?)?
    var tooltip: SidebarTooltipContent? {
        didSet { if oldValue != tooltip { hoverCoordinator?.validatePointer() } }
    }
    var tooltipIncludesLeading = false
    var ignoredTrailingWidth: CGFloat = 0
    var ignoredTrailingOffset: CGFloat = 0
    var icon: NSImage?
    var dragImageShape: SidebarDragImageShape?
    var initialDragImage: ((CGSize) -> NSImage?)?
    var listDragImage: ((CGSize) -> NSImage?)?
    var pressFeedback = false
    var titleClick: SidebarRowTitleClick?
    var onMouseDown: ((NSEvent) -> Bool)?
    var onPrepareDrag: (() -> Void)?
    var makeContextMenu: (() -> NSMenu?)?
    var onClick: (NSEvent) -> Void = { _ in }
    /// The middle button's press. Arc's sidebar cell runs its close-button action
    /// for a middle-button press; other buttons go to super.
    var onMiddleClick: (() -> Void)?
    var onHover: (Bool) -> Void = { _ in }
    var onDragStart: () -> Void = {}
    var onDragEnd: () -> Void = {}
    private(set) weak var hoverCoordinator: SidebarHoverCoordinator?

    private var downEvent: NSEvent?
    private var selectionHandledOnMouseDown = false
    private var downPoint = NSPoint.zero
    private var titlePress: SidebarRowTitleClick?
    private var titlePressCursor = NSPoint.zero
    private weak var pressLayer: CALayer?
    private var isPressFeedbackHeld = false
    private var dragging = false
    private var notifiedDragStart = false
    private var capturedDragImage: NSImage?
    private var listDestinationImage: NSImage?
    /// The view that began the current drag session (the native outline for
    /// list rows). Destinations inside it see the image at its source size.
    private(set) weak var sessionAnchor: NSView?
    /// The identity the leading dragging item carries (a split row when a
    /// pane starts a picked group's drag).
    private var dragPayloadID: UUID?
    private var tracking: NSTrackingArea?
    private var lastHoverRect: NSRect?
    private var lastHidden: Bool?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isHidden: Bool {
        didSet { hoverGeometryDidChange() }
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        // The selected CEF page can be a direct child or a Peek grandchild.
        window?.acceptsFirstMouseWithinBrowserWindowFamily == true
    }

    /// Native trailing buttons and inline rename fields retain their own input.
    func acceptsPress(at point: NSPoint, event: NSEvent?) -> Bool {
        guard enabled, bounds.contains(point), (point.x >= ignoredLeadingWidth || onLeadingClick != nil),
              !isInsideTrailingControl(at: point),
              !isInsideInlineControl(at: point) else { return false }
        guard let event else { return true }
        switch event.type {
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged,
             .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            return false
        default:
            // Arc's leading Back-to-Pinned control handles Control-left-click
            // normally; Command-Control still separates the current page.
            // The row body keeps its ordinary Control-click context menu.
            return !event.modifierFlags.contains(.control) || acceptsControlLeadingPress(at: point)
        }
    }

    private func isInsideInlineControl(at point: NSPoint) -> Bool {
        guard let control = ignoredInlineControl?(), let window, control.window === window,
              !control.isHiddenOrHasHiddenAncestor else { return false }
        let localPoint = control.convert(point, from: self)
        return control.bounds.contains(localPoint) && control.visibleRect.contains(localPoint)
    }

    private func isInsideTrailingControl(at point: NSPoint) -> Bool {
        let end = bounds.maxX - max(0, ignoredTrailingOffset)
        return point.x >= end - max(0, ignoredTrailingWidth) && point.x < end
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        let event = NSApp?.currentEvent
        if let event, acceptsContextMenuPress(at: localPoint, event: event) {
            return self
        }
        if let event, acceptsMiddlePress(at: localPoint, event: event) { return self }
        return acceptsPress(at: localPoint, event: event) ? self : nil
    }

    private func acceptsMiddlePress(at point: NSPoint, event: NSEvent) -> Bool {
        enabled && onMiddleClick != nil && bounds.contains(point)
            && event.type == .otherMouseDown && event.buttonNumber == 2
    }

    override func otherMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard acceptsMiddlePress(at: point, event: event), let onMiddleClick else {
            super.otherMouseDown(with: event)
            return
        }
        onMiddleClick()
    }

    private func acceptsControlLeadingPress(at point: NSPoint) -> Bool {
        allowsControlLeadingClick && isInsideLeadingControl(point) && onLeadingClick != nil
    }

    private func isInsideLeadingControl(_ point: NSPoint) -> Bool {
        CGRect(x: bounds.minX, y: bounds.minY + leadingVerticalInset,
               width: ignoredLeadingWidth, height: max(0, bounds.height - 2 * leadingVerticalInset)).contains(point)
    }

    func acceptsContextMenuPress(at point: NSPoint, event: NSEvent) -> Bool {
        guard enabled, makeContextMenu != nil, bounds.contains(point) else { return false }
        if event.type == .rightMouseDown { return true }
        return event.type == .leftMouseDown && event.modifierFlags.contains(.control)
            && !acceptsControlLeadingPress(at: point)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if enabled, let makeContextMenu { return makeContextMenu() }
        return super.menu(for: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard enabled, makeContextMenu != nil else {
            super.rightMouseDown(with: event)
            return
        }
        if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if tracking == nil {
            let area = NSTrackingArea(rect: .zero,
                                     options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                                     owner: self, userInfo: nil)
            tracking = area
            addTrackingArea(area)
        }
        hoverGeometryDidChange()
    }

    func useHoverCoordinator(_ coordinator: SidebarHoverCoordinator?) {
        guard hoverCoordinator !== coordinator else { return }
        hoverCoordinator?.unregister(self)
        hoverCoordinator = coordinator
        coordinator?.register(self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window {
            if dragging { resetPressFeedback() }
            else { cancelPress() }
            hoverCoordinator?.unregister(self)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        lastHoverRect = nil
        if window != nil { hoverCoordinator?.register(self) }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        hoverGeometryDidChange()
    }

    override func viewDidHide() {
        super.viewDidHide()
        if dragging { resetPressFeedback() }
        else { cancelPress() }
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        hoverGeometryDidChange()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        hoverGeometryDidChange()
    }

    private func hoverGeometryDidChange() {
        // AppKit can report the ancestor clip rectangle beyond our bounds.
        // Its window-space rect stays constant while this row moves under it.
        let clipped = bounds.intersection(visibleRect)
        let rect = window == nil ? nil : (clipped.isEmpty ? .zero : convert(clipped, to: nil))
        let hidden = isHiddenOrHasHiddenAncestor
        guard rect != lastHoverRect || hidden != lastHidden else { return }
        lastHoverRect = rect
        lastHidden = hidden
        hoverCoordinator?.geometryDidChange()
    }

    /// Hover owns the entire row, including trailing controls which keep their
    /// separate click targets in acceptsPress. Clipped/offscreen rows cannot win.
    func containsHover(at windowPoint: NSPoint) -> Bool {
        guard window != nil, (enabled || hoverWhileDisabled), !dragging, !isHiddenOrHasHiddenAncestor else { return false }
        let point = convert(windowPoint, from: nil)
        return bounds.contains(point) && visibleRect.contains(point)
    }

    /// The folder icon uses its own leading region, independently of row hover.
    /// Arc's header region ends six points after its icon container's maxX.
    func containsLeadingHover(at windowPoint: NSPoint) -> Bool {
        let edge = leadingHoverReferenceView.map { convert($0.bounds, from: $0).maxX + 6 } ?? ignoredLeadingWidth
        let point = convert(windowPoint, from: nil)
        return containsHover(at: windowPoint) && point.x < edge
            && point.y >= bounds.minY + leadingVerticalInset && point.y < bounds.maxY - leadingVerticalInset
    }

    /// The pinned body shares the leading region's selection-plate height;
    /// the row's top and bottom spacing belongs to neither regional button.
    func containsBodyHover(at windowPoint: NSPoint) -> Bool {
        let edge = leadingHoverReferenceView.map { convert($0.bounds, from: $0).maxX + 6 } ?? ignoredLeadingWidth
        let point = convert(windowPoint, from: nil)
        return containsHover(at: windowPoint) && point.x >= edge
            && point.y >= bounds.minY + leadingVerticalInset && point.y < bounds.maxY - leadingVerticalInset
    }

    func acceptsTooltip(at windowPoint: NSPoint) -> Bool {
        let point = convert(windowPoint, from: nil)
        return containsHover(at: windowPoint) && (tooltipIncludesLeading || point.x >= max(28, ignoredLeadingWidth))
            && !isInsideTrailingControl(at: point)
            && !isInsideInlineControl(at: point)
    }

    func updateHover(forTrackingArea area: NSTrackingArea?) {
        guard let area, area === tracking else { return }
        hoverCoordinator?.pointerMoved(over: self)
    }

    override func mouseEntered(with event: NSEvent) { updateHover(forTrackingArea: event.trackingArea) }
    override func mouseMoved(with event: NSEvent) { hoverCoordinator?.pointerMoved(over: self) }
    override func mouseExited(with event: NSEvent) {
        guard let area = event.trackingArea, area === tracking else { return }
        // A delayed exit from the old row must not clear the new owner.
        hoverCoordinator?.validatePointer()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if acceptsContextMenuPress(at: point, event: event) {
            rightMouseDown(with: event)
            return
        }
        #if CRACK_SIDEBAR_LAB
        SidebarPerformanceLab.trace("mouseDown \(itemID)")
        #endif
        // A new press also recovers from a cancelled source whose terminal
        // mouse-up was consumed by AppKit's drag session.
        cancelPress(resetFeedback: isPressFeedbackHeld)
        guard acceptsPress(at: point, event: event) else { return }
        if !preservesKeyWindow(for: event), let window, window.canBecomeKey, !window.isKeyWindow, window.attachedSheet == nil {
            window.makeKey()
        }
        downPoint = point
        downEvent = event
        // The leading control owns its existing release-time action. A row's
        // early selection callback must not consume Back to Pinned or icons.
        let leadingControl = isInsideLeadingControl(point) && onLeadingClick != nil
        trackingLeadingButton = leadingControl && tracksLeadingButton
        if leadingControl {
            leadingPressed = true
            NotificationCenter.default.addObserver(self, selector: #selector(cancelInactivePress),
                name: NSApplication.didResignActiveNotification, object: NSApp)
        }
        if !leadingControl, event.modifierFlags.intersection([.command, .shift, .control]).isEmpty {
            titlePress = titleClick.flatMap { $0.isEligible() ? $0 : nil }
            titlePressCursor = NSEvent.mouseLocation
            if pressFeedback, event.clickCount == 1,
               let layer = SidebarNativeCloseAnimation.rowLayer(from: self) {
                pressLayer = layer
                isPressFeedbackHeld = true
                SidebarNativePressAnimation.setPressed(true, on: layer)
                NotificationCenter.default.addObserver(self, selector: #selector(cancelInactivePress),
                    name: NSApplication.didResignActiveNotification, object: NSApp)
            }
        }
        selectionHandledOnMouseDown = !leadingControl && onMouseDown?(event) == true
    }

    /// Used before NSWindow dispatch as well as by the row itself: AppKit can
    /// otherwise promote the shell before mouseDown reaches this view.
    func preservesKeyWindow(for event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        return event.type == .leftMouseDown && preservesKeyWindowOnClick
            && event.clickCount == 1 && acceptsPress(at: point, event: event)
            && event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty
            && !(isInsideLeadingControl(point) && onLeadingClick != nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard enabled, downEvent != nil, !dragging else { return }
        let point = convert(event.locationInWindow, from: nil)
        if trackingLeadingButton {
            // Arc's regional icon is an NSButton, not the row drag source.
            // Retain its press/re-enter/inside-release lifecycle in this host.
            leadingPressed = isInsideLeadingControl(point)
            return
        }
        guard hypot(point.x - downPoint.x, point.y - downPoint.y) >= Self.dragThreshold else { return }
        // Set before invoking callbacks: they can synchronously update SwiftUI.
        dragging = true
        leadingPressed = false
        titlePress = nil
        releasePressFeedback()
        #if CRACK_SIDEBAR_LAB
        SidebarPerformanceLab.trace("dragStart \(itemID)")
        let captureBegan = ProcessInfo.processInfo.systemUptime
        #endif
        onPrepareDrag?()
        // Selection may update SwiftUI synchronously. A removed/disabled row
        // must not start a stale native source after its prepare callback.
        guard dragging, downEvent != nil, enabled else { cancelPress(); return }
        if let image = initialDragImage?(bounds.size) {
            capturedDragImage = dragImageShape.map { $0.mask(image) } ?? image
        } else {
            capturedDragImage = captureRowImage()
        }
        #if CRACK_SIDEBAR_LAB
        SidebarPerformanceLab.trace("dragImageCaptureMs \((ProcessInfo.processInfo.systemUptime - captureBegan) * 1000)")
        #endif
        hoverCoordinator?.validatePointer()
        beginRowDrag(with: event, at: point)
    }

    /// The original grab point is retained even if the first motion event has
    /// already travelled well beyond the row (a quick drag).
    func beginRowDrag(with event: NSEvent, at point: NSPoint) {
        // A picked group drags as one item per row (Arc: NSOutlineView's
        // multi-row drag, see SidebarNativeList.Coordinator.groupDrag).
        let provider = sequence(first: superview, next: { $0?.superview })
            .lazy.compactMap { $0 as? SidebarGroupDragProviding }.first
        let group = provider?.sidebarGroupDrag(for: itemID, source: self)
        let payloadID = group?.leaderID ?? itemID
        guard window != nil, let writer = Self.pasteboardItem(for: payloadID) else {
            cancelPress()
            return
        }
        dragPayloadID = payloadID
        // Arc's list rows are dragged by NSOutlineView itself, so the session
        // belongs to the outline the drop destination lives in. CoreDrag keeps a
        // drag image at its source size only while the pointer is over a destination
        // inside the view that began the session; over any other destination it
        // scales the image to about 0.65 within 150 ms, which read as a blurred,
        // shrunken row. Rows outside a native outline keep their own session.
        let anchor: NSView = (provider as? NSOutlineView) ?? self
        sessionAnchor = anchor
        func frame(_ rect: NSRect) -> NSRect { anchor === self ? rect : anchor.convert(rect, from: self) }
        let item = NSDraggingItem(pasteboardWriter: writer)
        if let leader = group?.leader, let image = leader.image() {
            // The pressed pane stands for its whole split row.
            capturedDragImage = image
            item.setDraggingFrame(frame(leader.frame), contents: image)
        } else {
            let image = capturedDragImage ?? dragImage()
            // AppKit's start position is the real row, paired with the original
            // press. Using the first motion event plus its displacement changed
            // the return anchor into an arbitrary point partway through the drag.
            item.setDraggingFrame(frame(bounds), contents: image)
        }
        var items = [item]
        for other in group?.others ?? [] {
            guard let otherWriter = Self.pasteboardItem(for: other.id) else { continue }
            let dragging = NSDraggingItem(pasteboardWriter: otherWriter)
            dragging.draggingFrame = frame(other.frame)
            // AppKit asks for images only as it needs them.
            dragging.imageComponentsProvider = {
                guard let image = other.image() else { return [] }
                let component = NSDraggingImageComponent(key: .icon)
                component.contents = image
                component.frame = NSRect(origin: .zero, size: other.frame.size)
                return [component]
            }
            items.append(dragging)
        }
        // Crack adaptation: the pressed row goes first so readers of the
        // pasteboard's first item keep seeing the dragged row; Arc lists rows
        // in outline order and sets draggingLeaderIndex to the pressed one.
        let session = anchor.beginDraggingSession(with: items, event: downEvent ?? event, source: self)
        session.draggingFormation = NSDraggingFormation.stack
        session.draggingLeaderIndex = 0
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    private static func pasteboardItem(for id: UUID) -> NSPasteboardItem? {
        guard let data = try? JSONEncoder().encode(SidebarDragItem(id: id)) else { return nil }
        let writer = NSPasteboardItem()
        writer.setData(data, forType: NSPasteboard.PasteboardType(UTType.crackSidebarItem.identifier))
        return writer
    }

    override func mouseUp(with event: NSEvent) {
        guard let downEvent else { return }
        let mouse = NSEvent.mouseLocation
        // The modifier guard belongs to the original press. Let the existing
        // double-click route consume its own captured title seed first.
        let rename = !dragging && enabled && downEvent.clickCount == 1
            && hypot(mouse.x - titlePressCursor.x, mouse.y - titlePressCursor.y) < 1
            && titlePress?.contains(downEvent.locationInWindow) == true ? titlePress : nil
        let click = !selectionHandledOnMouseDown && !dragging && enabled
            && bounds.contains(convert(event.locationInWindow, from: nil))
        self.downEvent = nil
        trackingLeadingButton = false
        leadingPressed = false
        titlePress = nil
        releasePressFeedback()
        selectionHandledOnMouseDown = false
        if rename?.perform() == true {
            // A plain click on the current tab preserves the CEF child as
            // key. The rename branch must give the native field its own window.
            if let window, !window.isKeyWindow, window.canBecomeKey, window.attachedSheet == nil,
               SidebarHoverCoordinator.sharesFocusFamily(window, NSApp.keyWindow) {
                window.makeKey()
            }
            return
        }
        // The session's ended callback owns drag cleanup. A regular mouse-up
        // must never turn the end of a drag into a tab click.
        if click {
            if isInsideLeadingControl(downPoint), let onLeadingClick {
                if isInsideLeadingControl(convert(event.locationInWindow, from: nil)) { onLeadingClick(event) }
            } else { onClick(event) }
        }
    }

    func cancelPress(resetFeedback: Bool = true) {
        downEvent = nil
        trackingLeadingButton = false
        leadingPressed = false
        titlePress = nil
        if resetFeedback { resetPressFeedback() }
        selectionHandledOnMouseDown = false
        let wasDragging = dragging
        #if CRACK_SIDEBAR_LAB
        if wasDragging { SidebarPerformanceLab.trace("dragEnd \(itemID)") }
        #endif
        dragging = false
        notifiedDragStart = false
        capturedDragImage = nil
        listDestinationImage = nil
        dragPayloadID = nil
        sessionAnchor = nil
        if wasDragging { hoverCoordinator?.geometryDidChange() }
        if wasDragging { onDragEnd() }
    }

    @objc private func cancelInactivePress() { cancelPress() }

    private func releasePressFeedback() {
        if isPressFeedbackHeld, let pressLayer { SidebarNativePressAnimation.setPressed(false, on: pressLayer) }
        isPressFeedbackHeld = false
        NotificationCenter.default.removeObserver(self, name: NSApplication.didResignActiveNotification, object: NSApp)
    }

    private func resetPressFeedback() {
        titlePress = nil
        pressLayer?.removeAnimation(forKey: SidebarNativePressAnimation.key)
        pressLayer = nil
        isPressFeedbackHeld = false
        NotificationCenter.default.removeObserver(self, name: NSApplication.didResignActiveNotification, object: NSApp)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .move] : []
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        guard dragging, !notifiedDragStart else { return }
        notifiedDragStart = true
        // AppKit confirms tracking after its early-mouse-up guard. Publishing
        // the UI state earlier can create drop surfaces for a rejected session.
        #if CRACK_SIDEBAR_LAB
        let callbackBegan = ProcessInfo.processInfo.systemUptime
        SidebarPerformanceLab.trace("dragTrackingBegan \(itemID) buttons \(NSEvent.pressedMouseButtons)")
        #endif
        onDragStart()
        #if CRACK_SIDEBAR_LAB
        SidebarPerformanceLab.trace("dragStartCallbackMs \((ProcessInfo.processInfo.systemUptime - callbackBegan) * 1000)")
        #endif
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        cancelPress()
    }

    func restoreSidebarDragImage(_ info: NSDraggingInfo) {
        guard let image = capturedDragImage else { return }
        replaceSidebarDragImage(info, image: image)
        listDestinationImage = nil
    }

    func useSidebarListDragImage(_ info: NSDraggingInfo, width: CGFloat) {
        guard let listDragImage else {
            restoreSidebarDragImage(info)
            return
        }
        let size = CGSize(width: max(1, width), height: 40)
        if listDestinationImage?.size != size { listDestinationImage = listDragImage(size) }
        guard let image = listDestinationImage else { return }
        replaceSidebarDragImage(info, image: image)
    }

    private func replaceSidebarDragImage(_ info: NSDraggingInfo, image: NSImage) {
        info.enumerateDraggingItems(options: [], for: self, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
            guard let writer = item.item as? NSPasteboardItem,
                  let data = writer.data(forType: .init(UTType.crackSidebarItem.identifier)),
                  let value = try? JSONDecoder().decode(SidebarDragItem.self, from: data),
                  value.id == (self.dragPayloadID ?? self.itemID) else { return }
            // Arc's destination renderer changes size while retaining origin.
            item.setDraggingFrame(NSRect(origin: item.draggingFrame.origin, size: image.size), contents: image)
        }
    }

    /// Capture the rendered row before the drag callback dims it. The native
    /// source keeps one stable image; titles/icons/colors cannot jump to a
    /// separately styled white card during destination changes.
    private func captureRowImage() -> NSImage? {
        guard let content = window?.contentView, bounds.width > 0, bounds.height > 0 else { return nil }
        let rect = convert(bounds, to: content)
        guard let bitmap = content.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        content.cacheDisplay(in: rect, to: bitmap)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(bitmap)
        return dragImageShape.map { $0.mask(image) } ?? image
    }

    private func dragImage() -> NSImage {
        let size = NSSize(width: max(1, bounds.width), height: max(1, bounds.height))
        let text = title
        let icon = icon
        return NSImage(size: size, flipped: true) { rect in
            NSColor.controlBackgroundColor.withAlphaComponent(0.96).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
            var textX: CGFloat = 10
            if let icon {
                icon.draw(in: NSRect(x: 9, y: (size.height - 16) / 2, width: 16, height: 16),
                          from: .zero, operation: .sourceOver, fraction: 1,
                          respectFlipped: true, hints: nil)
                textX = 33
            }
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor,
                .paragraphStyle: style,
            ]
            (text as NSString).draw(in: NSRect(x: textX, y: (size.height - 17) / 2,
                                             width: max(0, size.width - textX - 10), height: 17),
                                   withAttributes: attributes)
            return true
        }
    }
}

/// Native continuous corners preserve the actual rendered title, favicon,
/// developer highlight and theme. This only removes pixels belonging to the
/// sidebar behind the cell; it never redraws a second, independently styled row.
struct SidebarDragImageShape {
    let cornerRadius: CGFloat
    let visibleHeight: CGFloat

    func mask(_ image: NSImage) -> NSImage {
        let size = image.size
        guard size.width > 0, size.height > 0,
              let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let scale = CGFloat(source.width) / size.width
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: source.width,
            pixelsHigh: source.height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return image }
        bitmap.size = size
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: size)
        let clip = CALayer()
        let height = min(size.height, visibleHeight)
        clip.frame = CGRect(x: 0, y: (size.height - height) / 2, width: size.width, height: height)
        clip.backgroundColor = NSColor.white.cgColor
        clip.cornerRadius = min(cornerRadius, height / 2, size.width / 2)
        clip.cornerCurve = .continuous
        root.addSublayer(clip)
        context.scaleBy(x: scale, y: scale)
        root.render(in: context)
        guard let pixels = bitmap.bitmapData else { return image }
        // Apply only the rendered silhouette's alpha to the original CGImage.
        // Rendering image contents through CALayer can change its color space
        // or vertical convention. CGImage masking preserves both exactly.
        var inverseAlpha = Data(count: source.width * source.height)
        inverseAlpha.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for y in 0..<source.height {
                for x in 0..<source.width {
                    bytes[y * source.width + x] = 255 - pixels[y * bitmap.bytesPerRow + x * 4 + 3]
                }
            }
        }
        guard let provider = CGDataProvider(data: inverseAlpha as CFData),
              let mask = CGImage(maskWidth: source.width, height: source.height,
                  bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: source.width,
                  provider: provider, decode: nil, shouldInterpolate: false),
              let masked = source.masking(mask) else { return image }
        let result = NSImage(size: size)
        result.addRepresentation(NSBitmapImageRep(cgImage: masked))
        return result
    }
}
