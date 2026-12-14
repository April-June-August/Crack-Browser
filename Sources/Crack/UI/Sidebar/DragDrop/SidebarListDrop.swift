import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// What releasing a sidebar drag over the space's list would do right now. The
/// rows read it to draw the insertion line and combination preview; the
/// native destination applies the resolved target on drop.
struct SidebarListDrop: Equatable {
    enum Target: Equatable {
        /// Before the child at `index` of `parent` (`index == count` appends).
        case insert(parent: UUID, index: Int)
        /// A split of this tab and the dragged one (a Today tab); the dragged
        /// tab takes the left pane when `leading`, else the right.
        case split(with: UUID, leading: Bool)
        /// Add the dragged tab at the leading/trailing edge of an existing split.
        case intoSplit(UUID, leading: Bool)
        /// Into a folder, or an external on-row destination.
        case into(UUID)
    }

    struct Line: Equatable {
        var y: CGFloat
        var minX: CGFloat
        var maxX: CGFloat
    }

    /// External content has no sidebar model identity until a successful drop.
    var draggedID: UUID?
    var copying = false
    var externalStrings: [String] = []
    var externalInsertionStrategy: SidebarExternalInsertionStrategy? = nil
    /// nil while the drop would leave the item where it is.
    var target: Target?
    /// Insertion line in the list's coordinate space.
    var line: Line? = nil
    /// The rows on either side of the line.
    var rowAbove: UUID? = nil
    var rowBelow: UUID? = nil

    var isExternal: Bool { draggedID == nil && !externalStrings.isEmpty }
}

/// Scrolls a space's list while a drag hovers near its top or bottom edge.
/// SwiftUI's ScrollView has no autoscroll for custom drops, so with a long
/// pinned list everything past the fold (Today included) was out of reach.
@MainActor
final class DragAutoscroller {
    /// Edge band, and the speed at the very edge in points per second.
    static let band: CGFloat = 48
    static let maxSpeed: CGFloat = 900

    weak var anchor: NSView?
    var windowDragLocation: NSPoint?
    var onScroll: (() -> Void)?
    private var timer: Timer?
    private var lastTick: CFTimeInterval = 0

    /// Starts or stops scrolling for where the pointer is now.
    func update() {
        guard speed() != 0 else { stop(); return }
        guard timer == nil else { return }
        lastTick = CACurrentMediaTime()
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // A drag keeps the run loop in event-tracking mode.
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func speed() -> CGFloat {
        guard NSEvent.pressedMouseButtons != 0, let sv = anchor?.enclosingScrollView, let window = sv.window else { return 0 }
        let p = sv.convert(windowDragLocation ?? window.mouseLocationOutsideOfEventStream, from: nil)
        let fromTop = sv.isFlipped ? p.y : sv.bounds.height - p.y
        let fromBottom = sv.bounds.height - fromTop
        guard p.x >= 0, p.x <= sv.bounds.width, fromTop >= 0, fromBottom >= 0 else { return 0 }
        if fromTop < Self.band { return -Self.maxSpeed * (1 - fromTop / Self.band) }
        if fromBottom < Self.band { return Self.maxSpeed * (1 - fromBottom / Self.band) }
        return 0
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(now - lastTick, 0.05)
        lastTick = now
        let v = speed()
        guard v != 0, let sv = anchor?.enclosingScrollView else { stop(); return }
        let clip = sv.contentView
        var origin = clip.bounds.origin
        origin.y += v * dt * (sv.documentView?.isFlipped ?? true ? 1 : -1)
        let r = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size))
        guard r.origin != clip.bounds.origin else { return }
        clip.scroll(to: r.origin)
        sv.reflectScrolledClipView(clip)
        onScroll?()
    }


}

/// Shared target resolver for one native pinned + Today drop destination.
/// It uses the stable model layout, never transformed row presentation frames.
@MainActor
struct SidebarListDropDelegate {
    static let coordinateSpace = "sidebarList"
    static let animation = Animation.snappy(duration: 0.2, extraBounce: 0)

    let space: Space
    let store: SidebarStore
    let ui: SidebarUIState
    let autoscroller: DragAutoscroller
    /// The list's horizontal centre in the resolver's coordinates. Arc picks a
    /// split's left/right region by comparing the drag location in the list
    /// view with that view's bounds.midX, not the hovered row's. nil (labs,
    /// tests without a list view) falls back to the row's centre.
    var regionMidX: CGFloat? = nil

    func commit(at point: CGPoint) -> Bool {
        commitItems(at: point, operation: .move) != nil
    }

    func commitItems(at point: CGPoint, operation: SidebarDragOperation) -> [UUID]? {
        autoscroller.stop()
        guard let id = ui.draggingID, store.item(id) != nil else {
            ui.listDrop = nil; ui.draggingID = nil
            return nil
        }
        let drop = resolve(dragged: id, at: point, copying: operation == .copy)
        var committed: [UUID] = []
        withAnimation(Self.animation) {
            ui.onSidebarDropCommit?(drop)
            ui.listDrop = nil
            committed = apply(drop, operation: operation)
        }
        ui.draggingID = nil
        return committed.isEmpty ? nil : committed
    }

    /// Internal reorder feedback waits for the native validator; see
    /// emitAcceptedInsertionFeedback().
    func update(at point: CGPoint, copying: Bool = false) {
        guard let id = ui.draggingID, store.item(id) != nil else { return }
        let drop = resolve(dragged: id, at: point, copying: copying)
        publish(drop, feedback: false)
    }

    /// Arc's validateDrop rejected the native proposal at this point: the
    /// resolver's target, marker and row hints are not shown or committed.
    func clearRejectedTarget() {
        guard var drop = ui.listDrop, drop.target != nil || drop.line != nil else { return }
        drop.target = nil
        drop.line = nil
        drop.rowAbove = nil
        drop.rowBelow = nil
        publish(drop, feedback: false)
    }

    /// Arc sends the accepted insertion index to its haptic feedback only after
    /// validating the drop returns a proposal.
    func emitAcceptedInsertionFeedback() {
        // Arc sends insertion indexes through removeDuplicates, then performs
        // generic/now feedback. Feedback belongs to a changed insertion boundary, not
        // mouse-up.
        guard case .insert(let parent, let index)? = ui.listDrop?.target else { return }
        let key = SidebarDragInsertion(parent: parent, index: index)
        if ui.dragFeedback.visit(key), store.settings.hapticFeedbackOnReorder {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }
    }

    /// The native outline adapter supplies Arc's before/on/after proposal.
    /// External content never invokes the internal-tab split/selection action.
    func updateExternal(_ strings: [String], target: SidebarListDrop.Target?, strategy: SidebarExternalInsertionStrategy? = nil) {
        publish(insertionGeometry(SidebarListDrop(draggedID: nil, externalStrings: strings, externalInsertionStrategy: strategy, target: target), rows: visibleRows()))
    }

    private func publish(_ drop: SidebarListDrop, feedback: Bool = true) {
        guard drop != ui.listDrop else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { ui.listDrop = drop }
        // External proposals reach here only after the native validator.
        if feedback { emitAcceptedInsertionFeedback() }
        // Arc rejects native expansion of a list while a drag is in progress. The
        // folder glyph may show its drop-target state without exposing child rows.
    }

    func apply(_ drop: SidebarListDrop) {
        _ = apply(drop, operation: .move)
    }

    @discardableResult
    func apply(_ drop: SidebarListDrop, operation: SidebarDragOperation) -> [UUID] {
        guard let id = drop.draggedID else { return [] }
        // A picked tab carries the other picks along (a split still takes one pane).
        let group = ui.group(for: id, in: store)
        switch drop.target {
        case .insert(let parent, let index)?:
            let committed = store.performSidebarDrag(group, to: parent, index: index, operation: operation)
            store.revealDroppedSidebarItems(committed)
            return committed
        case .split(let tab, let leading)?:
            guard operation == .move,
                  store.createSplit(with: leading ? [id, tab] : [tab, id], at: tab,
                                    moveFromOriginalLocation: true, focusing: id) != nil else { return [] }
            return [id]
        case .intoSplit(let split, let leading)?:
            guard operation == .move,
                  store.addSidebarTabToSplit(split, tabID: id, leading: leading) else { return [] }
            return [id]
        case .into(let target)?:
            if store.item(target)?.isFolder == true {
                // Arc commits membership first, then its moveSidebarItems
                // effect requests ensure-visible peeks after 100 ms. This is
                // separate from the transient folder drop-target glyph.
                let committed = store.performSidebarDrag(group, to: target, index: nil, operation: operation)
                store.revealDroppedSidebarItems(committed)
                return committed
            } else {
                guard operation == .move else { return [] }
                store.moveItem(id, to: target, index: nil)
                return [id]
            }
        case nil:
            return operation == .move ? group : []
        }
    }

    // MARK: Hit testing

    struct Row {
        let item: SidebarItem
        let parent: UUID
        let index: Int
        let depth: Int
        let frame: CGRect
        /// The item's parent chain as `isInside` walks it (at most 64 hops).
        let ancestors: [UUID]
    }

    /// Rows as drawn: pinned (expanded folders open), then today. Frames stay
    /// recorded for rows that are no longer drawn (a collapsed pinned list),
    /// so only drawn rows may be hit.
    ///
    /// Crack adaptation (drag performance): the table is rebuilt only when one of
    /// its inputs changed (see SidebarListDropRowCache); rebuilding the identical
    /// table on every draggingUpdated kept the main thread busy while a row was
    /// dragged over a long list.
    private func visibleRows() -> [Row] {
        ui.dropRowCache.rows(store: store, spaceID: space.id, framesGeneration: ui.rowFramesGeneration,
                             build: walkVisibleRows)
    }

    private func walkVisibleRows() -> [Row] {
        var out: [Row] = []
        func ancestors(of id: UUID) -> [UUID] {
            var chain: [UUID] = []
            var cur = store.item(id)?.parentID
            while let c = cur, chain.count < 64 {
                chain.append(c)
                cur = store.item(c)?.parentID
            }
            return chain
        }
        func walk(_ rows: [SidebarItem], _ depth: Int) {
            for c in rows {
                guard let f = ui.rowFrames[c.id], let parent = c.parentID,
                      let i = store.item(parent)?.children.firstIndex(of: c.id) else { continue }
                out.append(Row(item: c, parent: parent, index: i, depth: depth, frame: f, ancestors: ancestors(of: c.id)))
                if c.isFolder { walk(store.listedFolderItems(c.id), depth + 1) }
            }
        }
        walk(store.listedPinnedItems(in: space), 0)
        walk(store.children(of: space.todayContainerID), 0)
        return out
    }

    private func isInside(_ id: UUID, _ ancestor: UUID) -> Bool {
        var cur = store.item(id)?.parentID
        var hops = 0
        while let c = cur, hops < 64 {
            if c == ancestor { return true }
            cur = store.item(c)?.parentID
            hops += 1
        }
        return false
    }

    /// Top and bottom quarters of a row insert before/after it; the middle
    /// combines: a folder takes the item, a tab makes a split (the dragged
    /// tab goes on the side of the row it hovers), a split takes a pane.
    /// Saved-tab combining moves the original identities instead of creating a folder.
    func resolve(dragged id: UUID, at p: CGPoint, copying: Bool = false) -> SidebarListDrop {
        let rows = visibleRows()
        let group = ui.group(for: id, in: store)
        // Picks can include folder rows. A folder is not split-compatible
        // (Arc's combine action is draggedToCombineSplitCompatibleItems), so a
        // group with a folder only inserts (Crack reading of the case name;
        // Arc's validate for such a group was not traced).
        let draggedFolders = group.filter { store.item($0)?.isFolder == true }
        let isTab = store.item(id)?.isTab == true && draggedFolders.isEmpty
        let half = CrackMetrics.rowSpacing / 2
        var target: SidebarListDrop.Target?

        if let r = rows.first(where: { p.y >= $0.frame.minY - half && p.y < $0.frame.maxY + half }) {
            let f = (p.y - r.frame.minY) / max(1, r.frame.height)
            let edge = min(r.frame.height * 0.25, 8)
            let inTopEdge = p.y < r.frame.minY + edge
            let inBottomEdge = p.y >= r.frame.maxY - edge
            let middle = !inTopEdge && !inBottomEdge
            let before = SidebarListDrop.Target.insert(parent: r.parent, index: r.index)
            let after = SidebarListDrop.Target.insert(parent: r.parent, index: r.index + 1)
            if (!copying && group.contains(r.item.id)) || isInside(r.item.id, id)
                || draggedFolders.contains(where: { isInside(r.item.id, $0) }) {
                target = nil
            } else if r.item.isFolder {
                if inTopEdge { target = before }
                else if inBottomEdge { target = store.isExpanded(r.item.id) ? .insert(parent: r.item.id, index: 0) : after }
                else { target = .into(r.item.id) }
            } else if middle && isTab && r.item.isTab && (isInside(r.item.id, space.todayContainerID) || isInside(r.item.id, space.pinnedContainerID)) {
                target = .split(with: r.item.id, leading: p.x < (regionMidX ?? r.frame.midX))
            } else if middle && isTab && r.item.isSplit {
                // Native retains the region before enforcing capacity at
                // commit. A full target must stay distinct from a benign nil
                // no-op so its rejected creation does not report a move.
                if !r.item.children.contains(id) {
                    target = .intoSplit(r.item.id, leading: p.x < (regionMidX ?? r.frame.midX))
                }
            } else {
                target = f < 0.5 ? before : after
            }
        } else {
            // Between sections or past the last row: the divider splits pinned from today.
            let pinned = ui.rowFrames[space.pinnedContainerID] ?? .zero
            let today = ui.rowFrames[space.todayContainerID] ?? .zero
            if p.y < (pinned.maxY + today.minY) / 2 {
                target = .insert(parent: space.pinnedContainerID, index: p.y < pinned.minY ? 0 : store.children(of: space.pinnedContainerID).count)
            } else {
                let aboveTabs = p.y < today.minY + SidebarListLayout.stride
                target = .insert(parent: space.todayContainerID, index: aboveTabs ? 0 : store.children(of: space.todayContainerID).count)
            }
        }

        // Dropping next to itself, or a folder into itself, changes nothing.
        if case .insert(let parent, let index)? = target {
            if parent == id || isInside(parent, id)
                || draggedFolders.contains(where: { parent == $0 || isInside(parent, $0) }) {
                target = nil
            } else if !copying, group.count == 1, store.item(id)?.parentID == parent, let old = store.item(parent)?.children.firstIndex(of: id), index == old || index == old + 1 {
                target = nil
            }
        }

        return insertionGeometry(SidebarListDrop(draggedID: id, copying: copying, target: target), rows: rows)
    }

    private func insertionGeometry(_ value: SidebarListDrop, rows: [Row]) -> SidebarListDrop {
        var drop = value
        let half = CrackMetrics.rowSpacing / 2
        guard case .insert(let parent, let index)? = drop.target else { return drop }
        let kids = store.item(parent)?.children ?? []
        var y: CGFloat?
        if index < kids.count, let f = rows.first(where: { $0.item.id == kids[index] })?.frame {
            y = f.minY - half
        } else if index > 0, let r = rows.last(where: { $0.item.id == kids[index - 1] || $0.ancestors.contains(kids[index - 1]) }) {
            y = r.frame.maxY + half
        } else if store.item(parent)?.isFolder == true, let f = ui.rowFrames[parent] {
            y = f.maxY + half
        } else if parent == space.todayContainerID, let f = ui.rowFrames[parent] {
            y = f.minY + CrackMetrics.rowHeight + half
        }
        // An empty pinned list shows its own placeholder instead of a line.
        guard let y, let section = ui.rowFrames[space.todayContainerID] else { return drop }
        let depth = rows.first { $0.item.id == parent }.map { $0.depth + 1 } ?? 0
        drop.line = .init(y: y, minX: section.minX + 8 + CGFloat(depth) * CrackMetrics.indent, maxX: section.maxX - 6)
        drop.rowAbove = rows.last { $0.frame.maxY <= y + 1 }?.item.id
        drop.rowBelow = rows.first { $0.frame.minY >= y - 1 }?.item.id
        return drop
    }
}

/// The resolver's row table for one window, reused across drag updates while
/// its inputs are unchanged. Crack adaptation (performance): Arc does no
/// per-update walk of the list. AppKit proposes the row from its own geometry,
/// and Arc builds its dragged-item `[ID: Int]` table once when the drag begins
/// and only looks it up when validating a drop. Crack keeps its resolver and
/// its output; the identical table is just not rebuilt for every
/// draggingUpdated.
///
/// The table depends on the store (items, expansion and pinned-section
/// prefs, selection, spaces) and on the published row frames. Store reads
/// made while building are observed, so any change to them marks the table
/// stale; `SidebarUIState.rowFrames` is unobserved and carries a generation.
@MainActor
final class SidebarListDropRowCache {
    private final class Staleness: @unchecked Sendable { var stale = false }
    private weak var store: SidebarStore?
    private var spaceID: UUID?
    private var framesGeneration = -1
    private var staleness = Staleness()
    private var cached: [SidebarListDropDelegate.Row] = []
    /// Number of table builds, for diagnostics.
    private(set) var builds = 0

    func rows(store: SidebarStore, spaceID: UUID, framesGeneration: Int,
              build: () -> [SidebarListDropDelegate.Row]) -> [SidebarListDropDelegate.Row] {
        // Lab A/B only: the earlier cadence, one walk per update.
        if Self.labRefreshesEveryUpdate { builds += 1; return build() }
        if self.store === store, self.spaceID == spaceID, self.framesGeneration == framesGeneration,
           !staleness.stale {
            return cached
        }
        let token = Staleness()
        let rows = withObservationTracking(build) { token.stale = true }
        self.store = store
        self.spaceID = spaceID
        self.framesGeneration = framesGeneration
        staleness = token
        cached = rows
        builds += 1
        return rows
    }

    /// CRACK_SIDEBAR_LAB_DROP_UNCACHED=1 in a lab build restores the old
    /// cadence (row table rebuilt on every update) for a same-binary A/B.
    /// Always false outside CRACK_SIDEBAR_LAB builds.
    #if CRACK_SIDEBAR_LAB
    static let labRefreshesEveryUpdate = ProcessInfo.processInfo.environment["CRACK_SIDEBAR_LAB_DROP_UNCACHED"] == "1"
    #else
    static let labRefreshesEveryUpdate = false
    #endif
}

/// One AppKit destination owns drag coordinates and image disposition. It
/// converts draggingLocation from window to list coordinates once, replacing
/// the old mixture of DropInfo coordinates and the hardware cursor position.
struct SidebarListDropSurface: NSViewRepresentable {
    let delegate: SidebarListDropDelegate

    func makeNSView(context: Context) -> SidebarListDropView {
        let view = SidebarListDropView()
        updateNSView(view, context: context)
        return view
    }
    func updateNSView(_ view: SidebarListDropView, context: Context) {
        view.delegate = delegate
        delegate.autoscroller.anchor = view
        delegate.autoscroller.onScroll = { [weak view] in view?.updateAfterScroll() }
    }
    static func dismantleNSView(_ view: SidebarListDropView, coordinator: ()) {
        view.invalidateDestination()
    }
}

final class SidebarListDropView: NSView {
    var delegate: SidebarListDropDelegate?
    weak var nativeOutline: NSOutlineView?
    var onNativeMarkerUpdate: (() -> Void)?
    var onNativeExternalViewportUpdate: ((NSPoint) -> Bool)?
    private let ownershipID = UUID()
    private weak var landingUI: SidebarUIState?
    private var landingSequence: Int?
    private var lastWindowPoint: NSPoint?
    private var lastDraggingInfo: NSDraggingInfo?
    private var scrollUpdateScheduled = false
    private var previewSequence: Int?
    private var imageSequence: Int?
    private var externalSession: (id: SidebarExternalDropSessionID, strings: [String])?
    private var externalStartOffset: CGFloat?
    /// The native outline's last validateDrop result for this session.
    /// AppKit does not revalidate an unchanged proposal (including the
    /// prepare/perform round at release), so the result persists until the
    /// next validation or the end of the preview.
    private(set) var nativeProposalRejected = false
    var isExternalDrag: Bool { externalSession != nil }
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(SidebarExternalDrop.registeredTypes)
    }
    /// The resolver with Arc's split-region reference: the whole list's
    /// bounds.midX, in this view's coordinates.
    private func listDelegate(_ delegate: SidebarListDropDelegate) -> SidebarListDropDelegate {
        var copy = delegate
        if let nativeOutline {
            copy.regionMidX = convert(NSPoint(x: nativeOutline.bounds.midX, y: nativeOutline.bounds.midY), from: nativeOutline).x
        } else {
            copy.regionMidX = bounds.midX
        }
        return copy
    }
    required init?(coder: NSCoder) { nil }
    override func viewWillMove(toSuperview newSuperview: NSView?) {
        if newSuperview == nil { invalidateDestination() }
        super.viewWillMove(toSuperview: newSuperview)
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(convert(point, from: superview)),
              NSEvent.pressedMouseButtons != 0,
              NSPasteboard(name: .drag).availableType(from: SidebarExternalDrop.registeredTypes) != nil,
              NSApp.currentEvent?.type != .leftMouseDown else { return nil }
        return self
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = update(sender)
        var nativeOperation: NSDragOperation?
        if !operation.isEmpty, let nativeOutline,
           nativeOutline.responds(to: #selector(NSView.draggingEntered(_:))) {
            nativeOperation = nativeOutline.draggingEntered(sender)
        }
        return resolvedOperation(sender, payloadOperation: operation, nativeOperation: nativeOperation)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = update(sender)
        var nativeOperation: NSDragOperation?
        if !operation.isEmpty, let nativeOutline,
           nativeOutline.responds(to: #selector(NSView.draggingUpdated(_:))) {
            nativeOperation = nativeOutline.draggingUpdated(sender)
        }
        return resolvedOperation(sender, payloadOperation: operation, nativeOperation: nativeOperation)
    }
    private func update(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let delegate, delegate.store.spaces[delegate.space.id] != nil else {
            sender.animatesToDestination = false
            clearPreview(); finishLanding()
            return []
        }
        let payloads = SidebarExternalDrop.read(sender.draggingPasteboard)
        guard let first = payloads.first else { return reject(sender) }
        var internalOperation: SidebarDragOperation?
        switch first {
        case .item(let id):
            let session = SidebarFavoritesDragSessionID(sender)
            guard delegate.ui.completedInternalSidebarDrop?.isSameDrag(as: session) != true else {
                sender.animatesToDestination = false
                return []
            }
            // Existing native tab drags retain their selection-group behavior.
            // A decoded but deleted internal identity never falls back to text.
            guard delegate.store.item(id) != nil,
                  payloads.allSatisfy({ if case .item = $0 { return true }; return false }) else { return reject(sender) }
            externalSession = nil
            if delegate.ui.draggingID != id { delegate.ui.draggingID = id }
            let group = delegate.ui.group(for: id, in: delegate.store)
            guard let operation = delegate.store.sidebarDragOperation(for: group,
                    optionPressed: NSEvent.modifierFlags.contains(.option)),
                  sender.draggingSourceOperationMask.contains(operation == .copy ? .copy : .move) else { return reject(sender) }
            internalOperation = operation
        case .external:
            let strings = payloads.compactMap { if case .external(let value) = $0 { return value }; return nil }
            guard strings.count == payloads.count else { return reject(sender) }
            let key = SidebarExternalDropSessionID(sender)
            guard delegate.ui.completedExternalDrop?.isSameDrag(as: key) != true else { return reject(sender) }
            if let active = externalSession, active.id.sequence == key.sequence,
               active.id.pasteboardName == key.pasteboardName,
               (active.id != key || active.strings != strings) { return reject(sender) }
            if externalSession?.id != key {
                externalSession = (key, strings)
                externalStartOffset = nativeOutline?.enclosingScrollView?.contentView.bounds.minY
                if delegate.ui.draggingID != nil { delegate.ui.draggingID = nil }
                delegate.ui.listDropOwner = ownershipID
                delegate.updateExternal(strings, target: nil)
            }
        }
        // Arc animates move/before-or-after drops, but suppresses on-row drops.
        // Destination frames are set at commit.
        previewSequence = sender.draggingSequenceNumber
        lastWindowPoint = sender.draggingLocation
        lastDraggingInfo = sender
        delegate.autoscroller.windowDragLocation = sender.draggingLocation
        // The live sidebar forwards the session to AppKit's outline. Its
        // native vertical drag scroll drives subsequent clip changes.
        if nativeOutline == nil { delegate.autoscroller.update() }
        delegate.ui.listDropOwner = ownershipID
        if externalSession == nil {
            listDelegate(delegate).update(at: convert(sender.draggingLocation, from: nil), copying: internalOperation == .copy)
            guard let operation = internalOperation,
                  internalTargetIsValid(delegate.ui.listDrop?.target, operation: operation, delegate: delegate) else { return reject(sender) }
            // Arc returns at once when the dragging source is its own outline: an
            // internal row drag keeps one image for the whole session. A list row's
            // session now begins on this outline (SidebarRowInteractionView.
            // sessionAnchor), so CoreDrag no longer shrinks it and nothing is
            // re-sent. Other sources (Favorites tiles) still get the row image.
            if let source = sender.draggingSource as? SidebarRowInteractionView,
               !(source.sessionAnchor.map { self.isDescendant(of: $0) } ?? false) {
                source.useSidebarListDragImage(sender, width: bounds.width)
                delegate.ui.dragImageOwner = ownershipID
                imageSequence = sender.draggingSequenceNumber
            }
        }
        if internalOperation != .copy, case .insert? = delegate.ui.listDrop?.target { sender.animatesToDestination = true }
        else { sender.animatesToDestination = false }
        return internalOperation == .copy ? .copy : .move
    }

    private func internalTargetIsValid(_ target: SidebarListDrop.Target?, operation: SidebarDragOperation,
                                       delegate: SidebarListDropDelegate) -> Bool {
        guard let id = delegate.ui.draggingID else { return false }
        let ids = delegate.ui.group(for: id, in: delegate.store)
        switch target {
        case .insert(let parent, let index)?:
            return delegate.store.canPerformSidebarDrag(ids, to: parent, index: index, operation: operation)
        case .into(let parent)? where delegate.store.item(parent)?.isFolder == true:
            return delegate.store.canPerformSidebarDrag(ids, to: parent, index: nil, operation: operation)
        case .split?, .intoSplit?, .into?, nil:
            // The existing combine path moves originals. Option-copying into
            // a combined row is kept separate until Arc's behavior is known.
            return operation == .move
        }
    }

    private func reject(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.animatesToDestination = false
        restoreDragImage(sender)
        clearPreview(); finishLanding()
        return []
    }

    private func resolvedOperation(_ sender: NSDraggingInfo, payloadOperation: NSDragOperation,
                                   nativeOperation: NSDragOperation?) -> NSDragOperation {
        guard !payloadOperation.isEmpty else { return [] }
        if isExternalDrag, let externalStartOffset,
           nativeOutline?.enclosingScrollView?.contentView.bounds.minY != externalStartOffset,
           let onNativeExternalViewportUpdate {
            // The forwarding destination can receive a cached AppKit proposal
            // after native edge scrolling, even on mouse-up. Resolve against
            // the native row now under the unchanged window point.
            sender.animatesToDestination = false
            return onNativeExternalViewportUpdate(sender.draggingLocation) ? .move : []
        }
        // AppKit can reject an updated point without asking the data source
        // to validate again. Its rejection must invalidate the previous target
        // before prepare/commit; an old accepted boundary is not a fallback.
        if let externalSession, nativeOperation?.isEmpty != false {
            delegate?.updateExternal(externalSession.strings, target: nil)
            sender.animatesToDestination = false
            return []
        }
        if isExternalDrag, delegate?.ui.listDrop?.target == nil {
            sender.animatesToDestination = false
            return []
        }
        if !isExternalDrag {
            // Arc's validateDrop returned nil: NSDragOperationNone, so a
            // release here performs no drop and the session cancels.
            if nativeProposalRejected {
                delegate?.clearRejectedTarget()
                sender.animatesToDestination = false
                return []
            }
            delegate?.emitAcceptedInsertionFeedback()
        }
        if payloadOperation == .move, case .insert? = delegate?.ui.listDrop?.target { sender.animatesToDestination = true }
        else { sender.animatesToDestination = false }
        return payloadOperation
    }

    /// The native outline's validateDrop found Arc's tablist validator would
    /// reject AppKit's current proposal for this internal drag.
    func rejectNativeProposal() {
        nativeProposalRejected = true
        delegate?.clearRejectedTarget()
    }

    /// The native outline's validateDrop accepted AppKit's current proposal.
    func acceptNativeProposal() { nativeProposalRejected = false }

    /// The real NSOutlineView validator supplies this proposal. External .on
    /// is an absolute insertion at index 0 under the target, which is never a
    /// tab: the validator turns a tab's middle into an insertion below it.
    /// Arc does not route it through the internal-tab split action.
    @discardableResult
    func updateExternalNativeTarget(_ target: SidebarListDrop.Target?, strategy: SidebarExternalInsertionStrategy? = nil) -> Bool {
        guard let externalSession, let delegate,
              delegate.ui.listDropOwner == ownershipID else { return false }
        let validTarget = delegate.store.sidebarExternalDropLocation(target, in: delegate.space.id,
            adding: externalSession.strings.count) == nil ? nil : target
        delegate.updateExternal(externalSession.strings, target: validTarget, strategy: strategy)
        return validTarget != nil
    }

    func updateAfterScroll() {
        guard let point = lastWindowPoint, let delegate,
              delegate.ui.listDropOwner == ownershipID,
              delegate.autoscroller.anchor === self else { return }
        if isExternalDrag {
            if let info = lastDraggingInfo { _ = draggingUpdated(info) }
        } else {
            if let info = lastDraggingInfo { _ = draggingUpdated(info) }
            else { listDelegate(delegate).update(at: convert(point, from: nil)) }
            onNativeMarkerUpdate?()
        }
    }

    func clipBoundsDidChange() {
        guard let sequence = previewSequence, !scrollUpdateScheduled else { return }
        scrollUpdateScheduled = true
        // AppKit keeps the main run loop in event tracking while the pointer
        // is held at an edge. Revalidate the hover there before release.
        RunLoop.main.perform(inModes: [.common, .eventTracking]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scrollUpdateScheduled = false
                if self.previewSequence == sequence { self.updateAfterScroll() }
            }
        }
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        if let sender, let previewSequence, sender.draggingSequenceNumber != previewSequence { return }
        if let delegate, delegate.ui.listDropOwner == nil || delegate.ui.listDropOwner == ownershipID,
           let nativeOutline, nativeOutline.responds(to: #selector(NSView.draggingExited(_:))) {
            nativeOutline.draggingExited(sender)
        }
        clearPreview()
        if let sender { restoreDragImage(sender) }
    }
    override func draggingEnded(_ sender: NSDraggingInfo) {
        if let previewSequence, sender.draggingSequenceNumber != previewSequence {
            finishLanding(for: sender)
            return
        }
        // NSDraggingDestination callbacks are optional at runtime. In particular
        // NSOutlineView handles tracking but does not implement draggingEnded:.
        if let delegate, delegate.ui.listDropOwner == nil || delegate.ui.listDropOwner == ownershipID,
           let nativeOutline, nativeOutline.responds(to: #selector(NSView.draggingEnded(_:))) {
            nativeOutline.draggingEnded(sender)
        }
        clearPreview(); finishLanding(for: sender); restoreDragImage(sender)
    }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        finishLanding(for: sender)
        if let sender { restoreDragImage(sender) }
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { !draggingUpdated(sender).isEmpty }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard prepareForDragOperation(sender), let delegate else { return false }
        let animate = sender.animatesToDestination
        let wasExternal = isExternalDrag
        let sources = delegate.ui.draggingID.map { delegate.ui.group(for: $0, in: delegate.store) } ?? []
        var committedIDs: [UUID] = []
        let accepted: Bool
        if let externalSession {
            guard let drop = delegate.ui.listDrop, drop.externalStrings == externalSession.strings,
                  delegate.ui.completedExternalDrop?.isSameDrag(as: externalSession.id) != true else { clearPreview(); return false }
            let created = delegate.store.createTabsFromSidebarDrop(drop.externalStrings, in: delegate.space.id,
                target: drop.target, strategy: drop.externalInsertionStrategy)
            accepted = created != nil
            if let created {
                delegate.ui.completedExternalDrop = externalSession.id
                delegate.ui.onExternalSidebarTabsCreated?(created)
                // Next to a visible row the new tabs must be visible too. A drop
                // on a closed folder's own row keeps that folder closed.
                if case .relative? = drop.externalInsertionStrategy { delegate.store.revealExternallyDroppedTabs(created) }
            }
        } else {
            guard let operation = delegate.store.sidebarDragOperation(for: sources,
                    optionPressed: NSEvent.modifierFlags.contains(.option)) else { clearPreview(); return false }
            let result = listDelegate(delegate).commitItems(at: convert(sender.draggingLocation, from: nil), operation: operation)
            committedIDs = result ?? []
            accepted = result != nil
            if accepted { delegate.ui.completedInternalSidebarDrop = SidebarFavoritesDragSessionID(sender) }
        }
        // Arc finds no target view for external dragged items, so only internal rows
        // bind native landing frames.
        if accepted && animate && !wasExternal {
            finishLanding()
            landingUI = delegate.ui
            landingSequence = sender.draggingSequenceNumber
            delegate.ui.dragLandingIDs.removeAll()
            delegate.ui.dragLandingOwner = ownershipID
            let layout = SidebarListLayout(space: delegate.space, store: delegate.store)
            let destinations = Dictionary(zip(sources, committedIDs), uniquingKeysWith: { first, _ in first })
            // Equivalent to Arc's updateTargetFrames(forAccepting:outlineView:):
            // resolve the item after mutation, use its row bounds, reject a
            // missing/zero-height target, and hide that row for native landing.
            sender.enumerateDraggingItems(options: [], for: self, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
                guard let pasteboardItem = item.item as? NSPasteboardItem,
                      let data = pasteboardItem.data(forType: .init(UTType.crackSidebarItem.identifier)),
                      let value = try? JSONDecoder().decode(SidebarDragItem.self, from: data),
                      let destination = destinations[value.id],
                      let row = layout.rows.first(where: { $0.id == destination }) else { return }
                let indent = CGFloat(row.depth) * CrackMetrics.indent
                let frame = NSRect(x: 10 + indent, y: row.y + 3,
                                   width: max(0, self.bounds.width - 20 - indent), height: CrackMetrics.rowHeight)
                guard frame.height > 0, frame.width > 0 else { return }
                item.draggingFrame = frame
                delegate.ui.dragLandingIDs.insert(destination)
            }
        }
        clearPreview()
        return accepted
    }

    private func restoreDragImage(_ sender: NSDraggingInfo) {
        guard let ui = delegate?.ui, ui.dragImageOwner == ownershipID,
              imageSequence == sender.draggingSequenceNumber else { return }
        (sender.draggingSource as? SidebarDragImageSource)?.restoreSidebarDragImage(sender)
        ui.dragImageOwner = nil
        imageSequence = nil
    }
    private func clearPreview() {
        if let delegate {
            if delegate.ui.listDropOwner == nil || delegate.ui.listDropOwner == ownershipID {
                nativeOutline?.draggingExited(nil)
            }
            if delegate.autoscroller.anchor === self {
                delegate.autoscroller.stop()
                delegate.autoscroller.windowDragLocation = nil
            }
            if delegate.ui.listDropOwner == ownershipID { delegate.ui.listDrop = nil }
        }
        lastWindowPoint = nil
        lastDraggingInfo = nil
        previewSequence = nil
        externalSession = nil
        externalStartOffset = nil
        nativeProposalRejected = false
    }

    private func finishLanding(for sender: NSDraggingInfo? = nil) {
        if let sender, let landingSequence, sender.draggingSequenceNumber != landingSequence { return }
        if let landingUI, landingUI.dragLandingOwner == ownershipID {
            landingUI.dragLandingIDs.removeAll()
            landingUI.dragLandingOwner = nil
        }
        landingUI = nil
        landingSequence = nil
    }

    /// SwiftUI may replace this NSView before AppKit delivers conclusion. The
    /// removed destination must reveal its rows without cancelling a newer
    /// destination's preview, landing, or shared autoscroll callback.
    func invalidateDestination() {
        if let info = lastDraggingInfo { restoreDragImage(info) }
        clearPreview()
        finishLanding()
        if let scroller = delegate?.autoscroller, scroller.anchor === self {
            scroller.stop()
            scroller.onScroll = nil
            scroller.anchor = nil
        }
        delegate = nil
    }
}
