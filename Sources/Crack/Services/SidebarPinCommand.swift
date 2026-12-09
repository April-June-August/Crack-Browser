import Foundation

/// The Pin/Unpin menu command has a narrower context than a generic move.
struct SidebarPinCommand: Equatable {
    enum Operation: Equatable { case pin, unpin }

    let itemIDs: [UUID]
    let destinationID: UUID
    let operation: Operation

    var menuTitle: String {
        let verb = operation == .pin ? "Pin" : "Unpin"
        return "\(verb) \(itemIDs.count == 1 ? "Tab" : "Tabs")"
    }
}

extension SidebarStore {
    /// Native commands prefer nonempty sidebar multi-selection. Only when it
    /// is empty do they resolve the focused content's SidebarItemID.
    /// Crack supplies that fallback through its existing focused-pane selection.
    func pinTabCommand(selectedIDs: Set<UUID>, fallbackItemID: UUID?) -> SidebarPinCommand? {
        // An incognito Space has no Pinned container to pin into.
        guard !isIncognitoWindow else { return nil }
        let requested = selectedIDs.isEmpty ? Set(fallbackItemID.map { [$0] } ?? []) : selectedIDs
        guard !requested.isEmpty else { return nil }

        var operation: SidebarPinCommand.Operation?
        for id in requested {
            guard let item = item(id), item.isTab || item.isFolder || item.isSplit else { return nil }
            let itemOperation: SidebarPinCommand.Operation
            switch rootContainer(of: id) {
            case .pinned: itemOperation = .unpin
            case .today: itemOperation = .pin
            // Native topApp0/nil3 and mixed context sets cannot run this action.
            case .favorites, nil: return nil
            }
            guard operation == nil || operation == itemOperation else { return nil }
            operation = itemOperation
        }

        // Native selection is ordered, while Crack's existing picker stores a
        // Set. Resolve that transport difference in sidebar hierarchy order.
        var ordered: [UUID] = []
        var visited = Set<UUID>()
        func walk(_ parentID: UUID) {
            for child in children(of: parentID) where visited.insert(child.id).inserted {
                if requested.contains(child.id) { ordered.append(child.id) }
                if child.isFolder || child.isSplit { walk(child.id) }
            }
        }
        let spaces = [focusedSpace] + orderedSpaces.filter { $0.id != focusedSpaceID }
        for space in spaces {
            walk(space.pinnedContainerID)
            walk(space.todayContainerID)
        }
        guard ordered.count == requested.count, let first = ordered.first,
              let spaceID = spaceID(ofItem: first), let space = space(spaceID),
              let operation else { return nil }
        return SidebarPinCommand(itemIDs: ordered,
                                 destinationID: operation == .pin ? space.pinnedContainerID : space.todayContainerID,
                                 operation: operation)
    }

    @discardableResult
    func togglePinnedSelection(selectedIDs: Set<UUID>, fallbackItemID: UUID?, followActive: Bool = true) -> Bool {
        guard let command = pinTabCommand(selectedIDs: selectedIDs, fallbackItemID: fallbackItemID) else { return false }
        // Pinning appends (-1) and unpinning inserts at 0. Reuse the established
        // move/split/folder/undo lifecycle.
        moveSidebarPins(command.itemIDs, to: command.destinationID, index: command.operation == .pin ? nil : 0,
                        followActive: followActive)
        return true
    }
}
