import AppKit

/// Arc's dialog sheets for sidebar operations that Crack used to do inline or
/// without asking.
extension MainWindowController {
    /// Rename Tab…. Rename runs the same item-title update that the inline field
    /// also ends in; Crack's store rename is that path.
    func presentRenameTabDialog(_ id: UUID) {
        guard store.item(id) != nil, let window else { return }
        var token: BrowserDialogToken?
        token = BrowserDialogPresenter.shared.present(.renameTab(sidebarUI.renameTitleProvider(id)), for: window) {
            [weak self] response in
            defer { token = nil }
            guard response == .primary, let self, let text = token?.text, self.store.item(id) != nil else { return }
            self.store.rename(id, to: text)
        }
    }

    /// Rename for a Favorite: select the favorite, then Rename Tab… for it.
    func renameFavoriteInDialog(_ id: UUID) {
        guard store.isFavorite(id), store.item(id)?.isTab == true else { return }
        store.selectTab(id)
        presentRenameTabDialog(id)
    }

    /// New Folder…: whether the current picks move in is fixed when the sheet
    /// opens (more than one pick). Create puts the folder at the end of the
    /// current Space's Pinned with the typed name and does not start renaming;
    /// the current picks move in when asked to.
    func presentNewFolderDialog() {
        guard let window else { return }
        let moveCurrentItems = sidebarUI.multiSelection.count > 1
        var token: BrowserDialogToken?
        token = BrowserDialogPresenter.shared.present(.newFolder(), for: window) { [weak self] response in
            defer { token = nil }
            guard response == .primary, let self, let text = token?.text else { return }
            let pinned = self.store.focusedSpace.pinnedContainerID
            let picks = moveCurrentItems ? self.sidebarUI.orderedPicks(in: self.store) : []
            if picks.isEmpty {
                self.store.createFolder(named: text, in: pinned)
            } else {
                self.store.createFolder(fromItems: picks, parent: pinned, named: text)
            }
        }
    }

    /// Unless the close skips confirmation or folder archiving is on (it is off
    /// by default), a folder that holds pages asks first. "Delete Folder" lets
    /// the close go on, Cancel stops it. The title names the folder when it has a
    /// title. Crack has no Live Folders.
    func deleteFolderConfirmingIfNeeded(_ id: UUID) {
        guard let folder = store.item(id), folder.isFolder else { return }
        guard store.containsPages(under: id), let window else { store.deleteFolder(id); return }
        let name = folder.title.flatMap { $0.isEmpty ? nil : $0 }
        BrowserDialogPresenter.shared.present(.deleteFolder(named: name, appPicture: CrackDialogPictures.appMark),
                                              for: window) { [weak self] response in
            guard response == .primary, let self, self.store.item(id)?.isFolder == true else { return }
            self.store.deleteFolder(id)
        }
    }
}
