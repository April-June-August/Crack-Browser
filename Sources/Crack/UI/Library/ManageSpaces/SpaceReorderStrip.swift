import AppKit
import SwiftUI

/// Arc's Space management layout stores a drag source, proposed destination,
/// and drop gap separately from the persisted Space order. Its geometry is
/// 240-wide cards, 24-point gaps, and 48-point vertical margins. Native
/// collection dragging also preserves the cursor's grab point.
struct SpaceReorderStrip: NSViewRepresentable {
    let ids: [UUID]
    let card: (UUID) -> AnyView
    let addSpace: () -> AnyView
    let move: (UUID, Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = SpaceManagementScrollView()
        scroll.drawsBackground = false
        // Arc disables native titlebar inset adjustment on this inner strip as well
        // as the outer page.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none
        let collection = context.coordinator.makeCollectionView()
        collection.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        // The scroll view's viewport and the collection document have different
        // widths. Resizing the document with .width erases horizontal overflow.
        collection.autoresizingMask = []
        scroll.documentView = collection
        context.coordinator.collection = collection
        collection.reloadData()
        scroll.synchronizeDocumentSize()
        // Arc's page contains a default outer NSScrollView as well as this
        // horizontal strip. The strip explicitly rejects vertical elasticity;
        // the outer viewport owns the harmless whole-overview vertical bounce.
        return SpaceManagementPageScrollView(strip: scroll)
    }

    func updateNSView(_ page: NSScrollView, context: Context) {
        let scroll = (page as? SpaceManagementPageScrollView)?.strip ?? page
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let collection = coordinator.collection else { return }
        // The drag preview owns its temporary layout. A store observation must
        // not reorder the datasource underneath an active NSDraggingSession.
        if coordinator.draggedID == nil, coordinator.ids != ids {
            coordinator.ids = ids
            collection.reloadData()
        }
        for path in collection.indexPathsForVisibleItems() {
            guard let item = collection.item(at: path) as? SpaceManagementHostedItem else { continue }
            item.setContent(coordinator.content(at: path.item))
        }
        coordinator.layout.invalidateLayout()
        (scroll as? SpaceManagementScrollView)?.synchronizeDocumentSize()
        (page as? SpaceManagementPageScrollView)?.synchronizeViewport()
    }

    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        var parent: SpaceReorderStrip
        var ids: [UUID]
        let layout = SpaceManagementReorderLayout()
        weak var collection: NSCollectionView?
        var draggedID: UUID?
        private var accepted = false

        init(_ parent: SpaceReorderStrip) { self.parent = parent; ids = parent.ids }

        func makeCollectionView() -> NSCollectionView {
            let collection = SpaceManagementCollectionView()
            collection.backgroundColors = [.clear]
            collection.isSelectable = true
            collection.collectionViewLayout = layout
            collection.dataSource = self
            collection.delegate = self
            collection.register(SpaceManagementHostedItem.self, forItemWithIdentifier: .spaceManagementCard)
            collection.registerForDraggedTypes([.crackManagedSpace])
            collection.setDraggingSourceOperationMask(.move, forLocal: true)
            collection.setDraggingSourceOperationMask([], forLocal: false)
            return collection
        }

        func content(at index: Int) -> AnyView {
            index < ids.count ? parent.card(ids[index]) : parent.addSpace()
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { ids.count + 1 }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: .spaceManagementCard, for: indexPath) as! SpaceManagementHostedItem
            item.setContent(content(at: indexPath.item))
            return item
        }

        func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
            if ProcessInfo.processInfo.environment["CRACK_TRACE_SPACE_DRAG"] == "1" { NSLog("Space drag eligibility: paths=%@ location=%@", String(describing: indexPaths), NSStringFromPoint(event.locationInWindow)) }
            guard indexPaths.count == 1, let path = indexPaths.first, path.item < ids.count else { return false }
            // Arc's canDragItems path hit-tests for SpaceManagementDrggerView.
            // Tab rows, profile controls, and the ellipsis keep their own actions.
            var view = collectionView.window?.contentView?.hitTest(event.locationInWindow)
            while let candidate = view {
                if candidate is SpaceReorderHandleView { return true }
                view = candidate.superview
            }
            return false
        }

        func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
            guard indexPath.item < ids.count else { return nil }
            let item = NSPasteboardItem()
            item.setString(ids[indexPath.item].uuidString, forType: .crackManagedSpace)
            return item
        }

        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                            willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
            if ProcessInfo.processInfo.environment["CRACK_TRACE_SPACE_DRAG"] == "1" { NSLog("Space drag began: %@", String(describing: indexPaths)) }
            guard let index = indexPaths.first?.item, index < ids.count else { return }
            draggedID = ids[index]
            accepted = false
            session.draggingFormation = .none
            session.animatesToStartingPositionsOnCancelOrFail = true
            layout.source = index
            layout.destination = index
            layout.invalidateLayout()
        }

        func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                            proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                            dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
            let tracing = ProcessInfo.processInfo.environment["CRACK_TRACE_SPACE_DRAG"] == "1"
            if tracing {
                NSLog("Space drag validate: source=%@ sameCollection=%d location=%@ payloadMatch=%d sourceMask=%lu modifiers=%lu", String(describing: draggingInfo.draggingSource), draggingInfo.draggingSource as AnyObject? === collectionView ? 1 : 0, NSStringFromPoint(draggingInfo.draggingLocation), draggedID.map { draggingInfo.draggingPasteboard.string(forType: .crackManagedSpace) == $0.uuidString ? 1 : 0 } ?? 0, draggingInfo.draggingSourceOperationMask.rawValue, NSEvent.modifierFlags.rawValue)
            }
            guard draggingInfo.draggingSource as AnyObject? === collectionView,
                  let draggedID,
                  draggingInfo.draggingPasteboard.string(forType: .crackManagedSpace) == draggedID.uuidString else {
                if tracing { NSLog("Space drag validate result: operation=0 rejected by source/payload guard") }
                return []
            }
            let point = collectionView.convert(draggingInfo.draggingLocation, from: nil)
            let index = layout.dropIndex(at: point, count: ids.count)
            // AppKit's .before position addresses the original item sequence.
            // Our preview/model destination addresses the sequence after the
            // source is removed. Passing final slot 1 for source 0 would mean
            // "before original item 1", which AppKit rejects as a no-op before
            // it calls acceptDrop. Keep the conversion at this native boundary.
            let insertionIndex = SpaceManagementReorderLayout.insertionIndex(forFinalIndex: index, source: layout.source)
            proposedDropIndexPath.pointee = IndexPath(item: insertionIndex, section: 0) as NSIndexPath
            proposedDropOperation.pointee = .before
            if layout.destination != index {
                layout.destination = index
                animateLayout(in: collectionView)
            }
            draggingInfo.animatesToDestination = true
            if tracing {
                NSLog("Space drag validate result: operation=%lu proposed=%@ dropOperation=%ld localPoint=%@", NSDragOperation.move.rawValue, String(describing: proposedDropIndexPath.pointee), proposedDropOperation.pointee.rawValue, NSStringFromPoint(point))
            }
            return .move
        }

        func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                            indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
            if ProcessInfo.processInfo.environment["CRACK_TRACE_SPACE_DRAG"] == "1" { NSLog("Space drag accepted: %@", String(describing: indexPath)) }
            guard let id = draggedID, let from = ids.firstIndex(of: id), let to = layout.destination else { return false }
            accepted = true
            // Put the native drag image exactly into the proposed slot, including
            // its vertical alignment; AppKit handles the short settling animation.
            draggingInfo.animatesToDestination = true
            draggingInfo.enumerateDraggingItems(options: [], for: collectionView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
                item.draggingFrame = self.layout.cardFrame(slot: to)
            }
            ids.remove(at: from)
            ids.insert(id, at: to)
            layout.source = to
            layout.destination = to
            collectionView.reloadData()
            parent.move(id, to)
            return true
        }

        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                            endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
            if ProcessInfo.processInfo.environment["CRACK_TRACE_SPACE_DRAG"] == "1" { NSLog("Space drag ended: operation=%lu accepted=%d modifiers=%lu", operation.rawValue, accepted ? 1 : 0, NSEvent.modifierFlags.rawValue) }
            finishDrag(in: collectionView)
        }

        func finishDrag(in collectionView: NSCollectionView) {
            layout.source = nil
            layout.destination = nil
            draggedID = nil
            if !accepted {
                animateLayout(in: collectionView)
                if ids != parent.ids {
                    ids = parent.ids
                    collectionView.reloadData()
                }
            } else { layout.invalidateLayout() }
            // parent.ids can still be the pre-drop SwiftUI value until its next
            // update pass; do not replace the committed order with that snapshot.
            accepted = false
        }

        private func animateLayout(in collection: NSCollectionView) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                collection.animator().performBatchUpdates({ self.layout.invalidateLayout() }, completionHandler: nil)
            }
        }
    }
}

private extension NSUserInterfaceItemIdentifier {
    static let spaceManagementCard = NSUserInterfaceItemIdentifier("crack.space-management.card")
}
private extension NSPasteboard.PasteboardType {
    static let crackManagedSpace = NSPasteboard.PasteboardType("com.crack.manage-spaces.internal-reorder")
}

/// The Spaces page's outer, default vertical scroll viewport. It has no
/// vertical content range: its document follows the viewport, while the child
/// strip owns horizontal range. AppKit supplies default elasticity and its
/// native gesture/settling lifecycle.
final class SpaceManagementPageScrollView: NSScrollView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
    let strip: SpaceManagementScrollView
    private let page = NSCollectionView()
    private let pageLayout = NSCollectionViewFlowLayout()
    private let stripItem = NSCollectionViewItem()
    private var sizingPage = false
    private var lastGeometryTrace: String?

    init(strip: SpaceManagementScrollView) {
        self.strip = strip
        super.init(frame: .zero)
        drawsBackground = false
        autohidesScrollers = true
        automaticallyAdjustsContentInsets = false
        // Keep AppKit's default .automatic elasticity on this outer scroll view, as
        // Arc does. Arc's document is a one-item collection using the default flow
        // layout. Its native vertical scroller configuration and
        // wantsForwardedScrollEvents route the inner strip's vertical gestures to
        // this page, including when its content fits the viewport exactly.
        page.collectionViewLayout = pageLayout
        page.backgroundColors = [.clear]
        page.isSelectable = false
        page.dataSource = self
        page.delegate = self
        stripItem.view = strip
        documentView = page
        page.reloadData()
        synchronizeViewport()
    }

    required init?(coder: NSCoder) { nil }

    override func tile() {
        super.tile()
        synchronizeViewport()
    }

    override func layout() {
        super.layout()
        synchronizeViewport()
    }

    func synchronizeViewport() {
        guard !sizingPage else { return }
        if SpaceManagementScrollTrace.enabled, contentView.bounds.origin != .zero {
            SpaceManagementScrollTrace.geometry("outer.synchronize.entry", scroll: self,
                                                state: SpaceManagementScrollTrace.state(self))
        }
        sizingPage = true
        defer { sizingPage = false }
        let size = contentSize
        if page.frame.size != size {
            page.setFrameSize(size)
            pageLayout.invalidateLayout()
        }
        page.layoutSubtreeIfNeeded()
        // An existing flow-layout item can retain its narrow frame after the
        // outer clip view grows. Its single, zero-inset slot fills the viewport.
        if strip.frame.size != size { strip.setFrameSize(size) }
        strip.synchronizeDocumentSize()
        if SpaceManagementScrollTrace.enabled, contentView.bounds.origin != .zero {
            SpaceManagementScrollTrace.geometry("outer.synchronize.beforeReflect", scroll: self,
                                                state: SpaceManagementScrollTrace.state(self))
        }
        reflectScrolledClipView(contentView)
        traceGeometryIfChanged(stage: "outer.synchronize")
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { 1 }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        stripItem
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> NSSize {
        bounds.size
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        insetForSectionAt section: Int) -> NSEdgeInsets {
        NSEdgeInsetsZero
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        minimumInteritemSpacingForSectionAt section: Int) -> CGFloat { 0 }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        minimumLineSpacingForSectionAt section: Int) -> CGFloat { 0 }

    override func scrollWheel(with event: NSEvent) {
        SpaceManagementScrollTrace.wheel("outer.before", scroll: self, event: event)
        super.scrollWheel(with: event)
        SpaceManagementScrollTrace.wheel("outer.after", scroll: self, event: event)
        SpaceManagementScrollTrace.afterDispatch("outer.afterDispatch", scroll: self, event: event)
    }

    private func traceGeometryIfChanged(stage: String) {
        guard SpaceManagementScrollTrace.enabled else { return }
        let state = SpaceManagementScrollTrace.state(self)
        guard state != lastGeometryTrace else { return }
        lastGeometryTrace = state
        SpaceManagementScrollTrace.geometry(stage, scroll: self, state: state)
    }
}

/// Arc's own horizontal scroll view overrides this responder hook and returns
/// true exactly for axis 1 (horizontal). Without it, a nested vertical tab
/// list can consume horizontal trackpad/wheel gestures.
final class SpaceManagementScrollView: NSScrollView {
    private var sizingDocument = false
    private var lastGeometryTrace: String?

    override func tile() {
        super.tile()
        synchronizeDocumentSize()
    }

    override func layout() {
        super.layout()
        synchronizeDocumentSize()
    }

    /// NSCollectionView's custom layout reports its extent but does not grow the
    /// scroll document for us. Keep that extent as the document width and use the
    /// current clip-view height for cards, on both model updates and window resize.
    func synchronizeDocumentSize() {
        guard !sizingDocument,
              let collection = documentView as? NSCollectionView,
              let layout = collection.collectionViewLayout else { return }
        sizingDocument = true
        defer { sizingDocument = false }
        let size = layout.collectionViewContentSize
        guard collection.frame.size != size else { return }
        collection.setFrameSize(size)
        layout.invalidateLayout()
        let clampedOrigin = contentView.constrainBoundsRect(contentView.bounds).origin
        if contentView.bounds.origin != clampedOrigin {
            SpaceManagementScrollTrace.geometry("inner.clamp.before", scroll: self,
                                                state: SpaceManagementScrollTrace.state(self))
            contentView.scroll(to: clampedOrigin)
        }
        reflectScrolledClipView(contentView)
        traceGeometryIfChanged(stage: "inner.synchronize")
    }

    private func traceGeometryIfChanged(stage: String) {
        guard SpaceManagementScrollTrace.enabled else { return }
        let state = SpaceManagementScrollTrace.state(self)
        guard state != lastGeometryTrace else { return }
        lastGeometryTrace = state
        SpaceManagementScrollTrace.geometry(stage, scroll: self, state: state)
    }

    override func wantsForwardedScrollEvents(for axis: NSEvent.GestureAxis) -> Bool { axis == .horizontal }
    override func scrollWheel(with event: NSEvent) {
        if ProcessInfo.processInfo.environment["CRACK_TRACE_SPACE_DRAG"] == "1" {
            NSLog("Spaces scroll: dx=%.2f dy=%.2f document=%@ visible=%@", event.scrollingDeltaX, event.scrollingDeltaY, NSStringFromRect(documentView?.frame ?? .zero), NSStringFromRect(documentVisibleRect))
        }
        SpaceManagementScrollTrace.wheel("inner.before", scroll: self, event: event)
        super.scrollWheel(with: event)
        SpaceManagementScrollTrace.wheel("inner.after", scroll: self, event: event)
        SpaceManagementScrollTrace.afterDispatch("inner.afterDispatch", scroll: self, event: event)
    }
}

/// Read-only instrumentation for isolated Manage regression builds. Geometry
/// and routing observations never change the event, responder or scroll bounds.
@MainActor private enum SpaceManagementScrollTrace {
    static var enabled: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["CRACK_TRACE_MANAGE_SCROLL"] == "1"
            && (environment["CRACK_DATA_DIR"] != nil
                || Bundle.main.object(forInfoDictionaryKey: "CRACKIsolatedDataSubdirectory") != nil)
    }

    static func state(_ scroll: NSScrollView) -> String {
        "class=\(NSStringFromClass(type(of: scroll))) frame=\(NSStringFromRect(scroll.frame)) "
            + "clipBounds=\(NSStringFromRect(scroll.contentView.bounds)) clipFrame=\(NSStringFromRect(scroll.contentView.frame)) "
            + "document=\(scroll.documentView.map { NSStringFromRect($0.frame) } ?? "nil") "
            + "elasticH=\(scroll.horizontalScrollElasticity.rawValue) elasticV=\(scroll.verticalScrollElasticity.rawValue) "
            + "hasH=\(scroll.hasHorizontalScroller) hasV=\(scroll.hasVerticalScroller) "
            + "hiddenH=\(scroll.horizontalScroller.map { String($0.isHidden) } ?? "nil") "
            + "hiddenV=\(scroll.verticalScroller.map { String($0.isHidden) } ?? "nil") "
            + "next=\(scroll.nextResponder.map { NSStringFromClass(type(of: $0)) } ?? "nil")"
    }

    static func geometry(_ stage: String, scroll: NSScrollView, state: String) {
        guard enabled else { return }
        NSLog("Manage elastic %@ id=%@ %@", stage, String(describing: ObjectIdentifier(scroll)), state)
    }

    static func wheel(_ stage: String, scroll: NSScrollView, event: NSEvent) {
        guard enabled else { return }
        NSLog("Manage elastic %@ event=%.6f phase=%lu momentum=%lu precise=%d dx=%.3f dy=%.3f id=%@ %@",
              stage, event.timestamp, event.phase.rawValue, event.momentumPhase.rawValue,
              event.hasPreciseScrollingDeltas ? 1 : 0, event.scrollingDeltaX, event.scrollingDeltaY,
              String(describing: ObjectIdentifier(scroll)), state(scroll))
    }

    static func afterDispatch(_ stage: String, scroll: NSScrollView, event: NSEvent) {
        guard enabled else { return }
        DispatchQueue.main.async { [weak scroll] in
            guard let scroll else { return }
            wheel(stage, scroll: scroll, event: event)
        }
    }
}

private final class SpaceManagementCollectionView: NSCollectionView {
    override var isFlipped: Bool { true }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        collectionViewLayout?.invalidateLayout()
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if ProcessInfo.processInfo.environment["CRACK_TRACE_SPACE_DRAG"] == "1" {
            NSLog("Space drag destination exited: location=%@", sender.map { NSStringFromPoint($0.draggingLocation) } ?? "nil")
        }
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let result = super.prepareForDragOperation(sender)
        if ProcessInfo.processInfo.environment["CRACK_TRACE_SPACE_DRAG"] == "1" {
            NSLog("Space drag destination prepare: result=%d location=%@ sourceMask=%lu modifiers=%lu", result ? 1 : 0,
                  NSStringFromPoint(sender.draggingLocation), sender.draggingSourceOperationMask.rawValue, NSEvent.modifierFlags.rawValue)
        }
        return result
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if ProcessInfo.processInfo.environment["CRACK_TRACE_SPACE_DRAG"] == "1" {
            NSLog("Space drag destination perform began: location=%@ sourceMask=%lu modifiers=%lu", NSStringFromPoint(sender.draggingLocation), sender.draggingSourceOperationMask.rawValue, NSEvent.modifierFlags.rawValue)
        }
        let result = super.performDragOperation(sender)
        if ProcessInfo.processInfo.environment["CRACK_TRACE_SPACE_DRAG"] == "1" {
            NSLog("Space drag destination perform ended: result=%d", result ? 1 : 0)
        }
        return result
    }
}

private final class SpaceManagementHostedItem: NSCollectionViewItem {
    private var host: NSHostingView<AnyView>?
    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        // Arc explicitly leaves the card root's masksToBounds disabled;
        // its independent shadow extends beyond the rounded theme container.
        view.layer?.masksToBounds = false
    }
    override var draggingImageComponents: [NSDraggingImageComponent] {
        guard let snapshot = ManagedSpaceDragSnapshot.image(for: view) else { return [] }
        let component = NSDraggingImageComponent(key: .icon)
        component.contents = snapshot
        component.frame = CGRect(origin: .zero, size: view.bounds.size)
        return [component]
    }
    func setContent(_ content: AnyView) {
        if let host { host.rootView = AnyView(content.focusEffectDisabled()); return }
        let host = NSHostingView(rootView: AnyView(content.focusEffectDisabled()))
        host.sizingOptions = []
        host.frame = view.bounds
        host.autoresizingMask = [.width, .height]
        view.addSubview(host)
        self.host = host
    }
}

/// A gap is part of the proposed layout, not a reordered persisted model.
/// AppKit can therefore reverse it and snap the drag image back on Escape.
final class SpaceManagementReorderLayout: NSCollectionViewLayout {
    // Arc exposes this selector even on its base NSCollectionViewLayout subclass.
    // AppKit asks it when configuring the enclosing scroll view during deferred
    // collection layout.
    @objc var scrollDirection: NSCollectionView.ScrollDirection { .horizontal }
    static let cardWidth: CGFloat = 240
    static let spacing: CGFloat = 24
    static let verticalInset: CGFloat = 48
    var source: Int?
    var destination: Int?
    private var attributes: [IndexPath: NSCollectionViewLayoutAttributes] = [:]

    var viewportHeight: CGFloat { max(256, collectionView?.enclosingScrollView?.contentSize.height ?? 400) }
    func cardFrame(slot: Int) -> CGRect {
        CGRect(x: Self.spacing + CGFloat(slot) * (Self.cardWidth + Self.spacing), y: Self.verticalInset,
               width: Self.cardWidth, height: viewportHeight - 2 * Self.verticalInset)
    }
    func dropIndex(at point: NSPoint, count: Int) -> Int {
        min(max(Int(floor((point.x - Self.spacing / 2) / (Self.cardWidth + Self.spacing))), 0), max(0, count - 1))
    }
    static func insertionIndex(forFinalIndex index: Int, source: Int?) -> Int {
        guard let source, source < index else { return index }
        return index + 1
    }
    static func displayedSlot(for index: Int, source: Int?, destination: Int?) -> Int {
        guard let source, let destination else { return index }
        if index == source { return destination }
        if source < destination, index > source, index <= destination { return index - 1 }
        if source > destination, index >= destination, index < source { return index + 1 }
        return index
    }
    override func prepare() {
        super.prepare()
        attributes.removeAll(keepingCapacity: true)
        guard let collectionView, collectionView.numberOfSections > 0 else { return }
        let count = collectionView.numberOfItems(inSection: 0)
        for index in 0..<count {
            let path = IndexPath(item: index, section: 0)
            let item = NSCollectionViewLayoutAttributes(forItemWith: path)
            let slot = Self.displayedSlot(for: index, source: source, destination: destination)
            if index == count - 1 {
                item.frame = CGRect(x: Self.spacing + CGFloat(index) * (Self.cardWidth + Self.spacing),
                                    y: (viewportHeight - 48) / 2, width: 48, height: 48)
            } else { item.frame = cardFrame(slot: slot) }
            item.alpha = index == source ? 0 : 1
            attributes[path] = item
        }
    }
    override var collectionViewContentSize: NSSize {
        let spaces = max(0, (collectionView?.numberOfItems(inSection: 0) ?? 1) - 1)
        return NSSize(width: max(collectionView?.enclosingScrollView?.contentSize.width ?? 0,
                                 Self.spacing + CGFloat(spaces) * (Self.cardWidth + Self.spacing) + 48 + Self.spacing),
                      height: viewportHeight)
    }
    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        attributes.values.filter { $0.frame.intersects(rect) }
    }
    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? { attributes[indexPath] }
    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool { true }
    override func layoutAttributesForDropTarget(at pointInCollectionView: NSPoint) -> NSCollectionViewLayoutAttributes? {
        let count = max(0, (collectionView?.numberOfItems(inSection: 0) ?? 1) - 1)
        let finalIndex = dropIndex(at: pointInCollectionView, count: count)
        return layoutAttributesForInterItemGap(before: IndexPath(item: Self.insertionIndex(forFinalIndex: finalIndex, source: source), section: 0))
    }
    override func layoutAttributesForInterItemGap(before indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        // Returning nil lets NSCollectionView infer and paint its default blue
        // insertion bar. Arc returns the factory's inter-item gap attribute without a
        // frame override; shifted card attributes provide the visible hole.
        let gap = NSCollectionViewLayoutAttributes(forInterItemGapBefore: indexPath)
        gap.frame = .zero
        gap.alpha = 0
        return gap
    }
}

struct SpaceReorderHandle: NSViewRepresentable {
    let image: NSImage?
    let hoverBackground: NSColor
    func makeNSView(context: Context) -> SpaceReorderHandleView {
        let view = SpaceReorderHandleView()
        view.image = image
        view.hoverBackground = hoverBackground
        return view
    }
    func updateNSView(_ view: SpaceReorderHandleView, context: Context) {
        view.image = image
        view.hoverBackground = hoverBackground
    }
}

final class SpaceReorderHandleView: NSView {
    private let glyphView = SpaceReorderHandleImageView(frame: .zero)
    var image: NSImage? { didSet { glyphView.image = image } }
    var hoverBackground: NSColor = .clear { didSet { needsDisplay = true } }
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        glyphView.imageScaling = .scaleNone
        addSubview(glyphView)
        setArcTooltip("Drag to Reorder Space")
        setAccessibilityElement(true)
        setAccessibilityLabel("Drag to Reorder Space")
        setAccessibilityRole(.image)
    }
    required init?(coder: NSCoder) { nil }
    // Crack adaptation: the main window is movable by its background, and a
    // transparent NSView defaults to true here. Only the 16-point glyph (an
    // NSControl) blocked window moves, so a press on the rest of the 28-point
    // handle started a Space drag while the window followed the pointer.
    // Arc's dragger does not override this; how Arc avoids the move is unresolved.
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: NSTrackingArea.Options(rawValue: 0x223), owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func updateLayer() {
        super.updateLayer()
        layer?.cornerRadius = 6
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (hovered ? hoverBackground : .clear).cgColor
        }
    }
    override func mouseDown(with event: NSEvent) {
        if ProcessInfo.processInfo.environment["CRACK_TRACE_SPACE_DRAG"] == "1" { NSLog("Space drag handle mouseDown: %@", NSStringFromPoint(event.locationInWindow)) }
        var ancestor = superview
        while let candidate = ancestor {
            if let collection = candidate as? NSCollectionView {
                collection.mouseDown(with: event)
                return
            }
            ancestor = candidate.superview
        }
    }
    override func layout() {
        super.layout()
        glyphView.frame = CGRect(x: bounds.midX - 8, y: bounds.midY - 8, width: 16, height: 16)
    }
}

private final class SpaceReorderHandleImageView: NSImageView {
    // Native collection drag ownership belongs to the handle, not the image.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
