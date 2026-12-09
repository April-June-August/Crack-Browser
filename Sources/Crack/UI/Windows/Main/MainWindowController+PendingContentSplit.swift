import AppKit

extension MainWindowController {
    /// Dropping the current single page into a new pane keeps that page and
    /// asks for the second page. Until the command is committed, the empty
    /// pane belongs to this window and is absent from the sidebar model.
    /// Arc's current-window membership check also accepts pinned sources;
    /// completion applies the split creation's saved-copy policy.
    @discardableResult
    func beginPendingContentSplit(sourceID: UUID, sourceIndex: Int, orientation: SplitOrientation) -> Bool {
        CommandInputTrace.record("pending.begin", controller: commandBar,
                                 values: ["sourceIndex": sourceIndex])
        guard store.visiblePaneTabIDs(in: store.focusedSpaceID) == [sourceID],
              store.item(sourceID)?.isTab == true,
              let pending = PendingContentSplit(sourceID: sourceID, spaceID: store.focusedSpaceID,
                profileID: store.profileID(for: sourceID), sourceIndex: sourceIndex, orientation: orientation) else { return false }
        pendingContentSplit = pending
        sidebarUI.pendingEmptyPaneID = pending.emptyPaneID
        refresh()
        CommandInputTrace.record("pending.afterRefresh", controller: commandBar)
        openCommandBar(.newTab)
        CommandInputTrace.record("pending.afterOpen", controller: commandBar)
        return true
    }

    func reconcilePendingContentSplit() {
        guard let pending = pendingContentSplit else { return }
        guard store.focusedSpaceID == pending.spaceID,
              store.selectedTabID == pending.sourceID,
              store.profileID(for: pending.sourceID) == pending.profileID,
              store.visiblePaneTabIDs(in: pending.spaceID) == [pending.sourceID],
              store.item(pending.sourceID)?.isTab == true else {
            pendingContentSplit = nil
            sidebarUI.pendingEmptyPaneID = nil
            return
        }
    }

    func cancelPendingContentSplit() {
        guard pendingContentSplit != nil else { return }
        pendingContentSplit = nil
        sidebarUI.pendingEmptyPaneID = nil
        refresh()
    }

    @discardableResult
    func completePendingContentSplit(url: String) -> Bool {
        reconcilePendingContentSplit()
        guard let pending = pendingContentSplit, !url.isEmpty else { return false }
        // Clear presentation state before any store notification can refresh
        // it against the new sidebar group. The existing page/runtime is kept.
        pendingContentSplit = nil
        sidebarUI.pendingEmptyPaneID = nil
        store.withSplitCreationUndo {
            let created = store.createTab(url: url, select: false)
            let order = pending.paneIDs.map { $0 == pending.emptyPaneID ? created.id : $0 }
            guard let split = store.createSplit(with: order, at: pending.sourceID) else { return }
            if split.split?.orientation != pending.orientation { store.flipSplitOrientation(split.id) }
            store.selectTab(created.id)
        }
        refresh()
        return true
    }
}
