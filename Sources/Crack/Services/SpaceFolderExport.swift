import Foundation

extension SidebarStore {
    /// Arc's menu calls WindowAction.SpaceAction.turnSpaceIntoFolder. Move the
    /// Space-owned trees, keeping Profile-owned Favorites and browsing identity.
    @discardableResult
    func turnSpaceIntoFolder(_ sourceID: UUID, destination destinationID: UUID) -> UUID? {
        guard sourceID != destinationID, let source = spaces[sourceID], let destination = spaces[destinationID] else { return nil }
        let folder = createFolder(named: source.title, in: destination.pinnedContainerID)
        let children = children(of: source.pinnedContainerID) + children(of: source.todayContainerID)
        moveItems(children.map(\.id), to: folder.id, index: nil)
        setExpanded(folder.id, true)
        deleteSpace(sourceID, source: .internalCleanup)
        saveAll()
        return folder.id
    }
}
