import AppKit
import Carbon

/// Arc's event/menu character normalization. Crack transports nonprinting keys
/// using AppKit's key-equivalent characters; Arc's persisted display glyphs are
/// converted at this boundary, not installed as literal menu equivalents.
enum CrackKeyboardCharacters {
    static func keyEquivalent(for event: NSEvent) -> String? {
        guard event.type == .keyDown || event.type == .keyUp else { return nil }
        let flags = event.modifierFlags.rawValue
        let characters = flags & 0x1c0000 == 0x100000
            ? event.characters : event.charactersIgnoringModifiers
        if let characters, !characters.isEmpty { return normalizedKeyEquivalent(characters) }
        return keyEquivalent(forKeyCode: event.keyCode)
    }

    static func menuShortcut(keyEquivalent: String, modifiers: NSEvent.ModifierFlags) -> Shortcut? {
        guard !keyEquivalent.isEmpty else { return nil }
        var flags = modifiers
        if keyEquivalent.count == 1, let character = keyEquivalent.first,
           character.isLetter, character.isUppercase { flags.insert(.shift) }
        return Shortcut(normalizedKeyEquivalent(keyEquivalent), flags)
    }

    static func normalizedKeyEquivalent(_ text: String) -> String {
        let lower = text.lowercased()
        if let canonical = specialAliases[lower] { return canonical }
        // Arc scans its 113-key list in this order, comparing the base keyboard
        // layout representation and the space/F1...F20 alternate representation.
        // There is no US punctuation "unshift" table in this path.
        let layout = asciiLayoutData()
        for keyCode in keyCodeOrder {
            let normal = primaryKeys[keyCode] ?? layout.flatMap { translate(keyCode, using: $0) }
            if normal?.lowercased() == lower { return normal.flatMap { specialAliases[$0] ?? $0 } ?? lower }
        }
        return lower
    }

    /// Arc stores the display glyph for nonprinting keys in Shortcut.keyEquivalent.
    /// AppKit menus need their control-character equivalents, so encoding reverses
    /// only that explicit transport conversion. Function keys remain U+F704….
    static func arcStorageKeyEquivalent(_ local: String) -> String {
        storageGlyphs[local] ?? local
    }

    static func keyEquivalent(forKeyCode keyCode: UInt16) -> String? {
        if let special = primaryKeys[keyCode] { return specialAliases[special] ?? special }
        guard let layout = asciiLayoutData() else { return nil }
        return translate(keyCode, using: layout)
    }

    private static func asciiLayoutData() -> CFData? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        return unsafeBitCast(pointer, to: CFData.self)
    }

    private static func translate(_ keyCode: UInt16, using data: CFData) -> String? {
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKeyState: UInt32 = 0
        var actualLength = 0
        var output = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0,
                                    UInt32(LMGetKbdType()), 0, &deadKeyState, 4, &actualLength, &output)
        guard status == noErr, actualLength > 0 else { return nil }
        return String(utf16CodeUnits: output, count: actualLength)
    }

    private static func function(_ value: Int) -> String { String(UnicodeScalar(value)!) }
    private static let specialKeys: [UInt16: String] = {
        var result: [UInt16: String] = [
            36: "\r", 51: "\u{7f}", 117: function(NSDeleteFunctionKey),
            119: function(NSEndFunctionKey), 53: "\u{1b}", 114: function(NSHelpFunctionKey),
            115: function(NSHomeFunctionKey), 49: " ", 48: "\t",
            116: function(NSPageUpFunctionKey), 121: function(NSPageDownFunctionKey),
            126: function(NSUpArrowFunctionKey), 124: function(NSRightArrowFunctionKey),
            125: function(NSDownArrowFunctionKey), 123: function(NSLeftArrowFunctionKey),
        ]
        for (offset, keyCode) in functionKeyCodes.enumerated() { result[keyCode] = function(NSF1FunctionKey + offset) }
        return result
    }()
    private static let functionKeyCodes: [UInt16] = [122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90]
    // All 100 entries of Arc's fixed primary key representation dictionary.
    private static let primaryKeys: [UInt16: String] = [
        36: "↩",
        51: "⌫",
        117: "⌦",
        119: "↘",
        53: "⎋",
        114: "?⃝",
        115: "↖",
        49: " ",
        48: "⇥",
        116: "⇞",
        121: "⇟",
        126: "↑",
        124: "→",
        125: "↓",
        123: "←",
        122: "\u{f704}",
        120: "\u{f705}",
        99: "\u{f706}",
        118: "\u{f707}",
        96: "\u{f708}",
        97: "\u{f709}",
        98: "\u{f70a}",
        100: "\u{f70b}",
        101: "\u{f70c}",
        109: "\u{f70d}",
        103: "\u{f70e}",
        111: "\u{f70f}",
        105: "\u{f710}",
        107: "\u{f711}",
        113: "\u{f712}",
        106: "\u{f713}",
        64: "\u{f714}",
        79: "\u{f715}",
        80: "\u{f716}",
        90: "\u{f717}",
        0: "a",
        11: "b",
        8: "c",
        2: "d",
        14: "e",
        3: "f",
        5: "g",
        4: "h",
        34: "i",
        38: "j",
        40: "k",
        37: "l",
        46: "m",
        45: "n",
        31: "o",
        35: "p",
        12: "q",
        15: "r",
        1: "s",
        17: "t",
        32: "u",
        9: "v",
        13: "w",
        7: "x",
        16: "y",
        6: "z",
        29: "0",
        18: "1",
        19: "2",
        20: "3",
        21: "4",
        23: "5",
        22: "6",
        26: "7",
        28: "8",
        25: "9",
        82: "0",
        83: "1",
        84: "2",
        85: "3",
        86: "4",
        87: "5",
        88: "6",
        89: "7",
        91: "8",
        92: "9",
        71: "⌧",
        75: "/",
        76: "↩︎",
        81: "=",
        78: "-",
        69: "+",
        39: "'",
        50: "`",
        42: "\\",
        43: ",",
        65: ".",
        24: "=",
        33: "[",
        27: "-",
        67: "𝗑",
        47: ".",
        30: "]",
        41: ";",
        44: "/",
    ]
    private static let storageGlyphs: [String: String] = [
        "\r": "↩", "\u{7f}": "⌫", function(NSDeleteFunctionKey): "⌦",
        function(NSEndFunctionKey): "↘", "\u{1b}": "⎋", function(NSHelpFunctionKey): "?⃝",
        function(NSHomeFunctionKey): "↖", "\t": "⇥", function(NSPageUpFunctionKey): "⇞",
        function(NSPageDownFunctionKey): "⇟", function(NSUpArrowFunctionKey): "↑",
        function(NSRightArrowFunctionKey): "→", function(NSDownArrowFunctionKey): "↓",
        function(NSLeftArrowFunctionKey): "←",
    ]
    private static let specialAliases: [String: String] = {
        var result = Dictionary(uniqueKeysWithValues: specialKeys.values.map { ($0, $0) })
        for (glyph, keyCode) in [("↩",36),("⌫",51),("⌦",117),("↘",119),("⎋",53),("?⃝",114),
                                 ("↖",115),("⇥",48),("⇞",116),("⇟",121),("↑",126),("→",124),("↓",125),("←",123)] {
            result[glyph] = specialKeys[UInt16(keyCode)]
        }
        // AppKit's alternate return, tab, and backspace control characters are
        // explicitly recognized before the key-code scan.
        result["\n"] = "\r"
        result["\u{19}"] = "\t"
        result["\u{8}"] = "\u{7f}"
        return result
    }()

    private static let keyCodeOrder: [UInt16] = [
        0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6,
        29,18,19,20,21,23,22,26,28,25,82,83,84,85,86,87,88,89,91,92,71,75,76,81,78,69,
        121,116,119,115,122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90,
        39,50,42,57,43,114,65,51,117,24,53,33,27,67,47,36,30,41,44,49,48,74,73,72,
        55,54,59,62,63,58,61,56,60,125,123,124,126,
    ]
}
