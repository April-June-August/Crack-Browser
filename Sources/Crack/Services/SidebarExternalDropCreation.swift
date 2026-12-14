import Foundation

extension SidebarStore {
    /// External on-row drops insert at index 0 under the target. They do not
    /// inherit internal drag split rules. Before/after native proposals arrive
    /// as the resolved parent and index.
    ///
    /// A tab is never a valid parent: the sidebar does not list a tab's
    /// children, so the new tab would be invisible. Arc accepts a tab here.
    ///
    /// A split is a valid parent only if all `count` new panes fit, the same
    /// limit as an internal drag. The list proposes the place below it otherwise.
    func sidebarExternalDropLocation(_ target: SidebarListDrop.Target?, in spaceID: UUID,
                                     adding count: Int = 1) -> (parent: UUID, index: Int)? {
        guard spaces[spaceID] != nil else { return nil }
        let parentID: UUID
        let index: Int
        switch target {
        case .insert(let parent, let offset)?: parentID = parent; index = offset
        case .into(let item)?: parentID = item; index = 0
        default: return nil
        }
        guard let parent = item(parentID), !parent.isTab, (0...parent.children.count).contains(index) else { return nil }
        if parent.isSplit, parent.children.count + count > Self.maximumSplitPanes { return nil }
        switch rootContainer(of: parentID) {
        case .pinned(let owner)?, .today(let owner)?:
            guard owner == spaceID else { return nil }
        default: return nil
        }
        return (parentID, index)
    }

    /// A fresh identity for each normalized string, nil title, explicit insertion
    /// and default background presentation. Crack represents nil title as "".
    @discardableResult
    func createTabsFromSidebarDrop(_ strings: [String], in spaceID: UUID,
                                   target: SidebarListDrop.Target?, strategy suppliedStrategy: SidebarExternalInsertionStrategy? = nil) -> [UUID]? {
        guard !strings.isEmpty, strings.allSatisfy({ !$0.isEmpty }),
              let location = sidebarExternalDropLocation(target, in: spaceID, adding: strings.count),
              let space = spaces[spaceID], let profile = profile(space.profileID) else { return nil }
        // Arc's exact loose-URL parser is separate from Crack's command bar.
        // The supported per-profile SearchEngine templates are the existing
        // Crack adaptation of Arc's engine-owned search-template service.
        let strategy = suppliedStrategy ?? .absolute(parent: location.parent, index: location.index)
        func resolveStrategy() -> (parent: UUID, index: Int)? {
            switch strategy {
            case .absolute(let parent, let index):
                return sidebarExternalDropLocation(.insert(parent: parent, index: index), in: spaceID)
            case .relative(let anchor, let before):
                guard let parent = item(anchor)?.parentID,
                      let index = item(parent)?.children.firstIndex(of: anchor) else { return nil }
                return sidebarExternalDropLocation(.insert(parent: parent, index: index + (before ? 0 : 1)), in: spaceID)
            }
        }
        guard let initial = resolveStrategy(), initial.parent == location.parent, initial.index == location.index else { return nil }
        let urls = strings.map { SidebarExternalNavigation.looseURL($0)?.absoluteString ?? profile.searchEngine.searchURL($0) }
        var created: [UUID] = []
        for url in urls {
            // Each effect re-applies the original strategy. Absolute/after
            // insertions therefore reverse a batch; before-anchor preserves it.
            guard let next = resolveStrategy() else { return created.isEmpty ? nil : created }
            created.append(createTab(url: url, title: "", in: spaceID, select: false,
                                     parent: next.parent, index: next.index).id)
        }
        return created
    }
}
