import AppKit
import SwiftUI

/// Pages are separate Chromium child windows stacked above the shell, so a
/// sidebar drawn inside the shell would be covered and the shell never sees the
/// pointer over a page. The sidebar therefore moves into its own child panel
/// above the page windows while it floats. Its soft shadow is drawn in a second
/// child panel under that one, which never takes the pointer.
@MainActor
final class FloatingSidebarController {
    unowned let shell: ShellView
    unowned let window: NSWindow
    /// Whether the anchored sidebar is hidden right now (floating only makes sense then).
    var sidebarHidden: () -> Bool = { false }
    var keepShown: () -> Bool = { false }
    var palette: () -> SpacePalette
    var pager: SpacePager?
    /// Called after the panel is attached so the overlay panel can be re-ordered above it.
    var didAttachPanel: (() -> Void)?
    /// The detached sidebar reaches its own NSPanel in the responder chain.
    /// Share the owner's pager only after native descendant scroll forwarding.
    var forwardedSpaceSwipeScroll: ((NSEvent) -> Bool)?

    /// The strip on the floating sidebar's trailing edge that resizes it.
    let resizeRegion = SidebarResizeRegionView()
    /// A resize drag is in progress. Arc tracks hover on mouse-moved events
    /// only, so nothing is re-evaluated during the drag, nor afterwards until
    /// the pointer moves again.
    var isResizing = false {
        didSet {
            guard isResizing != oldValue else { return }
            if !isResizing { pointerAtResizeEnd = NSEvent.mouseLocation }
        }
    }
    /// The resize drag is narrower than the collapse width: the sidebar is out
    /// of sight until the drag widens again or ends.
    var resizePreviewsHidden = false {
        didSet {
            guard resizePreviewsHidden != oldValue else { return }
            slider.isHidden = resizePreviewsHidden
            shadowView.isHidden = resizePreviewsHidden
        }
    }

    private(set) var isShown = false
    private var isExiting = false
    private var pointerAtResizeEnd: CGPoint?
    private var panel: FloatingSidebarPanel?
    private var shadowPanel: NSPanel?
    private let shadowView = FloatingSidebarShadowView()
    private weak var previousKeyWindow: NSWindow?
    /// The sidebar's rounded body; it slides inside the panel (see `panelFrame`).
    private let slider = NSView()
    private let blur = WindowThemeBackdrop(frame: .zero)
    private var gradientHost: NSHostingView<SpaceBackground>?
    private var trafficLights: FloatingTrafficLights?
    private var transition = 0
    private var pointer: CGPoint?
    private var lastPointerObservation: TimeInterval?
    private var lastMovement: TimeInterval = 0
    private var movementClock = MovementClock.sample
    private var reveal = FloatingSidebarReveal()
    private var mouseMonitor: Any?
    private var closeObserver: NSObjectProtocol?
    private var poll: Timer?
    private var revealDeadline: TimeInterval?
    private var revealTask: Task<Void, Never>?
    private var preparationPointer: PreparationPointer?
    private var appearanceObservation: NSKeyValueObservation?

    private struct PreparationPointer {
        let location: CGPoint
        let moveCount: UInt32
    }

    private enum MovementClock: Int {
        case sample, appKitEvent, quartzAfterPreparation
    }

    typealias Metrics = FloatingSidebarMetrics

    init(shell: ShellView, window: NSWindow, palette: @escaping () -> SpacePalette) {
        self.shell = shell
        self.window = window
        self.palette = palette
    }

    deinit {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        poll?.invalidate()
        revealTask?.cancel()
    }

    func install() {
        guard poll == nil else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            self?.pointerMoved(event: event)
            return event
        }
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                               object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowClosed() }
        }
        appearanceObservation = window.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.matchWindowAppearance() }
        }
        // The global location sample bridges movement outside the browser window
        // and movement that Chromium handles without a local AppKit event.
        poll = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        poll?.tolerance = 0.01
    }

    private func pointerMoved(event: NSEvent? = nil) {
        let eligible = canFloat
        guard eligible, window.acceptsFirstMouseWithinBrowserWindowFamily else {
            pointer = nil
            lastPointerObservation = nil
            preparationPointer = nil
            reveal.reset()
            scheduleReveal(at: nil)
            if !eligible {
                hide(animated: false)
            } else if isShown && !keepShown() {
                hide(animated: true)
            }
            return
        }

        if isResizing { return }
        if let rest = pointerAtResizeEnd {
            if NSEvent.mouseLocation == rest { return }
            pointerAtResizeEnd = nil
        }

        let now = ProcessInfo.processInfo.systemUptime
        let location = NSEvent.mouseLocation
        let previousObservation = lastPointerObservation
        let preparedAtPointer = preparationPointer
        lastPointerObservation = now
        preparationPointer = nil
        let edges = reveal.edges(at: location, windowFrame: window.frame, toolbarShown: shell.focusedToolbarHeight > 0,
                                 contentInset: CrackMetrics.contentInset)
        let onInnerEdge = edges.onInnerEdge, onOuterEdge = edges.onOuterEdge

        if pointer != location {
            lastMovement = now
            movementClock = .sample
            if let previousObservation {
                if let event, let source = event.window,
                   source.convertPoint(toScreen: event.locationInWindow) == location,
                   event.timestamp >= previousObservation, event.timestamp <= now {
                    lastMovement = event.timestamp
                    movementClock = .appKitEvent
                } else if onInnerEdge || onOuterEdge, let preparedAtPointer,
                          pointer == preparedAtPointer.location,
                          CGEventSource.counterForEventType(.combinedSessionState, eventType: .mouseMoved) != preparedAtPointer.moveCount {
                    // A blocked host transfer can hide a real move from AppKit.
                    // Use Quartz only for that one observation, within its sample
                    // interval and the currently confirmed edge.
                    let age = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
                    let movedAt = ProcessInfo.processInfo.systemUptime - age
                    if movedAt >= previousObservation, movedAt <= now, NSEvent.mouseLocation == location {
                        lastMovement = movedAt
                        movementClock = .quartzAfterPreparation
                    }
                }
            }
            pointer = location
        }

        switch reveal.record(edges, now: now, lastMovement: lastMovement, isShown: isShown,
                             sidebarWidth: shell.sidebarWidth, keepShown: keepShown) {
        case .idle:
            scheduleReveal(at: nil)
        case .hide:
            scheduleReveal(at: nil)
            hide(animated: true)
        case .show:
            scheduleReveal(at: nil)
            show()
        case .wait(let deadline):
            scheduleReveal(at: deadline)
            if !shell.sidebarDetached {
                preparationPointer = PreparationPointer(location: location,
                    moveCount: CGEventSource.counterForEventType(.combinedSessionState, eventType: .mouseMoved))
                preparePanelForReveal()
            }
        }
    }

    /// The sidebar floats in window fullscreen too: Arc's sidebar presentation
    /// does not depend on fullscreen, and its floating sidebar comes out over
    /// the full-bleed page there. A fullscreen page keeps it away.
    private var canFloat: Bool {
        window.isVisible && !shell.contentFullscreen && sidebarHidden()
    }

    private func windowClosed() {
        poll?.invalidate()
        poll = nil
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
        hide(animated: false)
    }

    private func scheduleReveal(at deadline: TimeInterval?) {
        guard revealDeadline != deadline else { return }
        revealTask?.cancel()
        revealTask = nil
        revealDeadline = deadline
        guard let deadline else { return }
        revealTask = Task { @MainActor [weak self] in
            let delay = max(0, deadline - ProcessInfo.processInfo.systemUptime)
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self, self.revealDeadline == deadline else { return }
            self.revealDeadline = nil
            self.revealTask = nil
            self.pointerMoved()
        }
    }

    /// The sidebar's floating frame on screen, from the shell's layout.
    private var targetFrame: NSRect {
        let f = shell.frames(sidebarVisible: false, floating: true, fullscreen: false, width: shell.sidebarWidth).sidebar
        return window.convertToScreen(shell.convert(f, to: nil))
    }

    private var geometry: FloatingSidebarGeometry { .init(target: targetFrame, window: window.frame) }
    private var panelFrame: NSRect { geometry.panel }
    private func slideFrame(shown: Bool) -> NSRect { geometry.slider(shown: shown) }
    private var shadowPanelFrame: NSRect { geometry.shadowPanel }
    private func shadowFrame(forSlider frame: NSRect) -> NSRect { geometry.shadow(forSlider: frame) }
    private var resizeRegionFrame: NSRect { geometry.resizeRegion(previewsHidden: resizePreviewsHidden) }

    private func makePanel() -> FloatingSidebarPanel {
        let p = FloatingSidebarPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 600),
                                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        // The system window shadow draws a dark rim around the card; Arc's
        // floating sidebar has only its own soft shadow image.
        p.hasShadow = false
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.ignoresMouseEvents = true
        p.forwardedSpaceSwipeScroll = { [weak self] event in
            self?.forwardedSpaceSwipeScroll?(event) ?? false
        }
        let content = NSView(frame: p.contentRect(forFrameRect: p.frame))
        content.wantsLayer = true
        content.layer?.masksToBounds = true
        p.contentView = content
        slider.wantsLayer = true
        slider.layer?.cornerRadius = Metrics.cornerRadius
        slider.layer?.cornerCurve = .circular
        slider.layer?.masksToBounds = true
        slider.layer?.borderWidth = 1
        slider.layer?.borderColor = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.3).cgColor
        content.addSubview(slider)
        // The strip shows once the sidebar has landed.
        resizeRegion.isHidden = true
        content.addSubview(resizeRegion, positioned: .above, relativeTo: slider)
        blur.autoresizingMask = [.width, .height]
        slider.addSubview(blur)
        let g = NSHostingView(rootView: SpaceBackground(palette: palette(), pager: pager))
        g.sizingOptions = []
        g.autoresizingMask = [.width, .height]
        slider.addSubview(g)
        gradientHost = g
        let lights = FloatingTrafficLights(browserWindow: window)
        lights.willAct = { [weak self] in self?.hide(animated: false) }
        trafficLights = lights
        shadowPanel = makeShadowPanel()
        p.appearance = window.appearance
        shadowPanel?.appearance = window.appearance
        return p
    }

    /// Arc's floating sidebar lives in the browser window and draws in that
    /// window's appearance, which follows the Space's theme. A child panel
    /// does not inherit its parent's appearance, so the panels copy it; system
    /// colours in the sidebar (labels, scrollers, the overflow arrows) would
    /// otherwise follow the application's appearance instead.
    private func matchWindowAppearance() {
        panel?.appearance = window.appearance
        shadowPanel?.appearance = window.appearance
    }

    private func makeShadowPanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 600),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = true
        let content = NSView(frame: p.contentRect(forFrameRect: p.frame))
        content.wantsLayer = true
        content.layer?.masksToBounds = true
        p.contentView = content
        shadowView.alphaValue = Metrics.shadowOpacity
        content.addSubview(shadowView)
        return p
    }

    private func refreshBackdrop() {
        guard panel != nil else { return }
        let pal = palette()
        for v in [blur, gradientHost as NSView?].compactMap({ $0 }) { v.frame = slider.bounds }
        gradientHost?.rootView = SpaceBackground(palette: pal, pager: pager)
        if let pager {
            pager.configureBackdrop(blur)
        } else {
            blur.configure(vibrant: pal.vibrant, dark: pal.isDark, style: pal.translucencyStyle)
        }
    }

    /// The parent pager calls this after publishing each presentation frame.
    func refreshTheme() { refreshBackdrop() }

    /// Keep the live sidebar host mounted across ordinary hides. The
    /// clipped child panel is transparent and passes through page input.
    private func preparePanelForReveal() {
        guard !shell.sidebarDetached else { return }
        let p = panel ?? makePanel()
        panel = p
        p.ignoresMouseEvents = true
        layoutPanel(p)
        let host = shell.sidebarHost
        host.removeFromSuperview()
        host.frame = slider.bounds
        host.autoresizingMask = [.width, .height]
        host.layer?.cornerRadius = 0
        host.shadow = nil
        slider.addSubview(host)
        if let lights = trafficLights {
            lights.setFrameOrigin(NSPoint(x: 13, y: slider.bounds.height - CrackMetrics.titleRowCenter - lights.frame.height / 2))
            slider.addSubview(lights, positioned: .above, relativeTo: host)
            // A fullscreen window has no window buttons; Arc's floating sidebar shows none there.
            lights.isHidden = window.styleMask.contains(.fullScreen)
        }
        shell.sidebarDetached = true
        refreshBackdrop()
        orderPanel(p)
    }

    private func orderPanel(_ p: FloatingSidebarPanel) {
        guard p.parent !== window || !p.isVisible else { return }
        // The shadow goes under the sidebar panel and above the pages.
        if let shadowPanel, shadowPanel.parent !== window {
            if p.parent === window { window.removeChildWindow(p) }
            window.addChildWindow(shadowPanel, ordered: .above)
        }
        if p.parent !== window { window.addChildWindow(p, ordered: .above) }
        shadowPanel?.orderFront(nil)
        p.orderFront(nil)
        didAttachPanel?()
    }

    private func slideSpring() -> CASpringAnimation { FloatingSidebarMetrics.slideSpring() }

    /// A slide that interrupts another starts from where the sidebar is on screen.
    private func settleAtPresentedPosition() {
        guard let x = slider.layer?.presentation()?.frame.minX else { return }
        slider.animations = [:]
        shadowView.animations = [:]
        slider.layer?.removeAllAnimations()
        shadowView.layer?.removeAllAnimations()
        var frame = slider.frame
        frame.origin.x = x
        slider.frame = frame
        shadowView.frame = shadowFrame(forSlider: frame)
    }

    private func slide(to frame: NSRect, completion: @escaping @MainActor () -> Void) {
        let spring = slideSpring()
        slider.animations = ["frameOrigin": spring]
        shadowView.animations = ["frameOrigin": spring]
        let shadowOrigin = shadowFrame(forSlider: frame).origin
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = spring.duration
            slider.animator().setFrameOrigin(frame.origin)
            shadowView.animator().setFrameOrigin(shadowOrigin)
        } completionHandler: {
            Task { @MainActor in completion() }
        }
    }

    func show() {
        guard !isShown, canFloat else { return }
        scheduleReveal(at: nil)
        preparePanelForReveal()
        guard let p = panel else { return }
        if isExiting { settleAtPresentedPosition() }
        reposition()
        isShown = true
        isExiting = false
        transition &+= 1
        let generation = transition
        if let key = NSApp.keyWindow, key !== p, key === window || key.parent === window {
            previousKeyWindow = key
        }
        p.ignoresMouseEvents = false
        shell.floatingSidebar = true
        orderPanel(p)
        // The panel now hangs from the browser window, so it shares its key appearance.
        trafficLights?.refreshKeyAppearance()
        slide(to: slideFrame(shown: true)) { [weak self] in
            guard let self, self.transition == generation else { return }
            self.slider.animations = [:]
            self.shadowView.animations = [:]
            self.resizeRegion.isHidden = false
        }
    }

    func hide(animated: Bool) {
        scheduleReveal(at: nil)
        guard shell.sidebarDetached, let p = panel, isShown || !animated else { return }
        let wasEntering = isShown && !slider.animations.isEmpty
        isShown = false
        isExiting = animated
        transition &+= 1
        let generation = transition
        disablePanelInput(p)
        resizeRegion.isHidden = true
        guard animated else {
            slider.animations = [:]
            shadowView.animations = [:]
            releasePanel(p, floating: false)
            return
        }
        if wasEntering { settleAtPresentedPosition() }
        slide(to: slideFrame(shown: false)) { [weak self] in
            guard let self, self.transition == generation else { return }
            self.slider.animations = [:]
            self.shadowView.animations = [:]
            self.isExiting = false
            self.shell.floatingSidebar = false
            self.reposition()
        }
    }

    /// The sidebar is about to be anchored (⌘S while floating): put it back in the
    /// shell at its floating frame so the anchoring animation starts from there.
    func prepareForAnchoring() {
        scheduleReveal(at: nil)
        guard shell.sidebarDetached, let p = panel else { return }
        releasePanel(p, floating: isShown || isExiting)
    }

    private func releasePanel(_ p: FloatingSidebarPanel, floating: Bool) {
        isShown = false
        isExiting = false
        transition &+= 1
        disablePanelInput(p)
        slider.animations = [:]
        shadowView.animations = [:]
        resizeRegion.isHidden = true
        if p.parent === window { window.removeChildWindow(p) }
        p.orderOut(nil)
        if let shadowPanel {
            if shadowPanel.parent === window { window.removeChildWindow(shadowPanel) }
            shadowPanel.orderOut(nil)
        }
        reattach(floating: floating)
    }

    private func disablePanelInput(_ p: FloatingSidebarPanel) {
        let wasKey = p.isKeyWindow
        p.ignoresMouseEvents = true
        guard wasKey, NSApp.isActive, window.isVisible else { return }
        if let key = previousKeyWindow, key.isVisible, key === window || key.parent === window {
            key.makeKey()
        }
        if p.isKeyWindow { window.makeKey() }
    }

    private func reattach(floating: Bool) {
        let host = shell.sidebarHost
        host.removeFromSuperview()
        host.autoresizingMask = []
        shell.addSubview(host, positioned: .below, relativeTo: shell.resizeHandle)
        shell.sidebarDetached = false
        shell.floatingSidebar = floating
        shell.needsLayout = true
        shell.layoutSubtreeIfNeeded()
    }

    /// Window moved or resized while floating.
    func reposition() {
        guard shell.sidebarDetached, let p = panel else { return }
        layoutPanel(p)
    }

    private func layoutPanel(_ p: FloatingSidebarPanel) {
        let frame = panelFrame
        if p.frame != frame { p.setFrame(frame, display: isShown) }
        if let shadowPanel {
            let shadow = shadowPanelFrame
            if shadowPanel.frame != shadow { shadowPanel.setFrame(shadow, display: isShown) }
        }
        let strip = resizeRegionFrame
        if resizeRegion.frame != strip { resizeRegion.frame = strip }
        guard !isExiting else { return }
        let target = slideFrame(shown: isShown)
        if slider.frame != target { slider.frame = target }
        let shadow = shadowFrame(forSlider: target)
        if shadowView.frame != shadow { shadowView.frame = shadow }
    }
}
