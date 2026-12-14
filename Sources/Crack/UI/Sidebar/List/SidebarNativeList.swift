import AppKit
import ObjectiveC
import Observation
import SwiftUI

enum SidebarOverflowDirection: Equatable {
    case up, down

    static func forRow(_ row: CGRect, in viewport: CGRect) -> Self? {
        guard !viewport.isEmpty, !viewport.isInfinite,
              [viewport.minX, viewport.minY, viewport.width, viewport.height].allSatisfy(\.isFinite)
        else { return nil }
        // Arc compares the native row's edges with an inclusive 30% threshold.
        let threshold = row.height * 0.3
        if row.maxY - viewport.minY <= threshold { return .up }
        if row.minY - viewport.minY + threshold >= viewport.height { return .down }
        return nil
    }
}

@MainActor @Observable final class SidebarOverflowInteraction {
    private(set) var pressed = false

    func setPressed(_ pressed: Bool) {
        withAnimation(.spring(response: 0.15, dampingFraction: 0.95, blendDuration: 0)) {
            self.pressed = pressed
        }
    }
}

/// Crack's rendered snapshot includes section spacers as leaves. Arc's diffable
/// outline also owns row insertion/removal; SwiftUI only supplies cell content.
struct SidebarNativeListEntry {
    enum ID: Hashable {
        case item(UUID), top, separator, newTab
    }
    let id: ID
    let row: SidebarListLayout.Row?
    let height: CGFloat

    /// What a hosted row renders from this entry. The row's y position is
    /// excluded: it moves on insertions above without changing the content.
    struct RenderKey: Equatable {
        let id: ID
        let item: SidebarItem?
        let depth: Int
        let section: SidebarSection?
        let height: CGFloat
    }
    var renderKey: RenderKey { RenderKey(id: id, item: row?.item, depth: row?.depth ?? 0, section: row?.section, height: height) }
    /// The native row rect height: the cell plus the outline's intercell spacing.
    var nativeRowHeight: CGFloat { height + CrackMetrics.rowSpacing }

    /// Row heights exclude the outline's native 1 pt intercell spacing, so a
    /// row keeps its height when it stops being the last row of a section:
    /// header 2, New Tab 40, ordinary divider 16; sidebar cells 40.
    static func snapshot(_ layout: SidebarListLayout) -> [Self] {
        var entries = [Self(id: .top, row: nil, height: 2)]
        for row in layout.rows where row.section == .pinned {
            entries.append(Self(id: .item(row.id), row: row, height: CrackMetrics.rowHeight))
        }
        if layout.hasSectionSeparator {
            entries.append(Self(id: .separator, row: nil, height: 16))
        }
        entries.append(Self(id: .newTab, row: nil, height: CrackMetrics.rowHeight))
        for row in layout.rows where row.section == .today {
            entries.append(Self(id: .item(row.id), row: row, height: CrackMetrics.rowHeight))
        }
        return entries
    }
}

struct SidebarNativeList: NSViewRepresentable {
    struct OverflowIndicator {
        let selectedID: UUID
        let rowID: UUID
        let makeView: (SidebarOverflowDirection, SidebarOverflowInteraction) -> AnyView
    }

    let layout: SidebarListLayout
    let delegate: SidebarListDropDelegate
    let actions: SidebarActions
    let reveal: SidebarScrollToItemRequest?
    let draggingID: UUID?
    let renamingID: UUID?
    var attention: SidebarItemAttentionRequest? = nil
    var dropHighlightColor: NSColor? = nil
    var overflowIndicator: OverflowIndicator? = nil
    /// Identifies everything the content closure captures besides the entry
    /// (for example the Space palette). A change rebinds every hosted row.
    var contentKey: String = ""
    /// AppKit cells for the entries the provider accepts; nil hosts every
    /// entry in SwiftUI.
    var cells: (any SidebarNativeCellProvider)? = nil
    /// Picked-group drag support supplied by the page (see Coordinator.groupDrag).
    var groupDrag: SidebarNativeGroupDragSource? = nil
    let content: (SidebarNativeListEntry) -> AnyView
    let decoration: (SidebarListLayout) -> AnyView
    let onViewport: (CGFloat, Bool, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SidebarNativeListContainer {
        let scroll = SidebarListScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = false
        // Arc's TablistView uses a small, trackless AppKit scroller.
        let scroller = SidebarNativeScroller()
        scroller.controlSize = .small
        scroll.verticalScroller = scroller
        scroll.scrollerStyle = .overlay
        scroll.hasVerticalScroller = !ProcessInfo.processInfo.arguments.contains("--sidebar-scrollbar-off")
        scroll.autohidesScrollers = true
        scroll.contentView.postsBoundsChangedNotifications = true
        let outline = context.coordinator.outline
        scroll.documentView = outline
        let container = SidebarNativeListContainer(scroll: scroll)
        context.coordinator.observe(scroll)
        context.coordinator.prepareInitial(self, scroll: scroll, environment: context.environment)
        return container
    }

    func updateNSView(_ container: SidebarNativeListContainer, context: Context) {
        context.coordinator.update(self, scroll: container.scroll, environment: context.environment)
    }

    static func dismantleNSView(_ container: SidebarNativeListContainer, coordinator: Coordinator) {
        coordinator.invalidate()
    }

    @MainActor final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        final class Node: NSObject {
            var entry: SidebarNativeListEntry
            weak var parent: Node?
            var children: [Node] = []
            init(_ entry: SidebarNativeListEntry) { self.entry = entry }
        }

        let outline = SidebarNativeOutlineView()
        let dropView = SidebarListDropView()
        private let decorations = NSHostingView(rootView: AnyView(EmptyView()))
        private var nodes: [Node] = []
        private var roots: [Node] = []
        private var transientPeekedChildren: [UUID: [UUID]] = [:]
        private var folderCollapses: [UUID: UUID] = [:]
        private var hosts: [SidebarNativeListEntry.ID: any SidebarNativeRowView] = [:]
        // Detached row hosts, oldest first. Arc's tablist dequeues cells with
        // makeViewWithIdentifier and rebinds them (row-reuse finding). Crack
        // keeps each NSHostingView, its SwiftUI graph and its AppKit subviews
        // alive and rebinds the root instead of building a new row per item.
        // The same item is preferred, so scroll reversal needs no rebind.
        private var reusableHosts: [any SidebarNativeRowView] = []
        private static let reusableHostLimit = 64
        private var contentRevision = 0
        private var lastContentKey: String?
        private var configuration: SidebarNativeList?
        private var environment = EnvironmentValues()
        private var observers: [NSObjectProtocol] = []
        private var lastReveal: UUID?
        private var initialized = false
        private var viewportScheduled = false
        private var publishedFrameWidth: CGFloat?
        private var applying = false
        private var snapshotRevision = 0
        /// SidebarListLayoutCache serial of the snapshot the outline shows.
        private var appliedLayoutSerial: Int?
        private var pendingConfiguration: SidebarNativeList?
        private var pendingEnvironment: EnvironmentValues?
        private weak var pendingScroll: NSScrollView?
        private var updateScheduled = false
        private var invalidated = false
        private var hostPruneScheduled = false
        private weak var overflowNode: Node?
        private var overflowHost: SidebarOverflowHostingView?
        private var overflowEdge: NSLayoutConstraint?
        private var overflowDirection: SidebarOverflowDirection?
        private var overflowContentChanged = false

        override init() {
            super.init()
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sidebar"))
            column.resizingMask = .autoresizingMask
            outline.addTableColumn(column)
            outline.headerView = nil
            outline.outlineTableColumn = column
            // Arc disables automatic outline-column growth before applying
            // indentation. Otherwise AppKit widens the document by one level
            // on nested updates and clips the native marker's trailing cap.
            outline.autoresizesOutlineColumn = false
            outline.allowsColumnResizing = false
            // Arc's list indents 16 points per level. AppKit derives insertion feedback
            // from the destination parent's native level and this spacing.
            outline.indentationPerLevel = 16
            // Arc's baseline estimate; delegate heights still define rows.
            outline.rowHeight = 5
            // Arc's list uses an intercell spacing of (0, 1). Folding this spacing
            // into position-dependent row heights made a folder that stopped
            // being its section's last row change height mid-expansion; the
            // resulting noteHeightOfRows ended AppKit's slide-down early.
            outline.intercellSpacing = NSSize(width: 0, height: CrackMetrics.rowSpacing)
            outline.backgroundColor = .clear
            outline.style = .plain
            outline.selectionHighlightStyle = .none
            outline.focusRingType = .none
            outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            outline.dataSource = self
            outline.delegate = self
            outline.autoresizingMask = [.width]
            outline.onLayout = { [weak self] in self?.updateGeometry() }
            outline.groupDrag = { [weak self] id, source in self?.groupDrag(from: id, source: source) }
            outline.addSubview(decorations, positioned: .below, relativeTo: nil)
            outline.addSubview(dropView, positioned: .above, relativeTo: nil)
            outline.registerForDraggedTypes(dropView.registeredDraggedTypes)
            dropView.nativeOutline = outline
            dropView.onNativeMarkerUpdate = { [weak self] in
                guard let self, !self.dropView.isExternalDrag else { return }
                _ = self.updateNativeDropMarker()
            }
            dropView.onNativeExternalViewportUpdate = { [weak self] in
                self?.updateExternalDropAfterScroll(at: $0) ?? false
            }
        }

        func observe(_ scroll: NSScrollView) {
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSView.boundsDidChangeNotification,
                object: scroll.contentView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.clipBoundsChanged() }
                })
            // Arc also refreshes viewport-derived controls on outline frame changes.
            outline.postsFrameChangedNotifications = true
            observers.append(center.addObserver(forName: NSView.frameDidChangeNotification,
                object: outline, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateGeometry() }
                })
        }

        private func clipBoundsChanged() {
            updateGeometry()
            dropView.clipBoundsDidChange()
        }

        func stopObserving() {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
        }

        func update(_ value: SidebarNativeList, scroll: NSScrollView, environment: EnvironmentValues) {
            guard !invalidated else { return }
            pendingConfiguration = value
            pendingEnvironment = environment
            pendingScroll = scroll
            scheduleUpdate()
        }

        /// A newly mounted Space must have its first nonanimated snapshot
        /// before its scroll view is published. Initial creation can itself be
        /// requested from willSet, so only prepare a coherent model here.
        func prepareInitial(_ value: SidebarNativeList, scroll: NSScrollView, environment: EnvironmentValues) {
            update(value, scroll: scroll, environment: environment)
            guard !initialized, !applying, initialModelIsCoherent(for: value) else { return }
            autoreleasepool { applyPendingUpdate(initialModelValidated: true) }
        }

        private func initialModelIsCoherent(for value: SidebarNativeList) -> Bool {
            let store = value.delegate.store
            let coherent = store.hasCoherentItemTree()
            guard coherent else { return false }
            guard let space = store.space(value.delegate.space.id) else { return false }
            let layout = SidebarListLayout.cached(space: space, store: store,
                                                  draggedItemIDs: value.delegate.ui.sidebarDraggedItemIDs(in: store))
            let ids = SidebarNativeListEntry.snapshot(layout).map(\.id)
            return Set(ids).count == ids.count
        }

        private func scheduleUpdate() {
            guard !invalidated, !updateScheduled else { return }
            updateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.invalidated else { return }
                self.updateScheduled = false
                autoreleasepool { self.applyPendingUpdate() }
            }
        }

        private func applyPendingUpdate(initialModelValidated: Bool = false) {
            guard !applying else { scheduleUpdate(); return }
            guard let pending = pendingConfiguration, let environment = pendingEnvironment,
                  let scroll = pendingScroll else { return }
            guard initialized || initialModelValidated || initialModelIsCoherent(for: pending) else { return }
            pendingConfiguration = nil
            pendingEnvironment = nil
            pendingScroll = nil
            guard let space = pending.delegate.store.space(pending.delegate.space.id) else { return }
            // Observation can deliver updateNSView synchronously from willSet,
            // halfway through a tree move: a peeked source still exposes the
            // item while the destination's children already contain it. Apply
            // once the model mutation has returned, rebuilding from the store
            // instead of replaying that captured, possibly duplicate snapshot.
            let layoutEntry = SidebarListLayoutCache.layout(space: space, store: pending.delegate.store,
                draggedItemIDs: pending.delegate.ui.sidebarDraggedItemIDs(in: pending.delegate.store))
            let layout = layoutEntry.layout
            let value = SidebarNativeList(layout: layout,
                delegate: SidebarListDropDelegate(space: space, store: pending.delegate.store,
                    ui: pending.delegate.ui, autoscroller: pending.delegate.autoscroller),
                actions: pending.actions,
                reveal: pending.reveal, draggingID: pending.delegate.ui.draggingID, renamingID: pending.renamingID,
                attention: pending.delegate.store.sidebarItemAttentionRequest,
                dropHighlightColor: pending.dropHighlightColor, overflowIndicator: pending.overflowIndicator,
                contentKey: pending.contentKey, cells: pending.cells, groupDrag: pending.groupDrag,
                content: pending.content,
                decoration: pending.decoration, onViewport: pending.onViewport)
            applying = true
            defer {
                applying = false
                // Drag/rename can end without a viewport or attachment change.
                // Reconcile that state at the completed batch boundary too.
                pruneHosts()
                publishedFrameWidth = nil
                updateGeometry()
                if pendingConfiguration != nil { scheduleUpdate() }
            }
            // Arc's diffable outline reconfigures only changed cells. Rebind
            // every hosted row only when captured content inputs or the row-
            // relevant environment changed; otherwise only rows whose entry
            // changed. Pooled hosts keep their old revision and are rebound.
            let contentKey = value.contentKey + "|" + Self.environmentFingerprint(environment)
            if contentKey != lastContentKey {
                lastContentKey = contentKey
                contentRevision += 1
            }
            configuration = value
            outline.dropHighlightColor = value.dropHighlightColor
            self.environment = environment
            dropView.delegate = value.delegate
            value.delegate.autoscroller.anchor = dropView
            value.delegate.autoscroller.onScroll = { [weak dropView] in dropView?.updateAfterScroll() }
            let controller = SpaceActionsButton.Coordinator(store: value.delegate.store, spaceID: value.delegate.space.id)
            controller.manageSpaces = value.actions.showArchive
            controller.sidebarUI = value.delegate.ui
            outline.contextMenuController = controller
            decorations.rootView = AnyView(value.decoration(layout).environment(\.self, environment).focusEffectDisabled())

            // The outline already shows this exact layout (same cache serial)
            // and no folder transition keeps transient rows: every projected
            // entry, parent and height is unchanged, so skip the O(rows)
            // projection and diff. Crack performance adaptation; a focus or
            // selection change re-renders a Space page without changing its
            // rows. Overflow, folder state and host rebinding still update.
            let unchangedSnapshot = initialized && appliedLayoutSerial == layoutEntry.serial
                && transientPeekedChildren.isEmpty && folderCollapses.isEmpty
            var oldByID: [SidebarNativeListEntry.ID: Node] = [:]
            var target = nodes
            var oldIDs: [SidebarNativeListEntry.ID] = [], newIDs: [SidebarNativeListEntry.ID] = []
            var targetParents: [SidebarNativeListEntry.ID: Node] = [:]
            var hierarchyChanged = false
            var changedHeights: [Node] = []
            if unchangedSnapshot {
                overflowNode = value.overflowIndicator.flatMap { indicator in
                    nodes.first { $0.entry.id == .item(indicator.rowID) }
                }
            } else {
                let entries = projectedEntries(for: value)
                oldByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.entry.id, $0) })
                let oldHeights = Dictionary(uniqueKeysWithValues: nodes.map { ($0.entry.id, $0.entry.height) })
                target = entries.map { entry -> Node in
                    if let existing = oldByID[entry.id] { existing.entry = entry; return existing }
                    return Node(entry)
                }
                overflowNode = value.overflowIndicator.flatMap { indicator in
                    target.first { $0.entry.id == .item(indicator.rowID) }
                }
                oldIDs = nodes.map { $0.entry.id }
                newIDs = target.map { $0.entry.id }
                targetParents = projectedParents(for: target)
                hierarchyChanged = target.contains { node in
                    node.parent?.entry.id != targetParents[node.entry.id]?.entry.id
                }
                changedHeights = target.filter {
                    guard let old = oldHeights[$0.entry.id] else { return false }
                    return old != $0.entry.height
                }
            }
            overflowContentChanged = true
            let animatesExpansion = initialized && outline.window?.occlusionState.contains(.visible) == true
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if !initialized {
                nodes = target
                roots = []
                for node in target {
                    let parent = targetParents[node.entry.id]
                    node.parent = parent
                    if let parent { parent.children.append(node) }
                    else { roots.append(node) }
                }
                outline.reloadData()
                initialized = true
            } else if !unchangedSnapshot && (oldIDs != newIDs || hierarchyChanged) {
                // Only removals are counted; two or more removals slide up. Insertions fade.
                // The native update duration is 0.12 seconds.
                let changes = newIDs.difference(from: oldIDs).inferringMoves()
                let removalCount = changes.reduce(0) { count, change in
                    if case .remove(_, _, nil) = change { return count + 1 }
                    return count
                }
                let options: NSTableView.AnimationOptions = removalCount < 2 ? [.effectFade] : [.effectFade, .slideUp]
                let priorDocumentHeight = outline.frame.height
                snapshotRevision += 1
                let revision = snapshotRevision
                NSAnimationContext.runAnimationGroup { animation in
                    animation.duration = 0.12
                    outline.beginUpdates()
                    let wanted = Set(newIDs)
                    let oldParents = Dictionary(uniqueKeysWithValues: nodes.compactMap { node in
                        node.parent.map { (node.entry.id, $0.entry.id) }
                    })
                    // Remove obsolete leaf subtrees before inserting their
                    // replacements. Otherwise [oldTab, sibling] becomes
                    // [newSplit, oldTab, sibling], then explicitly moves the
                    // untouched sibling over oldTab before removing oldTab.
                    // That redundant move also asks AppKit to recycle/render
                    // both old native surfaces through the same row slot.
                    // Keep obsolete ancestors of surviving rows until those
                    // rows have moved, preserving their native host identity.
                    let retainedBeforePlacement = SidebarNativeSnapshotRetirement.retainingAncestors(
                        of: wanted, parents: oldParents)
                    removeUnwantedNodes(from: nil, keeping: retainedBeforePlacement, animation: options)
                    var targetIndices: [SidebarNativeListEntry.ID: Int] = [:]
                    var rootIndex = 0
                    // Parents precede children in the projected snapshot.
                    // Reparent surviving children before deleting their old
                    // parent, keeping their native row/drag host identity.
                    for node in target {
                        let parent = targetParents[node.entry.id]
                        let index: Int
                        if let parent {
                            index = targetIndices[parent.entry.id, default: 0]
                            targetIndices[parent.entry.id] = index + 1
                        } else {
                            index = rootIndex
                            rootIndex += 1
                        }
                        if oldByID[node.entry.id] != nil {
                            let oldParent = node.parent
                            guard let previous = siblings(of: oldParent).firstIndex(where: { $0 === node }) else { continue }
                            if oldParent === parent, previous == index { continue }
                            removeNode(at: previous, from: oldParent)
                            insertNode(node, at: index, into: parent)
                            outline.moveItem(at: previous, inParent: oldParent, to: index, inParent: parent)
                        } else {
                            insertNode(node, at: index, into: parent)
                            outline.insertItems(at: IndexSet(integer: index), inParent: parent, withAnimation: .effectFade)
                        }
                    }
                    removeUnwantedNodes(from: nil, keeping: wanted, animation: options)
                    nodes = target
                    outline.endUpdates()
                } completionHandler: { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, !self.invalidated, self.snapshotRevision == revision else { return }
                        // Reconcile only the latest completed snapshot, never
                        // an interrupted animation's old document geometry.
                        self.reconcileDocumentExtent(previousHeight: priorDocumentHeight)
                    }
                }
            }
            reconcileFolderExpansion(in: value, animated: animatesExpansion)
            // Projection can leave transient rows behind (peeked children of
            // a collapsing folder); only a clean projection is reusable.
            appliedLayoutSerial = transientPeekedChildren.isEmpty && folderCollapses.isEmpty ? layoutEntry.serial : nil
            let heightRows = IndexSet(changedHeights.map { outline.row(forItem: $0) }.filter { $0 >= 0 })
            if !heightRows.isEmpty { outline.noteHeightOfRows(withIndexesChanged: heightRows) }
            // Existing hosting roots retain their SwiftUI state and native drag
            // source identity while the outline moves the surrounding row view.
            var remountedRows = IndexSet()
            for node in nodes {
                guard let host = hosts[node.entry.id] else { continue }
                if host.reuseKind != rowKind(for: node.entry) {
                    // The cell mode changed: AppKit must request a new view.
                    let row = outline.row(forItem: node)
                    if row >= 0 { remountedRows.insert(row) }
                } else if host.needsRebind(to: node.entry, revision: contentRevision) {
                    bind(host, to: node.entry, rebinding: false)
                }
            }
            if !remountedRows.isEmpty {
                outline.reloadData(forRowIndexes: remountedRows, columnIndexes: IndexSet(integer: 0))
            }
            // AppKit adds/recycles row views during snapshot updates.
            outline.addSubview(decorations, positioned: .below, relativeTo: nil)
            outline.addSubview(dropView, positioned: .above, relativeTo: nil)
            if outline.frame.width != scroll.contentSize.width {
                outline.frame.size.width = scroll.contentSize.width
            }
            outline.layoutSubtreeIfNeeded()
        }

        private func projectedEntries(for value: SidebarNativeList) -> [SidebarNativeListEntry] {
            let store = value.delegate.store
            let visible = SidebarNativeListEntry.snapshot(value.layout)
            let visibleByID = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
            var entries: [SidebarNativeListEntry] = []
            var projectedFolders: Set<UUID> = []
            func append(_ entry: SidebarNativeListEntry) {
                entries.append(entry)
                guard let row = entry.row, row.item.isFolder else { return }
                projectedFolders.insert(row.id)
                let children: [SidebarItem]
                if store.isPeeked(row.id) {
                    children = store.listedFolderItems(row.id)
                    transientPeekedChildren[row.id] = children.map(\.id)
                } else if !store.isExpanded(row.id), let peeked = transientPeekedChildren[row.id] {
                    children = peeked.compactMap { store.item($0) }.filter { store.isDescendant($0.id, of: row.id) }
                } else {
                    children = store.children(of: row.id)
                    transientPeekedChildren[row.id] = nil
                }
                for item in children {
                    append(visibleByID[.item(item.id)] ?? SidebarNativeListEntry(id: .item(item.id),
                        row: .init(item: item, depth: row.depth + 1, section: row.section, y: 0),
                        height: CrackMetrics.rowHeight))
                }
            }
            for entry in visible where entry.row?.depth ?? 0 == 0 { append(entry) }
            transientPeekedChildren = transientPeekedChildren.filter { projectedFolders.contains($0.key) }
            folderCollapses = folderCollapses.filter { projectedFolders.contains($0.key) }
            return entries
        }

        private func reconcileFolderExpansion(in value: SidebarNativeList, animated: Bool) {
            let store = value.delegate.store
            var collapsedWithoutAnimation = false
            let priorDocumentHeight = outline.frame.height
            // Arc applies the diff to the full outline first, then expands or
            // collapses the surviving folder via AppKit's animator.
            for node in nodes {
                guard let row = node.entry.row, row.item.isFolder else { continue }
                let expanded = store.isExpanded(row.id)
                let isExpanded = outline.isItemExpanded(node)
                if expanded {
                    folderCollapses[row.id] = nil
                    guard !isExpanded, !node.children.isEmpty else { continue }
                    if animated, outline.row(forItem: node) >= 0 {
                        outline.animator().expandItem(node)
                    } else {
                        outline.expandItem(node)
                    }
                } else if isExpanded, animated, outline.row(forItem: node) >= 0 {
                    let id = row.id
                    let token = UUID()
                    folderCollapses[id] = token
                    NSAnimationContext.runAnimationGroup { _ in
                        outline.animator().collapseItem(node)
                    } completionHandler: { [weak self] in
                        MainActor.assumeIsolated {
                            self?.finishFolderCollapse(id, token: token, previousHeight: priorDocumentHeight)
                        }
                    }
                } else if folderCollapses[row.id] == nil {
                    if isExpanded {
                        if outline.row(forItem: node) >= 0 { collapsedWithoutAnimation = true }
                        outline.collapseItem(node)
                    }
                    if transientPeekedChildren[row.id] != nil { finishFolderCollapse(row.id, token: nil) }
                }
            }
            if collapsedWithoutAnimation { reconcileDocumentExtent(previousHeight: priorDocumentHeight) }
        }

        private func finishFolderCollapse(_ id: UUID, token: UUID?, previousHeight: CGFloat? = nil) {
            guard !invalidated, folderCollapses[id] == token else { return }
            folderCollapses[id] = nil
            guard let value = configuration, !value.delegate.store.isExpanded(id) else { return }
            transientPeekedChildren[id] = nil
            if pendingConfiguration == nil, let scroll = outline.enclosingScrollView {
                update(value, scroll: scroll, environment: environment)
            }
            if let previousHeight { reconcileDocumentExtent(previousHeight: previousHeight) }
        }

        private func reconcileDocumentExtent(previousHeight: CGFloat) {
            guard let scroll = outline.enclosingScrollView else { return }
            outline.noteNumberOfRowsChanged()
            outline.layoutSubtreeIfNeeded()
            // AppKit owns the destination after the document shrinks. Correct
            // an origin left below the new range before publishing the viewport.
            let clip = scroll.contentView
            outline.settleDocumentHeight(minimum: clip.bounds.height)
            let constrained = clip.constrainBoundsRect(clip.bounds).origin
            if outline.frame.height < previousHeight, constrained.y < clip.bounds.minY {
                clip.scroll(to: constrained)
                scroll.reflectScrolledClipView(clip)
            }
            updateGeometry()
        }

        /// Build the visible hierarchy from the row projection, not model
        /// parentID: a peek can expose a deep tab under its collapsed ancestor.
        private func projectedParents(for target: [Node]) -> [SidebarNativeListEntry.ID: Node] {
            var parents: [SidebarNativeListEntry.ID: Node] = [:]
            var ancestors: [Node] = []
            for node in target {
                guard let row = node.entry.row else { ancestors.removeAll(); continue }
                let depth = min(row.depth, ancestors.count)
                if depth > 0 { parents[node.entry.id] = ancestors[depth - 1] }
                ancestors = Array(ancestors.prefix(depth))
                ancestors.append(node)
            }
            return parents
        }

        private func siblings(of parent: Node?) -> [Node] { parent?.children ?? roots }

        private func removeNode(at index: Int, from parent: Node?) {
            if let parent { parent.children.remove(at: index) }
            else { roots.remove(at: index) }
        }

        private func insertNode(_ node: Node, at index: Int, into parent: Node?) {
            node.parent = parent
            if let parent { parent.children.insert(node, at: index) }
            else { roots.insert(node, at: index) }
        }

        private func removeUnwantedNodes(from parent: Node?, keeping wanted: Set<SidebarNativeListEntry.ID>,
                                         animation: NSTableView.AnimationOptions) {
            for (index, node) in siblings(of: parent).enumerated().reversed() {
                if wanted.contains(node.entry.id) {
                    removeUnwantedNodes(from: node, keeping: wanted, animation: animation)
                } else {
                    removeNode(at: index, from: parent)
                    outline.removeItems(at: IndexSet(integer: index), inParent: parent, withAnimation: animation)
                    node.parent = nil
                    node.children.removeAll()
                }
            }
        }

        func invalidate() {
            invalidated = true
            // A released Space page hands its cells to the window's pool.
            if let provider = configuration?.cells {
                for host in Array(hosts.values) + reusableHosts
                    where !(host is SidebarNativeRowHost) && !host.retainedForInteraction {
                    host.removeFromSuperview()
                    provider.recycle(host)
                }
            }
            pendingConfiguration = nil
            pendingEnvironment = nil
            pendingScroll = nil
            dropView.invalidateDestination()
            stopObserving()
            removeOverflowIndicator()
            configuration = nil
            hosts.removeAll()
            reusableHosts.removeAll()
        }

        /// The other rows of a picked group for a drag that starts on `id`, in
        /// sidebar order. Arc's list uses NSOutlineView's own drag: one dragging item
        /// per selected row and, when the drag begins, the stack dragging formation
        /// with the pressed row as leader. Each item starts at its own row (offscreen
        /// rows included) and draws lazily.
        func groupDrag(from id: UUID, source: NSView) -> SidebarGroupDrag? {
            guard let support = configuration?.groupDrag, let group = support.group(id),
                  group.members.count > 1 else { return nil }
            var byID: [UUID: Node] = [:]
            for node in nodes { if case .item(let itemID) = node.entry.id { byID[itemID] = node } }
            func item(_ member: UUID) -> SidebarGroupDrag.Item? {
                guard let node = byID[member], let row = node.entry.row, case let index = outline.row(forItem: node),
                      index >= 0 else { return nil }
                let frame = support.contentRect(row, outline.rect(ofRow: index))
                return .init(id: member, frame: source.convert(frame, from: outline),
                             image: { [environment] in support.image(row, frame.size, environment) })
            }
            // A pane of a picked split leads as its whole split row.
            let leader = group.leaderID != id ? item(group.leaderID) : nil
            let others = group.members.filter { $0 != group.leaderID }.compactMap(item)
            return SidebarGroupDrag(leaderID: group.leaderID, leader: leader, others: others)
        }

        private func updateGeometry() {
            guard !invalidated, !applying, let value = configuration, let scroll = outline.enclosingScrollView else { return }
            let bounds = outline.bounds
            if decorations.frame != bounds { decorations.frame = bounds }
            if dropView.frame != bounds { dropView.frame = bounds }
            // Drag targets use document coordinates. Moving the clip view
            // does not change them, even during elastic or momentum scrolling.
            if publishedFrameWidth != bounds.width {
                publishedFrameWidth = bounds.width
                value.layout.publishFrames(space: value.delegate.space, width: bounds.width, ui: value.delegate.ui)
            }
            guard !viewportScheduled else { return }
            viewportScheduled = true
            DispatchQueue.main.async { [weak self, weak scroll] in
                guard let self, !self.invalidated, let scroll, let value = self.configuration else { return }
                self.viewportScheduled = false
                guard scroll.contentSize.height > 0 else { return }
                let store = value.delegate.store
                if let request = value.reveal, request.spaceID == value.delegate.space.id,
                   request.date.timeIntervalSinceNow > -2,
                   request.id != self.lastReveal,
                   request.itemID != value.attention?.itemID || store.sidebarScrollToItemRequest?.id == request.id,
                   let node = self.nodes.first(where: { $0.entry.id == .item(request.itemID) }),
                   case let row = self.outline.row(forItem: node), row >= 0 {
                    self.scrollRowToVisible(row)
                    self.lastReveal = request.id
                    store.consumeSidebarScrollRequest(request.id)
                }
                if let request = value.attention, request.spaceID == value.delegate.space.id,
                   request == store.sidebarItemAttentionRequest {
                    if store.spaceID(ofItem: request.itemID) != request.spaceID {
                        store.finishSidebarItemAttention(request.itemID, requestID: request.id)
                    } else if let host = self.hosts[.item(request.itemID)], host.window != nil {
                        host.drawItemAttention(request) { [weak store] finished in
                            store?.finishSidebarItemAttention(request.itemID, requestID: finished ? nil : request.id)
                        }
                    }
                }
                let visible = scroll.contentView.bounds
                self.updateOverflowIndicator(in: scroll, viewport: visible)
                value.delegate.ui.spaceScrollOffsets[value.delegate.space.id] = max(0, visible.minY)
                value.delegate.ui.rowHover.geometryDidChange()
                value.onViewport(visible.height, visible.minY > 0.5,
                                 visible.maxY < self.outline.bounds.height - 0.5)
                self.pruneHosts()
            }
        }

        private func updateOverflowIndicator(in scroll: NSScrollView, viewport: CGRect) {
            guard let value = configuration, let indicator = value.overflowIndicator,
                  let container = scroll.superview as? SidebarNativeListContainer,
                  let row = overflowRow(for: indicator, in: value),
                  !outline.visibleRect.isEmpty,
                  let direction = SidebarOverflowDirection.forRow(outline.rect(ofRow: row), in: viewport)
            else { removeOverflowIndicator(); return }

            guard overflowContentChanged || overflowDirection != direction || overflowHost == nil else { return }
            overflowContentChanged = false
            let host: SidebarOverflowHostingView
            if let existing = overflowHost {
                host = existing
            } else {
                host = SidebarOverflowHostingView(rootView: AnyView(EmptyView()))
                host.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(host, positioned: .above, relativeTo: scroll)
                NSLayoutConstraint.activate([
                    host.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                    host.widthAnchor.constraint(equalToConstant: 40),
                    host.heightAnchor.constraint(equalToConstant: 40)
                ])
                overflowHost = host
                value.delegate.ui.rowHover.scrollOverlay = host
            }
            host.rootView = indicator.makeView(direction, host.interaction)
            host.onReveal = { [weak self, weak host] in
                guard let self, let host, self.overflowHost === host, let value = self.configuration,
                      value.overflowIndicator?.selectedID == indicator.selectedID,
                      value.overflowIndicator?.rowID == indicator.rowID,
                      let row = self.overflowRow(for: indicator, in: value)
                else { return }
                self.removeOverflowIndicator()
                self.scrollRowToVisible(row)
                self.updateGeometry()
            }
            if overflowDirection != direction {
                overflowEdge?.isActive = false
                overflowEdge = direction == .up
                    ? host.topAnchor.constraint(equalTo: container.topAnchor)
                    : host.bottomAnchor.constraint(equalTo: container.bottomAnchor)
                overflowEdge?.isActive = true
                overflowDirection = direction
            }
        }

        private func overflowRow(for indicator: OverflowIndicator, in value: SidebarNativeList) -> Int? {
            let spaceID = value.delegate.space.id
            guard value.delegate.store.focusedSpaceID == spaceID,
                  value.delegate.store.prefs.selectedTabPerSpace[spaceID] == indicator.selectedID,
                  let overflowNode, overflowNode.entry.id == .item(indicator.rowID) else { return nil }
            let row = outline.row(forItem: overflowNode)
            return (0..<outline.numberOfRows).contains(row) ? row : nil
        }

        private func removeOverflowIndicator() {
            if let overflowHost, let rowHover = configuration?.delegate.ui.rowHover,
               rowHover.scrollOverlay === overflowHost {
                rowHover.scrollOverlay = nil
            }
            overflowEdge?.isActive = false
            overflowEdge = nil
            overflowHost?.removeFromSuperview()
            overflowHost = nil
            overflowDirection = nil
        }

        private func scrollRowToVisible(_ row: Int) {
            NSAnimationContext.runAnimationGroup { animation in
                animation.allowsImplicitAnimation = true
                outline.revealRow(row)
            }
        }

        private func scheduleHostPrune() {
            guard !invalidated, !hostPruneScheduled else { return }
            hostPruneScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.invalidated else { return }
                self.hostPruneScheduled = false
                if self.applying { self.scheduleHostPrune(); return }
                self.pruneHosts()
            }
        }

        private func pruneHosts() {
            guard !invalidated, !applying, let value = configuration else { return }
            var retained = Set([value.draggingID, value.renamingID].compactMap { $0 })
            // Split panes own their native drag sources, but the outline hosts
            // their containing row. Keep that tree until dragging/rename ends.
            if !retained.isEmpty {
                for row in value.layout.rows where row.item.isSplit && row.item.children.contains(where: retained.contains) {
                    retained.insert(row.id)
                }
            }
            hosts = hosts.filter { id, host in
                let shown = isShownByOutline(host)
                if case .item(let itemID) = id {
                    if retained.contains(itemID) {
                        host.retainedForInteraction = true
                        return true
                    }
                    if !shown, !host.retainedForInteraction {
                        enqueueReusableHost(host)
                    }
                }
                if !shown { return false }
                host.retainedForInteraction = false
                return true
            }
            if reusableHosts.count > Self.reusableHostLimit {
                let dropped = reusableHosts.prefix(reusableHosts.count - Self.reusableHostLimit)
                reusableHosts.removeFirst(dropped.count)
                for host in dropped where !(host is SidebarNativeRowHost) && host.superview == nil {
                    value.cells?.recycle(host)
                }
            }
        }

        /// Whether AppKit still shows `host` in one of this outline's rows.
        /// A Space page the pager unmounts takes the whole outline out of the
        /// window, but keeps every row view: those hosts are not recycled, and
        /// remounting the page does not request them again through viewFor.
        /// Window attachment alone would move them to reusableHosts while they
        /// stay on screen, after which snapshots no longer rebind them.
        private func isShownByOutline(_ host: any SidebarNativeRowView) -> Bool {
            host.isDescendant(of: outline)
        }

        private func enqueueReusableHost(_ host: any SidebarNativeRowView) {
            guard !reusableHosts.contains(where: { $0 === host }) else { return }
            reusableHosts.append(host)
        }

        /// Prefer the host that last showed this entry, then the least
        /// recently detached host of the same row kind.
        private func dequeueReusableHost(for entry: SidebarNativeListEntry, kind: Int) -> (any SidebarNativeRowView)? {
            if let index = reusableHosts.lastIndex(where: {
                $0.entryID == entry.id && $0.reuseKind == kind && !isShownByOutline($0)
            }) {
                return reusableHosts.remove(at: index)
            }
            guard kind != 0, let index = reusableHosts.firstIndex(where: {
                $0.reuseKind == kind && !isShownByOutline($0) && !$0.retainedForInteraction
            }) else { return nil }
            return reusableHosts.remove(at: index)
        }

        /// Keep the shared resolver as the source of truth, then let
        /// NSOutlineView draw its insertion marker via the same public API
        /// Arc's diffable data source uses. No hand-drawn endpoint or line.
        private func updateNativeDropMarker() -> NSDragOperation {
            if let node = nativeOnItemTarget() {
                // Arc's diffable data source proposes an `.on` drop with
                // setDropItem(item, NSOutlineViewDropOnItemIndex); AppKit then
                // marks that row view as the drop target and asks it to draw
                // its own feedback (SidebarNativeTableRowView).
                outline.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
                return .move
            }
            guard let marker = nativeInsertionMarker() else { return [] }
            outline.setDropItem(marker.parent, dropChildIndex: marker.index)
            return .move
        }

        /// The visible native row an `.on` proposal targets, if any.
        func nativeOnItemTarget() -> Node? {
            guard let target = configuration?.delegate.ui.listDrop?.target else { return nil }
            let id: UUID
            switch target {
            case .into(let t), .intoSplit(let t, _), .split(let t, _): id = t
            case .insert: return nil
            }
            return nodes.first { $0.entry.id == .item(id) && outline.row(forItem: $0) >= 0 }
        }

        func nativeInsertionMarker() -> (parent: Node?, index: Int)? {
            guard let drop = configuration?.delegate.ui.listDrop,
                  case .insert(let parentID, _)? = drop.target else { return nil }
            guard let line = drop.line, !nodes.isEmpty else { return nil }
            let visibleParent = nodes.first { $0.entry.id == .item(parentID) && outline.row(forItem: $0) >= 0 }
                ?? nodes.first { node in
                    guard let id = node.entry.row?.id, outline.row(forItem: node) >= 0 else { return false }
                    return configuration?.delegate.store.item(id)?.parentID == parentID
                }?.parent
            if let parent = visibleParent {
                // Model children can be only partially visible. Resolve the
                // insertion boundary in their projected parent, including a
                // deep leaf exposed under a collapsed ancestor. AppKit owns
                // endpoint shape, length and indentation.
                let visibleIndex = parent.children.prefix { child in
                    let row = outline.row(forItem: child)
                    return row >= 0 && outline.rect(ofRow: row).minY < line.y
                }.count
                return (parent, visibleIndex)
            }
            // The native snapshot also includes non-item section spacers.
            // Match the resolver's boundary against native row geometry so an
            // insertion after the last pin remains above that spacer.
            var boundaries: [CGFloat] = []
            for root in roots { boundaries.append(outline.rect(ofRow: outline.row(forItem: root)).minY) }
            boundaries.append(outline.rect(ofRow: outline.numberOfRows - 1).maxY)
            let index = boundaries.indices.min { abs(boundaries[$0] - line.y) < abs(boundaries[$1] - line.y) }!
            return (nil, index)
        }

        /// Arc's list drop validation sees the normalized proposal: an on-item
        /// proposal stays `.on` and root boundary k becomes before roots[0] (k == 0)
        /// or after roots[k - 1]. It returns no operation, so AppKit draws no
        /// marker, for:
        /// - any proposal on the pinned header (Crack's `.top`), or before the divider
        ///   (Crack's `.separator`), while the pinned section is collapsed or its
        ///   container is empty;
        /// - on/after the divider when the next root item is New Tab.
        /// Elsewhere a pinned-header proposal becomes .after, the top of pinned,
        /// which the shared resolver already returns.
        func arcValidateRejects(item: Node?, childIndex: Int) -> Bool {
            guard let value = configuration else { return false }
            let anchor: Node
            let before: Bool
            if childIndex == NSOutlineViewDropOnItemIndex {
                guard let item else { return false }
                anchor = item; before = false
            } else {
                // Accessories are root items; a boundary inside a row's
                // children anchors on a sidebar item.
                guard item == nil, childIndex >= 0, childIndex <= roots.count, !roots.isEmpty else { return false }
                anchor = roots[max(0, childIndex - 1)]
                before = childIndex == 0
            }
            switch anchor.entry.id {
            case .top:
                return value.delegate.store.pinnedHeaderRejectsDrops(in: value.delegate.space)
            case .separator:
                if before { return value.delegate.store.pinnedHeaderRejectsDrops(in: value.delegate.space) }
                guard let index = roots.firstIndex(where: { $0 === anchor }), index + 1 < roots.count else { return false }
                return roots[index + 1].entry.id == .newTab
            case .newTab, .item:
                return false
            }
        }

        func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                         proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
            if dropView.isExternalDrag {
                let node = item as? Node
                let proposal = nativeExternalDropProposal(item: node, childIndex: index,
                    location: outline.convert(info.draggingLocation, from: nil))
                return publishExternalDropProposal(proposal) ? .move : []
            }
            if arcValidateRejects(item: item as? Node, childIndex: index) {
                dropView.rejectNativeProposal()
                return []
            }
            dropView.acceptNativeProposal()
            return updateNativeDropMarker()
        }

        private func updateExternalDropAfterScroll(at windowPoint: NSPoint) -> Bool {
            let location = outline.convert(windowPoint, from: nil)
            guard outline.visibleRect.contains(location) else { return publishExternalDropProposal(nil) }
            let row = outline.row(at: location)
            let proposal: ExternalNativeDropProposal?
            if row >= 0, let node = outline.item(atRow: row) as? Node {
                if node.entry.row == nil, let index = roots.firstIndex(where: { $0 === node }) {
                    proposal = nativeExternalDropProposal(item: nil, childIndex: index + 1, location: location)
                } else {
                    let index = outline.isItemExpanded(node) ? 0 : NSOutlineViewDropOnItemIndex
                    proposal = nativeExternalDropProposal(item: node, childIndex: index, location: location)
                }
            } else {
                proposal = nativeExternalDropProposal(item: nil, childIndex: roots.count, location: location)
            }
            return publishExternalDropProposal(proposal)
        }

        private func publishExternalDropProposal(_ proposal: ExternalNativeDropProposal?) -> Bool {
            guard dropView.updateExternalNativeTarget(proposal?.target, strategy: proposal?.strategy),
                  let proposal else { return false }
            if proposal.synthetic {
                _ = updateNativeDropMarker()
            } else {
                outline.setDropItem(proposal.item, dropChildIndex: proposal.index)
            }
            return true
        }

        func nativeExternalDropTarget(item: Node?, childIndex: Int) -> SidebarListDrop.Target? {
            nativeExternalDropProposal(item: item, childIndex: childIndex)?.target
        }

        /// The generic Arc normalizer preserves a relative anchor, and its
        /// external payload branch participates in the same 8-point edge
        /// regions. An integer model insertion position loses this strategy.
        typealias ExternalNativeDropProposal = (target: SidebarListDrop.Target,
            strategy: SidebarExternalInsertionStrategy, item: Node?, index: Int, synthetic: Bool)

        func nativeExternalDropProposal(item: Node?, childIndex: Int, location: CGPoint? = nil,
                                        combineEnabled: Bool = true) -> ExternalNativeDropProposal? {
            guard let value = configuration else { return nil }
            // The same tablist validateDrop closure runs for external payloads.
            if arcValidateRejects(item: item, childIndex: childIndex) { return nil }
            let store = value.delegate.store, space = value.delegate.space
            func absolute(_ parent: UUID, _ index: Int) -> ExternalNativeDropProposal {
                (.insert(parent: parent, index: index), .absolute(parent: parent, index: index), nil, 0, true)
            }
            func sectionBoundary(_ id: SidebarNativeListEntry.ID) -> ExternalNativeDropProposal {
                switch id {
                case .top: return absolute(space.pinnedContainerID, 0)
                case .separator: return absolute(space.pinnedContainerID, store.item(space.pinnedContainerID)?.children.count ?? 0)
                case .newTab: return absolute(space.todayContainerID, 0)
                case .item: return absolute(space.todayContainerID, store.item(space.todayContainerID)?.children.count ?? 0)
                }
            }
            func relative(_ node: Node, before: Bool) -> ExternalNativeDropProposal? {
                guard let row = node.entry.row else { return sectionBoundary(node.entry.id) }
                guard let parent = store.item(row.id)?.parentID,
                      let index = store.item(parent)?.children.firstIndex(of: row.id),
                      let nativeIndex = siblings(of: node.parent).firstIndex(where: { $0 === node }) else { return nil }
                return (.insert(parent: parent, index: index + (before ? 0 : 1)),
                        .relative(anchor: row.id, before: before), node.parent,
                        nativeIndex + (before ? 0 : 1), false)
            }
            func on(_ node: Node) -> ExternalNativeDropProposal? {
                // Crack spacers are not proven Arc on-item destinations. Arc's
                // sidebar root rejects external payloads; only a genuine row
                // or a native between-row boundary may accept them here.
                guard let row = node.entry.row else { return nil }
                guard let target = store.item(row.id) else { return nil }
                // External content dropped on a tab's middle lands right below the
                // tab as its sibling, with the same marker as its lower edge. Arc
                // makes it a hidden child of the tab instead.
                if target.isTab { return relative(node, before: false) }
                // A split that cannot hold every new pane is treated the same way:
                // all of the content lands below it, none of it inside.
                let count = value.delegate.ui.listDrop?.externalStrings.count ?? 1
                if target.isSplit, target.children.count + count > SidebarStore.maximumSplitPanes {
                    return relative(node, before: false)
                }
                return (.into(row.id), .absolute(parent: row.id, index: 0), node, NSOutlineViewDropOnItemIndex, false)
            }
            if let item, let row = item.entry.row, let location {
                // Tabs, lists and splits are targets; all external dragged items stay
                // eligible. This default matches Arc's tested behavior (internal and
                // external mouse drops).
                let expandable = row.item.isFolder
                let expanded = outline.isItemExpanded(item) && !item.children.isEmpty
                if combineEnabled || childIndex == NSOutlineViewDropOnItemIndex || expandable || childIndex == 0 {
                    let nativeRow = outline.row(forItem: item)
                    if nativeRow >= 0 {
                        let frame = outline.frameOfCell(atColumn: 0, row: nativeRow)
                        let margin = min(frame.height * 0.25, 8)
                        if location.y < frame.minY + margin { return relative(item, before: true) }
                        if location.y > frame.maxY - margin, !expandable || !expanded {
                            return relative(item, before: false)
                        }
                        if combineEnabled || expandable, !expanded { return on(item) }
                    }
                }
            } else if childIndex == NSOutlineViewDropOnItemIndex {
                guard let item else { return nil }
                return on(item)
            }
            guard childIndex >= 0 else { return nil }
            let children = item.map { outline.isItemExpanded($0) ? $0.children : [] } ?? roots
            guard childIndex <= children.count else { return nil }
            if !children.isEmpty {
                // Boundary 0 uses before the first child; positive boundaries use after the
                // previous one.
                let anchor = children[max(0, childIndex - 1)]
                if anchor.entry.row == nil, anchor.entry.id != .newTab, childIndex < children.count,
                   children[childIndex].entry.row != nil {
                    // Crack-only spacer between sections has no model identity.
                    return relative(children[childIndex], before: true)
                }
                return relative(anchor, before: childIndex == 0)
            }
            if let item, let row = item.entry.row {
                guard location == nil else { return nil }
                return row.item.isTab ? on(item) : absolute(row.id, 0)
            }
            return sectionBoundary(.newTab)
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { siblings(of: item as? Node).count }
        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { siblings(of: item as? Node)[index] }
        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Node)?.children.isEmpty == false }
        func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
            guard let id = (item as? Node)?.entry.row?.id else { return false }
            return configuration?.delegate.store.isExpanded(id) == true
        }
        func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
            guard let id = (item as? Node)?.entry.row?.id else { return false }
            return configuration?.delegate.store.isExpanded(id) == false
        }
        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { false }
        func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { (item as? Node)?.entry.height ?? 0 }
        /// Environment values hosted rows inherit through `.environment(\.self)`
        /// and that AppKit does not otherwise deliver to the row host.
        static func environmentFingerprint(_ environment: EnvironmentValues) -> String {
            "\(environment.colorScheme)|\(environment.controlActiveState)|\(environment.isEnabled)|"
                + "\(environment.displayScale)|\(environment.layoutDirection)|\(environment.colorSchemeContrast)"
        }

        private func hostedContent(_ entry: SidebarNativeListEntry) -> AnyView {
            // A reused host keeps its SwiftUI identity. Rebinding it to another
            // entry must not animate the previous item's state into the new one.
            AnyView(configuration!.content(entry).environment(\.self, environment).focusEffectDisabled()
                .transaction(value: entry.id) { transaction in
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                })
        }
        /// The pool class for an entry: an AppKit cell kind when the provider
        /// accepts it, otherwise the SwiftUI host kind.
        private func rowKind(for entry: SidebarNativeListEntry) -> Int {
            configuration?.cells?.cellKind(for: entry) ?? SidebarNativeRowHost.reuseKind(entry)
        }

        private func bind(_ view: any SidebarNativeRowView, to entry: SidebarNativeListEntry,
                          rebinding: Bool) {
            view.contentRevision = contentRevision
            view.renderedKey = entry.renderKey
            if let host = view as? SidebarNativeRowHost {
                host.replaceRoot(hostedContent(entry))
            } else {
                configuration?.cells?.configure(view, with: entry, environment: environment, rebinding: rebinding)
            }
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? Node, let value = configuration else { return nil }
            let kind = rowKind(for: node.entry)
            var cached = hosts[node.entry.id]
            // The cell mode changed since this entry was hosted.
            if let previous = cached, previous.reuseKind != kind {
                hosts[node.entry.id] = nil
                cached = nil
            }
            if cached == nil { cached = dequeueReusableHost(for: node.entry, kind: kind) }
            let host: any SidebarNativeRowView
            if let cached {
                host = cached
            } else if let cells = value.cells, cells.cellKind(for: node.entry) == kind {
                host = cells.makeCell(kind: kind)
            } else {
                let swiftUIHost = SidebarNativeRowHost(rootView: hostedContent(node.entry))
                swiftUIHost.contentRevision = contentRevision
                swiftUIHost.renderedKey = node.entry.renderKey
                host = swiftUIHost
            }
            let rebinding = host.entryID != nil && host.entryID != node.entry.id
            let firstBind = host.entryID == nil && !(host is SidebarNativeRowHost)
            host.entryID = node.entry.id
            host.reuseKind = kind
            // AppKit may detach a recycled row after the viewport callback has
            // already pruned the cache. Observe that actual lifecycle boundary
            // so an offscreen, inactive host cannot remain cached indefinitely.
            host.onWindowAttachmentChanged = { [weak self, weak host, entryID = node.entry.id] in
                guard let self else { return }
                self.scheduleHostPrune()
                if host?.window != nil, let request = self.configuration?.attention, entryID == .item(request.itemID) {
                    self.updateGeometry()
                }
            }
            if rebinding || firstBind || host.needsRebind(to: node.entry, revision: contentRevision) {
                bind(host, to: node.entry, rebinding: rebinding)
            }
            hosts[node.entry.id] = host
            return host
        }
        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            let rowView = SidebarNativeTableRowView()
            // Every row except a tab previews the drag destination. Arc's list has no
            // row view for accessories.
            rowView.previewsDragDestination = (item as? Node)?.entry.row.map { !$0.item.isTab } ?? false
            rowView.dropFeedbackBaseColor = { [weak outlineView] in
                (outlineView as? SidebarNativeOutlineView)?.dropHighlightColor
            }
            return rowView
        }
    }
}

final class SidebarNativeListContainer: NSView {
    let scroll: NSScrollView

    init(scroll: NSScrollView) {
        self.scroll = scroll
        super.init(frame: .zero)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// Crack-specific performance adaptation, not Arc behavior.
    /// Arc's tablist is a plain AppKit outline. Crack hosts it inside SwiftUI,
    /// whose FocusBridge rebuilds the default key-view loop whenever any
    /// hosted preference changes, e.g. each time a scrolled-in row renders.
    /// AppKit then walks into the outline, runs updateKeyViewLoopForAllRows
    /// and forces a synchronous layout of every visible row host per frame
    /// (about 40% of main-thread time while scrolling 18,000 pinned tabs).
    /// Sidebar rows never take Tab-key focus: keyboard row focus is the
    /// Reveal Current Tab highlight (SidebarUIState.revealKeyboardItemID, moved
    /// by SidebarKeyboardNavigationView's ↑/↓) and rename assigns first responder directly.
    @objc(_recursiveSetDefaultKeyViewLoop) private func skipRecursiveDefaultKeyViewLoop() {}
}

final class SidebarOverflowHostingView: NSHostingView<AnyView> {
    let interaction = SidebarOverflowInteraction()
    var onReveal: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHiddenOrHasHiddenAncestor else { return nil }
        let local = convert(point, from: superview)
        let radius = 28 * 1.1 / 2
        return hypot(local.x - bounds.midX, local.y - bounds.midY) <= radius ? self : nil
    }

    // The CEF page can own the key child window of the same active document.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        window?.acceptsFirstMouseWithinBrowserWindowFamily == true
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard !event.modifierFlags.contains(.control) else { return }
        interaction.setPressed(true)
    }

    override func mouseDragged(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard interaction.pressed else { return }
        interaction.setPressed(false)
        guard window?.acceptsFirstMouseWithinBrowserWindowFamily == true else { return }
        onReveal?()
    }

    override func scrollWheel(with event: NSEvent) {
        if let list = superview as? SidebarNativeListContainer { list.scroll.scrollWheel(with: event) }
    }
}

private final class SidebarListScrollView: NSScrollView {}

private final class SidebarNativeScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override class var preferredScrollerStyle: NSScroller.Style { .overlay }
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
}

/// What the page supplies for a picked group's drag: the group (leader row
/// and members in sidebar order) for a pressed item, a row's content rect
/// within its native row rect, and a row's drag image.
struct SidebarNativeGroupDragSource {
    let group: (UUID) -> (leaderID: UUID, members: [UUID])?
    let contentRect: (SidebarListLayout.Row, NSRect) -> NSRect
    let image: (SidebarListLayout.Row, CGSize, EnvironmentValues) -> NSImage?
}

final class SidebarNativeOutlineView: NSOutlineView, SidebarGroupDragProviding {
    /// Supplied by the list coordinator; asked by a row's drag source.
    var groupDrag: ((UUID, NSView) -> SidebarGroupDrag?)?
    func sidebarGroupDrag(for itemID: UUID, source: NSView) -> SidebarGroupDrag? { groupDrag?(itemID, source) }
    // The padding belongs to the document, not to a row.
    static let bottomInset: CGFloat = 120
    var onLayout: (() -> Void)?
    var contextMenuController: SpaceActionsButton.Coordinator?
    var dropHighlightColor: NSColor?
    private var assigningFrame = false
    private var revealingRow = false
    private var tileDepth = 0

    override var frame: NSRect {
        get { super.frame }
        set {
            // The layout engine can send the already padded frame back
            // through setFrameSize. Only native table sizing adds the inset.
            let wasAssigningFrame = assigningFrame
            assigningFrame = true
            defer { assigningFrame = wasAssigningFrame }
            super.frame = newValue
        }
    }

    override func tile() {
        tileDepth += 1
        defer { tileDepth -= 1 }
        super.tile()
    }

    /// NSView's stored frame size. NSTableView's own frame and bounds getters
    /// tile first, which would re-enter setFrameSize.
    private var storedFrameSize: NSSize { Self.viewFrameGetter(self, #selector(getter: NSView.frame)).size }
    private static let viewFrameGetter: @convention(c) (NSView, Selector) -> NSRect = {
        guard let method = class_getInstanceMethod(NSView.self, #selector(getter: NSView.frame)) else {
            preconditionFailure("AppKit NSView frame getter is unavailable")
        }
        return unsafeBitCast(method_getImplementation(method), to: (@convention(c) (NSView, Selector) -> NSRect).self)
    }()

    override func setFrameSize(_ newSize: NSSize) {
        var size = newSize
        // Crack adaptation, not Arc behavior. Arc pads every request;
        // its tile requests carry the row extent. In Crack's hosted scroll view
        // the clip can briefly get a non-pixel-aligned width (window and paging
        // animations). -[NSTableView superviewFrameChanged:] then calls
        // setFrameSize(clip width, current height) outside tile and the frame
        // setter. Padding that already padded height again grew a three-row
        // document to 663 + 53 × 120 pt, a scrollable range with no bounce.
        // Tile requests and animation ticks still get the inset.
        if !assigningFrame && (tileDepth > 0 || newSize.height != storedFrameSize.height) {
            size.height += Self.bottomInset
        }
        let animation = NSAnimationContext.current
        let animatesSizing = revealingRow && animation.allowsImplicitAnimation
        // Measuring a row during reveal can change the document frame. Commit
        // that size before AppKit animates the clip to the row.
        if animatesSizing { animation.allowsImplicitAnimation = false }
        defer { if animatesSizing { animation.allowsImplicitAnimation = true } }
        super.setFrameSize(size)
    }

    func revealRow(_ row: Int) {
        revealingRow = true
        defer { revealingRow = false }
        scrollRowToVisible(row)
    }

    func settleDocumentHeight(minimum: CGFloat) {
        let rowEnd = numberOfRows > 0 ? rect(ofRow: numberOfRows - 1).maxY : 0
        let height = max(minimum, rowEnd + Self.bottomInset)
        if frame.height != height { frame.size.height = height }
    }

    // Arc's list overrides this AppKit selector and returns the palette's
    // maxContrastColor. Preserve native marker drawing.
    @objc(_dropHighlightColor) func resolvedDropHighlightColor() -> NSColor {
        if let dropHighlightColor { return dropHighlightColor }
        let selector = NSSelectorFromString("_dropHighlightColor")
        guard let method = class_getInstanceMethod(NSOutlineView.self, selector) else {
            preconditionFailure("AppKit native drop-highlight color selector is unavailable")
        }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Unmanaged<NSColor>
        let getter = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        return getter(self, selector).takeUnretainedValue()
    }
    override func layout() {
        super.layout()
        onLayout?()
    }
    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var rect = super.frameOfCell(atColumn: column, row: row)
        rect.origin.x = SidebarRowLayout.horizontalCellInset
        rect.size.width = max(0, bounds.width - 2 * SidebarRowLayout.horizontalCellInset)
        return rect
    }
    // The row provides its own chevron. Suppress AppKit's drawing through the
    // frame override because shouldShowOutlineCellForItem also vetoes collapse.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }
    override func rightMouseDown(with event: NSEvent) { contextMenuController?.showMenu(from: self, event: event) }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event) }
        else { super.mouseDown(with: event) }
    }
}

final class SidebarNativeTableRowView: NSTableRowView {
    /// Arc SidebarTableRowView.ViewState.shouldPreviewDragDestination.
    var previewsDragDestination = false
    /// The palette's maxContrastColor, resolved when feedback is drawn.
    var dropFeedbackBaseColor: () -> NSColor? = { nil }

    override func drawBackground(in dirtyRect: NSRect) {}
    // Arc's row view draws no selection.
    override func drawSelection(in dirtyRect: NSRect) {}

    /// When the row previews drag destinations, or the split drag preview is off,
    /// Arc fills the row bounds with the palette's maxContrastColor at alpha 0.5.
    /// Crack implements the split drag preview, so it is treated as enabled: an
    /// ordinary tab target draws nothing here and shows its split preview instead.
    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        guard previewsDragDestination, let base = dropFeedbackBaseColor() else { return }
        SidebarDropFeedbackColor.replacingAlpha(of: base, with: 0.5).setFill()
        NSBezierPath(rect: bounds).fill()
    }
}

enum SidebarDropFeedbackColor {
    /// A dynamic color whose provider reads the base color's HSB components (or
    /// white for a non-RGB model) and rebuilds it with the replaced alpha.
    static func replacingAlpha(of base: NSColor, with alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            var resolved = base
            appearance.performAsCurrentDrawingAppearance {
                resolved = NSColor(cgColor: base.cgColor) ?? base
            }
            // A gray model reads white into brightness with zero saturation; other
            // models keep zeros.
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, oldAlpha: CGFloat = 0
            switch resolved.colorSpace.colorSpaceModel {
            case .rgb: resolved.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &oldAlpha)
            case .gray: resolved.getWhite(&brightness, alpha: &oldAlpha)
            default: break
            }
            return NSColor(hue: hue, saturation: saturation, brightness: brightness, alpha: alpha)
        }
    }
}

final class SidebarNativeRowHost: NSHostingView<AnyView>, SidebarNativeRowView {

    func replaceRoot(_ content: @autoclosure () -> AnyView) {
        rootView = content()
    }

    var contentRevision = 0
    var renderedKey: SidebarNativeListEntry.RenderKey?
    var entryID: SidebarNativeListEntry.ID?
    var reuseKind = 0
    var retainedForInteraction = false

    /// Rows share a host only within the same view type, as Arc dequeues
    /// separate cell identifiers. Section spacers are never reused.
    static func reuseKind(_ entry: SidebarNativeListEntry) -> Int {
        guard let item = entry.row?.item else { return 0 }
        return item.isFolder ? 1 : item.isSplit ? 2 : 3
    }
    var onWindowAttachmentChanged: (() -> Void)?
    var sidebarRowAnimationLayer: CALayer? { layer }

    private lazy var attention = SidebarRowAttentionMotion { [weak self] in self?.layer }

    func drawItemAttention(_ request: SidebarItemAttentionRequest, completion: @escaping (Bool) -> Void) {
        attention.draw(request, completion: completion)
    }

    required init(rootView: AnyView) {
        super.init(rootView: rootView)
        // The outline delegate owns row height and the cell owns its width.
        sizingOptions = []
        wantsLayer = true
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { attention.viewDidDetach(self) }
        onWindowAttachmentChanged?()
    }
}
