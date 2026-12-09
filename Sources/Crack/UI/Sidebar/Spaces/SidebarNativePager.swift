import AppKit
import SwiftUI

/// Transport descriptors, separate from persistent Space models. A creation
/// page can become a real Space with the same ID, so its content kind is part
/// of the hosting identity.
struct SidebarPagerPage: Equatable {
    let id: UUID
    let index: Int
    let isCreation: Bool
    let trayID: UUID?

    var cacheKey: String { "\(isCreation ? "creation" : "space"):\(id.uuidString)" }
}

struct SidebarPagerTray: Equatable {
    let id: UUID
    let profileID: UUID
    let pageRange: ClosedRange<Int>

    var cacheKey: String { "tray:\(id.uuidString)" }

    func viewportOffset(position: CGFloat, width: CGFloat) -> CGFloat {
        (min(max(position, CGFloat(pageRange.lowerBound)), CGFloat(pageRange.upperBound)) - position) * width
    }
}

struct SidebarDownloadShelfMask: Equatable {
    var rows = 0
    var sidebarHeight: CGFloat = 0
    var availableRows = 0
}

/// Owns only native placement. Position changes never become a new SwiftUI
/// hosting root or a new vertical outline snapshot. This adapts Arc's
/// scrollOffset/visible-collection lifecycle to Crack's existing SwiftUI content.
struct SidebarNativePager: NSViewControllerRepresentable {
    let position: CGFloat
    let pages: [SidebarPagerPage]
    let trays: [SidebarPagerTray]
    var hiddenTrayIDs: Set<UUID> = []
    let retainedPageID: UUID?
    var downloadShelfMask = SidebarDownloadShelfMask()
    let pageContent: (SidebarPagerPage) -> AnyView
    var trayHeight: ((SidebarPagerTray, CGFloat) -> CGFloat?)? = nil
    let trayContent: (SidebarPagerTray) -> AnyView

    func makeNSViewController(context: Context) -> SidebarNativePagerController { SidebarNativePagerController() }

    func updateNSViewController(_ controller: SidebarNativePagerController, context: Context) {
        controller.pager.configure(position: position, pages: pages, trays: trays,
                       hiddenTrayIDs: hiddenTrayIDs, retainedPageID: retainedPageID,
                       pageContent: pageContent, trayHeight: trayHeight, trayContent: trayContent)
        controller.pager.setDownloadShelfMask(downloadShelfMask)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: SidebarNativePagerController, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    static func dismantleNSViewController(_ controller: SidebarNativePagerController, coordinator: ()) {
        controller.pager.invalidate()
    }
}

@MainActor
final class SidebarNativePagerController: NSViewController {
    private let pageContainer = SidebarNativePagerView()
    var pager: SidebarNativePagerView {
        loadViewIfNeeded()
        return pageContainer
    }
    override func loadView() {
        pageContainer.contentController = self
        let scroll = SidebarPagingScrollBridge()
        scroll.documentView = pageContainer
        view = scroll
    }
}

/// Arc has a native paging scroll view outside the page hosts; its
/// scrollWheel forwards the unchanged event directly to the root controller.
/// Retain that native ancestor around the page hosts. Crack's root has no
/// view controller, so its existing window responder hook supplies the
/// final hop.
@MainActor
final class SidebarPagingScrollBridge: NSScrollView {
    private final class ClipView: NSClipView {
        override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
            // Arc's custom clip returns documentVisibleRect directly, rather than
            // accepting an independent scroll offset.
            documentVisibleRect
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView = ClipView()
        drawsBackground = false
        borderType = .noBorder
        hasHorizontalScroller = false
        hasVerticalScroller = false
        automaticallyAdjustsContentInsets = false
        autohidesScrollers = true
    }
    required init?(coder: NSCoder) { nil }

    override func wantsForwardedScrollEvents(for axis: NSEvent.GestureAxis) -> Bool {
        axis == .horizontal
    }

    override func scrollWheel(with event: NSEvent) {
        // Only native-forwarded input reaches this hop. Do not synthesize a
        // began, change the phase, or inspect a descendant's content offset.
        window?.scrollWheel(with: event)
    }

    override func layout() {
        super.layout()
        // Crack's existing driver positions stable page slots. The bridge's own
        // document is one viewport; it never becomes a second paging driver.
        guard let documentView else { return }
        let frame = NSRect(origin: .zero, size: contentSize)
        if documentView.frame != frame { documentView.frame = frame }
    }
}

private struct SidebarTrayMeasuringLayout: Layout {
    let reportSize: (CGSize) -> Void
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        reportSize(size)
        return size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                             proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

/// Current Arc's native header background shares the measured header's three
/// leading/top/trailing anchors and extends its bottom by exactly 30pt.
enum SidebarHeaderBackgroundGeometry {
    static func height(headerHeight: CGFloat) -> CGFloat {
        guard headerHeight.isFinite, headerHeight > 0 else { return 0 }
        return headerHeight + 30
    }
}

struct SidebarHeaderHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct SidebarMeasureHeaderHeight: ViewModifier {
    func body(content: Content) -> some View {
        content.background {
            GeometryReader { geometry in
                Color.clear.preference(key: SidebarHeaderHeightKey.self, value: geometry.size.height)
            }.allowsHitTesting(false)
        }
    }
}

/// The destination remains behind both the real header controls and the body.
/// A changing header/toolbar layout only resizes this existing native view.
struct SidebarHeaderDropBackground<Background: View>: ViewModifier {
    let destination: () -> Background

    func body(content: Content) -> some View {
        content.backgroundPreferenceValue(SidebarHeaderHeightKey.self) { headerHeight in
            destination()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(height: SidebarHeaderBackgroundGeometry.height(headerHeight: headerHeight))
                .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// The slot moves in the native hierarchy while its hosting child's local
/// origin stays zero. Moving pages therefore does not invalidate SwiftUI's
/// proposed content size or rebuild every native outline row on each tick.
private final class SidebarPagingSlot: NSView {
    var isTray = false
    override var isFlipped: Bool { true }
}

@MainActor
final class SidebarNativePagerView: NSView {
    fileprivate weak var contentController: NSViewController?
    @MainActor private final class Hosted: NSObject {
        let slot = SidebarPagingSlot()
        let controller: NSHostingController<AnyView>
        var tray: SidebarPagerTray?
        var measuredWidth: CGFloat = -1
        var measuredHeight: CGFloat = 0
        init(root: AnyView, tray: SidebarPagerTray? = nil) {
            self.controller = NSHostingController(rootView: AnyView(root.focusEffectDisabled()))
            self.tray = tray
            super.init()
            slot.isTray = tray != nil
            controller.sizingOptions = []
            controller.safeAreaRegions = []
            controller.view.autoresizingMask = []
            slot.addSubview(controller.view)
        }
    }

    // Arc caches detached Space and Favorites controllers separately.
    // Reattaching the same Space controller preserves its native viewport.
    private let pageCache = NSCache<NSString, Hosted>()
    private let trayCache = NSCache<NSString, Hosted>()
    private var knownKeys = Set<String>()
    private var activePages: [String: Hosted] = [:]
    private var activeTrays: [String: Hosted] = [:]
    private var pages: [SidebarPagerPage] = []
    private var trays: [SidebarPagerTray] = []
    private var hiddenTrayIDs = Set<UUID>()
    private var pageContent: ((SidebarPagerPage) -> AnyView)?
    private var trayHeight: ((SidebarPagerTray, CGFloat) -> CGFloat?)?
    private var trayContent: ((SidebarPagerTray) -> AnyView)?
    private var position: CGFloat = 0
    private var retainedPageID: UUID?
    private var invalidated = false
    private var layingOut = false
    private var pendingLayout = false
    private var downloadShelfMask = SidebarDownloadShelfMask()
    private var idleMountObserver: CFRunLoopObserver?

    private(set) var pageHostCreations = 0
    private(set) var idlePageMounts = 0
    private(set) var trayHostCreations = 0
    private(set) var hostingRootUpdates = 0
    private(set) var trayMeasurements = 0
    private(set) var trayContentMeasurements = 0
    private(set) var hostingSizeChanges = 0
    private(set) var mountedPageIDs = Set<UUID>()
    private(set) var mountedTrayIDs = Set<UUID>()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        pageCache.name = "Crack sidebar page hosts"
        pageCache.countLimit = 10
        trayCache.name = "Crack sidebar tray hosts"
        trayCache.countLimit = 10
    }
    required init?(coder: NSCoder) { nil }

    func configure(position: CGFloat, pages: [SidebarPagerPage], trays: [SidebarPagerTray],
                   hiddenTrayIDs: Set<UUID> = [], retainedPageID: UUID?, pageContent: @escaping (SidebarPagerPage) -> AnyView,
                   trayHeight: ((SidebarPagerTray, CGFloat) -> CGFloat?)? = nil,
                   trayContent: @escaping (SidebarPagerTray) -> AnyView) {
        guard !invalidated else { return }
        let descriptorsChanged = self.pages != pages || self.trays != trays
        self.position = position
        self.pages = pages
        self.trays = trays
        self.hiddenTrayIDs = hiddenTrayIDs
        self.retainedPageID = retainedPageID
        self.pageContent = pageContent
        self.trayHeight = trayHeight
        self.trayContent = trayContent
        if descriptorsChanged {
            let valid = Set(pages.map(\.cacheKey) + trays.map(\.cacheKey))
            for key in knownKeys.subtracting(valid) {
                pageCache.removeObject(forKey: key as NSString)
                trayCache.removeObject(forKey: key as NSString)
            }
            knownKeys.formIntersection(valid)
        }
        reconcileMountedHosts()
        placeHosts()
    }

    override func layout() {
        super.layout()
        guard !invalidated else { return }
        reconcileMountedHosts()
        placeHosts()
        if downloadShelfMask.rows > 0 { updateDownloadMask(animate: false) }
    }

    func setDownloadShelfMask(_ mask: SidebarDownloadShelfMask) {
        guard mask != downloadShelfMask else { return }
        let previousRows = downloadShelfMask.rows
        let animate = mask.rows != previousRows && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        downloadShelfMask = mask
        if mask.rows == 0, previousRows == 0, mask.sidebarHeight > 0 { return }
        if animate, mask.rows == 0, mask.sidebarHeight > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
                guard let self, !self.invalidated, self.downloadShelfMask.rows == 0 else { return }
                self.updateDownloadMask(animate: true)
            }
            return
        }
        updateDownloadMask(animate: animate)
    }

    private func updateDownloadMask(animate: Bool) {
        guard let layer, bounds.height > 0 else { return }
        let existing = layer.mask as? CAGradientLayer
        let height = downloadShelfMask.sidebarHeight
        let visible = downloadShelfMask.rows > 0 && height > 0
        guard visible || existing != nil else { return }
        guard visible || (animate && height > 0) else { layer.mask = nil; return }
        let mask = existing ?? CAGradientLayer()
        let opaque = NSColor.black.cgColor
        let dimmed = NSColor.black.withAlphaComponent(0.8).cgColor
        let clear = NSColor.clear.cgColor
        let closed = [opaque, opaque, dimmed, dimmed, opaque, opaque]
        let open = [opaque, opaque, clear, clear, opaque, opaque]
        let colors = visible ? open : closed
        let oldColors = visible ? (mask.presentation()?.colors ?? mask.colors ?? closed) : open

        let lowerInset = convert(bounds, to: nil).minY
        let rows = downloadShelfMask.availableRows
        let dockHeight: CGFloat = 50
        let topOfShelf = dockHeight + 32 + 56 * CGFloat(rows)
        func stops(offset: CGFloat) -> [NSNumber] {
            let fadeStart = max(dockHeight, topOfShelf - offset * height)
            let fadeEnd = fadeStart + 0.15 * height
            // Arc's gradient spans the container. Crack's dock sits below
            // this pager, so convert container distances into pager stops.
            return [0, dockHeight, dockHeight, fadeStart, fadeEnd, height].map {
                NSNumber(value: max(0, min(($0 - lowerInset) / bounds.height, 1)))
            }
        }
        let locations = stops(offset: visible ? 0.04 : 0.14)
        let oldLocations = visible
            ? (mask.presentation()?.locations ?? mask.locations ?? stops(offset: 0.14))
            : stops(offset: 0.04)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = layer.bounds
        mask.startPoint = CGPoint(x: 0.5, y: 1)
        mask.endPoint = CGPoint(x: 0.5, y: 0)
        mask.locations = locations
        mask.colors = colors
        layer.mask = mask
        if animate {
            if !visible {
                // Core Animation waits only for animations added after registration.
                CATransaction.setCompletionBlock { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.downloadShelfMask.rows == 0 else { return }
                        self.layer?.mask = nil
                    }
                }
            }
            let fade = CABasicAnimation(keyPath: "colors")
            fade.fromValue = oldColors
            fade.toValue = colors
            fade.duration = 0.1
            mask.add(fade, forKey: "downloadShelfColors")
            if oldLocations != locations {
                let motion = CABasicAnimation(keyPath: "locations")
                motion.fromValue = oldLocations
                motion.toValue = locations
                motion.duration = 0.1
                mask.add(motion, forKey: "downloadShelfLocations")
            }
        }
        CATransaction.commit()
    }

    private func reconcileMountedHosts() {
        guard let pageContent, let trayContent else { return }
        var hierarchyChanged = false
        // Pages that intersect the viewport mount now: during motion the
        // floor/ceil pages, as Arc's collection view displays the items its
        // animated scroll offset reveals. Crack also preloads the exact
        // adjacent detents while resting (its own choice; no Arc epsilon is
        // implied). Those are not visible, so an unmounted one waits for the
        // run loop to go idle instead of extending the frame that settles.
        let shown = pages.filter { abs(CGFloat($0.index) - position) < 1 || $0.id == retainedPageID }
        let adjacent = pages.filter { abs(CGFloat($0.index) - position) == 1 && $0.id != retainedPageID }
        let pendingAdjacent = adjacent.filter { activePages[$0.cacheKey] == nil }
        let visible = shown + adjacent.filter { activePages[$0.cacheKey] != nil }
        if pendingAdjacent.isEmpty { cancelIdleMount() } else { scheduleIdleMount() }
        let wantedPages = Set((shown + adjacent).map(\.cacheKey))
        for key in Set(activePages.keys).subtracting(wantedPages) {
            if let record = activePages.removeValue(forKey: key) {
                detach(record)
                if knownKeys.contains(key) { pageCache.setObject(record, forKey: key as NSString) }
                hierarchyChanged = true
            }
        }
        for page in visible where activePages[page.cacheKey] == nil {
            let record = pageCache.object(forKey: page.cacheKey as NSString) ?? {
                pageHostCreations += 1
                return Hosted(root: pageContent(page))
            }()
            knownKeys.insert(page.cacheKey)
            pageCache.removeObject(forKey: page.cacheKey as NSString)
            activePages[page.cacheKey] = record
            contentController?.addChild(record.controller)
            addSubview(record.slot)
            hierarchyChanged = true
        }
        let wantedTrayIDs = Set(visible.compactMap(\.trayID))
        let visibleTrays = trays.filter { wantedTrayIDs.contains($0.id) }
        let wantedTrays = Set(visibleTrays.map(\.cacheKey))
        for key in Set(activeTrays.keys).subtracting(wantedTrays) {
            if let record = activeTrays.removeValue(forKey: key) {
                detach(record)
                if knownKeys.contains(key) { trayCache.setObject(record, forKey: key as NSString) }
                hierarchyChanged = true
            }
        }
        for tray in visibleTrays {
            let key = tray.cacheKey
            let record = activeTrays[key] ?? trayCache.object(forKey: key as NSString) ?? {
                trayHostCreations += 1
                return Hosted(root: measuredTray(trayContent(tray), key: key), tray: tray)
            }()
            if record.tray != tray {
                record.tray = tray
                record.controller.rootView = AnyView(measuredTray(trayContent(tray), key: key).focusEffectDisabled())
                record.measuredWidth = -1
                hostingRootUpdates += 1
            }
            knownKeys.insert(key)
            if activeTrays[key] == nil {
                trayCache.removeObject(forKey: key as NSString)
                activeTrays[key] = record
                contentController?.addChild(record.controller)
                addSubview(record.slot, positioned: .above, relativeTo: nil)
                hierarchyChanged = true
            }
        }
        if hierarchyChanged {
            // Native trays precede their page bodies without replacing the
            // same view parents, hosting roots or in-flight source views.
            sortSubviews({ left, right, _ in
                let leftTray = (left as? SidebarPagingSlot)?.isTray == true
                let rightTray = (right as? SidebarPagingSlot)?.isTray == true
                if leftTray == rightTray { return .orderedSame }
                return leftTray ? .orderedDescending : .orderedAscending
            }, context: nil)
        }
        mountedPageIDs = Set(visible.map(\.id))
        mountedTrayIDs = wantedTrayIDs
        #if CRACK_SIDEBAR_LAB
        SidebarPerformanceLab.recordPageFrame(position: position, mounted: Set(visible.map(\.index)))
        #endif
    }

    /// One-shot, default mode only (not while tracking), after Core
    /// Animation's commit observer: the next time the main run loop has
    /// nothing left to do, mount one resting adjacent page and lay it out
    /// (its outline binds the rows of its viewport), then check again.
    private func scheduleIdleMount() {
        guard idleMountObserver == nil, !invalidated else { return }
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue,
                                                          false, CFIndex.max) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.idleMountObserver = nil
                self.mountOneIdleAdjacentPage()
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .defaultMode)
        idleMountObserver = observer
    }

    private func cancelIdleMount() {
        guard let observer = idleMountObserver else { return }
        CFRunLoopObserverInvalidate(observer)
        idleMountObserver = nil
    }

    private func mountOneIdleAdjacentPage() {
        guard !invalidated, !layingOut, let pageContent, bounds.width > 0,
              let page = pages.first(where: {
                  abs(CGFloat($0.index) - position) == 1 && $0.id != retainedPageID && activePages[$0.cacheKey] == nil
              }) else { return }
        let record = pageCache.object(forKey: page.cacheKey as NSString) ?? {
            pageHostCreations += 1
            return Hosted(root: pageContent(page))
        }()
        idlePageMounts += 1
        knownKeys.insert(page.cacheKey)
        pageCache.removeObject(forKey: page.cacheKey as NSString)
        activePages[page.cacheKey] = record
        contentController?.addChild(record.controller)
        addSubview(record.slot, positioned: .below, relativeTo: subviews.first { ($0 as? SidebarPagingSlot)?.isTray == true })
        mountedPageIDs.insert(page.id)
        placeHosts()
        record.controller.view.layoutSubtreeIfNeeded()
        #if CRACK_SIDEBAR_LAB
        SidebarPerformanceLab.recordPageFrame(position: position, mounted: Set(pages.filter { mountedPageIDs.contains($0.id) }.map(\.index)))
        #endif
        if pages.contains(where: {
            abs(CGFloat($0.index) - position) == 1 && $0.id != retainedPageID && activePages[$0.cacheKey] == nil
        }) { scheduleIdleMount() }
    }

    private func measuredTray(_ content: AnyView, key: String) -> AnyView {
        AnyView(SidebarTrayMeasuringLayout(reportSize: { [weak self] size in
            DispatchQueue.main.async { [weak self] in self?.trayContentSizeChanged(size, key: key) }
        }) { content })
    }

    private func trayContentSizeChanged(_ size: CGSize, key: String) {
        guard !invalidated, size.width.isFinite, size.height.isFinite,
              let record = activeTrays[key] ?? trayCache.object(forKey: key as NSString) else { return }
        trayContentMeasurements += 1
        guard abs(size.width - record.measuredWidth) < 0.01,
              abs(size.height - record.measuredHeight) > 0.01 else { return }
        record.measuredHeight = max(0, size.height)
        schedulePlacement()
    }

    private func schedulePlacement() {
        guard !pendingLayout, !invalidated else { return }
        pendingLayout = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.invalidated else { return }
            self.pendingLayout = false
            self.placeHosts()
        }
    }

    private func placeHosts() {
        guard !invalidated, !layingOut, bounds.width > 0 else { return }
        layingOut = true
        defer { layingOut = false }
        let width = bounds.width
        var heights: [UUID: CGFloat] = [:]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for tray in trays {
            guard let record = activeTrays[tray.cacheKey] else { continue }
            let hidden = hiddenTrayIDs.contains(tray.id)
            if !hidden, record.measuredWidth != width {
                let previousWidth = record.measuredWidth
                // Measure only mount/width/descriptor changes. Live intrinsic
                // height changes arrive through the content measuring layout.
                record.measuredWidth = width
                let plannedHeight = trayHeight?(tray, width)
                let measuredHeight = plannedHeight ?? record.controller.sizeThatFits(
                    in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
                record.measuredHeight = measuredHeight.isFinite ? max(0, measuredHeight) : 0
                trayMeasurements += 1
            }
            let height = hidden ? 0 : record.measuredHeight
            // Keep the host/endpoint alive, with zero height while hidden.
            // Arc's separate header background owns the near-region admission.
            heights[tray.id] = height
            setGeometry(record, origin: CGPoint(x: tray.viewportOffset(position: position, width: width), y: 0),
                        size: CGSize(width: width, height: height))
        }
        for page in pages {
            guard let record = activePages[page.cacheKey] else { continue }
            let top = page.trayID.flatMap { heights[$0] } ?? 0
            setGeometry(record, origin: CGPoint(x: (CGFloat(page.index) - position) * width, y: top),
                        size: CGSize(width: width, height: max(0, bounds.height - top)))
        }
    }

    private func setGeometry(_ record: Hosted, origin: CGPoint, size: CGSize) {
        if record.slot.frame.size != size { record.slot.setFrameSize(size) }
        if record.slot.frame.origin != origin { record.slot.setFrameOrigin(origin) }
        let local = CGRect(origin: .zero, size: size)
        if record.controller.view.frame != local {
            record.controller.view.frame = local
            hostingSizeChanges += 1
        }
    }

    // Native test inspection: no alternate implementation or UI behavior.
    func hostingView(for id: UUID, creation: Bool = false) -> NSView? {
        let key = "\(creation ? "creation" : "space"):\(id.uuidString)"
        return (activePages[key] ?? pageCache.object(forKey: key as NSString))?.controller.view
    }
    func pageFrame(for id: UUID, creation: Bool = false) -> CGRect? {
        let key = "\(creation ? "creation" : "space"):\(id.uuidString)"
        return activePages[key]?.slot.frame
    }
    func trayFrame(for id: UUID) -> CGRect? { activeTrays["tray:\(id.uuidString)"]?.slot.frame }
    func trayHostingView(for id: UUID) -> NSView? { activeTrays["tray:\(id.uuidString)"]?.controller.view }

    private func detach(_ record: Hosted) {
        record.slot.removeFromSuperview()
        record.controller.removeFromParent()
    }

    func invalidate() {
        invalidated = true
        cancelIdleMount()
        activePages.values.forEach(detach)
        activeTrays.values.forEach(detach)
        activePages.removeAll(); activeTrays.removeAll()
        pageCache.removeAllObjects(); trayCache.removeAllObjects(); knownKeys.removeAll()
        pageContent = nil; trayContent = nil; trayHeight = nil
        mountedPageIDs.removeAll(); mountedTrayIDs.removeAll()
    }
}
