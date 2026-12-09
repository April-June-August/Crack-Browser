import Foundation

/// Menu identity decides a second press; this value decides queue cleanup when
/// the corresponding ToastType is removed.
struct ConsumedShortcutToastPayload: Equatable {
    let actionID: String?
    let shortcut: Shortcut
    let actionTitle: String
}

/// The subset of Arc's toasts used by Crack. Arc's copied-URL toast carries the
/// copied URL array and a tracker-cleaning result, not the clipboard's text
/// representation.
enum CrackToastContent: Equatable {
    case copiedURLs([URL], cleaned: Bool = false)
    case maximumPanes
    case consumedShortcut(ConsumedShortcutToastPayload)
    case backgroundTabCreated(UUID)
    /// Arc ToastType.undo(String), rendered as UndoableToastContentOptions
    /// with showShortcutHint=true. The payload is the completed operation's text.
    case undo(String)
    /// Crack-specific: a Space was archived (restore it from the Library).
    case spaceArchived
    /// Shown whenever the window finishes entering fullscreen.
    case didEnterFullScreen(exitShortcut: Shortcut)
    /// Shown once, the first time the sidebar is hidden by dragging its edge.
    /// Arc always names Command-S; Crack names the current Show/Hide Sidebar
    /// shortcut.
    case didHideSidebarWithGesture(shortcut: Shortcut)
    /// The Pin Tab command moved tabs while the sidebar was out of view.
    case tabPinned(toSpaceName: String)
    case tabUnpinned(fromSpaceName: String)
    /// The command bar pinned the tab into a folder.
    case tabPinnedToFolder(named: String)
    /// Links of a sidebar selection that is not made of tabs only.
    case copiedItemURLs([URL])
    /// The page zoom after a zoom command, as a percentage.
    case zoomChanged(String)
    /// A tab moved out of view; clicking the toast goes to it.
    case clickToReveal(UUID, message: String)
    /// A Space was created while the sidebar was out of view; clicking shows it.
    case newSpaceCreated(UUID)
    /// A tab came back from the Archive.
    case tabUnarchived(UUID, location: String, isSelected: Bool)
    /// The page hid the pointer.
    case didEnterPointerLock

    /// The message of the toast shown after a command moved the current tab
    /// to a Space other than the one in view.
    static let tabMovedMessage = "Tab moved! Click to go there."

    /// A zoom factor as the toast shows it: the whole percentage, truncated.
    static func zoomLabel(factor: Double) -> String { "\(Int(Float(factor) * 100))%" }

    /// Clicking these toasts runs their action and removes them.
    var removesWhenActivated: Bool {
        switch self {
        case .clickToReveal, .newSpaceCreated, .tabUnarchived: return true
        default: return false
        }
    }

    var undoText: String? {
        if case .undo(let text) = self { return text }
        return nil
    }

    var backgroundItemID: UUID? {
        if case .backgroundTabCreated(let id) = self { return id }
        return nil
    }

    var shortcut: ConsumedShortcutToastPayload? {
        if case .consumedShortcut(let payload) = self { return payload }
        return nil
    }

    /// A shortcut between two labels, either of which may be absent.
    var shortcutHint: (leading: String?, shortcut: Shortcut, trailing: String?)? {
        switch self {
        case .consumedShortcut(let payload):
            return (nil, payload.shortcut, "again to \(payload.actionTitle)")
        case .didHideSidebarWithGesture(let shortcut):
            return ("You can use", shortcut, "to easily show and hide your Sidebar!")
        default:
            return nil
        }
    }

    var label: String? {
        switch self {
        case .copiedURLs(let urls, let cleaned):
            if cleaned {
                return urls.count < 2 ? "Copied a clean link without trackers" : "Copied clean links without trackers"
            }
            return urls.count < 2 ? "Copied Current URL" : "Copied URLs"
        case .maximumPanes: return "Cannot Add New Pane"
        case .consumedShortcut, .didHideSidebarWithGesture: return nil
        case .backgroundTabCreated: return "New Tab Created"
        case .undo(let text): return "\(text)! Use"
        case .spaceArchived: return "Space archived. Restore it from Library."
        case .tabPinned(let name): return "Pinned Tab to \u{201C}\(name)\u{201D}"
        case .tabUnpinned(let name): return "Un-Pinned Tab from \u{201C}\(name)\u{201D}"
        case .tabPinnedToFolder(let name): return "Pinned to \u{201C}\(name)\u{201D}"
        case .copiedItemURLs: return "Copied item links"
        case .zoomChanged(let text): return text
        case .clickToReveal(_, let message): return message
        case .newSpaceCreated: return "New Space Created"
        case .tabUnarchived(_, let location, let isSelected):
            return "Tab restored to \(location)" + (isSelected ? "" : ". Click to view.")
        case .didEnterPointerLock: return "Your cursor is hidden. Press 'esc' to show cursor."
        case .didEnterFullScreen(let shortcut):
            // One plain string: the prefix, the shortcut's text rendering and a period.
            return "To exit full screen, press \(shortcut.tooltipKeys.joined())."
        }
    }

    var icon: String? {
        switch self {
        case .copiedURLs(_, cleaned: true): return "checkmark.shield.fill"
        case .tabPinnedToFolder: return "folder"
        default: return nil
        }
    }

    var shareURLs: [URL] {
        switch self {
        case .copiedURLs(let urls, _), .copiedItemURLs(let urls): return urls
        default: return []
        }
    }
}
