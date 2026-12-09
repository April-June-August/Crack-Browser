import AppKit
import Carbon

/// The registered system shortcuts. The result is ordered; Preferences
/// compares arrays before publishing changes.
enum CrackSystemShortcuts {
    @MainActor
    static func read() -> [Shortcut] {
        var copied: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&copied) == noErr,
              let array = copied?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return decode(array)
    }

    static func decode(_ dictionaries: [[String: Any]]) -> [Shortcut] {
        dictionaries.compactMap { entry in
            guard let enabled = entry["kHISymbolicHotKeyEnabled"] as? Bool, enabled,
                  let code = entry["kHISymbolicHotKeyCode"] as? Int,
                  let modifiers = entry["kHISymbolicHotKeyModifiers"] as? Int,
                  let keyCode = UInt16(exactly: code),
                  let key = CrackKeyboardCharacters.keyEquivalent(forKeyCode: keyCode),
                  key.count == 1 else { return nil }
            // Only the four Carbon modifier bits are mapped.
            var flags: NSEvent.ModifierFlags = []
            if modifiers & (1 << 12) != 0 { flags.insert(.control) }
            if modifiers & (1 << 11) != 0 { flags.insert(.option) }
            if modifiers & (1 << 9) != 0 { flags.insert(.shift) }
            if modifiers & (1 << 8) != 0 { flags.insert(.command) }
            // Empty equivalents and no-modifier shortcuts are rejected.
            guard !flags.isEmpty else { return nil }
            return Shortcut(key, flags)
        }
    }
}
