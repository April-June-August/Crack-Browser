import AppKit
import Observation

/// A keyboard shortcut. `key` is the lowercase character or a special key
/// (see `Shortcut.tab`, `.left`...), `modifiers` the device-independent flags.
struct Shortcut: Codable, Hashable {
    var key: String
    var modifiers: UInt

    private enum CodingKeys: String, CodingKey {
        case key = "keyEquivalent"
        case modifiers = "deviceIndependentModifierFlags"
    }

    init(_ key: String, _ mods: NSEvent.ModifierFlags) {
        self.key = key
        self.modifiers = mods.intersection(.deviceIndependentFlagsMask).rawValue
    }

    static let tab = "\t"
    static let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
    static let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
    static let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
    static let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = CrackKeyboardCharacters.normalizedKeyEquivalent(try container.decode(String.self, forKey: .key))
        modifiers = try container.decode(UInt.self, forKey: .modifiers)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(CrackKeyboardCharacters.arcStorageKeyEquivalent(key), forKey: .key)
        try container.encode(modifiers, forKey: .modifiers)
    }

    func matches(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.rawValue & 0xff1e0000 == modifiers & 0xff1e0000,
              let character = CrackKeyboardCharacters.keyEquivalent(for: event) else { return false }
        return character == key
    }

    /// The recorder owns admissibility and cancellation; this is conversion.
    static func from(event: NSEvent) -> Shortcut? {
        guard event.type == .keyDown,
              let key = CrackKeyboardCharacters.keyEquivalent(for: event) else { return nil }
        return Shortcut(key, NSEvent.ModifierFlags(rawValue: event.modifierFlags.rawValue & 0xff1e0000))
    }

    /// The Command-plus shortcut that a Command-equals press also stands for.
    /// AppKit's key dispatch runs a menu item bound to Command-plus when
    /// Command-equals is pressed and nothing is bound to Command-equals itself.
    /// It does so for this key only, with Command held and Shift not held.
    /// A key that a webpage leaves unhandled does not pass through that
    /// dispatch, so the binding lookup applies the same rule.
    var plusEquivalent: Shortcut? {
        guard key == "=", flags.contains(.command), !flags.contains(.shift) else { return nil }
        var shortcut = self
        shortcut.key = "+"
        return shortcut
    }

    private var modifierSymbols: [String] {
        var symbols: [String] = []
        if flags.contains(.control) { symbols.append("⌃") }
        if flags.contains(.option) { symbols.append("⌥") }
        if flags.contains(.shift) { symbols.append("⇧") }
        if flags.contains(.command) { symbols.append("⌘") }
        return symbols
    }

    /// Arc TooltipKeyboardShortcutView selects the modifier symbols, then
    /// renders one localized uppercase key label with all three display options.
    var tooltipKeys: [String] {
        let modifiers = modifierSymbols
        guard !key.isEmpty else { return modifiers }
        let label: String
        switch key {
        case " ": label = "⎵"
        case Self.tab: label = String(localized: "tab")
        default:
            if key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first,
               (UInt32(NSF1FunctionKey)...UInt32(NSF20FunctionKey)).contains(scalar.value) {
                label = "F\(Int(scalar.value) - NSF1FunctionKey + 1)"
            } else {
                label = CrackKeyboardCharacters.arcStorageKeyEquivalent(key)
            }
        }
        return modifiers + [label.localizedUppercase]
    }

    var display: String {
        var s = modifierSymbols.joined()
        switch key {
        case " ": s += "⎵"
        case Shortcut.tab: s += "⇥"
        case Shortcut.left: s += "←"
        case Shortcut.right: s += "→"
        case Shortcut.up: s += "↑"
        case Shortcut.down: s += "↓"
        // Escape, Return, Delete and other nonprinting keys show Arc's stored
        // glyph (for example the Escape prompt's keycap), not a control character.
        default: s += CrackKeyboardCharacters.arcStorageKeyEquivalent(key).uppercased()
        }
        return s
    }
}

enum MenuSection: String, Codable {
    case app, file, edit, view, tabs, spaces, archive, window, help, none
}

/// Arc's shortcut priority raw values. The UI uses Crack's product name.
enum KeyBindingPriority: String, Codable, CaseIterable, Identifiable {
    case low
    case promptAfterConsumedByWebView
    case overrideWebView

    var id: String { rawValue }
    var title: String {
        switch self {
        case .low: return "Prefer Websites"
        case .promptAfterConsumedByWebView: return "Use Both"
        case .overrideWebView: return "Prefer Crack"
        }
    }
    var explanation: String {
        switch self {
        case .low: return "When shortcuts conflict, the website wins."
        case .promptAfterConsumedByWebView:
            return "Press this shortcut once to use the website’s shortcut. Press it twice to use Crack’s shortcut."
        case .overrideWebView: return "When shortcuts conflict, Crack wins."
        }
    }
}

enum KeyBindingSource: String, Codable { case userDefined, `default` }

enum KeyBindingState: Equatable {
    case unset
    case valid(Shortcut)
    case conflict(shortcut: Shortcut, actionIDs: Set<String>)
}

/// The first member of the conflicting-action set supplies the name; the
/// remaining members are counted, not enumerated.
struct ShortcutConflictPresentation: Equatable {
    let targetID: String
    let message: String

    init?(shortcut: Shortcut?, actionIDs: Set<String>, name: (String) -> String?) {
        guard let target = actionIDs.first, let title = name(target) else { return nil }
        targetID = target
        let key = shortcut.flatMap { $0.display.isEmpty ? nil : $0.display } ?? "This shortcut"
        let suffix: String
        switch actionIDs.count {
        case 1: suffix = ""
        case 2: suffix = " and one other action"
        default: suffix = " and \(actionIDs.count - 1) other actions"
        }
        message = "\(key) is already in use by “\(title)”\(suffix)"
    }
}

/// Arc's on-disk shortcut structure. Associated-value labels are part of the
/// schema: valid._0, conflict.shortcut, conflict.conflictingActions.
struct KeyBindableAction: Codable, Hashable {
    var identifier: String
    var name: String
}

struct KeyBindingDefaultAttributes: Codable, Equatable {
    var shortcut: Shortcut
    var priority: KeyBindingPriority
    var typeTravelTriggers: [String]
}

enum StorableKeyBindingState: Codable, Equatable {
    case unset
    case valid(Shortcut)
    case conflict(shortcut: Shortcut, conflictingActions: Set<KeyBindableAction>)

    var shortcut: Shortcut? {
        switch self {
        case .unset: return nil
        case .valid(let shortcut), .conflict(let shortcut, _): return shortcut
        }
    }
}

struct StorableKeyBinding: Codable, Equatable {
    var action: KeyBindableAction
    var `default`: KeyBindingDefaultAttributes?
    var state: StorableKeyBindingState
    var source: KeyBindingSource
    var priority: KeyBindingPriority
}

struct StorableKeyBindings: Codable {
    var version = 1
    var userOverrides: [StorableKeyBinding] = []

    init(userOverrides: [StorableKeyBinding] = []) { self.userOverrides = userOverrides }

    private enum CodingKeys: String, CodingKey { case version, userOverrides }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        guard version == 1 else { throw KeyBindingImportError.unsupportedVersion(version) }
        userOverrides = try container.decode([StorableKeyBinding].self, forKey: .userOverrides)
    }
}

enum KeyBindingImportError: Error, LocalizedError {
    case unsupportedVersion(Int)
    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version): return "Unsupported Arc shortcut storage version: \(version)."
        }
    }
}

struct ArcKeyBindingImportResult {
    /// Crack command identifiers whose stored bindings were applied.
    let importedActionIDs: [String]
    /// Original Arc identifiers with no executable registered Crack command.
    let unsupportedActionIDs: [String]
    /// Original Arc identifiers whose shortcut belongs to Arc's reserved set.
    let rejectedActionIDs: [String]
}

/// One registered command has one optional shortcut and one priority. The
/// temporary array facade keeps menu/UI callers independent of storage shape.
struct KeyAction: Identifiable, Hashable {
    let id: String
    let name: String
    let section: MenuSection
    var shortcut: Shortcut?
    var priority: KeyBindingPriority
    var triggers: [String]
    var inCommandBar: Bool
    /// Some type-travel candidates use a shorter label than their menu action.
    var commandBarTitle: String?

    init(id: String, name: String, section: MenuSection, shortcuts: [Shortcut],
         priority: KeyBindingPriority = .low, triggers: [String] = [], inCommandBar: Bool = true,
         commandBarTitle: String? = nil) {
        precondition(shortcuts.count <= 1, "Each registered binding has at most one shortcut")
        self.id = id; self.name = name; self.section = section; shortcut = shortcuts.first
        self.priority = priority; self.triggers = triggers; self.inCommandBar = inCommandBar
        self.commandBarTitle = commandBarTitle
    }
    var shortcuts: [Shortcut] { shortcut.map { [$0] } ?? [] }
    var primary: Shortcut? { shortcut }
}

/// Effective registration defaults plus per-action user overrides.
@MainActor
@Observable
final class KeyBindingRegistry {
    private(set) var actions: [KeyAction]
    @ObservationIgnored private let overridesFile: JSONStore<StorableKeyBindings>
    @ObservationIgnored private var overrides: [String: StorableKeyBinding] = [:]
    @ObservationIgnored private var shortcutOwners: [Shortcut: Set<String>] = [:]
    @ObservationIgnored private var validShortcutsByAction: [String: [Shortcut]] = [:]
    @ObservationIgnored private var dispatchByShortcut: [Shortcut: KeyAction] = [:]

    /// Arc IDs are retained in storage; these mappings only adapt executable
    /// Crack command names. Unmapped IDs are never guessed by title.
    private static let arcToCrack: [String: String] = [
        "showLittleArc": "newLittleWindow", "reopenLastClosedTab": "reopenClosedTab",
        "addressBar": "editURL", "archiveTab": "closeTab", "printPage": "print",
        "copyCurrentURL": "copyURL", "copyCurrentURLMarkdown": "copyURLMarkdown",
        "showSidebar": "toggleSidebar", "stopLoading": "stop", "reloadPage": "reload",
        "forceReloadPage": "hardReload", "developerTools": "devTools",
        "inspectElements": "inspectElement", "javaScriptConsole": "jsConsole",
        "removeSplitView": "closeSplitPane", "separateTabFromSplitView": "separateFromSplit",
        "focusNextSpace": "nextSpace", "focusPreviousSpace": "previousSpace",
        "selectNextTab": "nextTab", "selectPreviousTab": "previousTab", "cycleNextTab": "recentTab",
        "cyclePreviousTab": "recentTabBackward",
        "rename": "renameTab", "duplicate": "duplicateTab",
        "openSpaceManager": "manageSpaces", "viewLibrary": "openLibrary",
        "openTabIn": "promoteLittleWindow", "quitArc": "quitApp", "hideArc": "hideApp",
        "minimize": "minimizeWindow", "viewPreferences": "settings"
    ]
    private static let crackToArc = Dictionary(uniqueKeysWithValues: arcToCrack.map { ($0.value, $0.key) })

    init(persistent: Bool = true) {
        actions = Self.defaults
        let store = JSONStore<StorableKeyBindings>("StorableKeyBindings.json", persistent: persistent)
        overridesFile = store
        _ = applyStored(store.load(or: { StorableKeyBindings() }))
        apply()
    }

    /// Replaces the current user override set with Arc's stored overrides.
    /// Registration defaults remain Crack's currently supported Arc commands.
    /// Decode/version failure occurs before any state or file is changed.
    @discardableResult
    func importArc(data: Data) throws -> ArcKeyBindingImportResult {
        let stored = try JSONDecoder().decode(StorableKeyBindings.self, from: data)
        let result = applyStored(stored)
        apply()
        overridesFile.saveNow(storableBindings())
        NotificationCenter.default.post(name: .crackKeyBindingsChanged, object: nil)
        return result
    }

    private func applyStored(_ stored: StorableKeyBindings) -> ArcKeyBindingImportResult {
        var accepted: [String: StorableKeyBinding] = [:]
        var imported = Set<String>(), unsupported = Set<String>(), rejected = Set<String>()
        for binding in stored.userOverrides {
            let arcID = binding.action.identifier
            let id = Self.arcToCrack[arcID] ?? arcID
            // A Crack ID that differs from its Arc ID is not also an Arc alias:
            // an Arc entry spelled like such a Crack ID is a different action.
            guard Self.crackToArc[id].map({ $0 == arcID }) ?? true,
                  let original = Self.defaults.first(where: { $0.id == id }) else {
                unsupported.insert(arcID); continue
            }
            if let shortcut = binding.state.shortcut,
               KeyboardShortcutRouting.isReservedForRecording(shortcut) {
                rejected.insert(arcID); continue
            }
            imported.insert(id)
            if binding.state.shortcut != original.shortcut || binding.priority != original.priority {
                accepted[id] = binding
            } else { accepted[id] = nil }
        }
        overrides = accepted
        return ArcKeyBindingImportResult(importedActionIDs: imported.sorted(),
                                         unsupportedActionIDs: unsupported.sorted(),
                                         rejectedActionIDs: rejected.sorted())
    }

    private func apply() {
        actions = Self.defaults.map { original in
            guard let override = overrides[original.id] else { return original }
            var action = original
            action.shortcut = override.state.shortcut
            action.priority = override.priority
            return action
        }
        // Changes rebuild the indexes once; events never recalculate conflicts.
        shortcutOwners = [:]
        for action in actions {
            if let shortcut = action.shortcut { shortcutOwners[shortcut, default: []].insert(action.id) }
        }
        validShortcutsByAction = [:]
        dispatchByShortcut = [:]
        for action in actions {
            let valid = action.shortcuts.filter { shortcutOwners[$0]?.count == 1 }
            validShortcutsByAction[action.id] = valid
            for shortcut in valid { dispatchByShortcut[shortcut] = action }
        }
    }

    private func identifier(for action: KeyAction) -> KeyBindableAction {
        KeyBindableAction(identifier: Self.crackToArc[action.id] ?? action.id, name: action.name)
    }

    private func storedBinding(for action: KeyAction) -> StorableKeyBinding {
        let original = defaultAction(action.id)!
        let attributes = original.shortcut.map {
            KeyBindingDefaultAttributes(shortcut: $0, priority: original.priority,
                                        typeTravelTriggers: original.triggers)
        }
        let state: StorableKeyBindingState
        if let shortcut = action.shortcut {
            let others = conflicts(for: action.id)
            state = others.isEmpty ? .valid(shortcut) : .conflict(shortcut: shortcut,
                conflictingActions: Set(others.map { identifier(for: $0) }))
        } else { state = .unset }
        return StorableKeyBinding(action: identifier(for: action), default: attributes,
                                  state: state, source: .userDefined, priority: action.priority)
    }

    private func storableBindings() -> StorableKeyBindings {
        StorableKeyBindings(userOverrides: actions.filter { overrides[$0.id] != nil }
            .map { storedBinding(for: $0) }.sorted { $0.action.identifier < $1.action.identifier })
    }

    private func saveAndPublish() {
        apply()
        overridesFile.save(storableBindings())
        NotificationCenter.default.post(name: .crackKeyBindingsChanged, object: nil)
    }

    private func store(_ action: KeyAction) {
        guard let original = defaultAction(action.id) else { return }
        if action.shortcut == original.shortcut, action.priority == original.priority {
            overrides[action.id] = nil
        } else {
            overrides[action.id] = StorableKeyBinding(action: identifier(for: action), default: nil,
                state: action.shortcut.map(StorableKeyBindingState.valid) ?? .unset,
                source: .userDefined, priority: action.priority)
        }
        saveAndPublish()
    }

    func action(_ id: String) -> KeyAction? { actions.first { $0.id == id } }
    func defaultAction(_ id: String) -> KeyAction? { Self.defaults.first { $0.id == id } }
    func priority(for id: String) -> KeyBindingPriority? { action(id)?.priority }

    func setShortcut(_ shortcut: Shortcut?, for id: String) {
        guard var action = action(id) else { return }
        if let shortcut, KeyboardShortcutRouting.isReservedForRecording(shortcut) { return }
        action.shortcut = shortcut
        store(action)
    }

    func setShortcuts(_ shortcuts: [Shortcut], for id: String) {
        guard shortcuts.count <= 1 else { return }
        setShortcut(shortcuts.first, for: id)
    }

    func setPriority(_ priority: KeyBindingPriority, for id: String) {
        guard var action = action(id) else { return }
        action.priority = priority
        store(action)
    }

    func isOverridden(_ id: String) -> Bool { overrides[id] != nil }
    func source(for id: String) -> KeyBindingSource { isOverridden(id) ? .userDefined : .default }

    /// Arc's reset restores the complete binding, including priority.
    func resetShortcuts(for id: String) {
        overrides[id] = nil
        saveAndPublish()
    }

    func resetOverrides() {
        overrides = [:]
        apply()
        overridesFile.saveNow(StorableKeyBindings())
        NotificationCenter.default.post(name: .crackKeyBindingsChanged, object: nil)
    }

    func conflicts(for id: String) -> [KeyAction] {
        guard let shortcut = action(id)?.shortcut else { return [] }
        let conflictingIDs = shortcutOwners[shortcut] ?? []
        return actions.filter { $0.id != id && conflictingIDs.contains($0.id) }
    }

    /// Presentation and dispatch share the effective, conflict-free binding.
    /// Observe actions even though the derived lookup index is not observable:
    /// editing a different action can create or resolve this action's conflict.
    func validShortcut(for id: String) -> Shortcut? {
        _ = actions
        return validShortcutsByAction[id]?.first
    }

    func validShortcuts(for id: String) -> [Shortcut] { validShortcut(for: id).map { [$0] } ?? [] }

    func state(for id: String) -> KeyBindingState {
        guard let shortcut = action(id)?.shortcut else { return .unset }
        let conflicts = (shortcutOwners[shortcut] ?? []).subtracting([id])
        return conflicts.isEmpty ? .valid(shortcut) : .conflict(shortcut: shortcut, actionIDs: conflicts)
    }

    func conflictPresentation(for id: String) -> ShortcutConflictPresentation? {
        guard case .conflict(let shortcut, let ids) = state(for: id) else { return nil }
        return ShortcutConflictPresentation(shortcut: shortcut, actionIDs: ids) { action($0)?.name }
    }

    /// Conflicted bindings remain editable but cannot win dispatch by array order.
    /// An exact binding wins; Command-equals then falls back to Command-plus.
    func action(for event: NSEvent) -> KeyAction? {
        guard let shortcut = Shortcut.from(event: event) else { return nil }
        if let action = dispatchByShortcut[shortcut] { return action }
        return shortcut.plusEquivalent.flatMap { dispatchByShortcut[$0] }
    }

    func actions(in section: MenuSection) -> [KeyAction] { actions.filter { $0.section == section } }

    // Arc's default shortcuts for the commands Crack implements.
    static let defaults: [KeyAction] = {
        let cmd: NSEvent.ModifierFlags = .command
        let cmdShift: NSEvent.ModifierFlags = [.command, .shift]
        let cmdOpt: NSEvent.ModifierFlags = [.command, .option]
        let cmdOptShift: NSEvent.ModifierFlags = [.command, .option, .shift]
        var list: [KeyAction] = [
            // File
            KeyAction(id: "newTab", name: "New Tab…", section: .file, shortcuts: [Shortcut("t", cmd)], triggers: ["new tab"]),
            KeyAction(id: "newWindow", name: "New Window", section: .file, shortcuts: [Shortcut("n", cmd)], inCommandBar: false),
            // Arc: File ▸ New Incognito Window ⇧⌘N, Prefer Arc, Type Travel
            // triggers from the same menu item. Arc's Blank Window item between
            // the two is not reproduced.
            KeyAction(id: "newIncognitoWindow", name: "New Incognito Window", section: .file, shortcuts: [Shortcut("n", cmdShift)],
                      triggers: ["create incognito window", "new private window", "incognito"]),
            // Arc: File ▸ New Little Arc Window ⌥⌘N.
            KeyAction(id: "newLittleWindow", name: "New Little Crack", section: .file, shortcuts: [Shortcut("n", cmdOpt)], triggers: ["little crack", "small window"]),
            KeyAction(id: "reopenClosedTab", name: "Restore Last Closed Tab", section: .file, shortcuts: [Shortcut("t", cmdShift)], triggers: ["reopen", "undo close", "restore"]),
            KeyAction(id: "editURL", name: "Open Command Bar", section: .file, shortcuts: [Shortcut("l", cmd)], triggers: ["url", "address", "command bar"]),
            KeyAction(id: "newFolder", name: "New Folder…", section: .file, shortcuts: [], triggers: ["folder"]),
            KeyAction(id: "newSpace", name: "New Space…", section: .file, shortcuts: [], triggers: ["space"]),
            KeyAction(id: "closeWindow", name: "Close Window", section: .file, shortcuts: [Shortcut("w", cmdShift)], inCommandBar: false),
            KeyAction(id: "closeTab", name: "Archive Tab", section: .file, shortcuts: [Shortcut("w", cmd)], triggers: ["close", "archive tab"]),
            KeyAction(id: "capturePage", name: "Capture…", section: .file, shortcuts: [Shortcut("2", cmdShift)], triggers: ["capture", "screenshot"]),
            KeyAction(id: "print", name: "Print", section: .file, shortcuts: [Shortcut("p", cmd)]),
            // Edit
            KeyAction(id: "copyURL", name: "Copy URL", section: .edit, shortcuts: [Shortcut("c", cmdShift)], triggers: ["copy link"]),
            KeyAction(id: "copyURLMarkdown", name: "Copy URL as Markdown", section: .edit, shortcuts: [Shortcut("c", cmdOptShift)], triggers: ["markdown"]),
            KeyAction(id: "find", name: "Find…", section: .edit, shortcuts: [Shortcut("f", cmd)], triggers: ["find", "search page"]),
            KeyAction(id: "findNext", name: "Find Next", section: .edit, shortcuts: [Shortcut("g", cmd)], inCommandBar: false),
            KeyAction(id: "findPrevious", name: "Find Previous", section: .edit, shortcuts: [Shortcut("g", cmdShift)], inCommandBar: false),
            // View
            KeyAction(id: "focusSidebar", name: "Reveal Current Tab", section: .view, shortcuts: [Shortcut(" ", .control)]),
            KeyAction(id: "collapseAllFolders", name: "Collapse All Folders", section: .view, shortcuts: []),
            KeyAction(id: "toggleSidebar", name: "Show/Hide Sidebar", section: .view, shortcuts: [Shortcut("s", cmd)], triggers: ["sidebar", "hide sidebar", "show sidebar"]),
            KeyAction(id: "toggleToolbar", name: "Show/Hide Toolbar", section: .view, shortcuts: [Shortcut("d", cmdShift)], triggers: ["toolbar"]),
            KeyAction(id: "stop", name: "Stop Loading", section: .view, shortcuts: [Shortcut(".", cmd)], inCommandBar: false),
            KeyAction(id: "reload", name: "Refresh the Page", section: .view, shortcuts: [Shortcut("r", cmd)], triggers: ["refresh", "reload"]),
            KeyAction(id: "hardReload", name: "Force Refresh the Page", section: .view, shortcuts: [Shortcut("r", cmdShift)]),
            KeyAction(id: "clearCookies", name: "Clear Cookies and Refresh", section: .view, shortcuts: [], triggers: ["clear cookies", "clear site data"]),
            KeyAction(id: "clearCache", name: "Clear Cache and Refresh", section: .view, shortcuts: [], triggers: ["clear cache"]),
            // Arc: View ▸ Developer ▸ "Turn on/off Developer Mode for this site" (⌃D).
            KeyAction(id: "toggleDeveloperMode", name: "Toggle Developer Mode", section: .view, shortcuts: [Shortcut("d", .control)], triggers: ["developer mode", "dev mode"]),
            KeyAction(id: "resetZoom", name: "Zoom to Actual Size", section: .view, shortcuts: [Shortcut("0", cmd)], triggers: ["reset zoom"]),
            KeyAction(id: "zoomIn", name: "Zoom In", section: .view, shortcuts: [Shortcut("+", cmd)]),
            KeyAction(id: "zoomOut", name: "Zoom Out", section: .view, shortcuts: [Shortcut("-", cmd)]),
            KeyAction(id: "viewSource", name: "View Source", section: .view, shortcuts: [Shortcut("u", cmdOpt)]),
            KeyAction(id: "devTools", name: "Developer Tools", section: .view, shortcuts: [Shortcut("i", cmdOpt)], triggers: ["devtools", "inspect", "console"]),
            KeyAction(id: "inspectElement", name: "Inspect Elements", section: .view, shortcuts: [Shortcut("c", cmdOpt)], inCommandBar: false),
            KeyAction(id: "jsConsole", name: "JavaScript Console", section: .view, shortcuts: [Shortcut("j", cmdOpt)], inCommandBar: false),
            // Arc: Extensions ▸ Picture in Picture (no shortcut); "Open Picture in Picture" in the command bar.
            KeyAction(id: "pictureInPicture", name: "Picture in Picture", section: .view, shortcuts: [], triggers: ["pip", "picture in picture", "pop out", "popout", "video"]),
            // Arc: View ▸ Add Split View ⌃⇧=, Close this Split Pane ⌃⇧-, Separate Page from Split View, Expand Current Split.
            KeyAction(id: "addSplitView", name: "Add Split View", section: .view, shortcuts: [Shortcut("=", [.control, .shift])], triggers: ["split", "split view", "add split"]),
            KeyAction(id: "closeSplitPane", name: "Close this Split Pane", section: .view, shortcuts: [Shortcut("-", [.control, .shift])], triggers: ["close split", "close pane"]),
            KeyAction(id: "separateFromSplit", name: "Separate Page from Split View", section: .view, shortcuts: [], triggers: ["separate", "unsplit"]),
            KeyAction(id: "flipSplitOrientation", name: "Flip Split View Orientation", section: .view, shortcuts: [], triggers: ["vertical split", "horizontal split", "flip split"]),
            KeyAction(id: "nextSplitPane", name: "Switch to Next Split View", section: .view, shortcuts: [], inCommandBar: false),
            KeyAction(id: "previousSplitPane", name: "Switch to Previous Split View", section: .view, shortcuts: [], inCommandBar: false),
            // Spaces
            KeyAction(id: "nextSpace", name: "Next Space", section: .spaces, shortcuts: [Shortcut(Shortcut.right, cmdOpt)], inCommandBar: false),
            KeyAction(id: "previousSpace", name: "Previous Space", section: .spaces, shortcuts: [Shortcut(Shortcut.left, cmdOpt)], inCommandBar: false),
            KeyAction(id: "editSpace", name: "Edit Space…", section: .spaces, shortcuts: [], triggers: ["theme", "color", "emoji", "edit space"]),
            KeyAction(id: "deleteSpace", name: "Delete Space…", section: .spaces, shortcuts: [], triggers: ["delete space", "remove space"]),
            // Crack-specific; Arc has no Space archive.
            KeyAction(id: "archiveSpace", name: "Archive Space…", section: .spaces, shortcuts: [], triggers: ["archive space", "unload space"]),
            KeyAction(id: "viewArchivedSpaces", name: "View Archived Spaces", section: .spaces, shortcuts: [], triggers: ["archived spaces", "restore space"]),
            // Tabs
            KeyAction(id: "pinTab", name: "Pin/Unpin Tab", section: .tabs, shortcuts: [Shortcut("d", cmd)], triggers: ["pin", "unpin"]),
            KeyAction(id: "nextTab", name: "Next Tab", section: .tabs, shortcuts: [Shortcut(Shortcut.down, cmdOpt)], inCommandBar: false),
            KeyAction(id: "previousTab", name: "Previous Tab", section: .tabs, shortcuts: [Shortcut(Shortcut.up, cmdOpt)], inCommandBar: false),
            KeyAction(id: "recentTab", name: "Tab Switcher (forward)", section: .tabs, shortcuts: [Shortcut(Shortcut.tab, .control)], inCommandBar: false),
            KeyAction(id: "recentTabBackward", name: "Tab Switcher (backward)", section: .tabs, shortcuts: [Shortcut(Shortcut.tab, [.control, .shift])], inCommandBar: false),
            KeyAction(id: "favoriteTab", name: "Favorite Tab", section: .tabs, shortcuts: [], triggers: ["move to top apps", "pin to top apps"]),
            KeyAction(id: "removeFromTopApps", name: "Unfavorite Tab", section: .tabs, shortcuts: [], triggers: ["remove from top apps", "unpin from top apps"]),
            KeyAction(id: "renameTab", name: "Rename Current Item", section: .tabs, shortcuts: [], triggers: ["rename"]),
            KeyAction(id: "duplicateTab", name: "Duplicate", section: .tabs, shortcuts: [], triggers: ["duplicate"]),
            KeyAction(id: "resetTab", name: "Reset Tab to Original URL", section: .tabs, shortcuts: [],
                      triggers: ["reset tab"], commandBarTitle: "Reset Tab"),
            // Dedicated TypeTravelCandidate.replacePinnedTab, not a default
            // MainMenu key binding in Arc's current resource.
            KeyAction(id: "replacePinnedTab", name: "Replace Pin with Current Page", section: .tabs, shortcuts: [],
                      triggers: ["replace pinned tab with the current site"]),
            KeyAction(id: "muteTab", name: "Mute / Unmute Tab", section: .tabs, shortcuts: [], triggers: ["mute"]),
            // Archive
            KeyAction(id: "goBack", name: "Go Back", section: .archive, shortcuts: [Shortcut("[", cmd)]),
            KeyAction(id: "goBack_Alternate", name: "Go Back", section: .archive, shortcuts: [Shortcut(Shortcut.left, cmd)], inCommandBar: false),
            KeyAction(id: "goForward", name: "Go Forward", section: .archive, shortcuts: [Shortcut("]", cmd)]),
            KeyAction(id: "goForward_Alternate", name: "Go Forward", section: .archive, shortcuts: [Shortcut(Shortcut.right, cmd)], inCommandBar: false),
            // Arc: Archive ▸ View History ⌘Y opens the browser history page in a new
            // tab, and View Archive opens the Library's Archived Tabs.
            KeyAction(id: "viewHistory", name: "View History", section: .archive, shortcuts: [Shortcut("y", cmd)], triggers: ["history", "show history"]),
            KeyAction(id: "viewArchive", name: "View Archived Tabs", section: .archive, shortcuts: [], triggers: ["archive", "archived tabs", "closed tabs"]),
            // Window
            KeyAction(id: "manageSpaces", name: "Manage Spaces…", section: .spaces, shortcuts: [], triggers: ["manage spaces", "spaces", "profiles"]),
            KeyAction(id: "openLibrary", name: "View Library", section: .window, shortcuts: [Shortcut("l", cmdShift)], triggers: ["library"]),
            KeyAction(id: "viewDownloads", name: "View Downloads", section: .window, shortcuts: [Shortcut("j", cmdShift)], triggers: ["downloads"]),
            // Arc's menu has Window ▸ View Boosts, and File ▸ New Boost / Edit Boost, both
            // hidden there; the command bar lists whichever of the two applies to the page.
            KeyAction(id: "viewBoosts", name: "View Boosts…", section: .window, shortcuts: [], triggers: ["boosts"]),
            KeyAction(id: "newBoost", name: "New Boost", section: .file, shortcuts: [],
                      triggers: ["boost", "new boost", "create boost", "extension", "boost the current page", "edit boost"]),
            KeyAction(id: "editBoost", name: "Edit Boost", section: .file, shortcuts: [],
                      triggers: ["boost", "new boost", "create boost", "extension", "boost the current page", "edit boost"]),
            // Arc's Little Arc "Open in Space" button (LittleBrowserMoveButton) and "Close Little Crack Windows".
            KeyAction(id: "promoteLittleWindow", name: "Open Little Crack in Space", section: .window, shortcuts: [Shortcut("o", cmd)], inCommandBar: false),
            KeyAction(id: "closeLittleWindows", name: "Close Little Crack Windows", section: .window, shortcuts: [], triggers: ["close little"]),
            // Existing AppKit commands also participate in shortcut preferences.
            KeyAction(id: "quitApp", name: "Quit Crack", section: .app, shortcuts: [Shortcut("q", cmd)], inCommandBar: false),
            KeyAction(id: "hideApp", name: "Hide Crack", section: .app, shortcuts: [Shortcut("h", cmd)], inCommandBar: false),
            KeyAction(id: "hideOthers", name: "Hide Other Windows", section: .app, shortcuts: [Shortcut("h", cmdOpt)], inCommandBar: false),
            KeyAction(id: "minimizeWindow", name: "Minimize Window", section: .window, shortcuts: [Shortcut("m", cmd)], inCommandBar: false),
            KeyAction(id: "fullscreen", name: "Enter/Exit Full Screen", section: .view, shortcuts: [Shortcut("f", [.command, .control])], inCommandBar: false),
            // Arc's View > Exit: closes a Peek or leaves fullscreen.
            KeyAction(id: "exit", name: "Exit", section: .view, shortcuts: [Shortcut("\u{1b}", [])], inCommandBar: false),
            // App
            KeyAction(id: "settings", name: "Settings…", section: .app, shortcuts: [Shortcut(",", cmd)], triggers: ["preferences", "settings"]),
            // Arc's app menu shows ⌘♡ beside it, a glyph no key types (see buildMenus).
            KeyAction(id: "setDefaultBrowser", name: "Set as Default Browser", section: .app, shortcuts: [], triggers: ["default browser"]),
            KeyAction(id: "importData", name: "Import from Arc or Dia…", section: .app, shortcuts: [], triggers: ["import", "arc", "dia"]),
        ]
        for n in 1...9 {
            list.append(KeyAction(id: "item\(n)", name: "Go to Tab \(n)", section: .tabs,
                                  shortcuts: [Shortcut("\(n)", cmd)], triggers: ["\(n). tab", "\(n). item"], inCommandBar: false))
            list.append(KeyAction(id: "space\(n)", name: "Go to Space \(n)", section: .spaces,
                                  shortcuts: [Shortcut("\(n)", .control)], inCommandBar: false))
        }
        // Commands whose shortcuts may override web content. Unspecified menu
        // priorities fall back to low.
        let overrideWebView: Set<String> = [
            "newTab", "newWindow", "newIncognitoWindow", "newLittleWindow", "reopenClosedTab", "editURL",
            "closeWindow", "closeTab", "copyURL", "copyURLMarkdown", "nextTab", "previousTab",
            "recentTab", "recentTabBackward", "goBack", "goForward", "quitApp", "hideApp", "minimizeWindow"
        ]
        let promptAfterConsumedByWebView: Set<String> = [
            "print", "focusSidebar", "toggleSidebar", "toggleToolbar", "toggleDeveloperMode", "viewSource",
            "devTools", "inspectElement", "addSplitView", "closeSplitPane", "pinTab",
            "promoteLittleWindow", "fullscreen", "exit"
        ]
        for index in list.indices {
            if overrideWebView.contains(list[index].id) { list[index].priority = .overrideWebView }
            else if promptAfterConsumedByWebView.contains(list[index].id) { list[index].priority = .promptAfterConsumedByWebView }
        }
        return list
    }()
}

/// Arc's View > Appearance commands. They set the appearance of the whole
/// application, which is also the color scheme websites see. Each is a menu
/// item and a Type Travel candidate, and none has a key binding.
enum ApplicationAppearanceCommand: String, CaseIterable {
    case automaticMode, lightMode, darkMode

    /// The stored NSAppearance name; nil follows the system.
    var appearanceName: String? {
        switch self {
        case .automaticMode: return nil
        case .lightMode: return NSAppearance.Name.aqua.rawValue
        case .darkMode: return NSAppearance.Name.darkAqua.rawValue
        }
    }

    var menuTitle: String {
        switch self {
        case .automaticMode: return "Automatic"
        case .lightMode: return "Light"
        case .darkMode: return "Dark"
        }
    }

    var commandBarTitle: String {
        switch self {
        case .automaticMode: return "Switch to Automatic Appearance"
        case .lightMode: return "Switch to Light Mode"
        case .darkMode: return "Switch to Dark Mode"
        }
    }

    var symbol: String {
        switch self {
        case .automaticMode: return "sparkles"
        case .lightMode: return "sun.max"
        case .darkMode: return "moon.stars.fill"
        }
    }

    /// Lowercased, as the command bar compares them with a lowercased query.
    var triggers: [String] {
        switch self {
        case .automaticMode: return ["switch to automatic appearance", "switch automatic mode", "automatic mode"]
        case .lightMode: return ["switch to light mode", "switch light mode", "light mode"]
        case .darkMode: return ["switch to dark mode", "switch dark mode", "dark mode", "night mode"]
        }
    }

    /// The menu checks Automatic while the application has no appearance of
    /// its own, and otherwise the item whose name equals that appearance's.
    func isSelected(applicationAppearanceName name: String?) -> Bool { name == appearanceName }
}

extension Notification.Name {
    /// Posted when the user edits shortcuts; the app rebuilds its menus.
    static let crackKeyBindingsChanged = Notification.Name("crackKeyBindingsChanged")
}
