import AppKit

/// Arc's tab switcher key handling. Entry still goes through the configured
/// menu/CEF shortcut priority. This policy applies only after that entry has
/// created a switcher session.
enum TabSwitcherInput {
    enum Action: Equatable {
        case next, previous, cancel, closeFocused, finish, swallow, pass
    }

    static let presentationDelay: TimeInterval = 0.1
    private static let modifierMask: UInt = 0xff1e0000

    static func remainingDelay(requestedAt: TimeInterval, now: TimeInterval) -> TimeInterval {
        max(0, presentationDelay - (now - requestedAt))
    }

    /// Startup uses intersection with the union of shortcut masks. Later
    /// flagsChanged events use exact membership below.
    static func waitsForModifierRelease(modifiers: NSEvent.ModifierFlags,
                                        forward: Shortcut?, backward: Shortcut?) -> Bool {
        let relevant = (forward?.modifiers ?? 0) | (backward?.modifiers ?? 0)
            | NSEvent.ModifierFlags.control.rawValue
        return modifiers.rawValue & relevant != 0
    }

    static func preservesSession(modifiers: NSEvent.ModifierFlags,
                                 forward: Shortcut?, backward: Shortcut?) -> Bool {
        let current = modifiers.rawValue & modifierMask
        // Arc installs the Control-grave key equivalent independently of the
        // user's backward binding. It also keeps Control in this set.
        return current == NSEvent.ModifierFlags.control.rawValue
            || forward.map { current == $0.modifiers & modifierMask } == true
            || backward.map { current == $0.modifiers & modifierMask } == true
    }

    static func action(for event: NSEvent, forward: Shortcut?, backward: Shortcut?) -> Action {
        if event.type == .flagsChanged {
            return preservesSession(modifiers: event.modifierFlags, forward: forward, backward: backward)
                ? .swallow : .finish
        }
        guard event.type == .keyDown else { return .pass }
        if forward?.matches(event) == true { return .next }
        // The keycode-50 shortcut resolves to the hard-coded "`" key equivalent,
        // then Arc matches the normalized event shortcut. This is not a
        // physical-key fallback.
        if backward?.matches(event) == true
            || Shortcut("`", .control).matches(event) {
            return .previous
        }
        // These are physical key-code fallbacks. Arc does not gate them on a
        // separate Command/Control mask, and has no Return/Enter commit branch.
        switch event.keyCode {
        case 124: return .next
        case 123: return .previous
        case 53: return .cancel
        case 13: return .closeFocused
        default: return .swallow
        }
    }
}

/// Local highlight state. Selecting a real tab belongs to the parent's
/// completion action, so moving/hovering never mutates SidebarStore selection.
/// Arc's focus helper removes only the trailing hidden suffix and wraps
/// within that prefix; nil or missing focus is left alone.
struct TabSwitcherSession {
    struct Entry: Equatable {
        let id: UUID
        var isHidden: Bool = false
    }
    var entries: [Entry]
    private(set) var focusedItemID: UUID?
    let requestedAt: TimeInterval
    private(set) var isPresented = false

    init(entries: [Entry], focusedItemID: UUID?, requestedAt: TimeInterval) {
        self.entries = entries
        self.focusedItemID = focusedItemID
        self.requestedAt = requestedAt
    }

    mutating func present() { isPresented = true }
    mutating func hover(_ id: UUID) { focusedItemID = id }
    mutating func rebuild(entries: [Entry], focusedItemID: UUID?) {
        self.entries = entries
        self.focusedItemID = focusedItemID
    }

    mutating func move(forward: Bool) {
        guard let focusedItemID, let index = entries.firstIndex(where: { $0.id == focusedItemID }) else { return }
        let hiddenSuffix = entries.reversed().prefix(while: \.isHidden).count
        let count = entries.count - hiddenSuffix
        guard count > 0 else { return }
        let next = (index + (forward ? 1 : -1)) % count
        self.focusedItemID = entries[next < 0 ? next + count : next].id
    }
}
