import AppKit
import CrackCEF
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Transient sidebar UI state shared between AppKit and SwiftUI.
@MainActor
@Observable
final class SidebarUIState {
    var renamingID: UUID? {
        didSet {
            cancelPendingFolderRename()
            guard oldValue != renamingID else { return }
            renameSession?.invalidate()
            renameSession = renamingID.map { SidebarRenameSession(itemID: $0, title: renameTitleProvider($0)) }
        }
    }
    private(set) var renameSession: SidebarRenameSession?
    @ObservationIgnored var renameTitleProvider: (UUID) -> String = { _ in "" }
    @ObservationIgnored private var renameMouseDownSeed: SidebarRenameMouseDownSeed?
    @ObservationIgnored private var pendingFolderRename: Task<Void, Never>?

    func beginFolderRenameAfterInsertion(_ id: UUID, isEligible: @escaping @MainActor () -> Bool) {
        cancelPendingFolderRename()
        pendingFolderRename = Task { @MainActor [weak self] in
            // Arc requests the scroll first and sends setEditingItem after 0.1 s.
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self else { return }
            self.pendingFolderRename = nil
            if isEligible() { self.renamingID = id }
        }
    }

    func cancelPendingFolderRename() {
        pendingFolderRename?.cancel()
        pendingFolderRename = nil
    }

    func captureRenameMouseDown(_ id: UUID, title: String) {
        renameMouseDownSeed = SidebarRenameMouseDownSeed(itemID: id, title: title)
    }

    func beginTabDoubleClickRename(_ id: UUID) {
        let title = renameMouseDownSeed?.title(for: id) ?? renameTitleProvider(id)
        renameMouseDownSeed = nil
        renamingID = id
        renameSession?.invalidate()
        renameSession = SidebarRenameSession(itemID: id, title: title)
    }

    var draggingID: UUID? { didSet {
        guard oldValue != draggingID else { return }
        dragFeedback.reset()
        if draggingID == nil {
            dragSourceSpaceID = nil
            favoriteDestinations.sourceDragEnded()
        }
        onNativeDragChanged?(draggingID)
    } }
    @ObservationIgnored var onNativeDragChanged: ((UUID?) -> Void)?
    @ObservationIgnored var onSidebarDropPreview: ((SidebarListDrop?) -> Void)?
    @ObservationIgnored var onSidebarDropCommit: ((SidebarListDrop) -> Void)?
    @ObservationIgnored var dragFeedback = SidebarDragFeedback()
    var dragSourceSpaceID: UUID?
    var favoriteDrop: SidebarFavoritesDropState?
    var headerFavoritesNear: SidebarHeaderFavoritesNearState?
    @ObservationIgnored let favoriteDestinations = SidebarFavoritesDestinationRegistry()
    var favoriteDraggingIDs: Set<UUID> = []
    var favoriteDraggingContainerID: UUID?
    @ObservationIgnored var completedInternalSidebarDrop: SidebarFavoritesDragSessionID?
    @ObservationIgnored var dragImageOwner: UUID?
    @ObservationIgnored let rowHover: SidebarHoverCoordinator

    /// Per-row projections of this window's global sidebar state.
    @ObservationIgnored private(set) var rowStates: SidebarRowStateCenter!

    init(rowHover: SidebarHoverCoordinator? = nil) {
        self.rowHover = rowHover ?? SidebarHoverCoordinator()
        rowStates = SidebarRowStateCenter(ui: self)
    }
    /// Loading progress per tab (0...1), fed by the browser manager.
    var progress: [UUID: Double] = [:]
    var loadedTabIDs: Set<UUID> = []
    /// Tabs whose only live page is held by another standard window sharing
    /// this sidebar; this window shows a placeholder for them.
    var liveElsewhereTabIDs: Set<UUID> = []
    /// Favicons of retained Peeks, keyed by their source rows in this window.
    var peekBadgeImages: [UUID: NSImage] = [:]
    /// Native WebContents audibility, independent of saved mute preference.
    var audibleTabIDs: Set<UUID> = []
    /// Camera and microphone use by this window's live pages. Only tabs that
    /// use a device have an entry.
    var mediaCaptureByTabID: [UUID: MediaCaptureState] = [:]
    var mediaSessions: [UUID: SidebarMediaSessionSnapshot] = [:]
    var orderedVisibleMediaSessionIDs: [UUID] = []
    @ObservationIgnored var onMediaSessionAction: ((UUID, SidebarMediaSessionAction) -> Void)?
    var canGoBack = false
    var canGoForward = false
    var isLoading = false
    var contentCommands = BrowserContentCommandState()
    var paneContentCommands: [UUID: BrowserContentCommandState] = [:]
    /// Arc WindowState.lastRefreshedTime: CACurrentMediaTime() reported right
    /// after a reload, force reload or clear-cookies refresh is requested.
    var lastRefreshedTime: CFTimeInterval = 0
    var isCompact = false
    /// Crack is the frontmost app (Arc darkens the sidebar header's glyphs then).
    var appActive = true
    var lastLibraryCloseDate: Date?
    /// Page theme colour of the visible tab ("#RRGGBB" or "").
    var pageThemeColor = ""
    /// Reveal Current Tab supplies the solid sidebar navigation highlight.
    /// The yellow/black developer ring is derived from the active tab's site mode.
    var revealAttentionID: UUID?
    var revealKeyboardItemID: UUID?
    var revealHighlightedItemID: UUID? { revealAttentionID ?? revealKeyboardItemID }
    @ObservationIgnored private var revealAttentionClear: Task<Void, Never>?

    func toggleRevealAttention(_ id: UUID) {
        revealAttentionClear?.cancel()
        if revealAttentionID != nil {
            revealAttentionID = nil
            return
        }
        revealAttentionID = id
        revealAttentionClear = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.revealAttentionID == id else { return }
            self.revealAttentionID = nil
        }
    }
    /// Per-tab navigation state for split panes (each pane has its own toolbar).
    var navStates: [UUID: TabNavState] = [:]
    /// Panes currently shown in the window (empty when a single page shows).
    var splitPaneIDs: [UUID] = []
    /// A window-local empty pane has no sidebar item until its URL is entered.
    var pendingEmptyPaneID: UUID?
    /// Protect the native toolbar field editor while synchronizing its pane.
    var developerURLEditSession: UUID?
    /// A sidebar tab is being dragged over the content area; which pane edge it would land on.
    var splitDropTarget: SplitDropTarget?
    /// Live space swipe, in pages away from the focused space (+ toward the next one);
    /// 0 at rest. The sidebar pages and the window tint follow it (Dia: PageSwipeController).
    var spaceSwipe: CGFloat {
        get { access(keyPath: \.spaceSwipe); return storedSpaceSwipe }
        set { storeThenNotify(\.spaceSwipe, changed: newValue != storedSpaceSwipe) { storedSpaceSwipe = newValue } }
    }
    /// Absolute presentation position in ordinary Space widths. The native
    /// paging controller publishes each frame; selection may already name the
    /// destination while this position is still between pages.
    var spacePresentationPosition: CGFloat? {
        get { access(keyPath: \.spacePresentationPosition); return storedSpacePresentationPosition }
        set {
            storeThenNotify(\.spacePresentationPosition, changed: newValue != storedSpacePresentationPosition) {
                storedSpacePresentationPosition = newValue
            }
        }
    }
    @ObservationIgnored private var storedSpaceSwipe: CGFloat = 0
    @ObservationIgnored private var storedSpacePresentationPosition: CGFloat?

    /// The paging position is stored before its observers are told, unlike an
    /// ordinary observed property. The paging controller writes it inside a
    /// transaction without animations. When other changes are still pending,
    /// SwiftUI updates the sidebar for them while it is being told of this one,
    /// so a view updated then must already read the new position; otherwise it
    /// keeps the old one and the sidebar pages stay on the previous Space.
    private func storeThenNotify<Value>(_ keyPath: KeyPath<SidebarUIState, Value>, changed: Bool,
                                        store: () -> Void) {
        guard changed else { return }
        store()
        withMutation(keyPath: keyPath) {}
    }
    /// Programmatic jumps blend their source and destination themes. Physical
    /// tracking clears the source and uses the adjacent presentation pages.
    var spaceThemeTransitionSourceID: UUID?
    /// Transient sidebar page; it enters the persisted sidebar only after the
    /// creation animation sends its completion event.
    var spaceCreationSession: SpaceCreationSession?
    var spaceCreationSelected = false
    /// The dock plus button shows PlusMenuIcon(isOpen:) while its ArcMenu is
    /// up (Arc sets it after show and clears it when the menu reports dismissal).
    var plusMenuOpen = false
    /// The header's More button shows MoreMenuIcon(isOpen:) while its ArcMenu
    /// is up, as the dock plus button does.
    var moreMenuOpen = false
    /// Release velocity for the settle spring, relative to the distance left to travel.
    var spaceSettleVelocity: Double = 0
    /// Dia settles pages with a zero-bounce spring that picks up the release speed.
    var spaceSettleAnimation: Animation {
        // Arc's Space swipe spring uses response 0.4, damping ratio 1 (not a fixed
        // 0.4-second duration), converted to k=(2π/r)^2 and c=4πζ/r for unit mass.
        let response = 0.4
        let omega = 2 * Double.pi / response
        return .interpolatingSpring(mass: 1, stiffness: omega * omega,
                                    damping: 2 * omega, initialVelocity: spaceSettleVelocity)
    }
    /// Tabs picked with ⌘/⇧-click; closing acts on all of them.
    var multiSelection: Set<UUID> = []
    /// Where the next ⇧-click range starts.
    var selectionAnchor: UUID?
    /// A sidebar drag over the space's list and what releasing it would do.
    var listDrop: SidebarListDrop? { didSet {
        if listDrop == nil { listDropOwner = nil }
        onSidebarDropPreview?(listDrop)
        updateSplitDropPreview(from: oldValue)
    } }
    @ObservationIgnored var listDropOwner: UUID?
    @ObservationIgnored var completedExternalDrop: SidebarExternalDropSessionID?
    @ObservationIgnored var onExternalSidebarTabsCreated: (([UUID]) -> Void)?
    var splitDropPreviewReadyID: UUID?
    var dragLandingIDs: Set<UUID> = []
    @ObservationIgnored var dragLandingOwner: UUID?

    private func splitTarget(in drop: SidebarListDrop?) -> UUID? {
        guard case .split(let id, _)? = drop?.target else { return nil }
        return id
    }

    private func updateSplitDropPreview(from old: SidebarListDrop?) {
        let previous = splitTarget(in: old), next = splitTarget(in: listDrop)
        guard previous != next else { return }
        // A drop target is entered after 0.2 s and exited after 0.01 s; entering
        // rechecks that the row is still the target.
        if let previous {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in
                guard let self, self.splitDropPreviewReadyID == previous else { return }
                self.splitDropPreviewReadyID = nil
            }
        }
        if let next {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self, self.draggingID != nil, self.splitTarget(in: self.listDrop) == next else { return }
                self.splitDropPreviewReadyID = next
            }
        }
    }
    /// Row and section frames in the list's coordinate space, for hit-testing drags.
    @ObservationIgnored var rowFrames: [UUID: CGRect] = [:] { didSet { rowFramesGeneration &+= 1 } }
    /// Changes with every rowFrames write; keys the drop resolver's row table.
    @ObservationIgnored private(set) var rowFramesGeneration = 0
    @ObservationIgnored let dropRowCache = SidebarListDropRowCache()
    /// Retained while a Space's UI is unmounted; model/selection stay in the store.
    @ObservationIgnored var spaceScrollOffsets: [UUID: CGFloat] = [:]
    func navState(for id: UUID) -> TabNavState { navStates[id] ?? TabNavState() }

    /// The sidebar row an item selects as. Arc's tablist outline item for a
    /// split is the split itself (TablistItem.sidebarItem(id, .splitView)),
    /// so a pane picks, anchors and drags as its split row.
    func selectionRowID(for id: UUID, in store: SidebarStore) -> UUID {
        if let parent = store.item(id)?.parentID, store.item(parent)?.isSplit == true { return parent }
        return id
    }

    /// Rows that can be picked, in the focused Space's displayed order, and
    /// the section of each (pinned rows come before Arc's New Tab row).
    /// Folder rows are list rows like the others: Arc keeps them in a multi-row
    /// selection and only empties a selection that is a lone folder.
    private func selectionOrder(in store: SidebarStore) -> [(id: UUID, section: SidebarSection)] {
        // The same walk as SidebarListLayout's rows (and listedTabIDs), kept
        // allocation-light because drag updates ask for the group repeatedly.
        let space = store.focusedSpace
        var out: [(id: UUID, section: SidebarSection)] = []
        func walk(_ rows: [SidebarItem], _ section: SidebarSection) {
            for row in rows {
                if row.isTab || row.isSplit { out.append((row.id, section)) }
                else if row.isFolder {
                    out.append((row.id, section))
                    walk(store.listedFolderItems(row.id), section)
                }
            }
        }
        walk(store.listedPinnedItems(in: space), .pinned)
        walk(store.children(of: space.todayContainerID), .today)
        return out
    }

    /// ⌘-click toggles a row, ⇧-click adds the run of rows from the anchor;
    /// the proposal starts from the open row (Finder-style). The result is
    /// filtered and applied like Arc's list selection:
    /// - A proposal that contains the New Tab row is rejected as a whole; in the
    ///   displayed order that is any run that joins a pinned row and a Today row.
    /// - When the result is not exactly one row, the current row is added.
    /// - More than one row becomes the multi-selection; a single row other
    ///   than the current one is selected instead; otherwise picks clear.
    func pick(_ id: UUID, range: Bool, in store: SidebarStore) {
        let order = selectionOrder(in: store)
        let index = Dictionary(order.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let target = selectionRowID(for: id, in: store)
        guard let b = index[target] else { return }
        let current = store.selectedTabID.map { selectionRowID(for: $0, in: store) }.flatMap { index[$0] != nil ? $0 : nil }
        var proposal = multiSelection.isEmpty ? Set(current.map { [$0] } ?? []) : multiSelection
        var rejected = false
        if range, let anchor = (selectionAnchor.map { selectionRowID(for: $0, in: store) } ?? current),
           let a = index[anchor] {
            let run = order[min(a, b)...max(a, b)]
            rejected = run.first!.section != run.last!.section
            proposal.formUnion(run.map(\.id))
        } else {
            if proposal.contains(target) { proposal.remove(target) } else { proposal.insert(target) }
            selectionAnchor = target
        }
        var result: Set<UUID> = rejected ? [] : proposal.filter { index[$0] != nil }
        // A single remaining row that is a folder becomes empty before the current
        // row is added back.
        if result.count == 1, let only = result.first, store.item(only)?.isFolder == true { result = [] }
        if result.count != 1, let current { result.insert(current) }
        if result.count > 1 {
            multiSelection = result
        } else if let only = result.first, only != current {
            clearPicks(anchor: only)
            if let split = store.item(only)?.split {
                if let pane = split.focusTabID ?? store.item(only)?.children.first { store.selectTab(pane) }
            } else {
                store.selectTab(only)
            }
        } else if !multiSelection.isEmpty {
            multiSelection = []
        }
    }

    /// The picked rows a close or archive acts on. Folder rows join picks and
    /// drags like Arc's list rows, but what Arc does when closing a picked folder
    /// is unknown, so Crack closes only picked tabs and splits.
    func closablePicks(in store: SidebarStore) -> Set<UUID> {
        multiSelection.filter { store.item($0)?.isFolder != true }
    }

    /// The items an action on this row moves: every picked row (tabs,
    /// splits and folders), in sidebar order, when the row is one of several
    /// picks; otherwise just the row itself (a single pane drags as the pane).
    func group(for id: UUID, in store: SidebarStore) -> [UUID] {
        let row = selectionRowID(for: id, in: store)
        guard multiSelection.count > 1, multiSelection.contains(row) else { return [id] }
        // A picked folder carries its subtree, so rows under another pick
        // are not moved separately (Crack adaptation: how Arc's tablist drop
        // treats a pick together with its own ancestor is unresolved).
        return selectionOrder(in: store).map(\.id).filter { pick in
            guard multiSelection.contains(pick) else { return false }
            var parent = store.item(pick)?.parentID
            var hops = 0
            while let p = parent, hops < 64 {
                if multiSelection.contains(p), store.item(p)?.isFolder == true { return false }
                parent = store.item(p)?.parentID
                hops += 1
            }
            return true
        }
    }

    /// Every pick in sidebar order when `id` is one of several picks, else
    /// empty. Arc's multi-item menu section only offers "New Folder with N Items"
    /// for more than one item and hands the whole selection to the folder
    /// creation, folders and their own picked rows included (unlike the drag
    /// group above).
    func folderCreationPicks(for id: UUID, in store: SidebarStore) -> [UUID] {
        let row = selectionRowID(for: id, in: store)
        guard multiSelection.count > 1, multiSelection.contains(row) else { return [] }
        return orderedPicks(in: store)
    }

    /// The picks in sidebar row order; picks the walk does not list follow.
    func orderedPicks(in store: SidebarStore) -> [UUID] {
        let listed = selectionOrder(in: store).map(\.id).filter { multiSelection.contains($0) }
        let rest = multiSelection.subtracting(listed).filter { store.item($0) != nil }
        return listed + rest.sorted { $0.uuidString < $1.uuidString }
    }

    /// Arc's untitled folder creations (new sublist, new list, the plus menu and
    /// folder from items with no title) all scroll to the new row, then start
    /// editing it after 0.1 s. The edit only starts while the folder is still in
    /// the window's focused Space.
    func revealNewFolderForRename(_ folderID: UUID, in store: SidebarStore, window: NSWindow?) {
        guard let spaceID = store.spaceID(ofItem: folderID) else { return }
        store.scrollToHighlightedSidebarItem(folderID)
        beginFolderRenameAfterInsertion(folderID) { [weak store, weak window] in
            guard let store, let window, window.isVisible, window.acceptsFirstMouseWithinBrowserWindowFamily else {
                return false
            }
            return store.focusedSpaceID == spaceID && store.spaceID(ofItem: folderID) == spaceID
        }
    }

    /// The identity a drag from `id` carries: its split row when that row is
    /// one of several picks, so the drag moves the picked group.
    func dragSourceID(for id: UUID, in store: SidebarStore) -> UUID {
        let row = selectionRowID(for: id, in: store)
        return multiSelection.count > 1 && multiSelection.contains(row) ? row : id
    }

    /// The items of the window's active sidebar-item drag (Arc
    /// WindowSidebarItemDragState.draggingItemIDs); empty when none.
    func sidebarDraggedItemIDs(in store: SidebarStore) -> [UUID] {
        draggingID.map { group(for: $0, in: store) } ?? []
    }

    func clearPicks(anchor: UUID? = nil) {
        if !multiSelection.isEmpty { multiSelection = [] }
        selectionAnchor = anchor
    }
}



struct TabNavState: Equatable {
    var canGoBack = false
    var canGoForward = false
    var isLoading = false
    var themeColor = ""
}

/// Things the sidebar needs AppKit to do.
@MainActor
final class SidebarActions {
    var openCommandBar: (CommandBarMode) -> Void = { _ in }
    /// Closing a tab or a split asks its pages first; see closeWhenPagesAgree.
    var closeTab: (UUID) -> Void = { _ in }
    var closeSplitGroup: (UUID) -> Void = { _ in }
    /// Ask the pages of these sidebar items whether they may close (a page
    /// with a beforeunload handler asks the user), then call the closure once
    /// with the items whose pages all agreed.
    var closeWhenPagesAgree: ([UUID], @escaping ([UUID]) -> Void) -> Void = { ids, close in close(ids) }
    var goBack: () -> Void = {}
    var goForward: () -> Void = {}
    var reload: () -> Void = {}
    var editSpace: (Space?) -> Void = { _ in }
    /// The dock plus button sends its action on mouse down (Arc
    /// TranslucentButton.sendActionOnMouseDown); the event drives the menu's
    /// press tracking. Accessibility presses pass nil.
    var plusButtonMouseDown: (NSView, NSEvent?) -> Void = { _, _ in }
    /// The narrow header's More button also acts on mouse down. Its menu opens
    /// without press tracking, so the event is not used.
    var moreButtonMouseDown: (NSView) -> Void = { _ in }
    var completeSpaceCreation: () -> Void = {}
    var cancelSpaceCreation: () -> Void = {}
    var selectSpaceCreation: () -> Void = {}
    var moveToNewSpace: ([UUID]) -> Void = { _ in }
    var toggleSidebar: () -> Void = {}
    var showArchive: () -> Void = {}
    var showLibrary: () -> Void = {}
    var showDownloads: () -> Void = {}
    /// Resolve this window's actual WebContent binding rather than the
    /// persisted live-page mirror on an unloaded sidebar item.
    var tabDisplayTitle: (SidebarItem) -> String = { $0.sidebarDisplayTitle(livePage: nil) }
    /// The same title for a sidebar row. It does not register the window's
    /// loadedTabIDs: the row observes its own SidebarRowState.isLoaded.
    var rowTabDisplayTitle: (SidebarItem) -> String = { $0.sidebarDisplayTitle(livePage: nil) }
    var editPinnedPage: (UUID) -> Void = { _ in }
    /// Favorite ▸ Rename…: Arc selects the favorite, then shows the Rename Tab…
    /// sheet.
    var renameFavorite: (UUID) -> Void = { _ in }
    /// Folder ▸ Delete: Arc asks first for folders that hold pages. Without a
    /// window to ask in, the folder goes at once.
    var deleteFolder: (UUID) -> Void = { _ in }
    var resetPinnedTab: (UUID) -> Void = { _ in }
    /// Arc's context action validates the existing page URL, independently of
    /// whether this row is the selected tab.
    var canReplacePinnedTab: (UUID) -> Bool = { _ in false }
    var replacePinnedTab: (UUID) -> Void = { _ in }
    var separateCurrentPageFromPinned: (UUID) -> Void = { _ in }
    /// A sidebar Option-click: show the row as the last pane of the current
    /// content (Arc disposition splitView(newPane(.last))).
    var openInSplitAsLastPane: (UUID) -> Void = { _ in }
    var favoriteMouseDown: (UUID, NSEvent) -> Bool = { _, _ in false }
    var openURL: (String) -> Void = { _ in }
    var performAction: (String) -> Void = { _ in }
    var isCommandEnabled: (String, UUID?) -> Bool = { _, _ in false }
    var captureFullPage: () -> Void = {}
    var showToolbar: () -> Void = {}
    /// Double-click on an empty part of the header strip (sidebar title row or toolbar).
    var titleBarDoubleClick: () -> Void = {}
    /// Split view: make a pane the focused one (its toolbar acts on it).
    var focusPane: (UUID) -> Void = { _ in }
    /// Split view: close one pane (Arc: "Close this Split Pane").
    var closePane: (UUID) -> Void = { _ in }
    /// Split view: move a pane out into its own tab (Arc: "Separate Tab from Split").
    var separatePane: (UUID) -> Void = { _ in }
    /// Split view: pane-level navigation (goBack/goForward/reload by tab).
    var paneNavigate: (UUID, String) -> Void = { _, _ in }
    /// Split view: open the command bar for one pane (edit its URL / fill an empty pane).
    var editPaneURL: (UUID) -> Void = { _ in }
    /// ContentPanel controls act on the pane whose toolbar received the click.
    var paneToolbarAction: (UUID?, String) -> Void = { _, _ in }
    var focusDeveloperURL: (UUID?, UUID, Bool) -> Void = { _, _, _ in }
    var editDeveloperURL: (UUID?, String, NSRange, Bool) -> Void = { _, _, _, _ in }
    /// Pinned extension in the sidebar URL pill, anchored below that pill.
    var runExtension: (String) -> Void = { _ in }
    /// The page whose extension action icons a bar shows (Arc's ToolbarAction.Key
    /// browser): the given pane's tab, or the window's current page for nil.
    var pageBrowser: (UUID?) -> CrackBrowser? = { _ in nil }
    /// Site Control Center button in the sidebar URL pill.
    var showExtensionsMenu: () -> Void = {}
}

private struct SidebarActionsKey: EnvironmentKey {
    @MainActor static var defaultValue: SidebarActions { SidebarActions() }
}

extension EnvironmentValues {
    var sidebarActions: SidebarActions {
        get { self[SidebarActionsKey.self] }
        set { self[SidebarActionsKey.self] = newValue }
    }
}
