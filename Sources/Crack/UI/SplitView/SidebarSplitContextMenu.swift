import AppKit
import SwiftUI

/// Arc's sidebar split menu actions. Sharing and Add Tab are intentionally
/// absent from this menu.
enum SidebarSplitMenuAction: Equatable {
    case separateAll, flipOrientation, changeIcon, rename, duplicate
    case move(UUID), moveToNewSpace, archive, archiveBelow
    case separatePane(UUID), mutePane(UUID), copyPaneLink(UUID), copyPaneMarkdown(UUID), archivePane(UUID)
}

struct SidebarSplitMenuPane {
    let id: UUID
    let title: String
    var image: NSImage?
    var muted = false
    var canMute = false
    var copyShortcut: SidebarSplitMenuShortcut?
}

struct SidebarSplitMenuShortcut {
    let key: String
    let modifiers: NSEvent.ModifierFlags
}

struct SidebarSplitMenuDestination {
    let id: UUID
    let title: String
    var enabled = true
    var image: NSImage? = nil
    var checked = false
    var children: [SidebarSplitMenuDestination] = []
}

struct SidebarSplitMenuState {
    var vertical: Bool
    var panes: [SidebarSplitMenuPane]
    var destinations: [SidebarSplitMenuDestination]
    var canArchiveBelow: Bool
    var duplicateShortcut: SidebarSplitMenuShortcut?
    var renameShortcut: SidebarSplitMenuShortcut?
}

@MainActor final class SidebarSplitMenuController: NSObject {
    var state: SidebarSplitMenuState?
    /// Builds the state when the menu opens (the AppKit split cell), instead
    /// of on every update of its row.
    var stateProvider: (() -> SidebarSplitMenuState?)?
    var performAction: (SidebarSplitMenuAction) -> Void = { _ in }
    private var handlers: [Int: SidebarSplitMenuAction] = [:]

    var providesMenu: Bool { state != nil || stateProvider != nil }

    func makeMenu() -> NSMenu? {
        handlers.removeAll()
        guard let state = stateProvider?() ?? state, state.panes.count > 1 else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        add("Separate All Tabs", .separateAll, to: menu)
        add(state.vertical ? "Convert to Horizontal Split View" : "Convert to Vertical Split View", .flipOrientation, to: menu)
        menu.addItem(.separator())
        let heading = NSMenuItem(title: "Tab Options", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        for pane in state.panes {
            // 30 characters followed by an ellipsis only when the original title exceeds
            // that count.
            let title = pane.title.count > 30 ? String(pane.title.prefix(30)) + "…" : pane.title
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.image = pane.image
            item.submenu = paneMenu(pane)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        add("Change Icon…", .changeIcon, to: menu)
        add("Rename…", .rename, shortcut: state.renameShortcut, to: menu)
        menu.addItem(.separator())
        add("Duplicate", .duplicate, shortcut: state.duplicateShortcut, to: menu)
        if !state.destinations.isEmpty {
            let move = NSMenuItem(title: "Move to", action: nil, keyEquivalent: "")
            move.submenu = destinationMenu(state.destinations, includeNewSpace: true)
            menu.addItem(move)
        }
        menu.addItem(.separator())
        add("Archive Item", .archive, to: menu)
        if state.canArchiveBelow { add("Archive Tabs Below", .archiveBelow, to: menu) }
        return menu
    }

    private func paneMenu(_ pane: SidebarSplitMenuPane) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        add("Separate from Split View", .separatePane(pane.id), to: menu)
        menu.addItem(.separator())
        add(pane.muted ? "Unmute" : "Mute", .mutePane(pane.id), enabled: pane.canMute, to: menu)
        add("Copy Link", .copyPaneLink(pane.id), shortcut: pane.copyShortcut, to: menu)
        add("Copy link as Markdown", .copyPaneMarkdown(pane.id), to: menu)
        menu.addItem(.separator())
        add("Archive Item", .archivePane(pane.id), to: menu)
        return menu
    }

    private func destinationMenu(_ destinations: [SidebarSplitMenuDestination], includeNewSpace: Bool = false) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for destination in destinations {
            let item: NSMenuItem
            if destination.children.isEmpty {
                item = add(destination.title, .move(destination.id), enabled: destination.enabled, to: menu)
            } else {
                item = NSMenuItem(title: destination.title, action: nil, keyEquivalent: "")
                item.submenu = destinationMenu(destination.children)
                item.isEnabled = destination.enabled
                menu.addItem(item)
            }
            item.image = destination.image
            item.state = destination.checked ? .on : .off
        }
        if includeNewSpace {
            menu.addItem(.separator())
            add("New Space…", .moveToNewSpace, to: menu)
        }
        return menu
    }

    @discardableResult
    private func add(_ title: String, _ action: SidebarSplitMenuAction, enabled: Bool = true,
                     shortcut: SidebarSplitMenuShortcut? = nil, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(invoke(_:)), keyEquivalent: "")
        if let shortcut {
            item.keyEquivalent = shortcut.key
            item.keyEquivalentModifierMask = shortcut.modifiers
        }
        item.target = self
        item.tag = handlers.count
        item.isEnabled = enabled
        handlers[item.tag] = action
        menu.addItem(item)
        return item
    }

    @objc private func invoke(_ item: NSMenuItem) {
        guard item.isEnabled, let action = handlers[item.tag] else { return }
        // Native menu tracking finishes before an action can replace its row.
        DispatchQueue.main.async { [weak self] in self?.performAction(action) }
    }
}

struct SidebarSplitContextMenu: NSViewRepresentable {
    let state: SidebarSplitMenuState
    let performAction: (SidebarSplitMenuAction) -> Void

    func makeCoordinator() -> SidebarSplitMenuController { SidebarSplitMenuController() }
    func makeNSView(context: Context) -> SidebarSplitContextMenuView { SidebarSplitContextMenuView() }
    func updateNSView(_ view: SidebarSplitContextMenuView, context: Context) {
        context.coordinator.state = state
        context.coordinator.performAction = performAction
        view.controller = context.coordinator
    }
    static func dismantleNSView(_ view: SidebarSplitContextMenuView, coordinator: SidebarSplitMenuController) {
        view.controller = nil
        coordinator.state = nil
        coordinator.performAction = { _ in }
    }
}

/// A secondary-click bridge spans the entire split, so clicking either pane
/// reaches the same group menu with per-pane actions in submenus.
final class SidebarSplitContextMenuView: NSView {
    weak var controller: SidebarSplitMenuController?
    var currentEvent: () -> NSEvent? = { NSApp.currentEvent }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard controller?.providesMenu == true, let event = currentEvent(),
              event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        else { return nil }
        return super.hitTest(point)
    }
    override func menu(for event: NSEvent) -> NSMenu? { controller?.makeMenu() }
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menu(for: event) else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event) }
        else { super.mouseDown(with: event) }
    }
}
