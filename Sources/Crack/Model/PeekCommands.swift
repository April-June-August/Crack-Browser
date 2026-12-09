import AppKit

/// Commands a Peek handles while it is in front, by command ID.
enum PeekCommand: Equatable {
    case promote, promoteIntoSplit, close, exit, reload, hardReload, stop, goBack, goForward, copyURL

    init?(action: String) {
        switch action {
        case "promoteLittleWindow": self = .promote
        case "addSplitView": self = .promoteIntoSplit
        case "closeTab": self = .close
        case "exit": self = .exit
        case "reload": self = .reload
        case "hardReload": self = .hardReload
        case "stop": self = .stop
        case "goBack": self = .goBack
        case "goForward": self = .goForward
        case "copyURL": self = .copyURL
        default: return nil
        }
    }

    /// While the close confirmation is shown, these commands are consumed and do
    /// nothing. Every other command, Exit included, is left to the window.
    static let consumedDuringCloseConfirmation: Set<String> = [
        "promoteLittleWindow", "closeTab", "reload", "hardReload", "stop", "goBack", "goForward", "copyURL",
        "addSplitView",
    ]
}

/// Where a Peek promoted into a split lands among the visible panes.
enum PeekPromotion {
    /// The new pane follows the Peek's parent tab. When the parent is not among
    /// the visible panes, the new pane becomes the second one.
    static func splitInsertionIndex(visiblePanes: [UUID], parentID: UUID) -> Int {
        (visiblePanes.firstIndex(of: parentID) ?? 0) + 1
    }

    /// The new pane's frame inside the pane cards' area `content`, with every
    /// pane at an equal factor.
    static func splitFrame(content: NSRect, visiblePanes: [UUID], placeholderID: UUID,
                           insertionIndex: Int, orientation: SplitOrientation) -> NSRect {
        var ids = visiblePanes
        ids.insert(placeholderID, at: min(insertionIndex, ids.count))
        let layout = SplitPaneLayout(panes: ids.map { .init(id: $0, factor: 1) },
                                     orientation: orientation, containerSize: content.size).compute()
        return (layout.frames[placeholderID] ?? NSRect(origin: .zero, size: content.size))
            .offsetBy(dx: content.minX, dy: content.minY)
    }
}
