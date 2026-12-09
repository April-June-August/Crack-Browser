#if CRACK_SIDEBAR_LAB
import AppKit
import UniformTypeIdentifiers

/// Counts list-destination image requests. The production destination only
/// asks a sidebar row source for its list image; the row keeps the session.
@MainActor private final class SidebarDragUpdateLabSource: SidebarRowInteractionView {
    var listImageRequests = 0
    override func useSidebarListDragImage(_ info: NSDraggingInfo, width: CGFloat) { listImageRequests += 1 }
}

/// A dragging session as AppKit presents it to a destination: one internal
/// sidebar item, a row view as its source, a window point that moves.
@MainActor private final class SidebarDragUpdateLabInfo: NSObject, @preconcurrency NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingLocation: NSPoint
    var draggingSourceOperationMask: NSDragOperation { [.copy, .move] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    let source: SidebarDragUpdateLabSource
    var draggingSource: Any? { source }
    var draggingSequenceNumber = 7_000
    var draggingFormation: NSDraggingFormation = .stack
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    private let draggingItem: NSDraggingItem
    init(id: UUID, point: NSPoint, window: NSWindow?, source: SidebarDragUpdateLabSource) {
        draggingLocation = point; draggingDestinationWindow = window; self.source = source
        let writer = NSPasteboardItem()
        writer.setData(try! JSONEncoder().encode(SidebarDragItem(id: id)), forType: .init(UTType.crackSidebarItem.identifier))
        draggingItem = NSDraggingItem(pasteboardWriter: writer)
        draggingItem.setDraggingFrame(NSRect(x: -999, y: -999, width: 200, height: 40), contents: NSImage(size: NSSize(width: 200, height: 40)))
        super.init()
        draggingPasteboard.writeObjects([writer])
    }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        var stop = ObjCBool(false); block(draggingItem, 0, &stop)
    }
    func resetSpringLoading() {}
}

extension SidebarPerformanceLab {
    /// CRACK_SIDEBAR_LAB_DRAG=1: the production list destination's work per
    /// draggingUpdated (window x 150, a sine sweep of +-180 pt around 450 pt from
    /// the top, 2.4 s period, 120 updates per second of sweep), without CoreDrag
    /// or WindowServer.
    /// Synchronous call time only; SwiftUI/CA work after a changed preview
    /// is pumped between updates and reported separately.
    static func dragUpdateSweep(store: SidebarStore, ui: SidebarUIState, host: NSView) async -> [String: Any] {
        func dropViews(_ view: NSView) -> [SidebarListDropView] {
            (view as? SidebarListDropView).map { [$0] } ?? view.subviews.flatMap(dropViews)
        }
        let space = store.focusedSpace
        guard let surface = dropViews(host).first(where: { $0.delegate?.space.id == space.id && $0.window != nil }),
              let window = surface.window,
              let donor = SidebarListLayout(space: space, store: store).rows.first(where: {
                  $0.item.isTab && $0.section == .pinned && $0.depth > 0 }) else {
            return ["error": "no mounted list destination or pinned tab"]
        }
        let haptics = store.settings.hapticFeedbackOnReorder
        store.settings.hapticFeedbackOnReorder = false
        defer { store.settings.hapticFeedbackOnReorder = haptics }
        let source = SidebarDragUpdateLabSource(frame: NSRect(x: 0, y: 0, width: 280, height: 40))
        let height = window.contentView?.bounds.height ?? 850
        func point(_ t: Double) -> NSPoint {
            NSPoint(x: 150, y: height - (450 + 16 + 180 * sin(2 * .pi * t / 2.4)))
        }
        let info = SidebarDragUpdateLabInfo(id: donor.id, point: point(0), window: window, source: source)
        ui.draggingID = donor.id
        await pause(0.05)
        let buildsBefore = ui.dropRowCache.builds
        _ = surface.draggingEntered(info)
        await pause(0.05)
        let count = Int(ProcessInfo.processInfo.environment["CRACK_SIDEBAR_LAB_DRAG_UPDATES"] ?? "") ?? 960
        var calls: [Double] = [], targets = 0, last = ui.listDrop
        var pumped = 0.0
        // FNV-1a over every published preview (target, line, neighbours), so
        // two cadences can be compared for identical resolver output.
        var digest: UInt64 = 0xcbf29ce484222325
        func fold(_ text: String) { for byte in text.utf8 { digest = (digest ^ UInt64(byte)) &* 0x100000001b3 } }
        let began = CACurrentMediaTime(), cpuBegan = cpu()
        for i in 0..<count {
            info.draggingLocation = point(Double(i) / 120)
            let t0 = CACurrentMediaTime()
            _ = surface.draggingUpdated(info)
            calls.append((CACurrentMediaTime() - t0) * 1000)
            if ui.listDrop != last {
                targets += 1; last = ui.listDrop
                fold("\(i):\(String(describing: ui.listDrop))|")
                // Let SwiftUI and the native outline apply the new preview,
                // as the drag loop's run-loop observers would.
                let p0 = CACurrentMediaTime()
                pump(0.001)
                pumped += (CACurrentMediaTime() - p0) * 1000
            }
        }
        let wall = (CACurrentMediaTime() - began) * 1000, cpuMs = (cpu() - cpuBegan) * 1000
        let builds = ui.dropRowCache.builds - buildsBefore
        surface.draggingExited(info)
        surface.draggingEnded(info)
        ui.draggingID = nil
        await pause(0.1)
        let sorted = calls.sorted()
        func pct(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))] }
        return [
            "updates": count,
            "callMs": ["median": pct(0.5), "p95": pct(0.95), "max": sorted.last ?? 0,
                       "total": calls.reduce(0, +)],
            "previewChanges": targets,
            "previewDigest": String(digest, radix: 16),
            "pumpMsAfterChanges": pumped,
            "wallMs": wall, "cpuMs": cpuMs,
            "rowTableBuilds": builds,
            "listImageRequests": source.listImageRequests,
            "draggedDepth": donor.depth,
            "listRows": SidebarListLayout(space: space, store: store).rows.count,
        ]
    }
}
#endif
