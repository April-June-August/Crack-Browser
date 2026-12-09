import AppKit

/// Routing stages are actual delivery events, not guesses based on elapsed time.
/// The consumed-ACK branch below is intentionally separate: CEF's public
/// OnKeyEvent callback only reports keys the webpage did not handle.
enum KeyboardShortcutRouting {
    enum AuxiliaryWindow { case settings, about }

    /// Arc's Settings controller rejects browser menu actions while it is key.
    /// Application commands and the helper's own close route remain available.
    /// Arc leaves browser actions enabled behind its About panel; Crack applies
    /// the same rejection there, keeping the application menu commands.
    static func allowsMenuAction(_ actionID: String?, whileKey auxiliary: AuxiliaryWindow?) -> Bool {
        guard let auxiliary, let actionID else { return true }
        switch actionID {
        case "quitApp", "hideApp", "hideOthers", "closeTab": return true
        case "settings", "profiles", "setDefaultBrowser": return auxiliary == .about
        // Arc rejects the Appearance items only while Settings is key.
        case "automaticMode", "lightMode", "darkMode": return auxiliary == .about
        default: return false
        }
    }

    enum Stage {
        case nativeResponder
        case beforeWebContent
        case unhandledByWebContent
    }

    enum Disposition: Equatable {
        case performAction
        case passToWebsite
        case passToNativeResponder
    }

    /// Recorder-side candidate membership. Crack stores Tab as a control
    /// character and lowercases letters; Arc's display representation uses ⇥.
    static func isReservedForRecording(_ shortcut: Shortcut) -> Bool {
        let modifiers = shortcut.modifiers & 0xff1e0000
        if modifiers == NSEvent.ModifierFlags.command.rawValue {
            return ["z", "x", "v", "i", "b", "u", "a"].contains(shortcut.key)
        }
        if modifiers == NSEvent.ModifierFlags.command.union(.shift).rawValue {
            return shortcut.key == "z"
        }
        return modifiers == NSEvent.ModifierFlags.option.rawValue && shortcut.key == Shortcut.tab
    }

    /// Arc's physical-key reserved set and character-based interception
    /// exceptions. Returning false preserves responder traversal; it does not
    /// disable the native command.
    static func mayOverrideWebContent(event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let modifiers = event.modifierFlags.rawValue & 0xff1e0000
        let keyCode = event.keyCode
        if modifiers == NSEvent.ModifierFlags.command.rawValue {
            if [UInt16(6), 7, 9, 34, 11, 32, 0].contains(keyCode) { return false }
            if let character = event.characters, ["z", "x", "v", "i", "b", "u", "a"].contains(character) { return false }
        } else if modifiers == NSEvent.ModifierFlags.command.union(.shift).rawValue {
            if keyCode == 6 || event.characters == "Z" { return false }
        } else if modifiers == NSEvent.ModifierFlags.option.rawValue {
            if keyCode == 48 || event.characters == "⇥" { return false }
        }
        return true
    }

    /// Arc exempts its reserved editing equivalents from web interception, even
    /// when an override binding matches. The caller supplies that eligibility.
    static func disposition(priority: KeyBindingPriority, stage: Stage,
                            enabled: Bool, mayOverrideWebContent: Bool = true) -> Disposition {
        switch stage {
        case .beforeWebContent:
            return enabled && mayOverrideWebContent && priority == .overrideWebView
                ? .performAction : .passToWebsite
        case .nativeResponder, .unhandledByWebContent:
            return enabled ? .performAction : .passToNativeResponder
        }
    }
}

/// Arc's per-window Use Both queue.
/// Use NSMenuItem identity for MenuItemID. Equal action strings are insufficient:
/// Arc compares the actual queued and current menu objects.
///
/// This state machine may only be fed real engine-consumed RawKeyDown ACKs.
/// Neither a missing OnKeyEvent callback nor a DOM capture listener proves one.
struct ConsumedShortcutQueue<MenuItemID: Hashable> {
    enum Result: Equatable {
        case ignore
        case showPrompt(MenuItemID)
        case performAction(MenuItemID)
    }

    private(set) var queuedMenuItem: MenuItemID?

    /// `eligible` includes Arc's special exit guard and the ability to construct
    /// the shortcut toast. Disabled or ineligible attempts preserve the queue.
    /// No repeat-delay timer belongs here: Arc's routine has no time or isARepeat
    /// check. Prompt removal owns the queue's lifetime.
    mutating func acknowledgedConsumed(menuItem: MenuItemID, priority: KeyBindingPriority,
                                      isRawKeyDown: Bool, hasModifiers: Bool,
                                      enabled: Bool, eligible: Bool) -> Result {
        guard isRawKeyDown, hasModifiers, enabled, eligible,
              priority == .promptAfterConsumedByWebView else { return .ignore }
        if queuedMenuItem == menuItem {
            queuedMenuItem = nil
            return .performAction(menuItem)
        }
        queuedMenuItem = menuItem
        return .showPrompt(menuItem)
    }

    /// The caller compares the removed toast with the toast reconstructed from
    /// the queued menu item; unrelated toast removal must not clear the queue.
    mutating func promptRemoved(matchesQueuedShortcut: Bool) {
        if matchesQueuedShortcut { queuedMenuItem = nil }
    }
}
