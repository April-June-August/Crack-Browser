import Foundation

/// Arc has two one-way TypeTravel operations, not one Favorite toggle.
struct SidebarFavoriteCommand: Equatable {
    enum Operation: Equatable { case favorite, unfavorite }

    let itemIDs: [UUID]
    let destinationID: UUID
    let operation: Operation
}

extension SidebarStore {
    func favoriteCommand(_ operation: SidebarFavoriteCommand.Operation,
                         selectedIDs: Set<UUID>, fallbackItemID: UUID?) -> SidebarFavoriteCommand? {
        // An incognito Space has no Favorites.
        guard !isIncognitoWindow else { return nil }
        // A nonempty sidebar selection precedes focused content.
        let requested = selectedIDs.isEmpty ? Set(fallbackItemID.map { [$0] } ?? []) : selectedIDs
        guard !requested.isEmpty else { return nil }
        for id in requested {
            guard let item = item(id), item.isTab || item.isSplit else { return nil }
            switch (operation, rootContainer(of: id)) {
            case (.favorite, .pinned), (.favorite, .today), (.unfavorite, .favorites): break
            default: return nil
            }
            // Native top-app validation visits the selected root and descendants.
            // Folders cannot be moved into this section, including nested ones.
            if item.isSplit, item.children.contains(where: { self.item($0)?.isTab != true }) { return nil }
        }
        // The global mover rejects multiple source profiles as one operation.
        guard Set(requested.map { profileID(for: $0) }).count == 1 else { return nil }
        let destination = operation == .favorite ? focusedSpace.favoritesContainerID : focusedSpace.todayContainerID
        if operation == .favorite,
           children(of: destination).count + requested.count > 12 { return nil }

        // Adapt Crack's Set selection to its existing ordered batch-move transport.
        var ordered: [UUID] = []
        var visited = Set<UUID>()
        func walk(_ parent: UUID) {
            for child in children(of: parent) where visited.insert(child.id).inserted {
                if requested.contains(child.id) { ordered.append(child.id) }
                if child.isFolder || child.isSplit { walk(child.id) }
            }
        }
        for space in [focusedSpace] + orderedSpaces.filter({ $0.id != focusedSpaceID }) {
            walk(space.favoritesContainerID)
            walk(space.pinnedContainerID)
            walk(space.todayContainerID)
        }
        guard ordered.count == requested.count else { return nil }
        return SidebarFavoriteCommand(itemIDs: ordered, destinationID: destination, operation: operation)
    }

    @discardableResult
    func performFavoriteCommand(_ operation: SidebarFavoriteCommand.Operation,
                                selectedIDs: Set<UUID>, fallbackItemID: UUID?) -> Bool {
        guard let command = favoriteCommand(operation, selectedIDs: selectedIDs, fallbackItemID: fallbackItemID) else { return false }
        if operation == .favorite {
            // Retain the existing tile-color transport while recording one move.
            withUndoableAction(named: "Move Item", locationsOnly: true) {
                for id in command.itemIDs { addToFavorites(id, in: focusedSpaceID) }
            }
        } else {
            // Native global destination.unpinned resolves absolute0; it does
            // not use the new-tabs-at-top preference or return to Pinned.
            moveItems(command.itemIDs, to: command.destinationID, index: 0)
        }
        return true
    }
}
