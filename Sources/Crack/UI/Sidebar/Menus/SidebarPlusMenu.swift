import AppKit

/// The items of Arc's sidebar plus menu. Arc also has New Note (hidden by a
/// feature flag) and My Apps (no menu item); Crack has neither.
enum SidebarPlusMenuItemType: Equatable {
    case newSpace, newList, newTab, newEasel, newBoost, editBoost, newRightSplit, newBottomSplit, separator

    var title: String {
        switch self {
        case .newSpace: "New Space"
        case .newList: "New Folder"
        case .newTab: "New Tab"
        case .newEasel: "New Easel"
        case .newBoost: "New Boost"
        case .editBoost: "Edit Boost"
        // Both split items read "New Split" in this menu; only the system menu says
        // Right/Bottom.
        case .newRightSplit, .newBottomSplit: "New Split"
        case .separator: ""
        }
    }

    /// The main-menu command whose key equivalent becomes the subtitle. Edit
    /// Boost is built without a lookup. Crack has no Easel command, so nothing is
    /// read.
    var shortcutCommandID: String? {
        switch self {
        case .newSpace: "newSpace"
        case .newList: "newFolder"
        case .newTab: "newTab"
        case .newBoost: "newBoost"
        case .newRightSplit, .newBottomSplit: "addSplitView"
        case .newEasel, .editBoost, .separator: nil
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .newSpace: "newSpace"
        case .newList: "newFolder"
        case .newTab: "newTab"
        case .newEasel: "newEasel"
        case .newBoost: "newBoost"
        case .editBoost: "editBoost"
        case .newRightSplit: "newRightSplit"
        case .newBottomSplit: "newBottomSplit"
        case .separator: "separator"
        }
    }
}

enum SidebarPlusMenu {
    /// The menu width: dock insets 8 + 8, four 47 pt items and three 8 pt gaps,
    /// less 18.
    static let width: CGFloat = 8 + 8 + 4 * 47 + 3 * 8 - 18

    struct Context: Equatable {
        /// WindowState.areBoostsEnabled; Crack: Boosts on and not Incognito.
        var boostsEnabled: Bool
        /// The focused content already has a Boost.
        var focusedContentHasBoost: Bool
        /// WindowState.splitViewState.layoutOrientation == .vertical.
        var splitIsVertical: Bool
    }

    /// Space, Folder, separator, Easel, the Boost slot, a separator, the Split
    /// item for the current orientation, then New Tab.
    static func itemTypes(_ context: Context) -> [SidebarPlusMenuItemType] {
        var types: [SidebarPlusMenuItemType] = [.newSpace, .newList, .separator, .newEasel]
        if context.boostsEnabled { types.append(context.focusedContentHasBoost ? .editBoost : .newBoost) }
        types.append(.separator)
        types.append(context.splitIsVertical ? .newBottomSplit : .newRightSplit)
        types.append(.newTab)
        return types
    }

    /// Modifier order of the shortcut subtitle; the observed Arc menu shows
    /// "⌃⇧E" and "⌃⇧=", Crack's Shortcut.display uses the same order.
    static func modifierSymbols(_ flags: NSEvent.ModifierFlags) -> String {
        var symbols = ""
        if flags.contains(.control) { symbols += "⌃" }
        if flags.contains(.option) { symbols += "⌥" }
        if flags.contains(.shift) { symbols += "⇧" }
        if flags.contains(.command) { symbols += "⌘" }
        return symbols
    }

    /// No text without a key equivalent; an uppercase key adds Shift; modifier
    /// symbols, then the key, uppercased. Special keys use Crack's
    /// Shortcut.display glyphs.
    static func shortcutText(keyEquivalent: String, modifiers: NSEvent.ModifierFlags) -> String? {
        guard !keyEquivalent.isEmpty else { return nil }
        var flags = modifiers.intersection([.control, .option, .shift, .command])
        if keyEquivalent != keyEquivalent.lowercased() { flags.insert(.shift) }
        let key: String
        switch keyEquivalent.lowercased() {
        case " ": key = "⎵"
        case "\t": key = "⇥"
        case String(UnicodeScalar(NSLeftArrowFunctionKey)!): key = "←"
        case String(UnicodeScalar(NSRightArrowFunctionKey)!): key = "→"
        case String(UnicodeScalar(NSUpArrowFunctionKey)!): key = "↑"
        case String(UnicodeScalar(NSDownArrowFunctionKey)!): key = "↓"
        default: key = keyEquivalent.lowercased()
        }
        return (modifierSymbols(flags) + key).uppercased()
    }

    /// The subtitle carries NSKernAttributeName 2.
    static func shortcutSubtitle(for item: NSMenuItem?) -> NSAttributedString? {
        guard let item, let text = shortcutText(keyEquivalent: item.keyEquivalent,
                                                modifiers: item.keyEquivalentModifierMask) else { return nil }
        return NSAttributedString(string: text, attributes: [.kern: 2.0])
    }

    /// Arc searches the application menu recursively for the item with the
    /// identifier. Crack's command items carry the command ID as
    /// representedObject and follow the current key bindings.
    static func menuItem(command id: String, in menu: NSMenu?) -> NSMenuItem? {
        guard let menu else { return nil }
        for item in menu.items {
            if item.representedObject as? String == id { return item }
            if let match = menuItem(command: id, in: item.submenu) { return match }
        }
        return nil
    }
}
