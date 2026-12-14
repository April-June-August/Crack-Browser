import Foundation
import Observation

enum SpaceDeletionSource: Equatable {
    case contextMenu
    // Crack's import/conversion cleanup is not a user Delete Space action.
    case internalCleanup
}

private struct SidebarDeletedSpace {
    let space: Space
    let index: Int
    let items: [SidebarItem]
    let wasFocused: Bool
    // Crack keeps these per-window values outside Arc's Space/item models.
    // Transport only this Space's state, never the window's whole selection.
    let selectedTabID: UUID?
    let expansion: [UUID: SidebarItemExpansionState]
}

@MainActor
private final class SidebarWindowReference {
    weak var store: SidebarStore?
    init(_ store: SidebarStore) { self.store = store }
}

/// Only changed records survive registration. The temporary dictionaries use
/// Swift copy-on-write while a synchronous semantic action is executing.
private struct SidebarUndoSnapshot {
    var items: [UUID: SidebarItem]
    var spaces: [UUID: Space]
    var spaceOrder: [UUID]
    var archive: [ArchivedItem]
    var selection: [UUID: UUID]?
    var focusedSpace: UUID?
}

private struct SidebarUndoChange<Value> {
    var id: UUID
    var before: Value?
    var after: Value?
}

private struct SidebarUndoLocation: Equatable {
    let parent: UUID
    let index: Int
}

@MainActor
private final class SidebarWindowUndoTarget {
    let id: UUID
    let isRedo: Bool
    var perform: () -> Void = {}
    init(id: UUID, isRedo: Bool) { self.id = id; self.isRedo = isRedo }
}

/// What Redo of a closed step repeats: archiving one tab, archiving a whole
/// sidebar row (a split with its panes), or deleting a folder.
enum SidebarClosedStepRedo: Equatable {
    case tab(UUID)
    case sidebarItem(UUID)
    case folder(UUID)
}

private struct SidebarClosedItemStep {
    let id = UUID()
    let inverse: SidebarUndoPatch
    let itemIDToSelect: UUID
    let itemWasFocusedWhenClosed: Bool
    /// The closed row (a tab, split or folder). Restoring it opens the
    /// folders above it.
    let rowID: UUID
    /// How many closed items the step counts as for the action name.
    let closedCount: Int
    let redo: SidebarClosedStepRedo
}

private struct SidebarClosedItemsGroup {
    let id = UUID()
    var steps: [SidebarClosedItemStep]
    var singleActionName = "Archive Tab"
    var pluralActionName = "Archive Tabs"
    var actionName: String { steps.reduce(0) { $0 + $1.closedCount } == 1 ? singleActionName : pluralActionName }
}

/// Arc captures the requested identities and their original location indices.
/// Restore those indices without replacing the parent's current child array.
/// Membership changes additionally cover recreated/deleted split containers.
private struct SidebarUndoOrder {
    let placements: [(id: UUID, index: Int)]
    let affected: Set<UUID>

    init(from source: [UUID], to target: [UUID], movedIDs: Set<UUID> = []) {
        let affected = Set(source).symmetricDifference(target).union(movedIDs.intersection(Set(source).union(target)))
        self.affected = affected
        placements = target.enumerated().compactMap { affected.contains($0.element) ? ($0.element, $0.offset) : nil }
    }

    func applying(to current: [UUID], excluding blocked: Set<UUID> = [], availableIDs: Set<UUID>? = nil) -> [UUID] {
        var result = current.filter { !affected.contains($0) || blocked.contains($0) }
        for (id, index) in placements where !blocked.contains(id) && availableIDs?.contains(id) != false {
            result.insert(id, at: min(index, result.count))
        }
        return result
    }
}

private struct SidebarUndoPatch {
    var items: [SidebarUndoChange<SidebarItem>]
    var itemOrders: [UUID: SidebarUndoOrder]
    let locations: [UUID: SidebarUndoLocation]
    var spaces: [SidebarUndoChange<Space>]
    var archive: [SidebarUndoChange<ArchivedItem>]
    var spaceOrder: SidebarUndoOrder?
    var archiveOrder: SidebarUndoOrder?
    var includesSelection: Bool
    var selection: [SidebarUndoChange<UUID>]
    var focusedSpace: SidebarUndoChange<UUID>?
    let locationsOnly: Bool
    let movedIDs: Set<UUID>

    var isEmpty: Bool {
        items.isEmpty && itemOrders.isEmpty && locations.isEmpty && spaces.isEmpty && archive.isEmpty && spaceOrder == nil
            && archiveOrder == nil && selection.isEmpty && focusedSpace == nil
    }

    init(before: SidebarUndoSnapshot, after: SidebarUndoSnapshot, locationsOnly: Bool = false, movedIDs: Set<UUID> = []) {
        self.locationsOnly = locationsOnly
        func location(_ id: UUID, in items: [UUID: SidebarItem]) -> SidebarUndoLocation? {
            guard let parent = items[id]?.parentID, let index = items[parent]?.children.firstIndex(of: id) else { return nil }
            return SidebarUndoLocation(parent: parent, index: index)
        }
        let effectiveMovedIDs = Set(movedIDs.filter { id in
            if let old = location(id, in: before.items), let new = location(id, in: after.items) { return old != new }
            if let old = before.spaceOrder.firstIndex(of: id), let new = after.spaceOrder.firstIndex(of: id) { return old != new }
            return false
        })
        self.movedIDs = effectiveMovedIDs
        let rawItems = Self.changes(before.items, after.items)
        var orders: [UUID: SidebarUndoOrder] = [:]
        var retainedItems: [SidebarUndoChange<SidebarItem>] = []
        var locationIDs = effectiveMovedIDs
        for change in rawItems {
            guard var a = change.before, var b = change.after else { retainedItems.append(change); continue }
            if a.parentID != b.parentID { locationIDs.insert(change.id) }
            if a.children != b.children {
                let order = SidebarUndoOrder(from: b.children, to: a.children, movedIDs: effectiveMovedIDs)
                if !order.affected.isEmpty { orders[change.id] = order }
            }
            // Parent arrays are not retained in the action payload. Only the
            // exact affected IDs/indices above are needed for its inverse.
            a.children = []; b.children = []
            var merged = b
            Self.mergeItem(from: b, to: a, into: &merged, locationsOnly: locationsOnly)
            if merged != b { retainedItems.append(SidebarUndoChange(id: change.id, before: a, after: b)) }
        }
        items = retainedItems
        itemOrders = orders
        locations = Dictionary(locationIDs.compactMap { id -> (UUID, SidebarUndoLocation)? in
            guard let original = location(id, in: before.items), let destination = location(id, in: after.items),
                  original != destination else { return nil }
            return (id, original)
        }, uniquingKeysWith: { first, _ in first })
        spaces = Self.changes(before.spaces, after.spaces)
        archive = Self.changes(Dictionary(before.archive.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last }),
                               Dictionary(after.archive.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last }))
        spaceOrder = before.spaceOrder == after.spaceOrder ? nil : SidebarUndoOrder(from: after.spaceOrder, to: before.spaceOrder, movedIDs: effectiveMovedIDs)
        let oldArchiveIDs = before.archive.map(\.id), newArchiveIDs = after.archive.map(\.id)
        archiveOrder = oldArchiveIDs == newArchiveIDs ? nil : SidebarUndoOrder(from: newArchiveIDs, to: oldArchiveIDs)
        includesSelection = before.selection != nil
        selection = Self.changes(before.selection ?? [:], after.selection ?? [:])
        focusedSpace = before.focusedSpace == after.focusedSpace ? nil
            : SidebarUndoChange(id: before.focusedSpace ?? after.focusedSpace ?? BrowserProfile.defaultID,
                                before: before.focusedSpace, after: after.focusedSpace)
    }

    private static func changes<Value: Equatable>(_ before: [UUID: Value], _ after: [UUID: Value]) -> [SidebarUndoChange<Value>] {
        Set(before.keys).union(after.keys).compactMap { id in
            before[id] == after[id] ? nil : SidebarUndoChange(id: id, before: before[id], after: after[id])
        }
    }

    private static func merge<Root, Value: Equatable>(_ key: WritableKeyPath<Root, Value>,
                                                     from source: Root, to target: Root, into current: inout Root) {
        if source[keyPath: key] != target[keyPath: key] { current[keyPath: key] = target[keyPath: key] }
    }

    static func mergeItem(from source: SidebarItem, to target: SidebarItem, into current: inout SidebarItem,
                          locationsOnly: Bool = false, restoreParent: Bool = true) {
        if restoreParent { merge(\.parentID, from: source, to: target, into: &current) }
        guard !locationsOnly else { return }
        merge(\.title, from: source, to: target, into: &current)
        merge(\.folderIcon, from: source, to: target, into: &current)
        merge(\.customIcon, from: source, to: target, into: &current)
        switch (source.data, target.data, current.data) {
        case (.tab(let a), .tab(let b), .tab(var c)):
            merge(\.url, from: a, to: b, into: &c)
            merge(\.savedURL, from: a, to: b, into: &c)
            merge(\.pinnedFaviconKey, from: a, to: b, into: &c)
            merge(\.savedTitle, from: a, to: b, into: &c)
            merge(\.pinnedTitle, from: a, to: b, into: &c)
            merge(\.muted, from: a, to: b, into: &c)
            merge(\.referrerID, from: a, to: b, into: &c)
            merge(\.activeTabBeforeCreationID, from: a, to: b, into: &c)
            merge(\.faviconKey, from: a, to: b, into: &c)
            merge(\.customIconKey, from: a, to: b, into: &c)
            merge(\.tileColor, from: a, to: b, into: &c)
            current.data = .tab(c)
        case (.split(let a), .split(let b), .split(var c)):
            merge(\.widthFactors, from: a, to: b, into: &c)
            merge(\.orientation, from: a, to: b, into: &c)
            merge(\.focusTabID, from: a, to: b, into: &c)
            current.data = .split(c)
        default:
            if source.data != target.data { current.data = target.data }
        }
        // Unread/last-active timestamps are live activity, not structural
        // inverse data. New/deleted identities retain their complete payload.
    }

    static func mergeSpace(from source: Space, to target: Space, into current: inout Space) {
        merge(\.title, from: source, to: target, into: &current)
        merge(\.emoji, from: source, to: target, into: &current)
        merge(\.theme, from: source, to: target, into: &current)
        merge(\.favoritesContainerID, from: source, to: target, into: &current)
        merge(\.pinnedContainerID, from: source, to: target, into: &current)
        merge(\.todayContainerID, from: source, to: target, into: &current)
        merge(\.profileID, from: source, to: target, into: &current)
        merge(\.sourceKey, from: source, to: target, into: &current)
        merge(\.customIcon, from: source, to: target, into: &current)
    }
}

/// One Arc switcher card corresponds to a sidebar row. Split panes form the
/// card's components rather than separate recent-tab entries.
struct TabSwitcherCandidate: Equatable, Identifiable {
    let id: UUID
    let componentIDs: [UUID]
    let focusedTabID: UUID
    let orientation: SplitOrientation
    let isHidden: Bool
}

/// Arc's close-completion path computes a target before removing the focused
/// entry from both the old ordered keys and payload dictionary.
/// Ordinary refreshes do not use this plan.
struct TabSwitcherCloseRebuild {
    enum Target: Equatable { case first, exact(Int), last }
    let target: Target
    let priorOrder: [UUID]
    let discardedPayloadID: UUID?

    init(priorOrder: [UUID], focusedItemID: UUID?) {
        let index = focusedItemID.flatMap { priorOrder.firstIndex(of: $0) } ?? 0
        target = index == 0 ? .first : (index == priorOrder.count - 1 ? .last : .exact(index))
        self.priorOrder = priorOrder.filter { $0 != focusedItemID }
        discardedPayloadID = focusedItemID
    }

    func focusedID(in candidates: [TabSwitcherCandidate]) -> UUID? {
        switch target {
        case .first: return candidates.first?.id
        case .last: return candidates.last?.id
        case .exact(let index): return candidates.indices.contains(index) ? candidates[index].id : nil
        }
    }
}

/// Window-local recent selection. Arc publishes nonnil previous row IDs,
/// removes duplicate publications, and expires the latest publication after
/// 300 seconds. Nil does not reset that publisher's last emitted value.
struct SidebarSelectionHistory {
    private(set) var previousItemID: UUID?
    private(set) var lastEmittedItemID: UUID?
    private(set) var expirationToken: UUID?

    mutating func commit(from oldItemID: UUID?, to newItemID: UUID?) -> UUID? {
        guard newItemID != nil, newItemID != oldItemID else { return nil }
        previousItemID = oldItemID
        guard let oldItemID, oldItemID != lastEmittedItemID else { return nil }
        lastEmittedItemID = oldItemID
        let token = UUID()
        expirationToken = token
        return token
    }

    mutating func expire(token: UUID) {
        guard token == expirationToken else { return }
        previousItemID = nil
    }
}

/// Shared persisted content. Each window's facade observes the same backing
/// object while retaining its own selection, sidebar and frame preferences.
@MainActor @Observable
private final class SidebarContent {
    var spaces: [UUID: Space] = [:]
    var spaceOrder: [UUID] = []
    var profiles: [UUID: BrowserProfile] = [:]
    var items: [UUID: SidebarItem] = [:]
    @ObservationIgnored var itemWriteDepth = 0
    @ObservationIgnored var validatedItemTree = false
    /// Incremented on every items write. Keys derived, unobserved indexes.
    @ObservationIgnored var itemGeneration = 0
    /// AppleScript tab order per container (pinned/today/favorites), valid
    /// for one itemGeneration. Crack-specific scripting index.
    @ObservationIgnored var scriptTabIDs: (generation: Int, byContainer: [UUID: [UUID]]) = (-1, [:])
    var archive: [ArchivedItem] = []
    /// Crack-specific Space archive, newest first. Only this index is kept
    /// loaded; each Space's items stay in `archivedSpaceContents`.
    var archivedSpaces: [ArchivedSpace] = []
    let archivedSpacesFile: JSONStore<[ArchivedSpace]>
    let archivedSpaceContents: JSONDirectoryStore<ArchivedSpaceContent>
    var settings = AppSettings()
    var history: [UUID: [String: HistoryEntry]] = [:]
    var revision = 0
    @ObservationIgnored var tabSwitcherArchiveObservers: [UUID: (Set<UUID>) -> Void] = [:]
    @ObservationIgnored var tabSwitcherArchiveBatchDepth = 0
    @ObservationIgnored var pendingTabSwitcherArchiveIDs = Set<UUID>()
    var windowPrefs: [UUID: WindowPrefs] = [:]
    @ObservationIgnored var windowStores: [UUID: SidebarWindowReference] = [:]
    var browserWindowPreferences: BrowserWindowPreferences
    let browserWindowPreferencesFile: JSONStore<BrowserWindowPreferences>
    let persistent: Bool
    @ObservationIgnored var persistenceBatchDepth = 0
    @ObservationIgnored var persistenceBatchNeedsSave = false
    let sidebarFile: JSONStore<SidebarDocument>
    let archiveFile: JSONStore<[ArchivedItem]>
    let settingsStore: JSONStore<AppSettings>
    let historyFile: JSONStore<[UUID: [String: HistoryEntry]]>
    /// Executed Space and folder actions per Profile, keyed by the suggestion
    /// engine's usage key. Read only when the command bar ranks results, so it
    /// is not observed.
    @ObservationIgnored var typeTravelUsage: [UUID: [String: TypeTravelUsage]]
    let typeTravelUsageFile: JSONStore<[UUID: [String: TypeTravelUsage]]>
    init(persistent: Bool) {
        self.persistent = persistent
        browserWindowPreferencesFile = JSONStore("browser-window-preferences.json", persistent: persistent)
        browserWindowPreferences = browserWindowPreferencesFile.load(or: { BrowserWindowPreferences() })
        sidebarFile = JSONStore("sidebar.json", persistent: persistent)
        archiveFile = JSONStore("archive.json", persistent: persistent)
        archivedSpacesFile = JSONStore("archived-spaces.json", persistent: persistent)
        archivedSpaceContents = JSONDirectoryStore("archived-spaces", persistent: persistent)
        settingsStore = JSONStore("settings.json", persistent: persistent)
        historyFile = JSONStore("profile-history.json", persistent: persistent)
        typeTravelUsageFile = JSONStore("command-bar-ranking.json", persistent: persistent)
        typeTravelUsage = typeTravelUsageFile.load(or: { [:] })
    }
}

@MainActor
@Observable
final class SidebarStore {
    /// The window resolves its ephemeral sidebar page before a focus action.
    /// Arc performs the equivalent operation through its window data.
    @ObservationIgnored var onWillFocusSpace: ((UUID) -> Void)?
    @ObservationIgnored var hasLivePageForCloseSelection: ((UUID) -> Bool)?
    @ObservationIgnored var onDidDeleteSpace: (() -> Void)?
    /// Crack-specific: this window archived a Space (`archiveSpace`).
    @ObservationIgnored var onDidArchiveSpace: (() -> Void)?
    @ObservationIgnored var onConfirmRedoSpaceDeletion: ((Space) -> Bool)?
    private let content: SidebarContent
    /// Private sidebar content remains ephemeral. Only Arc's application-level
    /// Links preferences use the application's shared owner.
    private let linkSettingsSource: SidebarStore?
    /// An incognito window's application store: the source of the app-level
    /// settings and the read-only history its command bar suggests from.
    @ObservationIgnored private var incognitoApplicationStore: SidebarStore?
    /// An incognito window's store: a private container holding one untitled
    /// Space with only an unpinned container, so it has no Pinned section,
    /// Favorites or Space switcher.
    @ObservationIgnored private(set) var isIncognitoWindow = false
    /// Whether an incognito window's sidebar shows its profile indicator: the
    /// application's Spaces use more than one profile.
    /// The Spaces of the application sidebar, which Air Traffic Control rules
    /// name. An incognito window reads them from its application store.
    var linkRoutingApplicationSpaceIDs: Set<UUID> {
        Set((incognitoApplicationStore ?? linkSettingsSource ?? self).spaceOrder)
    }
    var incognitoShowsProfileIndicator: Bool {
        guard let incognitoApplicationStore else { return false }
        return Set(incognitoApplicationStore.orderedSpaces.map(\.profileID)).count > 1
    }
    /// Arc resolves an undo manager for each window. Shared sidebar content must
    /// not imply a shared undo stack. Keep Foundation's grouping and retention
    /// defaults; Arc explicitly groups its inverse window actions.
    @ObservationIgnored let undoManager = UndoManager()
    @ObservationIgnored private var undoCaptureDepth = 0
    @ObservationIgnored private var undoMovedIDs = Set<UUID>()
    @ObservationIgnored private var undoSuppressionDepth = 0
    @ObservationIgnored private var undoTargets: [UUID: SidebarWindowUndoTarget] = [:]
    @ObservationIgnored private var closedItemsGroups: [SidebarClosedItemsGroup] = []
    @ObservationIgnored private var closedItemsCaptureDepth = 0
    @ObservationIgnored private var pendingClosedItemSteps: [SidebarClosedItemStep] = []
    @ObservationIgnored private var closedRowCaptureDepth = 0
    @ObservationIgnored private var closedRowArchivedIDs: [UUID] = []
    @ObservationIgnored private(set) var sidebarSelectionHistory = SidebarSelectionHistory()
    @ObservationIgnored private var sidebarSelectionTransitionDepth = 0
    /// Arc keeps this mouse-down capture separately from expiring close history.
    /// Programmatic/AX selection must not manufacture a drag-revert candidate.
    @ObservationIgnored private(set) var mousedownSelectionRevertItemID: UUID?
    /// The switcher belongs to the live window, including when that window
    /// was created from a saved session.
    var itemLastActiveDates: [UUID: Date] = [:]
    var itemCreatedDates: [UUID: Date] = [:]
    /// Arc's DeselectedItemsState belongs to this live window.
    private var tabSwitcherDeselectedItemIDs: Set<UUID> = []
    let windowID: UUID
    private let prefsStore: JSONStore<WindowPrefs>
    var prefs: WindowPrefs {
        didSet {
            prefsStore.save(prefs)
            content.windowPrefs[windowID] = prefs
            let previousDefaults = content.browserWindowPreferences
            // Standard-window lifecycle and SpaceAction.delegate both update
            // Arc's lastFocusedSpaceID. Background programmatic Space changes
            // also take this path; tab selection within a Space does not.
            if prefs.focusedSpaceID != oldValue.focusedSpaceID,
               let id = prefs.focusedSpaceID, spaces[id] != nil {
                content.browserWindowPreferences.lastFocusedSpaceID = id
            }
            if prefs.sidebarWidth != oldValue.sidebarWidth {
                content.browserWindowPreferences.sidebarWidth = prefs.sidebarWidth
            }
            if prefs.sidebarVisible != oldValue.sidebarVisible {
                content.browserWindowPreferences.sidebarVisible = prefs.sidebarVisible
            }
            if prefs.collapsedPinnedSpaces != oldValue.collapsedPinnedSpaces {
                content.browserWindowPreferences.collapsedPinnedSpaces = prefs.collapsedPinnedSpaces
            }
            if content.browserWindowPreferences != previousDefaults {
                content.browserWindowPreferencesFile.save(content.browserWindowPreferences)
            }
        }
    }
    private(set) var spaces: [UUID: Space] { get { content.spaces } set { content.spaces = newValue } _modify { yield &content.spaces } }
    private(set) var spaceOrder: [UUID] { get { content.spaceOrder } set { content.spaceOrder = newValue } _modify { yield &content.spaceOrder } }
    private(set) var profiles: [UUID: BrowserProfile] { get { content.profiles } set { content.profiles = newValue } _modify { yield &content.profiles } }
    // Preserve in-place mutation through the facade. get/set alone copies the
    // whole dictionary for each inserted item while loading a large document.
    private(set) var items: [UUID: SidebarItem] {
        get { content.items }
        set {
            content.validatedItemTree = false
            content.itemGeneration &+= 1
            content.itemWriteDepth += 1
            defer { content.itemWriteDepth -= 1 }
            content.items = newValue
        }
        _modify {
            content.validatedItemTree = false
            content.itemGeneration &+= 1
            content.itemWriteDepth += 1
            defer { content.itemWriteDepth -= 1 }
            yield &content.items
        }
    }

    /// Changes on every completed or in-progress items write; nil while a
    /// write is in progress (an Observation callback inside the write sees
    /// the next generation with the previous items). Unobserved: callers that
    /// derive caches from items still read items to register their observation.
    var quiescentItemGeneration: Int? {
        content.itemWriteDepth == 0 ? content.itemGeneration : nil
    }

    /// Writes an existing item whose tree links (parent and children) stay the
    /// same: a completed tree validation still holds afterwards, so the next
    /// cold sidebar mount does not revalidate every item because a tab's
    /// title, URL, unread flag or activity date changed. Other writes go
    /// through `items` and invalidate as before.
    private func writeItemContent(_ item: SidebarItem) {
        guard let old = content.items[item.id], old.parentID == item.parentID,
              old.children == item.children else {
            items[item.id] = item
            return
        }
        let validated = content.validatedItemTree && content.itemWriteDepth == 0
        items[item.id] = item
        if validated && content.itemWriteDepth == 0 { content.validatedItemTree = true }
    }

    /// Windows share this validation across cold sidebar mounts. A synchronous
    /// Observation callback during a write must wait for the completed model.
    func hasCoherentItemTree() -> Bool {
        guard content.itemWriteDepth == 0 else { return false }
        if content.validatedItemTree { return true }
        let model = items
        var owners: [UUID: UUID] = [:]
        // O(items + child edges), only while preparing the initial
        // snapshot. A unique projected list alone would miss an item
        // detached from its old parent's children before parentID changes.
        for (id, item) in model {
            guard item.id == id, Set(item.children).count == item.children.count else { return false }
            for childID in item.children {
                guard let child = model[childID], child.parentID == id, owners[childID] == nil else { return false }
                owners[childID] = id
            }
        }
        for (id, item) in model {
            if let parentID = item.parentID {
                guard model[parentID] != nil, owners[id] == parentID else { return false }
            }
        }
        var checked = Set<UUID>()
        for id in model.keys where !checked.contains(id) {
            var path = Set<UUID>(), current: UUID? = id
            while let node = current, !checked.contains(node) {
                guard path.insert(node).inserted else { return false }
                current = model[node]?.parentID
            }
            checked.formUnion(path)
        }
        content.validatedItemTree = true
        return true
    }
    private(set) var archive: [ArchivedItem] { get { content.archive } set { content.archive = newValue } }
    var settings: AppSettings {
        get {
            if let incognitoApplicationStore {
                // Arc's preferences are application-wide; an incognito window
                // shows the same settings with its own profile's search engine.
                var value = incognitoApplicationStore.settings
                if let profile = profiles[focusedProfileID] { value.searchEngine = profile.searchEngine }
                return value
            }
            var value = content.settings
            if let linkSettingsSource { value.copyLinkNavigationPreferences(from: linkSettingsSource.settings) }
            if let profile = profiles[focusedProfileID] { value.searchEngine = profile.searchEngine }
            return value
        }
        set {
            if let incognitoApplicationStore {
                var shared = newValue
                shared.searchEngine = incognitoApplicationStore.settings.searchEngine
                if shared != incognitoApplicationStore.settings { incognitoApplicationStore.settings = shared }
                return
            }
            content.settings = newValue
            if let linkSettingsSource {
                var shared = linkSettingsSource.settings
                shared.copyLinkNavigationPreferences(from: newValue)
                if shared != linkSettingsSource.settings { linkSettingsSource.settings = shared }
            }
            profiles[focusedProfileID]?.searchEngine = newValue.searchEngine
            content.settingsStore.save(newValue)
            save()
        }
    }
    /// An incognito window writes no history, but its command bar still
    /// suggests pages from the regular history of its profile.
    private(set) var history: [String: HistoryEntry] {
        get { (incognitoApplicationStore?.content ?? content).history[focusedProfileID] ?? [:] }
        set { content.history[focusedProfileID] = newValue }
    }
    private(set) var revision: Int { get { content.revision } set { content.revision = newValue } }
    private var sidebarFile: JSONStore<SidebarDocument> { content.sidebarFile }
    private var archiveFile: JSONStore<[ArchivedItem]> { content.archiveFile }
    private var settingsStore: JSONStore<AppSettings> { content.settingsStore }

    var isEphemeral: Bool { !content.persistent }
    private(set) var sidebarScrollToItemRequest: SidebarScrollToItemRequest?
    private(set) var sidebarItemAttentionRequest: SidebarItemAttentionRequest?

    func isFavoritesGuideDismissed(for profileID: UUID) -> Bool {
        content.settings.favoritesGuideDismissedProfileIDs.contains(profileID)
    }

    func dismissFavoritesGuide(for profileID: UUID) {
        guard let profile = profiles[profileID], children(of: profile.favoritesContainerID).isEmpty,
              content.settings.favoritesGuideDismissedProfileIDs.insert(profileID).inserted else { return }
        settingsStore.save(content.settings)
    }

    init(ephemeral: Bool = false, linkSettingsSource: SidebarStore? = nil) {
        self.linkSettingsSource = linkSettingsSource
        content = SidebarContent(persistent: !ephemeral)
        windowID = BrowserProfile.defaultID
        prefsStore = JSONStore<WindowPrefs>("windows.json", persistent: !ephemeral)
        prefs = prefsStore.load(or: { WindowPrefs() })
        let doc = sidebarFile.load(or: SidebarDocument.fresh)
        for s in doc.spaces { spaces[s.id] = s }
        spaceOrder = doc.spaceOrder.filter { spaces[$0] != nil }
        for s in doc.spaces where !spaceOrder.contains(s.id) { spaceOrder.append(s.id) }
        for it in doc.items { items[it.id] = it }
        for p in doc.profiles ?? [] { profiles[p.id] = p }
        archive = archiveFile.load(or: { [] })
        content.settings = settingsStore.load(or: { AppSettings() })
        content.history = content.historyFile.load(or: {
            let legacy = JSONStore<[HistoryEntry]>("history.json", persistent: !ephemeral).load(or: { [] })
            return [BrowserProfile.defaultID: Dictionary(legacy.map { ($0.url, $0) }, uniquingKeysWith: { _, b in b })]
        })
        migrateProfiles(legacyFavoritesID: doc.favoritesContainerID)
        repair()
        content.archivedSpaces = content.archivedSpacesFile.load(or: { [] })
        reconcileArchivedSpaces()
        if prefs.focusedSpaceID.flatMap({ spaces[$0] }) == nil { prefs.focusedSpaceID = spaceOrder.first }
        content.windowPrefs[windowID] = prefs
        if doc.version < 2 || doc.profiles == nil { saveAll() }
        content.windowStores[windowID] = SidebarWindowReference(self)
    }

    init(sharing store: SidebarStore, windowID: UUID, prefs initialPrefs: WindowPrefs? = nil, restoring: Bool = false) {
        linkSettingsSource = store.linkSettingsSource
        content = store.content
        self.windowID = windowID
        prefsStore = JSONStore<WindowPrefs>("windows-\(windowID.uuidString).json", persistent: store.content.persistent)
        // New windows must never load an old window file or clone the root
        // facade's selection. Restoring is an explicit, separate entry point.
        prefs = initialPrefs ?? (restoring
            ? prefsStore.load(or: { store.newWindowPreferences() })
            : store.newWindowPreferences())
        if prefs.focusedSpaceID.flatMap({ spaces[$0] }) == nil {
            prefs.focusedSpaceID = store.newWindowPreferences().focusedSpaceID
        }
        content.windowPrefs[windowID] = prefs
        content.windowStores[windowID] = SidebarWindowReference(self)
    }

    /// Little owns an ephemeral sidebar container, including a real Today
    /// tab identity. It never borrows a standard window's selected Space.
    /// Links preferences stay app-owned.
    convenience init(littleWindowProfile profile: BrowserProfile, linkSettingsSource: SidebarStore) {
        self.init(ephemeral: true, linkSettingsSource: linkSettingsSource)
        let id = UUID()
        let favorites = SidebarItem.container(.favorites(spaceID: profile.id))
        let pinned = SidebarItem.container(.pinned(spaceID: id))
        let today = SidebarItem.container(.today(spaceID: id))
        var localProfile = profile
        localProfile.favoritesContainerID = favorites.id
        let space = Space(id: id, title: "", emoji: "", theme: SpaceCreationDefaults.theme(),
            favoritesContainerID: favorites.id, pinnedContainerID: pinned.id,
            todayContainerID: today.id, createdAt: Date(), profileID: profile.id)
        profiles = [profile.id: localProfile]
        spaces = [id: space]
        spaceOrder = [id]
        items = Dictionary(uniqueKeysWithValues: [favorites, pinned, today].map { ($0.id, $0) })
        prefs = WindowPrefs()
        prefs.focusedSpaceID = id
    }

    /// Arc's incognito window sidebar: one Space with an empty title, no custom
    /// icon or theme, and the given profile. Arc gives that Space only an
    /// unpinned container; Crack's Space model also needs Favorites and Pinned
    /// containers, which stay empty and are never shown or offered.
    /// `theme` is the window's fixed incognito theme (SpaceTheme.incognito).
    convenience init(incognitoWindowProfile profile: BrowserProfile, applicationStore: SidebarStore, theme: SpaceTheme) {
        self.init(ephemeral: true, linkSettingsSource: applicationStore)
        isIncognitoWindow = true
        incognitoApplicationStore = applicationStore
        let id = UUID()
        let favorites = SidebarItem.container(.favorites(spaceID: profile.id))
        let pinned = SidebarItem.container(.pinned(spaceID: id))
        let today = SidebarItem.container(.today(spaceID: id))
        var localProfile = profile
        localProfile.favoritesContainerID = favorites.id
        let space = Space(id: id, title: "", emoji: "", theme: theme,
            favoritesContainerID: favorites.id, pinnedContainerID: pinned.id,
            todayContainerID: today.id, createdAt: Date(), profileID: profile.id)
        profiles = [profile.id: localProfile]
        spaces = [id: space]
        spaceOrder = [id]
        items = Dictionary(uniqueKeysWithValues: [favorites, pinned, today].map { ($0.id, $0) })
        // Sidebar width and visibility follow the same app-wide new-window
        // preferences as a standard window.
        let shared = applicationStore.newWindowPreferences()
        var initial = WindowPrefs()
        initial.sidebarWidth = shared.sidebarWidth
        initial.sidebarVisible = shared.sidebarVisible
        initial.focusedSpaceID = id
        prefs = initial
    }

    /// Arc WindowCreationOptions.Style.standard: explicit valid Space, then
    /// WindowsState.lastFocusedSpaceID, then the first available Space.
    /// Only sidebar expansion/pinned-section state comes from the source
    /// standard window. Page selection and window identity start independently.
    func newWindowPreferences(focusedSpaceID: UUID? = nil, inheriting source: SidebarStore? = nil) -> WindowPrefs {
        let shared = content.browserWindowPreferences
        var result = WindowPrefs()
        result.focusedSpaceID = [focusedSpaceID, shared.lastFocusedSpaceID]
            .compactMap { $0 }.first { spaces[$0] != nil } ?? spaceOrder.first
        result.sidebarWidth = shared.sidebarWidth
        result.sidebarVisible = shared.sidebarVisible
        if let source, source.content === content {
            result.expandedItems = source.prefs.expandedItems
            result.collapsedPinnedSpaces = source.prefs.collapsedPinnedSpaces
            result.peekedPinnedItems = source.prefs.peekedPinnedItems
        } else {
            result.collapsedPinnedSpaces = shared.collapsedPinnedSpaces
        }
        return result
    }

    /// Both window facades read and write one sidebar (Spaces, items and
    /// their IDs). Standard windows share the application's sidebar; each
    /// incognito window has its own.
    func sharesSidebarContent(with other: SidebarStore) -> Bool { content === other.content }

    /// Called when a standard window becomes key, including a CEF child window.
    func recordWindowActivation() {
        let previous = content.browserWindowPreferences
        content.browserWindowPreferences.lastFocusedSpaceID = focusedSpaceID
        content.browserWindowPreferences.collapsedPinnedSpaces = prefs.collapsedPinnedSpaces
        if content.browserWindowPreferences != previous {
            content.browserWindowPreferencesFile.save(content.browserWindowPreferences)
        }
    }

    /// Stop protecting a closed window's selected tabs from auto-archive.
    func unregisterWindow() {
        content.windowPrefs[windowID] = nil
        content.windowStores[windowID] = nil
    }

    /// Native completeCloseSidebarItems/completeDeleteSpace deliver one closed-ID
    /// set to every window facade. This in-memory observer is the Crack transport
    /// for that explicit event; revision/title/layout refreshes do not emit it.
    @discardableResult
    func observeTabSwitcherArchiveCompletions(_ observer: @escaping (Set<UUID>) -> Void) -> UUID {
        let token = UUID()
        content.tabSwitcherArchiveObservers[token] = observer
        return token
    }

    func removeTabSwitcherArchiveObserver(_ token: UUID) {
        content.tabSwitcherArchiveObservers[token] = nil
    }

    func withTabSwitcherArchiveBatch<Result>(_ body: () -> Result) -> Result {
        content.tabSwitcherArchiveBatchDepth += 1
        defer {
            content.tabSwitcherArchiveBatchDepth -= 1
            publishTabSwitcherArchiveCompletion()
        }
        return body()
    }

    private func publishTabSwitcherArchiveCompletion() {
        guard content.tabSwitcherArchiveBatchDepth == 0,
              !content.pendingTabSwitcherArchiveIDs.isEmpty else { return }
        let ids = content.pendingTabSwitcherArchiveIDs
        content.pendingTabSwitcherArchiveIDs.removeAll()
        // An observer may close its window or initiate another model operation.
        let observers = Array(content.tabSwitcherArchiveObservers.values)
        for observer in observers { observer(ids) }
    }

    /// Version 1 had one cookie jar but independent favorites lists. Keep every
    /// item ID and merge those lists into that same Default browsing identity.
    private func migrateProfiles(legacyFavoritesID: UUID?) {
        if profiles[BrowserProfile.defaultID] == nil {
            let cid = legacyFavoritesID ?? orderedSpaces.first?.favoritesContainerID ?? UUID()
            profiles[BrowserProfile.defaultID] = BrowserProfile(id: BrowserProfile.defaultID, name: "Default", favoritesContainerID: cid,
                searchEngine: content.settings.searchEngine)
        }
        for sid in spaceOrder {
            guard var space = spaces[sid] else { continue }
            if profiles[space.profileID] == nil {
                profiles[space.profileID] = BrowserProfile(id: space.profileID, name: "Recovered Profile", favoritesContainerID: space.favoritesContainerID)
            }
            let cid = profiles[space.profileID]!.favoritesContainerID
            if items[cid] == nil { items[cid] = .container(.favorites(spaceID: space.profileID), id: cid) }
            if space.favoritesContainerID != cid {
                let oldID = space.favoritesContainerID
                for child in items[oldID]?.children ?? [] {
                    items[child]?.parentID = cid
                    if items[cid]?.children.contains(child) == false { items[cid]?.children.append(child) }
                }
                items[oldID] = nil
                space.favoritesContainerID = cid
            }
            spaces[sid] = space
        }
        for profile in profiles.values {
            if items[profile.favoritesContainerID] == nil { items[profile.favoritesContainerID] = .container(.favorites(spaceID: profile.id), id: profile.favoritesContainerID) }
            items[profile.favoritesContainerID]?.data = .container(.favorites(spaceID: profile.id))
        }
    }

    /// Make sure every space has its containers and no item points at a
    /// parent that is gone.
    func repair() {
        for (id, space) in spaces {
            if items[space.favoritesContainerID] == nil {
                let c = SidebarItem.container(.favorites(spaceID: space.profileID), id: space.favoritesContainerID)
                items[c.id] = c
            }
            if items[space.pinnedContainerID] == nil {
                let c = SidebarItem.container(.pinned(spaceID: id), id: space.pinnedContainerID)
                items[c.id] = c
            }
            if items[space.todayContainerID] == nil {
                let c = SidebarItem.container(.today(spaceID: id), id: space.todayContainerID)
                items[c.id] = c
            }
            spaces[id] = space
        }
        if spaces.isEmpty {
            let doc = SidebarDocument.fresh()
            for s in doc.spaces { spaces[s.id] = s }
            spaceOrder = doc.spaceOrder
            for profile in doc.profiles ?? [] { profiles[profile.id] = profile }
            for it in doc.items { items[it.id] = it }
        }
        // Drop children references that do not resolve and orphans.
        for (id, var it) in items {
            it.children = it.children.filter { items[$0] != nil && items[$0]?.parentID == id }
            items[id] = it
        }
        for (id, it) in items where it.container == nil {
            if let p = it.parentID, let parent = items[p], parent.children.contains(id) { continue }
            // Recover folders into Pinned; Today never owns a folder row.
            if let space = spaceOrder.first.flatMap({ spaces[$0] }) {
                let parentID = it.isFolder ? space.pinnedContainerID : space.todayContainerID
                var fixed = it
                fixed.parentID = parentID
                items[id] = fixed
                items[parentID]?.children.append(id)
            }
        }
        // Enforce the same invariant at the persistence boundary. Flatten only
        // folders: a split remains a valid Today row with its pane identities.
        for space in spaces.values {
            var removed = Set<UUID>()
            func rows(_ ids: [UUID], ancestors: Set<UUID> = []) -> [UUID] {
                ids.flatMap { id -> [UUID] in
                    guard !ancestors.contains(id), let item = items[id] else { return [] }
                    guard item.isFolder else { return [id] }
                    removed.insert(id)
                    return rows(item.children, ancestors: ancestors.union([id]))
                }
            }
            let flattened = rows(items[space.todayContainerID]?.children ?? [])
            guard !removed.isEmpty else { continue }
            items[space.todayContainerID]?.children = flattened
            for id in flattened { items[id]?.parentID = space.todayContainerID }
            for id in removed { items[id] = nil; prefs.expandedItems[id] = nil }
        }
    }

    /// Defer document snapshots until a synchronous batch has finished. This
    /// belongs to shared content so nested work through another window joins
    /// the same batch. It does not change mutations, revisions or forced saves.
    @discardableResult
    func withDeferredSidebarPersistence<Result>(_ body: () throws -> Result) rethrows -> Result {
        content.persistenceBatchDepth += 1
        defer {
            content.persistenceBatchDepth -= 1
            if content.persistenceBatchDepth == 0, content.persistenceBatchNeedsSave {
                content.persistenceBatchNeedsSave = false
                save()
            }
        }
        return try body()
    }

    /// Number of sidebar snapshots prepared for saving in this process.
    /// Tests use it to check that batched mutations snapshot once.
    private(set) static var savePreparations = 0

    func save() {
        guard content.persistenceBatchDepth == 0 else {
            content.persistenceBatchNeedsSave = true
            return
        }
        Self.savePreparations += 1
        let doc = document
        sidebarFile.save(doc)
        archiveFile.save(archive)
    }

    func saveAll() {
        let doc = document
        sidebarFile.saveNow(doc)
        archiveFile.saveNow(archive)
        prefsStore.saveNow(prefs)
        content.browserWindowPreferencesFile.saveNow(content.browserWindowPreferences)
        settingsStore.saveNow(settings)
        content.historyFile.saveNow(content.history)
        content.typeTravelUsageFile.saveNow(content.typeTravelUsage)
    }

    private func touch() {
        if let request = sidebarItemAttentionRequest, spaceID(ofItem: request.itemID) != request.spaceID {
            finishSidebarItemAttention(request.itemID)
        }
        revision &+= 1
        save()
    }

    // MARK: Window action undo

    /// Crack's transport for an Arc action and its inverse payload.
    /// Snapshots are temporary inputs to a field/location diff. The registered
    /// payload contains only changed identities/fields, never a document to
    /// restore wholesale. In particular a later Chromium URL/title callback
    /// and another window's unrelated edit must survive structural Undo.
    @discardableResult
    func withUndoableAction<Result>(named name: @autoclosure () -> String, includingSelection: Bool = false, locationsOnly: Bool = false,
                                    followsMovedTab: Bool = false,
                                    _ body: () -> Result) -> Result {
        guard undoSuppressionDepth == 0, undoCaptureDepth == 0 else { return body() }
        let before = undoSnapshot(includingSelection: includingSelection)
        undoMovedIDs.removeAll()
        undoCaptureDepth += 1
        let result = body()
        undoCaptureDepth -= 1
        let movedIDs = undoMovedIDs
        undoMovedIDs.removeAll()
        registerUndoPatch(SidebarUndoPatch(before: before,
                                          after: undoSnapshot(includingSelection: includingSelection), locationsOnly: locationsOnly, movedIDs: movedIDs),
                          named: name(), followsMovedTab: followsMovedTab)
        return result
    }

    @discardableResult
    func withoutUndoRegistration<Result>(_ body: () -> Result) -> Result {
        undoSuppressionDepth += 1
        defer { undoSuppressionDepth -= 1 }
        return body()
    }

    private func undoSnapshot(includingSelection: Bool) -> SidebarUndoSnapshot {
        SidebarUndoSnapshot(items: items, spaces: spaces, spaceOrder: spaceOrder, archive: archive,
                            selection: includingSelection ? prefs.selectedTabPerSpace : nil,
                            focusedSpace: includingSelection ? prefs.focusedSpaceID : nil)
    }

    private func registerUndoPatch(_ patch: SidebarUndoPatch, named name: String, followsMovedTab: Bool) {
        guard !patch.isEmpty else { return }
        registerWindowUndo(named: name) { target in
            target.applyUndoPatch(patch, named: name, followsMovedTab: followsMovedTab)
        }
    }

    /// Like Arc's retained UndoTarget, an individual target allows invalidating
    /// a closed group without removing unrelated actions. It weakly reaches the
    /// window facade, so the facade's manager cannot retain its owning window.
    private func registerWindowUndo(named name: String, invalidationID: UUID = UUID(),
                                    _ action: @escaping (SidebarStore) -> Void) {
        let needsGroup = !undoManager.isUndoing && !undoManager.isRedoing
        if needsGroup { undoTargets = undoTargets.filter { !$0.value.isRedo } }
        let target = SidebarWindowUndoTarget(id: invalidationID, isRedo: undoManager.isUndoing)
        target.perform = { [weak self] in
            guard let self else { return }
            self.undoTargets[invalidationID] = nil
            action(self)
        }
        undoTargets[invalidationID] = target
        if needsGroup { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: target) { $0.perform() }
        undoManager.setActionName(name)
        if needsGroup { undoManager.endUndoGrouping() }
    }

    private func invalidateWindowUndo(_ id: UUID) {
        guard let target = undoTargets.removeValue(forKey: id) else { return }
        undoManager.removeAllActions(withTarget: target)
    }

    func discardWindowUndoHistory() {
        undoManager.removeAllActions()
        undoTargets.removeAll()
        closedItemsGroups.removeAll()
        pendingClosedItemSteps.removeAll()
    }

    @discardableResult
    private func applyUndoPatch(_ patch: SidebarUndoPatch, named name: String, registerReciprocal: Bool = true,
                                followsMovedTab: Bool = false) -> Bool {
        let recreating = patch.items.filter { $0.before != nil && $0.after == nil }
        let recreated = Set(recreating.map(\.id))
        let deleting = Set(patch.items.compactMap { $0.before == nil ? $0.id : nil })
        // One predicate is shared by the structural preflight and replay:
        // a container may only be deleted if its retained children really can
        // be relocated, including after another window changed their ancestry.
        let blockedMoves = Set(patch.locations.compactMap { id, destination in
            items[id] == nil || id == destination.parent || isDescendant(destination.parent, of: id)
                || (items[destination.parent] == nil && !recreated.contains(destination.parent)) ? id : nil
        })
        // Crack's current storage cannot merge a stale archived identity with a
        // tab already restored elsewhere. Reject that stale inverse instead
        // of overwriting a live page or giving it two parents. Arc skips each
        // stale insertItem action separately; rejecting the whole inconsistent
        // composite remains a conservative Crack adaptation.
        guard !recreating.contains(where: { items[$0.id] != nil }),
              !recreating.contains(where: { change in
                  guard let parent = change.before?.parentID else { return false }
                  return items[parent] == nil && !recreated.contains(parent)
              }),
              !recreating.contains(where: { change in
                  (change.before?.children ?? []).contains { items[$0] == nil && !recreated.contains($0) }
              }),
              !deleting.contains(where: { id in
                  (items[id]?.children ?? []).contains { child in
                      if deleting.contains(child) { return false }
                      if blockedMoves.contains(child) { return true }
                      guard let destination = patch.locations[child], destination.parent != id,
                            !deleting.contains(destination.parent) else { return true }
                      return items[destination.parent] == nil && !recreated.contains(destination.parent)
                  }
              }) else { return false }
        let before = undoSnapshot(includingSelection: patch.includesSelection)
        let active = followsMovedTab ? selectedTabID : nil
        withSidebarSelectionTransition {
            withoutUndoRegistration {
                let previousParents = Set(patch.locations.keys.compactMap { id in
                    blockedMoves.contains(id) ? nil : items[id]?.parentID
                })
                // Arc's inverse carries an absolute SidebarLocation. Detach the
                // actual current location, which may have changed in another
                // window since this window registered its action. Missing or
                // cyclic destinations follow Crack's ordinary move rejection guard;
                // Arc's context-dependent missing-parent fallback is unresolved.
                for id in patch.locations.keys where !blockedMoves.contains(id) { detach(id) }
                for change in patch.items {
                    switch (change.before, change.after) {
                    case (nil, _): items[change.id] = nil
                    case (let restored?, nil): items[change.id] = restored
                    case (let restored?, let previous?):
                        guard var current = items[change.id] else { continue }
                        SidebarUndoPatch.mergeItem(from: previous, to: restored, into: &current,
                                                   locationsOnly: patch.locationsOnly, restoreParent: !blockedMoves.contains(change.id))
                        items[change.id] = current
                    }
                }
                let availableItems = Set(items.keys)
                for (id, order) in patch.itemOrders {
                    guard var parent = items[id] else { continue }
                    parent.children = order.applying(to: parent.children, excluding: blockedMoves, availableIDs: availableItems)
                    items[id] = parent
                }
                for (id, destination) in patch.locations.sorted(by: {
                    $0.value.parent == $1.value.parent ? $0.value.index < $1.value.index
                        : $0.value.parent.uuidString < $1.value.parent.uuidString
                }) where !blockedMoves.contains(id) {
                    guard var item = items[id], var parent = items[destination.parent] else { continue }
                    parent.children.removeAll { $0 == id }
                    parent.children.insert(id, at: min(destination.index, parent.children.count))
                    item.parentID = destination.parent
                    items[destination.parent] = parent
                    items[id] = item
                }
                // Keep the ordinary move lifecycle when this window's inverse
                // takes an item out of a split created later by another window.
                // The reciprocal diff retains any group this cleanup dissolves.
                for parent in previousParents { collapseSplitIfNeeded(parent) }
                for change in patch.spaces {
                    switch (change.before, change.after) {
                    case (nil, _): spaces[change.id] = nil
                    case (let restored?, nil): spaces[change.id] = restored
                    case (let restored?, let previous?):
                        guard var current = spaces[change.id] else { continue }
                        SidebarUndoPatch.mergeSpace(from: previous, to: restored, into: &current)
                        spaces[change.id] = current
                    }
                }
                if let order = patch.spaceOrder { spaceOrder = order.applying(to: spaceOrder, availableIDs: Set(spaces.keys)) }
                if let order = patch.archiveOrder {
                    var entries = Dictionary(archive.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
                    for change in patch.archive { entries[change.id] = change.before }
                    archive = order.applying(to: archive.map(\.id)).compactMap { entries[$0] }
                } else if !patch.archive.isEmpty {
                    for change in patch.archive {
                        if let index = archive.firstIndex(where: { $0.id == change.id }), let value = change.before {
                            archive[index] = value
                        }
                    }
                }
                if patch.includesSelection {
                    for change in patch.selection { prefs.selectedTabPerSpace[change.id] = change.before }
                    if let focusedSpace = patch.focusedSpace { prefs.focusedSpaceID = focusedSpace.before }
                    if !patch.selection.isEmpty || patch.focusedSpace != nil {
                        // Restore live selection/reveal after the patch's model
                        // fields. Re-selecting must not overwrite a separately
                        // restored (or intentionally unchanged) saved group focus.
                        selectTab(selectedTabID, updatingSplitFocus: false)
                    }
                }
                followMovedTab(active)
                touch()
            }
        }
        // Foundation routes a registration made while undoing onto Redo (and
        // vice versa). Capture the actual inverse so later unrelated changes
        // remain intact on both directions of repeated replay.
        if registerReciprocal {
            registerUndoPatch(SidebarUndoPatch(before: before,
                                              after: undoSnapshot(includingSelection: patch.includesSelection),
                                              locationsOnly: patch.locationsOnly, movedIDs: patch.movedIDs),
                              named: name, followsMovedTab: followsMovedTab)
        }
        return true
    }

    /// A completed manual close batch produces one cache group and one native
    /// Undo registration. Arc stores this cache per window, separately from
    /// the persisted Library archive and from Foundation's undo stack.
    @discardableResult
    func withClosedItemsUndo<Result>(singleActionName: String = "Archive Tab", pluralActionName: String = "Archive Tabs",
                                     _ body: () -> Result) -> Result {
        guard undoSuppressionDepth == 0, undoCaptureDepth == 0 else { return body() }
        guard closedItemsCaptureDepth == 0 else { return body() }
        closedItemsCaptureDepth = 1
        pendingClosedItemSteps.removeAll()
        let result = body()
        closedItemsCaptureDepth = 0
        let steps = pendingClosedItemSteps
        pendingClosedItemSteps.removeAll()
        if !steps.isEmpty {
            let group = SidebarClosedItemsGroup(steps: steps, singleActionName: singleActionName, pluralActionName: pluralActionName)
            pushClosedItemsGroup(group)
            // group.id is also the invalidation identity.
            registerWindowUndo(named: group.actionName, invalidationID: group.id) { store in
                store.undoClosedItemsGroup(group.id)
            }
        }
        return result
    }

    private func pushClosedItemsGroup(_ group: SidebarClosedItemsGroup) {
        closedItemsGroups.append(group)
        // Arc keeps ten closed-item groups; this is not an UndoManager
        // levelsOfUndo limit.
        if closedItemsGroups.count > 10 { closedItemsGroups.removeFirst(closedItemsGroups.count - 10) }
    }

    /// Inside a close batch, record a whole row (a split with its panes, or a
    /// folder with everything in it) as one closed step instead of one per
    /// page, so Undo and Restore Last Closed bring the row back in one piece.
    /// Outside a batch, or nested in another row, only the body runs. A row
    /// that archived no page records nothing, except one closed `asOneItem`
    /// (a deleted folder, named and counted as a single item).
    func withClosedRowStep(rowID: UUID, redo: SidebarClosedStepRedo, asOneItem: Bool = false,
                           reopenSelectsPage: Bool = true, _ body: () -> Void) {
        guard closedItemsCaptureDepth > 0, undoSuppressionDepth == 0, closedRowCaptureDepth == 0 else { return body() }
        let before = undoSnapshot(includingSelection: false)
        let focused = selectedTabID.flatMap { selected in tabs(under: rowID).contains { $0.id == selected } ? selected : nil }
        closedRowArchivedIDs.removeAll()
        closedRowCaptureDepth = 1
        body()
        closedRowCaptureDepth = 0
        let archived = closedRowArchivedIDs
        closedRowArchivedIDs.removeAll()
        guard asOneItem || !archived.isEmpty else { return }
        var inverse = SidebarUndoPatch(before: before, after: undoSnapshot(includingSelection: false))
        guard !inverse.isEmpty else { return }
        // Library retention may evict unrelated records; the inverse only
        // owns the records this row created.
        let archivedIDs = Set(archived)
        inverse.archive = inverse.archive.filter { archivedIDs.contains($0.id) }
        pendingClosedItemSteps.append(SidebarClosedItemStep(
            inverse: inverse, itemIDToSelect: focused ?? (reopenSelectsPage ? archived.first : nil) ?? rowID,
            itemWasFocusedWhenClosed: focused != nil, rowID: rowID,
            closedCount: asOneItem ? 1 : archived.count, redo: redo))
    }

    @discardableResult
    private func restoreClosedItemStep(_ step: SidebarClosedItemStep, forceFocus: Bool) -> Bool {
        guard applyUndoPatch(step.inverse, named: "", registerReciprocal: false) else { return false }
        expandFolders(above: step.rowID)
        if (forceFocus || step.itemWasFocusedWhenClosed), items[step.itemIDToSelect]?.isTab == true {
            withoutUndoRegistration { selectTab(step.itemIDToSelect) }
        }
        return true
    }

    /// A restored closed row is shown: every folder above it opens, including
    /// one collapsed after the close.
    private func expandFolders(above id: UUID) {
        let rowID = splitContaining(id)?.id ?? id
        var parent = items[rowID]?.parentID
        var visited = Set<UUID>()
        while let value = parent, visited.insert(value).inserted, let folder = items[value], folder.isFolder {
            if prefs.expandedItems[value] != .expanded { prefs.expandedItems[value] = .expanded }
            parent = folder.parentID
        }
    }

    private func redoClosedStep(_ redo: SidebarClosedStepRedo) {
        switch redo {
        case .tab(let id): archiveTab(id, reason: .manual)
        case .sidebarItem(let id): archiveSidebarItem(id, reason: .manual)
        case .folder(let id): deleteFolder(id)
        }
    }

    private func undoClosedItemsGroup(_ id: UUID) {
        // Stale/non-head IDs are refused instead of searching the cache for a
        // matching older group.
        guard let group = closedItemsGroups.last, group.id == id else { return }
        closedItemsGroups.removeLast()
        var restoredStepIDs = Set<UUID>()
        for step in group.steps.reversed() {
            if restoreClosedItemStep(step, forceFocus: false) { restoredStepIDs.insert(step.id) }
        }
        guard !restoredStepIDs.isEmpty else { return }
        let redoSteps = group.steps.filter { restoredStepIDs.contains($0.id) }.map(\.redo)
        registerWindowUndo(named: group.actionName) { store in
            // The inverse is a fresh close request, not restoration of an old
            // document snapshot. Its newly completed group gets a fresh ID.
            store.withClosedItemsUndo(singleActionName: group.singleActionName, pluralActionName: group.pluralActionName) {
                store.withTabSwitcherArchiveBatch {
                    for redo in redoSteps { store.redoClosedStep(redo) }
                }
            }
        }
    }

    // MARK: Lookup

    var orderedSpaces: [Space] { spaceOrder.compactMap { spaces[$0] } }
    var focusedSpaceID: UUID { prefs.focusedSpaceID.flatMap { spaces[$0] == nil ? nil : $0 } ?? spaceOrder.first! }
    var focusedSpace: Space { spaces[focusedSpaceID] ?? orderedSpaces.first! }

    func item(_ id: UUID) -> SidebarItem? { items[id] }
    func space(_ id: UUID) -> Space? { spaces[id] }

    func children(of id: UUID) -> [SidebarItem] {
        (items[id]?.children ?? []).compactMap { items[$0] }
    }

    /// Depth-first list of every tab under a container or folder.
    /// A folder holds pages when any descendant (depth-first) is a page-like item
    /// — a tab, document, easel, split view… — rather than another folder or
    /// container.
    func containsPages(under id: UUID) -> Bool {
        children(of: id).contains { $0.isTab || $0.isSplit || ($0.isFolder && containsPages(under: $0.id)) }
    }

    func tabs(under id: UUID) -> [SidebarItem] {
        var out: [SidebarItem] = []
        func walk(_ id: UUID) {
            for c in children(of: id) {
                if c.isTab { out.append(c) } else if c.isFolder || c.isSplit { walk(c.id) }
            }
        }
        walk(id)
        return out
    }

    func allTabs() -> [SidebarItem] { items.values.filter { $0.isTab } }

    /// Depth-first tab IDs under a container, cached until the next items
    /// write. Same order as tabs(under:) without copying every SidebarItem;
    /// AppleScript resolves `tab i` and `count tabs` through this per event.
    func scriptTabIDs(under container: UUID) -> [UUID] {
        if content.scriptTabIDs.generation != content.itemGeneration {
            content.scriptTabIDs = (content.itemGeneration, [:])
        }
        if let cached = content.scriptTabIDs.byContainer[container] { return cached }
        var out: [UUID] = []
        let model = content.items
        func walk(_ id: UUID) {
            guard let children = model[id]?.children else { return }
            for child in children {
                guard let item = model[child] else { continue }
                if item.isTab { out.append(child) } else if item.isFolder || item.isSplit { walk(child) }
            }
        }
        walk(container)
        content.scriptTabIDs.byContainer[container] = out
        return out
    }

    // MARK: Command bar TypeTravel usage (Arc CommandBarAdditionalRankingDataStoreClient)

    /// The focused Profile's record for a usage key, if the action was executed.
    func typeTravelUsage(forKey key: String) -> TypeTravelUsage? {
        content.typeTravelUsage[focusedProfileID]?[key]
    }

    /// The focused Profile's usage records by key.
    var focusedTypeTravelUsage: [String: TypeTravelUsage] { content.typeTravelUsage[focusedProfileID] ?? [:] }

    /// Called when a command bar result that is a Space or folder action is
    /// committed. `key` is the suggestion engine's usage key.
    func recordTypeTravelExecution(key: String, profileID: UUID? = nil, at date: Date = Date()) {
        let profile = profileID ?? focusedProfileID
        var usage = content.typeTravelUsage[profile] ?? [:]
        usage[key] = (usage[key]?.pruned(now: date) ?? TypeTravelUsage()).recording(date)
        content.typeTravelUsage[profile] = usage
        content.typeTravelUsageFile.save(content.typeTravelUsage)
    }

    // MARK: Folder scripting (Crack-specific; Arc exposes no folder objects)

    /// Every folder of a Space's Pinned section in sidebar order, nested
    /// folders following their parent. Model containment, not the rows that
    /// expansion or a peek currently shows.
    func scriptFolderIDs(in spaceID: UUID) -> [UUID] {
        guard let space = spaces[spaceID] else { return [] }
        var out: [UUID] = []
        let model = content.items
        func walk(_ id: UUID) {
            guard let children = model[id]?.children else { return }
            for child in children where model[child]?.isFolder == true {
                out.append(child)
                walk(child)
            }
        }
        walk(space.pinnedContainerID)
        return out
    }

    /// Direct child folders, in sidebar order.
    func scriptChildFolderIDs(of folderID: UUID) -> [UUID] {
        guard let item = items[folderID], item.isFolder else { return [] }
        return item.children.filter { items[$0]?.isFolder == true }
    }

    /// Containing folders from the outermost down to the direct parent.
    func scriptFolderAncestorIDs(of folderID: UUID) -> [UUID] {
        var out: [UUID] = []
        var visited: Set<UUID> = [folderID]
        var current = items[folderID]?.parentID
        while let id = current, visited.insert(id).inserted, let item = items[id], item.isFolder {
            out.append(id)
            current = item.parentID
        }
        return out.reversed()
    }

    /// The Space whose Pinned section holds this folder.
    func scriptFolderSpaceID(_ folderID: UUID) -> UUID? {
        guard items[folderID]?.isFolder == true, case .pinned(let spaceID)? = rootContainer(of: folderID) else { return nil }
        return spaceID
    }

    /// Tab rows of a space's pinned and today lists in sidebar order, open
    /// folders included (what a ⇧-click range spans).
    func listedTabIDs(in spaceID: UUID) -> [UUID] {
        guard let space = spaces[spaceID] else { return [] }
        var out: [UUID] = []
        func walk(_ rows: [SidebarItem]) {
            for c in rows {
                if c.isTab { out.append(c.id) }
                else if c.isFolder { walk(listedFolderItems(c.id)) }
            }
        }
        walk(listedPinnedItems(in: space))
        walk(children(of: space.todayContainerID))
        return out
    }

    /// Command-bar empty-query navigation includes folder and split rows.
    /// Arc uses the displayed hierarchy, not tab MRU.
    func sidebarRevealNavigationIDs() -> [UUID] {
        let space = focusedSpace
        var result = children(of: space.favoritesContainerID).map(\.id)
        func walk(_ rows: [SidebarItem]) {
            for row in rows {
                result.append(row.id)
                if row.isFolder { walk(listedFolderItems(row.id)) }
            }
        }
        walk(listedPinnedItems(in: space))
        walk(children(of: space.todayContainerID))
        return result
    }

    func adjacentSidebarRevealItem(to id: UUID?, forward: Bool) -> UUID? {
        let order = sidebarRevealNavigationIDs()
        guard let id else { return forward ? order.first : order.last }
        guard let index = order.firstIndex(of: id) else { return id }
        let next = index + (forward ? 1 : -1)
        return order.indices.contains(next) ? order[next] : nil
    }

    /// The top-level pinned rows a space's list draws. Collapsed, only the
    /// pinned item holding the open tab stays.
    func listedPinnedItems(in space: Space) -> [SidebarItem] {
        guard isPinnedCollapsed(space.id) else { return children(of: space.pinnedContainerID) }
        func row(_ id: UUID) -> SidebarItem? {
            let item = splitContaining(id) ?? item(id)
            return item.flatMap { rootContainer(of: $0.id) == .pinned(spaceID: space.id) ? $0 : nil }
        }
        let selected = selectedTabID(in: space.id).flatMap(row)
        let peeked = prefs.peekedPinnedItems[space.id] ?? []
        guard !peeked.isEmpty else { return selected.map { [$0] } ?? [] }
        var seen = Set<UUID>()
        return ([selected] + peeked.map(row)).compactMap { $0 }.filter { seen.insert($0.id).inserted }
            .map { (row: $0, path: sidebarPath(of: $0.id)) }
            .sorted { $0.path.lexicographicallyPrecedes($1.path) }.map(\.row)
    }

    /// An item's position in each of its ancestors, outermost first. Comparing
    /// paths gives the order of the fully expanded sidebar.
    private func sidebarPath(of id: UUID) -> [Int] {
        var path: [Int] = [], current = id
        while path.count < 64, let parent = items[current]?.parentID,
              let index = items[parent]?.children.firstIndex(of: current) {
            path.append(index)
            current = parent
        }
        return path.reversed()
    }

    /// Favorites + pinned + today for a space, in sidebar order. This is what
    /// ⌘1…⌘9 index into (Arc: "Go to Sidebar Item N").
    func visibleTabs(in spaceID: UUID) -> [SidebarItem] {
        guard let space = spaces[spaceID] else { return [] }
        return tabs(under: space.favoritesContainerID) + tabs(under: space.pinnedContainerID) + tabs(under: space.todayContainerID)
    }

    /// Which container an item ultimately lives in.
    func rootContainer(of id: UUID) -> ContainerKind? {
        var cur = items[id]
        var hops = 0
        while let c = cur, hops < 64 {
            if let kind = c.container { return kind }
            guard let p = c.parentID else { return nil }
            cur = items[p]
            hops += 1
        }
        return nil
    }

    func spaceID(ofItem id: UUID) -> UUID? {
        guard let kind = rootContainer(of: id) else { return nil }
        if case .favorites(let pid) = kind {
            if focusedSpace.profileID == pid { return focusedSpaceID }
            return orderedSpaces.first { $0.profileID == pid }?.id
        }
        return kind.spaceID
    }

    func profileID(for itemID: UUID) -> UUID {
        guard let kind = rootContainer(of: itemID) else { return focusedProfileID }
        if case .favorites(let pid) = kind { return pid }
        return spaces[kind.spaceID]?.profileID ?? BrowserProfile.defaultID
    }

    func isPinned(_ id: UUID) -> Bool {
        switch rootContainer(of: id) {
        case .pinned, .favorites: return true
        default: return false
        }
    }

    func isFavorite(_ id: UUID) -> Bool {
        if case .favorites? = rootContainer(of: id) { return true }
        return false
    }

    func selectedTabID(in spaceID: UUID) -> UUID? {
        guard let space = spaces[spaceID], let id = prefs.selectedTabPerSpace[spaceID], items[id]?.isTab == true else { return nil }
        // Every visible row reads this. Walk only the selected tab's ancestry,
        // rather than enumerating every tab once per row (quadratic layout).
        var parent = items[id]?.parentID
        var visited = Set<UUID>()
        while let p = parent, visited.insert(p).inserted {
            if p == space.pinnedContainerID || p == space.todayContainerID || p == space.favoritesContainerID { return id }
            guard let item = items[p], item.isFolder || item.isSplit else { return nil }
            parent = item.parentID
        }
        return nil
    }
    var selectedTabID: UUID? { selectedTabID(in: focusedSpaceID) }
    var selectedTab: SidebarItem? { selectedTabID.flatMap { items[$0] } }

    // MARK: Tabs

    @discardableResult
    func createTab(url: String, title: String = "", in spaceID: UUID? = nil, pinned: Bool = false,
                   select: Bool = true, parent: UUID? = nil, index: Int? = nil,
                   referrerID: UUID? = nil) -> SidebarItem {
        let sid = spaceID ?? focusedSpaceID
        let space = spaces[sid] ?? focusedSpace
        let parentID = parent ?? (pinned ? space.pinnedContainerID : space.todayContainerID)
        let previous = selectedTabID
        var tab = SidebarItem.tab(url, title: title, parent: parentID)
        tab.data = .tab({
            var t = TabData(url: url, title: title)
            t.referrerID = referrerID
            t.activeTabBeforeCreationID = referrerID ?? previous
            return t
        }())
        tab.isUnread = !select
        items[tab.id] = tab
        var p = items[parentID]!
        // An explicit destination/offset wins. Link-created tabs use Arc's
        // contiguous source-descendant block. Ordinary new tabs start at the top.
        let linkIndex = referrerID.flatMap { source in
            parent == nil && !pinned ? linkReferrerInsertionIndex(source, in: space.todayContainerID) : nil
        }
        let at = index ?? linkIndex ?? (pinned ? p.children.count : 0)
        p.children.insert(tab.id, at: min(max(0, at), p.children.count))
        items[parentID] = p
        if let referrerID {
            prefs.referrerPool.formUnion([referrerID, tab.id])
        } else if let previous {
            prefs.referrerPool = [previous, tab.id]
        }
        recordTabSwitcherCreation(tab.id)
        if select { selectTab(tab.id) } else { touch() }
        return tab
    }

    /// Insert at the first unrelated sibling after the source's contiguous
    /// descendant block. A pinned source is absent from Today, so the scan starts
    /// at zero.
    func linkReferrerInsertionIndex(_ sourceID: UUID, in containerID: UUID) -> Int {
        guard let siblings = items[containerID]?.children else { return 0 }
        let sourceRoot = splitContaining(sourceID)?.id ?? sourceID
        guard items[sourceRoot] != nil else { return 0 }
        var index = siblings.firstIndex(of: sourceRoot) ?? 0
        while index < siblings.count {
            let candidate = siblings[index]
            // The native structural-root containment check accepts the
            // source's split row. Its separate referrer walker requires a
            // tab; a different split does not inherit its panes' links.
            guard candidate == sourceRoot || hasLinkReferrerAncestor(candidate, sourceID: sourceID) else { break }
            index += 1
        }
        return index
    }

    /// Follow saved source links, independently of structural parent links.
    /// The visited set bounds malformed imported cycles; it adds no new
    /// product behavior for Arc's acyclic creation identities.
    func hasLinkReferrerAncestor(_ id: UUID, sourceID: UUID) -> Bool {
        var candidate = id
        var visited = Set<UUID>()
        while visited.insert(candidate).inserted, let source = items[candidate]?.tab?.referrerID {
            if source == sourceID { return true }
            candidate = source
        }
        return false
    }

    /// Own Chromium history is checked by the caller before using this
    /// fallback. Arc's helper does not require a live source or pool member.
    func linkReferrerBackTarget(for childID: UUID) -> UUID? {
        guard let tab = items[childID]?.tab, !isPinned(childID) else { return nil }
        return tab.referrerID
    }

    /// The native button capability is stricter than the dispatched fallback
    /// action: the source must still exist, the child must be in Today, and the
    /// child cannot belong to a Split. Callers combine this with the browser's own
    /// canGoBack; the pool is deliberately absent from both predicates.
    func canReturnToLinkReferrer(for childID: UUID) -> Bool {
        guard let sourceID = items[childID]?.tab?.referrerID, items[sourceID] != nil,
              case .today? = rootContainer(of: childID), splitContaining(childID) == nil else { return false }
        return true
    }

    /// Terminal effect after Chromium reports no own Back entry. The CEF
    /// entry checks the native UI capability before dispatching this effect.
    /// Arc passes manual archive reason with no close-undo configuration.
    @discardableResult
    func returnToLinkReferrer(closing childID: UUID, retainingInArchive: Bool = true) -> Bool {
        guard canReturnToLinkReferrer(for: childID),
              let sourceID = linkReferrerBackTarget(for: childID) else { return false }
        return commitLinkReferrerBackClose(closing: childID, referrerID: sourceID,
                                          retainingInArchive: retainingInArchive)
    }

    /// Commit only after the engine accepted this captured close request.
    /// Native close completion removes its closed IDs before attempting the
    /// original nextItemToSelect; source liveness is an initial UI capability,
    /// not a second permission to retain an already-closed child model.
    @discardableResult
    func commitLinkReferrerBackClose(closing childID: UUID, referrerID: UUID,
                                    retainingInArchive: Bool = true) -> Bool {
        guard items[childID]?.isTab == true else { return false }
        withoutUndoRegistration {
            archiveTab(childID, reason: .manual, retainingInArchive: retainingInArchive,
                       selecting: referrerID)
        }
        return true
    }

    /// Used after all source IDs are mapped by a fresh Arc import, including
    /// forward and cross-Space references. Source and active-before stay
    /// distinct; neither is inferred from the tab's structural parent.
    func setTabCreationLineage(_ id: UUID, referrerID: UUID?, activeTabBeforeCreationID: UUID?) {
        guard var item = items[id], var tab = item.tab else { return }
        tab.referrerID = referrerID
        tab.activeTabBeforeCreationID = activeTabBeforeCreationID
        item.data = .tab(tab)
        items[id] = item
        touch()
    }

    /// Capture the old row before a structural operation changes ancestry.
    /// Split panes normalize to their group, so changing panes preserves the
    /// prior row and its existing expiration. Nested selection joins the same
    /// committed transition, including during Undo/Redo model reconciliation.
    @discardableResult
    func withSidebarSelectionTransition<Result>(_ body: () -> Result) -> Result {
        guard sidebarSelectionTransitionDepth == 0 else { return body() }
        let previousRowID = selectedTabID.map { splitContaining($0)?.id ?? $0 }
        sidebarSelectionTransitionDepth += 1
        defer {
            sidebarSelectionTransitionDepth -= 1
            let currentRowID = selectedTabID.map { splitContaining($0)?.id ?? $0 }
            if let token = sidebarSelectionHistory.commit(from: previousRowID, to: currentRowID) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
                    self?.sidebarSelectionHistory.expire(token: token)
                }
            }
        }
        return body()
    }

    func selectTab(_ id: UUID?, updatingSplitFocus: Bool = true) {
        withSidebarSelectionTransition { commitTabSelection(id, updatingSplitFocus: updatingSplitFocus) }
    }

    /// Called only by an accepted real sidebar row mouse-down, before selection.
    /// Native captures the focused leaf, and skips writing when the target is
    /// already one of the visible panes or there is no displayable old item.
    func recordSidebarMouseDownSelection(to id: UUID) {
        guard items[id]?.isTab == true,
              !visiblePaneTabIDs(in: focusedSpaceID).contains(id),
              let current = selectedTabID, items[current]?.isTab == true else { return }
        mousedownSelectionRevertItemID = current
    }

    /// Destination interactive-edit begin restores an earlier mouse-down leaf
    /// for one dragged current item. Native has no same-Space restriction here;
    /// selecting that leaf restores its group and Space through ordinary focus.
    @discardableResult
    func prepareSidebarContentDrag(draggedItemIDs: [UUID]) -> Bool {
        guard draggedItemIDs.count == 1, let source = draggedItemIDs.first, selectedTabID == source,
              let previous = mousedownSelectionRevertItemID, previous != source else { return false }
        let before = selectedTabID
        if items[previous]?.isTab == true { selectTab(previous) }
        mousedownSelectionRevertItemID = nil
        return selectedTabID != before
    }

    /// Selecting outside the pool clears it; selecting an existing
    /// pinned/Favorite member reduces it to that selected ID.
    private func referrerPool(afterSelecting id: UUID) -> Set<UUID> {
        guard prefs.referrerPool.contains(id) else { return [] }
        return isPinned(id) ? [id] : prefs.referrerPool
    }

    private func commitTabSelection(_ id: UUID?, updatingSplitFocus: Bool) {
        guard let id, let it = items[id], it.isTab else {
            prefs.selectedTabPerSpace[focusedSpaceID] = nil
            touch()
            return
        }
        onWillFocusSpace?(spaceID(ofItem: id) ?? focusedSpaceID)
        // Resolving an accepted creation draft may move this very tab into
        // the newly committed Space. Use its resulting location and value.
        guard let currentItem = items[id], currentItem.isTab else { return }
        let pool = referrerPool(afterSelecting: id)
        if pool != prefs.referrerPool { prefs.referrerPool = pool }
        let sid = spaceID(ofItem: id) ?? focusedSpaceID
        if sid != focusedSpaceID { prefs.focusedSpaceID = sid }
        prefs.selectedTabPerSpace[sid] = id
        var updated = currentItem
        updated.isUnread = false
        if var t = updated.tab { t.timeLastActiveAt = Date(); updated.data = .tab(t) }
        writeItemContent(updated)
        // Ordinary pane selection also updates the saved group focus. Sidebar
        // combine binds live selection while preserving that optional field.
        if let p = currentItem.parentID, var split = items[p], var s = split.split {
            if updatingSplitFocus { s.focusTabID = id }
            s.timeLastActiveAt = Date()
            split.data = .split(s)
            writeItemContent(split)
        }
        recordTabSwitcherActivation(for: id)
        revealTabInSidebar(id)
        touch()
    }

    func updateTab(_ id: UUID, url: String? = nil, title: String? = nil,
                   canGoBack: Bool = false, isLoading: Bool = false, navigationSucceeded: Bool? = true) {
        guard var it = items[id], var t = it.tab else { return }
        if let url, !url.isEmpty, url != "about:blank" {
            let oldHostKey = FaviconCache.key(for: t.url)
            t.url = url
            if !isPinned(id) { t.savedURL = url }
            if let key = FaviconCache.key(for: url), key != oldHostKey { t.faviconKey = key }
        }
        if let title {
            t.savedTitle = title
            if !isPinned(id) {
                t.pinnedTitle = title.isEmpty ? nil : title
            } else if t.canUpdateSavedTitle(to: title, canGoBack: canGoBack,
                                           isLoading: isLoading, navigationSucceeded: navigationSucceeded) {
                t.pinnedTitle = title
            }
        }
        // Page callbacks repeat unchanged titles and URLs; a write that
        // changes nothing would still notify every observer of items.
        guard it.data != .tab(t) else { return }
        it.data = .tab(t)
        writeItemContent(it)
        revision &+= 1
        sidebarFile.save(document, delay: 2)
    }

    /// Image values are immutable cache entries so navigating a live page
    /// cannot overwrite the image retained for its pinned reset target.
    func updateTabFavicon(_ id: UUID, key: String, canGoBack: Bool, hasSavedFavicon: Bool) {
        guard var item = items[id], var tab = item.tab else { return }
        tab.faviconKey = key
        if !isPinned(id) || tab.canUpdateSavedFavicon(canGoBack: canGoBack, hasSavedFavicon: hasSavedFavicon) {
            tab.pinnedFaviconKey = key
        }
        guard item.data != .tab(tab) else { return }
        item.data = .tab(tab)
        writeItemContent(item)
        revision &+= 1
        sidebarFile.save(document, delay: 2)
    }

    func markUnread(_ id: UUID, _ unread: Bool = true) {
        guard var it = items[id] else { return }
        it.isUnread = unread
        writeItemContent(it)
        revision &+= 1
    }

    func setMuted(_ id: UUID, _ muted: Bool) {
        guard var it = items[id], var t = it.tab else { return }
        t.muted = muted
        it.data = .tab(t)
        items[id] = it
        touch()
    }

    func rename(_ id: UUID, to title: String?) {
        if undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            // Undo restores the prior optional title, with no selection payload.
            return withUndoableAction(named: "Rename Item") { rename(id, to: title) }
        }
        guard var it = items[id] else { return }
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        it.title = (trimmed?.isEmpty ?? true) ? nil : trimmed
        items[id] = it
        touch()
    }

    /// Pinned tabs have a home URL. Reset returns there (Arc: resetTab).
    func sidebarCloseAction(for id: UUID) -> SidebarTabCloseAction {
        guard isPinned(id) else { return .archive }
        if let group = items[id], group.isSplit {
            // Arc's saved group has one affordance. It closes the currently
            // presented group; individual pane navigation does not choose it.
            return selectedTabID.map { group.children.contains($0) } == true
                ? .closeAndKeepPinned : .archive
        }
        let visible = selectedTabID == id || splitContaining(id).map { split in
            selectedTabID.map { split.children.contains($0) } ?? false
        } == true
        return visible || isFavorite(id) || items[id]?.tab?.hasNavigatedFromSavedURL == true
            ? .closeAndKeepPinned : .archive
    }

    /// Arc's reset menu and sidebar affordance share normalized URL equality.
    /// Favorites have the same saved-page semantics as other pinned tabs.
    func canResetPinnedTab(_ id: UUID) -> Bool {
        canResetPinnedTab(id, currentURL: items[id]?.tab?.url)
    }

    /// The native command query compares the existing WebContent URL, rather
    /// than a sidebar record's last persisted live URL. Reset and Replace use it.
    func canResetPinnedTab(_ id: UUID, currentURL: String?) -> Bool {
        guard isPinned(id), var tab = items[id]?.tab, let currentURL else { return false }
        tab.url = currentURL
        return tab.canResetToSavedURL
    }

    func resetPinnedTab(_ id: UUID) -> String? {
        guard var it = items[id], var t = it.tab, isPinned(id) else { return nil }
        t.url = t.savedURL
        t.savedTitle = t.pinnedTitle ?? URL(string: t.savedURL)?.host ?? t.savedURL
        t.faviconKey = t.pinnedFaviconKey ?? FaviconCache.key(for: t.savedURL)
        it.data = .tab(t)
        items[id] = it
        touch()
        return t.savedURL
    }

    /// Capture the existing page; a missing live favicon retains the old saved
    /// image. No navigation or selection occurs.
    @discardableResult
    func setPinnedHomeToCurrent(_ id: UUID, page: PinnedPageSnapshot?) -> Bool {
        guard let page, var it = items[id], var t = it.tab, isPinned(id) else { return false }
        t.savedURL = page.url
        t.pinnedTitle = page.title
        t.pinnedFaviconKey = page.faviconKey ?? t.pinnedFaviconKey
        // Crack mirrors live WebContent values in TabData. Reconcile that mirror
        // from this authoritative capture in the same publication as the save.
        t.url = page.url
        t.savedTitle = page.title ?? ""
        it.data = .tab(t)
        items[id] = it
        touch()
        return true
    }

    /// Arc's Edit Pinned URL saves the new home and navigates there immediately.
    @discardableResult
    func editPinnedURL(_ id: UUID, to value: String) -> Bool {
        guard var it = items[id], var t = it.tab, isPinned(id) else { return false }
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value), let scheme = url.scheme, !scheme.isEmpty,
              !value.isEmpty, !value.contains(where: { $0.isWhitespace }),
              !["http", "https"].contains(scheme.lowercased()) || url.host?.isEmpty == false else { return false }
        t.savedURL = value
        t.url = value
        t.savedTitle = url.host ?? value
        t.pinnedTitle = nil
        t.faviconKey = FaviconCache.key(for: value)
        t.pinnedFaviconKey = nil
        it.data = .tab(t)
        items[id] = it
        touch()
        return true
    }

    func duplicateTab(_ id: UUID) -> SidebarItem? {
        guard let it = items[id], let t = it.tab, let parent = it.parentID else { return nil }
        let idx = (items[parent]?.children.firstIndex(of: id) ?? 0) + 1
        return createTab(url: t.url, title: t.savedTitle, in: spaceID(ofItem: id), pinned: false,
                         select: true, parent: parent, index: idx)
    }

    /// Arc's onClickReset(shouldSeparateCurrent: true) creates a new Today
    /// item at absolute index zero, then resets the original pin. A pin
    /// already visible in the window keeps the current pane focus.
    /// The window controller transfers the existing page to the returned ID;
    /// this is deliberately not the ordinary Duplicate or Unpin operation.
    @discardableResult
    func separateCurrentPageFromPinned(_ id: UUID) -> SidebarItem? {
        guard canResetPinnedTab(id) else { return nil }
        return separateCurrentSavedPage(id)
    }

    /// Favorite Command-down calls the shared native leaf without the reset
    /// icon's navigated-away predicate. Its current document can be at home.
    @discardableResult
    func separateCurrentPageFromFavoriteSelection(_ id: UUID) -> SidebarItem? {
        guard isFavorite(id) else { return nil }
        return separateCurrentSavedPage(id)
    }

    private func separateCurrentSavedPage(_ id: UUID) -> SidebarItem? {
        guard let source = items[id], let live = source.tab, isPinned(id) else { return nil }
        let today = focusedSpace.todayContainerID
        let separated = createTab(url: live.url, title: live.savedTitle, select: false,
                                  parent: today, index: 0)
        if var newItem = items[separated.id], var newTab = newItem.tab {
            newTab.faviconKey = live.faviconKey
            newTab.pinnedFaviconKey = live.siteFaviconSnapshotKey
            newTab.activeTabBeforeCreationID = nil
            // Arc stores current media state on WindowContent. Crack's current
            // model keeps it on TabData, so transfer that live state with it.
            newTab.muted = live.muted
            newItem.isUnread = false
            newItem.data = .tab(newTab)
            items[separated.id] = newItem
        }
        let wasVisible = visiblePaneTabIDs(in: focusedSpaceID).contains(id)
        _ = resetPinnedTab(id)
        // All visible contents are tested, not only the focused pane, before
        // dispatching selection from this shared action.
        if !wasVisible { selectTab(id) }
        return items[separated.id]
    }

    /// Native split duplication creates a new group after the source, then
    /// duplicates its ordered panes. Widths and orientation start afresh;
    /// the group's custom title/icon are carried over.
    @discardableResult
    func duplicateSidebarItem(_ id: UUID) -> SidebarItem? {
        guard let source = items[id] else { return nil }
        if source.isTab { return duplicateTab(id) }
        guard source.isSplit, let parentID = source.parentID,
              let index = items[parentID]?.children.firstIndex(of: id),
              !isFavorite(id) else { return nil }
        let panes = children(of: id).filter(\.isTab)
        guard panes.count > 1 else { return nil }
        var group = SidebarItem.split(parent: parentID)
        group.title = source.title
        group.customIcon = source.customIcon
        for pane in panes {
            var copy = pane
            copy.id = UUID()
            copy.parentID = group.id
            copy.createdAt = Date()
            copy.isUnread = false
            if var data = copy.tab {
                if isPinned(pane.id), data.hasNavigatedFromSavedURL { copy.title = nil }
                data.savedURL = data.url
                data.pinnedTitle = data.savedTitle
                data.pinnedFaviconKey = data.siteFaviconSnapshotKey
                data.muted = false
                data.timeLastActiveAt = nil
                data.activeTabBeforeCreationID = selectedTabID
                copy.data = .tab(data)
            }
            group.children.append(copy.id)
            items[copy.id] = copy
            recordTabSwitcherCreation(copy.id)
        }
        items[group.id] = group
        recordTabSwitcherCreation(group.id)
        items[parentID]?.children.insert(group.id, at: index + 1)
        touch()
        return group
    }

    // MARK: Import helpers

    func setNativeLiveItemIDPresence(_ present: Bool, for id: UUID) {
        guard var item = items[id], var tab = item.tab else { return }
        tab.nativeHasLiveItemID = present
        item.data = .tab(tab)
        items[id] = item
    }

    /// Native ordinary Option-copy: a new identity at the final target,
    /// capturing the current page, with no source navigation or intermediate
    /// source-parent insertion. The caller selects the newly opened copy after
    /// construction.
    @discardableResult
    func createSidebarDragCopy(of id: UUID, to parentID: UUID, index: Int?) -> SidebarItem? {
        guard let source = items[id], var data = source.tab,
              !data.nativeHasLiveItemID, var parent = items[parentID] else { return nil }
        let at = index ?? parent.children.count
        guard (0...parent.children.count).contains(at) else { return nil }
        let navigated = isPinned(id) && data.hasNavigatedFromSavedURL
        let savedTitle = data.pinnedTitle ?? data.savedTitle
        let title = navigated && !data.savedTitle.isEmpty ? data.savedTitle : savedTitle
        var copy = source
        copy.id = UUID()
        copy.parentID = parentID
        copy.children = []
        copy.createdAt = Date()
        copy.isUnread = false
        if navigated { copy.title = nil }
        data.savedURL = data.url
        data.savedTitle = title
        data.pinnedTitle = title.isEmpty ? nil : title
        // The duplication constructor copies savedFavicon/customInfo; the new
        // WebContent subsequently owns its independent live image.
        data.faviconKey = data.pinnedFaviconKey ?? URL(string: data.url)?.host
        data.muted = false
        data.timeLastActiveAt = nil
        data.activeTabBeforeCreationID = selectedTabID
        copy.data = .tab(data)
        items[copy.id] = copy
        parent.children.insert(copy.id, at: at)
        items[parentID] = parent
        recordTabSwitcherCreation(copy.id)
        touch()
        return copy
    }

    func insertItem(_ item: SidebarItem, into parent: UUID, at index: Int?) {
        let parent = item.isFolder ? folderCreationParent(parent) : parent
        guard var p = items[parent] else { return }
        var it = item
        it.parentID = parent
        items[it.id] = it
        p.children.insert(it.id, at: min(max(0, index ?? p.children.count), p.children.count))
        items[parent] = p
    }

    /// A Little Crack closed: its page goes to the Library like a closed tab
    /// (Arc archives Little Arcs with source `littleArc`). This provenance is
    /// separate from its real local SID; restore uses the standard focused Space.
    func archiveLittleWindowPage(url: String, title: String) {
        let it = SidebarItem.tab(url, title: title, parent: nil)
        archive.insert(ArchivedItem(archivedAt: Date(), reason: .manual, sourceSpaceID: nil, item: it, fromLittleWindow: true), at: 0)
        if archive.count > 2000 { archive.removeLast(archive.count - 2000) }
        touch()
    }

    func appendArchived(_ entry: ArchivedItem) {
        archive.append(entry)
        archive.sort { $0.archivedAt > $1.archivedAt }
    }

    func touchAfterImport() { touch() }

    var document: SidebarDocument {
        SidebarDocument(version: 2, spaceOrder: spaceOrder, spaces: orderedSpaces, items: Array(items.values), profiles: orderedProfiles)
    }

    /// The recent-row membership is the union of this window's activity/creation
    /// keys. The persisted tab activity date is deliberately not an eligibility
    /// fallback.
    func tabSwitcherCandidates(maximumVisibleCount: Int = 5, includesCurrentTab: Bool = true,
                               allowClose: Bool = true, excluding: Set<UUID> = [],
                               priorOrder: [UUID]? = nil, originalCurrentRowID: UUID? = nil) -> [TabSwitcherCandidate] {
        guard maximumVisibleCount > 0 else { return [] }
        let currentRowID = priorOrder == nil
            ? selectedTabID.map { splitContaining($0)?.id ?? $0 } : originalCurrentRowID
        func eligible(_ id: UUID) -> Bool {
            guard !excluding.contains(id), !tabSwitcherDeselectedItemIDs.contains(id),
                  let item = items[id], item.isTab || item.isSplit,
                  splitContaining(id) == nil, profileID(for: id) == focusedProfileID else { return false }
            return item.isTab || item.children.contains { items[$0]?.isTab == true }
        }
        func date(_ id: UUID) -> Date {
            itemLastActiveDates[id] ?? itemCreatedDates[id] ?? items[id]?.createdAt ?? .distantPast
        }
        var ids = Set(itemLastActiveDates.keys).union(itemCreatedDates.keys)
            .filter { $0 != currentRowID && eligible($0) }
            .sorted { date($0) > date($1) }
        if includesCurrentTab, let currentRowID, eligible(currentRowID) { ids.insert(currentRowID, at: 0) }
        // Preserve the old ordered keys, append current recency, and unique by ID
        // when rebuilding after a change.
        if let priorOrder {
            var seen = Set<UUID>()
            ids = (priorOrder + ids).filter { eligible($0) && seen.insert($0).inserted }
        }
        return ids.prefix(maximumVisibleCount + (allowClose ? 1 : 0)).enumerated().compactMap { index, id in
            guard let item = items[id] else { return nil }
            let components = item.isSplit ? item.children.filter { items[$0]?.isTab == true } : [id]
            guard let first = components.first else { return nil }
            let focus = item.split?.focusTabID.flatMap { components.contains($0) ? $0 : nil } ?? first
            return TabSwitcherCandidate(id: id, componentIDs: components, focusedTabID: focus,
                                        orientation: item.split?.orientation ?? .horizontal,
                                        isHidden: allowClose && index == maximumVisibleCount)
        }
    }

    /// Compare the first candidate with the original current row: next advances
    /// once only when that row is first; previous starts at the final visible
    /// row. A reserve item never supplies that previous target.
    func tabSwitcherInitialFocus(in candidates: [TabSwitcherCandidate], forward: Bool) -> UUID? {
        guard let first = candidates.first,
              let lastVisible = candidates.lastIndex(where: { !$0.isHidden }) else { return nil }
        if !forward { return candidates[lastVisible].id }
        let currentRowID = selectedTabID.map { splitContaining($0)?.id ?? $0 }
        return candidates[first.id == currentRowID ? min(lastVisible, 1) : 0].id
    }

    /// Write the current date to the creating window's map.
    private func recordTabSwitcherCreation(_ id: UUID, at date: Date = Date()) {
        itemCreatedDates[id] = date
    }

    /// Selecting an item updates the sidebar row and its split components
    /// together after committing the window contents.
    func recordTabSwitcherActivation(for tabID: UUID, at date: Date = Date()) {
        guard items[tabID]?.isTab == true else { return }
        let row = splitContaining(tabID)
        let ids = [row?.id ?? tabID] + (row?.children ?? [])
        for id in ids where items[id] != nil { itemLastActiveDates[id] = date }
        tabSwitcherDeselectedItemIDs.subtract(ids)
    }

    /// Successful close/unload can leave pinned rows in the sidebar. Arc
    /// excludes those through DeselectedItemsState rather than deleting them.
    func recordTabSwitcherClosure(_ rowID: UUID) {
        tabSwitcherDeselectedItemIDs.insert(rowID)
        if let split = items[rowID], split.isSplit {
            tabSwitcherDeselectedItemIDs.formUnion(split.children)
        }
        touch()
    }

    // MARK: Tree moves

    /// Detach an item from its parent without deleting it.
    private func detach(_ id: UUID) {
        guard let it = items[id], let p = it.parentID, var parent = items[p] else { return }
        parent.children.removeAll { $0 == id }
        items[p] = parent
    }

    func isDescendant(_ candidate: UUID, of ancestor: UUID) -> Bool {
        var cur = items[candidate]?.parentID
        var hops = 0
        while let c = cur, hops < 64 {
            if c == ancestor { return true }
            cur = items[c]?.parentID
            hops += 1
        }
        return false
    }

    /// Move an item (tab or folder) under `newParent` at `index`. Folders may
    /// only live in pinned sections or favorites; dropping a folder into the
    /// today list unpacks it.
    func moveItem(_ id: UUID, to newParent: UUID, index: Int?) {
        if undoCaptureDepth > 0 { undoMovedIDs.insert(id) }
        if undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            // Undo captures the original sidebar locations and removed tab groups. No
            // browser state or selection is captured.
            return withUndoableAction(named: "Move Item", locationsOnly: true) {
                moveItem(id, to: newParent, index: index)
            }
        }
        guard var it = items[id], items[newParent] != nil, id != newParent, !isDescendant(newParent, of: id) else { return }
        // Only tabs live inside a split; dropping onto a split adds a pane.
        if items[newParent]?.isSplit == true {
            if it.isTab { addToSplit(newParent, tabID: id, at: index) }
            return
        }
        let fromParent = it.parentID
        let wasPinned = isPinned(id)
        let oldIndex = fromParent.flatMap { items[$0]?.children.firstIndex(of: id) }
        if it.isFolder, case .today? = rootContainerKind(newParent) {
            // Use the batch cursor so nested folders and adjacent moved rows
            // retain their full order after expansion.
            moveItems([id], to: newParent, index: index)
            return
        }
        detach(id)
        var parent = items[newParent]!
        var at = index ?? parent.children.count
        if fromParent == newParent, let old = oldIndex, old < at { at -= 1 }
        at = min(max(0, at), parent.children.count)
        parent.children.insert(id, at: at)
        items[newParent] = parent
        it.parentID = newParent
        if var t = it.tab {
            // Only a new pin captures the current page. Reordering existing
            // pins (including folder/space moves) must preserve their home.
            let kind = rootContainerKind(newParent)
            switch kind {
            case .pinned, .favorites:
                if !wasPinned {
                    t.savedURL = t.url
                    t.pinnedTitle = t.savedTitle
                    t.pinnedFaviconKey = t.siteFaviconSnapshotKey
                }
            default:
                t.savedURL = t.url
                t.pinnedTitle = t.savedTitle
                t.pinnedFaviconKey = t.siteFaviconSnapshotKey
            }
            it.data = .tab(t)
        }
        items[id] = it
        if let from = fromParent, from != newParent { collapseSplitIfNeeded(from) }
        pruneFolderPeekReferences()
        touch()
    }

    /// Moves/removals must not leave stale IDs contributing to the partial
    /// expansion count. Arc's move reducer removes them before delayed peek.
    private func pruneFolderPeekReferences() {
        var expanded = prefs.expandedItems
        for (folderID, state) in expanded {
            guard case .peeked(let ids) = state, items[folderID]?.isFolder == true else { continue }
            let valid = ids.filter { items[$0] != nil && isDescendant($0, of: folderID) }
            if valid != ids { expanded[folderID] = valid.isEmpty ? nil : .peeked(valid) }
        }
        if expanded != prefs.expandedItems { prefs.expandedItems = expanded }
    }

    /// Moves several items so they end up next to each other, in the given
    /// order, starting at `index` (appended when nil).
    func moveItems(_ ids: [UUID], to newParent: UUID, index: Int?) {
        if undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            let original = Dictionary(Set(ids).compactMap { id -> (UUID, (UUID?, Int?))? in
                guard let item = items[id] else { return nil }
                return (id, (item.parentID, item.parentID.flatMap { items[$0]?.children.firstIndex(of: id) }))
            }, uniquingKeysWith: { first, _ in first })
            var movedCount = 0
            return withUndoableAction(named: movedCount == 1 ? "Move Item" : "Move Items", locationsOnly: true) {
                moveItems(ids, to: newParent, index: index)
                movedCount = original.filter { id, old in
                    guard let item = items[id] else { return true }
                    return item.parentID != old.0 || item.parentID.flatMap { items[$0]?.children.firstIndex(of: id) } != old.1
                }.count
            }
        }
        var removedFolders = Set<UUID>()
        func rows(_ ids: [UUID], ancestors: Set<UUID> = []) -> [UUID] {
            ids.flatMap { id -> [UUID] in
                guard id != newParent, !isDescendant(newParent, of: id),
                      !ancestors.contains(id), let item = items[id] else { return [] }
                guard item.isFolder, items[newParent]?.isSplit != true,
                      case .today? = rootContainerKind(newParent) else { return [id] }
                removedFolders.insert(id)
                return rows(item.children, ancestors: ancestors.union([id]))
            }
        }
        // Resolve the complete ordered batch before changing any ancestry.
        var seen = Set<UUID>()
        let movedRows = rows(ids).filter { seen.insert($0).inserted }
        var at = index
        for id in movedRows {
            moveItem(id, to: newParent, index: at)
            if at != nil, let i = items[newParent]?.children.firstIndex(of: id) { at = i + 1 }
        }
        for id in removedFolders {
            undoMovedIDs.insert(id)
            detach(id)
            items[id] = nil
            prefs.expandedItems[id] = nil
        }
        if !removedFolders.isEmpty { pruneFolderPeekReferences(); touch() }
    }

    private func rootContainerKind(_ id: UUID) -> ContainerKind? { rootContainer(of: id) }

    // MARK: Split view (Arc: SidebarSplitViewData + WindowAction.SplitViewAction)

    /// One completed creation owns its group, new identities, final pane order,
    /// orientation and selection. Arc supplies the action name and existing
    /// Today inverse; fully reversible saved/empty-pane creation is a Crack
    /// extension. The retained payload is a field/location diff, not a
    /// replacement sidebar document. Nested model helpers join this action.
    @discardableResult
    func withSplitCreationUndo<Result>(_ body: () -> Result) -> Result {
        withSidebarSelectionTransition {
            withUndoableAction(named: "Move Items out of split", includingSelection: true, body)
        }
    }

    /// Arc's pinned close only considers the previous window row.
    func pinnedDeselectDestination(_ id: UUID, excluding: Set<UUID> = []) -> UUID? {
        guard let selectedTabID, let row = items[id],
              id == (splitContaining(selectedTabID)?.id ?? selectedTabID),
              let previous = previousCloseSelection(from: id, excluding: excluding.union([id])),
              !row.children.contains(previous) else { return nil }
        return selectableTab(for: previous)
    }

    /// A pinned tab or Favorite unloaded by a close is not a destination until
    /// it is selected again.
    private func previousCloseSelection(from id: UUID, excluding: Set<UUID>) -> UUID? {
        guard let candidateID = sidebarSelectionHistory.previousItemID,
              !excluding.contains(candidateID), !tabSwitcherDeselectedItemIDs.contains(candidateID),
              let currentContext = rootContainer(of: id),
              let candidateContext = rootContainer(of: candidateID) else { return nil }
        let eligible: Bool
        switch (currentContext, candidateContext) {
        case (.favorites(let currentProfile), .favorites(let candidateProfile)):
            eligible = currentProfile == candidateProfile
        case (.favorites(let profile), let spaceContext), (let spaceContext, .favorites(let profile)):
            eligible = spaces[spaceContext.spaceID]?.profileID == profile
        default:
            eligible = currentContext.spaceID == candidateContext.spaceID
        }
        return eligible ? candidateID : nil
    }

    private func selectableTab(for rowID: UUID) -> UUID? {
        guard let candidate = items[rowID] else { return nil }
        if candidate.isTab { return rowID }
        guard candidate.isSplit else { return nil }
        let panes = candidate.children.filter { items[$0]?.isTab == true }
        return candidate.split?.focusTabID.flatMap { panes.contains($0) ? $0 : nil } ?? panes.first
    }

    /// The split item a tab is a pane of, if any.
    func splitContaining(_ tabID: UUID) -> SidebarItem? {
        guard let p = items[tabID]?.parentID, let parent = items[p], parent.isSplit else { return nil }
        return parent
    }

    /// The panes shown when `tabID` is selected: its split's children in pane
    /// order, or just the tab itself.
    func paneTabIDs(for tabID: UUID) -> [UUID] {
        if let split = splitContaining(tabID) { return split.children.filter { items[$0]?.isTab == true } }
        return [tabID]
    }

    /// Panes shown in a space right now (the selected tab's split).
    func visiblePaneTabIDs(in spaceID: UUID) -> [UUID] {
        guard let sel = selectedTabID(in: spaceID) else { return [] }
        return paneTabIDs(for: sel)
    }

    /// Put tabs into a new split, panes in the given order, at the place of
    /// `anchorID` (default: the first tab) in the sidebar. Arc sidebar-combine
    /// moves original saved items; other entry points keep their copy policy.
    /// A requested focus belongs to this same operation and undo capture.
    @discardableResult
    func createSplit(with tabIDs: [UUID], at anchorID: UUID? = nil,
                     moveFromOriginalLocation: Bool = false, focusing focusedTabID: UUID? = nil) -> SidebarItem? {
        if undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            let existingIDs = Set(tabIDs).filter { items[$0]?.isTab == true }
            if existingIDs.count > 1 {
                return withSplitCreationUndo {
                    createSplit(with: tabIDs, at: anchorID, moveFromOriginalLocation: moveFromOriginalLocation, focusing: focusedTabID)
                }
            }
        }
        var seen = Set<UUID>()
        let tabs = tabIDs.filter { seen.insert($0).inserted }.compactMap { items[$0] }.filter { $0.isTab }
        guard let first = anchorID.flatMap({ a in tabs.first { $0.id == a } }) ?? tabs.first else { return nil }
        if let existing = splitContaining(first.id) {
            for t in tabs where t.id != first.id {
                addToSplit(existing.id, tabID: t.id, at: nil, moveFromOriginalLocation: moveFromOriginalLocation)
            }
            if let focusedTabID, let updated = items[existing.id], let paneID = paneID(for: focusedTabID, in: updated) {
                selectTab(paneID)
            }
            return items[existing.id]
        }
        // Arc's sidebar combine moves the source from its original location.
        // Content-region and link/menu entry points retain their separate
        // saved-source copy policy unless they explicitly request a move.
        var parentID = first.parentID ?? focusedSpace.todayContainerID
        var at = items[parentID]?.children.firstIndex(of: first.id) ?? 0
        if !moveFromOriginalLocation && isPinned(first.id) {
            parentID = (spaceID(ofItem: first.id).flatMap { spaces[$0] } ?? focusedSpace).todayContainerID
            at = 0
        }
        var split = SidebarItem.split(parent: parentID)
        var s = SplitData()
        s.timeLastActiveAt = Date()
        split.data = .split(s)
        items[split.id] = split
        recordTabSwitcherCreation(split.id)
        var p = items[parentID]!
        p.children.insert(split.id, at: min(at, p.children.count))
        items[parentID] = p
        var paneIDs: [UUID] = []
        var oldParents = Set<UUID>()
        var anchorPane: UUID?
        for t in tabs {
            let paneID: UUID
            if !moveFromOriginalLocation && isPinned(t.id), let data = t.tab {
                // Page-region selection preserves a new saved record at the
                // pin's slot and moves the original live identity into Today.
                paneID = makeUnpinnedSplitTab(t, data: data, parent: split.id)
            } else {
                if let oldParent = t.parentID { oldParents.insert(oldParent) }
                detach(t.id)
                var moved = items[t.id]!
                moved.parentID = split.id
                items[t.id] = moved
                paneID = t.id
            }
            items[split.id]!.children.append(paneID)
            paneIDs.append(paneID)
            if t.id == first.id { anchorPane = paneID }
        }
        if var sp = items[split.id], var sd = sp.split {
            sd.focusTabID = anchorPane ?? paneIDs.first
            sp.data = .split(sd)
            items[split.id] = sp
        }
        for oldParent in oldParents where oldParent != split.id { collapseSplitIfNeeded(oldParent) }
        if let focusedTabID, let updated = items[split.id], let paneID = paneID(for: focusedTabID, in: updated) {
            selectTab(paneID)
        } else {
            touch()
        }
        return items[split.id]
    }

    /// Duplicate the saved record in place. The live sidebar identity itself
    /// becomes the pane.
    private func makeUnpinnedSplitTab(_ source: SidebarItem, data: TabData, parent: UUID) -> UUID {
        if let oldParentID = source.parentID, var oldParent = items[oldParentID],
           let slot = oldParent.children.firstIndex(of: source.id) {
            let navigated = canResetPinnedTab(source.id)
            let homeTitle = data.pinnedTitle ?? ""
            // Arc prefers live WebContent.title for a resettable source, then
            // falls back to its saved title. Crack mirrors the live title here.
            let title = navigated && !data.savedTitle.isEmpty ? data.savedTitle : homeTitle
            var replacement = SidebarItem.tab(data.savedURL, title: title, parent: oldParentID)
            replacement.title = navigated ? nil : source.title
            replacement.customIcon = source.customIcon
            if var saved = replacement.tab {
                saved.faviconKey = data.pinnedFaviconKey ?? URL(string: data.savedURL)?.host
                saved.pinnedFaviconKey = data.pinnedFaviconKey
                saved.customIconKey = data.customIconKey
                saved.tileColor = data.tileColor
                saved.nativeHasLiveItemID = data.nativeHasLiveItemID
                saved.activeTabBeforeCreationID = selectedTabID
                replacement.data = .tab(saved)
            }
            items[replacement.id] = replacement
            oldParent.children[slot] = replacement.id
            items[oldParentID] = oldParent
            recordTabSwitcherCreation(replacement.id)
        } else {
            detach(source.id)
        }
        var live = items[source.id] ?? source
        live.parentID = parent
        items[source.id] = live
        return source.id
    }

    /// Resolve the original live identity, with legacy copy ancestry as fallback.
    func paneID(for tabID: UUID, in split: SidebarItem) -> UUID? {
        if split.children.contains(tabID) { return tabID }
        return split.children.first { items[$0]?.tab?.activeTabBeforeCreationID == tabID }
    }

    /// Arc's "Add Split View": an empty page becomes a new pane next to `tabID`
    /// (after it by default). Returns the new tab.
    @discardableResult
    func addEmptyPane(nextTo tabID: UUID, after: Bool = true, url: String = "", appendAtEnd: Bool = false,
                      referrerID: UUID? = nil, prepareNewTab: ((SidebarItem) -> Void)? = nil) -> SidebarItem? {
        if undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            return withSplitCreationUndo {
                addEmptyPane(nextTo: tabID, after: after, url: url, appendAtEnd: appendAtEnd,
                             referrerID: referrerID, prepareNewTab: prepareNewTab)
            }
        }
        guard let anchor = items[tabID], anchor.isTab else { return nil }
        let split: SidebarItem
        if let s = splitContaining(tabID) { split = s } else if let s = createSplit(with: [tabID]) { split = s } else { return nil }
        guard let anchorPane = paneID(for: tabID, in: items[split.id] ?? split),
              let idx = items[split.id]?.children.firstIndex(of: anchorPane) else { return nil }
        var tab = SidebarItem.tab(url, title: "", parent: split.id)
        tab.data = .tab({
            var t = TabData(url: url, title: "")
            t.referrerID = referrerID
            t.activeTabBeforeCreationID = referrerID ?? tabID
            return t
        }())
        items[tab.id] = tab
        recordTabSwitcherCreation(tab.id)
        var sp = items[split.id]!
        // Arc's link-created .splitView(.newPane(.last)) appends to an
        // existing split. The explicit Add Split command retains its own
        // after-source insertion semantics.
        sp.children.insert(tab.id, at: appendAtEnd ? sp.children.count : (after ? idx + 1 : idx))
        items[split.id] = sp
        if let referrerID { prefs.referrerPool.formUnion([referrerID, tab.id]) }
        // CEF can bind an already-created source-context page only after its
        // SID exists and before selection makes the UI instantiate a browser.
        prepareNewTab?(tab)
        selectTab(tab.id)
        return tab
    }

    /// The most panes a split can hold.
    static let maximumSplitPanes = 4

    /// Sidebar combine on an existing group uses the same native 103/104
    /// move-original path as combining two standalone rows. Bind Crack's live
    /// selection to the resulting pane after membership changes, in one undo.
    @discardableResult
    func addSidebarTabToSplit(_ splitID: UUID, tabID: UUID, leading: Bool) -> Bool {
        guard let split = items[splitID], split.isSplit,
              items[tabID]?.isTab == true,
              !split.children.contains(tabID), split.children.count < Self.maximumSplitPanes else { return false }
        return withSplitCreationUndo {
            addToSplit(splitID, tabID: tabID, at: leading ? 0 : split.children.count,
                       moveFromOriginalLocation: true)
            guard items[splitID]?.children.contains(tabID) == true else { return false }
            // Native sidebar combine selects the incoming live pane while
            // retaining the group's optional saved focusItemID. Crack stores
            // live selection separately in this window's preferences.
            selectTab(tabID, updatingSplitFocus: false)
            return true
        }
    }

    /// Add an existing tab as a pane of a split (Arc: onDropSidebarItem). A
    /// saved source leaves a replacement record unless its caller moves it outright.
    func addToSplit(_ splitID: UUID, tabID: UUID, at index: Int?, moveFromOriginalLocation: Bool = false) {
        if undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            return withSplitCreationUndo {
                addToSplit(splitID, tabID: tabID, at: index, moveFromOriginalLocation: moveFromOriginalLocation)
            }
        }
        guard var split = items[splitID], split.isSplit, var tab = items[tabID], tab.isTab, tab.parentID != splitID else {
            if let i = index, let sp = items[splitID], sp.children.firstIndex(of: tabID) != nil { moveWithinSplit(splitID, tabID: tabID, to: i) }
            return
        }
        let from = tab.parentID
        var paneID = tabID
        if !moveFromOriginalLocation && isPinned(tabID), let data = tab.tab {
            paneID = makeUnpinnedSplitTab(tab, data: data, parent: splitID)
        } else {
            detach(tabID)
            tab.parentID = splitID
            items[tabID] = tab
        }
        split = items[splitID]!
        let at = min(max(0, index ?? split.children.count), split.children.count)
        split.children.insert(paneID, at: at)
        items[splitID] = split
        if paneID == tabID, let from, from != splitID { collapseSplitIfNeeded(from) }
        touch()
    }

    func moveWithinSplit(_ splitID: UUID, tabID: UUID, to index: Int) {
        if undoCaptureDepth > 0 { undoMovedIDs.insert(tabID) }
        guard var split = items[splitID], let old = split.children.firstIndex(of: tabID) else { return }
        split.children.remove(at: old)
        var at = index
        if old < at { at -= 1 }
        split.children.insert(tabID, at: min(max(0, at), split.children.count))
        items[splitID] = split
        touch()
    }

    /// Take a pane out of its split: it goes right after the split in the
    /// sidebar (Arc: "Separate Tab from Split"). A split with one pane left
    /// dissolves.
    func separateFromSplit(_ tabID: UUID) {
        guard let split = splitContaining(tabID), let gp = split.parentID, var grand = items[gp],
              let splitIndex = grand.children.firstIndex(of: split.id), var tab = items[tabID] else { return }
        detach(tabID)
        tab.parentID = gp
        items[tabID] = tab
        grand = items[gp]!
        grand.children.insert(tabID, at: min(splitIndex + 1, grand.children.count))
        items[gp] = grand
        collapseSplitIfNeeded(split.id)
        touch()
    }

    func separateAll(_ splitID: UUID) {
        guard let split = items[splitID], split.isSplit else { return }
        for id in split.children.reversed() { separateFromSplit(id) }
    }

    func setSplitWidthFactors(_ splitID: UUID, _ factors: [UUID: Double]) {
        guard var split = items[splitID], var s = split.split else { return }
        s.widthFactors = factors
        split.data = .split(s)
        items[splitID] = split
        touch()
    }

    func flipSplitOrientation(_ splitID: UUID) {
        guard var split = items[splitID], var s = split.split else { return }
        s.orientation = s.orientation == .horizontal ? .vertical : .horizontal
        split.data = .split(s)
        items[splitID] = split
        touch()
    }

    /// Zero or one pane left: the split goes away and the pane takes its slot.
    private func collapseSplitIfNeeded(_ splitID: UUID) {
        guard let split = items[splitID], split.isSplit, split.children.count <= 1 else { return }
        let sid = spaceID(ofItem: splitID)
        if let gp = split.parentID, var grand = items[gp] {
            let at = grand.children.firstIndex(of: splitID) ?? grand.children.count
            grand.children.removeAll { $0 == splitID }
            for c in split.children {
                if var child = items[c] {
                    child.parentID = gp
                    items[c] = child
                    grand.children.insert(c, at: min(at, grand.children.count))
                }
            }
            items[gp] = grand
        }
        items[splitID] = nil
        if let sid, let sel = prefs.selectedTabPerSpace[sid], items[sel] == nil {
            prefs.selectedTabPerSpace[sid] = split.children.first
        }
    }

    func pinTab(_ id: UUID) {
        guard let sid = spaceID(ofItem: id), let space = spaces[sid] else { return }
        moveSidebarPins([id], to: space.pinnedContainerID, index: nil, followActive: true)
    }

    func unpinTab(_ id: UUID) {
        guard let sid = spaceID(ofItem: id), let space = spaces[sid] else { return }
        moveSidebarPins([id], to: space.todayContainerID, index: 0, followActive: true)
    }

    func togglePinned(_ id: UUID) {
        if isPinned(id) { unpinTab(id) } else { pinTab(id) }
    }

    /// The selected Space supplies its profile's shared Favorites container.
    func addToFavorites(_ id: UUID, in spaceID: UUID? = nil) {
        guard let space = spaces[spaceID ?? self.spaceID(ofItem: id) ?? focusedSpaceID] else { return }
        // A new favorite takes the tile color when every existing one shares it.
        let colors = Set(tabs(under: space.favoritesContainerID).map { $0.tab?.tileColor })
        moveItem(id, to: space.favoritesContainerID, index: nil)
        if colors.count == 1, let color = colors.first!, items[id]?.tab?.tileColor == nil { setTileColor(color, for: [id]) }
    }

    func setTileColor(_ hex: String?, for ids: [UUID]) {
        for id in ids {
            guard var it = items[id], var t = it.tab else { continue }
            t.tileColor = hex
            it.data = .tab(t)
            items[id] = it
        }
        touch()
    }

    func setCustomIcon(_ key: String?, for id: UUID) {
        guard var it = items[id], var t = it.tab else { return }
        // Arc has one custom icon value. A picked image replaces an imported
        // glyph; Use Site Icon clears either representation.
        it.customIcon = nil
        t.customIconKey = key
        it.data = .tab(t)
        items[id] = it
        touch()
    }

    func setTabCustomIcon(_ icon: SidebarCustomIcon?, for id: UUID) {
        guard var item = items[id], var tab = item.tab else { return }
        item.customIcon = icon
        tab.customIconKey = nil
        item.data = .tab(tab)
        items[id] = item
        touch()
    }

    /// Split menu icon changes belong to the group, independently of its panes.
    func setSplitCustomIcon(_ icon: SidebarCustomIcon?, for id: UUID) {
        if undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            return withUndoableAction(named: "Customize Tab") { setSplitCustomIcon(icon, for: id) }
        }
        guard var item = items[id], item.isSplit else { return }
        item.customIcon = icon
        items[id] = item
        touch()
    }

    func removeFromFavorites(_ id: UUID) {
        guard isFavorite(id) else { return }
        // Arc's Unfavorite destination is the current Space's Today at index0.
        moveItem(id, to: focusedSpace.todayContainerID, index: 0)
    }

    func moveTab(_ id: UUID, toSpace sid: UUID) {
        guard let space = spaces[sid] else { return }
        if isFavorite(id) { return moveItem(id, to: space.favoritesContainerID, index: nil) }
        let pinned = isPinned(id)
        moveItem(id, to: pinned ? space.pinnedContainerID : space.todayContainerID, index: pinned ? nil : 0)
    }

    /// A drop on a Space dock item. Arc routes it through the tablist drop with
    /// the dock item's Space. After the move it selects the drop's Space (the
    /// same call as a dock click), so the window ends on the destination with
    /// that Space's own selection; the dropped tab is not selected. Crack has
    /// only the Spaces layout.
    func dropOnSpaceDock(_ id: UUID, toSpace sid: UUID) {
        guard spaces[sid] != nil, items[id] != nil else { return }
        moveTab(id, toSpace: sid)
        focusSpace(sid)
    }

    /// Context-menu moves carry the ordered selection in one location inverse.
    @discardableResult
    func moveSidebarItems(_ ids: [UUID], fromSpace source: UUID, toSpace destination: UUID) -> Bool {
        guard source != destination, let space = spaces[destination],
              !ids.isEmpty, Set(ids).count == ids.count else { return false }
        var hasPinnedItem = false
        var allFavorites = true
        for id in ids {
            guard let item = items[id], item.isTab || item.isFolder || item.isSplit,
                  spaceID(ofItem: id) == source, let container = rootContainer(of: id) else { return false }
            switch container {
            case .pinned:
                hasPinnedItem = true
                allFavorites = false
            case .today:
                allFavorites = false
            case .favorites:
                hasPinnedItem = true
            }
        }
        // Arc resolves one section for the batch. A selection spanning Pinned
        // and Today moves intact into Pinned in its original outline order.
        let parent = allFavorites ? space.favoritesContainerID
            : hasPinnedItem ? space.pinnedContainerID : space.todayContainerID
        guard items[parent] != nil, ids.contains(where: { items[$0]?.parentID != parent }) else { return false }
        let active = selectedTabID
        withDeferredSidebarPersistence {
            withSidebarSelectionTransition {
                withUndoableAction(named: ids.count == 1 ? "Move Item" : "Move Items", locationsOnly: true, followsMovedTab: true) {
                    moveItems(ids, to: parent, index: hasPinnedItem ? nil : 0)
                    followMovedTab(active)
                }
            }
        }
        return true
    }

    /// Follow the open page when a location change takes it to another Space.
    /// Replay reads the current page rather than restoring an older selection.
    private func followMovedTab(_ id: UUID?) {
        guard let id, let destination = spaceID(ofItem: id), destination != focusedSpaceID else { return }
        selectTab(id, updatingSplitFocus: false)
    }

    // MARK: Folders

    /// Arc's folder Pin command reads the ordered native multi-selection before
    /// falling back to focused content. Crack projects its Set in row order.
    func folderCommandMoveItems(selectedIDs: Set<UUID>, fallbackItemID: UUID?) -> [UUID] {
        if selectedIDs.count > 1 {
            let rows = sidebarRevealNavigationIDs().filter { selectedIDs.contains($0) }
            guard rows.count == selectedIDs.count,
                  rows.allSatisfy({ items[$0]?.isTab == true || items[$0]?.isSplit == true }) else { return [] }
            return rows
        }
        guard let fallbackItemID, items[fallbackItemID]?.isTab == true else { return [] }
        return [fallbackItemID]
    }

    func canMoveFolderCommandItems(_ ids: [UUID], to folderID: UUID, focusedItemID: UUID?) -> Bool {
        guard !ids.isEmpty, items[folderID]?.isFolder == true,
              case .pinned? = rootContainer(of: folderID),
              focusedItemID.flatMap({ items[$0]?.parentID }) != folderID else { return false }
        return ids.contains { items[$0]?.parentID != folderID }
    }

    /// Use the same validation when accepting a result as when displaying it.
    @discardableResult
    func performFolderMoveCommand(to folderID: UUID, selectedIDs: Set<UUID>, fallbackItemID: UUID?,
                                  followActive: Bool = true) -> Bool {
        let ids = folderCommandMoveItems(selectedIDs: selectedIDs, fallbackItemID: fallbackItemID)
        guard canMoveFolderCommandItems(ids, to: folderID, focusedItemID: fallbackItemID) else { return false }
        moveSidebarPins(ids, to: folderID, index: nil, followActive: followActive)
        return true
    }

    func moveSidebarPins(_ ids: [UUID], to parent: UUID, index: Int?, followActive: Bool) {
        withSidebarSelectionTransition {
            let active = selectedTabID
            let movesActive = followActive && active.map { active in
                ids.contains { $0 == active || isDescendant(active, of: $0) }
            } == true
            moveItems(ids, to: parent, index: index)
            // Arc's move completion follows the active row only when it
            // belongs to the moved set. It peeks the moved rows before reveal.
            guard movesActive, let active, let destination = spaceID(ofItem: active) else { return }
            focusSpace(destination)
            for id in ids {
                if let tabID = selectableTab(for: id) { revealTabInSidebar(tabID, requestScroll: false) }
            }
            if selectedTabID == active { revealTabInSidebar(active) }
            else { selectTab(active) }
        }
    }

    /// Open by stable folder identity. A Space switch retains that Space's
    /// own selected content and leaves the original Space's selection intact.
    @discardableResult
    func openSidebarFolder(_ id: UUID) -> Bool {
        guard items[id]?.isFolder == true, case .pinned(let spaceID)? = rootContainer(of: id) else { return false }
        var expanded = prefs.expandedItems
        var current: UUID? = id
        while let candidate = current, let item = items[candidate], item.isFolder {
            expanded[candidate] = .expanded
            current = item.parentID
        }
        prefs.expandedItems = expanded
        prefs.collapsedPinnedSpaces.remove(spaceID)
        if focusedSpaceID != spaceID { focusSpace(spaceID) }
        sidebarScrollToItemRequest = SidebarScrollToItemRequest(itemID: id, spaceID: spaceID)
        if sidebarItemAttentionRequest?.itemID != id {
            sidebarItemAttentionRequest = SidebarItemAttentionRequest(itemID: id, spaceID: spaceID)
        }
        return true
    }

    /// Creation keeps the requested folder in its Space's Pinned section.
    /// Moving an existing folder into Today instead unpacks its rows.
    private func folderCreationParent(_ parent: UUID) -> UUID {
        if case .today(let spaceID)? = rootContainer(of: parent), let space = spaces[spaceID] {
            return space.pinnedContainerID
        }
        return parent
    }

    @discardableResult
    func createFolder(named name: String?, in parent: UUID, index: Int? = nil) -> SidebarItem {
        let parent = folderCreationParent(parent)
        var folder = SidebarItem.folder(name, parent: parent)
        folder.parentID = parent
        items[folder.id] = folder
        var p = items[parent]!
        p.children.insert(folder.id, at: min(index ?? p.children.count, p.children.count))
        items[parent] = p
        prefs.expandedItems[folder.id] = .expanded
        // A collapsed pinned list would hide the new folder (and its rename field).
        if case .pinned(let sid)? = rootContainer(of: parent) { prefs.collapsedPinnedSpaces.remove(sid) }
        touch()
        return folder
    }

    /// Drop a tab onto another: both go into a new folder at the target's
    /// place. Folders only live in pinned sections, so a Today target puts
    /// the folder at the end of its space's pinned list.
    @discardableResult
    func createFolder(combining targetID: UUID, with tabID: UUID, named name: String = "New Folder") -> SidebarItem? {
        createFolder(combining: targetID, with: [tabID], named: name)
    }

    @discardableResult
    func createFolder(combining targetID: UUID, with tabIDs: [UUID], named name: String = "New Folder") -> SidebarItem? {
        if undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            // Creating a folder from items stores their old locations. Its empty-item
            // case registers no inverse.
            return withUndoableAction(named: "New Folder…", locationsOnly: true) {
                createFolder(combining: targetID, with: tabIDs, named: name)
            }
        }
        let tabIDs = tabIDs.filter { $0 != targetID && items[$0]?.isTab == true }
        guard !tabIDs.isEmpty, items[targetID]?.isTab == true,
              let parent = items[targetID]?.parentID, let sid = spaceID(ofItem: targetID), let space = spaces[sid] else { return nil }
        let inPinned = rootContainer(of: targetID) == .pinned(spaceID: sid)
        let folder = createFolder(named: name, in: inPinned ? parent : space.pinnedContainerID,
                                  index: inPinned ? items[parent]?.children.firstIndex(of: targetID) : nil)
        moveItems([targetID] + tabIDs, to: folder.id, index: nil)
        return items[folder.id]
    }

    func setFolderIcon(_ style: FolderIconStyle?, for id: UUID) {
        guard var it = items[id], it.isFolder else { return }
        it.folderIcon = style
        items[id] = it
        touch()
    }

    func setFolderCustomIcon(_ icon: SidebarCustomIcon?, for id: UUID) {
        if undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            return withUndoableAction(named: "Customize Tab") { setFolderCustomIcon(icon, for: id) }
        }
        guard items[id]?.isFolder == true else { return }
        items[id]?.customIcon = icon
        touch()
    }

    /// Restore the prior optional name and icon as one action, without changing
    /// the page's own title/favicon.
    func resetNameAndIcon(_ id: UUID) {
        withUndoableAction(named: "Reset Name and Icon") {
            guard var item = items[id] else { return }
            item.title = nil
            item.customIcon = nil
            items[id] = item
            touch()
        }
    }

    /// Creates a folder from the given items. The context menu sends it with a
    /// nil title, the current Space and sorting; Crack passes the picks already
    /// in sidebar order. The untitled folder goes at the end of the parent, the
    /// items move into it and the action is registered as "New Folder…". It does
    /// nothing when the parent would be one of the items or inside one.
    /// `parent` overrides the location for the command path, which always
    /// uses the Pinned container.
    @discardableResult
    func createFolder(fromItems ids: [UUID], inSpace spaceID: UUID? = nil, parent explicitParent: UUID? = nil,
                      named name: String? = nil) -> SidebarItem? {
        if undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            return withUndoableAction(named: "New Folder…", locationsOnly: true) {
                createFolder(fromItems: ids, inSpace: spaceID, parent: explicitParent, named: name)
            }
        }
        var seen = Set<UUID>()
        let ids = ids.filter { items[$0] != nil && seen.insert($0).inserted }
        guard !ids.isEmpty,
              let parent = explicitParent ?? folderCreationLocation(for: ids, inSpace: spaceID ?? focusedSpaceID),
              items[parent] != nil,
              !ids.contains(where: { $0 == parent || isDescendant(parent, of: $0) }) else { return nil }
        let folder = createFolder(named: name, in: parent)
        moveItems(ids, to: folder.id, index: nil)
        return items[folder.id]
    }

    /// For the current Space, the items that sit in a Pinned section (Today and
    /// Favorites rows give no location) supply their parents. One shared parent
    /// is the folder's parent; none, or different parents, fall back to the
    /// Space's Pinned container. Another Space always uses its Pinned container.
    func folderCreationLocation(for ids: [UUID], inSpace spaceID: UUID) -> UUID? {
        guard let space = spaces[spaceID] else { return nil }
        guard spaceID == focusedSpaceID else { return space.pinnedContainerID }
        let parents = ids.compactMap { id -> UUID? in
            guard case .pinned? = rootContainer(of: id) else { return nil }
            return items[id]?.parentID
        }
        if let first = parents.first, parents.allSatisfy({ $0 == first }) { return first }
        return space.pinnedContainerID
    }

    /// Deleting a folder archives its pages and removes the folder with
    /// everything in it. The whole deletion is one closed step, Delete Folder,
    /// not one Archive Tab per page: Undo and Restore Last Closed bring the
    /// folder back at its place with its contents.
    func deleteFolder(_ id: UUID) {
        if closedItemsCaptureDepth == 0, undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            return withClosedItemsUndo(singleActionName: "Delete Folder", pluralActionName: "Delete Folders") {
                deleteFolder(id)
            }
        }
        guard items[id]?.isFolder == true else { return }
        withClosedRowStep(rowID: id, redo: .folder(id), asOneItem: true, reopenSelectsPage: false) {
            withTabSwitcherArchiveBatch {
                for t in tabs(under: id) { archiveTab(t.id, reason: .manual) }
                // Nested folders left behind (now empty) go too.
                for c in children(of: id) where c.isFolder { deleteFolder(c.id) }
                for c in children(of: id) where c.isSplit { items[c.id] = nil }
                detach(id)
                items[id] = nil
                touch()
            }
        }
    }

    /// Both partial and full expansion expose rows. `isFullyExpanded` is used
    /// where the distinction affects rendering or traversal.
    func isExpanded(_ id: UUID) -> Bool { prefs.expandedItems[id] != nil }
    func isFullyExpanded(_ id: UUID) -> Bool { prefs.expandedItems[id] == .expanded }
    func isPeeked(_ id: UUID) -> Bool {
        if case .peeked? = prefs.expandedItems[id] { return true }
        return false
    }
    func listedFolderItems(_ id: UUID) -> [SidebarItem] {
        switch prefs.expandedItems[id] {
        case .expanded: return children(of: id)
        case .peeked(let ids):
            // List direct children in their existing folder order, then append peeked
            // deep descendants in the ordered peek set's order.
            let childIDs = items[id]?.children ?? []
            let peeked = Set(ids), direct = Set(childIDs)
            let ordered = childIDs.filter { peeked.contains($0) } + ids.filter { !direct.contains($0) }
            return ordered.compactMap { items[$0] }.filter { isDescendant($0.id, of: id) }
        case nil: return []
        }
    }

    /// Selecting a hidden descendant peeks the row from its first collapsed
    /// ancestor. Already peeked siblings remain until that folder is collapsed.
    /// `besideSiblings` lists a tab of a nested folder next to its nearest
    /// peeked sibling instead of after every other peeked row, and expands the
    /// folder only when each of its own children is peeked.
    func revealTabInSidebar(_ id: UUID, requestScroll: Bool = true, besideSiblings: Bool = false) {
        guard items[id]?.isTab == true, let sid = spaceID(ofItem: id), !isFavorite(id) else { return }
        let rowID = splitContaining(id)?.id ?? id
        var ancestors: [UUID] = []
        var parent = items[rowID]?.parentID
        var visited = Set<UUID>()
        while let value = parent, visited.insert(value).inserted {
            guard let item = items[value], item.isFolder else { break }
            ancestors.append(value)
            parent = item.parentID
        }
        if let folder = ancestors.reversed().first(where: { !isFullyExpanded($0) }) {
            var revealed: [UUID]
            if case .peeked(let ids)? = prefs.expandedItems[folder] { revealed = ids } else { revealed = [] }
            if !revealed.contains(rowID) {
                var index = revealed.count
                if besideSiblings, let siblings = items[rowID]?.parentID.flatMap({ items[$0]?.children }),
                   let own = siblings.firstIndex(of: rowID) {
                    if let previous = siblings[..<own].reversed().lazy.compactMap({ revealed.firstIndex(of: $0) }).first {
                        index = previous + 1
                    } else if let next = siblings[own...].lazy.compactMap({ revealed.firstIndex(of: $0) }).first {
                        index = next
                    }
                }
                revealed.insert(rowID, at: index)
            }
            // Promote to expanded when the ordered peek count equals the child count.
            let children = items[folder]?.children ?? []
            let showsAll = besideSiblings ? Set(children).isSubset(of: revealed) : revealed.count == children.count
            prefs.expandedItems[folder] = showsAll ? .expanded : .peeked(revealed)
        }
        if requestScroll { sidebarScrollToItemRequest = SidebarScrollToItemRequest(itemID: rowID, spaceID: sid) }
    }

    /// Arc's accepted internal move emits a delayed peek of the moved IDs.
    /// Resolve their current ancestors when it executes; hovering never writes
    /// expansion state, and a subsequent move must not reveal the old folder.
    func revealDroppedSidebarItems(_ ids: [UUID]) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            for id in ids {
                guard let item = self.items[id] else { continue }
                let tabID = item.isTab ? id : (item.isSplit ? item.children.first(where: { self.items[$0]?.isTab == true }) : nil)
                guard let tabID, let sid = self.spaceID(ofItem: tabID),
                      !self.listedTabIDs(in: sid).contains(tabID) else { continue }
                self.revealTabInSidebar(tabID, requestScroll: false)
            }
        }
    }

    /// External content dropped next to a row that stays visible in a closed
    /// folder or a collapsed pinned section: show the new tabs there too. Only
    /// these tabs appear, nothing else expands, and the selection stays.
    func revealExternallyDroppedTabs(_ ids: [UUID]) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            for id in ids {
                guard self.items[id]?.isTab == true, let sid = self.spaceID(ofItem: id),
                      !self.listedTabIDs(in: sid).contains(id) else { continue }
                self.revealTabInSidebar(id, requestScroll: false, besideSiblings: true)
                if self.isPinnedCollapsed(sid), self.rootContainer(of: id) == .pinned(spaceID: sid) {
                    self.prefs.peekedPinnedItems[sid, default: []].append(id)
                }
            }
        }
    }

    func consumeSidebarScrollRequest(_ id: UUID) {
        if sidebarScrollToItemRequest?.id == id { sidebarScrollToItemRequest = nil }
    }

    func finishSidebarItemAttention(_ id: UUID, requestID: UUID? = nil) {
        guard let request = sidebarItemAttentionRequest, request.itemID == id,
              requestID == nil || requestID == request.id else { return }
        sidebarItemAttentionRequest = nil
    }

    func scrollToHighlightedSidebarItem(_ id: UUID) {
        guard items[id] != nil, let sid = spaceID(ofItem: id) else { return }
        sidebarScrollToItemRequest = SidebarScrollToItemRequest(itemID: id, spaceID: sid)
    }

    /// Explicit reveal, distinct from selection's partial peek.
    /// Expand immediately, then let the native list consume a fresh request after
    /// Arc's 0.1 second delay. This never reselects a tab or changes its recency.
    @discardableResult
    func revealCurrentSidebarItem(_ id: UUID) -> UUID? {
        guard items[id]?.isTab == true, let sid = spaceID(ofItem: id) else { return nil }
        let rowID = splitContaining(id)?.id ?? id
        focusSpace(sid)
        var parent = items[rowID]?.parentID
        var visited = Set<UUID>()
        while let value = parent, visited.insert(value).inserted, let item = items[value] {
            prefs.expandedItems[value] = .expanded
            parent = item.parentID
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.items[rowID] != nil, self.spaceID(ofItem: rowID) == sid else { return }
            self.sidebarScrollToItemRequest = SidebarScrollToItemRequest(itemID: rowID, spaceID: sid)
        }
        return rowID
    }

    func setExpanded(_ id: UUID, _ expanded: Bool) {
        guard let item = items[id] else { return }
        if expanded {
            prefs.expandedItems[id] = .expanded
        } else {
            prefs.expandedItems[id] = nil
            if item.isFolder, let selected = selectedTabID, isDescendant(selected, of: id) {
                prefs.expandedItems[id] = .peeked([splitContaining(selected)?.id ?? selected])
            }
        }
    }

    /// Collapse All Folders collects every folder in the focused Space, removes
    /// their expansion entries together, then peeks the selected row from its
    /// outermost affected ancestor. Calling setExpanded separately would
    /// incorrectly leave inner peeks too.
    var canCollapseAllFolders: Bool { collapsedFolderExpansion() != prefs.expandedItems }

    private func collapsedFolderExpansion() -> [UUID: SidebarItemExpansionState] {
        let folders = Set(items.values.lazy.filter {
            $0.isFolder && self.rootContainer(of: $0.id)?.spaceID == self.focusedSpaceID
        }.map(\.id))
        guard !folders.isEmpty else { return prefs.expandedItems }
        var expanded = prefs.expandedItems
        for id in folders { expanded[id] = nil }
        if let selected = selectedTabID {
            let rowID = splitContaining(selected)?.id ?? selected
            var ancestor = items[rowID]?.parentID
            var outermost: UUID?
            var visited = Set<UUID>()
            while let id = ancestor, visited.insert(id).inserted, let item = items[id] {
                if folders.contains(id) { outermost = id }
                ancestor = item.parentID
            }
            if let outermost { expanded[outermost] = .peeked([rowID]) }
        }
        return expanded
    }

    func collapseAllFolders() {
        let expanded = collapsedFolderExpansion()
        if expanded != prefs.expandedItems { prefs.expandedItems = expanded }
    }

    /// Arc's spacesWithCollapsedPinnedSections: clicking the space name hides its pinned tabs.
    func isPinnedCollapsed(_ spaceID: UUID) -> Bool { prefs.collapsedPinnedSpaces.contains(spaceID) }
    func togglePinnedCollapsed(_ spaceID: UUID) {
        var updated = prefs
        if updated.collapsedPinnedSpaces.remove(spaceID) == nil { updated.collapsedPinnedSpaces.insert(spaceID) }
        updated.peekedPinnedItems[spaceID] = nil
        prefs = updated
    }

    /// The pinned section's expansion: expanded 0, collapsed 1, peeked 2. Crack
    /// represents the peek as the pinned rows listedPinnedItems keeps while
    /// collapsed.
    enum PinnedSectionExpansionState { case expanded, collapsed, peeked }

    func pinnedSectionExpansionState(in space: Space) -> PinnedSectionExpansionState {
        guard isPinnedCollapsed(space.id), !children(of: space.pinnedContainerID).isEmpty else { return .expanded }
        return listedPinnedItems(in: space).isEmpty ? .collapsed : .peeked
    }

    /// Pinned-header drops are rejected while the section is collapsed or the
    /// pinned container is empty.
    func pinnedHeaderRejectsDrops(in space: Space) -> Bool {
        pinnedSectionExpansionState(in: space) == .collapsed || children(of: space.pinnedContainerID).isEmpty
    }

    // MARK: Archive

    /// A split menu archives the selected sidebar item, including every pane.
    /// Snapshot IDs before the one-pane collapse replaces the group row. A
    /// manual archive is undoable; a split (or folder) row is one closed step,
    /// so Undo and Restore Last Closed bring back the whole group.
    func archiveSidebarItem(_ id: UUID, reason: ArchiveReason) {
        if reason == .manual, closedItemsCaptureDepth == 0, undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            return withClosedItemsUndo { archiveSidebarItem(id, reason: reason) }
        }
        guard let item = items[id] else { return }
        let ids = item.isTab ? [id] : tabs(under: id).map(\.id)
        let ordered = ids.filter { $0 != selectedTabID } + ids.filter { $0 == selectedTabID }
        func archiveRow() {
            withTabSwitcherArchiveBatch {
                for tabID in ordered { archiveTab(tabID, reason: reason) }
            }
        }
        if item.isTab { archiveRow() } else { withClosedRowStep(rowID: id, redo: .sidebarItem(id), archiveRow) }
    }

    func archiveItemsBelow(_ id: UUID) {
        if closedItemsCaptureDepth == 0, undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            return withClosedItemsUndo { archiveItemsBelow(id) }
        }
        guard let item = items[id], let parentID = item.parentID,
              case .today? = rootContainer(of: id), let siblings = items[parentID]?.children,
              let index = siblings.firstIndex(of: id) else { return }
        let below = Array(siblings.dropFirst(index + 1))
        withTabSwitcherArchiveBatch {
            for row in below { archiveSidebarItem(row, reason: .manual) }
        }
    }

    /// Archive one tab into the Library. Every manual archive is undoable,
    /// pinned and Favorites tabs included: it opens a close batch whose step
    /// Undo and Restore Last Closed use to put the tab back at its original
    /// parent and index, opening the folders above it.
    func archiveTab(_ id: UUID, reason: ArchiveReason, retainingInArchive: Bool = true,
                    selecting explicitDestination: UUID? = nil, excluding closingTogether: Set<UUID> = []) {
        if reason == .manual, items[id]?.isEmptyTab == false,
           closedItemsCaptureDepth == 0, undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            return withClosedItemsUndo {
                archiveTab(id, reason: reason, retainingInArchive: retainingInArchive,
                           selecting: explicitDestination, excluding: closingTogether)
            }
        }
        guard let it = items[id], it.isTab else { return }
        // Inside a close batch every archived page records its own inverse,
        // unless a whole row is being recorded as one step.
        let closedStepBefore = closedItemsCaptureDepth > 0 && undoSuppressionDepth == 0 && closedRowCaptureDepth == 0
            && !it.isEmptyTab ? undoSnapshot(includingSelection: false) : nil
        let sid = spaceID(ofItem: id)
        let wasSelected = sid.flatMap { selectedTabID(in: $0) } == id
        let wasFocused = selectedTabID == id
        let split = splitContaining(id)
        let destination = wasFocused
            ? explicitDestination ?? (reason == .manual && split == nil ? closeSelection(after: it, excluding: closingTogether) : nil)
            : nil
        detach(id)
        items[id] = nil
        // Empty panes never had a page; nothing to keep in the Library.
        if retainingInArchive && !it.isEmptyTab {
            // Arc's Archive is keyed by SidebarItem.ID. Space Undo leaves its
            // history intact, so any later close updates the same record.
            archive.removeAll { $0.id == id }
            archive.insert(ArchivedItem(archivedAt: Date(), reason: reason, sourceSpaceID: sid, item: it), at: 0)
            if archive.count > 2000 { archive.removeLast(archive.count - 2000) }
            if closedRowCaptureDepth > 0 { closedRowArchivedIDs.append(id) }
        }
        if wasSelected, let sid {
            // Split pane teardown owns selection while other panes survive.
            prefs.selectedTabPerSpace[sid] = split.flatMap { split in
                items[split.id]?.children.first { items[$0]?.isTab == true }
            }
        }
        if let split { collapseSplitIfNeeded(split.id) }
        if let destination, let tabID = selectableTab(for: destination) { selectTab(tabID) }
        pruneFolderPeekReferences()
        touch()
        if let before = closedStepBefore {
            var inverse = SidebarUndoPatch(before: before, after: undoSnapshot(includingSelection: false))
            // Library retention may evict old unrelated records when this
            // item closes. Its inverse only owns this item's archive entry.
            inverse.archive = inverse.archive.filter { $0.id == id }
            pendingClosedItemSteps.append(SidebarClosedItemStep(
                inverse: inverse, itemIDToSelect: id, itemWasFocusedWhenClosed: wasFocused,
                rowID: id, closedCount: 1, redo: .tab(id)))
        }
        content.pendingTabSwitcherArchiveIDs.insert(id)
        publishTabSwitcherArchiveCompletion()
    }

    /// Arc's ordinary close selection. Capture the ordered rows before detaching
    /// the closing item so its immediate neighbors are known.
    private func closeSelection(after closed: SidebarItem, excluding closingTogether: Set<UUID>) -> UUID? {
        let space = focusedSpace
        let excluded = closingTogether.union([closed.id])
        let today = closeSelectionRows(in: space.todayContainerID).filter { $0 == closed.id || !excluded.contains($0) }
        let index = today.firstIndex(of: closed.id)
        let previous = index.flatMap { $0 > 0 ? today[$0 - 1] : nil }
        let next = index.flatMap { $0 + 1 < today.count ? today[$0 + 1] : nil }
        let neighbors = [previous, next].compactMap { $0 }
        if let child = neighbors.first(where: { items[$0]?.tab?.referrerID == closed.id }) { return child }
        if prefs.referrerPool.contains(closed.id), let source = closed.tab?.referrerID, let index,
           let sibling = today.dropFirst(index + 1).first(where: {
               prefs.referrerPool.contains($0) && items[$0]?.tab?.referrerID == source
           }) { return sibling }
        if let origin = closed.tab?.activeTabBeforeCreationID, !excluded.contains(origin),
           prefs.referrerPool.contains(origin), let context = rootContainer(of: origin) {
            if case .favorites = context { return origin }
            if context.spaceID == space.id { return origin }
        }
        if let prior = previousCloseSelection(from: closed.id, excluding: excluded),
           selectableTab(for: prior) != nil { return prior }
        if let neighbor = neighbors.first { return neighbor }

        let rows = today + closeSelectionRows(in: space.pinnedContainerID)
            + closeSelectionRows(in: space.favoritesContainerID)
        return rows.lazy.compactMap { id -> (UUID, Date)? in
            guard !excluded.contains(id), !self.tabSwitcherDeselectedItemIDs.contains(id),
                  let date = self.itemLastActiveDates[id],
                  self.hasLivePageForCloseSelection?(id) == true else { return nil }
            return (id, date)
        }.max { $0.1 < $1.1 }?.0
    }

    private func closeSelectionRows(in containerID: UUID) -> [UUID] {
        func rows(_ items: [SidebarItem]) -> [UUID] {
            items.flatMap { item in
                if item.isFolder { return rows(listedFolderItems(item.id)) }
                return item.isTab || item.isSplit ? [item.id] : []
            }
        }
        return rows(children(of: containerID))
    }

    /// Put an archived tab back: always at the top of the Today section of the
    /// Space it came from (the current Space when that one is gone), whatever
    /// section or folder it was closed from. Its original place is what Undo
    /// of the close restores, not this. Air Traffic Control rules do not
    /// redirect it.
    @discardableResult
    func restoreArchived(_ id: UUID, select: Bool = true) -> SidebarItem? {
        guard let idx = archive.firstIndex(where: { $0.id == id }) else { return nil }
        guard items[archive[idx].item.id] == nil else { return nil }
        let entry = archive.remove(at: idx)
        var it = entry.item
        let sid = entry.sourceSpaceID.flatMap { spaces[$0] != nil ? $0 : nil } ?? focusedSpaceID
        let parent = spaces[sid]!.todayContainerID
        it.parentID = parent
        it.children = []
        it.isUnread = false
        items[it.id] = it
        recordTabSwitcherCreation(it.id)
        var p = items[parent]!
        p.children.insert(it.id, at: 0)
        items[parent] = p
        if select { selectTab(it.id) } else { touch() }
        return it
    }

    @discardableResult
    func reopenLastArchived() -> SidebarItem? {
        // Restore ONE most recent step, unlike Cmd-Z which restores a whole
        // matching group. The old archive undo target is invalidated only after its
        // group's final step is consumed. This shortcut does not register a new
        // inverse or redo entry.
        guard var group = closedItemsGroups.popLast(), let step = group.steps.popLast() else { return nil }
        if group.steps.isEmpty { invalidateWindowUndo(group.id) } else { pushClosedItemsGroup(group) }
        guard restoreClosedItemStep(step, forceFocus: true) else { return nil }
        return items[step.itemIDToSelect]
    }

    var canRestoreLastClosedItem: Bool { !closedItemsGroups.isEmpty }

    func removeFromArchive(_ id: UUID) {
        archive.removeAll { $0.id == id }
        touch()
    }

    func clearArchive() {
        archive.removeAll()
        touch()
    }

    /// Today tabs idle longer than the threshold are archived (Arc:
    /// ArchiveState+AutoArchive, autoArchiveTimeThreshold).
    func runAutoArchive() {
        guard content.settings.autoArchiveEnabled else { return }
        let selected = Set(content.windowPrefs.values.flatMap { $0.selectedTabPerSpace.values })
        let cutoff = Date().addingTimeInterval(-content.settings.autoArchive.seconds)
        withTabSwitcherArchiveBatch {
            for space in orderedSpaces {
                for t in tabs(under: space.todayContainerID) where !selected.contains(t.id) {
                    let last = t.tab?.timeLastActiveAt ?? t.createdAt
                    if last < cutoff { archiveTab(t.id, reason: .auto) }
                }
            }
        }
    }

    // MARK: Profiles

    var focusedProfileID: UUID { spaces[focusedSpaceID]?.profileID ?? BrowserProfile.defaultID }
    var focusedProfile: BrowserProfile { profiles[focusedProfileID]! }
    var orderedProfiles: [BrowserProfile] {
        profiles.values.sorted {
            if $0.id == $1.id { return false }
            if $0.id == BrowserProfile.defaultID { return true }
            if $1.id == BrowserProfile.defaultID { return false }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
    func profile(_ id: UUID) -> BrowserProfile? { profiles[id] }

    @discardableResult
    func createProfile(name: String, sourceKey: String? = nil) -> BrowserProfile {
        let id = UUID(), favoritesID = UUID()
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = BrowserProfile(id: id, name: name.isEmpty ? "New Profile" : name, favoritesContainerID: favoritesID, sourceKey: sourceKey)
        profiles[id] = p
        items[favoritesID] = .container(.favorites(spaceID: id), id: favoritesID)
        touch()
        return p
    }

    func renameProfile(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, var p = profiles[id] else { return }
        p.name = name; updateProfile(p)
    }

    func updateProfile(_ profile: BrowserProfile) {
        guard let previous = profiles[profile.id] else { return }
        var profile = profile
        profile.favoritesContainerID = previous.favoritesContainerID
        profiles[profile.id] = profile
        touch()
    }

    /// Reassignment changes the browsing identity but keeps the space's tabs.
    /// Its old profile's favorites and website data remain with the old profile.
    func assignProfile(_ profileID: UUID, toSpace spaceID: UUID) {
        guard let p = profiles[profileID], var s = spaces[spaceID], s.profileID != profileID else { return }
        s.profileID = p.id; s.favoritesContainerID = p.favoritesContainerID
        spaces[spaceID] = s
        if let selected = prefs.selectedTabPerSpace[spaceID], isFavorite(selected), self.profileID(for: selected) != profileID {
            prefs.selectedTabPerSpace[spaceID] = nil
        }
        touch()
    }

    /// Profiles still used by spaces cannot be removed implicitly. The caller
    /// must explicitly reassign those spaces first. Keep disk data recoverable.
    @discardableResult
    func deleteProfile(_ id: UUID) -> Bool {
        guard id != BrowserProfile.defaultID, let p = profiles[id], !spaces.values.contains(where: { $0.profileID == id }) else { return false }
        func removeTree(_ id: UUID) { for child in items[id]?.children ?? [] { removeTree(child) }; items[id] = nil }
        removeTree(p.favoritesContainerID)
        profiles[id] = nil
        content.settings.favoritesGuideDismissedProfileIDs.remove(id)
        content.history[id] = nil
        if content.typeTravelUsage.removeValue(forKey: id) != nil {
            content.typeTravelUsageFile.save(content.typeTravelUsage)
        }
        touch(); saveAll()
        return true
    }

    // MARK: Spaces

    @discardableResult
    func createSpace(title: String, emoji: String, theme: SpaceTheme? = nil, focus: Bool = true, profileID: UUID? = nil) -> Space {
        let id = UUID()
        let pid = profileID.flatMap { profiles[$0] != nil ? $0 : nil } ?? focusedProfileID
        let favoritesID = profiles[pid]!.favoritesContainerID
        let pinned = SidebarItem.container(.pinned(spaceID: id))
        let today = SidebarItem.container(.today(spaceID: id))
        items[pinned.id] = pinned
        items[today.id] = today
        let t = theme ?? SpaceCreationDefaults.theme()
        let space = Space(id: id, title: title, emoji: emoji, theme: t, favoritesContainerID: favoritesID,
                          pinnedContainerID: pinned.id, todayContainerID: today.id, createdAt: Date(), profileID: pid)
        spaces[id] = space
        spaceOrder.append(id)
        if focus { prefs.focusedSpaceID = id }
        touch()
        return space
    }

    func updateSpace(_ space: Space) {
        guard let previous = spaces[space.id] else { return }
        if undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            var excludingIcon = space
            excludingIcon.emoji = previous.emoji
            excludingIcon.customIcon = previous.customIcon
            if excludingIcon == previous, space != previous {
                // Undo captures the prior Space icon only. Theme-editor gestures have a
                // separate registration boundary and are not captured merely because they
                // also call updateSpace.
                return withUndoableAction(named: "Customize Space") { updateSpace(space) }
            }
        }
        var space = space
        guard let profile = profiles[space.profileID] else { return }
        space.favoritesContainerID = profile.favoritesContainerID
        spaces[space.id] = space
        touch()
    }

    /// Called by the style editor at its gesture/discrete-action commit boundary,
    /// after live previews have updated the effective theme. Arc captures just the
    /// previous theme. Crack currently stores a nonoptional effective theme; Arc's
    /// nil/custom-theme distinction remains a separate model gap and is not mapped
    /// to an invented preset here.
    func registerSpaceThemeUndo(spaceID: UUID, previousTheme: SpaceTheme) {
        guard undoSuppressionDepth == 0, let space = spaces[spaceID], space.theme != previousTheme else { return }
        registerWindowUndo(named: "Update Theme") { store in
            guard var space = store.spaces[spaceID] else { return }
            let current = space.theme
            guard current != previousTheme else { return }
            space.theme = previousTheme
            store.spaces[spaceID] = space
            store.touch()
            store.registerSpaceThemeUndo(spaceID: spaceID, previousTheme: current)
        }
    }

    /// Set the application-wide appearance by NSAppearance name; nil follows
    /// the system. A change made from a window is undoable there, and Undo
    /// goes through this same route with the previous name.
    /// Arc also resets its sampled page colors here. Crack's page script
    /// samples again when the color scheme changes, so nothing is reset.
    func setApplicationAppearance(_ name: String?, registersUndo: Bool = true) {
        let previous = settings.applicationAppearance
        guard previous != name else { return }
        settings.applicationAppearance = name
        guard registersUndo, undoSuppressionDepth == 0 else { return }
        registerWindowUndo(named: "Update Appearance") { store in
            store.setApplicationAppearance(previous)
        }
    }

    func spaceDeletionRequiresConfirmation(_ id: UUID) -> Bool {
        guard let space = spaces[id] else { return false }
        // Arc counts every descendant after excluding the root containers;
        // an empty folder or empty split pane still requires confirmation.
        return [space.pinnedContainerID, space.todayContainerID].contains {
            items[$0]?.children.isEmpty == false
        }
    }

    func deleteSpace(_ id: UUID, source: SpaceDeletionSource = .contextMenu) {
        guard spaces.count > 1, let space = spaces[id] else { return }
        guard let originalIndex = spaceOrder.firstIndex(of: id) else { return }
        // Arc SpaceAction.undoDeleteSpace carries the original SpaceModel,
        // absolute index, items and wasFocused. Retain this subtree only;
        // replaying Redo goes through deletion again, including its guards.
        let deleted: SidebarDeletedSpace?
        if source == .contextMenu, undoSuppressionDepth == 0, undoCaptureDepth == 0 {
            var retained: [SidebarItem] = []
            var pending = [space.pinnedContainerID, space.todayContainerID]
            var visited: Set<UUID> = []
            while let id = pending.popLast() {
                guard visited.insert(id).inserted, let item = items[id] else { continue }
                retained.append(item)
                pending.append(contentsOf: item.children)
            }
            deleted = SidebarDeletedSpace(space: space, index: originalIndex, items: retained,
                wasFocused: focusedSpaceID == id, selectedTabID: selectedTabID(in: id),
                expansion: prefs.expandedItems.filter { visited.contains($0.key) })
        } else { deleted = nil }
        withDeferredSidebarPersistence { withSidebarSelectionTransition { withTabSwitcherArchiveBatch {
            let deletedTabs = tabs(under: space.pinnedContainerID) + tabs(under: space.todayContainerID)
            for t in deletedTabs {
                archiveTab(t.id, reason: .spaceDeleted)
            }
            // Imported/dragged Today content may contain folders too. Remove both
            // complete trees after archiving their tabs; leaving a folder orphan
            // makes repair() resurrect it in another Space on the next launch.
            @MainActor func removeTree(_ id: UUID) {
                for child in items[id]?.children ?? [] { removeTree(child) }
                items[id] = nil
            }
            removeTree(space.pinnedContainerID)
            removeTree(space.todayContainerID)
            spaces[id] = nil
            spaceOrder.removeAll { $0 == id }
            // Arc completes deletion for every window. Commit the fallback
            // rather than leaving a stale ID which would refocus on Undo.
            let fallback = spaceOrder[max(0, originalIndex - 1)]
            for window in content.windowStores.values.compactMap(\.store) {
                window.prefs.selectedTabPerSpace[id] = nil
                if window.prefs.focusedSpaceID == id { window.focusSpace(fallback) }
            }
            touch()
        } } }
        if let deleted {
            registerWindowUndo(named: "Delete Space") { $0.restoreDeletedSpace(deleted) }
        }
        if source == .contextMenu { onDidDeleteSpace?() }
    }

    private func restoreDeletedSpace(_ deleted: SidebarDeletedSpace) {
        let space = deleted.space
        // A Library restore in another window may already have reclaimed a
        // retained identity. Crack cannot merge two live CEF pages/parents;
        // reject that stale composite rather than overwrite a live item.
        guard spaces[space.id] == nil, profiles[space.profileID] != nil,
              deleted.items.allSatisfy({ items[$0.id] == nil }) else { return }
        withDeferredSidebarPersistence { withSidebarSelectionTransition {
            spaces[space.id] = space
            spaceOrder.insert(space.id, at: min(deleted.index, spaceOrder.count))
            for item in deleted.items { items[item.id] = item }
            // Arc restores live sidebar items without an unarchive action.
            // Keep Library history and any unrelated retention evictions.
            prefs.selectedTabPerSpace[space.id] = deleted.selectedTabID
            for (id, state) in deleted.expansion { prefs.expandedItems[id] = state }
            if deleted.wasFocused { focusSpace(space.id) }
            touch()
        } }
        registerWindowUndo(named: "Delete Space") { store in
            guard store.spaces.count > 1, let current = store.spaces[space.id] else { return }
            // The reciprocal Arc beginDeleteSpace keeps skipConfirmation=false.
            // A synchronous modal preserves Foundation's active Redo routing.
            if store.spaceDeletionRequiresConfirmation(space.id), store.onConfirmRedoSpaceDeletion?(current) == false { return }
            store.deleteSpace(space.id)
        }
    }

    // MARK: Space archive (Crack-specific; Arc has no such feature)

    /// Newest first. Only the index is loaded; see `ArchivedSpace`.
    var archivedSpaces: [ArchivedSpace] { content.archivedSpaces }

    func canArchiveSpace(_ id: UUID) -> Bool { spaces.count > 1 && spaces[id] != nil }

    /// Archived Spaces that will need another Profile if this one is deleted.
    func archivedSpaceCount(usingProfile id: UUID) -> Int {
        content.archivedSpaces.reduce(0) { $0 + ($1.space.profileID == id ? 1 : 0) }
    }

    /// Restoring needs the caller to choose a Profile first.
    func archivedSpaceNeedsProfile(_ id: UUID) -> Bool {
        guard let record = content.archivedSpaces.first(where: { $0.id == id }) else { return false }
        return profiles[record.space.profileID] == nil
    }

    /// Takes the Space and its Pinned and Today trees out of the live sidebar
    /// and keeps them unchanged until `restoreArchivedSpace`. Nothing goes to
    /// Archived Tabs and no Undo is registered: restoring is the inverse. The
    /// Profile's Favorites are not touched. The item file and the index are
    /// on disk before the live model changes, so a crash in between leaves
    /// the Space live (`reconcileArchivedSpaces`).
    @discardableResult
    func archiveSpace(_ id: UUID) -> Bool {
        guard spaces.count > 1, let space = spaces[id], let originalIndex = spaceOrder.firstIndex(of: id),
              !content.archivedSpaces.contains(where: { $0.id == id }) else { return false }
        var retained: [SidebarItem] = []
        var owned = Set<UUID>()
        var pending = [space.todayContainerID, space.pinnedContainerID]
        while let next = pending.popLast() {
            guard !owned.contains(next), let item = items[next] else { continue }
            owned.insert(next)
            retained.append(item)
            pending.append(contentsOf: item.children.reversed())
        }
        func pageCount(_ container: UUID) -> Int { tabs(under: container).filter { !$0.isEmptyTab }.count }
        let record = ArchivedSpace(space: space, archivedAt: Date(), originalIndex: originalIndex,
            profileName: profiles[space.profileID]?.name ?? "",
            pinnedTabCount: pageCount(space.pinnedContainerID), todayTabCount: pageCount(space.todayContainerID),
            selectedTabID: prefs.selectedTabPerSpace[id].flatMap { owned.contains($0) ? $0 : nil },
            expandedItems: prefs.expandedItems.filter { owned.contains($0.key) },
            pinnedCollapsed: prefs.collapsedPinnedSpaces.contains(id))
        guard content.archivedSpaceContents.write(ArchivedSpaceContent(spaceID: id, items: retained),
                                                  for: id.uuidString) else { return false }
        content.archivedSpaces.insert(record, at: 0)
        content.archivedSpacesFile.saveNow(content.archivedSpaces)
        let closedTabs = retained.filter(\.isTab).map(\.id)
        withDeferredSidebarPersistence { withSidebarSelectionTransition { withTabSwitcherArchiveBatch {
            Self.removeItems(owned, from: &items)
            spaces[id] = nil
            spaceOrder.removeAll { $0 == id }
            // The same neighbour a deleted Space hands its windows to.
            let fallback = spaceOrder[max(0, originalIndex - 1)]
            for window in content.windowStores.values.compactMap(\.store) {
                window.forgetArchivedSpace(id, items: owned, focusing: fallback)
            }
            // Every window's tab switcher drops these rows, as for closed tabs.
            content.pendingTabSwitcherArchiveIDs.formUnion(closedTabs)
            touch()
        } } }
        onDidArchiveSpace?()
        return true
    }

    /// Puts an archived Space back as it was: the same identities, folders,
    /// nesting, split views, Pinned and Today rows, position and Profile.
    /// When that Profile is gone the caller passes the one the user chose.
    /// Today tabs count as active from now, so auto-archive measures their
    /// idle time from the restore rather than from before the Space left.
    @discardableResult
    func restoreArchivedSpace(_ id: UUID, profileID: UUID? = nil, focus: Bool = true) -> SpaceRestoreOutcome {
        guard let record = content.archivedSpaces.first(where: { $0.id == id }) else { return .notFound }
        guard let profile = profiles[profileID ?? record.space.profileID] else { return .profileRequired }
        guard let stored = content.archivedSpaceContents.read(id.uuidString), stored.spaceID == id else {
            return .contentUnavailable
        }
        var restored = Dictionary(stored.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var space = record.space
        guard restored[space.pinnedContainerID]?.container != nil,
              restored[space.todayContainerID]?.container != nil else { return .contentUnavailable }
        // Crack cannot merge two live pages or parents under one identity.
        guard spaces[id] == nil, !restored.keys.contains(where: { items[$0] != nil }) else { return .identityConflict }
        let now = Date()
        var pending = [space.todayContainerID]
        var visited = Set<UUID>()
        while let next = pending.popLast() {
            guard visited.insert(next).inserted, var item = restored[next] else { continue }
            pending.append(contentsOf: item.children)
            switch item.data {
            case .tab(var tab): tab.timeLastActiveAt = now; item.data = .tab(tab)
            case .split(var split): split.timeLastActiveAt = now; item.data = .split(split)
            default: continue
            }
            restored[next] = item
        }
        space.profileID = profile.id
        space.favoritesContainerID = profile.favoritesContainerID
        withDeferredSidebarPersistence { withSidebarSelectionTransition {
            Self.insertItems(restored, into: &items)
            spaces[id] = space
            spaceOrder.insert(id, at: min(max(0, record.originalIndex), spaceOrder.count))
            var updated = prefs
            updated.selectedTabPerSpace[id] = record.selectedTabID.flatMap { restored[$0]?.isTab == true ? $0 : nil }
            for (itemID, state) in record.expandedItems where restored[itemID] != nil { updated.expandedItems[itemID] = state }
            if record.pinnedCollapsed { updated.collapsedPinnedSpaces.insert(id) }
            else { updated.collapsedPinnedSpaces.remove(id) }
            if updated != prefs { prefs = updated }
            if focus { focusSpace(id) }
            touch()
        } }
        // The live document holds the Space before its archived copy goes.
        sidebarFile.saveNow(document)
        content.archivedSpaces.removeAll { $0.id == id }
        content.archivedSpacesFile.saveNow(content.archivedSpaces)
        content.archivedSpaceContents.remove(id.uuidString)
        return .restored
    }

    /// Permanent: the Space's tabs do not go to Archived Tabs.
    @discardableResult
    func deleteArchivedSpace(_ id: UUID) -> Bool {
        guard content.archivedSpaces.contains(where: { $0.id == id }) else { return false }
        content.archivedSpaces.removeAll { $0.id == id }
        content.archivedSpacesFile.saveNow(content.archivedSpaces)
        content.archivedSpaceContents.remove(id.uuidString)
        return true
    }

    /// Archiving writes the archived copy before the live model changes, and
    /// restoring writes the live model before the copy goes. After a crash in
    /// between, a Space can be in both; the live one is the current one.
    private func reconcileArchivedSpaces() {
        var seen = Set<UUID>()
        let kept = content.archivedSpaces.filter { spaces[$0.id] == nil && seen.insert($0.id).inserted }
        guard kept.count != content.archivedSpaces.count else { return }
        for record in content.archivedSpaces where spaces[record.id] != nil {
            content.archivedSpaceContents.remove(record.id.uuidString)
        }
        content.archivedSpaces = kept
        content.archivedSpacesFile.saveNow(kept)
    }

    /// This window's references to a Space that has just left the live model.
    private func forgetArchivedSpace(_ id: UUID, items owned: Set<UUID>, focusing fallback: UUID) {
        let wasFocused = prefs.focusedSpaceID == id
        var updated = prefs
        updated.selectedTabPerSpace[id] = nil
        updated.collapsedPinnedSpaces.remove(id)
        updated.peekedPinnedItems[id] = nil
        updated.expandedItems = updated.expandedItems.filter { !owned.contains($0.key) }
        updated.referrerPool.subtract(owned)
        if updated != prefs { prefs = updated }
        if wasFocused { focusSpace(fallback) }
        if itemLastActiveDates.keys.contains(where: owned.contains) {
            itemLastActiveDates = itemLastActiveDates.filter { !owned.contains($0.key) }
        }
        if itemCreatedDates.keys.contains(where: owned.contains) {
            itemCreatedDates = itemCreatedDates.filter { !owned.contains($0.key) }
        }
        tabSwitcherDeselectedItemIDs.subtract(owned)
        if let pressed = mousedownSelectionRevertItemID, owned.contains(pressed) { mousedownSelectionRevertItemID = nil }
    }

    /// One `items` write (one generation, one tree invalidation) per batch.
    private static func removeItems(_ ids: Set<UUID>, from items: inout [UUID: SidebarItem]) {
        for id in ids { items[id] = nil }
    }

    private static func insertItems(_ added: [UUID: SidebarItem], into items: inout [UUID: SidebarItem]) {
        items.merge(added) { _, new in new }
    }

    func moveSpace(_ id: UUID, to index: Int) {
        if undoCaptureDepth > 0 { undoMovedIDs.insert(id) }
        if undoCaptureDepth == 0, undoSuppressionDepth == 0 {
            // Arc registers the previous Space index only after a successful move, under
            // the action name "Move Space".
            return withUndoableAction(named: "Move Space") { moveSpace(id, to: index) }
        }
        guard let from = spaceOrder.firstIndex(of: id) else { return }
        spaceOrder.remove(at: from)
        spaceOrder.insert(id, at: min(max(0, index), spaceOrder.count))
        touch()
    }

    /// Arc's Space switch with no item to select. The Space being left keeps
    /// the tab this window showed there, or nothing when the window was empty.
    /// The Space being entered shows the tab this window showed when it last
    /// left it, provided that tab still belongs to the Space or is a Favorite
    /// of its profile. Otherwise that record is dropped and the window shows
    /// no page; no other tab is chosen in its place. A new or restored window
    /// has no such record, so every Space it enters for the first time is
    /// empty. Showing the remembered tab is an ordinary selection for the
    /// previous-selection history, the related-tab group and this window's
    /// recent order. Arc also keeps the current item when it already belongs
    /// to the entered Space; here the shown tab belongs to the focused Space
    /// or to Favorites, so that case does not arise. Entering a Space does
    /// not scroll the sidebar or change folder expansion: whether Arc does
    /// either on arrival is not established.
    func focusSpace(_ id: UUID) {
        guard spaces[id] != nil else { return }
        onWillFocusSpace?(id)
        guard id != prefs.focusedSpaceID else { return }
        withSidebarSelectionTransition {
            let remembered = selectedTabID(in: id)
            var updated = prefs
            updated.focusedSpaceID = id
            if let remembered {
                updated.referrerPool = referrerPool(afterSelecting: remembered)
            } else {
                updated.selectedTabPerSpace[id] = nil
            }
            prefs = updated
            if let remembered { recordTabSwitcherActivation(for: remembered) }
            revision &+= 1
        }
    }

    func focusSpace(offset: Int) {
        guard let idx = spaceOrder.firstIndex(of: focusedSpaceID), spaceOrder.count > 1 else { return }
        let n = spaceOrder.count
        focusSpace(spaceOrder[((idx + offset) % n + n) % n])
    }

    // MARK: History

    func recordVisit(url: String, title: String, profileID: UUID? = nil) {
        guard url.hasPrefix("http") else { return }
        let pid = profileID ?? focusedProfileID
        var entries = content.history[pid] ?? [:]
        let now = Date()
        var e = entries[url] ?? HistoryEntry(url: url, title: title, lastVisit: now)
        e.lastVisit = now
        if !title.isEmpty { e.title = title }
        entries[url] = e
        if entries.count > 5000 {
            for d in entries.values.sorted(by: { $0.lastVisit < $1.lastVisit }).prefix(entries.count - 5000) { entries[d.url] = nil }
        }
        content.history[pid] = entries
        content.historyFile.save(content.history, delay: 5)
    }
}
