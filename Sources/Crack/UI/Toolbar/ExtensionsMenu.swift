import AppKit

/// The menu bar's Extensions menu, after Dia 1.54 (Extensions, between History and
/// Window): one row per extension with its 16 pt icon, in plain ordinal name order
/// (Dia lists "dataslayer" after "Vercel"), then Add Extension…, Manage Extensions…
/// and Pin Extensions…. Rebuilt each time it opens, so new folders show up at once.
@MainActor
final class ExtensionsMenu: NSObject, NSMenuDelegate, NSMenuItemValidation {
    private unowned let app: AppDelegate

    init(app: AppDelegate) { self.app = app }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "Extensions")
        menu.delegate = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let store = ExtensionStore.forProfile(app.commandMainWindow?.store.focusedProfile.id ?? app.store.focusedProfile.id)
        store.reload()
        let entries = store.entries.sorted { $0.name < $1.name }
        for e in entries {
            let item = NSMenuItem(title: e.name, action: #selector(runExtension(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = e.extensionID
            item.image = Self.menuIcon(e.icon)
            menu.addItem(item)
        }
        if !entries.isEmpty { menu.addItem(.separator()) }

        let add = NSMenuItem(title: "Add Extension…", action: #selector(addExtension), keyEquivalent: "")
        add.target = self
        add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        menu.addItem(add)
        let manage = NSMenuItem(title: "Manage Extensions…", action: #selector(manageExtensions), keyEquivalent: "")
        manage.target = self
        menu.addItem(manage)

        // Dia's checklist; the Site Control Center's tiles pin the same list (Arc).
        let pin = NSMenuItem(title: "Pin Extensions…", action: nil, keyEquivalent: "")
        let pinMenu = NSMenu(title: "Pin Extensions")
        for e in entries {
            let item = NSMenuItem(title: e.name, action: #selector(togglePin(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = e.extensionID
            item.image = Self.menuIcon(e.icon)
            item.state = store.isPinned(e.extensionID) ? .on : .off
            pinMenu.addItem(item)
        }
        pin.submenu = pinMenu
        pin.isEnabled = !entries.isEmpty
        menu.addItem(pin)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(runExtension(_:)): return app.isCommandEnabled("runExtension")
        case #selector(addExtension): return app.isCommandEnabled("addExtension")
        case #selector(manageExtensions), #selector(togglePin(_:)): return app.isCommandEnabled("manageExtensions")
        default: return false
        }
    }

    private static func menuIcon(_ image: NSImage?) -> NSImage? {
        guard let image else { return CrackIconResources.asset("icon-window-control-puzzle") }
        let sized = image.copy() as! NSImage
        sized.size = NSSize(width: 16, height: 16)
        return sized
    }

    // MARK: Actions

    @objc private func runExtension(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        runAction(id: id)
    }

    /// Dia runs the extension's toolbar action on the current tab (Chrome's popup, hung
    /// under the toolbar's right end); see MainWindowController.runExtensionAction.
    func runAction(id: String) {
        guard app.isCommandEnabled("runExtension"), let target = app.commandMainWindow,
              ExtensionStore.forProfile(target.store.focusedProfile.id).entries.contains(where: { $0.extensionID == id }) else { return }
        target.runExtensionAction(id)
    }

    @objc private func addExtension() { app.perform("addExtension") }

    @objc private func manageExtensions() { app.perform("manageExtensions") }

    @objc private func togglePin(_ sender: NSMenuItem) {
        guard validateMenuItem(sender), let id = sender.representedObject as? String,
              let target = app.commandMainWindow else { return }
        let store = ExtensionStore.forProfile(target.store.focusedProfile.id)
        store.setPinned(id, !store.isPinned(id))
    }

    private func openTab(_ url: String) {
        let target = app.ensureMainWindow()
        target.store.createTab(url: url, select: true)
        NSApp.activate(ignoringOtherApps: true)
    }
}
