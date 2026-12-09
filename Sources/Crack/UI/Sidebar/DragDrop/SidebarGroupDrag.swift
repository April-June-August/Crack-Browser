import AppKit

/// The rows that join a drag started on one picked row (see
/// Coordinator.groupDrag): the leader's own identity and the other rows.
struct SidebarGroupDrag {
    struct Item {
        let id: UUID
        /// In the drag source's coordinates.
        let frame: NSRect
        let image: () -> NSImage?
    }
    let leaderID: UUID
    /// Set when the pressed view is not the leader row itself (a split pane).
    let leader: Item?
    let others: [Item]
}

/// A view above a sidebar row that can supply a picked group's drag (the
/// native sidebar outline). Declared here so the row needs no list types.
@MainActor protocol SidebarGroupDragProviding: AnyObject {
    func sidebarGroupDrag(for itemID: UUID, source: NSView) -> SidebarGroupDrag?
}
