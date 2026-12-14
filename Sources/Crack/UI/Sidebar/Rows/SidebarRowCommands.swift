import AppKit
import SwiftUI

/// The actions of one sidebar tab row: selection, close, rename commit and
/// its context menu. TabRow (SwiftUI) and SidebarTabCellView (AppKit) share
/// this, so both row paths keep one behavior.
@MainActor
struct SidebarTabCommands {
    let item: SidebarItem
    let section: SidebarSection
    let store: SidebarStore
    let ui: SidebarUIState
    let actions: SidebarActions
    /// The row's view: the close bounce's layer host and the menu's window.
    let anchor: () -> NSView?

    private var tab: TabData { item.tab! }
    var pinned: Bool { section != .today }
    var closeAction: SidebarTabCloseAction { store.sidebarCloseAction(for: item.id) }

    /// The rows the close button (and the middle button) closes: only this
    /// row, also when it is one of several picks, as in Arc. Crack used to close
    /// every pick.
    func closeGroup(isInMultiGroup: Bool) -> [UUID] { [item.id] }

    /// The middle button runs the close button's action (base cell
    /// otherMouseDown:, see SidebarRowInteractionView.onMiddleClick).
    func middleClicked() { closeTabs([item.id], fromHoverButton: true) }

    func toggleMuted() {
        guard let current = store.item(item.id)?.tab else { return }
        store.setMuted(item.id, !current.muted)
        actions.performAction("muteTab:\(item.id)")
    }

    func resetIconClicked(modifiers: NSEvent.ModifierFlags) {
        ui.clearPicks(anchor: item.id)
        switch SidebarPinnedResetAction(modifiers: modifiers) {
        case .reset: actions.resetPinnedTab(item.id)
        case .separateCurrent: actions.separateCurrentPageFromPinned(item.id)
        }
    }

    /// A click that reaches the row's release (its mouse-down did not select).
    /// Option, alone or with other modifiers, never changes the selection: Arc
    /// keeps the list's current selection while Option is held. The click itself
    /// reaches Arc's cell on mouse-up, and the result depends on the exact
    /// modifier set:
    /// - exactly ⌥: add the row as the last pane of the current content. See
    ///   openInSplitAsLastPane.
    /// - exactly ⌥⌘: Arc's handling is not known, so Crack leaves the selection
    ///   alone.
    /// - other ⌥ combinations: unknown (they depend on AppKit's action dispatch
    ///   for that click); Crack leaves the selection alone.
    /// A second press (clickCount > 1) goes to the separate double-click path
    /// before any modifier test, so the double-click rename keeps working with
    /// Option held.
    func select(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if modifiers.contains(.option), event.clickCount != 2 {
            if modifiers == .option, event.clickCount == 1 { actions.openInSplitAsLastPane(item.id) }
            return
        }
        let flags = modifiers.intersection([.command, .shift])
        if !flags.isEmpty {
            ui.pick(item.id, range: flags.contains(.shift), in: store)
        } else if event.clickCount == 2 {
            ui.beginTabDoubleClickRename(item.id)
        } else {
            ui.clearPicks(anchor: item.id)
            store.selectTab(item.id)
        }
    }

    /// The leading icon's own action (also its accessibility press).
    func iconPressed(navigatedAway: Bool) {
        if navigatedAway { resetIconClicked(modifiers: NSApp.currentEvent?.modifierFlags ?? []) }
        else { ui.clearPicks(anchor: item.id); store.selectTab(item.id) }
    }

    /// The row's accessibility press.
    func accessibilityPress(commitRename commit: (() -> Void)?) {
        commit?()
        ui.clearPicks(anchor: item.id)
        store.selectTab(item.id)
    }

    func commitRename(_ text: String) {
        store.rename(item.id, to: text)
        ui.renamingID = nil
    }

    func titleClick(contains: @escaping (NSPoint) -> Bool) -> SidebarRowTitleClick {
        SidebarRowTitleClick(
            isEligible: { [store, item] in store.selectedTabID == item.id },
            contains: contains,
            perform: { [store, ui, item] in
                guard store.selectedTabID == item.id, !ui.multiSelection.contains(item.id),
                      store.item(item.id)?.isTab == true else { return false }
                ui.renamingID = item.id
                return true
            })
    }

    func mouseDown(_ event: NSEvent) -> Bool {
        guard event.clickCount == 1,
              event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty else { return false }
        ui.captureRenameMouseDown(item.id, title: actions.tabDisplayTitle(item))
        guard !ui.multiSelection.contains(item.id) else { return false }
        store.recordSidebarMouseDownSelection(to: item.id)
        select(event)
        return true
    }

    func prepareDrag() {
        if ui.group(for: item.id, in: store).count == 1 { store.selectTab(item.id) }
    }

    func dragStarted() {
        ui.dragSourceSpaceID = store.focusedSpaceID
        ui.draggingID = item.id
    }

    func dragEnded() {
        ui.draggingID = nil
        ui.listDrop = nil
    }

    func closeTabs(_ ids: [UUID], fromHoverButton: Bool = false) {
        // The pages are asked first. Only the rows whose pages agreed close.
        actions.closeWhenPagesAgree(ids) { agreed in
            // The open tab goes last so closing it doesn't hop through tabs about to close.
            let open = store.selectedTabID.map { ui.selectionRowID(for: $0, in: store) }
            let ordered = agreed.filter { $0 != open } + agreed.filter { $0 == open }
            if fromHoverButton && closeAction == .closeAndKeepPinned && !agreed.isEmpty {
                SidebarNativeCloseAnimation.deselect(from: anchor())
            }
            for id in ordered {
                // A picked split row closes as its group (the split cell's own control).
                if store.item(id)?.isSplit == true { actions.closeSplitGroup(id) }
                else if fromHoverButton && store.sidebarCloseAction(for: id) == .archive { store.archiveTab(id, reason: .manual) }
                else { actions.closeTab(id) }
            }
            ui.multiSelection.subtract(ids)
            // A lone remaining pick (for example a folder) is not a selection.
            if ui.multiSelection.count < 2, !ui.multiSelection.isEmpty { ui.multiSelection = [] }
        }
    }

    func makeContextMenu() -> NSMenu? {
        guard store.item(item.id)?.isTab == true else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let ids = ui.group(for: item.id, in: store)
        if ids.count > 1 {
            // Picks can include folder rows (Arc's list selection). Moving to a Space
            // carries a folder with its children, so the move uses every pick. What Arc
            // does when closing a picked folder is unknown: Crack closes only the picked
            // tabs and splits. Arc's shared menu section offers New Folder for any pick
            // set, folders included.
            let closable = ids.filter { store.item($0)?.isFolder != true }
            // An incognito window's single Space has no other Space or folder
            // to move into.
            if !store.isIncognitoWindow {
                menu.addItem(moveTabMenu(for: ids))
                if closable.count == ids.count { addMoveToFolderMenu(for: ids, to: menu) }
            }
            SidebarNewFolderFromPicks.addItem(to: menu, for: item.id, store: store, ui: ui, window: { anchor()?.window })
            menu.addItem(.separator())
            menu.addItem(SidebarContextMenuAction.item("Close \(closable.count) Tabs") { closeTabs(closable) })
            menu.addItem(SidebarContextMenuAction.item("Deselect All") { ui.clearPicks() })
        } else {
            addSingleTabMenu(to: menu)
        }
        return menu
    }

    private func moveTabMenu(for ids: [UUID]) -> NSMenuItem {
        let sourceSpaceID = store.spaceID(ofItem: item.id)
        return SidebarSpaceMoveMenu.item(spaces: store.orderedSpaces, currentSpaceID: sourceSpaceID) { destination in
            guard let sourceSpaceID, store.moveSidebarItems(ids, fromSpace: sourceSpaceID, toSpace: destination) else { return }
            ui.clearPicks()
        } moveToNewSpace: {
            actions.moveToNewSpace(ids)
        }
    }

    /// Move to Folder for this tab, or for every picked tab. Arc's single-item
    /// menus have no New Folder entry: its multi-item section adds one only for
    /// more than one item, see SidebarNewFolderFromPicks.
    private func addMoveToFolderMenu(for ids: [UUID], to menu: NSMenu) {
        let folders = store.children(of: store.focusedSpace.pinnedContainerID).filter { $0.isFolder }
        if !folders.isEmpty {
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            for folder in folders {
                let destination = SidebarContextMenuAction.item(folder.title ?? "Folder") {
                    withAnimation(.snappy(duration: 0.22, extraBounce: 0)) { store.moveItems(ids, to: folder.id, index: nil) }
                }
                destination.isEnabled = !ids.allSatisfy { store.item($0)?.parentID == folder.id }
                submenu.addItem(destination)
            }
            let title = ids.count > 1 ? "Move \(ids.count) Tabs to Folder" : "Move to Folder"
            let move = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            move.submenu = submenu
            menu.addItem(move)
        }
    }

    private func addSingleTabMenu(to menu: NSMenu) {
        // Arc's incognito tab menu lacks Move to; the incognito Space also has
        // no Pinned section, Favorites or folders, so those entries are omitted.
        let incognito = store.isIncognitoWindow
        if !incognito {
            if pinned {
                menu.addItem(SidebarContextMenuAction.item("Remove Pin") { store.archiveTab(item.id, reason: .manual) })
            } else {
                menu.addItem(SidebarContextMenuAction.item("Pin Tab") { store.pinTab(item.id) })
            }
            if store.isFavorite(item.id) {
                menu.addItem(SidebarContextMenuAction.item("Remove from Favorites") { store.removeFromFavorites(item.id) })
            } else {
                menu.addItem(SidebarContextMenuAction.item("Add to Favorites") { store.addToFavorites(item.id) })
            }
            menu.addItem(.separator())
        }
        menu.addItem(SidebarContextMenuAction.item("Rename…") { ui.renamingID = item.id })
        if item.title != nil {
            menu.addItem(SidebarContextMenuAction.item("Use Page Title") { store.rename(item.id, to: nil) })
        }
        menu.addItem(SidebarContextMenuAction.item("Duplicate") { store.duplicateTab(item.id) })
        menu.addItem(SidebarContextMenuAction.item("Copy Link") { actions.performAction("copyLink:\(item.id)") })
        menu.addItem(SidebarContextMenuAction.item(tab.muted ? "Unmute" : "Mute") {
            store.setMuted(item.id, !tab.muted)
            actions.performAction("muteTab:\(item.id)")
        })
        if pinned {
            menu.addItem(.separator())
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            let replace = SidebarContextMenuAction.item("Replace Pinned URL with Current") {
                actions.replacePinnedTab(item.id)
            }
            replace.isEnabled = actions.canReplacePinnedTab(item.id)
            submenu.addItem(replace)
            submenu.addItem(SidebarContextMenuAction.item("Edit…") { actions.editPinnedPage(item.id) })
            let edit = NSMenuItem(title: "Edit Pinned Page", action: nil, keyEquivalent: "")
            edit.submenu = submenu
            menu.addItem(edit)
        }
        if !incognito {
            menu.addItem(.separator())
            menu.addItem(moveTabMenu(for: [item.id]))
            addMoveToFolderMenu(for: [item.id], to: menu)
        }
        menu.addItem(.separator())
        menu.addItem(SidebarContextMenuAction.item(pinned ? "Close" : "Archive") { actions.closeTab(item.id) })
    }
}

/// FolderRow's and SidebarFolderCellView's shared actions.
@MainActor
struct SidebarFolderCommands {
    let item: SidebarItem
    let store: SidebarStore
    let ui: SidebarUIState
    let actions: SidebarActions
    /// The folder icon's view: the popover anchor and the menu's window.
    let iconAnchor: () -> NSView?
    /// Shows the icon picker (the row keeps its popover-showing state).
    let showIconPicker: () -> Void

    func toggleExpanded(expanded: Bool) { store.setExpanded(item.id, !expanded) }

    /// A folder row's mouse-down: ⌃ opens the menu; a ⇧/⌘ left click is left to
    /// the list's row selection, so the folder row joins a pick (kept only with
    /// other rows, see SidebarUIState.pick); other clicks, Option included,
    /// toggle it.
    func click(_ event: NSEvent, expanded: Bool) {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option])
        let flags = modifiers.intersection([.command, .shift])
        guard !flags.isEmpty else { toggleExpanded(expanded: expanded); return }
        // The proposal filter keeps the selection while Option is held.
        if !modifiers.contains(.option) { ui.pick(item.id, range: flags.contains(.shift), in: store) }
    }

    func dragStarted() { ui.dragSourceSpaceID = store.focusedSpaceID; ui.draggingID = item.id }
    func dragEnded() { ui.draggingID = nil; ui.listDrop = nil }

    func tooltipTitle() -> String { "\(item.displayTitle) (\(store.tabs(under: item.id).count))" }

    func commitRename(_ text: String) {
        store.rename(item.id, to: text)
        ui.renamingID = nil
    }

    func makeContextMenu() -> NSMenu? {
        guard let folder = store.item(item.id), folder.isFolder else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(SidebarContextMenuAction.item("New Nested Folder…", createNestedFolder))
        menu.addItem(SidebarContextMenuAction.item("Copy Folder Name") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(folder.displayTitle, forType: .string)
        })
        menu.addItem(.separator())
        menu.addItem(SidebarContextMenuAction.item("Change Icon…", showIconPicker))
        if folder.customIcon != nil {
            menu.addItem(SidebarContextMenuAction.item("Remove Icon") { store.setFolderCustomIcon(nil, for: folder.id) })
        }
        menu.addItem(SidebarContextMenuAction.item("Rename…") {
            if store.item(folder.id)?.isFolder == true { ui.renamingID = folder.id }
        })
        menu.addItem(.separator())

        menu.addItem(SidebarSpaceMoveMenu.item(spaces: store.orderedSpaces,
            currentSpaceID: store.spaceID(ofItem: folder.id), move: { spaceID in
                guard store.item(folder.id)?.isFolder == true,
                      store.spaceID(ofItem: folder.id) != spaceID else { return }
                store.moveTab(folder.id, toSpace: spaceID)
            }, moveToNewSpace: {
                if store.item(folder.id)?.isFolder == true { actions.moveToNewSpace([folder.id]) }
            }))
        // Arc's folder menu appends the shared multi-item section, whose New Folder
        // entry needs more than one item.
        SidebarNewFolderFromPicks.addItem(to: menu, for: folder.id, store: store, ui: ui, window: { iconAnchor()?.window })
        menu.addItem(.separator())
        menu.addItem(SidebarContextMenuAction.item("Delete Folder (archives tabs)") { actions.deleteFolder(folder.id) })
        return menu
    }

    func createNestedFolder() {
        let parentID = item.id
        guard store.item(parentID)?.isFolder == true,
              let spaceID = store.spaceID(ofItem: parentID), let window = iconAnchor()?.window else { return }
        // Arc's createSublist supplies a nil title and an append position.
        let folder = store.createFolder(named: nil, in: parentID)
        store.setExpanded(parentID, true)
        store.scrollToHighlightedSidebarItem(folder.id)
        // Same flags as the other untitled creations, plus the parent checks.
        ui.beginFolderRenameAfterInsertion(folder.id) { [weak store, weak window] in
            guard let store, let window, window.isVisible, window.acceptsFirstMouseWithinBrowserWindowFamily,
                  store.focusedSpaceID == spaceID, store.spaceID(ofItem: folder.id) == spaceID,
                  store.item(folder.id)?.parentID == parentID else { return false }
            return store.isFullyExpanded(parentID)
        }
    }

    func presentIconPicker(onShow: () -> Void, onClose: @escaping () -> Void) {
        guard let anchor = iconAnchor() else { return }
        onShow()
        SidebarIconPopover.shared.show(kind: .folder, selection: item.customIcon, from: anchor,
                                       onClose: onClose) { [store, item] icon in
            store.setFolderCustomIcon(icon, for: item.id)
        }
    }
}

/// Arc's "New Folder with N Items", offered only for more than one item. It
/// creates an untitled, sorted folder from the selection in the current Space.
/// See SidebarStore.createFolder(fromItems:inSpace:parent:).
@MainActor
enum SidebarNewFolderFromPicks {
    static func title(count: Int) -> String { "New Folder with \(count) Items" }

    static func addItem(to menu: NSMenu, for rowID: UUID, store: SidebarStore, ui: SidebarUIState,
                        window: @escaping () -> NSWindow?) {
        let picks = ui.folderCreationPicks(for: rowID, in: store)
        guard picks.count > 1 else { return }
        menu.addItem(SidebarContextMenuAction.item(title(count: picks.count)) {
            let window = window()
            let current = ui.folderCreationPicks(for: rowID, in: store)
            guard current.count > 1,
                  let folder = store.createFolder(fromItems: current, inSpace: store.focusedSpaceID) else { return }
            ui.revealNewFolderForRename(folder.id, in: store, window: window)
        })
    }
}
