import AppKit

/// SplitRow's actions, moved out unchanged so the SwiftUI row (drag images,
/// Manage Spaces previews) and the AppKit list cell (SidebarSplitCellView)
/// share them, as SidebarTabCommands / SidebarFolderCommands do for tab and
/// folder rows.
@MainActor
struct SidebarSplitCommands {
    let item: SidebarItem
    let section: SidebarSection
    let store: SidebarStore
    let ui: SidebarUIState
    let actions: SidebarActions
    let favicons: FaviconCache
    let bindings: KeyBindingRegistry?
    /// The row's popover anchor (icon picker, close bounce).
    let anchor: () -> NSView?
    /// Previews select through their owner instead of the window's store.
    var onSelect: ((UUID) -> Void)? = nil

    var children: [SidebarItem] { store.children(of: item.id).filter { $0.isTab } }
    var closeAction: SidebarTabCloseAction { store.sidebarCloseAction(for: item.id) }

    // MARK: Panes (SplitChildCell)

    func selectPane(_ id: UUID) {
        if let onSelect { onSelect(id) }
        else { store.selectTab(id) }
    }

    /// The pane is part of its split's outline row (Arc selects rows), so
    /// ⌘/⇧-click picks the split row and a plain click resets the picks.
    func paneClicked(_ id: UUID, event: NSEvent) {
        guard onSelect == nil else { selectPane(id); return }
        let flags = event.modifierFlags.intersection([.command, .shift])
        if !flags.isEmpty {
            ui.pick(id, range: flags.contains(.shift), in: store)
            return
        }
        ui.clearPicks(anchor: ui.selectionRowID(for: id, in: store))
        selectPane(id)
    }

    /// Option-click un-splits instead of closing (Arc flag
    /// option-click-split-tab-close-button-to-unsplit).
    func closePane(_ id: UUID) {
        if NSEvent.modifierFlags.contains(.option) { store.separateFromSplit(id) } else { actions.closeTab(id) }
    }

    func paneDragStarted(_ id: UUID) {
        ui.dragSourceSpaceID = store.spaceID(ofItem: id) ?? store.focusedSpaceID
        // A pane of a picked split drags the picked group.
        ui.draggingID = ui.dragSourceID(for: id, in: store)
    }

    func dragEnded() {
        ui.draggingID = nil
        ui.listDrop = nil
    }

    // MARK: Custom info (SplitCustomInfoRow)

    func customInfoClicked(event: NSEvent) {
        // Sidebar rows pick with ⌘/⇧ like tab rows (Arc's outline
        // selection is per row); previews only select.
        if onSelect == nil {
            let flags = event.modifierFlags.intersection([.command, .shift])
            if !flags.isEmpty { ui.pick(item.id, range: flags.contains(.shift), in: store); return }
            ui.clearPicks(anchor: item.id)
        }
        let children = children
        let target = item.split?.focusTabID.flatMap { focused in children.contains(where: { $0.id == focused }) ? focused : nil } ?? children.first?.id
        if let target { selectPane(target) }
    }

    func customInfoDragStarted() {
        ui.dragSourceSpaceID = store.spaceID(ofItem: item.id) ?? store.focusedSpaceID
        ui.draggingID = item.id
    }

    // MARK: Group close and menu (SplitRow)

    func closeGroup() {
        // The panes' pages are asked first; the row bounces only when it closes.
        actions.closeWhenPagesAgree([item.id]) { agreed in
            guard agreed.contains(item.id) else { return }
            if closeAction == .closeAndKeepPinned {
                SidebarNativeCloseAnimation.deselect(from: anchor())
            }
            actions.closeSplitGroup(item.id)
        }
    }

    private func shortcut(_ action: String) -> SidebarSplitMenuShortcut? {
        bindings?.validShortcut(for: action).map { SidebarSplitMenuShortcut(key: $0.key, modifiers: $0.flags) }
    }

    func menuState(selectedChildID: UUID?) -> SidebarSplitMenuState {
        let selected = selectedChildID != nil
        return SidebarSplitMenuState(vertical: item.split?.orientation == .vertical, panes: children.map { child in
            let image = (CrackIconResources.nsImage(for: child.customIcon, size: 16)
                         ?? favicons.image(forKey: child.tab?.iconKey))?.copy() as? NSImage
            image?.size = NSSize(width: 16, height: 16)
            return SidebarSplitMenuPane(id: child.id, title: actions.tabDisplayTitle(child), image: image,
                muted: child.tab?.muted ?? false,
                // CEF currently lacks Arc's native audible-state validator.
                // Keep Crack's existing mute action available; this is an adaptation.
                canMute: true, copyShortcut: selectedChildID == child.id ? shortcut("copyURL") : nil)
        }, destinations: menuDestinations, canArchiveBelow: section == .today,
        duplicateShortcut: shortcut("duplicateTab"), renameShortcut: selected ? shortcut("renameTab") : nil)
    }

    private var menuDestinations: [SidebarSplitMenuDestination] {
        // Arc's ordinary split Move to builder creates direct Space actions;
        // the action's destination preserves pinned/unpinned context.
        let currentSpace = store.spaceID(ofItem: item.id)
        return store.orderedSpaces.map { space in
            let target: UUID
            switch section {
            case .today: target = space.todayContainerID
            case .pinned: target = space.pinnedContainerID
            case .favorites: target = space.favoritesContainerID
            }
            return SidebarSplitMenuDestination(id: space.id, title: space.title, enabled: item.parentID != target,
                image: SidebarSpaceMoveMenu.image(for: space), checked: space.id == currentSpace)
        }
    }

    func performMenuAction(_ action: SidebarSplitMenuAction) {
        guard store.item(item.id)?.isSplit == true else { return }
        switch action {
        case .separateAll: store.separateAll(item.id)
        case .flipOrientation: store.flipSplitOrientation(item.id)
        case .changeIcon:
            if let anchor = anchor() { SidebarSplitIconPopover.shared.show(item: item, store: store, from: anchor) }
        case .rename: ui.renamingID = item.id
        case .duplicate: store.duplicateSidebarItem(item.id)
        case .move(let spaceID): store.moveTab(item.id, toSpace: spaceID)
        case .moveToNewSpace: actions.moveToNewSpace([item.id])
        case .archive:
            actions.closeWhenPagesAgree([item.id]) { agreed in
                if agreed.contains(item.id) { store.archiveSidebarItem(item.id, reason: .manual) }
            }
        case .archiveBelow: store.archiveItemsBelow(item.id)
        case .separatePane(let id): store.separateFromSplit(id)
        case .mutePane(let id):
            guard let tab = store.item(id)?.tab else { return }
            store.setMuted(id, !tab.muted)
            actions.performAction("muteTab:\(id)")
        case .copyPaneLink(let id), .copyPaneMarkdown(let id):
            guard let tab = store.item(id)?.tab else { return }
            let value: String
            if case .copyPaneMarkdown = action {
                value = "[\(store.item(id)?.displayTitle ?? tab.url)](\(tab.url))"
            } else { value = tab.url }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        case .archivePane(let id):
            actions.closeWhenPagesAgree([id]) { agreed in
                if agreed.contains(id) { store.archiveTab(id, reason: .manual) }
            }
        }
    }
}
