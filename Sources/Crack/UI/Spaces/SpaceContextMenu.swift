import AppKit
import SwiftUI

/// Both the sidebar and Manage Spaces use SpaceActionsButton.Coordinator.
/// Only a secondary click is intercepted here; rows keep their own menus.
struct SpaceContextMenu: NSViewRepresentable {
    let spaceID: UUID
    @Environment(SidebarStore.self) private var store
    @Environment(\.sidebarActions) private var actions
    @Environment(SidebarUIState.self) private var sidebarUI: SidebarUIState?
    func makeNSView(context: Context) -> SpaceContextMenuView { SpaceContextMenuView() }
    func updateNSView(_ view: SpaceContextMenuView, context: Context) {
        if view.controller?.spaceID != spaceID { view.controller = SpaceActionsButton.Coordinator(store: store, spaceID: spaceID) }
        view.controller?.manageSpaces = actions.showArchive
        view.controller?.sidebarUI = sidebarUI
    }
}

final class SpaceContextMenuView: NSView {
    var controller: SpaceActionsButton.Coordinator?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard NSApp.currentEvent?.type == .rightMouseDown ||
              (NSApp.currentEvent?.type == .leftMouseDown && NSApp.currentEvent?.modifierFlags.contains(.control) == true)
        else { return nil }
        return super.hitTest(point)
    }
    override func rightMouseDown(with event: NSEvent) { controller?.showMenu(from: self, event: event) }
    override func mouseDown(with event: NSEvent) { rightMouseDown(with: event) }
}

struct SpaceHeaderInteraction: NSViewRepresentable {
    let spaceID: UUID
    let onClick: (() -> Void)?
    let onHover: (Bool) -> Void
    var onMenuHover: ((Bool) -> Void)? = nil
    /// Sidebar-context section header drag destination (Arc
    /// SidebarSectionHeaderView → SidebarSectionHeaderDragDelegate).
    var drop: SpaceHeaderControl.DropHandler? = nil
    @Environment(SidebarStore.self) private var store
    @Environment(\.sidebarActions) private var actions
    @Environment(SidebarUIState.self) private var sidebarUI: SidebarUIState?
    func makeNSView(context: Context) -> SpaceHeaderControl { SpaceHeaderControl() }
    func updateNSView(_ view: SpaceHeaderControl, context: Context) {
        if view.controller?.spaceID != spaceID { view.controller = SpaceActionsButton.Coordinator(store: store, spaceID: spaceID) }
        view.controller?.manageSpaces = actions.showArchive
        view.controller?.sidebarUI = sidebarUI
        view.onClick = onClick; view.onHover = onHover; view.onMenuHover = onMenuHover
        view.drop = drop
        view.setAccessibilityLabel(store.spaces[spaceID]?.title ?? "Space")
    }
}

final class SpaceHeaderControl: NSControl {
    struct DropHandler {
        /// Whether a sidebar-item drag is in progress for this window.
        var canAccept: () -> Bool
        /// Arc's header delegate sets the header's isDragTarget.
        var setTarget: (Bool) -> Void
        var perform: () -> Bool
    }
    private enum Target { case disclosure, menu }
    var drop: DropHandler? {
        didSet {
            if drop == nil { unregisterDraggedTypes() }
            else if registeredDraggedTypes.isEmpty { registerForDraggedTypes([SidebarExternalDrop.internalType]) }
        }
    }
    var controller: SpaceActionsButton.Coordinator?
    var onClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var onMenuHover: ((Bool) -> Void)?
    private var menuHovered = false
    private var pointerInside = false
    private var pressedTarget: Target?
    private var area: NSTrackingArea?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area); self.area = area
        if let window { updateMenuHover(convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }
    override func mouseEntered(with event: NSEvent) {
        pointerInside = true
        onHover?(true)
        updateMenuHover(convert(event.locationInWindow, from: nil))
    }
    override func mouseMoved(with event: NSEvent) { updateMenuHover(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) {
        pointerInside = false
        onHover?(false)
        setMenuHovered(false)
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            pointerInside = false
            pressedTarget = nil
            onHover?(false)
            setMenuHovered(false)
        }
        super.viewWillMove(toWindow: newWindow)
    }
    private func updateMenuHover(_ point: NSPoint) {
        setMenuHovered(bounds.contains(point) && isMenuPoint(point))
    }
    private func setMenuHovered(_ value: Bool) {
        guard menuHovered != value else { return }
        menuHovered = value; onMenuHover?(value)
    }
    private func isMenuPoint(_ point: NSPoint) -> Bool {
        NSRect(x: bounds.maxX - 26, y: bounds.midY - 12, width: 24, height: 24).contains(point)
    }
    private func target(at point: NSPoint) -> Target? {
        guard bounds.contains(point) else { return nil }
        if pointerInside && isMenuPoint(point) { return .menu }
        // The custom image is decorative in the sidebar. The same leading
        // slot becomes the disclosure on hover and collapses the section.
        return onClick == nil ? nil : .disclosure
    }
    override func mouseDown(with event: NSEvent) {
        pressedTarget = nil
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        pressedTarget = target(at: convert(event.locationInWindow, from: nil))
    }
    override func mouseUp(with event: NSEvent) {
        let pressed = pressedTarget
        pressedTarget = nil
        guard let pressed, target(at: convert(event.locationInWindow, from: nil)) == pressed else { return }
        switch pressed {
        case .menu:
            controller?.showMenu(from: self)
        case .disclosure:
            onClick?()
        }
    }
    override func rightMouseDown(with event: NSEvent) { controller?.showMenu(from: self, event: event) }

    // The Space header accepts a sidebar item drag as a move: entering marks it
    // as the drag target, exiting clears it, and the drop clears the target and
    // moves the dragged sidebar items (insertion position: see
    // SpaceHeader.headerDrop).
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let drop, drop.canAccept() else { return [] }
        drop.setTarget(true)
        return .move
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let drop, drop.canAccept() else { return [] }
        return .move
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { drop?.setTarget(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { drop?.canAccept() == true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let drop else { return false }
        drop.setTarget(false)
        return drop.perform()
    }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) { drop?.setTarget(false) }

    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        onClick()
        return true
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
}

struct SidebarPopoverAnchor: NSViewRepresentable {
    let attach: (NSView) -> Void
    func makeNSView(context: Context) -> AnchorView { let view = AnchorView(); DispatchQueue.main.async { attach(view) }; return view }
    func updateNSView(_ nsView: AnchorView, context: Context) {}
    final class AnchorView: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
}
