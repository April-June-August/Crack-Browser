import AppKit

/// The narrow sidebar header's More button. Presentation and dispatch resolve
/// each item's state here.
extension MainWindowController {
    /// A click opens the menu; it never closes it. A click while the menu is up
    /// takes focus from it, which dismisses it, and nothing reopens it until the
    /// dismissal finishes. The menu opens without press tracking.
    func sidebarMoreButtonMouseDown(anchor: NSView) {
        guard moreMenu == nil, ownsSidebarMenuAnchor(anchor) else { return }
        let menu = CrackArcMenu(items: moreMenuItems(), configuration: SidebarMoreMenu.configuration,
                                colors: CrackArcMenuColors(theme: store.focusedSpace.theme))
        menu.onDismiss = { [weak self, weak menu] in
            guard let self, let menu, self.moreMenu === menu else { return }
            self.moreMenu = nil
            self.sidebarUI.moreMenuOpen = false
        }
        moreMenu = menu
        menu.show(relativeTo: anchor, event: nil)
        if moreMenu === menu, !menu.isClosed { sidebarUI.moreMenuOpen = true }
    }

    /// Arc enables Reload and Force Reload while the page can reload, and Clear
    /// Cookies and Toggle Sidebar always. Crack uses each command's own
    /// validation for presentation and dispatch, so Clear Cookies is disabled
    /// without a page to clear.
    func moreMenuItems() -> [CrackArcMenuItem] {
        let developerMode = store.headerDeveloperMode(spaceCreationSelected: sidebarUI.spaceCreationSelected)
        return SidebarMoreMenu.itemTypes(developerMode: developerMode).map { type in
            let shortcut = type.shortcutID.flatMap { app.bindings.validShortcut(for: $0) }
            let subtitle = shortcut.flatMap { SidebarMoreMenu.shortcutSubtitle(keyEquivalent: $0.key, modifiers: $0.flags) }
            return CrackArcMenuItem(title: type.title, image: Self.moreMenuImage(type), subtitle: subtitle,
                                    isEnabled: app.isCommandEnabled(type.commandID, in: self),
                                    accessibilityIdentifier: type.commandID) { [weak self] _ in
                self?.performMoreMenuItem(type)
            }
        }
    }

    func performMoreMenuItem(_ type: SidebarMoreMenuItemType) {
        guard app.isCommandEnabled(type.commandID, in: self) else { return }
        sidebarActions.performAction(type.commandID)
    }

    /// A sidebar button belongs to this browser window while the sidebar is in
    /// it and also while it floats in the window's child panel. The menu opens
    /// from the button's own window either way.
    func ownsSidebarMenuAnchor(_ anchor: NSView) -> Bool {
        guard let window else { return false }
        var candidate = anchor.window
        while let current = candidate {
            if current === window { return true }
            candidate = current.parent
        }
        return false
    }

    /// The floating sidebar stays out while one of its menus is open, so the
    /// menu never loses the panel it hangs from. The menu itself closes on the
    /// next click elsewhere.
    var sidebarMenuIsOpen: Bool { plusMenu != nil || moreMenu != nil }

    private static func moreMenuImage(_ type: SidebarMoreMenuItemType) -> NSImage? {
        let image = CrackIconResources.asset(type.imageName, bundle: "BrowserNavigation")
        image?.isTemplate = true
        return image
    }
}
