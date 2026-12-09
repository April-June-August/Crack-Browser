import AppKit

/// Commands remain bound to the same native media session as the snapshot.
struct PictureInPictureActions {
    var backToTab: () -> Void
    var togglePlayback: () -> Void
    var skip: (Double) -> Void = { _ in }
    var close: () -> Void
    var seek: ((Double) -> Void)?
    var next: (() -> Void)?
    var previous: (() -> Void)?
    var toggleMicrophone: (() -> Void)?
    var toggleCamera: (() -> Void)?
    var hangUp: (() -> Void)?
    var minimize: (() -> Void)? = nil
    var setPlayback: ((Bool) -> Void)? = nil
    var isSourceValid: () -> Bool = { true }
    /// Context menu "Turn off" (PictureInPictureAction.autoPipTurnedOffUntilReenabled).
    var turnOffAutomatic: (() -> Void)? = nil
    /// Context menu "Mute"/"Unmute" (PictureInPictureAction.toggleMute).
    var toggleMute: (() -> Void)? = nil
}

/// Shows a page's Picture in Picture video as Arc does: in one floating panel
/// of the browser's own. The engine hands over the view that draws the video;
/// the panel holds it under the controls. The page's session lasts while that
/// view is visible in a window, so the panel comes down only when the engine
/// reports the session over or the source goes away.
@MainActor
final class PictureInPictureChrome {
    static let shared = PictureInPictureChrome()

    private(set) var sessionID: UUID?
    private(set) var sourceTabID: UUID?
    /// One showing of the panel; a new value for every session shown.
    private(set) var presentationID: UUID?
    private(set) var actions: PictureInPictureActions?
    private(set) var playback = PictureInPicturePlaybackSnapshot()
    var isPlaying: Bool { playback.isPlaying && sessionID != nil }

    nonisolated static let cornerRadius: CGFloat = 6

    private var panel: PictureInPicturePanel?
    private var storedPosition: PictureInPictureWindowPosition?
    private var onPositionChange: ((Data) -> Void)?
    private var lastPresentedFrame: CGRect?
    private var presentationDriver: PictureInPicturePresentationDriver?
    private var frameSpringResponse = 0.9
    private var frameSpringDamping = 0.9
    /// Where the frame spring last headed. A change of the video's size that
    /// leads to that same size starts no new spring.
    private var frameSpringTarget: CGRect?
    private var currentCorner: PictureInPictureWindowPosition.Corner?
    private var logicalContentFrame: CGRect?
    private var didBindProxy = false
    private var scalarMotion = PictureInPictureScalarMotion()
    private var scalarDriver: SpaceSwipeFrameDriver?
    private var visualAnchor = CGPoint.zero
    /// The video's own size. Its shape is the shape of the content.
    private var contentSize: CGSize?
    /// The display the session was presented on, used while the panel is on none.
    private weak var presentationScreen: NSScreen?
    private var viewport: ((CGSize) -> Void)?
    private var reportedViewport: CGSize?
    /// The context menu; lives with the presentation.
    private var contextMenu: PictureInPictureContextMenu?

    private init() {}

    /// The application imports LastPiPPosition's original Data and owns its
    /// persistence. This adapter never opens Arc or Crack preference domains.
    func configure(positionData: Data?, onPositionChange: @escaping (Data) -> Void) {
        storedPosition = positionData.flatMap { try? JSONDecoder().decode(PictureInPictureWindowPosition.self, from: $0) }
        self.onPositionChange = onPositionChange
    }

    /// A Picture in Picture session of the page started, and `videoView` draws
    /// its video, whose own size is `contentSize`. Every call is a new
    /// presentation, also for a page that was shown before. `screen` is the
    /// display the page is on. `viewport` is told the size, in points, at which
    /// the video is shown. Returns false, showing nothing, when the video has
    /// no usable size or no display is attached. On true the view is in the
    /// panel and visible.
    @discardableResult
    func activate(sessionID: UUID, sourceTabID: UUID, videoView: NSView, contentSize: CGSize,
                  state: PictureInPicturePlaybackSnapshot, actions: PictureInPictureActions,
                  presentation: PictureInPicturePresentationInput = .init(),
                  screen: NSScreen? = nil, viewport: ((CGSize) -> Void)? = nil) -> Bool {
        guard let aspect = PictureInPictureWindowGeometry.aspect(contentSize) else { return false }
        PictureInPictureZeroPanelProbe.runOnceIfRequested()
        let animated = presentation.animated ?? (panel == nil)
        // The outgoing presentation's position is stored first: the new one starts from it.
        detach()
        guard let layout = presentationLayout(aspect: aspect, animated: animated,
            sourceRectInScreen: presentation.sourceRectInScreen, screen: screen) else { return false }
        self.sessionID = sessionID
        self.sourceTabID = sourceTabID
        presentationID = UUID()
        playback = state
        bindActions(actions)
        self.contentSize = contentSize
        presentationScreen = layout.screen
        self.viewport = viewport
        let plan = layout.plan
        lastPresentedFrame = plan.targetFrame
        logicalContentFrame = plan.initialFrame
        updateCurrentCorner(for: plan.targetFrame)
        let token = sessionID
        let presentationToken = presentationID
        let panel = PictureInPicturePanel(actionProvider: { [weak self] in
            guard let self, self.sessionID == token, self.presentationID == presentationToken else { return nil }
            guard self.actions?.isSourceValid() == true else { return nil }
            return self.actions
        })
        self.panel = panel
        // The menu's delegate is the controller, and the menu is the PiP content
        // view's menu.
        let contextMenu = PictureInPictureContextMenu(source: { [weak self] in
            guard let self, self.sessionID == token, self.presentationID == presentationToken else { return nil }
            return .init(playback: self.playback, actions: self.actions)
        })
        // After the menu closes, on the main queue, the window content is removed
        // from and added back to its host layer.
        contextMenu.onClose = { [weak self, weak panel] in
            guard let self, self.sessionID == token, self.presentationID == presentationToken else { return }
            panel?.content.reattachContent()
        }
        panel.contentView?.menu = contextMenu.menu
        self.contextMenu = contextMenu
        // The panel is itself resizable; AppKit's live resize keeps the content's
        // shape, and the content frame follows the window while tracking.
        panel.contentAspectRatio = CGSize(width: aspect, height: 1)
        panel.minSize = layout.limits.minimum
        panel.maxSize = layout.limits.maximum
        panel.onLiveResize = { [weak self, weak panel] phase, frame in
            guard let self, let panel, self.sessionID == token, self.presentationID == presentationToken else { return }
            self.handleLiveResize(phase, frame: frame, in: panel)
        }
        panel.controls.apply(state)
        panel.controls.prepareInitialHosting()
        panel.content.installVideoView(videoView, aspect: aspect, fallbackScreen: layout.screen)
        // Arc orders its newly constructed, zero-sized panel before asking for
        // the screen it is on.
        panel.order(.above, relativeTo: 0)
        if PictureInPicturePresentationAdmission.needsSourceLayout(
            plan: plan, sourceRectInScreen: presentation.sourceRectInScreen) {
            panel.setFrame(plan.initialFrame, display: true)
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        let presenterHasScreen = panel.screen != nil
        PictureInPictureDiagnostics.log("pip-entry-admission sourceRect=\(presentation.sourceRectInScreen as Any) response=\(plan.response) presenterFrame=\(panel.frame) presenterHasScreen=\(presenterHasScreen) content=\(contentSize)")
        guard PictureInPicturePresentationAdmission.startsSpring(plan: plan,
                presenterHasScreen: presenterHasScreen,
                sourceRectInScreen: presentation.sourceRectInScreen) else {
            applyLogicalFrame(plan.targetFrame, in: panel)
            lastPresentedFrame = plan.targetFrame
            panel.controls.setInteractionState(.settled)
            return true
        }
        // The spring's first frame is applied here: the engine goes on with the
        // session only once the video view is visible.
        applyLogicalFrame(plan.initialFrame, in: panel)
        startFrameSpring(plan)
        return true
    }

    func update(sessionID: UUID, state: PictureInPicturePlaybackSnapshot) {
        guard self.sessionID == sessionID else { return }
        playback = state
        panel?.controls.apply(state)
    }

    func deactivate(sessionID: UUID) {
        guard self.sessionID == sessionID else { return }
        detach()
    }

    /// The video being shown changed its own size. As in Arc, the new size is
    /// the content's from here on; when its shape differs from the shape now
    /// shown, the content springs, from where it is and at rest, to the new
    /// shape fitted about its center.
    func updateContentSize(_ size: CGSize, sessionID: UUID) {
        guard self.sessionID == sessionID, let panel, size.width.isFinite, size.height.isFinite else { return }
        contentSize = size
        guard let aspect = PictureInPictureWindowGeometry.aspect(size) else { return }
        let shownOn = panel.screen
        guard let screen = shownOn ?? presentationScreen ?? NSScreen.main else { return }
        panel.contentAspectRatio = CGSize(width: aspect, height: 1)
        panel.minSize = PictureInPictureWindowGeometry.minimumSize(aspect: aspect)
        panel.maxSize = PictureInPictureWindowGeometry.maximumSize(aspect: aspect,
            screenFrame: screen.frame, visibleFrame: screen.visibleFrame)
        panel.content.setContentAspect(aspect)
        guard let frame = logicalContentFrame,
              abs(aspect - (PictureInPictureWindowGeometry.aspect(frame.size) ?? 0)) > 0.01,
              let target = PictureInPictureWindowGeometry.refittedFrame(frame, contentSize: size,
                screenFrame: screen.frame, visibleFrame: screen.visibleFrame),
              frameSpringTarget?.size != target.size else { return }
        PictureInPictureDiagnostics.log("pip-content-size size=\(size) from=\(frame) target=\(target) onScreen=\(shownOn != nil)")
        guard shownOn != nil else {
            presentationDriver?.invalidate()
            presentationDriver = nil
            applyLogicalFrame(target, in: panel)
            lastPresentedFrame = target
            panel.controls.setInteractionState(.settled)
            return
        }
        startFrameSpring(PictureInPicturePresentationPlan(initialFrame: frame, targetFrame: target,
            response: 0.9, dampingRatio: 0.9))
    }

    private func detach() {
        let positionData = positionDataToSave()
        if didBindProxy, let presentationID { PictureInPictureProxyKeyWindow.shared.invalidate(ownerID: presentationID) }
        didBindProxy = false
        presentationDriver?.invalidate()
        presentationDriver = nil
        scalarDriver?.invalidate()
        scalarDriver = nil
        contextMenu?.menu.cancelTrackingWithoutAnimation()
        contextMenu = nil
        if let panel {
            panel.contentView?.menu = nil
            panel.stopInputMonitoring()
            // The view belongs to the engine and is shown again for the page's
            // next session; it leaves with nothing of this panel attached.
            panel.content.removeVideoView()
            panel.orderOut(nil)
        }
        panel = nil
        lastPresentedFrame = nil
        frameSpringTarget = nil
        currentCorner = nil
        logicalContentFrame = nil
        contentSize = nil
        presentationScreen = nil
        viewport = nil
        reportedViewport = nil
        scalarMotion = PictureInPictureScalarMotion()
        visualAnchor = .zero
        frameSpringResponse = 0.9
        frameSpringDamping = 0.9
        sessionID = nil
        sourceTabID = nil
        presentationID = nil
        actions = nil
        playback = PictureInPicturePlaybackSnapshot()
        if let positionData { onPositionChange?(positionData) }
    }

    /// Where and how the session enters, the size limits for its shape, and the
    /// display those limits were taken from. `screen` is the display the source
    /// page is on; a stored position naming a display takes precedence.
    private func presentationLayout(aspect: CGFloat, animated: Bool, sourceRectInScreen: CGRect?,
                                    screen: NSScreen?)
        -> (plan: PictureInPicturePresentationPlan, limits: (minimum: CGSize, maximum: CGSize), screen: NSScreen)? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        let currentIndex = screen.flatMap { current in screens.firstIndex { $0 === current } }
            ?? screens.firstIndex(where: { $0 === NSScreen.main }) ?? 0
        let requestedIndex: Int?
        switch storedPosition {
        case let .screen(_, _, index), let .offscreen(_, _, index): requestedIndex = index
        default: requestedIndex = nil
        }
        let selected = screens[requestedIndex.flatMap { screens.indices.contains($0) ? $0 : nil } ?? currentIndex]
        let candidates = screens.map { PictureInPicturePresentationScreen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
        // A stored position that no longer gives a usable frame falls back to the default corner.
        guard let plan = PictureInPicturePresentationPlan.make(position: storedPosition, aspect: aspect,
                screens: candidates, currentScreenIndex: currentIndex, animated: animated,
                sourceRectInScreen: sourceRectInScreen)
            ?? PictureInPicturePresentationPlan.make(position: nil, aspect: aspect,
                screens: candidates, currentScreenIndex: currentIndex, animated: animated,
                sourceRectInScreen: sourceRectInScreen) else { return nil }
        return (plan, (PictureInPictureWindowGeometry.minimumSize(aspect: aspect),
                       PictureInPictureWindowGeometry.maximumSize(aspect: aspect,
                            screenFrame: selected.frame, visibleFrame: selected.visibleFrame)), selected)
    }

    /// Springs the content's frame along `plan`, replacing a spring in flight.
    private func startFrameSpring(_ plan: PictureInPicturePresentationPlan,
                                  initialVelocity: SIMD4<Double> = .zero) {
        guard let panel, let token = sessionID, let presentationToken = presentationID else { return }
        presentationDriver?.invalidate()
        frameSpringResponse = plan.response
        frameSpringDamping = plan.dampingRatio
        frameSpringTarget = plan.targetFrame
        let driver = PictureInPicturePresentationDriver(plan: plan, initialVelocity: initialVelocity,
            onFrame: { [weak self, weak panel] frame in
                guard let self, let panel, self.panel === panel,
                      self.sessionID == token, self.presentationID == presentationToken else { return }
                self.applyLogicalFrame(frame, in: panel)
            }, onCompletion: { [weak self, weak panel] in
                guard let self, let panel, self.panel === panel,
                      self.sessionID == token, self.presentationID == presentationToken else { return }
                self.lastPresentedFrame = self.logicalContentFrame
                self.presentationDriver = nil
                panel.controls.setInteractionState(.settled)
            })
        presentationDriver = driver
        driver.start()
        if presentationDriver != nil { panel.controls.setInteractionState(.animating) }
    }

    func cancelPresentationForUserInteraction(in window: NSWindow) {
        guard let panel, panel === window else { return }
        presentationDriver?.invalidate()
        presentationDriver = nil
        lastPresentedFrame = logicalContentFrame ?? window.frame
        panel.controls.setInteractionState(.settled)
    }

    @discardableResult
    func beginPan(in window: NSWindow) -> Bool {
        guard let panel, panel === window else { return false }
        cancelPresentationForUserInteraction(in: window)
        panel.controls.setInteractionState(.tracking)
        return true
    }

    func finishPan(_ release: PictureInPicturePanPolicy.ReleasePlan, in window: NSWindow) {
        guard let panel, panel === window, sessionID != nil, presentationID != nil else { return }
        presentationDriver?.invalidate()
        presentationDriver = nil
        updateCurrentCorner(for: release.targetFrame)
        PictureInPictureDiagnostics.log("pip-pan-release initial=\(release.initialFrame) target=\(release.targetFrame) fast=\(release.usesFastProjection) velocity=\(release.initialVelocity) animate=\(release.requiresAnimation)")
        guard release.requiresAnimation else {
            applyLogicalFrame(release.targetFrame, in: panel)
            lastPresentedFrame = release.targetFrame
            panel.controls.setInteractionState(.settled)
            return
        }
        startFrameSpring(PictureInPicturePresentationPlan(initialFrame: release.initialFrame,
            targetFrame: release.targetFrame, response: release.response, dampingRatio: release.dampingRatio),
            initialVelocity: release.initialVelocity)
    }

    func activateInputOwner(in window: NSWindow) {
        guard panel === window, let owner = presentationID,
              let media = sessionID, let source = sourceTabID else { return }
        didBindProxy = true
        PictureInPictureProxyKeyWindow.shared.activate(ownerID: owner, contentWindow: window,
            keyHandler: { [weak self] event in
                guard let self, self.presentationID == owner, self.sessionID == media,
                      self.sourceTabID == source, self.panel === window else { return false }
                return self.handleProxyKey(event)
            })
    }

    private func bindActions(_ actions: PictureInPictureActions) {
        let media = sessionID, presentation = presentationID
        var bound = actions
        bound.skip = { [weak self] delta in
            guard let self, self.sessionID == media, self.presentationID == presentation else { return }
            self.relativeSeek(delta)
        }
        self.actions = bound
    }

    private func relativeSeek(_ delta: Double) {
        guard delta.isFinite, actions?.isSourceValid() == true else { return }
        let target = min(max(playback.playbackTime + delta, 0), playback.duration)
        if target == playback.duration { playback.isPlaying = false }
        playback.playbackTime = target
        panel?.controls.apply(playback)
        if let seconds = PictureInPictureRelativeSeek.transportTime(target) { actions?.seek?(seconds) }
    }

    private func handleProxyKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let actions, actions.isSourceValid() else { return false }
        PictureInPictureDiagnostics.log("pip-proxy-key code=\(event.keyCode) modifiers=\(event.modifierFlags.rawValue) repeat=\(event.isARepeat)")
        switch event.keyCode {
        case 48:
            guard event.modifierFlags.contains(.control), !event.modifierFlags.contains(.command) else { return false }
            actions.backToTab()
        case 49:
            if playback.playPauseEnabled {
                playback.isPlaying.toggle()
                if let setPlayback = actions.setPlayback { setPlayback(playback.isPlaying) }
                else { actions.togglePlayback() }
                panel?.controls.apply(playback)
            }
        case 123, 124:
            guard playback.skipEnabled else { return true }
            let forward = event.keyCode == 124
            if !forward && playback.playbackTime == 0 { actions.previous?() }
            else if forward && playback.playbackTime == playback.duration { actions.next?() }
            else {
                relativeSeek(forward ? 15 : -15)
            }
        default: return false
        }
        return true
    }

    func logicalFrame(in window: NSWindow) -> CGRect? {
        panel === window ? logicalContentFrame : nil
    }

    /// Places the content at `frame`: the panel takes the frame the content
    /// needs, with room around it while a scroll tilts it, and the content is
    /// laid out and transformed inside the panel.
    func applyLogicalFrame(_ frame: CGRect, in window: NSWindow) {
        guard let panel, panel === window, PictureInPicturePresentationPlan.finite(frame), !frame.isEmpty else { return }
        logicalContentFrame = frame
        lastPresentedFrame = frame
        guard let plan = PictureInPicturePhysicalHostPolicy.make(logicalFrame: frame,
                anchorInContent: visualAnchor, percentEngaged: CGFloat(scalarMotion.engagement.value),
                percentDragged: CGFloat(scalarMotion.angle.value), scrollAxis: scalarMotion.scrollAxis,
                reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) else { return }
        PictureInPictureDiagnostics.log("pip-visual-plan logical=\(plan.logicalFrame) grown=\(plan.grownFrame) physical=\(plan.windowFrame) content=\(plan.contentFrameInWindow) angle=\(plan.angleRadians)")
        panel.applyPhysicalPlan(plan)
        reportViewport(frame.size)
    }

    /// Crack adaptation: the page is told the size at which its video is shown,
    /// in whole points, so that its `pictureInPictureWindow` reports that size
    /// and fires `resize` as the panel changes size.
    private func reportViewport(_ size: CGSize) {
        let whole = CGSize(width: size.width.rounded(), height: size.height.rounded())
        guard whole.width > 0, whole.height > 0, whole != reportedViewport else { return }
        reportedViewport = whole
        viewport?(whole)
    }

    /// Starting a live resize sets interaction to tracking; while live, the
    /// content frame equals the window frame; ending the live resize settles the
    /// content.
    private func handleLiveResize(_ phase: PictureInPicturePanel.LiveResizePhase, frame: CGRect, in window: NSWindow) {
        guard let panel, panel === window, frame.width > 10, frame.height > 10 else { return }
        switch phase {
        case .began:
            cancelPresentationForUserInteraction(in: window)
            panel.controls.setInteractionState(.tracking)
        case .changed:
            applyLogicalFrame(frame, in: window)
        case .ended:
            applyLogicalFrame(frame, in: window)
            lastPresentedFrame = frame
            updateCurrentCorner(for: frame)
            panel.controls.setInteractionState(.settled)
        }
    }

    func rememberVisualAnchor(_ anchor: CGPoint, in window: NSWindow) {
        guard panel === window else { return }
        visualAnchor = anchor
    }

    /// Only the verified precise-scroll route drives engagement/angle; pan and
    /// pinch retain logical movement without inventing the scroll tilt effect.
    func beginVisualScroll(anchor: CGPoint, in window: NSWindow) {
        guard panel === window else { return }
        visualAnchor = anchor
        scalarMotion.setEngaged(true, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        ensureScalarDriver()
    }

    func noteVisualScrollTimestamp(_ timestamp: Double, in window: NSWindow) {
        guard panel === window else { return }
        scalarMotion.noteScrollTimestamp(timestamp)
    }

    func updateVisualScroll(delta: CGPoint, timestamp: Double, in window: NSWindow) {
        guard panel === window else { return }
        let interval = window.screen?.maximumRefreshInterval ?? (1.0 / 60)
        scalarMotion.receiveScrollDelta(delta, maximumRefreshInterval: interval,
            timestamp: timestamp, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        ensureScalarDriver()
        guard scalarMotion.angle.target != 0 else { return }
        let session = sessionID, presentation = presentationID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { [weak self, weak window] in
            guard let self, let window, self.panel === window,
                  self.sessionID == session, self.presentationID == presentation else { return }
            self.scalarMotion.resetAngle(ifTimestampMatches: timestamp)
            self.ensureScalarDriver()
        }
    }

    func endVisualScroll(in window: NSWindow) {
        guard panel === window else { return }
        scalarMotion.endScroll(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        ensureScalarDriver()
    }

    private func ensureScalarDriver() {
        guard scalarDriver == nil, !scalarMotion.isResolved,
              let token = sessionID, let presentation = presentationID else { return }
        guard let driver = SpaceSwipeFrameDriver(onFrame: { [weak self] pair in
            guard let self, self.sessionID == token, self.presentationID == presentation,
                  let panel = self.panel, let frame = self.logicalContentFrame else { return }
            self.scalarMotion.advance(pair.targetTimestamp - pair.timestamp)
            self.applyLogicalFrame(frame, in: panel)
            if self.scalarMotion.isResolved {
                self.scalarDriver?.invalidate(); self.scalarDriver = nil
            }
        }) else { return }
        scalarDriver = driver
        if !driver.setPaused(false) { driver.invalidate(); scalarDriver = nil }
    }

    func ownsPresentationWindow(_ window: NSWindow) -> Bool {
        panel === window && sessionID != nil && presentationID != nil
    }

    func hasActiveFrameSpring(in window: NSWindow) -> Bool {
        panel === window && presentationDriver != nil
    }

    func retainedCorner(in window: NSWindow) -> PictureInPictureWindowPosition.Corner? {
        panel === window ? currentCorner : nil
    }

    private func updateCurrentCorner(for frame: CGRect) {
        guard let aspect = contentSize.flatMap(PictureInPictureWindowGeometry.aspect)
                ?? PictureInPictureWindowGeometry.aspect(frame.size) else { currentCorner = nil; return }
        currentCorner = PictureInPictureWindowGeometry.currentCorner(frame: frame, aspect: aspect,
            screens: NSScreen.screens.map { .init(frame: $0.frame, visibleFrame: $0.visibleFrame) })
    }

    /// Command-wheel's direct spring-target setter preserves the active
    /// segment's configuration/velocity. It does not synthesize pan phases or
    /// recalculate the retained corner like a common snap request would.
    func retargetFrameSpring(to target: CGRect, in window: NSWindow) {
        guard panel === window, sessionID != nil, presentationID != nil else { return }
        if let presentationDriver, presentationDriver.retarget(to: target) {
            frameSpringTarget = target
            return
        }
        startFrameSpring(PictureInPicturePresentationPlan(initialFrame: logicalContentFrame ?? window.frame,
            targetFrame: target, response: frameSpringResponse, dampingRatio: frameSpringDamping))
    }

    private func positionDataToSave() -> Data? {
        guard let frame = lastPresentedFrame, frame.width > 10, frame.height > 10 else { return nil }
        let position = PictureInPictureWindowGeometry.position(frame: frame,
            screens: NSScreen.screens.map(\.visibleFrame))
        guard let data = try? JSONEncoder().encode(position) else { return nil }
        storedPosition = position
        return data
    }
}

/// The Picture in Picture window: a borderless, resizable, floating panel on
/// every Space, with a shadow, that holds the video and the controls over it.
/// It can be the main window and never the key window.
final class PictureInPicturePanel: NSPanel, NSWindowDelegate {
    enum LiveResizePhase { case began, changed, ended }
    var onLiveResize: ((LiveResizePhase, CGRect) -> Void)?
    let controls: PictureInPictureControlsView
    let content: PictureInPicturePanelContentView

    init(actionProvider: (@MainActor () -> PictureInPictureActions?)? = nil) {
        controls = PictureInPictureControlsView(frame: .zero, actionProvider: actionProvider)
        content = PictureInPicturePanelContentView(frame: .zero)
        super.init(contentRect: .zero, styleMask: NSWindow.StyleMask(rawValue: 0x88), backing: .buffered, defer: false)
        animationBehavior = .none
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        isFloatingPanel = true
        collectionBehavior = [.canJoinAllSpaces, .managed, .fullScreenAuxiliary]
        level = .floating
        hasShadow = true
        acceptsMouseMovedEvents = true
        isMovableByWindowBackground = false
        ignoresMouseEvents = false
        isReleasedWhenClosed = false
        content.installControls(controls)
        contentView = content
        delegate = self
    }

    func windowWillStartLiveResize(_ notification: Notification) { onLiveResize?(.began, frame) }
    func windowDidResize(_ notification: Notification) {
        guard inLiveResize else { return }
        onLiveResize?(.changed, frame)
    }
    func windowDidEndLiveResize(_ notification: Notification) { onLiveResize?(.ended, frame) }

    func stopInputMonitoring() {
        controlMouseCapture = false
        content.stopInputMonitoring()
    }

    func applyPhysicalPlan(_ plan: PictureInPicturePhysicalHostPolicy.Plan) {
        // AppKit owns this panel's frame during its own live resize: the content
        // follows the window while live, not the reverse.
        if plan.shouldSetWindowFrame(currentFrame: frame, isLiveResize: inLiveResize) {
            setFrame(plan.windowFrame, display: false)
        }
        content.applyPhysicalPlan(plan)
    }

    private var controlMouseCapture = false
    private(set) var isDispatchingUnprojectedControlEvent = false
    override func sendEvent(_ event: NSEvent) {
        guard let plan = content.physicalPlan,
              [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) else {
            super.sendEvent(event); return
        }
        if event.type == .leftMouseDown {
            controlMouseCapture = content.containsProjectedControl(at: event.locationInWindow)
        }
        defer { if event.type == .leftMouseUp { controlMouseCapture = false } }
        guard controlMouseCapture else { super.sendEvent(event); return }
        guard let mapped = Self.unprojectedControlEvent(event, plan: plan) else { return }
        if event.type == .leftMouseDown {
            PictureInPictureDiagnostics.log("pip-projected-control original=\(event.locationInWindow) mapped=\(mapped.locationInWindow) window=\(event.windowNumber)")
        }
        // Only the actual control event stream is remapped. The global pointer,
        // CG deltas and quiet-video NSPan transport remain the original events.
        isDispatchingUnprojectedControlEvent = true
        defer { isDispatchingUnprojectedControlEvent = false }
        super.sendEvent(mapped)
    }

    static func unprojectedControlEvent(_ event: NSEvent,
                                       plan: PictureInPicturePhysicalHostPolicy.Plan) -> NSEvent? {
        guard [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type),
              let point = plan.contentPoint(forWindowPoint: event.locationInWindow) else { return nil }
        return NSEvent.mouseEvent(with: event.type,
            location: CGPoint(x: plan.contentFrameInWindow.minX + point.x,
                              y: plan.contentFrameInWindow.minY + point.y),
            modifierFlags: event.modifierFlags, timestamp: event.timestamp,
            windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber,
            clickCount: event.clickCount, pressure: event.pressure)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { true }
}

/// The panel's content view. It takes the pointer and the gestures, and holds
/// the content: a rounded, bordered box that the physical plan places and
/// tilts, with the view that draws the video and, over it, the controls.
final class PictureInPicturePanelContentView: NSView, NSGestureRecognizerDelegate {
    private var draggedSinceMouseDown = false
    private var panGesture: PictureInPicturePanPolicy.Gesture?
    private let contentContainer = NSView(frame: .zero)
    private weak var controls: PictureInPictureControlsView?
    private weak var videoView: NSView?
    private weak var fallbackScreen: NSScreen?
    private var contentAspect: CGFloat?
    private var tracedVideoLayout: (frame: CGRect, scale: CGFloat)?
    private(set) var physicalPlan: PictureInPicturePhysicalHostPolicy.Plan?

    func installControls(_ controls: PictureInPictureControlsView) {
        self.controls = controls
        contentContainer.wantsLayer = true
        // Every subview is placed by layout: the video view keeps its own fixed
        // frame and must not pass through an autoresized one.
        contentContainer.autoresizesSubviews = false
        styleContent()
        addSubview(contentContainer)
        contentContainer.addSubview(controls)
        needsLayout = true
    }

    /// The look of the box around the content, as in Arc: clipped to a
    /// continuous rounded corner, black at 0.8 behind the video, with a one
    /// point white border at 0.12 over its edge.
    private func styleContent() {
        guard let layer = contentContainer.layer else { return }
        layer.masksToBounds = true
        layer.backgroundColor = NSColor(white: 0, alpha: 0.8).cgColor
        layer.borderWidth = 1
        layer.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
        layer.cornerCurve = .continuous
        layer.cornerRadius = PictureInPictureChrome.cornerRadius
    }

    /// Puts the view that draws the video under the controls. `aspect` is the
    /// video's shape; `fallbackScreen` sizes the view while the panel is on no
    /// display.
    func installVideoView(_ view: NSView, aspect: CGFloat, fallbackScreen: NSScreen?) {
        self.fallbackScreen = fallbackScreen
        contentAspect = aspect
        videoView = view
        if view.superview !== contentContainer {
            contentContainer.addSubview(view, positioned: .below, relativeTo: controls)
        }
        layoutVideoView()
    }

    func removeVideoView() {
        if let videoView, videoView.superview === contentContainer {
            videoView.layer?.sublayerTransform = CATransform3DIdentity
            videoView.removeFromSuperview()
        }
        videoView = nil
    }

    func setContentAspect(_ aspect: CGFloat) {
        contentAspect = aspect
        layoutVideoView()
    }

    /// As in Arc, the view that draws the video does not follow the content's
    /// size. It keeps one frame, derived from the largest size the content may
    /// take on the panel's display, and its layers are scaled to cover the
    /// content. The engine composites at the view's size, so the video is drawn
    /// at one resolution however the panel is resized.
    private func layoutVideoView() {
        guard let videoView, let aspect = contentAspect,
              let screen = window?.screen ?? fallbackScreen ?? NSScreen.main else { return }
        let frame = PictureInPictureWindowGeometry.videoViewFrame(maximumContentSize:
            PictureInPictureWindowGeometry.maximumSize(aspect: aspect,
                screenFrame: screen.frame, visibleFrame: screen.visibleFrame))
        guard frame.width > 0, frame.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if videoView.frame != frame { videoView.frame = frame }
        guard let scale = PictureInPictureWindowGeometry.videoViewScale(
            bounds: contentContainer.bounds.size, videoViewSize: frame.size) else { return }
        videoView.layer?.sublayerTransform = CATransform3DMakeScale(scale, scale, 1)
        if tracedVideoLayout?.frame != frame || tracedVideoLayout?.scale != scale {
            tracedVideoLayout = (frame, scale)
            PictureInPictureDiagnostics.log("pip-video-layout frame=\(frame) scale=\(scale) content=\(contentContainer.bounds.size) inWindow=\(videoView.window != nil)")
        }
    }

    /// Arc re-adds the window content to its host layer after the PiP menu
    /// closes, so the content ends attached to the host. The content box is
    /// Crack's window content and is never detached during menu tracking.
    /// Crack adaptation: an attached box is left in place, because removing it
    /// would reset the physical plan's layer geometry and the controls'
    /// tracking (misplaced controls, no hover, Close ignored). A detached one
    /// is re-added with its plan.
    func reattachContent() {
        guard contentContainer.superview !== self else { return }
        contentContainer.removeFromSuperview()
        addSubview(contentContainer)
        if let physicalPlan { applyPhysicalPlan(physicalPlan) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        if let physicalPlan { applyPhysicalPlan(physicalPlan) }
        else {
            contentContainer.frame = bounds
            controls?.frame = contentContainer.bounds
            layoutVideoView()
        }
    }

    func applyPhysicalPlan(_ plan: PictureInPicturePhysicalHostPolicy.Plan) {
        physicalPlan = plan
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentContainer.frame = plan.contentFrameInWindow
        contentContainer.bounds = plan.contentBounds
        controls?.frame = plan.contentBounds
        styleContent()
        contentContainer.layer?.anchorPoint = plan.anchorPoint
        contentContainer.layer?.position = plan.layerPositionInWindow
        contentContainer.layer?.transform = plan.transform.caTransform
        layoutVideoView()
        CATransaction.commit()
    }

    func contentPoint(forWindowPoint point: CGPoint) -> CGPoint? {
        physicalPlan?.contentPoint(forWindowPoint: point) ?? (physicalPlan == nil ? convert(point, from: nil) : nil)
    }

    func containsProjectedControl(at windowPoint: CGPoint) -> Bool {
        guard let controls, let point = contentPoint(forWindowPoint: windowPoint) else { return false }
        let height = physicalPlan?.contentBounds.height ?? bounds.height
        return controls.containsInteractiveControl(at: CGPoint(x: point.x, y: height - point.y))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let plan = physicalPlan else { return ownIfVideo(super.hitTest(point)) }
        if (window as? PictureInPicturePanel)?.isDispatchingUnprojectedControlEvent == true {
            return ownIfVideo(super.hitTest(point))
        }
        let local = convert(point, from: superview)
        guard let contentPoint = plan.contentPoint(forWindowPoint: local),
              plan.contentBounds.contains(contentPoint) else { return nil }
        if let controls, let hit = controls.hitTestInLocalCoordinates(CGPoint(x: contentPoint.x,
                    y: plan.contentBounds.height - contentPoint.y)) { return hit }
        return self
    }

    /// The view that draws the video takes no events: a hit on it is a hit on
    /// this view, as in Arc.
    private func ownIfVideo(_ hit: NSView?) -> NSView? {
        guard let hit, let videoView, hit === videoView || hit.isDescendant(of: videoView) else { return hit }
        return self
    }

    private lazy var pan: PictureInPictureMinimumPan = {
        let recognizer = PictureInPictureMinimumPan(target: self, action: #selector(didPan(_:)))
        recognizer.delegate = self
        return recognizer
    }()

    /// The window the gestures move: the panel itself.
    private var target: NSWindow? { window }
    private lazy var auxiliaryGestures = PictureInPictureAuxiliaryGestures(contentView: self,
        targetProvider: { [weak self] in self?.target },
        panIsActive: { [weak self] in self?.pan.state == .began || self?.pan.state == .changed })

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { auxiliaryGestures.install() }
        else { auxiliaryGestures.invalidate() }
    }

    func stopInputMonitoring() { auxiliaryGestures.invalidate() }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addGestureRecognizer(pan)
    }
    required init?(coder: NSCoder) { fatalError() }

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        guard gestureRecognizer === pan, event.type == .leftMouseDown, target != nil else { return false }
        guard let controls else { return false }
        if physicalPlan != nil,
           (window as? PictureInPicturePanel)?.isDispatchingUnprojectedControlEvent != true {
            return !containsProjectedControl(at: event.locationInWindow)
        }
        return !controls.containsInteractiveControl(at: controls.convert(event.locationInWindow, from: nil))
    }

    @objc private func didPan(_ recognizer: NSPanGestureRecognizer) {
        guard let target else { panGesture = nil; return }
        switch recognizer.state {
        case .began:
            guard let frame = PictureInPictureChrome.shared.logicalFrame(in: target),
                  let anchor = contentPoint(forWindowPoint: recognizer.location(in: nil)),
                  let gesture = PictureInPicturePanPolicy.Gesture(frameAtBegin: frame,
                    grabAnchorInContent: anchor),
                  PictureInPictureChrome.shared.beginPan(in: target) else { return }
            panGesture = gesture
            auxiliaryGestures.rememberGesture(gesture)
            draggedSinceMouseDown = true
            PictureInPictureDiagnostics.log("pip-pan-begin frame=\(gesture.frameAtBegin) anchor=\(gesture.grabAnchorInContent)")
        case .changed:
            guard let panGesture,
                  let frame = PictureInPicturePanPolicy.trackingFrame(gesture: panGesture,
                    mouseLocationInScreen: NSEvent.mouseLocation,
                    screens: NSScreen.screens.map { .init(frame: $0.frame, visibleFrame: $0.visibleFrame) }) else { return }
            PictureInPictureChrome.shared.applyLogicalFrame(frame, in: target)
        case .ended, .cancelled:
            guard let panGesture else { return }
            self.panGesture = nil
            let screens = NSScreen.screens
            let nativeVelocity = recognizer.velocity(in: nil)
            PictureInPictureDiagnostics.log("pip-pan-end state=\(recognizer.state.rawValue) nativeVelocity=\(nativeVelocity)")
            guard let selected = screens.firstIndex(where: { $0 === target.screen }),
                  let aspect = PictureInPictureWindowGeometry.aspect(target.contentAspectRatio)
                    ?? PictureInPictureWindowGeometry.aspect(PictureInPictureChrome.shared.logicalFrame(in: target)?.size ?? panGesture.frameAtBegin.size),
                  let release = PictureInPicturePanPolicy.release(gesture: panGesture,
                    currentFrame: PictureInPictureChrome.shared.logicalFrame(in: target) ?? panGesture.frameAtBegin,
                    nativePanVelocity: nativeVelocity,
                    reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                    aspect: aspect,
                    screens: screens.map { .init(frame: $0.frame, visibleFrame: $0.visibleFrame) },
                    currentScreenIndex: selected) else {
                controls?.setInteractionState(.settled)
                return
            }
            PictureInPictureChrome.shared.finishPan(release, in: target)
        default: break
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Window edges are resized by AppKit's live resize of this resizable
    // panel (see PictureInPicturePanel); no custom edge tracking.
    override func mouseDown(with event: NSEvent) {
        draggedSinceMouseDown = false
    }

    override func mouseUp(with event: NSEvent) {
        // Arc's overlay installs TapGesture(count: 2) on the video surface.
        // Controls consume their own hit rectangles before this NSView. Use
        // AppKit's click sequence rather than inventing a double-click timer.
        if event.clickCount == 2, !draggedSinceMouseDown {
            if let actions = PictureInPictureChrome.shared.actions, actions.isSourceValid() {
                actions.backToTab()
            }
        }
    }

    // The controls subview shows Arc's controls on hover; the video itself
    // takes no pointer events.
    override func mouseMoved(with event: NSEvent) {}
    // Right-click is NSView's default: it presents this view's `menu`, the
    // PiP context menu (Arc's PIPWindowContent.menu).
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}
