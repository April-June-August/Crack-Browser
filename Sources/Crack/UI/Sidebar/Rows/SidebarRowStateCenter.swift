import AppKit
import Observation

/// Per-row projection of the window-global sidebar state a row renders.
///
/// Crack-specific performance adaptation, not Arc behavior. Rows used to read
/// window-global collections (`selectedTabID`, `multiSelection`, `listDrop`,
/// `loadedTabIDs`, ...) directly in their SwiftUI bodies, so any change
/// invalidated every mounted row of every mounted Space page. Arc's AppKit
/// cells each hold their own store subscriptions and only the affected cells
/// update. This projection only changes how Crack delivers the values its rows
/// already read, never the values themselves.
@MainActor
@Observable
final class SidebarRowState {
    enum Expansion: Equatable { case collapsed, expanded, peeked }

    /// The drag/drop feedback one row draws (see SidebarDropPreview).
    struct Drop: Equatable {
        struct Combine: Equatable { var leading: Bool; var dragged: UUID }
        /// `listDrop.target == .into(id)`, including external content. A
        /// folder's icon opens while it is the drop target (Arc
        /// ListHeaderCellView.isSidebarDropTarget).
        var isDropInto = false
        var combine: Combine?
        var isLanding = false
    }

    struct Values: Equatable {
        var isSelected = false
        /// For a split row: its child that is the window's selected tab.
        var selectedChildID: UUID?
        var isMultiSelected = false
        /// One of several picked tabs (actions apply to the whole group).
        var isInMultiGroup = false
        var isDragging = false
        /// Dragged itself, or picked together with the dragged tab.
        var isDragGroupMember = false
        var isRevealHighlighted = false
        var isVisibleInPane = false
        var isAudible = false
        /// Camera and microphone use by the tab's page in this window.
        var mediaCapture = MediaCaptureState()
        var isLoaded = false
        /// Another window holds this tab's live page.
        var isLiveElsewhere = false
        var peekBadgeImage: NSImage?
        var isRenaming = false
        var drop = Drop()
        var expansion = Expansion.collapsed

        static func == (a: Values, b: Values) -> Bool {
            a.isSelected == b.isSelected && a.selectedChildID == b.selectedChildID
                && a.isMultiSelected == b.isMultiSelected && a.isInMultiGroup == b.isInMultiGroup
                && a.isDragging == b.isDragging && a.isDragGroupMember == b.isDragGroupMember
                && a.isRevealHighlighted == b.isRevealHighlighted && a.isVisibleInPane == b.isVisibleInPane
                && a.isAudible == b.isAudible && a.mediaCapture == b.mediaCapture
                && a.isLoaded == b.isLoaded && a.isLiveElsewhere == b.isLiveElsewhere
                && a.peekBadgeImage === b.peekBadgeImage
                && a.isRenaming == b.isRenaming && a.drop == b.drop && a.expansion == b.expansion
        }
    }

    @ObservationIgnored let id: UUID
    private(set) var isSelected = false
    private(set) var selectedChildID: UUID?
    private(set) var isMultiSelected = false
    private(set) var isInMultiGroup = false
    private(set) var isDragging = false
    private(set) var isDragGroupMember = false
    private(set) var isRevealHighlighted = false
    private(set) var isVisibleInPane = false
    private(set) var isAudible = false
    private(set) var mediaCapture = MediaCaptureState()
    private(set) var isLoaded = false
    private(set) var isLiveElsewhere = false
    private(set) var peekBadgeImage: NSImage?
    private(set) var isRenaming = false
    private(set) var drop = Drop()
    private(set) var expansion = Expansion.collapsed
    /// Times this row was notified with a changed value (diagnostics/tests).
    @ObservationIgnored private(set) var deliveries = 0

    init(id: UUID, values: Values = Values()) {
        self.id = id
        assignUnchecked(values)
    }

    private func assignUnchecked(_ v: Values) {
        isSelected = v.isSelected; selectedChildID = v.selectedChildID
        isMultiSelected = v.isMultiSelected; isInMultiGroup = v.isInMultiGroup
        isDragging = v.isDragging; isDragGroupMember = v.isDragGroupMember
        isRevealHighlighted = v.isRevealHighlighted; isVisibleInPane = v.isVisibleInPane
        isAudible = v.isAudible; mediaCapture = v.mediaCapture
        isLoaded = v.isLoaded; isLiveElsewhere = v.isLiveElsewhere
        peekBadgeImage = v.peekBadgeImage
        isRenaming = v.isRenaming; drop = v.drop; expansion = v.expansion
    }

    var values: Values {
        Values(isSelected: isSelected, selectedChildID: selectedChildID, isMultiSelected: isMultiSelected,
               isInMultiGroup: isInMultiGroup, isDragging: isDragging, isDragGroupMember: isDragGroupMember,
               isRevealHighlighted: isRevealHighlighted, isVisibleInPane: isVisibleInPane, isAudible: isAudible,
               mediaCapture: mediaCapture, isLoaded: isLoaded, isLiveElsewhere: isLiveElsewhere, peekBadgeImage: peekBadgeImage, isRenaming: isRenaming, drop: drop,
               expansion: expansion)
    }

    /// Writes only the fields that changed: an @Observable setter notifies
    /// observers even when the new value is equal (Arc: removeDuplicates).
    @discardableResult
    func apply(_ v: Values) -> Bool {
        let old = values
        guard old != v else { return false }
        deliveries += 1
        if old.isSelected != v.isSelected { isSelected = v.isSelected }
        if old.selectedChildID != v.selectedChildID { selectedChildID = v.selectedChildID }
        if old.isMultiSelected != v.isMultiSelected { isMultiSelected = v.isMultiSelected }
        if old.isInMultiGroup != v.isInMultiGroup { isInMultiGroup = v.isInMultiGroup }
        if old.isDragging != v.isDragging { isDragging = v.isDragging }
        if old.isDragGroupMember != v.isDragGroupMember { isDragGroupMember = v.isDragGroupMember }
        if old.isRevealHighlighted != v.isRevealHighlighted { isRevealHighlighted = v.isRevealHighlighted }
        if old.isVisibleInPane != v.isVisibleInPane { isVisibleInPane = v.isVisibleInPane }
        if old.isAudible != v.isAudible { isAudible = v.isAudible }
        if old.mediaCapture != v.mediaCapture { mediaCapture = v.mediaCapture }
        if old.isLoaded != v.isLoaded { isLoaded = v.isLoaded }
        if old.isLiveElsewhere != v.isLiveElsewhere { isLiveElsewhere = v.isLiveElsewhere }
        if old.peekBadgeImage !== v.peekBadgeImage { peekBadgeImage = v.peekBadgeImage }
        if old.isRenaming != v.isRenaming { isRenaming = v.isRenaming }
        if old.drop != v.drop { drop = v.drop }
        if old.expansion != v.expansion { expansion = v.expansion }
        return true
    }
}

/// Window-wide values every row may depend on. They change rarely (a settings
/// edit), so a change legitimately re-renders all rows that read them.
@MainActor
@Observable
final class SidebarRowSharedState {
    private(set) var developerHosts: Set<String> = []
    private(set) var developerDisabledDefaultHosts: Set<String> = []
    @ObservationIgnored private var policy = AppSettings()

    func isDeveloperMode(url: String) -> Bool {
        _ = developerHosts; _ = developerDisabledDefaultHosts
        return policy.isDeveloperMode(url: url)
    }

    func update(from settings: AppSettings) {
        guard settings.developerHosts != developerHosts
                || settings.developerDisabledDefaultHosts != developerDisabledDefaultHosts else { return }
        policy.developerHosts = settings.developerHosts
        policy.developerDisabledDefaultHosts = settings.developerDisabledDefaultHosts
        developerHosts = settings.developerHosts
        developerDisabledDefaultHosts = settings.developerDisabledDefaultHosts
    }
}

/// One per window (owned by its SidebarUIState). Observes the window-global
/// sources once, diffs each change and updates only the affected rows'
/// SidebarRowState objects.
///
/// On macOS 27 the observation uses the `.didSet` option, so row updates run
/// synchronously inside the mutation and inherit its SwiftUI transaction
/// (for example the drop commit's `withAnimation`). Earlier systems observe
/// `willSet` and apply the change later in the same run-loop pass, before
/// Core Animation commits the frame.
@MainActor
final class SidebarRowStateCenter {
    struct Sources: Equatable {
        var selectedTabID: UUID?
        var selectedSplitID: UUID?
        var multiSelection: Set<UUID> = []
        var draggingID: UUID?
        var revealID: UUID?
        var visiblePaneTabIDs: Set<UUID> = []
        var audibleTabIDs: Set<UUID> = []
        var mediaCapture: [UUID: MediaCaptureState] = [:]
        var loadedTabIDs: Set<UUID> = []
        var liveElsewhereTabIDs: Set<UUID> = []
        var peekBadgeImages: [UUID: NSImage] = [:]
        var renamingID: UUID?
        var listDrop: SidebarListDrop?
        var splitDropPreviewReadyID: UUID?
        var dragLandingIDs: Set<UUID> = []
        var expandedItems: [UUID: SidebarItemExpansionState] = [:]

        static func == (a: Sources, b: Sources) -> Bool {
            a.selectedTabID == b.selectedTabID && a.selectedSplitID == b.selectedSplitID
                && a.multiSelection == b.multiSelection && a.draggingID == b.draggingID && a.revealID == b.revealID
                && a.visiblePaneTabIDs == b.visiblePaneTabIDs && a.audibleTabIDs == b.audibleTabIDs
                && a.mediaCapture == b.mediaCapture
                && a.loadedTabIDs == b.loadedTabIDs && a.liveElsewhereTabIDs == b.liveElsewhereTabIDs
                && a.renamingID == b.renamingID && a.listDrop == b.listDrop
                && a.splitDropPreviewReadyID == b.splitDropPreviewReadyID && a.dragLandingIDs == b.dragLandingIDs
                && a.expandedItems == b.expandedItems
                && a.peekBadgeImages.count == b.peekBadgeImages.count
                && a.peekBadgeImages.allSatisfy { b.peekBadgeImages[$0.key] === $0.value }
        }
    }

    private final class WeakState {
        weak var state: SidebarRowState?
        init(_ state: SidebarRowState) { self.state = state }
    }

    let shared = SidebarRowSharedState()
    private unowned let ui: SidebarUIState
    private weak var store: SidebarStore?
    private var states: [UUID: WeakState] = [:]
    private var sources = Sources()
    private var generation = 0
    /// Total source changes and row notifications (diagnostics/tests).
    private(set) var refreshCount = 0
    private(set) var rowDeliveries = 0

    init(ui: SidebarUIState) { self.ui = ui }

    /// Idempotent; a different store (a reused UI state) restarts tracking.
    func attach(_ store: SidebarStore) {
        guard self.store !== store else { return }
        self.store = store
        generation += 1
        sources = read()
        shared.update(from: store.settings)
        for (id, box) in states { box.state?.apply(values(for: id)) }
        track()
    }

    /// The row's state object. Rows hold it strongly for as long as they are
    /// bound to the item; the center keeps a weak reference only, so a row
    /// host rebound to another item unsubscribes its previous item
    /// (Arc: didRemoveRowView releases the cell's subscriptions).
    func state(for id: UUID) -> SidebarRowState {
        if let existing = states[id]?.state { return existing }
        let state = SidebarRowState(id: id, values: values(for: id))
        states[id] = WeakState(state)
        if states.count > 256, states.count.isMultiple(of: 128) { pruneReleased() }
        return state
    }

    var liveStateCount: Int { states.values.reduce(0) { $0 + ($1.state == nil ? 0 : 1) } }

    private func pruneReleased() { states = states.filter { $0.value.state != nil } }

    // MARK: Observation

    private func read() -> Sources {
        var s = Sources()
        s.multiSelection = ui.multiSelection
        s.draggingID = ui.draggingID
        s.revealID = ui.revealHighlightedItemID
        s.audibleTabIDs = ui.audibleTabIDs
        s.mediaCapture = ui.mediaCaptureByTabID
        s.loadedTabIDs = ui.loadedTabIDs
        s.liveElsewhereTabIDs = ui.liveElsewhereTabIDs
        s.peekBadgeImages = ui.peekBadgeImages
        s.renamingID = ui.renamingID
        s.listDrop = ui.listDrop
        s.splitDropPreviewReadyID = ui.splitDropPreviewReadyID
        s.dragLandingIDs = ui.dragLandingIDs
        guard let store else { return s }
        let selected = store.selectedTabID
        s.selectedTabID = selected
        if let selected, let parent = store.item(selected)?.parentID, store.item(parent)?.isSplit == true {
            s.selectedSplitID = parent
        }
        s.visiblePaneTabIDs = Set(store.visiblePaneTabIDs(in: store.focusedSpaceID))
        s.expandedItems = store.prefs.expandedItems
        return s
    }

    private func track() {
        guard let store else { return }
        let generation = self.generation
        if #available(macOS 27.0, *) {
            withObservationTracking(options: [.didSet]) {
                observeSources(store)
            } onChange: { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.refresh()
                }
            }
        } else {
            withObservationTracking {
                observeSources(store)
            } onChange: { [weak self] in
                // willSet: the value is not written yet. Run before this
                // run-loop pass commits its Core Animation transaction.
                RunLoop.main.perform(inModes: [.common]) {
                    MainActor.assumeIsolated {
                        guard let self, self.generation == generation else { return }
                        self.refresh()
                    }
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
        }
    }

    private func observeSources(_ store: SidebarStore) {
        _ = read()
        _ = store.settings.developerHosts
    }

    private func refresh() {
        guard let store else { return }
        refreshCount += 1
        let old = sources
        let new = read()
        sources = new
        shared.update(from: store.settings)
        track()
        guard old != new else { return }
        var affected = Set<UUID>()
        func both(_ a: UUID?, _ b: UUID?) {
            guard a != b else { return }
            if let a { affected.insert(a) }
            if let b { affected.insert(b) }
        }
        both(old.selectedTabID, new.selectedTabID)
        both(old.selectedSplitID, new.selectedSplitID)
        if old.selectedTabID != new.selectedTabID {
            // A split row also tracks which of its children is selected.
            if let id = old.selectedSplitID { affected.insert(id) }
            if let id = new.selectedSplitID { affected.insert(id) }
        }
        if old.multiSelection != new.multiSelection {
            if (old.multiSelection.count > 1) != (new.multiSelection.count > 1) {
                affected.formUnion(old.multiSelection); affected.formUnion(new.multiSelection)
            } else {
                affected.formUnion(old.multiSelection.symmetricDifference(new.multiSelection))
            }
        }
        if old.draggingID != new.draggingID || old.multiSelection != new.multiSelection {
            affected.formUnion(Self.dragGroup(old)); affected.formUnion(Self.dragGroup(new))
        }
        both(old.draggingID, new.draggingID)
        both(old.revealID, new.revealID)
        affected.formUnion(old.visiblePaneTabIDs.symmetricDifference(new.visiblePaneTabIDs))
        affected.formUnion(old.audibleTabIDs.symmetricDifference(new.audibleTabIDs))
        if old.mediaCapture != new.mediaCapture {
            for (id, capture) in new.mediaCapture where old.mediaCapture[id] != capture { affected.insert(id) }
            for id in old.mediaCapture.keys where new.mediaCapture[id] == nil { affected.insert(id) }
        }
        affected.formUnion(old.loadedTabIDs.symmetricDifference(new.loadedTabIDs))
        affected.formUnion(old.liveElsewhereTabIDs.symmetricDifference(new.liveElsewhereTabIDs))
        for (id, image) in old.peekBadgeImages where new.peekBadgeImages[id] !== image { affected.insert(id) }
        for (id, image) in new.peekBadgeImages where old.peekBadgeImages[id] !== image { affected.insert(id) }
        both(old.renamingID, new.renamingID)
        if old.listDrop != new.listDrop || old.splitDropPreviewReadyID != new.splitDropPreviewReadyID {
            affected.formUnion(Self.dropRows(old)); affected.formUnion(Self.dropRows(new))
        }
        affected.formUnion(old.dragLandingIDs.symmetricDifference(new.dragLandingIDs))
        if old.expandedItems != new.expandedItems {
            for (id, state) in new.expandedItems where old.expandedItems[id] != state { affected.insert(id) }
            for id in old.expandedItems.keys where new.expandedItems[id] == nil { affected.insert(id) }
        }
        for id in affected {
            guard let state = states[id]?.state else { continue }
            if state.apply(values(for: id)) { rowDeliveries += 1 }
        }
    }

    private static func dragGroup(_ s: Sources) -> Set<UUID> {
        guard let dragged = s.draggingID else { return [] }
        if s.multiSelection.count > 1, s.multiSelection.contains(dragged) { return s.multiSelection }
        return [dragged]
    }

    private static func dropRows(_ s: Sources) -> Set<UUID> {
        var ids = Set<UUID>()
        switch s.listDrop?.target {
        case .into(let id)?, .intoSplit(let id, _)?, .split(let id, _)?: ids.insert(id)
        default: break
        }
        if let ready = s.splitDropPreviewReadyID { ids.insert(ready) }
        return ids
    }

    // MARK: Projection

    func values(for id: UUID) -> SidebarRowState.Values {
        let s = sources
        var v = SidebarRowState.Values()
        v.isSelected = s.selectedTabID == id || s.selectedSplitID == id
        v.selectedChildID = s.selectedSplitID == id ? s.selectedTabID : nil
        v.isMultiSelected = s.multiSelection.contains(id)
        v.isInMultiGroup = v.isMultiSelected && s.multiSelection.count > 1
        v.isDragging = s.draggingID == id
        v.isDragGroupMember = Self.dragGroup(s).contains(id)
        v.isRevealHighlighted = s.revealID == id
        v.isVisibleInPane = s.visiblePaneTabIDs.contains(id)
        v.isAudible = s.audibleTabIDs.contains(id)
        v.mediaCapture = s.mediaCapture[id] ?? MediaCaptureState()
        v.isLoaded = s.loadedTabIDs.contains(id)
        v.isLiveElsewhere = s.liveElsewhereTabIDs.contains(id)
        v.peekBadgeImage = s.peekBadgeImages[id]
        v.isRenaming = s.renamingID == id
        if let drop = s.listDrop {
            switch drop.target {
            case .into(let t)? where t == id:
                v.drop.isDropInto = true
            case .split(let t, let leading)? where t == id && s.splitDropPreviewReadyID == id:
                if let dragged = drop.draggedID { v.drop.combine = .init(leading: leading, dragged: dragged) }
            default: break
            }
        }
        v.drop.isLanding = s.dragLandingIDs.contains(id)
        switch s.expandedItems[id] {
        case .expanded?: v.expansion = .expanded
        case .peeked?: v.expansion = .peeked
        case nil: v.expansion = .collapsed
        }
        return v
    }
}

#if CRACK_SIDEBAR_LAB
/// Lab-only count of sidebar row body evaluations, keyed by item.
@MainActor enum SidebarRowRenderProbe {
    private(set) static var counts: [UUID: Int] = [:]
    static func record(_ id: UUID) { counts[id, default: 0] += 1 }
    static func reset() { counts = [:] }
}
#endif
