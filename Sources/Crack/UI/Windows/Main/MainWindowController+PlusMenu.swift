import AppKit

/// The sidebar dock plus button. Presentation and dispatch resolve each
/// item's state here.
extension MainWindowController {
    /// Arc opens a new tab directly in Incognito and standalone windows, where the
    /// plus button has no menu. Otherwise a menu is created only while none is
    /// shown or dismissing; the icon turns once show returns, after any press
    /// tracking.
    func sidebarPlusButtonMouseDown(anchor: NSView, event: NSEvent?) {
        if isIncognito {
            openCommandBar(.newTab)
            return
        }
        guard plusMenu == nil, ownsSidebarMenuAnchor(anchor) else { return }
        var configuration = CrackArcMenuConfiguration(width: SidebarPlusMenu.width)
        configuration.disclosureAlignment = .bottomOrRight
        configuration.attemptCloseUponLosingFocus = true
        let menu = CrackArcMenu(items: plusMenuItems(), configuration: configuration,
                                colors: CrackArcMenuColors(theme: store.focusedSpace.theme))
        menu.onDismiss = { [weak self, weak menu] in
            guard let self, let menu, self.plusMenu === menu else { return }
            self.plusMenu = nil
            self.sidebarUI.plusMenuOpen = false
        }
        plusMenu = menu
        menu.show(relativeTo: anchor, event: event)
        if plusMenu === menu, !menu.isClosed { sidebarUI.plusMenuOpen = true }
    }

    var plusMenuContext: SidebarPlusMenu.Context {
        let hasBoost: Bool
        if case .edit = boostEntryTarget { hasBoost = true } else { hasBoost = false }
        let split = store.selectedTabID.flatMap { store.splitContaining($0)?.split }
        return SidebarPlusMenu.Context(boostsEnabled: boostsAvailable, focusedContentHasBoost: hasBoost,
                                       splitIsVertical: split?.orientation == .vertical)
    }

    func plusMenuItems() -> [CrackArcMenuItem] {
        SidebarPlusMenu.itemTypes(plusMenuContext).map { type in
            guard type != .separator else { return .separator }
            let shortcutItem = type.shortcutCommandID.flatMap { SidebarPlusMenu.menuItem(command: $0, in: NSApp.mainMenu) }
            return CrackArcMenuItem(title: type.title, image: SidebarPlusMenu.image(for: type),
                                    subtitle: SidebarPlusMenu.shortcutSubtitle(for: shortcutItem),
                                    isEnabled: isPlusMenuItemEnabled(type),
                                    accessibilityIdentifier: type.accessibilityIdentifier) { [weak self] _ in
                self?.performPlusMenuItem(type)
            }
        }
    }

    /// Arc enables every item except Boost and Split, which depend on the focused
    /// content. Crack shares the command validation of the same actions, and keeps
    /// New Easel disabled: Crack has no Easel.
    func isPlusMenuItemEnabled(_ type: SidebarPlusMenuItemType) -> Bool {
        switch type {
        case .newSpace: return app.isCommandEnabled("newSpace", in: self)
        case .newList: return app.isCommandEnabled("newFolder", in: self)
        case .newTab: return true
        case .newEasel, .separator: return false
        case .newBoost: return isBoostCommandEnabled("newBoost")
        case .editBoost: return isBoostCommandEnabled("editBoost")
        case .newRightSplit, .newBottomSplit: return app.isCommandEnabled("addSplitView", in: self)
        }
    }

    func performPlusMenuItem(_ type: SidebarPlusMenuItemType) {
        guard isPlusMenuItemEnabled(type) else { return }
        switch type {
        case .newSpace: showSpaceEditor(space: nil)
        case .newList: createPlusMenuFolder()
        case .newTab: openCommandBar(.newTab)
        case .newBoost: performBoostCommand("newBoost")
        case .editBoost: performBoostCommand("editBoost")
        // Arc passes right (3) or bottom (5) from the split orientation;
        // Crack's Add Split View already adds along the current orientation.
        case .newRightSplit, .newBottomSplit: addSplitPane()
        case .newEasel, .separator: break
        }
    }

    /// Two or more picks go into a new sorted, untitled folder; otherwise an
    /// untitled folder goes at the end of the current Space's Pinned. Both start
    /// renaming like the other untitled creations.
    func createPlusMenuFolder() {
        let ui = sidebarUI
        let picks = ui.multiSelection.count > 1 ? ui.orderedPicks(in: store) : []
        let folder = picks.isEmpty
            ? store.createFolder(named: nil, in: store.focusedSpace.pinnedContainerID)
            : store.createFolder(fromItems: picks, inSpace: store.focusedSpaceID)
        if let folder { ui.revealNewFolderForRename(folder.id, in: store, window: window) }
    }
}

extension SidebarPlusMenu {
    /// Item images: the plus menu's bundle assets, or SF Symbols at 20 pt medium
    /// with Arc's accessibility descriptions.
    @MainActor
    static func image(for type: SidebarPlusMenuItemType) -> NSImage? {
        func asset(_ name: String) -> NSImage? { CrackIconResources.asset(name, bundle: "ARC_SidebarPlusButton") }
        func symbol(_ name: String, _ description: String) -> NSImage? {
            NSImage(systemSymbolName: name, accessibilityDescription: description)?
                .withSymbolConfiguration(.init(pointSize: 20, weight: .medium))
        }
        switch type {
        case .newSpace: return asset("add-space")
        case .newList: return symbol("folder", "New folder image")
        case .newTab: return asset("add-tab")
        case .newEasel: return symbol("scribble", "New easel image")
        case .newBoost, .editBoost: return asset("boost_legacy")
        case .newRightSplit: return asset("split-add-right")
        case .newBottomSplit: return asset("split-add-bottom")
        case .separator: return nil
        }
    }
}
