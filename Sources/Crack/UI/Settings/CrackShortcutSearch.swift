import AppKit

/// Shortcut-token matches precede name/type-travel subsequences. Four parses
/// are tried independently: space, hyphen, plus, and compact modifier glyphs.
enum ShortcutSearch {
    private struct Pattern { var modifiers: UInt = 0; var keys: [String] = [] }

    /// Action names are ordered before query filtering and source grouping.
    /// Registry order is unchanged.
    static func presentationResults(_ actions: [KeyAction], query: String) -> [KeyAction] {
        matching(actions.sorted { $0.name < $1.name }, query: query)
    }

    static func matching(_ actions: [KeyAction], query: String) -> [KeyAction] {
        guard !query.isEmpty else { return actions }
        let query = query.lowercased()
        var patterns = [" ", "-", "+"].map { parse(query.split(separator: Character($0)).map(String.init)) }
        let compact = query.trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase
        var glyphPattern = Pattern()
        if let last = compact.last {
            let prefix = compact.dropLast()
            if prefix.allSatisfy({ modifierGlyphs[$0] != nil }) {
                for glyph in prefix { glyphPattern.modifiers |= modifierGlyphs[glyph] ?? 0 }
                glyphPattern.keys = [CrackKeyboardCharacters.normalizedKeyEquivalent(String(last))]
            }
        }
        patterns.append(glyphPattern)
        let requiresCombination = patterns.contains { $0.modifiers != 0 && !$0.keys.isEmpty }
        let shortcuts = actions.filter { action in
            guard let shortcut = action.primary else { return false }
            return patterns.contains { pattern in
                let flagsMatch = pattern.modifiers != 0 && pattern.modifiers & ~shortcut.modifiers == 0
                let keyMatches = pattern.keys.contains(shortcut.key)
                return requiresCombination ? flagsMatch && keyMatches : flagsMatch || keyMatches
            }
        }
        let matched = Set(shortcuts.map(\.id))
        return shortcuts + actions.filter { action in
            !matched.contains(action.id) && ([action.name] + action.triggers).contains {
                subsequence(query, in: $0.lowercased())
            }
        }
    }

    private static func parse(_ tokens: [String]) -> Pattern {
        var pattern = Pattern()
        for raw in tokens {
            let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let flags = modifierNames[token] { pattern.modifiers |= flags; continue }
            // Arc uses Dictionary.first(where:) for key aliases, including the
            // shared "delete" alias of forward/backward delete.
            let key = keyNames.first(where: { $0.value.contains(token) })?.key ?? token
            pattern.keys.append(CrackKeyboardCharacters.normalizedKeyEquivalent(key))
        }
        return pattern
    }

    static func subsequence(_ query: String, in value: String) -> Bool {
        var cursor = query.startIndex
        for character in value where cursor != query.endIndex {
            if query[cursor] == character { cursor = query.index(after: cursor) }
        }
        return cursor == query.endIndex
    }

    private static let modifierGlyphs: [Character: UInt] = ["⌃": 0x40000, "⌥": 0x80000, "⇧": 0x20000, "⌘": 0x100000]
    private static let modifierNames: [String: UInt] = [
        "command": 0x100000, "cmd": 0x100000, "⌘": 0x100000,
        "control": 0x40000, "cntrl": 0x40000, "ctrl": 0x40000, "⌃": 0x40000,
        "option": 0x80000, "opt": 0x80000, "alt": 0x80000, "⌥": 0x80000,
        "shift": 0x20000, "⇧": 0x20000,
    ]
    private static let keyNames: [String: [String]] = [
        "⌦": ["del", "delete"], "⌫": ["del", "delete", "backspace"], "↓": ["down"],
        "⎋": ["esc", "escape"], "←": ["left"], "↩": ["enter", "return"], "→": ["right"],
        " ": ["space", "⎵"], "⇥": ["tab"], "↑": ["up"],
    ]
}
