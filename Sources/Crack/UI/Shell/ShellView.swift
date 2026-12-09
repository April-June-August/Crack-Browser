import AppKit
import SwiftUI

/// The window's content view: gradient background, sidebar (anchored,
/// hidden, or floating over the content on hover), a resize handle, and the
/// content area: one rounded card per pane (Arc's toolbar strip on top, the
/// Chromium view below) with dragger handles in the gaps between panes. With
/// no tab selected there is no card, just the toolbar on the gradient.
final class ShellView: NSView {
    /// Arc's native translucent material, below the gradient and grain.
    let vibrancy = WindowThemeBackdrop(frame: .zero)
    let backgroundHost: NSHostingView<SpaceBackground>
    let sidebarHost: SidebarHostingView
    let resizeHandle = SidebarResizeRegionView()
    /// The content area (card minus nothing): holds the pane cards and handles.
    let contentContainer = NSView()
    /// Home/Library shares the page-swipe controller's presentation clock.
    /// Assigning this compatibility property snaps; animated and interactive
    /// callers use setLibraryPresentation(view:progress:) on every pager tick.
    var libraryView: NSView? {
        get { renderedLibraryView }
        set { setLibraryPresentation(view: newValue, progress: newValue == nil ? 0 : 1) }
    }
    private var renderedLibraryView: NSView?
    /// Move a native ancestor so Home's SwiftUI host retains a zero local
    /// origin and constant proposal throughout interactive presentation.
    private let libraryContainer = ShellLibraryContainerView(frame: .zero)
    func setLibraryTheme(_ theme: SpaceTheme) { libraryContainer.theme = theme }
    private(set) var libraryProgress: CGFloat = 0
    var libraryVisible: Bool { renderedLibraryView != nil }
    var onLibraryTransitionFinished: (() -> Void)?
    private struct LibraryLayout {
        var sidebarVisible: Bool
        var floating: Bool
        var fullscreen: Bool
        var sidebarWidth: CGFloat
        var toolbarVisibility: ContentToolbarVisibility
    }
    private var libraryLayout: LibraryLayout?
    /// The window owner supplies the Home content-width result.
    /// It remains available while Home is unmounted, so paging origins do not
    /// depend on whether the hosting view has already rendered.
    private var libraryIntrinsicWidth: CGFloat = 0
    var effectiveLibraryWidth: CGFloat {
        clampedLibraryWidth(libraryIntrinsicWidth)
    }
    private func clampedLibraryWidth(_ width: CGFloat) -> CGFloat {
        max(417, min(width, bounds.width - 56))
    }
    private struct LibraryWidthTransition {
        let from: CGFloat
        let to: CGFloat
        var startedAt: TimeInterval?
        var width: CGFloat

        mutating func advance(at timestamp: TimeInterval) -> Bool {
            // Selecting Spaces can mount and lay out its collection views
            // before the first display callback. Begin timing once that
            // work has returned so it cannot consume the whole transition.
            guard let startedAt else {
                self.startedAt = timestamp
                return true
            }
            let t = min(1, max(0, (timestamp - startedAt) / 0.2))
            var lo = 0.0, hi = 1.0
            // Arc's CAMediaTimingFunction solves x for (.25,.46,.45,.94).
            for _ in 0..<18 {
                let u = (lo + hi) / 2, v = 1 - u
                let x = 3 * v * v * u * 0.25 + 3 * v * u * u * 0.45 + u * u * u
                if x < t { lo = u } else { hi = u }
            }
            let u = (lo + hi) / 2, v = 1 - u
            let y = 3 * v * v * u * 0.46 + 3 * v * u * u * 0.94 + u * u * u
            width = from + (to - from) * y
            return t < 1
        }
    }
    private var libraryWidthTransition: LibraryWidthTransition?
    private var libraryWidthDriver: SpaceSwipeFrameDriver?
    private var presentedLibraryWidth: CGFloat {
        libraryWidthTransition?.width ?? effectiveLibraryWidth
    }

    func setLibraryIntrinsicWidth(_ width: CGFloat, animated: Bool) {
        guard libraryIntrinsicWidth != width else { return }
        let previous = effectiveLibraryWidth
        libraryIntrinsicWidth = width
        needsLayout = true
        let target = effectiveLibraryWidth
        guard target != previous else { return }
        let current = libraryWidthTransition?.width ?? previous
        guard animated, libraryVisible, libraryProgress == 1, window != nil, current != target,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            endLibraryWidthTransition()
            return
        }
        // Sample both Home and the CEF child-window frames from a single clock.
        if libraryWidthDriver == nil {
            libraryWidthDriver = SpaceSwipeFrameDriver { [weak self] _ in
                self?.advanceLibraryWidthTransition()
            }
        }
        libraryWidthTransition = LibraryWidthTransition(from: current, to: target, width: current)
        if libraryWidthDriver?.setPaused(false) != true { endLibraryWidthTransition() }
    }

    private func advanceLibraryWidthTransition() {
        guard var transition = libraryWidthTransition else { return }
        let firstFrame = transition.startedAt == nil
        let active = transition.advance(at: ProcessInfo.processInfo.systemUptime)
        if active {
            libraryWidthTransition = transition
        } else {
            endLibraryWidthTransition()
        }
        if firstFrame { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        needsLayout = true
        layoutSubtreeIfNeeded()
        CATransaction.commit()
    }

    private func endLibraryWidthTransition() {
        guard libraryWidthTransition != nil else { return }
        libraryWidthTransition = nil
        libraryWidthDriver?.setPaused(true)
    }
    private var currentToolbarVisibility: ContentToolbarVisibility {
        ContentToolbarVisibility(showToolbarPreference: showToolbar, developerPaneIDs: developerToolbarPaneIDs,
                                 splitPaneIDs: paneIDs.count > 1 ? Set(paneIDs) : [])
    }

    /// Includes the per-pane developer ContentPanel, even with Show Toolbar off.
    func toolbarHeight(for paneID: UUID?, fullscreen: Bool? = nil) -> CGFloat {
        let visibility = libraryLayout?.toolbarVisibility ?? currentToolbarVisibility
        return visibility.height(for: paneID,
            contentFullscreen: fullscreen ?? libraryLayout?.fullscreen ?? contentFullscreen,
            standardHeight: CrackMetrics.toolbarHeight)
    }
    var focusedToolbarHeight: CGFloat { toolbarHeight(for: focusedPaneID) }

    /// The caller retains the host through a closing spring and passes nil at
    /// its completed zero endpoint. A zero-progress host may be mounted early
    /// for the first interactive frame; its width comes from the owner model.
    func setLibraryPresentation(view: NSView?, progress: CGFloat) {
        let next = min(1, max(0, progress))
        let previousView = renderedLibraryView
        if view == nil || next != 1 { endLibraryWidthTransition() }
        if let view {
            if renderedLibraryView == nil {
                cancelGeometryAnimations()
                needsLayout = true
                layoutSubtreeIfNeeded()
                libraryLayout = LibraryLayout(sidebarVisible: sidebarVisible, floating: floatingSidebar,
                    fullscreen: contentFullscreen, sidebarWidth: sidebarWidth,
                    toolbarVisibility: currentToolbarVisibility)
            }
            if renderedLibraryView !== view {
                renderedLibraryView?.removeFromSuperview()
                renderedLibraryView = view
                view.autoresizingMask = []
                if libraryContainer.superview !== self {
                    addSubview(libraryContainer, positioned: .above, relativeTo: nil)
                }
                libraryContainer.addSubview(view)
            }
        } else if next == 0 {
            renderedLibraryView?.removeFromSuperview()
            libraryContainer.removeFromSuperview()
            renderedLibraryView = nil
            libraryLayout = nil
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        libraryProgress = next
        needsLayout = true
        layoutSubtreeIfNeeded()
        CATransaction.commit()
        if previousView != nil && renderedLibraryView == nil {
            onLibraryTransitionFinished?()
        }
    }
    /// Pane cards in pane order (one card, `noTabID`, when nothing is selected).
    private(set) var paneCards: [PaneCardView] = []
    private(set) var loadingIndicators: [UUID: LoadingIndicatorView] = [:]

    func setLoadingIndicators(_ states: [UUID: LoadingIndicatorState]) {
        let visible = Set(paneIDs.filter { states[$0] != nil && !emptyPaneIDs.contains($0) })
        for id in Array(loadingIndicators.keys) where !visible.contains(id) {
            loadingIndicators.removeValue(forKey: id)?.removeFromSuperview()
        }
        for id in visible {
            let view: LoadingIndicatorView
            if let existing = loadingIndicators[id] { view = existing }
            else {
                view = LoadingIndicatorView(frame: .zero)
                loadingIndicators[id] = view
                addSubview(view)
            }
            view.bind(states[id])
        }
        layoutLoadingIndicators()
    }

    private func layoutLoadingIndicators() {
        for (id, view) in loadingIndicators {
            guard let card = card(for: id) else { view.presented = false; continue }
            let rect = contentContainer.convert(card.frame, to: self)
            // Use the nearest pane edge for vertical splits, where the separator
            // can be thinner than the outside window scrim.
            let ceiling = paneCards.filter { $0 !== card }.map {
                contentContainer.convert($0.frame, to: self)
            }.filter {
                $0.minY >= rect.maxY && $0.maxX > rect.minX && $0.minX < rect.maxX
            }.map(\.minY).min() ?? bounds.maxY
            let gap = max(0, min(CrackMetrics.contentInset, ceiling - rect.maxY))
            view.frame = NSRect(x: rect.midX - 64, y: rect.maxY + gap / 2 - 2, width: 128, height: 4)
            view.presented = !contentFullscreen && !libraryVisible && rect.width >= 128 && gap >= 4
        }
    }
    private var handles: [SplitDraggerHandleView] = []
    /// Keeps Alloy-hosted Chromium views that no pane shows right now.
    let parkingView = NSView()
    /// DevTools dock on the right of the focused page, like Chrome's default.
    let devToolsHost = NSView()
    let devToolsDivider = NSView()
    let devToolsHandle = DevToolsResizeHandle()
    var devToolsVisible = false { didSet { needsLayout = true } }
    var devToolsWidth: CGFloat = 460 { didSet { needsLayout = true } }
    /// Chrome-style DevTools: the frontend draws the dock split itself (can_dock), so its
    /// window covers the whole card body and the page is laid over its placeholder.
    var devToolsFrontendDocked = false { didSet { needsLayout = true } }
    /// Pane hosting: the docked frontend is a view inside `devToolsHost`, which then
    /// spans the card body beneath the page instead of following a child window.
    var devToolsEmbedded = false { didSet { needsLayout = true } }
    /// The page rect (window coordinates) the frontend-docked layout produced; overlays follow it.
    var frontendPageRect: NSRect? { didSet { if oldValue != frontendPageRect { needsLayout = true } } }
    /// Reports the dock area (window coordinates) so the DevTools child window follows it.
    var onDevToolsFrame: ((NSRect) -> Void)?
    /// Reports each pane's page area (window coordinates) so Chrome-style page windows follow it.
    var onPaneFrames: (([UUID: NSRect]) -> Void)?
    /// Animated transitions (sidebar, pane add/remove): target page areas + duration, so page windows animate alongside.
    var onAnimatePaneFrames: (([UUID: NSRect], TimeInterval) -> Void)?
    /// The user dragged a divider and let go: new width factors per pane.
    var onPaneResizeEnded: (([UUID: CGFloat]) -> Void)?
    var onPaneResizeBegan: (() -> Void)?
    /// Builds a pane's toolbar (the window controller owns the environment).
    var makeToolbar: ((UUID?) -> AnyView)?
    /// Where the status bubble, toasts and find bar live (the content container, or an
    /// overlay panel's content view when pages are separate windows).
    /// Set while the sidebar/card frames are being animated; layout() then leaves them alone.
    private var animatingFrames = false
    /// Set while panes animate open/closed; layout() keeps their frames.
    private var animatingPanes = false
    var paneGeometryIsChanging: Bool {
        animatingPanes || !dragStartFactors.isEmpty || libraryWidthTransition != nil
    }
    private var paneTimer: Timer?
    private var retiringPaneCards: [PaneCardView] = []
    private var retainedPaneHostDepth = 0
    private var pendingPaneRemovals: [PaneCardView] = []
    private var dropPreview: ContentDropProposal?
    private let dropPlaceholder = NSView()
    var dropPlaceholderBorderColor = NSColor.clear {
        didSet { dropPlaceholder.layer?.borderColor = dropPlaceholderBorderColor.cgColor }
    }
    private var committedPlaceholderFrame: NSRect?
    private static let dropPlaceholderID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!

    private var frameAnimationGeneration = 0
    private var paneAnimationGeneration = 0

    /// A mode change must also invalidate animation completions already queued
    /// by AppKit, otherwise a finishing sidebar transition restores old bounds.
    private func cancelGeometryAnimations() {
        frameAnimationGeneration += 1
        paneAnimationGeneration += 1
        paneTimer?.invalidate(); paneTimer = nil
        removePaneCards(retiringPaneCards); retiringPaneCards = []
        animatingFrames = false
        animatingPanes = false
        sidebarHost.layer?.removeAllAnimations()
        contentContainer.layer?.removeAllAnimations()
        for card in contentContainer.subviews.compactMap({ $0 as? PaneCardView }) {
            card.layer?.removeAllAnimations()
            if paneCards.contains(where: { $0 === card }) {
                card.alphaValue = 1
                card.frozenWebBounds = nil
            } else { removePaneCards([card]) }
        }
        for handle in handles { handle.layer?.removeAllAnimations() }
    }
    let placeholderHost: NSHostingView<AnyView>
    let statusHost: NSHostingView<AnyView>
    let findView: NSView

    /// Stand-in pane id for the no-tab state (toolbar on the gradient, no card).
    static let noTabID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    private(set) var paneIDs: [UUID] = []
    private(set) var paneFactors: [UUID: CGFloat] = [:]
    private(set) var splitOrientation: SplitOrientation = .horizontal
    private(set) var focusedPaneID: UUID?
    /// Panes without a page (Arc's tinted "Search or Enter URL…" pane).
    private(set) var emptyPaneIDs: Set<UUID> = []
    var isDarkTheme = false { didSet { for c in paneCards { c.isDark = isDarkTheme } } }
    /// Each tab's page background ("#RRGGBB"), painted under its page window (PaneCardView.pageColor).
    var pageColors: [UUID: String] = [:] {
        didSet { for c in paneCards where c.pageColor != pageColors[c.tabID] { c.pageColor = pageColors[c.tabID] } }
    }
    /// Each tab's toolbar colour ("#RRGGBB"), painted behind its toolbar (PaneCardView.toolbarColor).
    var toolbarColors: [UUID: String] = [:] {
        didSet { for c in paneCards where c.toolbarColor != toolbarColors[c.tabID] { c.toolbarColor = toolbarColors[c.tabID] } }
    }

    var sidebarWidth: CGFloat = CrackMetrics.sidebarDefaultWidth { didSet { needsLayout = true } }
    var sidebarVisible = true { didSet { needsLayout = true } }
    var floatingSidebar = false { didSet { needsLayout = true } }
    /// A resize drag narrower than the collapse width lays the window out as it
    /// will be with the sidebar hidden, until the drag widens again or ends.
    /// The resize strip keeps its place meanwhile.
    var sidebarResizePreviewsHidden = false { didSet { if sidebarResizePreviewsHidden != oldValue { needsLayout = true } } }
    var contentFullscreen = false { didSet { needsLayout = true } }
    /// The window is fullscreen (or entering it) and shows a single pane. The
    /// card then drops its margins and corners whenever the sidebar is not
    /// anchored, and fills the window.
    var fullscreenSinglePane = false { didSet { if fullscreenSinglePane != oldValue { needsLayout = true } } }
    /// The card fills the window: a fullscreen page, or the case above.
    private var contentFillsWindow: Bool { contentFullscreen || (fullscreenSinglePane && !sidebarVisible) }
    var showToolbar = true { didSet { needsLayout = true } }
    var developerToolbarPaneIDs: Set<UUID> = [] { didSet { needsLayout = true } }
    var hasTab = false { didSet { needsLayout = true } }
    var statusVisible = false
    var findVisible = false
    init(frame: NSRect, background: SpaceBackground, sidebar: AnyView, toolbar: AnyView, placeholder: AnyView, status: AnyView, find: NSView) {
        backgroundHost = NSHostingView(rootView: background)
        sidebarHost = SidebarHostingView(rootView: AnyView(sidebar.focusEffectDisabled()))
        placeholderHost = NSHostingView(rootView: AnyView(placeholder.focusEffectDisabled()))
        statusHost = NSHostingView(rootView: AnyView(status.focusEffectDisabled()))
        findView = find
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true

        vibrancy.isHidden = true
        addSubview(vibrancy)
        addSubview(backgroundHost)
        contentContainer.wantsLayer = true
        contentContainer.clipsToBounds = false
        contentContainer.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(contentContainer)
        parkingView.isHidden = true
        parkingView.autoresizesSubviews = false
        contentContainer.addSubview(parkingView)
        devToolsHost.wantsLayer = true
        devToolsHost.layer?.backgroundColor = NSColor.white.cgColor
        devToolsHost.isHidden = true
        devToolsDivider.wantsLayer = true
        devToolsDivider.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.12).cgColor
        devToolsDivider.isHidden = true
        devToolsHandle.isHidden = true
        devToolsHandle.onDrag = { [weak self] dx in
            guard let self else { return }
            self.devToolsWidth = min(max(320, self.devToolsWidth - dx), self.contentContainer.bounds.width * 0.7)
            self.layoutSubtreeIfNeeded()
        }
        placeholderHost.wantsLayer = true
        placeholderHost.layer?.cornerCurve = .continuous
        placeholderHost.layer?.masksToBounds = true
        contentContainer.addSubview(placeholderHost)
        statusHost.sizingOptions = []
        for h in [statusHost, findView] {
            h.isHidden = true
            contentContainer.addSubview(h)
        }
        // Start with the no-tab card so the toolbar exists from the first frame.
        let card = PaneCardView(tabID: ShellView.noTabID, toolbar: toolbar)
        card.hasPage = false
        card.transparent = true
        contentContainer.addSubview(card)
        paneCards = [card]
        paneIDs = []
        sidebarHost.sizingOptions = []
        sidebarHost.wantsLayer = true
        sidebarHost.layer?.cornerCurve = .continuous
        addSubview(sidebarHost)
        addSubview(resizeHandle)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }

    // MARK: Panes

    var focusedCard: PaneCardView? {
        if let id = focusedPaneID, let c = paneCards.first(where: { $0.tabID == id }) { return c }
        return paneCards.first
    }
    func card(for id: UUID) -> PaneCardView? { paneCards.first { $0.tabID == id } }
    /// The destination frame remains stable while a newly inserted card is
    /// still animating from its collapsed frame.
    func targetFrame(forPane id: UUID) -> NSRect? {
        paneLayout(in: contentContainer.bounds).frames[id]
    }
    /// The focused pane's toolbar (compatibility with the single-pane shell).
    var toolbarHost: NSHostingView<AnyView>? { focusedCard?.toolbarHost }
    /// The focused pane's page area; the parking view when there is none.
    var webContainer: NSView { (hasTab ? focusedCard?.webArea : nil) ?? parkingView }

    /// Keep outgoing native page views in their current window until the caller
    /// has mounted the incoming page and transferred its fallback frame. The
    /// scope is synchronous; split animations retain their own retiring cards.
    func withRetainedPaneHosts(_ update: () -> Void) {
        retainedPaneHostDepth += 1
        defer {
            retainedPaneHostDepth -= 1
            if retainedPaneHostDepth == 0 {
                let removed = pendingPaneRemovals
                pendingPaneRemovals.removeAll()
                for card in removed where !paneCards.contains(where: { $0 === card })
                    && !retiringPaneCards.contains(where: { $0 === card }) {
                    card.removeFromSuperview()
                }
            }
        }
        update()
    }

    private func removePaneCards(_ cards: [PaneCardView]) {
        for card in cards {
            if retainedPaneHostDepth > 0 {
                if !pendingPaneRemovals.contains(where: { $0 === card }) {
                    pendingPaneRemovals.append(card)
                }
            } else {
                card.removeFromSuperview()
            }
        }
    }

    /// Show these panes (tab ids in pane order). Empty = the no-tab state.
    /// Adding or removing panes animates like Arc (collapsed ↔ expanded).
    func setPanes(_ ids: [UUID], factors: [UUID: CGFloat], orientation: SplitOrientation, focused: UUID?, empty: Set<UUID>, animated: Bool, reusePaneHosts: Bool = true) {
        let shownIDs = ids.isEmpty ? [ShellView.noTabID] : ids
        let previous = paneCards.map(\.tabID)
        let structural = previous != shownIDs || orientation != splitOrientation
        paneIDs = ids
        if structural {
            for handle in handles { handle.cancelDrag() }
        }
        if dragStartFactors.isEmpty || structural { paneFactors = factors }
        splitOrientation = orientation
        focusedPaneID = focused ?? ids.first
        emptyPaneIDs = empty
        hasTab = !ids.isEmpty
        for h in handles { h.orientation = orientation }

        guard structural else {
            for c in paneCards { c.hasPage = c.tabID != ShellView.noTabID && !empty.contains(c.tabID) }
            needsLayout = true
            return
        }

        var oldFrames = Dictionary(uniqueKeysWithValues: paneCards.map { ($0.tabID, $0.frame) })
        let oldCards = paneCards
        var cards: [PaneCardView] = []
        for (index, id) in shownIDs.enumerated() {
            let card: PaneCardView
            if let existing = oldCards.first(where: { $0.tabID == id }) {
                card = existing
            } else if reusePaneHosts, oldCards.count == shownIDs.count,
                      !shownIDs.contains(previous[index]) {
                // Same visible slot, different content: keep the NSView that owns
                // the pane's compositor/overlay instead of detaching it with the tab.
                card = oldCards[index]
                oldFrames[id] = card.frame
                card.replaceContent(tabID: id,
                    toolbar: makeToolbar?(id == ShellView.noTabID ? nil : id) ?? AnyView(EmptyView()))
            } else {
                card = PaneCardView(tabID: id, toolbar: makeToolbar?(id == ShellView.noTabID ? nil : id) ?? AnyView(EmptyView()))
                contentContainer.addSubview(card, positioned: .below, relativeTo: placeholderHost)
            }
            card.isDark = isDarkTheme
            card.pageColor = pageColors[id]
            card.toolbarColor = toolbarColors[id]
            card.transparent = id == ShellView.noTabID
            card.toolbarHeight = toolbarHeight(for: id)
            card.showToolbar = card.toolbarHeight > 0
            cards.append(card)
        }
        let removed = oldCards.filter { old in !cards.contains(where: { $0 === old }) }
        paneCards = cards
        for c in paneCards {
            c.hasPage = c.tabID != ShellView.noTabID && !empty.contains(c.tabID)
        }
        while handles.count < max(0, paneCards.count - 1) {
            let h = SplitDraggerHandleView(frame: .zero)
            h.orientation = orientation
            let index = handles.count
            h.onDragBegan = { [weak self] in self?.beginPaneDrag(index) }
            h.onDrag = { [weak self] d in self?.dragPane(index, delta: d) }
            h.onDragEnded = { [weak self] in self?.endPaneDrag() }
            h.onDoubleClick = { [weak self] in self?.resetPaneWidths(dividerAfter: index) }
            contentContainer.addSubview(h, positioned: .below, relativeTo: placeholderHost)
            handles.append(h)
        }
        while handles.count > max(0, paneCards.count - 1) { handles.removeLast().removeFromSuperview() }

        let target = paneLayout(in: contentContainer.bounds)
        let sharesPage = shownIDs.contains { previous.contains($0) }
        guard animated, sharesPage, !libraryVisible, !oldFrames.isEmpty, window != nil else {
            paneTimer?.invalidate(); paneTimer = nil; animatingPanes = false; committedPlaceholderFrame = nil
            removePaneCards(removed + retiringPaneCards); retiringPaneCards = []
            // The caller sizes Chromium views from these cards next, so commit
            // the cards now. Forcing the whole shell would also run the SwiftUI
            // sidebar's pending update inside this model refresh; it keeps its
            // display-cycle layout (Crack performance adaptation, P4).
            needsLayout = true
            if contentContainer.frame.isEmpty { layoutSubtreeIfNeeded() } else { layoutContentChildren() }
            return
        }
        let horizontal = orientation == .horizontal
        let previewFrame = committedPlaceholderFrame; committedPlaceholderFrame = nil
        for c in paneCards where oldFrames[c.tabID] == nil {
            guard let f = target.frames[c.tabID] else { continue }
            c.frame = previewFrame ?? (horizontal ? NSRect(x: f.minX, y: f.minY, width: 1, height: f.height)
                                 : NSRect(x: f.minX, y: f.maxY - 1, width: f.width, height: 1))
        }
        retiringPaneCards.append(contentsOf: removed)
        animatePaneLayout(target)
    }

    func commitDropPreview() {
        if dropPreview != nil, !dropPlaceholder.isHidden { committedPlaceholderFrame = dropPlaceholder.frame }
        dropPreview = nil; dropPlaceholder.isHidden = true
        paneTimer?.invalidate(); paneTimer = nil; paneAnimationGeneration += 1
        animatingPanes = false
    }

    func setDropPreview(_ proposal: ContentDropProposal?) {
        guard dropPreview != proposal else { return }
        dropPreview = proposal
        if dropPlaceholder.superview == nil {
            dropPlaceholder.wantsLayer = true
            // SplitViewContentPlaceholderView.BorderView draws only this
            // semantic half-opacity border; the Space remains visible inside.
            dropPlaceholder.layer?.cornerRadius = 6
            dropPlaceholder.layer?.borderWidth = 2
            dropPlaceholder.layer?.borderColor = dropPlaceholderBorderColor.cgColor
            dropPlaceholder.layer?.backgroundColor = nil
            contentContainer.addSubview(dropPlaceholder)
        }
        let target = paneLayout(in: contentContainer.bounds)
        if let frame = target.frames[Self.dropPlaceholderID], dropPlaceholder.isHidden || dropPlaceholder.frame.isEmpty {
            dropPlaceholder.frame = NSRect(x: frame.midX, y: frame.minY, width: 1, height: frame.height)
        }
        dropPlaceholder.isHidden = target.frames[Self.dropPlaceholderID] == nil
        animatePaneLayout(target)
    }

    /// One clock updates native cards and Chromium child windows together.
    /// Retarget from the currently rendered frames on cancellation/reversal.
    private func animatePaneLayout(_ target: SplitPaneLayout.Result) {
        paneTimer?.invalidate(); paneAnimationGeneration += 1
        let generation = paneAnimationGeneration
        let from = Dictionary(uniqueKeysWithValues: paneCards.map { ($0.tabID, $0.frame) })
        let placeholderFrom = dropPlaceholder.frame
        let handleFrom = handles.map(\.frame)
        let started = ProcessInfo.processInfo.systemUptime
        animatingPanes = true
        let render: (CGFloat) -> Void = { [weak self] p in
            guard let self else { return }
            func lerp(_ a: NSRect, _ b: NSRect) -> NSRect {
                NSRect(x: a.minX + (b.minX - a.minX) * p, y: a.minY + (b.minY - a.minY) * p,
                       width: a.width + (b.width - a.width) * p, height: a.height + (b.height - a.height) * p)
            }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for c in self.paneCards { if let a = from[c.tabID], let b = target.frames[c.tabID] { c.frame = lerp(a, b) } }
            if let f = target.frames[Self.dropPlaceholderID] { self.dropPlaceholder.frame = lerp(placeholderFrom, f) }
            for (i, h) in self.handles.enumerated() where i < target.gaps.count && i < handleFrom.count { h.frame = lerp(handleFrom[i], target.gaps[i]) }
            for c in self.retiringPaneCards { c.alphaValue = 1 - p }
            self.layoutContentChildren()
            var current = target
            current.frames = Dictionary(uniqueKeysWithValues: self.paneCards.map { ($0.tabID, $0.frame) })
            self.onPaneFrames?(self.paneWebFrames(current))
            CATransaction.commit()
        }
        let finish = { [weak self] in
            guard let self, self.paneAnimationGeneration == generation else { return }
            self.paneTimer?.invalidate(); self.paneTimer = nil
            render(1); self.animatingPanes = false
            self.removePaneCards(self.retiringPaneCards); self.retiringPaneCards = []
            self.needsLayout = true; self.layoutSubtreeIfNeeded()
        }
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { finish(); return }
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.paneAnimationGeneration == generation else { return }
                let p = min(1, (ProcessInfo.processInfo.systemUptime - started) / SplitPaneLayout.Constants.transitionDuration)
                // Arc: 0.2 s with kCAMediaTimingFunctionEaseOut.
                render(CGFloat(ContentTiming.easeOut(p)))
                if p >= 1 { finish() }
            }
        }
        paneTimer = t; RunLoop.main.add(t, forMode: .common)
    }

    private func paneLayout(in bounds: NSRect) -> SplitPaneLayout.Result {
        let input = ShellLayout.panes(ids: paneCards.map(\.tabID), factors: paneFactors, orientation: splitOrientation,
                                      drop: dropPreview, placeholder: Self.dropPlaceholderID)
        var layout = SplitPaneLayout(panes: input.panes, orientation: input.orientation, containerSize: bounds.size)
        layout.backingScaleFactor = window?.backingScaleFactor ?? 2
        return layout.compute()
    }

    /// Each pane's page area in window coordinates, for the given card frames.
    private func paneWebFrames(_ layout: SplitPaneLayout.Result) -> [UUID: NSRect] {
        var out: [UUID: NSRect] = [:]
        for c in paneCards where c.tabID != ShellView.noTabID {
            guard let f = layout.frames[c.tabID] else { continue }
            let besidePage = c.tabID == focusedPaneID && devToolsVisible && !devToolsFrontendDocked
            let web = ShellLayout.pageArea(cardFrame: f, toolbarHeight: toolbarHeight(for: c.tabID),
                                           devToolsWidth: besidePage ? devToolsWidth : nil)
            out[c.tabID] = contentContainer.convert(web, to: nil)
        }
        return out
    }

    // MARK: Divider drags

    private var dragStartFactors: [UUID: CGFloat] = [:]
    private var paneResizeState = SplitPaneLayout.ResizeState()

    private func beginPaneDrag(_ index: Int) {
        let ids = paneCards.map(\.tabID)
        let renderedFrames = Dictionary(uniqueKeysWithValues: paneCards.map { ($0.tabID, $0.frame) })
        let renderedFactors = SplitPaneLayout.factorsFromRenderedFrames(
            ids: ids, frames: renderedFrames, orientation: splitOrientation)
        cancelGeometryAnimations()
        paneResizeState = SplitPaneLayout.ResizeState()
        dragStartFactors = renderedFactors ?? paneLayout(in: contentContainer.bounds).factors
        paneFactors = dragStartFactors
        for c in paneCards { c.frozenWebBounds = nil }
        onPaneResizeBegan?()
    }

    private func dragPane(_ index: Int, delta: CGFloat) {
        let ids = paneCards.map(\.tabID)
        let panes = ids.map { SplitPaneLayout.Pane(id: $0, factor: dragStartFactors[$0] ?? (1 / CGFloat(max(1, ids.count)))) }
        let layout = SplitPaneLayout(panes: panes, orientation: splitOrientation, containerSize: contentContainer.bounds.size)
        let update = layout.dragging(dividerAfter: index, by: delta, state: &paneResizeState)
        if update.haptic { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        guard paneFactors != update.factors else { return }
        paneFactors = update.factors
        layoutContentChildren()
    }

    private func endPaneDrag() {
        guard !dragStartFactors.isEmpty else { return }
        dragStartFactors = [:]
        onPaneResizeEnded?(paneFactors)
    }

    private func resetPaneWidths(dividerAfter index: Int) {
        guard index >= 0, index + 1 < paneCards.count else { return }
        onPaneResizeBegan?()
        let leading = paneCards[index].tabID, trailing = paneCards[index + 1].tabID
        let current = paneLayout(in: contentContainer.bounds).factors
        paneFactors = current
        let half = ((current[leading] ?? 0) + (current[trailing] ?? 0)) / 2
        paneFactors[leading] = half
        paneFactors[trailing] = half
        animatePaneLayout(paneLayout(in: contentContainer.bounds))
        onPaneResizeEnded?(paneFactors)
    }

    /// While the sidebar floats in its own panel (Chrome-style hosting puts page
    /// windows above the shell), the shell leaves `sidebarHost`'s frame alone.
    var sidebarDetached = false

    // MARK: Layout

    typealias Frames = ShellLayout.Frames

    /// Content keeps its normal dimensions; the Home and content transforms have
    /// distinct travel distances in Arc's window layout.
    private var libraryTargetContentX: CGFloat { bounds.minX + presentedLibraryWidth }

    func frames(sidebarVisible: Bool, floating: Bool, fullscreen: Bool, width: CGFloat) -> Frames {
        let baseline = libraryLayout
        let result = normalFrames(sidebarVisible: baseline?.sidebarVisible ?? sidebarVisible,
                                  floating: baseline?.floating ?? floating,
                                  fullscreen: baseline?.fullscreen ?? fullscreen,
                                  width: baseline?.sidebarWidth ?? width)
        guard libraryVisible else { return result }
        return ShellLayout.movedForLibrary(result, progress: libraryProgress, targetContentX: libraryTargetContentX,
                                           floating: baseline?.floating ?? floating,
                                           sidebarWidth: baseline?.sidebarWidth ?? width)
    }

    /// Arc's window contents container: from the docked sidebar's trailing edge
    /// (otherwise the window's leading edge) to the trailing edge, at the full
    /// window height. Pane cards sit inside it with their content insets, and a
    /// Peek is pinned to all four of its edges.
    var contentsContainerFrame: NSRect {
        let baseline = libraryLayout
        let docked = (baseline?.sidebarVisible ?? sidebarVisible) && !(baseline?.fullscreen ?? contentFullscreen)
        return ShellLayout.contentsContainerFrame(in: bounds, dockedSidebarWidth: docked ? baseline?.sidebarWidth ?? sidebarWidth : nil,
                                                  libraryProgress: libraryVisible ? libraryProgress : nil,
                                                  targetContentX: libraryTargetContentX)
    }

    private func normalFrames(sidebarVisible: Bool, floating: Bool, fullscreen: Bool, width: CGFloat) -> Frames {
        ShellLayout.frames(in: bounds, sidebarVisible: sidebarVisible, floating: floating, fullscreen: fullscreen,
                           sidebarWidth: width, fullscreenSinglePane: fullscreenSinglePane,
                           style: .init(contentInset: CrackMetrics.contentInset,
                                        contentCornerRadius: CrackMetrics.contentCornerRadius,
                                        floatingMargin: FloatingSidebarController.Metrics.margin,
                                        floatingCornerRadius: FloatingSidebarController.Metrics.cornerRadius))
    }

    private var cardCornerRadius: CGFloat = CrackMetrics.contentCornerRadius

    override func layout() {
        super.layout()
        if let transition = libraryWidthTransition, transition.to != effectiveLibraryWidth {
            endLibraryWidthTransition()
        }
        vibrancy.frame = bounds
        backgroundHost.frame = bounds
        if animatingFrames && !libraryVisible { layoutContentChildren(); return }
        let f = frames(sidebarVisible: sidebarVisible, floating: floatingSidebar, fullscreen: contentFullscreen, width: sidebarWidth)
        apply(f)
    }

    func apply(_ requested: Frames) {
        // An already queued sidebar animation may supply regular-layout frames.
        // Library remains authoritative until its embedded view is removed.
        let f = libraryVisible ? frames(sidebarVisible: sidebarVisible, floating: floatingSidebar,
                                        fullscreen: contentFullscreen, width: sidebarWidth) : requested
        layoutSidebar(f.sidebar)
        if let renderedLibraryView {
            // Home frame plus CATransform3DTranslate(-homeWidth * (1-p),0,0).
            // Applying the translation to the native frame keeps CEF siblings
            // on the same presentation coordinates without an independent clock.
            let width = presentedLibraryWidth
            let size = NSSize(width: width, height: bounds.height)
            let origin = NSPoint(x: bounds.minX - width * (1 - libraryProgress), y: bounds.minY)
            if libraryContainer.frame.size != size { libraryContainer.setFrameSize(size) }
            if libraryContainer.frame.origin != origin { libraryContainer.setFrameOrigin(origin) }
            let local = NSRect(origin: .zero, size: size)
            if renderedLibraryView.frame != local { renderedLibraryView.frame = local }
            if renderedLibraryView.alphaValue != 1 { renderedLibraryView.alphaValue = 1 }
        }
        // The strip that started a drag stays in place while that drag previews
        // the hidden sidebar, so it keeps receiving the gesture.
        if !sidebarResizePreviewsHidden {
            resizeHandle.frame = f.handle
            resizeHandle.isHidden = libraryVisible || f.handle.isEmpty
        }
        contentContainer.frame = f.content
        cardCornerRadius = f.cornerRadius
        sidebarHost.layer?.cornerRadius = f.sidebarCorner
        if f.sidebarCorner > 0 {
            sidebarHost.shadow = NSShadow()
            sidebarHost.shadow?.shadowBlurRadius = 24
            sidebarHost.shadow?.shadowOffset = NSSize(width: 0, height: -6)
            sidebarHost.shadow?.shadowColor = NSColor.black.withAlphaComponent(0.3)
        } else {
            sidebarHost.shadow = nil
        }
        layoutContentChildren()
    }

    private func layoutSidebar(_ frame: NSRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // A transformed CALayer's frame is its bounding box, not the normal
        // layout frame. Clear the previous transform before AppKit sets it.
        sidebarHost.layer?.transform = CATransform3DIdentity
        if !sidebarDetached { sidebarHost.frame = frame }
        let progress = libraryVisible ? min(1, max(0, libraryProgress)) : 0
        sidebarHost.isHidden = libraryVisible && progress >= 1
        // The floating sidebar stays opaque while its container translates; the
        // locked one uses the clamped twice-progress fade.
        let floating = libraryLayout?.floating ?? floatingSidebar
        sidebarHost.alphaValue = ShellLayout.sidebarOpacity(floating: floating, libraryProgress: progress)
        CATransaction.commit()
    }

    func layoutContentChildren(animated: Bool = false) {
        let cb = contentContainer.bounds
        let layout = paneLayout(in: cb)
        let emphasizedPaneID = ShellLayout.emphasizedPane(drop: dropPreview?.target, paneIDs: paneIDs, focused: focusedPaneID)
        for c in paneCards {
            c.toolbarHeight = toolbarHeight(for: c.tabID)
            c.showToolbar = c.toolbarHeight > 0
            c.toolbarHost.alphaValue = 1
            // Several panes: every card is rounded; a single card follows the window state (square in fullscreen).
            c.cornerRadius = ShellLayout.paneCornerRadius(paneCount: paneCards.count, roundedRadius: CrackMetrics.contentCornerRadius,
                                                          singlePaneRadius: cardCornerRadius)
            c.showsEdgeShadow = !contentFillsWindow
            c.emphasizesEdgeShadow = c.tabID == emphasizedPaneID
            if !animatingPanes || libraryVisible, let f = layout.frames[c.tabID] {
                if animated { c.animator().frame = f } else if c.frame != f { c.frame = f }
            }
            c.layoutSubtreeIfNeeded()
        }
        if !animatingPanes, let frame = layout.frames[Self.dropPlaceholderID] { dropPlaceholder.frame = frame }
        layoutLoadingIndicators()
        for (i, h) in handles.enumerated() {
            h.isHidden = i >= layout.gaps.count
            if !animatingPanes || libraryVisible, i < layout.gaps.count {
                if animated { h.animator().frame = layout.gaps[i] } else { h.frame = layout.gaps[i] }
            }
        }
        placeholderHost.frame = cb
        placeholderHost.layer?.cornerRadius = cardCornerRadius
        placeholderHost.isHidden = hasTab
        parkingView.frame = cb

        // DevTools docks inside the focused card, right of its page.
        let focus = focusedCard
        let fb = focus?.bounds ?? .zero
        let th = focusedToolbarHeight
        let bodyH = max(0, fb.height - th)
        let selfDock = devToolsFrontendDocked
        let showDev = ShellLayout.showsDevTools(visible: devToolsVisible, hasTab: hasTab, hasFocusedCard: focus != nil,
                                                frontendDocked: selfDock, cardWidth: fb.width)
        let devW: CGFloat = showDev && !selfDock ? ShellLayout.devToolsSideWidth(requested: devToolsWidth, cardWidth: fb.width) : 0
        let embeddedDock = showDev && selfDock && devToolsEmbedded
        for c in paneCards where c !== focus || !embeddedDock { c.webAreaOverride = nil }
        if let focus, embeddedDock {
            // The frontend view spans the body; the page view sits above it, on the
            // placeholder the frontend reported (Arc docks DevTools in the same window).
            let body = NSRect(x: 0, y: 0, width: fb.width, height: bodyH)
            if devToolsHost.superview !== focus.clippedContent
                || (focus.clippedContent.subviews.firstIndex(of: devToolsHost) ?? 0)
                    > (focus.clippedContent.subviews.firstIndex(of: focus.webArea) ?? 0) {
                devToolsHost.removeFromSuperview()
                focus.clippedContent.addSubview(devToolsHost, positioned: .below, relativeTo: focus.webArea)
            }
            let page = frontendPageRect.map { focus.convert($0, from: nil).intersection(body) } ?? body
            focus.webAreaOverride = page.isEmpty ? body : page
        } else if let focus, showDev {
            for v in [devToolsHost, devToolsDivider, devToolsHandle] where v.superview !== focus.clippedContent {
                v.removeFromSuperview()
                focus.clippedContent.addSubview(v)
            }
            focus.webArea.frame = NSRect(x: 0, y: 0, width: fb.width - devW, height: bodyH)
            for sub in focus.webArea.subviews where sub.frame != focus.webArea.bounds { sub.frame = focus.frozenWebBounds ?? focus.webArea.bounds }
        }
        // A frontend-docked DevTools paints its own split; the shell's dock chrome stays hidden
        // (its host view shows only when it holds the pane-hosted frontend).
        devToolsHost.isHidden = libraryVisible || !showDev || (selfDock && !devToolsEmbedded)
        devToolsDivider.isHidden = libraryVisible || !showDev || selfDock
        devToolsHandle.isHidden = libraryVisible || !showDev || selfDock
        let devFrame = selfDock ? NSRect(x: 0, y: 0, width: fb.width, height: bodyH)
                                : NSRect(x: fb.width - devW, y: 0, width: devW, height: bodyH)
        if !libraryVisible {
            devToolsHost.frame = devFrame
            devToolsDivider.frame = NSRect(x: fb.width - devW, y: 0, width: 1, height: bodyH)
            devToolsHandle.frame = NSRect(x: fb.width - devW - 3, y: 0, width: 7, height: bodyH)
            for sub in devToolsHost.subviews { sub.frame = devToolsHost.bounds }
            if showDev, let focus { onDevToolsFrame?(focus.convert(devFrame, to: nil)) }
        }

        // Overlays sit above the focused page in the same content container.
        var webInContainer = focus.map { contentContainer.convert($0.webArea.frame, from: $0) } ?? cb
        if showDev, selfDock, let pr = frontendPageRect { webInContainer = contentContainer.convert(pr, from: nil) }
        let wb = webInContainer
        for h in [statusHost, findView] where contentContainer.subviews.last !== h {
            contentContainer.addSubview(h, positioned: .above, relativeTo: nil)
        }
        statusHost.isHidden = libraryVisible || !statusVisible
        statusHost.frame = NSRect(x: wb.minX, y: wb.minY, width: min(540, wb.width), height: 34)
        if findView.superview === contentContainer {
            // Trailing and top 10, leading >= 10 at priority 750 over width 300 at
            // priority 250.
            let size = CrackMetrics.findBarSize, inset = CrackMetrics.findBarInset
            let width = max(0, min(size.width, wb.width - 2 * inset))
            findView.isHidden = libraryVisible || !findVisible
            findView.frame = NSRect(x: wb.maxX - inset - width, y: wb.maxY - size.height - inset, width: width, height: size.height)
        }
        if libraryVisible || (!animatingPanes && paneCards.allSatisfy({ $0.frozenWebBounds == nil })) {
            onPaneFrames?(paneWebFrames(layout))
        }
    }

    /// Animate between sidebar states by interpolating frames.
    func animateSidebar(visible: Bool, floating: Bool, fullscreen: Bool, width: CGFloat, duration: TimeInterval = 0.085) {
        if libraryVisible {
            // Remember the requested sidebar state for leaving Library, but do
            // not animate its frames over the embedded Library or the live page.
            sidebarVisible = visible
            floatingSidebar = floating
            contentFullscreen = fullscreen
            needsLayout = true
            layoutSubtreeIfNeeded()
            return
        }
        let target = frames(sidebarVisible: visible, floating: floating, fullscreen: fullscreen, width: width)
        // Size the pages for their destination once, up front; the cards then just slide over them.
        let targetLayout = paneLayout(in: NSRect(origin: .zero, size: target.content.size))
        var webTargets: [UUID: NSRect] = [:]
        for c in paneCards where c.tabID != ShellView.noTabID {
            guard let f = targetLayout.frames[c.tabID] else { continue }
            let toolbarH = toolbarHeight(for: c.tabID, fullscreen: fullscreen)
            var w = f.width
            if c.tabID == focusedPaneID, devToolsVisible, !devToolsFrontendDocked, f.width > 640 { w -= min(max(320, devToolsWidth), f.width * 0.7) }
            c.frozenWebBounds = NSRect(x: 0, y: 0, width: w, height: max(0, f.height - toolbarH))
            webTargets[c.tabID] = convert(NSRect(x: target.content.minX + f.minX, y: target.content.minY + f.minY, width: w, height: max(0, f.height - toolbarH)), to: nil)
        }
        layoutContentChildren()
        animatingFrames = true
        frameAnimationGeneration += 1
        let generation = frameAnimationGeneration
        sidebarVisible = visible
        floatingSidebar = floating
        contentFullscreen = fullscreen
        onAnimatePaneFrames?(webTargets, duration)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            // Fast start, soft landing: feels immediate without a visible snap.
            // Fitted to Arc's ⌘S hide at 60 fps: 66 / 87 / 96 / 99 % of the travel after
            // frames 1–4 (card edge 568 → 204 → 90 → 42 → 24 → 20 px).
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.15, 0.7, 0.3, 1)
            ctx.allowsImplicitAnimation = true
            if !sidebarDetached { sidebarHost.animator().frame = target.sidebar }
            contentContainer.animator().frame = target.content
            cardCornerRadius = target.cornerRadius
            if paneCards.count == 1, let c = paneCards.first { c.cornerRadius = target.cornerRadius }
        } completionHandler: { [weak self] in
            guard let self, self.frameAnimationGeneration == generation else { return }
            self.animatingFrames = false
            for c in self.paneCards { c.frozenWebBounds = nil }
            self.sidebarVisible = visible
            self.floatingSidebar = floating
            self.contentFullscreen = fullscreen
            self.needsLayout = true
            self.layoutSubtreeIfNeeded()
        }
    }
}


private final class ShellLibraryContainerView: NSView {
    var theme: SpaceTheme? {
        didSet { if theme != oldValue { updateAppearance() } }
    }
    private var applicationAppearance: NSKeyValueObservation?

    override var isFlipped: Bool { true }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applicationAppearance = nil
        guard window != nil else { return }
        applicationAppearance = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateAppearance() }
        }
        updateAppearance()
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        updateAppearance()
    }

    private func updateAppearance() {
        guard window != nil, let theme, let host = subviews.first else { return }
        // Arc applies this stage to the BrowserWindow. Scope that parent
        // context to Library because Crack's other surfaces have their own
        // window appearance setup.
        let inherited = theme.libraryWindowAppearance(in: NSApp.effectiveAppearance)
        if appearance != inherited { appearance = inherited }
        let local = theme.libraryContentAppearance(in: inherited)
        if host.appearance != local { host.appearance = local }
    }
}

/// Thin vertical grab area on the DevTools divider.
final class DevToolsResizeHandle: NSView {
    var onDrag: ((CGFloat) -> Void)?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDragged(with event: NSEvent) { onDrag?(event.deltaX) }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }
}
