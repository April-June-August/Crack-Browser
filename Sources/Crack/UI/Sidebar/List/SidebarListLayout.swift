import SwiftUI

/// All sidebar rows have a fixed 40pt height. Keep their geometry independent
/// of mounted views so scrolling, offscreen rename and drag targets agree.
struct SidebarListLayout: Equatable {
    struct Row: Identifiable, Equatable {
        let item: SidebarItem
        let depth: Int
        let section: SidebarSection
        let y: CGFloat
        var id: UUID { item.id }
    }
    let rows: [Row]
    let pinnedHeight: CGFloat
    let todayY: CGFloat
    let todayHeight: CGFloat
    let height: CGFloat
    let hasSectionSeparator: Bool
    /// Spacing that the native outline places after every row: an intercell
    /// spacing of (0, 1); row heights themselves never depend on position.
    var sectionSpacing: CGFloat { todayY - pinnedHeight }
    static var stride: CGFloat { CrackMetrics.rowHeight + CrackMetrics.rowSpacing }

    /// `draggedItemIDs` is the window's active sidebar-item drag (dragged item
    /// plus its picked group); empty when no sidebar item is being dragged.
    @MainActor init(space: Space, store: SidebarStore, draggedItemIDs: [UUID] = []) {
        var rows: [Row] = [], y: CGFloat = 0
        func walk(_ items: [SidebarItem], depth: Int, section: SidebarSection) {
            for item in items {
                rows.append(Row(item: item, depth: depth, section: section, y: y))
                y += Self.stride
                if item.isFolder { walk(store.listedFolderItems(item.id), depth: depth + 1, section: section) }
            }
        }
        walk(store.listedPinnedItems(in: space), depth: 0, section: .pinned)
        pinnedHeight = max(0, y - CrackMetrics.rowSpacing)
        let todayItems = store.children(of: space.todayContainerID)
        // The sidebar is header → pins → optional divider → New Tab → Today. The
        // divider exists when Today is nonempty, or while a sidebar-item drag is
        // active, the pinned collection is empty and a dragged item is neither a
        // list nor a tab group. There is no pinned placeholder row in either state.
        // An incognito Space has no Pinned section, and Arc's incognito outline
        // has no divider row between its header and New Tab.
        hasSectionSeparator = !store.isIncognitoWindow && (!todayItems.isEmpty || Self.dragAddsDivider(
            pinnedIsEmpty: store.children(of: space.pinnedContainerID).isEmpty,
            draggedItems: draggedItemIDs.compactMap { store.item($0) }))
        todayY = pinnedHeight
            + (pinnedHeight > 0 ? CrackMetrics.rowSpacing : 0)
            + (hasSectionSeparator ? 16 + CrackMetrics.rowSpacing : 0)
        y = todayY + Self.stride
        walk(todayItems, depth: 0, section: .today)
        height = y - CrackMetrics.rowSpacing
        todayHeight = height - todayY
        self.rows = rows
    }

    /// The layout for `space`, shared by every reader in the same model state.
    /// A Space page body, its native list's snapshot update and the initial
    /// model check each used to walk the Space separately; a focus change or
    /// an unrelated tab's title write re-walked every mounted page. Crack
    /// performance adaptation, not Arc behavior: the result is identical to
    /// `init` and keyed by everything `init` reads (items generation, the
    /// expansion and pinned-collapse preferences, the collapsed-pinned
    /// selection and peeked tabs, and the dragged items). An unchanged layout keeps its row
    /// array storage, so Equatable comparison of it is constant time.
    @MainActor static func cached(space: Space, store: SidebarStore, draggedItemIDs: [UUID] = []) -> SidebarListLayout {
        SidebarListLayoutCache.layout(space: space, store: store, draggedItemIDs: draggedItemIDs).layout
    }

    /// Keeps dragged items that are neither a list (folder) nor a tab group; the
    /// divider needs one and empty pins.
    static func dragAddsDivider(pinnedIsEmpty: Bool, draggedItems: [SidebarItem]) -> Bool {
        pinnedIsEmpty && draggedItems.contains { !$0.isFolder }
    }

    func visibleRows(top: CGFloat, height: CGFloat) -> ArraySlice<Row> {
        // Overscan one-third of a viewport on each side, bounded below for
        // fast wheel gestures. Binary searches avoid a full-tree scan per tick.
        let margin = max(8 * Self.stride, height / 3)
        let lower = max(0, top - margin), upper = top + height + margin
        func firstIndex(at y: CGFloat) -> Int {
            var lo = 0, hi = rows.count
            while lo < hi { let mid = (lo + hi) / 2; if rows[mid].y + CrackMetrics.rowHeight < y { lo = mid + 1 } else { hi = mid } }
            return lo
        }
        return rows[firstIndex(at: lower)..<firstIndex(at: upper)]
    }

    @MainActor func publishFrames(space: Space, width: CGFloat, ui: SidebarUIState) {
        // The list's drop coordinate space starts above its 3pt top padding.
        let width = max(0, width - 20)
        for row in rows { ui.rowFrames[row.id] = CGRect(x: 10, y: row.y + 3, width: width, height: CrackMetrics.rowHeight) }
        ui.rowFrames[space.pinnedContainerID] = CGRect(x: 10, y: 3, width: width, height: pinnedHeight)
        ui.rowFrames[space.todayContainerID] = CGRect(x: 10, y: todayY + 3, width: width, height: todayHeight)
    }
}

/// Per-window, per-Space cache behind `SidebarListLayout.cached`. Windows
/// share items but not expansion or selection preferences, so entries belong
/// to one store facade. Nothing is cached while an items write is in progress.
@MainActor enum SidebarListLayoutCache {
    struct Key: Equatable {
        let itemGeneration: Int
        let expanded: [UUID: SidebarItemExpansionState]
        let pinnedCollapsed: Bool
        let collapsedSelection: UUID?
        let collapsedPeeks: [UUID]
        let draggedItemIDs: [UUID]
    }
    /// `serial` changes whenever the layout is recomputed, so a native list
    /// can tell that the snapshot it applied last is still current.
    struct Entry {
        let key: Key
        let layout: SidebarListLayout
        let serial: Int
    }
    private final class Table {
        weak var store: SidebarStore?
        var entries: [UUID: Entry] = [:]
        init(store: SidebarStore) { self.store = store }
    }
    private static var tables: [ObjectIdentifier: Table] = [:]
    private static var nextSerial = 0
    private(set) static var computations = 0

    static func layout(space: Space, store: SidebarStore, draggedItemIDs: [UUID]) -> Entry {
        // Read what `init` observes first, so Observation tracks the same
        // dependencies whether or not the layout comes from the cache.
        let expanded = store.prefs.expandedItems
        let pinnedCollapsed = store.isPinnedCollapsed(space.id)
        let collapsedSelection = pinnedCollapsed ? store.selectedTabID(in: space.id) : nil
        let collapsedPeeks = pinnedCollapsed ? store.prefs.peekedPinnedItems[space.id] ?? [] : []
        _ = store.items
        guard let generation = store.quiescentItemGeneration else {
            return compute(space: space, store: store, draggedItemIDs: draggedItemIDs, key: nil)
        }
        let key = Key(itemGeneration: generation, expanded: expanded, pinnedCollapsed: pinnedCollapsed,
                      collapsedSelection: collapsedSelection, collapsedPeeks: collapsedPeeks, draggedItemIDs: draggedItemIDs)
        let id = ObjectIdentifier(store)
        let table: Table
        if let existing = tables[id], existing.store === store {
            table = existing
        } else {
            tables = tables.filter { $0.value.store != nil }
            table = Table(store: store)
            tables[id] = table
        }
        if let entry = table.entries[space.id], entry.key == key { return entry }
        let entry = compute(space: space, store: store, draggedItemIDs: draggedItemIDs, key: key)
        table.entries[space.id] = entry
        return entry
    }

    private static func compute(space: Space, store: SidebarStore, draggedItemIDs: [UUID], key: Key?) -> Entry {
        computations += 1
        nextSerial &+= 1
        let layout = SidebarListLayout(space: space, store: store, draggedItemIDs: draggedItemIDs)
        // An uncached (mid-write) layout gets a serial no later read matches.
        return Entry(key: key ?? Key(itemGeneration: -1, expanded: [:], pinnedCollapsed: false,
                                     collapsedSelection: nil, collapsedPeeks: [], draggedItemIDs: []),
                     layout: layout, serial: key == nil ? -nextSerial : nextSerial)
    }
}
