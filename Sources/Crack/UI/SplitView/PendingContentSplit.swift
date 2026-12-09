import Foundation

/// Window-local presentation of a page beside a temporary empty pane.
/// This value never creates or persists sidebar items.
struct PendingContentSplit: Equatable {
    let sourceID: UUID
    let spaceID: UUID
    let profileID: UUID
    let sourceIndex: Int
    let orientation: SplitOrientation
    let emptyPaneID: UUID

    var paneIDs: [UUID] {
        sourceIndex == 0 ? [sourceID, emptyPaneID] : [emptyPaneID, sourceID]
    }

    var focusEmpty: Bool { true }

    init?(sourceID: UUID, spaceID: UUID, profileID: UUID, sourceIndex: Int,
          orientation: SplitOrientation, emptyPaneID: UUID = UUID()) {
        guard (0...1).contains(sourceIndex), emptyPaneID != sourceID else { return nil }
        self.sourceID = sourceID
        self.spaceID = spaceID
        self.profileID = profileID
        self.sourceIndex = sourceIndex
        self.orientation = orientation
        self.emptyPaneID = emptyPaneID
    }
}
