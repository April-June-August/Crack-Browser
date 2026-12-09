import Foundation

enum SidebarDragOperation: Equatable, Sendable {
    case move
    case copy
}

/// Arc's operation selection is separate from target validation. In particular,
/// a copy-compatible folder can still be rejected by the Favorites destination.
enum SidebarDragPolicy {
    struct Source: Equatable, Sendable {
        var allowsCopy: Bool
        var nativeHasLiveItemID: Bool
    }

    static func operation(for sources: [Source], optionPressed: Bool) -> SidebarDragOperation? {
        guard !sources.isEmpty else { return nil }
        let requestsCopy = optionPressed || sources.allSatisfy(\.nativeHasLiveItemID)
        return requestsCopy && sources.allSatisfy(\.allowsCopy) ? .copy : .move
    }

    /// The native Top Apps guard counts incoming identities that are not
    /// already direct children. It runs before the copy/move mutation.
    static func fitsFavorites(existingIDs: [UUID], incomingIDs: [UUID]) -> Bool {
        let incoming = Set(incomingIDs)
        let additional = incoming.subtracting(existingIDs).count
        return existingIDs.count + additional <= 12
    }


}

@MainActor
extension SidebarStore {
    func sidebarDragOperation(for itemIDs: [UUID], optionPressed: Bool) -> SidebarDragOperation? {
        let ids = sidebarDragUniqueIDs(itemIDs)
        guard !ids.isEmpty, ids.allSatisfy({ sidebarDragSourceIsInScope($0) }),
              !ids.contains(where: { sidebarDragTreeHasNativeLiveItem($0) }) else { return nil }
        let sources = ids.compactMap { items[$0] }.map {
            SidebarDragPolicy.Source(allowsCopy: $0.isTab || $0.isFolder || $0.isSplit,
                                     nativeHasLiveItemID: $0.tab?.nativeHasLiveItemID == true)
        }
        guard let operation = SidebarDragPolicy.operation(for: sources, optionPressed: optionPressed) else { return nil }
        // Current runtime coverage is ordinary single-tab copy. Reject the
        // whole unsupported batch rather than silently copying its first ID.
        if operation == .copy, ids.count != 1 || items[ids[0]]?.isTab != true { return nil }
        return operation
    }

    func canPerformSidebarDrag(_ itemIDs: [UUID], to parentID: UUID, index: Int?,
                               operation: SidebarDragOperation) -> Bool {
        let ids = sidebarDragUniqueIDs(itemIDs)
        guard !ids.isEmpty, let parent = items[parentID], parent.isFolder || parent.container != nil,
              sidebarDragDestinationIsInScope(parentID),
              ids.allSatisfy({ sidebarDragSourceIsInScope($0) }),
              !ids.contains(where: { sidebarDragTreeHasNativeLiveItem($0) }) else { return false }
        if let index, !(0...parent.children.count).contains(index) { return false }
        for id in ids {
            guard let source = items[id], source.isTab || source.isFolder || source.isSplit,
                  id != parentID, !sidebarDragIsDescendant(parentID, of: id) else { return false }
        }
        if case .favorites? = rootContainer(of: parentID) {
            // Arc's initial Favorites guard, corroborated by real no-Option
            // and Option folder drops, is distinct from copy eligibility.
            guard ids.allSatisfy({ items[$0]?.isFolder != true }),
                  SidebarDragPolicy.fitsFavorites(existingIDs: parent.children, incomingIDs: ids) else { return false }
        }
        if case .today? = rootContainer(of: parentID), ids.contains(where: { items[$0]?.isFolder == true }) {
            // Native destination-context validation permits list/folder only
            // in Pinned. Import/general moves retain their flattening policy.
            return false
        }
        if operation == .copy {
            guard ids.count == 1, items[ids[0]]?.isTab == true,
                  items[ids[0]]?.tab?.url.isEmpty == false else { return false }
        }
        return true
    }

    /// `index` is the native collection/list proposal before source removal.
    /// Existing moveItems handles same-parent adjustment; callers must not
    /// subtract the source a second time. Return actual landing identities.
    @discardableResult
    func performSidebarDrag(_ itemIDs: [UUID], to parentID: UUID, index: Int?,
                            operation: SidebarDragOperation) -> [UUID] {
        let ids = sidebarDragUniqueIDs(itemIDs)
        guard canPerformSidebarDrag(ids, to: parentID, index: index, operation: operation) else { return [] }
        switch operation {
        case .copy:
            guard let copy = createSidebarDragCopy(of: ids[0], to: parentID, index: index) else { return [] }
            selectTab(copy.id)
            return [copy.id]
        case .move:
            let flattensFolders: Bool
            if case .today? = rootContainer(of: parentID) { flattensFolders = true } else { flattensFolders = false }
            var visited = Set<UUID>()
            func landingRows(_ values: [UUID]) -> [UUID] {
                values.flatMap { id -> [UUID] in
                    guard visited.insert(id).inserted, let item = items[id] else { return [] }
                    if flattensFolders, item.isFolder { return landingRows(item.children) }
                    return [id]
                }
            }
            let landingIDs = landingRows(ids)
            moveItems(ids, to: parentID, index: index)
            return landingIDs.filter { items[$0]?.parentID == parentID }
        }
    }

    private func sidebarDragUniqueIDs(_ ids: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        return ids.filter { seen.insert($0).inserted }
    }

    /// A dragged item may come from any Space of the focused profile. Arc keeps
    /// the drag session alive when hovering a Space dock item switches Space
    /// (0.1 s timer), and the new Space's tablist validator has no source-Space
    /// guard: per dragged item it only rejects dropping onto itself and marks a
    /// profile mismatch for an inter-profile confirmation.
    /// Crack adaptation: that confirmation is not implemented, so items of
    /// another profile stay rejected.
    private func sidebarDragSourceIsInScope(_ id: UUID) -> Bool {
        guard items[id] != nil, profileID(for: id) == focusedProfileID,
              let kind = rootContainer(of: id) else { return false }
        switch kind {
        case .favorites(let profileID): return profileID == focusedProfileID
        case .pinned(let spaceID), .today(let spaceID): return spaces[spaceID] != nil
        }
    }

    /// The destination is the focused Space's list (or the profile's
    /// Favorites): Arc's tablist accept sends its own Space ID.
    private func sidebarDragDestinationIsInScope(_ id: UUID) -> Bool {
        guard items[id] != nil, profileID(for: id) == focusedProfileID,
              let kind = rootContainer(of: id) else { return false }
        switch kind {
        case .favorites(let profileID): return profileID == focusedProfileID
        case .pinned(let spaceID), .today(let spaceID): return spaceID == focusedSpaceID
        }
    }

    private func sidebarDragTreeHasNativeLiveItem(_ id: UUID) -> Bool {
        var visited = Set<UUID>()
        func contains(_ id: UUID) -> Bool {
            guard visited.insert(id).inserted, let item = items[id] else { return false }
            return item.tab?.nativeHasLiveItemID == true || item.children.contains(where: contains)
        }
        // The native source predicate is known, but its insert/move lifecycle
        // is not enabled until it is understood. Do not infer it from ancestry.
        return contains(id)
    }

    private func sidebarDragIsDescendant(_ candidate: UUID, of ancestor: UUID) -> Bool {
        var current: UUID? = candidate
        var visited = Set<UUID>()
        while let id = current, visited.insert(id).inserted {
            if id == ancestor { return true }
            current = items[id]?.parentID
        }
        return false
    }
}
