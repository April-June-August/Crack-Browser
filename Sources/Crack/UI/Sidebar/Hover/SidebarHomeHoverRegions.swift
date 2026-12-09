import AppKit
import SwiftUI

/// Arc's hover region tracker.
///
/// A local mouse-moved monitor drives one state per region. Entering makes a
/// region `.inside`. A region whose tracking fidelity is `.hasLingered` becomes
/// `.hasLingered` only when the pointer is still inside with the same update
/// token after its linger requirement. Leaving clears the state at once. Any
/// change of the state dictionary notifies the delegate.
///
/// Crack adaptation: Arc tracks while its own window is key and the app is
/// active. Crack's key window is Chromium's child window, so the whole
/// browser-window family counts, as in SidebarHoverCoordinator.
/// The `.hasStopped` path only serves regions with that fidelity; Home never
/// registers one, so Crack does not implement it.
@MainActor
final class SidebarHoverRegionTracker {
    enum HoverState: Int, Comparable {
        case none, inside, hasLingered, hasStopped
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// A hover region: id, rect in `relativeView`, lingerRequirement,
    /// trackingFidelity.
    struct Region: Equatable {
        let id: String
        var rect: NSRect
        var lingerRequirement: TimeInterval
        var trackingFidelity: HoverState
    }

    /// A hover record: region, state, lastUpdateToken.
    struct Record: Equatable {
        var region: Region
        var state: HoverState
        var token: UUID
    }

    var didUpdate: (() -> Void)?
    private(set) var records: [String: Record] = [:]
    private(set) var isTracking = false
    /// Region rects are in this view's coordinates and are converted through
    /// its window to the screen on every check, like Arc's relativeView.
    weak var relativeView: NSView? { didSet { refreshTracking() } }

    private var monitor: Any?
    private var observations: [NSObjectProtocol] = []
    private let pointer: @MainActor () -> NSPoint
    private let schedule: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void
    private let isFocused: @MainActor (NSWindow) -> Bool

    init(pointer: @escaping @MainActor () -> NSPoint = { NSEvent.mouseLocation },
         schedule: @escaping @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(work) }
         },
         isFocused: @escaping @MainActor (NSWindow) -> Bool = SidebarHoverRegionTracker.browserFamilyIsFocused) {
        self.pointer = pointer
        self.schedule = schedule
        self.isFocused = isFocused
        let center = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observations.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshTracking() }
            })
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        for token in observations { NotificationCenter.default.removeObserver(token) }
    }

    static func browserFamilyIsFocused(_ window: NSWindow) -> Bool {
        guard NSApp.isActive, let key = NSApp.keyWindow else { return false }
        func root(_ window: NSWindow) -> NSWindow {
            var root = window
            while let parent = root.parent { root = parent }
            return root
        }
        return root(window) === root(key)
    }

    func state(for id: String) -> HoverState { records[id]?.state ?? .none }

    func contains(_ id: String) -> Bool { records[id] != nil }

    /// The initial state is `.inside` or `.none`. A new record has no
    /// predecessor, so it never starts a linger timer.
    func add(_ region: Region) {
        var next = records
        next[region.id] = Record(region: region, state: isPointerInside(region.rect) ? .inside : .none,
                                 token: UUID())
        apply(next)
    }

    func remove(_ id: String) {
        var next = records
        next[id] = nil
        apply(next)
    }

    /// An unchanged rect is ignored. Otherwise the record gets a fresh token,
    /// which voids a pending linger. Its state is recomputed only when the move
    /// changes whether the pointer is inside.
    func updateRect(_ id: String, to rect: NSRect) {
        guard let record = records[id], record.region.rect != rect else { return }
        let wasInside = isPointerInside(record.region.rect)
        let isInside = isPointerInside(rect)
        var region = record.region
        region.rect = rect
        let state: HoverState = wasInside == isInside ? record.state : (isInside ? .inside : .none)
        var next = records
        next[id] = Record(region: region, state: state, token: UUID())
        apply(next)
    }

    func refreshTracking() {
        let window = relativeView.flatMap { $0.isHiddenOrHasHiddenAncestor ? nil : $0.window }
        let tracking = window.map(isFocused) ?? false
        guard tracking != isTracking else { return }
        isTracking = tracking
        if tracking {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                self?.mouseMoved()
                return event
            }
        } else {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            // Every record returns to `.none` with a new token.
            apply(records.mapValues { Record(region: $0.region, state: .none, token: UUID()) })
        }
    }

    func mouseMoved() {
        guard isTracking else { return }
        var next = records
        for (id, record) in records {
            let state: HoverState = isPointerInside(record.region.rect)
                ? (record.state < .hasLingered ? .inside : record.state) : .none
            if state != record.state { next[id] = Record(region: record.region, state: state, token: UUID()) }
        }
        apply(next)
    }

    private func isPointerInside(_ rect: NSRect) -> Bool {
        guard let view = relativeView, let window = view.window else { return false }
        return window.convertToScreen(view.convert(rect, to: nil)).contains(pointer())
    }

    /// Publishes a changed state.
    private func apply(_ next: [String: Record]) {
        guard next != records else { return }
        let previous = records
        records = next
        for (id, record) in next {
            guard let old = previous[id], old.state != record.state, record.state == .inside,
                  record.region.trackingFidelity >= .hasLingered else { continue }
            let token = record.token
            schedule(record.region.lingerRequirement) { [weak self] in self?.lingerElapsed(id, token: token) }
        }
        didUpdate?()
    }

    private func lingerElapsed(_ id: String, token: UUID) {
        guard isTracking, let record = records[id], record.token == token, record.state == .inside else { return }
        var next = records
        next[id] = Record(region: record.region, state: .hasLingered, token: UUID())
        apply(next)
    }
}

/// The Home button hover inputs and its frame.
struct SidebarHomeHoverTracking: Equatable {
    /// canExpand.
    var shouldTrackHomeButtonHover = false
    /// canExpand && eligibleToExpand.
    var shouldTrackFlyoutHover = false
    /// canExpand && eligibleToExpand && !items.isEmpty.
    var shouldTrackDockRegionHover = false
    /// The HomeButton is min(containerWidth, 1000) × 256 while expanded,
    /// otherwise 42 pt square with a visible badge and 32 pt without.
    var displayAsExpanded = false
    var visibleBadge = false
}

/// HomeBadgingFeature.Action cases 0 and 1, as the region tracker sends them.
enum SidebarHomeHoverAction: Equatable {
    case didUpdateButtonHovered(Bool)
    case didUpdateFlyoutHovered(Bool)
}

/// Whether the button and the flyout are hovered. Each action writes only its
/// own field.
struct SidebarHomeHoverState: Equatable {
    var buttonHovered = false
    var flyoutHovered = false

    mutating func apply(_ action: SidebarHomeHoverAction) {
        switch action {
        case .didUpdateButtonHovered(let value): buttonHovered = value
        case .didUpdateFlyoutHovered(let value): flyoutHovered = value
        }
    }
}

/// Arc's Home button hover tracking.
///
/// - Button region: the 32 pt button, linger 0.15 s, fidelity hasLingered.
/// - Dock region: the 32 pt row from the button's trailing edge to the
///   container's trailing edge, linger 0.5 s, fidelity hasLingered.
/// - Flyout region: the whole Home button frame from the button's leading
///   edge, linger 0.15 s (unused), fidelity inside.
///
/// The button region reports hovered from `.hasLingered`; the flyout region
/// from `.inside`. When the dock region lingers while it is tracked, the
/// tracker reports the flyout as no longer hovered. So a pointer that leaves
/// the button along the dock keeps the shelf for 0.5 s, while one that stays
/// over the shelf keeps it open.
@MainActor
final class SidebarHomeHoverRegionTracker {
    enum TrackingRegion: CaseIterable {
        case button, dock, flyout

        var id: String {
            switch self {
            case .button: "HomeButtonRegion"
            case .dock: "HomeDockRegion"
            case .flyout: "HomeFlyoutRegion"
            }
        }
    }

    /// Linger and fidelity per region.
    static func lingerRequirement(_ region: TrackingRegion) -> TimeInterval { region == .dock ? 0.5 : 0.15 }
    static func trackingFidelity(_ region: TrackingRegion) -> SidebarHoverRegionTracker.HoverState {
        region == .flyout ? .inside : .hasLingered
    }

    /// The HomeButton frame in container coordinates. Its origin is the
    /// button's lower-leading corner; `buttonLeading` is that corner's x.
    struct Geometry: Equatable {
        var buttonLeading: CGFloat = 0
        var size = NSSize(width: 32, height: 32)
    }

    let tracker: SidebarHoverRegionTracker
    var send: (SidebarHomeHoverAction) -> Void = { _ in }
    private(set) var viewState = SidebarHomeHoverTracking()
    private(set) var geometry = Geometry()
    /// Lazily all nil, so the first evaluation reports every region.
    private var hoveredRegionsHoverState: [TrackingRegion: Bool] = [:]

    init(tracker: SidebarHoverRegionTracker) {
        self.tracker = tracker
        tracker.didUpdate = { [weak self] in self?.trackerDidUpdate() }
    }

    /// Region rects in the coordinates of a view whose bounds are the 32 pt
    /// button, origin at its lower-leading corner.
    static func rect(for region: TrackingRegion, geometry: Geometry) -> NSRect {
        switch region {
        case .button:
            return NSRect(x: 0, y: 0, width: 32, height: 32)
        case .dock:
            return NSRect(x: 32, y: 0, width: geometry.size.width - (geometry.buttonLeading + 32), height: 32)
        case .flyout:
            return NSRect(x: 0, y: 0, width: geometry.size.width - geometry.buttonLeading,
                          height: geometry.size.height)
        }
    }

    /// The Home button width and height constraints.
    static func homeSize(_ tracking: SidebarHomeHoverTracking, containerWidth: CGFloat) -> NSSize {
        if tracking.displayAsExpanded { return NSSize(width: min(containerWidth, 1_000), height: 256) }
        let side: CGFloat = tracking.visibleBadge ? 42 : 32
        return NSSize(width: side, height: side)
    }

    /// True registers the region unless it exists, false removes it.
    func update(viewState new: SidebarHomeHoverTracking) {
        let old = viewState
        viewState = new
        if new.shouldTrackHomeButtonHover != old.shouldTrackHomeButtonHover {
            setTracking(.button, new.shouldTrackHomeButtonHover)
        }
        if new.shouldTrackFlyoutHover != old.shouldTrackFlyoutHover {
            setTracking(.flyout, new.shouldTrackFlyoutHover)
        }
        if new.shouldTrackDockRegionHover != old.shouldTrackDockRegionHover {
            setTracking(.dock, new.shouldTrackDockRegionHover)
        }
    }

    /// Called from the Home button's layout: an unchanged frame is ignored,
    /// otherwise every region's rect is updated.
    func update(geometry new: Geometry) {
        guard new != geometry else { return }
        geometry = new
        for region in TrackingRegion.allCases {
            tracker.updateRect(region.id, to: Self.rect(for: region, geometry: new))
        }
    }

    private func setTracking(_ region: TrackingRegion, _ on: Bool) {
        if on {
            guard !tracker.contains(region.id) else { return }
            tracker.add(.init(id: region.id, rect: Self.rect(for: region, geometry: geometry),
                              lingerRequirement: Self.lingerRequirement(region),
                              trackingFidelity: Self.trackingFidelity(region)))
        } else {
            tracker.remove(region.id)
        }
    }

    private func trackerDidUpdate() {
        for region in TrackingRegion.allCases {
            let state = tracker.state(for: region.id)
            let hovered = region == .flyout ? state != .none : state > .inside
            if let stored = hoveredRegionsHoverState[region], stored == hovered { continue }
            switch region {
            case .button: send(.didUpdateButtonHovered(hovered))
            case .dock:
                if viewState.shouldTrackDockRegionHover && hovered { send(.didUpdateFlyoutHovered(false)) }
            case .flyout: send(.didUpdateFlyoutHovered(hovered))
            }
            hoveredRegionsHoverState[region] = hovered
        }
    }
}

/// The Home regions are anchored to the Library button's layout frame, not to
/// the bouncing glyph inside it: Arc's HomeButton view keeps its frame while
/// its SwiftUI button moves.
struct SidebarHomeHoverAnchor: NSViewRepresentable {
    static let containerSpace = "SidebarHomeHoverContainer"

    let tracking: SidebarHomeHoverTracking
    let containerWidth: CGFloat
    let buttonLeading: CGFloat
    let send: (SidebarHomeHoverAction) -> Void

    func makeNSView(context: Context) -> SidebarHomeHoverAnchorView { SidebarHomeHoverAnchorView() }

    func updateNSView(_ view: SidebarHomeHoverAnchorView, context: Context) {
        view.configure(tracking: tracking, geometry: .init(
            buttonLeading: buttonLeading,
            size: SidebarHomeHoverRegionTracker.homeSize(tracking, containerWidth: containerWidth)), send: send)
    }

    static func dismantleNSView(_ view: SidebarHomeHoverAnchorView, coordinator: ()) {
        view.configure(tracking: SidebarHomeHoverTracking(), geometry: view.home.geometry, send: { _ in })
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SidebarHomeHoverAnchorView,
                      context: Context) -> CGSize? {
        let size = proposal.replacingUnspecifiedDimensions(by: .zero)
        return CGSize(width: size.width.isFinite ? max(0, size.width) : 0,
                      height: size.height.isFinite ? max(0, size.height) : 0)
    }
}

final class SidebarHomeHoverAnchorView: NSView {
    let home = SidebarHomeHoverRegionTracker(tracker: SidebarHoverRegionTracker())
    private var pending: (SidebarHomeHoverTracking, SidebarHomeHoverRegionTracker.Geometry)?
    private var send: (SidebarHomeHoverAction) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        home.tracker.relativeView = self
        // Actions change SwiftUI state, so they never run inside a view update.
        home.send = { [weak self] action in
            DispatchQueue.main.async { self?.send(action) }
        }
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func configure(tracking: SidebarHomeHoverTracking, geometry: SidebarHomeHoverRegionTracker.Geometry,
                   send: @escaping (SidebarHomeHoverAction) -> Void) {
        self.send = send
        let scheduled = pending != nil
        pending = (tracking, geometry)
        guard !scheduled else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let (tracking, geometry) = self.pending else { return }
            self.pending = nil
            // HomeButton.layout updates the frame before the next mouse event.
            self.home.update(geometry: geometry)
            self.home.update(viewState: tracking)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        home.tracker.refreshTracking()
    }

    // Crack's Library hides the sidebar ancestor in place. Arc's equivalent
    // input (canExpand) was not traced; a hidden button stops tracking.
    override func viewDidHide() {
        super.viewDidHide()
        home.tracker.refreshTracking()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        home.tracker.refreshTracking()
    }
}
