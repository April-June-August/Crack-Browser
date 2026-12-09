#if CRACK_SIDEBAR_LAB
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Calls the production AppKit destination with window coordinates. This
/// verifies conversion/layout and model commit, not WindowServer animation.
@MainActor private final class SidebarTestDraggingInfo: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingLocation: NSPoint
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .stack
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    let draggingItem: NSDraggingItem
    init(id: UUID, point: NSPoint, window: NSWindow?) {
        draggingLocation = point; draggingDestinationWindow = window
        let writer = NSPasteboardItem()
        writer.setData(try! JSONEncoder().encode(SidebarDragItem(id: id)), forType: .init(UTType.crackSidebarItem.identifier))
        draggingItem = NSDraggingItem(pasteboardWriter: writer)
        draggingItem.setDraggingFrame(NSRect(x: -999, y: -999, width: 200, height: 40), contents: NSImage(size: NSSize(width: 200, height: 40)))
        super.init()
        draggingPasteboard.writeObjects([writer])
    }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        var stop = ObjCBool(false); block(draggingItem, 0, &stop)
    }
    func resetSpringLoading() {}
}

extension SidebarPerformanceLab {
    static func verify(store: SidebarStore, ui: SidebarUIState, host: NSView) async -> [String: Any] {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            if !value() { fputs("Sidebar regression failed: \(message)\n", stderr); exit(3) }
            checks += 1
        }
        var stage = "initial-space"
        var settleSequence = 0
        func settle() async {
            settleSequence += 1
            let label = "\(stage)#\(settleSequence)"
            var lastDocumentObservation: String?
            func snapshotMismatch() -> String? {
                let focused = store.focusedSpaceID
                let outline = nestedScrollViews(host).compactMap { $0.documentView as? SidebarNativeOutlineView }.first { outline in
                    outline.subviews.contains { ($0 as? SidebarListDropView)?.delegate?.space.id == focused }
                }
                guard let outline else { return "Focused Space has no mounted native outline" }
                let target = SidebarListLayout(space: store.focusedSpace, store: store, draggedItemIDs: ui.sidebarDraggedItemIDs(in: store))
                let entries = SidebarNativeListEntry.snapshot(target)
                guard outline.numberOfRows == entries.count else { return "Row count \(outline.numberOfRows) != \(entries.count)" }
                let height = entries.reduce(SidebarNativeOutlineView.bottomInset) { $0 + $1.nativeRowHeight }
                let viewportHeight = outline.enclosingScrollView?.contentView.bounds.height ?? 0
                let documentBefore = outline.bounds.height
                var y: CGFloat = 0
                var lastRowMaxY: CGFloat = 0
                var rowMismatch: String?
                for (index, entry) in entries.enumerated() {
                    let rect = outline.rect(ofRow: index)
                    if rowMismatch == nil && !(abs(rect.minY - y) < 1 && abs(rect.height - entry.nativeRowHeight) < 1) {
                        rowMismatch = "Native row \(index) \(rect) != y \(y), height \(entry.nativeRowHeight)"
                    }
                    lastRowMaxY = rect.maxY
                    y += entry.nativeRowHeight
                }
                let documentAfter = outline.bounds.height
                let observation = String(format: "docBefore=%.2f lastRow.maxY=%.2f docAfter=%.2f target=%.2f",
                                         Double(documentBefore), Double(lastRowMaxY), Double(documentAfter), Double(height))
                if observation != lastDocumentObservation {
                    FileHandle.standardError.write(Data("Sidebar settle \(label): \(observation)\n".utf8))
                    lastDocumentObservation = observation
                }
                if let rowMismatch { return rowMismatch }
                guard documentAfter + 1 >= height,
                      abs(max(0, documentAfter - viewportHeight) - max(0, height - viewportHeight)) <= 1 else {
                    return "Document height \(documentAfter) differs from row extent plus inset \(height)"
                }
                let expected = Dictionary(uniqueKeysWithValues: target.rows.map { ($0.id, $0.y + 3) })
                // Native rects can reach their targets while AppKit's row-view
                // frames are still animating. Observe the actual mounted cell
                // content as well, rather than trusting a fixed settling delay.
                for row in nativeRows(outline) where !row.bounds.intersection(row.visibleRect).isEmpty {
                    guard let targetY = expected[row.itemID] else { continue }
                    let actualY = row.convert(row.bounds, to: outline).minY
                    guard abs(actualY - targetY) < 1 else { return "Mounted row \(row.itemID) y \(actualY) != \(targetY)" }
                    guard let recorded = ui.rowFrames[row.itemID], abs(recorded.minY - targetY) < 1 else {
                        return "Published drop frame for \(row.itemID) has not reached \(targetY)"
                    }
                }
                return nil
            }
            let deadline = ProcessInfo.processInfo.systemUptime + 3
            var mismatch = "Snapshot update has not run"
            repeat {
                host.layoutSubtreeIfNeeded()
                await pause(0.01)
                host.layoutSubtreeIfNeeded()
                guard let current = snapshotMismatch() else { return }
                mismatch = current
            } while ProcessInfo.processInfo.systemUptime < deadline
            check(false, "Native outline snapshot failed to settle before deadline at \(label): \(mismatch)")
        }
        func currentScroll() -> NSScrollView {
            nativeRows(host).first { row in
                store.spaceID(ofItem: row.itemID) == store.focusedSpaceID && !store.isFavorite(row.itemID)
            }!.enclosingScrollView!
        }
        func scroll(_ y: CGFloat) async {
            let sv = currentScroll(), clip = sv.contentView
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin)
            sv.reflectScrolledClipView(clip); await settle()
        }
        func layout() -> SidebarListLayout { SidebarListLayout(space: store.focusedSpace, store: store) }
        func visibleRows() -> [SidebarRowInteractionView] {
            nativeRows(host).filter { row in
                let rect = row.convert(row.bounds, to: host)
                return rect.intersects(host.bounds) && !row.bounds.intersection(row.visibleRect).isEmpty
            }
        }

        store.focusSpace(store.orderedSpaces[0].id); await pause(0.5); await settle(); await scroll(0)
        let space = store.focusedSpace
        let initial = layout()
        check(nativeRows(host).count < 160, "Mounted rows must remain bounded, including neighbour Spaces")
        check(!visibleRows().isEmpty, "Rows visible at top")
        // Check measured NSView geometry against the same model used for drag
        // targets, not just a second copy of the layout arithmetic.
        func checkGeometry() {
            let sv = currentScroll()
            let offset = sv.contentView.bounds.minY
            for row in visibleRows() {
                guard let expected = layout().rows.first(where: { $0.id == row.itemID }) else { continue }
                let rect = row.convert(row.bounds, to: sv.contentView)
                let actualY = sv.contentView.isFlipped ? rect.minY : sv.contentView.bounds.maxY - rect.maxY + offset
                check(abs(actualY - (expected.y + 3)) < 1, "Native row geometry vs layout: actual \(actualY), expected \(expected.y + 3)")
                if let recorded = ui.rowFrames[row.itemID] { check(abs(recorded.minY - expected.y - 3) < 1, "Drop geometry agrees with layout") }
            }
        }
        checkGeometry()
        func nativeRowHost(containing view: NSView) -> NSView? {
            var ancestor: NSView? = view
            while let candidate = ancestor {
                if let rowHost = candidate as? any SidebarNativeRowView { return rowHost }
                ancestor = candidate.superview
            }
            return nil
        }
        if let source = visibleRows().first(where: {
            store.item($0.itemID)?.isTab == true && store.spaceID(ofItem: $0.itemID) == space.id
                && $0.enclosingScrollView?.documentView is SidebarNativeOutlineView
        }) {
            stage = "drag-source-retention"
            // NSOutlineView detaches offscreen row views. Retention means that
            // the native hosting tree stays alive, not that it stays mounted.
            weak var sourceHost = nativeRowHost(containing: source)
            check(sourceHost != nil, "List drag source belongs to the native outline hosting tree")
            ui.dragSourceSpaceID = space.id; ui.draggingID = source.itemID
            await scroll(initial.height)
            check(sourceHost != nil && sourceHost?.window == nil && source.window == nil,
                  "Autoscroll retains the detached native drag source hosting tree beyond overscan")
            check(ui.draggingID == source.itemID, "Autoscroll does not clear the active drag")
            await scroll(0)
            check(nativeRows(host).contains(where: { $0 === source }), "Scrolling back remounts the same native drag source")
            await scroll(initial.height)
            ui.draggingID = nil; await settle()
            // The benchmark retains its hover candidates/stable source in the
            // caller. Its native/SwiftUI graph is not an isolated deallocation
            // boundary. Verify the observable production drag state and detachment
            // here; do not make collection timing a prerequisite for the drop tests.
            check(ui.draggingID == nil && ui.dragSourceSpaceID == nil && source.window == nil,
                  "Ending the drag clears source state and leaves its offscreen view detached")
            await scroll(0)
        }
        stage = "large-scroll"
        await scroll(initial.height)
        if let last = initial.rows.last {
            if !visibleRows().contains(where: { $0.itemID == last.id }) {
                let sv = currentScroll()
                fputs("Scroll diagnostic: space=\(space.title), layoutHeight=\(initial.height), clip=\(sv.contentView.bounds), document=\(String(describing: sv.documentView?.frame)), savedOffset=\(String(describing: ui.spaceScrollOffsets[space.id])), visible=\(visibleRows().map { store.item($0.itemID)?.displayTitle ?? $0.itemID.uuidString }), allScrolls=\(nestedScrollViews(host).map { $0.convert($0.bounds, to: host) })\n", stderr)
            }
            check(visibleRows().contains(where: { $0.itemID == last.id }), "Last tab is reachable after large scroll jump")
        }
        checkGeometry()
        check(nativeRows(host).count < 160, "Rows are released after scrolling")

        // Requesting a rename does not issue a sidebar reveal.
        if let first = initial.rows.first(where: { $0.item.isTab }) {
            stage = "offscreen-rename"
            let scroll = currentScroll()
            let offset = scroll.contentView.bounds.minY
            let wasVisible = visibleRows().contains { $0.itemID == first.id }
            ui.renamingID = first.id; await settle()
            let isVisible = visibleRows().contains { $0.itemID == first.id }
            check(abs(scroll.contentView.bounds.minY - offset) < 1 && isVisible == wasVisible,
                  "Rename preserves the sidebar viewport and target visibility")
            ui.renamingID = nil; await settle()
        }
        await scroll(0)
        if let folder = initial.rows.first(where: { $0.item.isFolder }) {
            stage = "folder-collapse"
            let openCount = layout().rows.count
            let removalDeadline = ProcessInfo.processInfo.systemUptime + 3
            store.setExpanded(folder.id, false); await settle()
            let collapsed = layout()
            check(collapsed.rows.count < openCount, "Closing folder removes its descendants from layout")
            // Collapse deliberately keeps the selected descendant peeked.
            // Split panes share their containing sidebar row, so every pane
            // remains valid when that split row is in the collapsed snapshot.
            let listed = Set(collapsed.rows.map(\.id))
            let descendants = Set(store.tabs(under: folder.id).map { store.splitContaining($0.id)?.id ?? $0.id })
            let unlisted = descendants.subtracting(listed)
            func remainingUnlistedRows() -> Set<UUID> {
                Set(nativeRows(host).compactMap { row in
                    let rowID = store.splitContaining(row.itemID)?.id ?? row.itemID
                    return unlisted.contains(rowID) ? rowID : nil
                })
            }
            var remaining = remainingUnlistedRows()
            while !remaining.isEmpty && ProcessInfo.processInfo.systemUptime < removalDeadline {
                await pause(0.01)
                host.layoutSubtreeIfNeeded()
                remaining = remainingUnlistedRows()
            }
            check(remaining.isEmpty, "Collapsed folder releases unlisted child rows; remaining \(remaining.count), sample \(remaining.prefix(5))")
            stage = "folder-reopen"
            store.setExpanded(folder.id, true); await settle()
            check(layout().rows.count == openCount, "Reopening folder restores flattened order")
            checkGeometry()
        }
        // Drive the real native destination. A fixed pointer must produce a
        // stable insertion boundary even while feedback is redrawn repeatedly.
        func nativeDropViews(_ view: NSView) -> [SidebarListDropView] {
            (view as? SidebarListDropView).map { [$0] } ?? view.subviews.flatMap(nativeDropViews)
        }
        if let surface = nativeDropViews(host).first(where: { $0.delegate?.space.id == space.id }),
           let donor = layout().rows.last(where: { $0.item.isTab }),
           let target = layout().rows.first(where: { $0.item.isTab && $0.section == .pinned && $0.id != donor.id }),
           let frame = ui.rowFrames[target.id] {
            stage = "native-outline-drop"
            let oldHaptics = store.settings.hapticFeedbackOnReorder
            store.settings.hapticFeedbackOnReorder = false
            let info = SidebarTestDraggingInfo(id: donor.id,
                point: surface.convert(CGPoint(x: frame.midX, y: frame.minY + 2), to: nil), window: surface.window)
            check(surface.nativeOutline is SidebarNativeOutlineView && surface.nativeOutline?.window != nil,
                  "Production destination forwards to a real mounted native outline")
            check(surface.draggingEntered(info) == .move, "Native destination accepts sidebar payload")
            let expected = ui.listDrop
            // NSDraggingDestination has optional Objective-C methods. The real
            // outline does not necessarily implement every terminal callback;
            // Escape/exit must still clear the production destination safely.
            surface.draggingExited(info)
            check(ui.listDrop == nil && ui.dragLandingIDs.isEmpty, "Native outline exit clears the destination preview")
            check(surface.draggingEntered(info) == .move && ui.listDrop == expected, "Native outline accepts reentry after exit")
            surface.draggingEnded(info)
            surface.draggingEnded(info)
            check(ui.listDrop == nil && ui.dragLandingIDs.isEmpty, "Native outline cancellation and repeated termination are safe")
            check(surface.draggingEntered(info) == .move && ui.listDrop == expected, "A later session can enter after native cancellation")
            for _ in 0..<30 { _ = surface.draggingUpdated(info); await settle(); check(ui.listDrop == expected, "Stationary native drag has no insertion feedback oscillation") }
            await scroll(400)
            surface.updateAfterScroll()
            check(ui.listDrop?.target != expected?.target, "Scrolling under a stationary window pointer updates the insertion target")
            if let line = ui.listDrop?.line {
                let windowLine = surface.convert(NSPoint(x: line.minX, y: line.y), to: nil)
                check(abs(windowLine.y - info.draggingLocation.y) <= SidebarListLayout.stride,
                      "Insertion line remains at the stationary pointer after actual NSScrollView scrolling")
            } else { check(false, "Scrolled native insertion retains a visible boundary") }
            await scroll(0)
            surface.updateAfterScroll()
            check(ui.listDrop == expected, "Scrolling back restores the original insertion boundary")
            // A tab held over the centre of a pinned tab combines into a split
            // (Arc's tab-on-tab combine: enter after 0.2 s, exit after 0.01 s). The
            // pointer is right of the row's midline, so the dragged tab takes the
            // trailing pane.
            let count = store.items.values.filter(\.isFolder).count
            let centre = surface.convert(CGPoint(x: frame.midX + 4, y: frame.midY - 1), to: nil)
            info.draggingLocation = centre
            ui.draggingID = donor.id
            _ = surface.draggingUpdated(info)
            check(ui.listDrop?.target == .split(with: target.id, leading: false),
                  "Pinned tab centre offers a trailing split, never a folder (actual target: \(String(describing: ui.listDrop?.target)))")
            check(ui.splitDropPreviewReadyID == nil && ui.rowStates.state(for: target.id).drop.combine == nil,
                  "The split preview waits for Arc's 0.2 s row delay")
            try? await Task.sleep(nanoseconds: 300_000_000)
            await settle()
            check(ui.splitDropPreviewReadyID == target.id
                  && ui.rowStates.state(for: target.id).drop.combine == .init(leading: false, dragged: donor.id),
                  "After the delay the target row shows the split preview with the empty slot trailing")
            info.draggingLocation = surface.convert(CGPoint(x: frame.midX - 4, y: frame.midY - 1), to: nil)
            _ = surface.draggingUpdated(info)
            check(ui.listDrop?.target == .split(with: target.id, leading: true), "Left of the midline the dragged tab leads")
            check(store.items.values.filter(\.isFolder).count == count, "Hovering a tab centre creates no folder")
            // Back to the top edge for the insertion commit below.
            info.draggingLocation = surface.convert(CGPoint(x: frame.midX, y: frame.minY + 2), to: nil)
            _ = surface.draggingUpdated(info)
            try? await Task.sleep(nanoseconds: 50_000_000)
            await settle()
            check(ui.listDrop?.target == .insert(parent: target.item.parentID!, index: store.item(target.item.parentID!)!.children.firstIndex(of: target.id)!)
                  && ui.splitDropPreviewReadyID == nil,
                  "Leaving the centre restores the insertion boundary and drops the split preview")
            check(surface.prepareForDragOperation(info) && info.animatesToDestination, "Insertion uses native destination animation")
            check(surface.performDragOperation(info), "Native destination commits")
            let landed = layout().rows.first(where: { $0.id == donor.id })!
            check(abs(info.draggingItem.draggingFrame.minY - landed.y - 3) < 1 && info.draggingItem.draggingFrame.height == CrackMetrics.rowHeight,
                  "Drag image destination is the new row frame, never the entire list")
            check(store.items.values.filter(\.isFolder).count == count, "Pinned tab drop does not create a folder")
            stage = "native-outline-drop-ended"
            surface.concludeDragOperation(info)
            check(ui.dragLandingIDs.isEmpty, "Native conclusion reveals the landing row")
            surface.draggingEnded(info)
            check(ui.listDrop == nil && ui.dragLandingIDs.isEmpty, "Native termination after conclusion leaves no preview or hidden row")
            await settle()

            // A later session must survive a delayed completion from the old
            // session. Replacing its destination must also release row opacity
            // even if AppKit never calls conclude on that removed NSView.
            if let secondDonor = layout().rows.last(where: { $0.item.isTab }),
               let secondTarget = layout().rows.first(where: { $0.item.isTab && $0.id != secondDonor.id }),
               let secondFrame = ui.rowFrames[secondTarget.id], let productionDelegate = surface.delegate {
                stage = "native-destination-replacement"
                let secondInfo = SidebarTestDraggingInfo(id: secondDonor.id,
                    point: surface.convert(CGPoint(x: secondFrame.midX, y: secondFrame.minY + 2), to: nil), window: surface.window)
                secondInfo.draggingSequenceNumber = 2
                check(surface.performDragOperation(secondInfo) && ui.dragLandingIDs.contains(secondDonor.id), "A later native insertion owns its landing row")
                surface.concludeDragOperation(info)
                check(ui.dragLandingIDs.contains(secondDonor.id), "Old session conclusion cannot reveal the current session's landing row")

                let replacement = SidebarListDropView(frame: surface.frame)
                replacement.delegate = productionDelegate
                surface.superview?.addSubview(replacement)
                productionDelegate.autoscroller.anchor = replacement
                productionDelegate.autoscroller.onScroll = { [weak replacement] in replacement?.updateAfterScroll() }
                // The committed drop completed session 2, which the destination
                // now ignores (completedInternalSidebarDrop), and left the donor
                // right above its old target, where the same point is a no-op.
                // Enter the replacement as a new session over the next row so
                // it owns a real preview.
                secondInfo.draggingSequenceNumber = 3
                if let parent = store.item(secondTarget.id)?.parentID, let siblings = store.item(parent)?.children,
                   let at = siblings.firstIndex(of: secondTarget.id), siblings.indices.contains(at + 1),
                   let nextFrame = ui.rowFrames[siblings[at + 1]] {
                    secondInfo.draggingLocation = surface.convert(CGPoint(x: nextFrame.midX, y: nextFrame.minY + 2), to: nil)
                }
                _ = replacement.draggingEntered(secondInfo)
                let replacementPreview = ui.listDrop
                SidebarListDropSurface.dismantleNSView(surface, coordinator: ())
                check(ui.dragLandingIDs.isEmpty, "Destination dismantle reveals its landing row without conclusion")
                check(ui.listDrop == replacementPreview && replacementPreview != nil,
                      "Removed destination leaves replacement preview intact (entered: \(String(describing: replacementPreview?.target)), now: \(String(describing: ui.listDrop?.target)), donorParent: \(String(describing: store.item(secondDonor.id)?.parentID)), targetIndex: \(String(describing: store.item(secondTarget.item.parentID ?? UUID())?.children.firstIndex(of: secondTarget.id))), donorIndex: \(String(describing: store.item(secondDonor.id)?.parentID.flatMap { store.item($0)?.children.firstIndex(of: secondDonor.id) })))")
                check(productionDelegate.autoscroller.anchor === replacement && productionDelegate.autoscroller.onScroll != nil,
                      "Removed destination leaves replacement autoscroll intact")

                secondInfo.draggingPasteboard.clearContents()
                secondInfo.draggingPasteboard.setData(Data("invalid".utf8), forType: .init(UTType.crackSidebarItem.identifier))
                check(replacement.draggingUpdated(secondInfo).isEmpty && !secondInfo.animatesToDestination,
                      "Invalid payload rejects native animation")
                check(ui.listDrop == nil && ui.dragLandingIDs.isEmpty, "Invalid payload leaves no preview or hidden row")
                replacement.removeFromSuperview()
                surface.delegate = productionDelegate
                productionDelegate.autoscroller.anchor = surface
                productionDelegate.autoscroller.onScroll = { [weak surface] in surface?.updateAfterScroll() }
                ui.draggingID = nil
            }
            store.settings.hapticFeedbackOnReorder = oldHaptics
            await settle(); await scroll(0)
        }
        let current = layout()
        if let donor = current.rows.last(where: { $0.item.isTab }),
           let target = current.rows.first(where: { $0.item.isTab && $0.id != donor.id }),
           let frame = ui.rowFrames[target.id] {
            stage = "resolver-reorder"
            let delegate = SidebarListDropDelegate(space: space, store: store, ui: ui, autoscroller: DragAutoscroller())
            let drop = delegate.resolve(dragged: donor.id, at: CGPoint(x: frame.midX, y: frame.minY + 2))
            check(drop.target == .insert(parent: target.item.parentID!, index: store.item(target.item.parentID!)!.children.firstIndex(of: target.id)!), "Drop resolver maps top quarter to actual model order")
            check(drop.line != nil && abs(drop.line!.y - frame.minY + CrackMetrics.rowSpacing / 2) < 1, "Insertion line matches row geometry")
            delegate.apply(drop); await settle()
            let siblings = store.item(target.item.parentID!)!.children
            check(siblings.firstIndex(of: donor.id)! + 1 == siblings.firstIndex(of: target.id)!, "Production drop application reorders the correct item")
            if let folder = layout().rows.first(where: { $0.item.isFolder && $0.id != donor.id }) {
                stage = "closed-folder-drop"
                store.moveItem(donor.id, to: space.todayContainerID, index: nil)
                // A collapse keeps a selected descendant peek. This scenario
                // specifically needs a fully closed target after benchmarking.
                store.selectTab(nil)
                store.setExpanded(folder.id, false); await settle()
                check(!store.isExpanded(folder.id), "Folder-hover scenario starts with a fully collapsed target")
                check(store.rootContainer(of: donor.id) == .today(spaceID: space.id), "Folder drop source starts as an unpinned tab")
                let expansionBeforeDrag = store.prefs.expandedItems
                let f = ui.rowFrames[folder.id]!
                ui.draggingID = donor.id
                delegate.update(at: CGPoint(x: f.midX, y: f.midY))
                check(ui.listDrop?.target == .into(folder.id), "Closed folder accepts the dragged tab without opening")
                await pause(0.8); await settle()
                check(store.prefs.expandedItems == expansionBeforeDrag && !store.isExpanded(folder.id),
                      "Folder hover longer than the old spring-load delay preserves expansion state")
                ui.listDrop = nil; ui.draggingID = nil
                check(store.prefs.expandedItems == expansionBeforeDrag, "Leaving/cancelling the folder drag does not persist expansion")
                let into = delegate.resolve(dragged: donor.id, at: CGPoint(x: f.midX, y: f.midY))
                check(into.target == .into(folder.id), "Folder centre resolves to move-into")
                delegate.apply(into)
                check(store.item(donor.id)?.parentID == folder.id && !store.isExpanded(folder.id), "Production folder drop commits membership before its delayed peek")
                await pause(0.15); await settle()
                check(store.listedFolderItems(folder.id).map(\.id) == [donor.id], "Accepted folder drop reveals the moved row without exposing unrelated children")
                check(store.children(of: folder.id).count == 1 || !store.isFullyExpanded(folder.id), "Folder drop uses partial reveal unless Arc's count-promotion rule applies")
            }
        }
        if store.orderedSpaces.count > 3 {
            stage = "space-remount"
            await scroll(1200)
            let y = currentScroll().contentView.bounds.minY
            pageFrames = []; capturePaging = true
            // In a window, WindowSpaceSwipeController publishes the spring-driven
            // presentation position after a programmatic focus (the pages a long
            // jump passes are rendered, like Arc's animated collection offset).
            // This host has no window controller, so it publishes the same
            // production spring (response 0.4, critically damped) in page units.
            let jump = SpaceSwipeSpring(initialPosition: 0, targetPosition: 5, initialVelocity: 0)
            let jumpStart = ProcessInfo.processInfo.systemUptime
            func publishJump() {
                let elapsed = ProcessInfo.processInfo.systemUptime - jumpStart
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) {
                    ui.spacePresentationPosition = jump.isResolved(elapsed: elapsed)
                        ? nil : CGFloat(jump.sample(elapsed: elapsed).position)
                }
            }
            store.focusSpace(store.orderedSpaces[5].id)
            publishJump()
            for _ in 0..<35 {
                await pause(0.02); publishJump(); host.layoutSubtreeIfNeeded()
                let beforeDisplay = visibleRows().count
                host.displayIfNeeded()
                if beforeDisplay == 0 {
                    fputs("Sidebar paging materialization: beforeDisplay=0 afterDisplay=\(visibleRows().count) windowVisible=\(host.window?.isVisible == true)\n", stderr)
                }
                check(!visibleRows().isEmpty, "Nonadjacent Space animation never shows an empty viewport")
            }
            capturePaging = false
            ui.spacePresentationPosition = nil
            check(pageFrames.contains(where: { $0.position > 0.1 && $0.position < 4.9 }), "Long jump interpolates its presentation position")
            for frame in pageFrames where frame.position >= 0 && frame.position <= 5 {
                check(frame.mounted.contains(Int(floor(frame.position))) && frame.mounted.contains(Int(ceil(frame.position))), "Both partly visible intermediate pages are mounted")
                check(frame.mounted.count <= 3, "Animation keeps page count bounded")
            }
            for index in 1..<5 { check(pageFrames.contains(where: { $0.mounted.contains(index) }), "Intermediate Space \(index) is prepared during the animation") }
            await settle()
            check(!nativeRows(host).contains(where: { store.spaceID(ofItem: $0.itemID) == space.id }), "Distant Space views unmount")
            store.focusSpace(space.id); await pause(0.5); await settle()
            check(abs(currentScroll().contentView.bounds.minY - y) < 2, "Space scroll position survives unmount/remount")
            check(!visibleRows().isEmpty, "Returning Space has visible rows")
        }
        return ["passed": true, "assertions": checks, "scope": "production view geometry, bounded native rows, large scroll, drag-source retention/remount/state cleanup, offscreen rename, folder expand/collapse, production mounted native-outline exit/end/drop lifecycle, production drop resolver/application, Space remount",
                "deallocationCoverage": "Independent SidebarNativeListTests verifies weak offscreen host release; this benchmark retains hover candidates in its caller."]
    }
}
#endif
