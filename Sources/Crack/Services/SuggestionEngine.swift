import Foundation

enum CommandBarMode: Equatable {
    /// ⌘T: commit creates a new tab in the current space.
    case newTab
    /// ⌘L: commit navigates the current tab.
    case editURL
}

enum SuggestionKind: Equatable {
    case switchToTab(UUID)
    case archived(UUID)
    case history
    case navigate
    case search
    case topDomain
    case command(String)
    case switchSpace(UUID)
    case moveToSpace(UUID)
    case openFolder(UUID)
    case moveToFolder(UUID)

    var folderActionTitle: String? {
        switch self {
        case .openFolder: return "Open"
        case .moveToFolder: return "Pin to"
        default: return nil
        }
    }
}

struct Suggestion: Identifiable, Equatable {
    let id: String
    let kind: SuggestionKind
    let title: String
    let subtitle: String
    let url: String?
    let faviconKey: String?
    let symbol: String?
    let trailing: String?
    var spaceID: UUID? = nil
    var folderPathPrefix: String? = nil
    /// Searchable phrases supplied by a TypeTravel action candidate. These are
    /// separate from its display title and from URL/tab text matches.
    var typeTravelPhrases: [String] = []
    /// Arc's searchable action phrases of a Space or folder candidate, read by the
    /// long-query prefix match.
    var typeTravelActionPhrases: [String] = []
    /// The query reaches the Space or folder name itself, not only the action
    /// word. Only such results take part in the Space and folder ordering.
    var typeTravelTargetMatch = false
    var tabID: UUID? {
        if case .switchToTab(let id) = kind { return id }
        return nil
    }
}

struct SuggestionResult {
    var items: [Suggestion] = []
    /// Host (or more) to complete the typed text to, e.g. "github.com".
    var inlineCompletion: String?
    var query: String = ""
}

/// Everything one search reads, taken on the main actor. The model
/// collections are copy-on-write values, so taking them walks nothing.
struct SuggestionSearch: @unchecked Sendable {
    let query: String
    /// The typed-text row and the command, Space and folder candidates depend
    /// on window state, so the main actor resolves them. nil for an empty query.
    let typed: Suggestion?
    let commands: [Suggestion]
    /// What a folder's Pin to result would move; empty when nothing can move.
    let folderMoveSources: [UUID]
    let currentTabID: UUID?
    let items: [UUID: SidebarItem]
    let spaces: [UUID: Space]
    let spaceOrder: [UUID]
    let focusedSpaceID: UUID
    let archive: [ArchivedItem]
    let history: [String: HistoryEntry]
    let typeTravelUsage: [String: TypeTravelUsage]
    let now: Date

    // The same answers as SidebarStore.rootContainer(of:), spaceID(ofItem:)
    // and isPinned(_:), read from the copied collections.
    func rootContainer(of id: UUID) -> ContainerKind? {
        var current = items[id]
        var hops = 0
        while let item = current, hops < 64 {
            if let kind = item.container { return kind }
            guard let parent = item.parentID else { return nil }
            current = items[parent]
            hops += 1
        }
        return nil
    }

    func spaceID(ofItem id: UUID) -> UUID? {
        guard let kind = rootContainer(of: id) else { return nil }
        if case .favorites(let profile) = kind {
            if spaces[focusedSpaceID]?.profileID == profile { return focusedSpaceID }
            return spaceOrder.first { spaces[$0]?.profileID == profile }
        }
        return kind.spaceID
    }

    func isPinned(_ id: UUID) -> Bool {
        switch rootContainer(of: id) {
        case .pinned, .favorites: return true
        default: return false
        }
    }

    /// The same answer as SidebarStore.canMoveFolderCommandItems.
    func canMoveFolderCommandItems(_ ids: [UUID], to folderID: UUID, focusedItemID: UUID?) -> Bool {
        guard !ids.isEmpty, items[folderID]?.isFolder == true,
              case .pinned? = rootContainer(of: folderID),
              focusedItemID.flatMap({ items[$0]?.parentID }) != folderID else { return false }
        return ids.contains { items[$0]?.parentID != folderID }
    }
}

/// Marks a search that a newer query replaced.
final class SuggestionSearchToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

/// Direct text matches across open tabs, archive, history, domains and commands.
@MainActor
final class SuggestionEngine {
    unowned let store: SidebarStore
    unowned let bindings: KeyBindingRegistry
    /// Supplied by the owning window. No runtime means no saved-page command.
    var livePageURL: (UUID) -> String? = { _ in nil }
    var selectedSidebarItems: () -> Set<UUID> = { [] }
    var allowsFolderMoves = true
    var isCommandEnabled: (String) -> Bool = { _ in true }

    init(store: SidebarStore, bindings: KeyBindingRegistry) {
        self.store = store
        self.bindings = bindings
    }

    // MARK: Entry

    func suggestions(for rawQuery: String, mode: CommandBarMode, currentTabID: UUID?) -> SuggestionResult {
        Self.result(of: search(for: rawQuery, mode: mode, currentTabID: currentTabID)) ?? SuggestionResult()
    }

    /// The part of a search that needs the main actor. Arc's command bar starts a
    /// search for every query change, replacing the one in flight, and its sources
    /// work on a serial userInteractive queue before the output returns to the
    /// main queue. `result(of:)` is the part that can run on such a queue.
    func search(for rawQuery: String, mode: CommandBarMode, currentTabID: UUID?) -> SuggestionSearch {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = query.lowercased()
        return SuggestionSearch(query: query, typed: q.isEmpty ? nil : typedRow(query: query),
                                commands: q.isEmpty ? [] : commandSuggestions(q, currentTabID: currentTabID),
                                folderMoveSources: q.isEmpty || !allowsFolderMoves ? []
                                    : store.folderCommandMoveItems(selectedIDs: selectedSidebarItems(), fallbackItemID: currentTabID),
                                currentTabID: currentTabID, items: store.items, spaces: store.spaces,
                                spaceOrder: store.spaceOrder, focusedSpaceID: store.focusedSpaceID,
                                archive: store.archive, history: store.history,
                                typeTravelUsage: store.focusedTypeTravelUsage, now: Date())
    }

    private struct Replaced: Error {}

    /// nil when `isCancelled` reports that a newer search replaced this one.
    nonisolated static func result(of search: SuggestionSearch, isCancelled: () -> Bool = { false }) -> SuggestionResult? {
        try? computeResult(of: search, isCancelled: isCancelled)
    }

    private nonisolated static func computeResult(of search: SuggestionSearch, isCancelled: () -> Bool) throws -> SuggestionResult {
        let query = search.query
        let q = query.lowercased()
        var result = SuggestionResult(query: query)
        guard let typed = search.typed else { return result }
        var scanned = 0
        func proceed() throws {
            scanned += 1
            if scanned % 512 == 0, isCancelled() { throw Replaced() }
        }

        let words = q.split(whereSeparator: \.isWhitespace)
        var items: [Suggestion] = []
        let tabs = search.items.values.filter { $0.isTab }
        items.append(contentsOf: try tabSuggestions(words, tabs: tabs, in: search, proceed: proceed))
        items.append(contentsOf: try archiveSuggestions(words, in: search, proceed: proceed))
        items.append(contentsOf: try historySuggestions(words, openURLs: Set(tabs.compactMap { $0.tab?.url }), in: search, proceed: proceed))
        items.append(contentsOf: topDomainSuggestions(q))
        items.append(contentsOf: search.commands)
        items.append(contentsOf: try folderSuggestions(q, in: search, proceed: proceed))
        if isCancelled() { throw Replaced() }

        items = dedupe(items)
        items = prioritizingSpacesAndFolders(items, typed: typed, query: q, in: search)

        // Preserve URL inline completion. For a multiword search, Arc's final
        // TypeTravel stage can retain the leading action before typed search.
        let completion = inlineCompletion(q, candidates: items)
        if let completion, let idx = items.firstIndex(where: { $0.id == completion.candidateID }) {
            let c = items.remove(at: idx)
            items.insert(c, at: 0)
            items.insert(typed, at: 1)
        } else {
            items = Self.insertingTypedRow(typed, query: q, into: items)
        }
        result.items = Array(items.prefix(8))
        result.inlineCompletion = completion?.text
        return result
    }

    /// Keep the first action ahead of a typed search when its phrase starts with the query.
    nonisolated static func insertingTypedRow(_ typed: Suggestion, query: String, into candidates: [Suggestion]) -> [Suggestion] {
        let q = query.lowercased()
        let retainsLeadingAction = typed.kind == .search && q.contains(" ") &&
            candidates.first?.typeTravelPhrases.contains { $0.lowercased().hasPrefix(q) } == true
        var items = candidates
        items.insert(typed, at: retainsLeadingAction ? 1 : 0)
        return items
    }

    // MARK: Typed text

    nonisolated static func looksLikeURL(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.isEmpty || t.contains(" ") { return false }
        if t.range(of: #"^[a-zA-Z][a-zA-Z0-9+.\-]*://"#, options: .regularExpression) != nil { return true }
        if t.hasPrefix("localhost") || t.hasPrefix("about:") || t.hasPrefix("view-source:") || t.hasPrefix("data:") || t.hasPrefix("file:") { return true }
        if t.range(of: #"^(\d{1,3}\.){3}\d{1,3}(:\d+)?(/.*)?$"#, options: .regularExpression) != nil { return true }
        // host.tld[:port][/path]
        return t.range(of: #"^[\w\-]+(\.[\w\-]+)+(:\d+)?(/\S*)?$"#, options: .regularExpression) != nil
    }

    nonisolated static func urlFromInput(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.range(of: #"^[a-zA-Z][a-zA-Z0-9+.\-]*:"#, options: .regularExpression) != nil { return t }
        if t.hasPrefix("localhost") || t.range(of: #"^(\d{1,3}\.){3}\d{1,3}"#, options: .regularExpression) != nil {
            return "http://" + t
        }
        return "https://" + t
    }

    private func typedRow(query: String) -> Suggestion {
        if Self.looksLikeURL(query) {
            let url = Self.urlFromInput(query)
            return Suggestion(id: "typed", kind: .navigate, title: query, subtitle: "Open URL", url: url,
                              faviconKey: FaviconCache.key(for: url), symbol: "globe", trailing: nil)
        }
        let engine = store.settings.searchEngine
        return Suggestion(id: "typed", kind: .search, title: query, subtitle: "Search \(engine.label)",
                          url: engine.searchURL(query), faviconKey: nil, symbol: "magnifyingglass", trailing: nil)
    }

    // MARK: Sources

    private nonisolated static func tabSuggestions(_ words: [Substring], tabs: [SidebarItem], in search: SuggestionSearch,
                                                   proceed: () throws -> Void) throws -> [Suggestion] {
        var out: [Suggestion] = []
        for tab in tabs where tab.id != search.currentTabID {
            try proceed()
            guard let t = tab.tab, matches(words, title: tab.displayTitle, url: t.url) else { continue }
            let sid = search.spaceID(ofItem: tab.id)
            let spaceName = sid.flatMap { search.spaces[$0]?.title } ?? ""
            let pinned = search.isPinned(tab.id)
            out.append(Suggestion(id: "tab:\(tab.id)", kind: .switchToTab(tab.id), title: tab.displayTitle,
                                  subtitle: [spaceName, pinned ? "Pinned" : "", Self.humanURL(t.url)].filter { !$0.isEmpty }.joined(separator: " · "),
                                  url: t.url, faviconKey: t.faviconKey, symbol: nil, trailing: "Switch to Tab", spaceID: sid))
        }
        return out.sorted(by: Self.byTitle)
    }

    private nonisolated static func archiveSuggestions(_ words: [Substring], in search: SuggestionSearch,
                                                       proceed: () throws -> Void) throws -> [Suggestion] {
        var out: [Suggestion] = []
        for entry in search.archive.prefix(400) {
            try proceed()
            guard let t = entry.item.tab, matches(words, title: entry.item.displayTitle, url: t.url) else { continue }
            let spaceName = entry.sourceSpaceID.flatMap { search.spaces[$0]?.title } ?? ""
            out.append(Suggestion(id: "arch:\(entry.id)", kind: .archived(entry.id), title: entry.item.displayTitle,
                                  subtitle: ["Archived \(Self.relative(entry.archivedAt))", spaceName, Self.humanURL(t.url)].filter { !$0.isEmpty }.joined(separator: " · "),
                                  url: t.url, faviconKey: t.faviconKey, symbol: nil, trailing: "Restore"))
        }
        return out.sorted(by: Self.byTitle)
    }

    private nonisolated static func historySuggestions(_ words: [Substring], openURLs: Set<String>, in search: SuggestionSearch,
                                                       proceed: () throws -> Void) throws -> [Suggestion] {
        var out: [Suggestion] = []
        for h in search.history.values where !openURLs.contains(h.url) {
            try proceed()
            guard matches(words, title: h.title, url: h.url) else { continue }
            out.append(Suggestion(id: "hist:\(h.url)", kind: .history, title: h.title.isEmpty ? Self.humanURL(h.url) : h.title,
                                  subtitle: Self.humanURL(h.url), url: h.url, faviconKey: FaviconCache.key(for: h.url),
                                  symbol: "clock", trailing: nil))
        }
        return out.sorted(by: Self.byTitle)
    }

    private nonisolated static func topDomainSuggestions(_ q: String) -> [Suggestion] {
        guard !q.contains(" ") else { return [] }
        var out: [Suggestion] = []
        for d in PopularDomains.list {
            let bare = d.hasPrefix("www.") ? String(d.dropFirst(4)) : d
            guard bare.hasPrefix(q) || d.hasPrefix(q) else { continue }
            let url = "https://\(d)/"
            out.append(Suggestion(id: "top:\(d)", kind: .topDomain, title: bare, subtitle: "Open URL", url: url,
                                  faviconKey: FaviconCache.key(for: url), symbol: "globe", trailing: nil))
        }
        return out
    }

    /// Commands whose menu item carries its own Type Travel image use it.
    private nonisolated static func commandSymbol(_ id: String) -> String {
        switch id {
        case "focusSidebar": return "sidebar.left"
        case "newIncognitoWindow": return "macwindow.on.rectangle"
        default: return "command"
        }
    }

    private func commandSuggestions(_ q: String, currentTabID: UUID?) -> [Suggestion] {
        guard q.count >= 2 else { return [] }
        var out: [Suggestion] = []
        func nameMatches(_ name: String, triggers: [String] = []) -> Bool {
            name.lowercased().contains(q) || triggers.contains { $0.hasPrefix(q) }
        }
        for a in bindings.actions where a.inCommandBar {
            // The text match comes first: the availability checks below walk
            // the sidebar tree, and every keystroke runs this on the main actor.
            let title = a.commandBarTitle ?? a.name
            guard nameMatches(title, triggers: a.triggers) || nameMatches(a.name) else { continue }
            guard isCommandEnabled(a.id) else { continue }
            if a.id == "favoriteTab" || a.id == "removeFromTopApps" {
                let operation: SidebarFavoriteCommand.Operation = a.id == "favoriteTab" ? .favorite : .unfavorite
                guard store.favoriteCommand(operation, selectedIDs: selectedSidebarItems(), fallbackItemID: currentTabID) != nil else { continue }
            }
            if a.id == "resetTab" || a.id == "replacePinnedTab" {
                guard let currentTabID,
                      store.canResetPinnedTab(currentTabID, currentURL: livePageURL(currentTabID)) else { continue }
            }
            out.append(Suggestion(id: "cmd:\(a.id)", kind: .command(a.id), title: title, subtitle: "Command",
                                  url: nil, faviconKey: nil, symbol: Self.commandSymbol(a.id), trailing: bindings.validShortcut(for: a.id)?.display,
                                  typeTravelPhrases: [a.name] + a.triggers))
        }
        // Air Traffic Control is a Type Travel candidate of its own rather than
        // a key-bindable command: it opens Settings on Links with the sheet.
        let airTrafficControlTriggers = ["link preferences", "air traffic control", "air traffic controller"]
        if nameMatches("Air Traffic Control", triggers: airTrafficControlTriggers), isCommandEnabled("airTrafficControl") {
            out.append(Suggestion(id: "cmd:airTrafficControl", kind: .command("airTrafficControl"), title: "Air Traffic Control",
                                  subtitle: "Command", url: nil, faviconKey: nil, symbol: Self.commandSymbol("airTrafficControl"),
                                  trailing: nil, typeTravelPhrases: ["Air Traffic Control"] + airTrafficControlTriggers))
        }
        // The three Appearance menu items are Type Travel candidates too, and
        // like Air Traffic Control they have no key binding.
        for command in ApplicationAppearanceCommand.allCases
        where nameMatches(command.commandBarTitle, triggers: command.triggers) && isCommandEnabled(command.rawValue) {
            out.append(Suggestion(id: "cmd:\(command.rawValue)", kind: .command(command.rawValue),
                                  title: command.commandBarTitle, subtitle: "Command", url: nil, faviconKey: nil,
                                  symbol: command.symbol, trailing: nil,
                                  typeTravelPhrases: [command.commandBarTitle] + command.triggers))
        }
        for space in store.orderedSpaces where space.id != store.focusedSpaceID {
            let name = space.title
            let switchTitle = "Switch to \(name)"
            if nameMatches(switchTitle) {
                out.append(Suggestion(id: "space:\(space.id)", kind: .switchSpace(space.id), title: switchTitle,
                                      subtitle: "Space", url: nil, faviconKey: nil, symbol: nil, trailing: space.emoji,
                                      typeTravelActionPhrases: ["\(name) space", switchTitle, "Focus \(name)", "Focus on \(name)"],
                                      typeTravelTargetMatch: Self.matchesTarget(q, name: name, phrases: [switchTitle])))
            }
            let moveTitle = "Move Tab to \(name)"
            if currentTabID != nil, nameMatches(moveTitle) {
                out.append(Suggestion(id: "move:\(space.id)", kind: .moveToSpace(space.id), title: moveTitle,
                                      subtitle: "Space", url: nil, faviconKey: nil, symbol: "arrow.right.square", trailing: space.emoji,
                                      typeTravelActionPhrases: ["Move to \(name)"],
                                      typeTravelTargetMatch: Self.matchesTarget(q, name: name, phrases: [moveTitle])))
            }
        }
        return out
    }

    /// Open and Pin to results for every folder, in Space and sidebar order.
    private nonisolated static func folderSuggestions(_ q: String, in search: SuggestionSearch,
                                                      proceed: () throws -> Void) throws -> [Suggestion] {
        guard q.count >= 2 else { return [] }
        var out: [Suggestion] = []
        func nameMatches(_ name: String) -> Bool { name.lowercased().contains(q) }
        let sources = search.folderMoveSources
        // The model supplies identity and each folder's own searchable title.
        // The containing Space and ancestor names belong to the result capsule.
        func collectFolders(under parent: UUID, in space: Space, path: [String]) throws {
            for childID in search.items[parent]?.children ?? [] {
                try proceed()
                guard let folder = search.items[childID], folder.isFolder else { continue }
                let name = folder.displayTitle
                let prefix = Self.folderPathPrefix(path)
                let openPhrases = ["Open \(name)", "Find \(name)"]
                let movePhrases = ["Pin to \(name)", "Move to \(name)"]
                func add(_ kind: SuggestionKind, id: String, symbol: String, phrases: [String]) {
                    guard let action = kind.folderActionTitle,
                          phrases.contains(where: { nameMatches($0) }) else { return }
                    out.append(Suggestion(id: "\(id):\(folder.id)", kind: kind, title: "\(action) \(name)",
                                          subtitle: name, url: nil, faviconKey: nil, symbol: symbol, trailing: nil,
                                          spaceID: space.id, folderPathPrefix: prefix,
                                          typeTravelPhrases: [name] + phrases,
                                          typeTravelActionPhrases: phrases,
                                          typeTravelTargetMatch: Self.matchesTarget(q, name: name, phrases: phrases)))
                }
                add(.openFolder(folder.id), id: "open-folder", symbol: "folder", phrases: openPhrases)
                if search.canMoveFolderCommandItems(sources, to: folder.id, focusedItemID: search.currentTabID) {
                    add(.moveToFolder(folder.id), id: "pin-to-folder", symbol: "arrow.up.left", phrases: movePhrases)
                }
                try collectFolders(under: folder.id, in: space, path: path + [name])
            }
        }
        for space in search.spaceOrder.compactMap({ search.spaces[$0] }) {
            try collectFolders(under: space.pinnedContainerID, in: space, path: [space.title])
        }
        return out
    }

    /// Arc's capsule prefix: every path component followed by " / ", joined,
    /// with the trailing space trimmed.
    nonisolated static func folderPathPrefix(_ path: [String]) -> String {
        path.map { $0 + " / " }.joined().trimmingCharacters(in: .whitespaces)
    }

    /// Whether a lowercased query matches the Space or folder name, or matches
    /// one of its "<action> <name>" phrases across the name part. A query that
    /// only matches the action word ("open", "pin to") does not.
    nonisolated static func matchesTarget(_ query: String, name: String, phrases: [String]) -> Bool {
        let name = name.lowercased()
        if name.contains(query) { return true }
        return phrases.contains { phrase in
            let phrase = phrase.lowercased()
            guard phrase.hasSuffix(name), let match = phrase.range(of: query) else { return false }
            return match.upperBound > phrase.index(phrase.endIndex, offsetBy: -name.count)
        }
    }

    /// Space and folder results that match by name lead the list, ordered by
    /// Arc's score for Space and folder candidates (TypeTravelRanking).
    ///
    /// Placing them ahead of tabs, history and commands is Crack's rule. Arc
    /// ranks every candidate by one score, in which Space and folder actions have
    /// the highest ordinary archetype value; the other kinds' match, recency and
    /// Chromium features are not known, so Crack keeps its own order for those.
    private nonisolated static func prioritizingSpacesAndFolders(_ items: [Suggestion], typed: Suggestion, query: String,
                                                                 in search: SuggestionSearch) -> [Suggestion] {
        let leading = items.enumerated().filter { $0.element.typeTravelTargetMatch }
        guard !leading.isEmpty else { return items }
        let now = search.now
        let archetypes = TypeTravelRanking.Statistics((items + [typed]).map { TypeTravelRanking.archetype(for: $0.kind) })
        let bumps = TypeTravelRanking.Statistics(items.compactMap { TypeTravelRanking.bump(for: $0.kind) })
        let scored = leading.map { index, suggestion -> (index: Int, suggestion: Suggestion, score: Double) in
            let usage = TypeTravelRanking.usageKey(for: suggestion.kind).flatMap { search.typeTravelUsage[$0] }
            let score = TypeTravelRanking.score(
                archetype: TypeTravelRanking.archetype(for: suggestion.kind),
                bump: TypeTravelRanking.bump(for: suggestion.kind) ?? TypeTravelRanking.Bump.command,
                recentlyUsed: TypeTravelRanking.isRecentlyUsed(usage, now: now),
                prefixForLongQuery: TypeTravelRanking.isPrefixForLongQuery(query, phrases: suggestion.typeTravelActionPhrases),
                archetypes: archetypes, bumps: bumps)
            return (index, suggestion, score)
        }
        let ordered = scored.sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
        return ordered.map(\.suggestion) + items.filter { !$0.typeTravelTargetMatch }
    }

    private nonisolated static func matches(_ words: [Substring], title: String, url: String) -> Bool {
        let title = title.lowercased()
        let url = url.lowercased()
        return words.allSatisfy { title.contains($0) || url.contains($0) }
    }

    // Model collections may be dictionaries or stored in date order. Use
    // titles with stable tie-breakers so navigation and visits cannot reorder them.
    private nonisolated static func byTitle(_ lhs: Suggestion, _ rhs: Suggestion) -> Bool {
        (lhs.title.lowercased(), lhs.url ?? "", lhs.id) < (rhs.title.lowercased(), rhs.url ?? "", rhs.id)
    }

    /// Arc dedups by title+host for sites whose tabs share titles
    /// (command_bar_behavior.json: dedupByTitleAndHostList).
    nonisolated private static let dedupHosts: Set<String> = ["figma.com", "www.figma.com", "notion.so", "www.notion.so", "github.com",
                                                   "zoom.us", "maps.google.com", "console.cloud.google.com", "app.slack.com",
                                                   "linear.app", "www.youtube.com", "docs.google.com", "mail.google.com"]

    private nonisolated static func dedupe(_ items: [Suggestion]) -> [Suggestion] {
        var seen: Set<String> = []
        var out: [Suggestion] = []
        for s in items {
            var key = s.id
            if let url = s.url, let host = URL(string: url)?.host?.lowercased() {
                key = Self.dedupHosts.contains(host) ? "\(host)|\(s.title.lowercased())" : url
            }
            if seen.insert(key).inserted { out.append(s) }
        }
        return out
    }

    private nonisolated static func inlineCompletion(_ q: String, candidates: [Suggestion]) -> (text: String, candidateID: String)? {
        guard !q.contains(" "), q.count >= 2, !Self.looksLikeURL(q) || !q.contains("/") else { return nil }
        for c in candidates {
            guard let url = c.url, let host = URL(string: url)?.host?.lowercased() else { continue }
            let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            if bare.hasPrefix(q) && bare != q { return (bare, c.id) }
            if host.hasPrefix(q) && host != q { return (host, c.id) }
        }
        return nil
    }

    // MARK: Formatting

    nonisolated static func humanURL(_ url: String) -> String {
        var s = url
        for p in ["https://www.", "http://www.", "https://", "http://"] where s.hasPrefix(p) { s = String(s.dropFirst(p.count)); break }
        if s.hasSuffix("/") { s.removeLast() }
        if s.count > 70 { s = String(s.prefix(67)) + "…" }
        return s
    }

    nonisolated static func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }
}

enum PopularDomains {
    static let list: [String] = [
        "google.com", "youtube.com", "github.com", "gmail.com", "mail.google.com", "docs.google.com", "drive.google.com",
        "calendar.google.com", "maps.google.com", "chatgpt.com", "claude.ai", "x.com", "twitter.com", "reddit.com",
        "wikipedia.org", "en.wikipedia.org", "amazon.com", "apple.com", "developer.apple.com", "netflix.com", "linkedin.com",
        "facebook.com", "instagram.com", "notion.so", "figma.com", "slack.com", "app.slack.com", "discord.com", "zoom.us",
        "vercel.com", "stackoverflow.com", "npmjs.com", "medium.com", "nytimes.com", "bbc.com", "spotify.com",
        "open.spotify.com", "stripe.com", "dashboard.stripe.com", "cloudflare.com",
        "aws.amazon.com", "console.cloud.google.com", "linear.app", "trello.com", "asana.com", "dropbox.com",
        "icloud.com", "twitch.tv", "pinterest.com", "ebay.com", "booking.com", "airbnb.com", "paypal.com",
        "convex.dev", "supabase.com", "openai.com", "platform.openai.com", "anthropic.com", "huggingface.co",
        "producthunt.com", "news.ycombinator.com", "arc.net",
    ]
}
