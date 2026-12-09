import AppKit

/// Arc's icon handler extracts only Command from the incoming modifier flags.
enum SidebarPinnedResetAction: Equatable {
    case reset
    case separateCurrent

    init(modifiers: NSEvent.ModifierFlags) {
        self = modifiers.contains(.command) ? .separateCurrent : .reset
    }

    var label: String {
        self == .reset ? "Back to Pinned URL" : "Separate From Pinned Tab"
    }
}
