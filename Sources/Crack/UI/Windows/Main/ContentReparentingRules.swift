import CoreGraphics
import Foundation

enum ContentReparentingTrigger {
    case itemSelected, itemDeselected, sourceWindowClosed

    /// Only a selection leaves a placeholder behind, and only while the item
    /// is shown in the window it leaves.
    var leavesPlaceholder: Bool { self == .itemSelected }

    func leavesPlaceholder(visibleInSource: Bool) -> Bool { leavesPlaceholder && visibleInSource }

    /// A closing window's page goes on paused when its new window does not
    /// show it.
    func pausesMedia(destinationShows: Bool) -> Bool { self == .sourceWindowClosed && !destinationShows }
}

/// Per-window reparenting state.
struct WindowContentHandoffState {
    struct Placeholder {
        let identity = UUID()
        /// The newest visible placeholder receives a page its holder stops showing.
        let creationDate = Date()
        var snapshot: CGImage?
    }
    var placeholders: [UUID: Placeholder] = [:]
    /// Tabs this window showed in its panes at its last refresh.
    var displayedIDs: [UUID] = []
    var refreshScheduled = false
}

/// The decisions of window content reparenting, apart from the windows that
/// carry them out. `Window` is a standard window sharing the sidebar.
enum ContentReparenting {
    /// Windows that take part with a window: other open standard windows that
    /// share its sidebar. Incognito windows take part with none.
    static func isPeer(isSelf: Bool, selfIncognito: Bool, otherIncognito: Bool, otherClosed: Bool,
                       sharesSidebar: Bool) -> Bool {
        !isSelf && !selfIncognito && !otherIncognito && !otherClosed && sharesSidebar
    }

    /// Before the panes are shown: the tabs whose page is pulled over from
    /// the window holding it (newly shown, or shown without a placeholder), and
    /// the tabs whose placeholder is dropped because no window holds their page.
    static func preparation(displayed: [UUID], previouslyDisplayed: Set<UUID>, placeholders: Set<UUID>,
                            holdsPage: (UUID) -> Bool, heldElsewhere: (UUID) -> Bool) -> (take: [UUID], drop: [UUID]) {
        var take: [UUID] = [], drop: [UUID] = []
        for id in displayed where !holdsPage(id) {
            guard heldElsewhere(id) else { drop.append(id); continue }
            if !previouslyDisplayed.contains(id) || !placeholders.contains(id) { take.append(id) }
        }
        return (take, drop)
    }

    /// After the panes are shown: the pages this window holds and no longer shows.
    static func departed(previouslyDisplayed: [UUID], displayed: [UUID], holdsPage: (UUID) -> Bool) -> [UUID] {
        let now = Set(displayed)
        return previouslyDisplayed.filter { !now.contains($0) && holdsPage($0) }
    }

    /// The window that receives a page: the one with the newest placeholder
    /// for it among those that show it. `placeholderDate` is nil for a
    /// window that does not show the tab or has no placeholder for it.
    static func newestPlaceholder<Window>(among windows: [Window], placeholderDate: (Window) -> Date?) -> Window? {
        windows.compactMap { window in placeholderDate(window).map { (window, $0) } }
            .max { $0.1 < $1.1 }?.0
    }

    /// Where a closing window's page goes: the window with the newest visible
    /// placeholder, otherwise the frontmost other window, which keeps it hidden.
    /// `orderIndex` is the window's position front to back, nil when unknown.
    static func closingDestination<Window>(peers: [Window], placeholderDate: (Window) -> Date?,
                                           orderIndex: (Window) -> Int?) -> Window? {
        newestPlaceholder(among: peers, placeholderDate: placeholderDate)
            ?? peers.min { (orderIndex($0) ?? .max) < (orderIndex($1) ?? .max) }
    }

    /// The tabs whose live page another window holds.
    static func liveElsewhere(own: Set<UUID>, peers: [Set<UUID>]) -> Set<UUID> {
        peers.reduce(into: Set<UUID>()) { $0.formUnion($1) }.subtracting(own)
    }
}
