import AppKit
import CrackCEF
import SwiftUI

/// A transient web-content owner. Only promotion inserts a sidebar model;
/// the live Chromium browser is then adopted, preserving its document/history.
@MainActor
final class PeekController: NSObject, @preconcurrency CrackBrowserDelegate {
    weak var owner: MainWindowController?
    private(set) var session: PeekSession
    private(set) var browser: CrackBrowser?
    /// The retained WebContent may keep its source engine context after a
    /// history clone binds its sidebar model to another logical Profile.
    let engineProfileID: UUID
    private let panel = PeekPanel()
    private let surface = PeekSurface()
    private let linkStatus = LinkHoverStatusPresenter()
    private var moving = false
    private(set) var isHiddenForSourceSelection = false
    private var sourcePresentation: PeekSourcePresentation!
    private var origin = PeekOrigin(rect: nil, in: .zero)
    private var prepared = false
    private var generation = 0
    private var promotingIntoSplit = false
    private var motionCompletion: (() -> Void)?
    private let snapshot = NSImageView()
    private var lastURL: String
    var contentCommandState: BrowserContentCommandState {
        .init(hasWebContent: !isHiddenForSourceSelection && session.phase != .dismissed,
              hasLiveBrowser: closeConfirmation == nil && browser?.isCreated == true && browser?.isClosed == false,
              url: browser?.visibleURL ?? lastURL, isLoading: browser?.isLoading ?? false,
              canGoBack: browser?.canGoBack ?? false, canGoForward: browser?.canGoForward ?? false,
              zoomFactor: BrowserZoom.factor(forCEFLevel: browser?.zoomLevel() ?? 0),
              canFindNext: false, canFindInPage: false,
              canPictureInPicture: browser?.isInPictureInPicture == true || commandMediaSession?.state.supports(10) == true)
    }
    private var commandMediaSession: BrowserMediaSession?
    private var linkAuthenticationLock: CrackLinkAuthenticationLock = .intrinsic
    private var lastCommittedURL: URL?
    private var lastVisibleURL: URL?
    private var pageBackgroundColor = ""
    private var title = ""
    private var favicon: NSImage?
    private static let emptySidebarFavicon = CrackIconResources.image(named: "EmptyFavicon", size: 16)
    var sidebarBadgeImage: NSImage? {
        guard let browser, browser.isCreated, !browser.isClosed else { return nil }
        return favicon ?? Self.emptySidebarFavicon
    }
    private var presentedFrame = NSRect.zero
    private var frameVelocity = NSRect.zero
    private var observers: [NSObjectProtocol] = []
    private var closeConfirmation: NSAlert?
    private var dismissalGate = PeekDismissalGate()
    /// The Peek page starts as possibly consuming Escape since it opened.
    private var escapeAcknowledgements = PeekEscapeAcknowledgements(
        heuristics: PeekEscapeHeuristics(status: .possiblyConsumed(Date())))
    private var mediaInputActive = false
    private var confirmationReset: DispatchWorkItem?

    init(owner: MainWindowController, parentID: UUID, url: String, popup: Bool, sourceRect: NSRect? = nil,
         engineProfileID: UUID? = nil) {
        self.owner = owner
        session = PeekSession(parentID: parentID, spaceID: owner.store.focusedSpaceID,
                              profileID: owner.store.profileID(for: parentID))
        self.engineProfileID = engineProfileID ?? session.profileID
        lastURL = url
        super.init()
        sourcePresentation = PeekSourcePresentation(owner: owner, sourceID: parentID)
        sourcePresentation.backgroundAction = { [weak self] in self?.dismissFromBackground() }
        panel.ignoresMouseEvents = true
        surface.transition.isHidden = true
        panel.contentView = surface
        snapshot.imageScaling = .scaleAxesIndependently
        snapshot.autoresizingMask = [.width, .height]
        snapshot.isHidden = true
        surface.page.addSubview(snapshot)
        surface.closeAction = { [weak self] in self?.requestDismiss() }
        surface.backgroundAction = { [weak self] in self?.dismissFromBackground() }
        surface.expandAction = { [weak self] in self?.promote() }
        surface.splitAction = { [weak self] in self?.promote(intoSplit: true) }
        surface.onLayout = { [weak self] in self?.layoutPage() }
        surface.configure(palette: owner.store.focusedSpace.theme.palette,
                          horizontal: owner.shell.splitOrientation == .horizontal,
                          paneCount: owner.store.visiblePaneTabIDs(in: session.spaceID).count)
        if let window = owner.window {
            panel.setFrame(Self.hostFrame(owner: owner, window: window), display: false)
            // CEF needs its native window family and final viewport early,
            // before the first document layout. The transparent Peek panel
            // cannot cover the hovered link or take input while preparing.
            window.addChildWindow(panel, ordered: .above)
            observeHost(owner, window: window)
        }
        surface.cardFrame = cardTarget
        surface.layoutSubtreeIfNeeded()
        let b = CrackBrowser(frame: surface.page.bounds, url: popup ? nil : url,
                           profileCachePath: AppPaths.chromiumCache(for: self.engineProfileID).path,
                           privateSessionID: owner.privateSessionID?.uuidString, delegate: self)
        browser = b
        commandMediaSession = BrowserMediaSession(browser: b)
        commandMediaSession?.onUpdate = { [weak self] _ in self?.owner?.contentCommandStateDidChange() }
        b.downloadDirectory = owner.store.profile(session.profileID)?.downloadDirectory
        surface.page.addSubview(b.containerView)
        b.containerView.autoresizingMask = [.width, .height]
        attachPage()
        prepareSource(rectOnScreen: sourceRect)
    }

    private func observeHost(_ owner: MainWindowController, window: NSWindow) {
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { self?.resize() }
            })
        }
        owner.shell.contentContainer.postsFrameChangedNotifications = true
        observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
            object: owner.shell.contentContainer, queue: .main) { [weak self] _ in
            DispatchQueue.main.async { self?.resize() }
        })
    }

    /// The source tab's content moved to another standard window: the Peek
    /// follows its source there, keeping its live page and history. The
    /// caller hides it first; the new owner restores it when it shows the
    /// source.
    func rehome(to newOwner: MainWindowController) {
        guard owner !== newOwner, isHiddenForSourceSelection else { return }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        sourcePresentation.restore()
        owner = newOwner
        sourcePresentation = PeekSourcePresentation(owner: newOwner, sourceID: session.parentID)
        sourcePresentation.backgroundAction = { [weak self] in self?.dismissFromBackground() }
        if let window = newOwner.window { observeHost(newOwner, window: window) }
    }

    private var sourceFrame: NSRect { surface.bounds }
    private var sourceTarget: NSRect { origin.rect(in: sourceFrame) ?? PeekOrigin.fallback(at: NSPoint(x: sourceFrame.midX, y: sourceFrame.midY)) }
    /// The presented card: Arc aligns the transition host to the backing
    /// pixels before removing its side overflow.
    private var cardTarget: NSRect {
        surface.backingAlignedRect(PeekSession.transition(in: sourceFrame), options: .alignAllEdgesNearest)
            .insetBy(dx: 146, dy: 0)
    }
    /// The shell's content container (the pane cards' area) in surface
    /// coordinates. It is smaller than the Peek host.
    private var contentFrame: NSRect {
        guard let owner, let window = owner.window else { return sourceFrame }
        let container = owner.shell.contentContainer
        let screen = window.convertToScreen(container.convert(container.bounds, to: nil))
        return surface.convert(panel.convertFromScreen(screen), from: nil)
    }

    /// Arc WebContentState+HoveredCapture.swift uses a:hover + its client rect,
    /// combines it with a content snapshot, then converts it to window space.
    /// The Peek panel stays transparent and ignores input until both the
    /// origin and initial layer geometry are ready.
    private func prepareSource(rectOnScreen: NSRect?) {
        guard let source = owner?.browsers.runtime(for: session.parentID)?.browser,
              let sourceView = source.hostWindow?.contentView ?? (source.paneHosted ? source.containerView : nil),
              let viewport = sourceViewport(of: sourceView) else { finishPreparing(); return }
        let sourceURL = source.currentURL
        if let rectOnScreen {
            let normalized = NSRect(x: (rectOnScreen.minX - viewport.minX) / viewport.width,
                                    y: (viewport.maxY - rectOnScreen.maxY) / viewport.height,
                                    width: rectOnScreen.width / viewport.width,
                                    height: rectOnScreen.height / viewport.height)
            captureSource(source, view: sourceView, viewport: viewport, url: sourceURL, normalized: normalized)
            return
        }
        source.evaluateJavaScript("""
        (() => {
            const el = document.querySelector('a:hover');
            if (!el) return null;
            const rect = el.getBoundingClientRect();
            return {x:rect.left,y:rect.top,width:rect.width,height:rect.height,
                    viewportWidth:innerWidth,viewportHeight:innerHeight};
        })();
        """) { [weak self, weak source, weak sourceView] value, _ in
            MainActor.assumeIsolated {
                guard let self, self.session.phase == .presenting else { return }
                guard let source, let sourceView, let v = value as? [String: NSNumber],
                      let x = v["x"]?.doubleValue, let y = v["y"]?.doubleValue,
                      let w = v["width"]?.doubleValue, let h = v["height"]?.doubleValue,
                      let vw = v["viewportWidth"]?.doubleValue, let vh = v["viewportHeight"]?.doubleValue,
                      [x, y, w, h, vw, vh].allSatisfy(\.isFinite), w > 0, h > 0, vw > 0, vh > 0 else {
                    self.finishPreparing()
                    return
                }
                self.captureSource(source, view: sourceView, viewport: viewport, url: sourceURL,
                                   normalized: NSRect(x: x / vw, y: y / vh, width: w / vw, height: h / vh))
            }
        }
    }

    private func sourceViewport(of view: NSView) -> NSRect? {
        guard let window = view.window, !view.bounds.isEmpty else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    private func captureSource(_ browser: CrackBrowser, view: NSView, viewport: NSRect, url: String, normalized: NSRect) {
        guard !normalized.isEmpty,
              [normalized.minX, normalized.minY, normalized.width, normalized.height].allSatisfy(\.isFinite),
              browser.currentURL == url, sourceViewport(of: view)?.size == viewport.size else {
            finishPreparing()
            return
        }
        let finishCapture = { [weak self, weak browser, weak view] (pixels: CGImage?) in
            guard let self, self.session.phase == .presenting else { return }
            guard let browser, let view, let pixels, let current = self.sourceViewport(of: view),
                  self.owner?.browsers.runtime(for: self.session.parentID)?.browser === browser,
                  browser.currentURL == url, current.size == viewport.size else {
                self.finishPreparing()
                return
            }
            let crop = CGRect(x: normalized.minX * CGFloat(pixels.width), y: normalized.minY * CGFloat(pixels.height),
                              width: normalized.width * CGFloat(pixels.width), height: normalized.height * CGFloat(pixels.height))
            guard let cropped = pixels.cropping(to: crop) else { self.finishPreparing(); return }
            let screen = NSRect(x: current.minX + normalized.minX * current.width,
                                y: current.maxY - normalized.maxY * current.height,
                                width: normalized.width * current.width, height: normalized.height * current.height)
            self.finishPreparing(source: self.panel.convertFromScreen(screen),
                                 sourceImage: NSImage(cgImage: cropped, size: screen.size))
        }
        if let window = view.window, let primary = NSScreen.screens.first {
            // The source view is a pane inside the shell. Capture only its
            // viewport before applying page-normalized hovered-link coordinates.
            let rect = CGRect(x: viewport.minX, y: primary.frame.maxY - viewport.maxY,
                              width: viewport.width, height: viewport.height)
            if let pixels = CGWindowListCreateImage(rect, .optionIncludingWindow, CGWindowID(window.windowNumber),
                                                   [.boundsIgnoreFraming, .bestResolution]) {
                finishCapture(pixels)
                return
            }
        }
        PeekViewportSnapshot.capture(browser, completion: finishCapture)
    }

    private func finishPreparing(source: NSRect? = nil, sourceImage: NSImage? = nil) {
        guard !prepared, session.phase == .presenting else { return }
        prepared = true
        let fallback = PeekOrigin.fallback(at: panel.convertPoint(fromScreen: NSEvent.mouseLocation))
        origin = PeekOrigin(rect: source ?? fallback, in: sourceFrame)
        surface.sourceSnapshot.image = sourceImage
        moving = true
        surface.geometry = .collapsed(source: sourceTarget, card: cardTarget)
        surface.layoutSubtreeIfNeeded()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        surface.card.layer?.cornerRadius = 0
        CATransaction.commit()
        presentedFrame = sourceTarget
        panel.ignoresMouseEvents = false
        if !isHiddenForSourceSelection, let window = owner?.window {
            if panel.parent !== window { window.addChildWindow(panel, ordered: .above) }
            panel.makeKeyAndOrderFront(nil)
        }
        animate(to: cardTarget, spring: .peekPresent, backdrop: 1,
                fromInitialLayout: true) { [weak self] in
            guard let self else { return }
            self.session.presented(); self.snapshot.isHidden = true
            self.attachPage(); self.focus()
        }
    }

    /// Arc pins the Peek host to all four edges of the window contents
    /// container, which reaches past the pane cards' insets to the window's
    /// top, bottom and trailing edges. The Library slides it past the window's
    /// edge; a Peek opened from the Library's Boosts page stays inside the window.
    private static func hostFrame(owner: MainWindowController, window: NSWindow) -> NSRect {
        let shell: ShellView = owner.shell
        let frame = window.convertToScreen(shell.convert(shell.contentsContainerFrame, to: nil))
        let visible = frame.intersection(window.frame)
        return visible.isEmpty ? frame : visible
    }

    private func resize() {
        guard !isHiddenForSourceSelection, let owner, let window = owner.window else { return }
        let frame = Self.hostFrame(owner: owner, window: window)
        let previousSize = surface.bounds.size
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        guard prepared else { return }
        guard previousSize != frame.size else { layoutPage(); return }
        if session.phase == .dismissing {
            animate(to: sourceTarget, spring: .peekDismiss, backdrop: 0)
        } else if session.phase != .dismissed {
            capturePage()
            let target = session.phase == .promoting ? promotionFrame : cardTarget
            if session.phase == .promoting {
                animate(to: target, spring: .peekPresent, backdrop: 0)
            } else {
                animate(to: target, spring: .peekPresent, backdrop: 1) { [weak self] in
                    guard let self else { return }
                    if self.session.phase == .presenting { self.session.presented() }
                    self.snapshot.isHidden = true; self.attachPage()
                }
            }
        }
    }
    private func attachPage() {
        guard let b = browser else { return }
        // Pane hosting: the page is a view of the Peek panel and follows its visibility.
        if b.paneHosted { b.containerView.isHidden = isHiddenForSourceSelection }
        guard !isHiddenForSourceSelection else {
            b.hostWindow?.orderOut(nil)
            return
        }
        if let w = b.hostWindow {
            if w.parent !== panel {
                w.parent?.removeChildWindow(w)
                w.styleMask.remove([.titled, .resizable]); w.styleMask.insert(.fullSizeContentView)
                ChromiumWindowCorners.setSquare(true, for: w)
                w.isMovable = false; w.hasShadow = false; w.isOpaque = false; w.backgroundColor = .clear
                w.contentView?.isHidden = false
                w.contentView?.wantsLayer = true
                w.contentView?.layer?.cornerRadius = 8
                w.contentView?.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner,
                                                       .layerMaxXMinYCorner, .layerMaxXMaxYCorner]
                w.contentView?.layer?.masksToBounds = true
                panel.addChildWindow(w, ordered: .above)
            }
            layoutPage()
            if prepared && panel.parent != nil && !moving && snapshot.isHidden { w.orderFront(nil) }
            else { w.orderOut(nil) }
        }
        owner?.reconcilePageCapture()
        SitePermissionPresenter.shared.refreshSoon()
    }
    private func layoutPage() {
        guard !isHiddenForSourceSelection else { return }
        snapshot.frame = surface.page.bounds
        guard !moving, snapshot.isHidden, let b = browser else { return }
        b.containerView.frame = surface.page.bounds
        if let w = b.hostWindow, w.parent === panel {
            let rect = panel.convertToScreen(surface.page.convert(surface.page.bounds, to: nil))
            if w.frame != rect { w.setFrame(rect, display: true) }
            w.contentView?.frame = NSRect(origin: .zero, size: rect.size)
        }
    }
    func raise() {
        guard !isHiddenForSourceSelection, let owner, let window = owner.window, panel.parent === window else { return }
        window.removeChildWindow(panel); window.addChildWindow(panel, ordered: .above)
    }

    func ownsNativeInputWindow(_ window: NSWindow) -> Bool {
        !isHiddenForSourceSelection && (window === panel || window === browser?.hostWindow)
    }

    private func focus() {
        guard !isHiddenForSourceSelection, NSApp.isActive,
              session.phase == .presenting || session.phase == .presented || session.phase == .awaitingConfirmation else { return }
        if let browser, let window = browser.hostWindow, window.isVisible {
            window.makeKey(); browser.setFocused(true)
        } else {
            panel.makeKey()
            // Pane hosting: the page is the panel's first responder.
            if let browser, browser.paneHosted { browser.setFocused(true) }
        }
    }

    /// Selection changes remove the displayed ModalV2 host, while the native
    /// source map retains its WebContent. CEF keeps the hidden owner/controller
    /// so its live browser/history can be reattached without reloading.
    func hideForSourceSelection() {
        guard !isHiddenForSourceSelection, session.phase != .dismissed else { return }
        isHiddenForSourceSelection = true
        if let browser {
            browser.cancelHTTPAuthenticationRequests()
            NativeHTTPAuthenticationDialogs.shared.reset(for: browser)
        }
        linkStatus.hideImmediately()
        confirmationReset?.cancel(); confirmationReset = nil
        dismissalGate.reset()
        if session.phase == .awaitingConfirmation { session.phase = .presented }
        updateControls()
        browser?.setFocused(false)
        browser?.hostWindow?.orderOut(nil)
        sourcePresentation.restore()
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func restoreForSourceSelection(spaceID: UUID) {
        guard isHiddenForSourceSelection, session.phase != .dismissed,
              let owner, let window = owner.window, let browser, !browser.isClosed else { return }
        session.spaceID = spaceID
        isHiddenForSourceSelection = false
        resize()
        guard prepared else { return }
        surface.configure(palette: owner.store.focusedSpace.theme.palette,
            horizontal: owner.shell.splitOrientation == .horizontal,
            paneCount: owner.store.visiblePaneTabIDs(in: spaceID).count)
        if prepared, !moving {
            surface.geometry = .expanded(to: cardTarget)
            surface.layoutSubtreeIfNeeded()
        }
        sourcePresentation.setDownscaled(true, animated: session.phase == .presenting)
        if panel.parent !== window { window.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
        attachPage()
        focus()
    }

    private func dismissFromBackground() {
        guard panel.attachedSheet == nil, owner?.window?.attachedSheet == nil else { return }
        requestDismiss(reason: .background)
        // A media confirmation leaves the modal present. With CEF's separate
        // native window, retain its keyboard owner instead of the source page.
        focus()
    }

    func interceptSourceMouseDown(_ event: NSEvent) -> Bool {
        guard sourcePresentation.containsSourceEvent(event) else { return false }
        // The local monitor precedes AppKit's sheet dispatch. Consume the
        // covered-page press without bypassing an active permission/dialog sheet.
        guard panel.attachedSheet == nil, owner?.window?.attachedSheet == nil else { return true }
        if event.type == .leftMouseDown { dismissFromBackground() }
        else { focus() }
        return true
    }

    private var canRestoreSourceFocus: Bool {
        guard let root = owner?.window, let key = NSApp.keyWindow else { return false }
        if key === root || key === owner?.browsers.runtime(for: session.parentID)?.hostWindow { return true }
        var candidate = NSApp.keyWindow
        while let window = candidate {
            if window === panel { return true }
            candidate = window.parent
        }
        return false
    }
    private func animate(to target: NSRect, spring: ContentSpring, backdrop: CGFloat,
                         fromInitialLayout: Bool = false, completion: (() -> Void)? = nil) {
        generation += 1
        if let completion { motionCompletion = completion }
        let token = generation
        let animatedViews = [surface.transition, surface.cardShadow, surface.border, surface.card,
                             surface.page, surface.sourceSnapshot, surface.controls]
        func startingLayer(_ layer: CALayer) -> CALayer {
            fromInitialLayout ? layer : (layer.presentation() ?? layer)
        }
        let previous = animatedViews.map { view -> (CGPoint, CGRect, CATransform3D) in
            let layer = startingLayer(view.layer!)
            return (layer.position, layer.bounds, layer.transform)
        }
        let oldRadius = startingLayer(surface.card.layer!).cornerRadius
        let oldOpacity = startingLayer(surface.transition.layer!).opacity
        let oldControlAlpha = startingLayer(surface.controls.layer!).opacity
        let oldBorderAlpha = startingLayer(surface.border.layer!).opacity
        let oldShadow = startingLayer(surface.cardShadow.layer!)
        let oldShadowAlpha = oldShadow.shadowOpacity
        let oldShadowPath = oldShadow.shadowPath
        moving = true
        browser?.hostWindow?.orderOut(nil)
        if !isHiddenForSourceSelection { sourcePresentation.setDownscaled(backdrop > 0, animated: true) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for view in animatedViews { view.layer?.removeAllAnimations() }
        if fromInitialLayout { surface.transition.isHidden = false }
        surface.geometry = session.phase == .dismissing
            ? .collapsed(source: target, card: cardTarget) : .expanded(to: target)
        surface.layoutSubtreeIfNeeded()
        surface.card.layer?.cornerRadius = session.phase == .dismissing ? 0 : 8
        surface.transition.layer?.opacity = session.phase == .dismissing && surface.sourceSnapshot.image == nil ? 0 : 1
        surface.cardShadow.layer?.shadowOpacity = session.phase == .dismissing ? 0 : 0.3
        surface.border.layer?.opacity = session.phase == .dismissing ? 0 : 1
        presentedFrame = target
        let finish: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.generation == token else { return }
            self.moving = false
            for view in [self.surface.transition, self.surface.cardShadow, self.surface.border, self.surface.card, self.surface.page,
                         self.surface.sourceSnapshot, self.surface.controls] { view.layer?.removeAllAnimations() }
            self.surface.layoutSubtreeIfNeeded()
            let done = self.motionCompletion; self.motionCompletion = nil; done?()
            if self.session.phase == .presented || self.session.phase == .awaitingConfirmation || self.session.phase == .awaitingDismissal {
                self.snapshot.isHidden = true; self.attachPage()
            }
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            surface.controls.alphaValue = backdrop
            surface.sourceSnapshot.alphaValue = backdrop > 0 ? 0 : 1
            CATransaction.commit(); finish(); return
        }
        // Bounds animate the viewport's clipping height; content never gets
        // squeezed to the link aspect ratio. Both transform axes share scale.
        for (view, prior) in zip(animatedViews, previous) {
            let layer = view.layer!
            for (path, from, to) in [("position.x", prior.0.x, layer.position.x),
                                     ("position.y", prior.0.y, layer.position.y),
                                     ("bounds.size.width", prior.1.width, layer.bounds.width),
                                     ("bounds.size.height", prior.1.height, layer.bounds.height)] {
                layer.add(spring.animation(keyPath: path, from: from, to: to), forKey: "peek." + path)
            }
        }
        let transitionLayer = surface.transition.layer!
        transitionLayer.add(spring.animation(keyPath: "transform.scale", from: previous[0].2.m11,
                                             to: surface.geometry!.scale), forKey: "peek.scale")
        surface.card.layer?.add(spring.animation(keyPath: "cornerRadius", from: oldRadius,
                                                 to: surface.card.layer!.cornerRadius), forKey: "peek.radius")
        let shadowLayer = surface.cardShadow.layer!
        shadowLayer.add(spring.animation(keyPath: "shadowOpacity", from: Double(oldShadowAlpha),
                                         to: Double(shadowLayer.shadowOpacity)), forKey: "peek.shadow-opacity")
        let shadowPath = spring.animation(keyPath: "shadowPath", from: 0, to: 1)
        shadowPath.fromValue = oldShadowPath
        shadowPath.toValue = shadowLayer.shadowPath
        shadowLayer.add(shadowPath, forKey: "peek.shadow-path")
        surface.border.layer?.add(spring.animation(keyPath: "opacity", from: Double(oldBorderAlpha),
                                                   to: Double(surface.border.layer!.opacity)), forKey: "peek.border-opacity")
        transitionLayer.add(spring.animation(keyPath: "opacity", from: Double(oldOpacity),
                                             to: Double(transitionLayer.opacity)), forKey: "peek.opacity")
        let controlLayer = surface.controls.layer!
        controlLayer.opacity = Float(backdrop)
        controlLayer.add(spring.animation(keyPath: "opacity", from: Double(oldControlAlpha), to: Double(backdrop)), forKey: "peek.controls")
        let presenting = session.phase == .presenting
        let sourceLayer = surface.sourceSnapshot.layer!
        if presenting || session.phase == .dismissing {
            let imageSpring = ContentSpring(response: spring.response * (presenting ? 0.5 : 0.65), dampingRatio: 0.95)
            let sourceFade = imageSpring.animation(keyPath: "opacity", from: presenting ? 1 : 0, to: presenting ? 0 : 1)
            if !presenting { sourceFade.beginTime = CACurrentMediaTime() + 0.35 * spring.response }
            sourceFade.fillMode = .both
            sourceLayer.opacity = presenting ? 0 : 1
            sourceLayer.add(sourceFade, forKey: "peek.source-image")
        } else {
            sourceLayer.opacity = 0
        }
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + spring.settlingTime, execute: finish)
    }

    func requestDismiss(reason: PeekDismissalGate.Reason = .closeButton) {
        guard session.phase == .presenting || session.phase == .presented || session.phase == .awaitingConfirmation else { return }
        linkStatus.hideImmediately()
        switch dismissalGate.evaluate(reason, mediaInputActive: mediaInputActive) {
        case .confirm:
            session.phase = .awaitingConfirmation
            updateControls()
            scheduleConfirmationReset()
            return
        case .keepConfirmation:
            surface.dismissButtonScale = 1.2; surface.refreshControls()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.surface.dismissButtonScale = 1
                self?.surface.refreshControls()
            }
            scheduleConfirmationReset()
            return
        case .allow: break
        }
        confirmationReset?.cancel(); confirmationReset = nil
        guard session.requestDismissal() else { return }
        updateControls()
        // Chromium owns beforeunload confirmation. Keep the card visible until
        // it actually closes; a cancelled confirmation leaves it usable.
        capturePage(hideLivePage: false)
        browser?.requestClose()
    }
    func dismissImmediately() {
        linkStatus.hideImmediately()
        generation += 1; moving = false
        session.phase = .dismissed; motionCompletion = nil
        let b = browser
        if let b {
            b.cancelHTTPAuthenticationRequests()
            NativeHTTPAuthenticationDialogs.shared.reset(for: b)
        }
        browser = nil; b?.close()
        tearDown()
    }
    private func tearDown() {
        commandMediaSession?.stop()
        commandMediaSession = nil
        if let browser, browser.delegate === self {
            browser.cancelHTTPAuthenticationRequests()
            NativeHTTPAuthenticationDialogs.shared.reset(for: browser)
        }
        linkStatus.hideImmediately()
        confirmationReset?.cancel(); confirmationReset = nil
        if let sheet = closeConfirmation?.window { panel.endSheet(sheet, returnCode: .cancel) }
        closeConfirmation = nil
        sourcePresentation.restore()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }; observers.removeAll()
        if promotingIntoSplit { owner?.shell.setDropPreview(nil) }
        panel.parent?.removeChildWindow(panel); panel.orderOut(nil)
        owner?.peekDidFinish(self)
    }
    private var splitInsertionIndex: Int {
        guard let owner else { return 1 }
        return PeekPromotion.splitInsertionIndex(visiblePanes: owner.store.visiblePaneTabIDs(in: session.spaceID),
                                                 parentID: session.parentID)
    }
    /// Destinations are laid out in the pane cards' area, inside the host.
    private var promotionFrame: NSRect {
        let content = contentFrame
        guard promotingIntoSplit, let owner else { return content }
        return PeekPromotion.splitFrame(content: content, visiblePanes: owner.store.visiblePaneTabIDs(in: session.spaceID),
                                        placeholderID: session.id, insertionIndex: splitInsertionIndex,
                                        orientation: owner.shell.splitOrientation)
    }
    /// Snapshot is only a presentation surface; the live browser remains owned
    /// by this controller until the transition commits.
    private func capturePage(hideLivePage: Bool = true) {
        if let b = browser, b.paneHosted {
            // Pane hosting: the page is composited into the Peek panel, so the
            // snapshot is the panel's pixels over the page rect.
            let rect = panel.convertToScreen(surface.page.convert(surface.page.bounds, to: nil))
            guard panel.isVisible, !rect.isEmpty, let primary = NSScreen.screens.first else { return }
            let cgRect = CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
            guard let image = CGWindowListCreateImage(cgRect, .optionIncludingWindow, CGWindowID(panel.windowNumber),
                                                      [.bestResolution, .boundsIgnoreFraming]) else { return }
            snapshot.image = NSImage(cgImage: image, size: rect.size)
            snapshot.frame = surface.page.bounds
            surface.page.addSubview(snapshot, positioned: .above, relativeTo: nil)
            // The snapshot view sits above the live page view, which therefore
            // does not need hiding the way a child window did.
            snapshot.isHidden = !hideLivePage
            return
        }
        guard let w = browser?.hostWindow,
              let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(w.windowNumber), [.bestResolution]) else { return }
        snapshot.image = NSImage(cgImage: image, size: w.frame.size)
        snapshot.frame = surface.page.bounds
        surface.page.addSubview(snapshot, positioned: .above, relativeTo: nil)
        snapshot.isHidden = !hideLivePage
        if hideLivePage { w.orderOut(nil) }
    }
    private enum PromotionDestination {
        case tab, split, fullscreen
    }

    func promote(intoSplit: Bool = false) {
        promote(to: intoSplit ? .split : .tab)
    }

    private func promote(to destination: PromotionDestination) {
        linkStatus.hideImmediately()
        guard let owner, let b = browser, !b.isClosed,
              destination != .tab || (owner.peek === self && !isHiddenForSourceSelection),
              owner.store.item(session.parentID)?.isTab == true,
              owner.store.profileID(for: session.parentID) == session.profileID,
              session.promote() else { return }
        if destination == .tab {
            // Arc moves the live contents into the selected tab in the same
            // state change that removes ModalV2. The new container pops; the
            // old Peek card never animates to the size of the tab.
            generation += 1
            moving = false
            motionCompletion = nil
            commitPromotion(b, owner: owner, destination: destination)
            return
        }
        let intoSplit = destination == .split
        promotingIntoSplit = intoSplit
        capturePage()
        if intoSplit {
            owner.shell.setDropPreview(ContentDropProposal(target: .insert(index: splitInsertionIndex), orientation: owner.shell.splitOrientation))
        }
        animate(to: promotionFrame, spring: .peekDismiss, backdrop: 0) { [weak self, weak owner] in
            guard let self, let owner else { return }
            self.commitPromotion(b, owner: owner, destination: destination)
        }
    }

    private func commitPromotion(_ b: CrackBrowser, owner: MainWindowController, destination: PromotionDestination) {
        guard session.phase == .promoting, !b.isClosed,
              owner.store.focusedSpaceID == session.spaceID,
              owner.store.item(session.parentID)?.isTab == true,
              owner.store.profileID(for: session.parentID) == session.profileID else { dismissImmediately(); return }
        let intoSplit = destination == .split
        if intoSplit { owner.shell.commitDropPreview() }
        let commitModel = { () -> SidebarItem in
            let tab = owner.store.createTab(url: b.currentURL.isEmpty ? self.lastURL : b.currentURL,
                                           title: b.currentTitle, in: self.session.spaceID, select: false)
            owner.browsers.deferredRuntimeIDs.insert(tab.id)
            if intoSplit {
                if let split = owner.store.splitContaining(self.session.parentID) {
                    owner.store.addToSplit(split.id, tabID: tab.id, at: self.splitInsertionIndex)
                    owner.store.setSplitWidthFactors(split.id, [:])
                } else { _ = owner.store.createSplit(with: [self.session.parentID, tab.id], at: self.session.parentID) }
                owner.store.selectTab(tab.id)
            }
            return tab
        }
        let tab = intoSplit ? owner.store.withSplitCreationUndo { commitModel() } : commitModel()
        browser = nil
        commandMediaSession?.stop()
        commandMediaSession = nil
        owner.browsers.deferredRuntimeIDs.remove(tab.id)
        // CEF transport: keep the exact browser and its live document when
        // reparenting the native content window to the destination tab.
        let runtime = owner.browsers.adoptExistingNativeFrame(b, for: tab.id,
            logicalSourceProfileID: session.profileID, engineProfileID: engineProfileID)
        if let runtime, runtime.browser === b {
            runtime.linkAuthenticationLock = linkAuthenticationLock
            runtime.lastCommittedURL = lastCommittedURL
            runtime.lastVisibleURL = lastVisibleURL
            if destination == .tab { runtime.backgroundColor = pageBackgroundColor }
        }
        if let favicon, let key = FaviconCache.key(for: b.currentURL) { owner.app.favicons.store(favicon, forKey: key) }
        session.phase = .dismissed
        tearDown()
        owner.store.selectTab(tab.id)
        owner.refresh()
        owner.browserManagerPageWindowsChanged(focus: true)
        // Arc expands the Peek in the same step that prepares the window for
        // the page's fullscreen; Crack prepares once the page is a tab.
        if destination == .fullscreen, runtime?.browser === b, b.isPageFullscreen {
            owner.pageFullscreenChanged(true, tabID: tab.id, isPeek: true)
        }
        if destination == .tab, runtime?.browser === b,
           let page = b.hostWindow?.contentView ?? (b.paneHosted ? b.containerView : nil),
           let window = owner.window, page.window?.parent === window || page.window === window {
            // The pane's backing fills the small area beyond the CEF window
            // during the pop. Carry the live page's reported canvas color.
            if !pageBackgroundColor.isEmpty { owner.browserManagerDidUpdate(tab.id) }
            PeekTabPop.play(in: owner.shell.contentContainer, page: page,
                           uncoloredUnderlay: pageBackgroundColor.isEmpty ? owner.shell.card(for: tab.id)?.webArea : nil)
        }
    }
    #if CRACK_SIDEBAR_LAB
    private(set) var testingKeyboardEvents: [String] = []
    func browser(_ browser: CrackBrowser, didObserveEscapeStage stage: Int, focusedEditableField editable: Bool) {
        testingKeyboardEvents.append("\(stage == 0 ? "pre" : "unhandled")(editable=\(editable))")
    }
    var testingPanelFrame: NSRect { panel.frame }
    var testingSourceTarget: NSRect { sourceTarget }
    var testingCardFrame: NSRect { surface.presentationCardFrame }
    var testingSourceRestored: Bool { sourcePresentation.restored }
    var testingSourceInputBlocked: Bool { sourcePresentation.blocksInput }
    var testingSourceBackgroundViews: [NSView] { sourcePresentation.backgroundViews }
    var testingControlFrames: [NSRect] { surface.controlFrames }
    #endif

    /// The history classifier obtains a direct sidebar association only.
    /// A modal Frame has its own URL lock and no saved pinned URL/referrer.
    func isHistorySource(_ candidate: CrackBrowser) -> Bool {
        guard let owner, browser === candidate, !candidate.isClosed,
              session.phase != .dismissed, session.phase != .dismissing, session.phase != .promoting,
              owner.store.item(session.parentID)?.isTab == true,
              owner.store.profileID(for: session.parentID) == session.profileID else { return false }
        return true
    }

    func historyNavigationInput(_ candidate: CrackBrowser, targetURL: URL) -> CrackLinkNavigationPolicy.Input? {
        guard let owner, isHistorySource(candidate) else { return nil }
        return CrackLinkNavigationPolicy.Input(phase: .navigationAction, disposition: .currentTab,
            targetURL: targetURL, sourceContext: .unassociated,
            currentURL: candidate.visibleURL.flatMap(URL.init(string:)),
            savedPinnedURL: nil, sourceIsInSplitView: false,
            authenticationFlowIsUnlocked: linkAuthenticationLock.isUnlocked,
            hasActivePeek: true, targetIsNativeURL: targetURL.scheme?.lowercased() == "crack",
            preferences: .init(modalEnabled: owner.store.settings.modalEnabled,
                disableShiftClickToOpenLinksInModal: owner.store.settings.disableShiftClickToOpenLinksInModal,
                optionCommandClickLittleArcEntryPointEnabled: owner.store.settings.optionCommandClickLittleArcEntryPointEnabled))
    }

    func handle(action: String) -> Bool {
        if closeConfirmation != nil { return PeekCommand.consumedDuringCloseConfirmation.contains(action) }
        guard let command = PeekCommand(action: action) else { return false }
        switch command {
        case .promote: promote()
        case .close: requestDismiss()
        case .exit: requestDismiss(reason: .exit)
        case .reload: browser?.reload()
        case .hardReload: browser?.reloadIgnoringCache()
        case .stop: browser?.stopLoading()
        case .goBack: owner?.navigateBack()
        case .goForward: owner?.navigateForward()
        case .copyURL: NSPasteboard.general.clearContents(); NSPasteboard.general.setString(lastURL, forType: .string)
        case .promoteIntoSplit: promote(intoSplit: true)
        }
        return true
    }
    /// Whether Exit can close this Peek now.
    var canDismissForExit: Bool {
        closeConfirmation == nil
            && (session.phase == .presenting || session.phase == .presented || session.phase == .awaitingConfirmation)
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard closeConfirmation == nil else { return false }
        // Native panel cancellation and Chromium's pre/ACK/unhandled paths are
        // distinct. All web shortcuts pass through the app's priority policy.
        guard !CrackCEFRuntime.isWebContentKeyboardEvent(event) else { return false }
        if event.keyCode == 53 {
            // A Chromium event must first reach its renderer. Its unhandled
            // callback carries the native editable-focus flag below. Native
            // panel/sidebar cancellation follows BrowserWindow's exit path.
            requestDismiss(reason: .exit); return true
        }
        if let owner, let action = owner.app.bindings.action(for: event),
           owner.app.isCommandEnabled(action.id, in: owner), handle(action: action.id) { return true }
        return false
    }

    func applicationUndoManager(for browser: CrackBrowser) -> UndoManager? {
        browser === self.browser ? owner?.store.undoManager : nil
    }

    func browser(_ browser: CrackBrowser, didChangeTitle title: String) { self.title = title }
    func browser(_ browser: CrackBrowser, didChangeURL url: String) {
        guard self.browser === browser else { return }
        lastCommittedURL = URL(string: url)
        lastURL = url
        owner?.contentCommandStateDidChange()
    }
    func browser(_ browser: CrackBrowser, didChangeVisibleURL url: String?) {
        guard self.browser === browser else { return }
        let target = url.flatMap(URL.init(string:))
        // Peek has its own visible URL; its parent is only sidebar context.
        linkAuthenticationLock.update(currentURL: lastVisibleURL, targetURL: target,
            savedPinnedURL: nil, sourceContext: .unassociated)
        LinkNavigationDiagnostics.recordVisibleURL(sourceID: session.parentID, sourceKind: "peek",
            previous: lastVisibleURL, visible: target, committed: browser.currentURL,
            authenticationUnlocked: linkAuthenticationLock.isUnlocked)
        lastVisibleURL = target
        owner?.contentCommandStateDidChange()
    }
    func browser(_ browser: CrackBrowser, didChangeLoading loading: Bool, canGoBack: Bool, canGoForward: Bool) {
        if self.browser === browser {
            owner?.peekBadgeImageDidChange(self)
            owner?.contentCommandStateDidChange()
        }
    }
    func browser(_ browser: CrackBrowser, didChangeCameraAccess camera: Bool, microphoneAccess microphone: Bool) {
        mediaInputActive = camera || microphone
        updateControls()
    }
    private func updateControls() {
        surface.mediaInputActive = dismissalGate.confirmation == .media
        surface.confirmingClose = dismissalGate.confirmation != nil
        surface.refreshControls()
    }
    private func scheduleConfirmationReset() {
        confirmationReset?.cancel()
        // ModalV2Controller.resetDismissConfirmationIfNeeded: 1s for Escape,
        // 10s for camera/microphone. The delayed action only resets awaiting.
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.session.phase == .awaitingConfirmation else { return }
            self.dismissalGate.reset(); self.session.phase = .presented
            self.updateControls(); self.confirmationReset = nil
        }
        confirmationReset = item
        DispatchQueue.main.asyncAfter(deadline: .now() + (dismissalGate.confirmation == .media ? 10 : 1), execute: item)
    }
    func browser(_ browser: CrackBrowser, didChangeProgress progress: Double) {}
    func browser(_ browser: CrackBrowser, didFinishLoadingURL url: String, title: String, statusCode: Int) { lastURL = url; self.title = title }
    func browser(_ browser: CrackBrowser, didLoadFavicon image: NSImage, forURL iconURL: String) {
        guard self.browser === browser, session.phase != .dismissed else { return }
        favicon = image
        owner?.peekBadgeImageDidChange(self)
    }
    func browser(_ browser: CrackBrowser, didChangeStatusMessage message: String) {
        guard self.browser === browser, let owner, owner.store.settings.showStatusBar,
              session.phase == .presented else { linkStatus.hideImmediately(); return }
        linkStatus.update(status: message, sourceView: surface.page,
                          parentWindow: browser.hostWindow ?? panel, treatment: .peek,
                          policy: owner.store.settings.linkHoverPolicy,
                          overlayColor: owner.store.focusedSpace.theme.linkStatusBackground)
    }
    func browser(_ browser: CrackBrowser, didReportThemeColor hex: String) {}
    func browser(_ browser: CrackBrowser, didReportBackgroundColor hex: String) {
        guard self.browser === browser else { return }
        pageBackgroundColor = hex
    }
    func browser(_ browser: CrackBrowser, didChangeFullscreen fullscreen: Bool) {
        if fullscreen { promote(to: .fullscreen) }
    }
    func browser(_ browser: CrackBrowser, handleLinkNavigation navigation: CrackLinkNavigation) -> Bool {
        recordLinkAdmission(navigation)
        if IncognitoLinkOpening.handle(navigation) { return true }
        if navigation.url.hasPrefix("crack://") {
            if let url = URL(string: navigation.url) { owner?.app.handleInternalURL(url) }
            return true
        }
        if !navigation.newContent && (!navigation.mainFrame || navigation.ownerInitiated || navigation.redirect) { return false }
        return openLinkNavigation(browser, navigation: navigation, popup: false).handled
    }

    func browser(_ browser: CrackBrowser, popupHostForLinkNavigation navigation: CrackLinkNavigation) -> CrackBrowser? {
        recordLinkAdmission(navigation)
        if IncognitoLinkOpening.handle(navigation) { return nil }
        return openLinkNavigation(browser, navigation: navigation, popup: true).host
    }

    private func recordLinkAdmission(_ navigation: CrackLinkNavigation) {
        LinkNavigationDiagnostics.recordAdmission(navigation, sourceKind: "peek", sourceID: nil,
            modalSourceID: session.parentID, logicalProfileID: session.profileID, engineProfileID: engineProfileID)
    }

    private func openLinkNavigation(_ browser: CrackBrowser, navigation: CrackLinkNavigation,
                                    popup: Bool) -> (handled: Bool, host: CrackBrowser?) {
        guard let owner, self.browser === browser, owner.peek === self, !browser.isClosed,
              session.phase != .dismissed, session.phase != .dismissing, session.phase != .promoting,
              owner.store.item(session.parentID)?.isTab == true,
              owner.store.profileID(for: session.parentID) == session.profileID else { return (true, nil) }
        guard let scheme = URL(string: navigation.url)?.scheme?.lowercased(),
              ["http", "https", "file"].contains(scheme),
              let input = LinkNavigationAdapter.input(navigation,
                sourceContext: .unassociated,
                currentURL: browser.visibleURL,
                savedURL: nil, sourceInSplit: false, authenticationUnlocked: linkAuthenticationLock.isUnlocked,
                hasActivePeek: true, settings: owner.store.settings) else { return (false, nil) }
        let plan = LinkInternalRoutingPolicy.resolve(input, settings: owner.store.settings,
            currentSpaceID: owner.store.focusedSpaceID, orderedSpaces: owner.store.orderedSpaces,
            applicationSpaceIDs: owner.store.linkRoutingApplicationSpaceIDs)
        let outcome = plan.outcome
        LinkNavigationDiagnostics.record(navigation, sourceID: session.parentID, input: input, outcome: outcome)
        if plan.hasExplicitOwnerRoute {
            return (true, owner.browserManagerOpenRoutedLink(url: navigation.url, parentID: session.parentID,
                sourceProfileID: engineProfileID, plan: plan, popup: popup))
        }
        switch outcome {
        case .open(.currentTab):
            guard navigation.newContent else { return (false, nil) }
            // A request with a body loads as that request in this page.
            if popup && navigation.carriesRequestBody { return (true, browser) }
            browser.loadURL(navigation.url)
            return (true, nil)
        case .open(.newForegroundTab), .open(.newBackgroundTab):
            let background = outcome == .open(.newBackgroundTab)
            if popup { return (true, self.browser(browser, popupHostForURL: navigation.url, inBackground: background)) }
            self.browser(browser, requestsNewTabWithURL: navigation.url, inBackground: background)
            return (true, nil)
        case .open(.newWindow):
            return (true, owner.app.openLinkWindow(url: navigation.url, popup: false, incognito: owner.isIncognito))
        case .open(.splitView):
            return owner.openModifiedLink(url: navigation.url, sourceID: session.parentID,
                disposition: .splitView, modifierFlags: 0, popup: popup, engineProfileID: engineProfileID)
        case .open(.littleWindow):
            let flags = NSEvent.ModifierFlags([.option, .command]).rawValue
            return owner.openModifiedLink(url: navigation.url, sourceID: session.parentID,
                disposition: .newBackgroundTab, modifierFlags: flags, popup: popup, engineProfileID: engineProfileID)
        case .open(.ignore): return (true, nil)
        default: return (false, nil)
        }
    }

    func browser(_ browser: CrackBrowser, requestsNewTabWithURL url: String, inBackground background: Bool) {
        guard let owner else { return }
        // session.parentID represents ModalV2.source.sidebarItem, not a
        // structural parent inferred from the currently selected sidebar row.
        let tab = owner.store.createTab(url: url, in: session.spaceID, select: false,
                                        referrerID: session.parentID)
        if background { owner.store.markUnread(tab.id, true) }
        owner.browsers.ensureRuntime(for: tab.id, engineProfileID: engineProfileID)
        if !background { owner.store.selectTab(tab.id) }
    }
    func browser(_ browser: CrackBrowser, popupHostForURL url: String, inBackground background: Bool) -> CrackBrowser? {
        guard let owner else { return nil }
        let tab = owner.store.createTab(url: url, in: session.spaceID, select: false,
                                        referrerID: session.parentID)
        if background { owner.store.markUnread(tab.id, true) }
        let host = owner.browsers.makePopupHost(for: tab.id, engineProfileID: engineProfileID)
        if !background { owner.store.selectTab(tab.id) }
        return host
    }
    func devToolsHostView(for browser: CrackBrowser) -> NSView? { nil }
    func browser(_ browser: CrackBrowser, didCreateDevToolsView view: NSView) {}
    func browserDidCloseDevTools(_ browser: CrackBrowser) {}
    func browser(_ browser: CrackBrowser, devToolsPageBounds bounds: NSRect) {}
    func browser(_ browser: CrackBrowser, devToolsDocked docked: Bool) {}
    func browser(_ browser: CrackBrowser, handleKeyEvent event: NSEvent) -> Bool { owner?.browserManagerHandleKey(event) ?? false }
    func browser(_ browser: CrackBrowser, handleUnhandledKeyEvent event: NSEvent) -> Bool { owner?.browserManagerHandleUnhandledKey(event) ?? false }
    func browser(_ browser: CrackBrowser, didAcknowledgeKeyEvent event: NSEvent, type: Int,
                 consumed: Bool, fromDebugger: Bool, focusedEditableField editable: Bool) {
        guard self.browser === browser else { return }
        #if CRACK_SIDEBAR_LAB
        testingKeyboardEvents.append("ack(type=\(type),key=\(event.keyCode),consumed=\(consumed),debugger=\(fromDebugger),editable=\(editable))")
        #endif
        let effect = escapeAcknowledgements.receive(type: type, keyCode: event.keyCode,
            consumed: consumed, fromDebugger: fromDebugger, isTextFieldActive: editable,
            phase: session.phase, hasBlockingConfirmation: closeConfirmation != nil,
            isLoading: browser.isLoading, now: Date(), keyRepeatDelay: NSEvent.keyRepeatDelay)
        switch effect {
        case .none: break
        case .stopLoading: browser.stopLoading()
        case .dismiss(let action):
            #if CRACK_SIDEBAR_LAB
            testingKeyboardEvents.append("escape(status=\(action.status),repeat=\(action.repeatStatus),editable=\(action.isTextFieldActive))")
            #endif
            // The window's Exit binding decides how the Peek closes, and a
            // first press in a fullscreen window also shows the prompt.
            let fullscreen = owner?.fullscreenState
            let decision = WindowExitRouting.escapeKeyPressed(WindowExitRouting.ConsumedEscape(action),
                currentPageIsLoading: false, binding: owner?.exitBinding, hasModal: true, fullscreen: fullscreen)
            if case .exit(let via, let status, let prompt) = decision {
                if prompt { owner?.showExitFullscreenPrompt(over: browser.containerView) }
                if case .closeModal(let reason) = WindowExitRouting.exit(via: via, escapeStatus: status,
                                                                         modal: .addressed, fullscreen: fullscreen) {
                    requestDismiss(reason: reason.peekReason)
                }
            }
        }
        // Escape is handled before the modified RawKeyDown branch; modified Escape
        // can reach both. Do not return after the Escape work.
        owner?.browserManagerDidAcknowledgeKey(event, type: type, consumed: consumed,
                                               fromDebugger: fromDebugger, contentAnchor: browser.containerView)
    }
    func browser(_ browser: CrackBrowser, handleUnhandledEscape event: NSEvent, focusedEditableField editable: Bool) -> Bool {
        guard self.browser === browser, closeConfirmation == nil,
              session.phase == .presenting || session.phase == .presented || session.phase == .awaitingConfirmation else { return false }
        let hasAcknowledgements = CrackCEFRuntime.hasKeyEventAcknowledgements()
        // Stock CEF keeps its earlier loading/editable-focus adaptation. The
        // ACK-capable native Exit route is separate: its matched-modal branch
        // goes straight to reason 7, without onEscapeKey's loading check.
        if !hasAcknowledgements && browser.isLoading { browser.stopLoading(); return true }
        requestDismiss(reason: PeekEscapeAcknowledgements.unhandledReason(
            hasAcknowledgements: hasAcknowledgements,
            isTextFieldActive: editable))
        return true
    }
    func browser(_ browser: CrackBrowser, didUpdateDownload download: CrackDownloadInfo) {
        owner?.browserManager(download: download, profileID: session.profileID)
    }
    func browser(_ browser: CrackBrowser, requestsSitePermission request: CrackSitePermissionRequest) {
        guard self.browser === browser, session.phase != .dismissed else { request.respond(.dismiss); return }
        SitePermissionPresenter.shared.enqueue(request, for: browser) { [weak self, weak browser] in
            guard let self, let browser, self.browser === browser, let owner = self.owner,
                  self.session.phase == .presented, !self.isHiddenForSourceSelection else { return nil }
            let view = self.surface
            let bounds = view.bounds
            let top = NSRect(x: bounds.midX, y: view.isFlipped ? bounds.minY : bounds.maxY - 1, width: 1, height: 1)
            return .init(view: view, rect: top, dark: owner.store.focusedSpace.theme.palette.isDark,
                         pageTitle: browser.currentTitle)
        }
    }

    func browser(_ browser: CrackBrowser, didCloseSitePermission request: CrackSitePermissionRequest) {
        SitePermissionPresenter.shared.engineClosed(request, for: browser)
    }
    func browserDidReceiveFocus(_ browser: CrackBrowser) {}

    func browser(_ browser: CrackBrowser, requestsNativeDialog request: CrackNativeDialogRequest) {
        guard self.browser === browser, session.phase != .dismissed else { NativeBrowserDialogRouter.dismissUnpresented(request); return }
        NativeBrowserDialogRouter.shared.present(request, for: browser, in: panel)
    }

    func browser(_ browser: CrackBrowser, didCancelNativeDialog request: CrackNativeDialogRequest) {
        NativeBrowserDialogRouter.shared.cancel(request, for: browser)
    }

    func browser(_ browser: CrackBrowser, requestsHTTPAuthentication request: CrackHTTPAuthenticationRequest) {
        guard self.browser === browser, session.phase != .dismissed, !isHiddenForSourceSelection else { request.cancel(); return }
        NativeHTTPAuthenticationDialogs.shared.present(request, for: browser, in: panel)
    }

    func browserWillResetHTTPAuthentication(_ browser: CrackBrowser) {
        NativeHTTPAuthenticationDialogs.shared.reset(for: browser)
    }

    func browser(_ browser: CrackBrowser, requestsJavaScriptDialog kind: CrackJavaScriptDialogKind,
                 origin: String, message: String, defaultText: String,
                 completion: @escaping (Bool, String?) -> Void) {
        guard self.browser === browser, session.phase != .dismissed else { completion(false, nil); return }
        NativeJavaScriptDialogs.shared.present(kind: kind, title: origin, message: message,
            defaultText: defaultText, for: browser, in: panel, completion: completion)
    }

    func browserWillResetJavaScriptDialogs(_ browser: CrackBrowser) {
        NativeJavaScriptDialogs.shared.reset(for: browser)
    }

    func browser(_ browser: CrackBrowser, requestsExternalProtocolLaunch request: CrackExternalProtocolRequest) {
        guard self.browser === browser, session.phase != .dismissed else { _ = request.respond(.cancel); return }
        ExternalProtocolPrompts.shared.present(request, in: panel)
    }

    func browser(_ browser: CrackBrowser, didWithdrawExternalProtocolLaunch request: CrackExternalProtocolRequest) {
        ExternalProtocolPrompts.shared.withdraw(request)
    }

    func browser(_ browser: CrackBrowser, requestsBeforeUnloadConfirmation isReload: Bool, completion: @escaping (Bool) -> Void) {
        guard closeConfirmation == nil else { completion(false); return }
        let alert = NativeJavaScriptDialogs.confirmationAlert(
            title: isReload ? "Reload this page?" : "Leave this page?",
            message: "Changes you made may not be saved.")
        closeConfirmation = alert
        // Keep the sheet in the Peek window family, above the Chromium child.
        capturePage()
        browser.hostWindow?.orderOut(nil)
        alert.beginSheetModal(for: panel) { [weak self] response in
            guard let self else { completion(false); return }
            self.closeConfirmation = nil
            let leave = response.rawValue == 1
            if !leave { self.session.cancelDismissal(); self.dismissalGate.reset(); self.updateControls() }
            completion(leave)
            if self.session.phase != .dismissed {
                self.snapshot.isHidden = true; self.attachPage(); self.focus()
            }
        }
    }
    func browserDidClose(_ browser: CrackBrowser) {
        guard self.browser === browser else { return }
        if session.phase == .promoting { dismissImmediately(); return }
        guard session.dismiss() else { return }
        snapshot.isHidden = snapshot.image == nil
        self.browser = nil
        owner?.peekBadgeImageDidChange(self)
        if !origin.matches(sourceFrame) { surface.sourceSnapshot.image = nil }
        animate(to: sourceTarget, spring: .peekDismiss, backdrop: 0) { [weak self] in
            guard let self else { return }
            let restoreFocus = NSApp.isActive && self.canRestoreSourceFocus
            self.session.phase = .dismissed; self.tearDown()
            // CEF's native child disappeared before this animation completed.
            // Restore its source only while this document still owns focus;
            // a delayed completion must not activate an unrelated window.
            if restoreFocus, NSApp.isActive, self.canRestoreSourceFocus,
               let owner = self.owner, owner.peek == nil,
               owner.store.selectedTabID == self.session.parentID,
               !owner.commandBar.isOpen, !owner.isLibraryVisible, !owner.isFindBarVisible {
                owner.browsers.runtime(for: self.session.parentID)?.browser.hostWindow?.makeKey()
                owner.browsers.runtime(for: self.session.parentID)?.browser.setFocused(true)
            }
        }
    }
}

private final class PeekPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false; backgroundColor = .clear; hasShadow = false; hidesOnDeactivate = false; isMovable = false
    }
}
private final class PeekSurface: NSView {
    let transition = NSView(), card = NSView(), page = NSView()
    let cardShadow = NSView(), border = NSView()
    let sourceSnapshot = PeekSourceSnapshotView()
    let controls = NSHostingView(rootView: AnyView(EmptyView()))
    var closeAction: () -> Void = {}, expandAction: () -> Void = {}, splitAction: () -> Void = {}
    var backgroundAction: () -> Void = {}
    var mediaInputActive = false, confirmingClose = false
    var dismissButtonScale: CGFloat = 1
    private var palette: SpacePalette?
    private var splitHorizontal = false
    var onLayout: () -> Void = {}
    var geometry: PeekGeometry? { didSet { needsLayout = true } }
    var cardFrame: NSRect {
        get { geometry?.visibleCard ?? .zero }
        set { geometry = .expanded(to: newValue) }
    }
    private(set) var controlFrames: [NSRect] = []
    var showsSplit = true
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; transition.wantsLayer = true; card.wantsLayer = true; page.wantsLayer = true
        cardShadow.wantsLayer = true; border.wantsLayer = true
        cardShadow.layer?.shadowColor = CGColor.black
        cardShadow.layer?.shadowOffset = CGSize(width: 0, height: 1)
        cardShadow.layer?.shadowRadius = 4
        cardShadow.layer?.shadowOpacity = 0
        border.layer?.backgroundColor = CGColor.white
        border.layer?.borderColor = CGColor(gray: 0, alpha: 0.25)
        border.layer?.borderWidth = 2
        border.layer?.cornerRadius = 8
        border.layer?.opacity = 0
        // Arc's border is visible only for fullbleed layout, not ordinary Peek.
        border.isHidden = true
        card.layer?.cornerRadius = 8; card.layer?.masksToBounds = true
        sourceSnapshot.wantsLayer = true
        controls.wantsLayer = true; controls.sizingOptions = []
        controls.alphaValue = 0
        addSubview(transition)
        transition.addSubview(cardShadow); transition.addSubview(border); transition.addSubview(card)
        card.addSubview(page); card.addSubview(sourceSnapshot)
        transition.addSubview(controls)
    }
    required init?(coder: NSCoder) { nil }
    func configure(palette: SpacePalette, horizontal: Bool, paneCount: Int) {
        self.palette = palette; splitHorizontal = horizontal
        showsSplit = paneCount < 4
        refreshControls()
    }
    func refreshControls() {
        guard let palette else { return }
        var ink = NSColor(palette.foregroundPrimary).themeRGBA
        if !palette.isDark {
            let hsl = ink.hsl
            ink = ThemeRGBA.hsl(hsl.h, hsl.s, min(1, max(0, hsl.l - max(ink.luminance - 0.4, 0)))).alpha(ink.a)
        }
        controls.rootView = AnyView(PeekControls(foreground: ink.color, background: palette.backgroundExtra,
            mediaInputActive: mediaInputActive, confirmingClose: confirmingClose,
            dismissButtonScale: dismissButtonScale,
            splitIsHorizontal: splitHorizontal, showsSplit: showsSplit,
            close: { [weak self] in self?.closeAction() },
            expand: { [weak self] in self?.expandAction() },
            split: { [weak self] in self?.splitAction() },
            onFrames: { [weak self] frames in
                guard let self else { return }
                self.controlFrames = frames.map {
                    let local = NSRect(x: $0.minX,
                        y: self.controls.isFlipped ? $0.minY : self.controls.bounds.height - $0.maxY,
                        width: $0.width, height: $0.height)
                    return self.convert(local, from: self.controls)
                }
            }).focusEffectDisabled())
    }
    var presentationCardFrame: NSRect {
        guard let layer = transition.layer?.presentation() ?? transition.layer else { return cardFrame }
        let scale = abs(layer.transform.m11)
        let width = max(0, layer.bounds.width - 292) * scale
        let height = layer.bounds.height * scale
        return NSRect(x: layer.position.x - width / 2, y: layer.position.y - height / 2,
                      width: width, height: height)
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        window?.acceptsFirstMouseWithinBrowserWindowFamily == true
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        // The transition's transparent margins are part of the background.
        // Give AppKit the background responder when deciding first mouse.
        let hit = super.hitTest(point)
        return hit === transition ? self : hit
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
    override func mouseDown(with event: NSEvent) {
        if !presentationCardFrame.contains(convert(event.locationInWindow, from: nil)) { backgroundAction() }
    }
    override func mouseUp(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func rightMouseDragged(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func otherMouseDragged(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func layout() {
        super.layout()
        guard let geometry, let transitionLayer = transition.layer else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        transitionLayer.transform = CATransform3DIdentity
        transition.frame = NSRect(x: geometry.center.x - geometry.transitionSize.width / 2,
                                  y: geometry.center.y - geometry.viewportHeight / 2,
                                  width: geometry.transitionSize.width, height: geometry.viewportHeight)
        transitionLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        transitionLayer.position = geometry.center
        card.frame = NSRect(x: 146, y: 0, width: geometry.contentSize.width, height: geometry.viewportHeight)
        cardShadow.frame = card.frame
        cardShadow.layer?.shadowPath = CGPath(rect: cardShadow.bounds, transform: nil)
        border.frame = card.frame.insetBy(dx: -0.5, dy: -0.5)
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let gray: CGFloat = isDark ? 0.08500000089406967 : 0.9900000095367432
        card.layer?.backgroundColor = NSColor(srgbRed: gray, green: gray, blue: gray, alpha: 1).cgColor
        page.frame = NSRect(x: 0, y: geometry.viewportHeight - geometry.contentSize.height,
                            width: geometry.contentSize.width, height: geometry.contentSize.height)
        // Arc keeps content and source-image view at the expanded size; the
        // source-image view lays out its top/strip/chin internally.
        sourceSnapshot.frame = page.frame
        let height: CGFloat = showsSplit ? 135 : 90
        let x = geometry.expanded ? 146 + geometry.contentSize.width + 13 : 146 + geometry.contentSize.width - 120
        controls.frame = NSRect(x: x, y: geometry.viewportHeight - height, width: 120, height: height)
        transitionLayer.transform = CATransform3DMakeScale(geometry.scale, geometry.scale, 1)
        CATransaction.commit()
        onLayout()
    }
}

extension PaneCardView: PeekSourceCard {}

extension MainWindowController: PeekSourceHost {
    var peekSourceCards: [any PeekSourceCard] { shell.paneCards }
    func peekSourcePageWindow(for tabID: UUID) -> NSWindow? { browsers.runtime(for: tabID)?.hostWindow }
}
