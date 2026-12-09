import Foundation

/// What a sidebar Option-click on a row does to the content.
enum SidebarOptionClickOpening: Equatable {
    /// Not a tab, a Peek is open, or the tab is already shown in a pane.
    case ignore
    /// Nothing is shown: an ordinary selection.
    case select
    /// The tab becomes the last pane, in the orientation of the split shown.
    case insert(ContentDropProposal)

    /// `orientation` is read only for an insertion.
    static func decide(id: UUID, isTab: Bool, peekShown: Bool, visiblePanes: [UUID],
                       orientation: () -> SplitOrientation) -> SidebarOptionClickOpening {
        guard isTab, !peekShown else { return .ignore }
        guard !visiblePanes.isEmpty else { return .select }
        guard !visiblePanes.contains(id) else { return .ignore }
        return .insert(ContentDropProposal(target: .insert(index: visiblePanes.count), orientation: orientation()))
    }
}
