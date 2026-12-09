import AppKit
import SwiftUI

struct SidebarURLMenuActions {
    var copyURL: () -> Void = {}
    var capture: () -> Void = {}
    var captureFullPage: () -> Void = {}
    var capturePortrait: (() -> Void)? = nil
    var showToolbar: (() -> Void)? = nil
    var hideToolbar: () -> Void = {}
    var manageExtensions: (() -> Void)? = nil
    var showFullURL: ((Bool) -> Void)? = nil
    var isEnabled: (String) -> Bool = { _ in true }
}

enum URLMenuPlacement {
    case sidebar
    case contentToolbar(canHide: Bool, showsFullURL: Bool)
}

/// The URL menu intercepts secondary input so primary actions, drags and
/// hover handling still reach the views beneath it.
struct SidebarURLContextMenu: NSViewRepresentable {
    let url: URL
    var placement: URLMenuPlacement = .sidebar
    let actions: SidebarURLMenuActions
    @Environment(KeyBindingRegistry.self) private var bindings

    func makeCoordinator() -> SidebarURLMenuController { SidebarURLMenuController() }
    func makeNSView(context: Context) -> SidebarURLContextMenuView { SidebarURLContextMenuView() }
    func updateNSView(_ view: SidebarURLContextMenuView, context: Context) {
        context.coordinator.url = url
        context.coordinator.placement = placement
        context.coordinator.actions = actions
        context.coordinator.bindings = bindings
        view.controller = context.coordinator
    }
    static func dismantleNSView(_ view: SidebarURLContextMenuView, coordinator: SidebarURLMenuController) {
        view.controller = nil
        coordinator.url = nil
    }
}

@MainActor final class SidebarURLMenuController: NSObject {
    private struct ItemAction {
        let perform: () -> Void
        let command: String?
    }

    weak var bindings: KeyBindingRegistry?
    var url: URL?
    var placement = URLMenuPlacement.sidebar
    var actions = SidebarURLMenuActions()
    /// Allows component tests to supply a local menu without querying services.
    var shareItemProvider: ((URL) -> NSMenuItem)?
    private var sharingPicker: NSSharingServicePicker?

    func makeMenu() -> NSMenu? {
        sharingPicker = nil
        guard let url, !url.absoluteString.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        add("Copy URL", shortcutAction: "copyURL", to: menu, action: actions.copyURL)
        let share: NSMenuItem
        if let shareItemProvider {
            share = shareItemProvider(url)
        } else {
            // AppKit owns available services, validation and the subsequent
            // share UI. Retain the picker while its menu item is available.
            let picker = NSSharingServicePicker(items: [url])
            sharingPicker = picker
            share = picker.standardShareMenuItem
        }
        share.title = "Share"
        menu.addItem(share)
        add("Capture…", shortcutAction: "capturePage", to: menu, action: actions.capture)
        add("Capture Full Page", shortcutAction: "captureFullPage", to: menu, action: actions.captureFullPage)
        if let capturePortrait = actions.capturePortrait {
            let item = add("Capture in Portrait Mode", command: "capturePrettyScreenshot", to: menu, action: capturePortrait)
            item.isAlternate = true
            item.keyEquivalentModifierMask = .option
        }
        switch placement {
        case .sidebar:
            if let showToolbar = actions.showToolbar {
                menu.addItem(.separator())
                add("Show as Toolbar", command: "toggleToolbar", to: menu, action: showToolbar)
            }
        case .contentToolbar(let canHide, let showsFullURL):
            if let manageExtensions = actions.manageExtensions {
                menu.addItem(.separator())
                add("Manage Extensions…", command: "manageExtensions", to: menu, action: manageExtensions)
            }
            if canHide || actions.showFullURL != nil { menu.addItem(.separator()) }
            if let showFullURL = actions.showFullURL {
                add(showsFullURL ? "Hide Full URL" : "Show Full URL", to: menu) { showFullURL(!showsFullURL) }
            }
            if canHide { add("Hide Toolbar", command: "toggleToolbar", to: menu, action: actions.hideToolbar) }
        }
        return menu
    }

    @discardableResult
    private func add(_ title: String, shortcutAction: String? = nil, command: String? = nil, to menu: NSMenu,
                     action: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(performMenuAction(_:)), keyEquivalent: "")
        if let shortcutAction, let shortcut = bindings?.validShortcut(for: shortcutAction) {
            item.keyEquivalent = shortcut.key
            item.keyEquivalentModifierMask = shortcut.flags
        }
        item.tag = menu.numberOfItems
        item.target = self
        let commandID = command ?? shortcutAction
        item.isEnabled = commandID.map(actions.isEnabled) ?? true
        item.representedObject = ItemAction(perform: action, command: commandID)
        menu.addItem(item)
        return item
    }

    @objc private func performMenuAction(_ item: NSMenuItem) {
        guard let action = item.representedObject as? ItemAction else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, action.command.map(self.actions.isEnabled) ?? true else { return }
            action.perform()
        }
    }
}

final class SidebarURLContextMenuView: NSView {
    var controller: SidebarURLMenuController?
    var currentEvent: () -> NSEvent? = { NSApp.currentEvent }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard controller?.url != nil, let event = currentEvent(),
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
