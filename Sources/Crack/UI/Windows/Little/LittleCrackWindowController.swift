import AppKit
import CrackCEF
import SwiftUI

/// Little uses a window-local sidebar and two presentations: an empty command
/// editor, then a page with a floating editor.
@MainActor
@Observable
final class LittleWindowState {
    var url = ""
    var title = ""
    var canGoBack = false
    var canGoForward = false
    var isLoading = false
    var progress: Double = 0
    var themeColor = ""
    /// The space ⌘O opens into (the focused space when the window was made).
    var targetSpaceID: UUID
    var popupOpen = false
    /// Pointer hover, tracked by AppKit (SwiftUI's onHover sleeps while the
    /// Chrome page window, a child, is the key window).
    var hover: LittleHover = .none
    /// Width of the "Open in" button, reported by SwiftUI for hit-testing.
    var openButtonWidth: CGFloat = 160

    init(targetSpaceID: UUID) { self.targetSpaceID = targetSpaceID }
}

/// What the strip needs AppKit to do.
@MainActor
final class LittleWindowActions {
    var openCommandBar: () -> Void = {}
    var copyURL: () -> Void = {}
    var goBack: () -> Void = {}
    var promote: (UUID?) -> Void = { _ in }
    var togglePopup: () -> Void = {}
    var closePopup: () -> Void = {}
}

@MainActor
enum LittlePalette {
    static var palette: SpacePalette { SpaceCreationDefaults.theme().palette }
    static let pill = Color(nsColor: CommandBarStyle.dynamic(
        light: NSColor(displayP3Red: 0.055, green: 0.059, blue: 0.063, alpha: 0.06),
        dark: NSColor(displayP3Red: 0.98, green: 0.984, blue: 1, alpha: 0.10)))
    static let pillHover = Color(nsColor: CommandBarStyle.dynamic(
        light: NSColor(displayP3Red: 0.055, green: 0.059, blue: 0.063, alpha: 0.10),
        dark: NSColor(displayP3Red: 0.98, green: 0.984, blue: 1, alpha: 0.15)))
    static var iconHover: Color { palette.hoverFill }
    static var icon: Color { palette.controlForegroundSecondary }
    static var iconHot: Color { palette.controlForegroundPrimary }
    static var text: Color { palette.controlForegroundPrimary }
    static var urlText: Color { palette.controlForegroundPrimary }
    static var label: Color { palette.controlForegroundSecondary }
    static var button: Color { palette.backgroundExtra }
    static var buttonBorder: Color { palette.separator }
    static var buttonHover: Color { palette.hoverFill }
    static var badge: Color { palette.backgroundExtra }
    static var badgeText: Color { palette.foregroundSecondary }
    static var popupButton: Color { palette.hoverFill }

    static func spaceName(_ theme: SpaceTheme) -> Color { Color(nsColor: theme.nativeMaxContrastColor) }
}

@MainActor
final class LittleCrackWindowController: NSWindowController, NSWindowDelegate, @preconcurrency CrackBrowserDelegate {
    unowned let app: AppDelegate
    let state: LittleWindowState
    let actions = LittleWindowActions()
    let commandBar: CommandBarController
    private(set) var browser: CrackBrowser?
    private let shell: LittleShellView
    private var favicon: NSImage?
    private var promoted = false
    private var commandPanel: CommandBarPanel!
    private var commandHost: NSHostingView<AnyView>!
    private var isCompact = true
    private var positioningEditor = false
    private var commandObserving = false
    private var popup: LittlePopupPanel?
    private let linkStatus = LinkHoverStatusPresenter()
    private var linkAuthenticationLock: CrackLinkAuthenticationLock = .intrinsic
    private var lastCommittedURL: URL?
    private var lastVisibleURL: URL?
    /// Native Little uses ordinary local Today tabs. Retain hidden Frames
    /// when foreground created content or history detachment selects a child.
    private final class LocalContent {
        let browser: CrackBrowser
        var authenticationLock: CrackLinkAuthenticationLock = .intrinsic
        var lastCommittedURL: URL?
        var lastVisibleURL: URL?
        var favicon: NSImage?
        var themeColor = ""
        init(browser: CrackBrowser) { self.browser = browser }
    }
    let localSidebar: SidebarStore
    private var localContents: [UUID: LocalContent] = [:]
    private let closeRequests = BrowserCloseRequestRegistry()
    private var pendingHistoryClones = Set<ObjectIdentifier>()
    private var closingWindow = false

    let store: SidebarStore
    let profileID: UUID
    let engineProfileID: UUID
    let privateSessionID: String?
    /// A dedicated Little sidebar container and fresh Space. This identity never
    /// follows the normal window or the promotion picker.
    var routingSpace: LinkRoutingSpace {
        LinkRoutingSpace(id: localSidebar.focusedSpaceID, profileID: profileID)
    }
    var localSourceID: UUID? { localSidebar.selectedTabID }
    var currentURL: String {
        let committed = browser?.currentURL ?? ""
        return committed.isEmpty ? state.url : committed
    }
    var hasPage: Bool { !currentURL.isEmpty && currentURL != "about:blank" }
    var contentCommandState: BrowserContentCommandState {
        .init(hasWebContent: hasPage && localSourceID.flatMap { localSidebar.item($0)?.tab } != nil,
              hasLiveBrowser: browser?.isCreated == true && browser?.isClosed == false,
              url: currentURL, isLoading: browser?.isLoading ?? false,
              canGoBack: state.canGoBack, canGoForward: state.canGoForward,
              zoomFactor: BrowserZoom.factor(forCEFLevel: browser?.zoomLevel() ?? 0))
    }

    /// `url` nil makes a popup host: the browser adopts the next window.open
    /// CEF hands it (see `CrackBrowserDelegate.browser:popupHostForURL:`).
    init(app: AppDelegate, url: String?, store: SidebarStore, profileID: UUID, privateSessionID: String? = nil,
         engineProfileID: UUID? = nil) {
        self.app = app
        self.store = store
        self.profileID = profileID
        self.engineProfileID = engineProfileID ?? profileID
        self.privateSessionID = privateSessionID
        localSidebar = SidebarStore(littleWindowProfile: store.profile(profileID)
            ?? BrowserProfile(id: profileID, name: "", favoritesContainerID: UUID()), linkSettingsSource: store)
        state = LittleWindowState(targetSpaceID: store.focusedSpaceID)
        let engine = SuggestionEngine(store: store, bindings: app.bindings)
        engine.allowsFolderMoves = false
        commandBar = CommandBarController(engine: engine, store: store)
        commandBar.isLittleWindow = true
        let compact = url == ""
        isCompact = compact
        let savedSize = store.prefs.littleWindowSize.map(NSSizeFromString)
        let size = compact
            ? NSSize(width: LittleWindowPresentation.compactWidth, height: LittleWindowPresentation.searchHeight(rows: 5, scale: NSScreen.main?.backingScaleFactor ?? 2))
            : LittleWindowPresentation.pageSize(saved: savedSize)
        let window = LittleWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        shell = LittleShellView(frame: window.contentView!.bounds)
        super.init(window: window)
        engine.isCommandEnabled = { [weak app] id in app?.isCommandEnabled(id) == true }
        window.delegate = self
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.minSize = compact ? NSSize(width: 490, height: 129) : LittleWindowPresentation.minimumPageSize
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.title = "Little Crack"
        window.hidesOnDeactivate = false
        window.isFloatingPanel = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.compact = compact
        window.contentView = shell
        shell.compact = compact
        shell.backgroundHost.rootView = AnyView(LittleWindowBackground().ignoresSafeArea())
        shell.toolbarHost.rootView = AnyView(LittleToolbar(state: state, actions: actions, commandBar: commandBar, profileName: store.profile(profileID)?.name ?? "")
            .environment(store).environment(app.bindings).focusEffectDisabled())
        shell.onHover = { [weak self] h in
            guard let self, self.state.hover != h else { return }
            self.state.hover = h
        }
        shell.openButtonWidth = { [weak self] in self?.state.openButtonWidth ?? 160 }
        placeWindow()

        actions.goBack = { [weak self] in self?.navigateHistory(.back) }
        actions.openCommandBar = { [weak self] in self?.openCommandBar() }
        actions.copyURL = { [weak self] in
            guard let self, self.hasPage else { return }
            self.copy(self.currentURL)
        }
        actions.promote = { [weak self] sid in self?.promote(to: sid) }
        actions.togglePopup = { [weak self] in self?.togglePopup() }
        actions.closePopup = { [weak self] in self?.closePopup() }

        commandPanel = CommandBarPanel()
        commandHost = NSHostingView(rootView: AnyView(CommandBarView(controller: commandBar).environment(app.favicons).ignoresSafeArea().focusEffectDisabled()))
        commandHost.sizingOptions = []
        commandPanel.delegate = self
        commandPanel.onMarginMouseDown = { [weak self] in self?.commandBar.close() }
        commandBar.onCommit = { [weak self] s, typed, mode, force in self?.handleCommit(s, typed: typed, mode: mode, forceNewTab: force) }
        commandBar.onClose = { [weak self] in self?.hideCommandPanel() }
        commandBar.spaceName = { [weak self] id in self?.store.space(id)?.title ?? "" }

        if !compact {
            createLocalContent(url: url ?? "", sourceID: nil, popup: url == nil, background: false)
            state.url = url ?? ""
        }

    }

    required init?(coder: NSCoder) { fatalError() }

    private func attach(_ b: CrackBrowser) {
        browser = b
        // The Chromium pane view lives inside this window's page area.
        let v = b.containerView
        v.isHidden = false
        v.frame = shell.page.bounds
        v.autoresizingMask = [.width, .height]
        shell.page.addSubview(v)
        shell.onPageFrame = { [weak self] rect in self?.positionHostWindow(rect) }
        if let w = b.hostWindow { attachHostWindow(w) }
        SitePermissionPresenter.shared.refreshSoon()
    }

    private func localID(of browser: CrackBrowser) -> UUID? {
        localContents.first { $0.value.browser === browser }?.key
    }

    private func selectLocalContent(_ id: UUID, focus: Bool = true) {
        guard let content = localContents[id], !content.browser.isClosed,
              localSidebar.item(id)?.isTab == true else { return }
        if let current = browser, current !== content.browser {
            if let oldID = localID(of: current), let old = localContents[oldID] {
                old.authenticationLock = linkAuthenticationLock
                old.lastCommittedURL = lastCommittedURL
                old.lastVisibleURL = lastVisibleURL
                old.favicon = favicon
                old.themeColor = state.themeColor
            }
            current.setFocused(false)
            current.containerView.isHidden = true
            if let host = current.hostWindow {
                host.parent?.removeChildWindow(host)
                host.orderOut(nil)
            }
        }
        localSidebar.selectTab(id)
        linkAuthenticationLock = content.authenticationLock
        lastCommittedURL = content.lastCommittedURL
        lastVisibleURL = content.lastVisibleURL
        favicon = content.favicon
        state.themeColor = content.themeColor
        attach(content.browser)
        state.url = content.browser.currentURL == "about:blank" ? "" : content.browser.currentURL
        state.title = content.browser.currentTitle
        state.isLoading = content.browser.isLoading
        state.canGoBack = content.browser.canGoBack || localSidebar.canReturnToLinkReferrer(for: id)
        state.canGoForward = content.browser.canGoForward
        window?.title = state.title.isEmpty ? "Little Crack" : state.title
        if focus { focusPage() }
    }

    @discardableResult
    private func createLocalContent(url: String, sourceID: UUID?, popup: Bool,
                                    background: Bool, existingBrowser: CrackBrowser? = nil) -> CrackBrowser {
        let tab = localSidebar.createTab(url: url, select: false, referrerID: sourceID)
        let b = existingBrowser ?? CrackBrowser(frame: shell.page.bounds, url: popup ? nil : url,
            profileCachePath: AppPaths.chromiumCache(for: engineProfileID).path,
            privateSessionID: privateSessionID, delegate: self)
        if existingBrowser != nil, b.delegate !== self {
            NativeBrowserDialogRouter.shared.cancelAll(for: b)
            SitePermissionPresenter.shared.detach(b)
            NativeJavaScriptDialogs.shared.reset(for: b)
            b.cancelHTTPAuthenticationRequests()
            NativeHTTPAuthenticationDialogs.shared.reset(for: b)
        }
        b.delegate = self
        b.userInfo = tab.id.uuidString
        b.downloadDirectory = store.profile(profileID)?.downloadDirectory
        localContents[tab.id] = LocalContent(browser: b)
        b.containerView.isHidden = true
        if !background { selectLocalContent(tab.id) }
        return b
    }

    /// Chrome-style hosting: the page is a frameless Chrome window; attach it
    /// as a child window over the page area and round its bottom corners.
    private func attachHostWindow(_ w: NSWindow) {
        guard let window, w.parent !== window else { return }
        w.styleMask.insert(.fullSizeContentView)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovable = false
        w.hasShadow = false
        w.isOpaque = false
        w.backgroundColor = .clear
        if let cv = w.contentView {
            cv.isHidden = false   // a background tab's page (MainWindowController hides it)
            cv.wantsLayer = true
            cv.layer?.cornerRadius = LittleMetrics.cornerRadius
            cv.layer?.cornerCurve = .continuous
            cv.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            cv.layer?.masksToBounds = true
        }
        window.addChildWindow(w, ordered: .above)
        positionHostWindow(shell.convert(shell.page.frame, to: nil))
        w.orderFront(nil)
        // The command bar and the spaces popup stay above the page window.
        if commandPanel.parent === window { window.removeChildWindow(commandPanel); window.addChildWindow(commandPanel, ordered: .above) }
    }

    private func positionHostWindow(_ rectInWindow: NSRect) {
        guard let window, let w = browser?.hostWindow, w.parent === window, !rectInWindow.isEmpty else { return }
        let onScreen = window.convertToScreen(rectInWindow)
        if w.frame != onScreen { w.setFrame(onScreen, display: true) }
        // Chrome leaves its content view where the title bar ended (22 pt down), which
        // showed as a strip above the page and cut off its bottom.
        let full = NSRect(origin: .zero, size: onScreen.size)
        if let cv = w.contentView, cv.frame != full { cv.frame = full }
        if let cv = w.contentView { cv.layer?.cornerRadius = window.styleMask.contains(.fullScreen) ? 0 : LittleMetrics.cornerRadius }
    }

    private func focusPage() {
        guard let b = browser else { return }
        if let w = b.hostWindow, w.parent === window { w.makeKey() }
        b.setFocused(true)
    }

    private func placeWindow() {
        guard let window, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        window.setFrame(LittleWindowPresentation.initialFrame(size: window.frame.size, visibleFrame: screen.visibleFrame), display: false)
    }

    func show(pendingNativePopup: Bool = false) {
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        shell.layoutSubtreeIfNeeded()
        if isCompact { openCommandBar() }
        else if !pendingNativePopup { focusPage() }
    }

    func openCommandBar() {
        guard let window else { return }
        closePopup()
        commandBar.highlight = Color(nsColor: localSidebar.focusedSpace.theme.nativeFocusColor)
        commandBar.focusedSpaceID = store.focusedSpaceID
        commandBar.fillsLittleWindow = isCompact
        commandBar.applyShadowOutsets(NSEdgeInsets())
        if isCompact {
            commandPanel.contentView = nil
            shell.editor = commandHost
        } else {
            shell.editor = nil
            commandPanel.contentView = commandHost
        }
        commandBar.open(mode: isCompact ? .newTab : .editURL, prefill: isCompact ? nil : currentURL)
        positionCommandPanel()
        if isCompact {
            window.makeKeyAndOrderFront(nil)
        } else {
            if commandPanel.parent == nil { window.addChildWindow(commandPanel, ordered: .above) }
            commandPanel.makeKeyAndOrderFront(nil)
        }
        commandBar.synchronizeNativeTextInput(focus: true)
        observeCommandBar()
    }

    private func observeCommandBar() {
        guard !commandObserving else { return }
        commandObserving = true
        withObservationTracking {
            _ = commandBar.result.items.count
            _ = commandBar.isOpen
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.commandObserving = false
                guard let self, self.commandBar.isOpen else { return }
                self.positionCommandPanel()
                self.observeCommandBar()
            }
        }
    }

    private func positionCommandPanel() {
        guard let window, !positioningEditor else { return }
        positioningEditor = true
        defer { positioningEditor = false }
        let scale = window.backingScaleFactor
        if isCompact {
            guard let screen = window.screen ?? NSScreen.main else { return }
            let size = NSSize(width: LittleWindowPresentation.compactWidth,
                height: LittleWindowPresentation.searchHeight(rows: commandBar.result.items.count, scale: scale))
            commandBar.panelWidth = size.width
            let frame = LittleWindowPresentation.resizedKeepingTopRight(window.frame, size: size, visibleFrame: screen.visibleFrame)
            if window.frame != frame { window.setFrame(frame, display: true) }
            shell.layoutSubtreeIfNeeded()
        } else {
            let frame = LittleWindowPresentation.editorFrame(in: window.frame, rows: commandBar.result.items.count, scale: scale)
            commandBar.panelWidth = frame.width
            commandPanel.placeBar(frame, in: window.frame, controller: commandBar)
        }
    }

    private func hideCommandPanel() {
        if commandPanel.parent != nil { window?.removeChildWindow(commandPanel) }
        commandPanel.orderOut(nil)
        if isCompact {
            if !commandBar.isCommitting && !closingWindow { closeWindow() }
            return
        }
        guard !closingWindow, window?.isVisible == true else { return }
        window?.makeKeyAndOrderFront(nil)
        focusPage()
    }

    private func showPagePresentation() {
        guard isCompact, let window else { return }
        isCompact = false
        shell.editor = nil
        shell.compact = false
        (window as? LittleWindow)?.compact = false
        window.minSize = LittleWindowPresentation.minimumPageSize
        if let screen = window.screen ?? NSScreen.main {
            let size = LittleWindowPresentation.pageSize(saved: store.prefs.littleWindowSize.map(NSSizeFromString))
            window.setFrame(LittleWindowPresentation.resizedKeepingTopRight(window.frame, size: size, visibleFrame: screen.visibleFrame), display: true)
        }
        shell.layoutSubtreeIfNeeded()
    }

    private func handleCommit(_ s: Suggestion?, typed: String, mode: CommandBarMode, forceNewTab: Bool) {
        let query = commandBar.query
        defer { if isCompact && !commandBar.isOpen { closeWindow() } }
        guard let s else {
            guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            navigate(SuggestionEngine.looksLikeURL(typed) ? SuggestionEngine.urlFromInput(typed) : store.settings.searchEngine.searchURL(typed))
            return
        }
        switch s.kind {
        case .switchToTab(let id):
            let target = app.resolveMainWindow(ownerStore: store, privateSessionID: privateSessionID, show: true)
            target.store.selectTab(id)
        case .archived(let id):
            let target = app.resolveMainWindow(ownerStore: store, privateSessionID: privateSessionID, show: true)
            target.store.restoreArchived(id)
        case .navigate:
            navigate(typed == query ? (s.url ?? SuggestionEngine.urlFromInput(typed)) : SuggestionEngine.urlFromInput(typed))
        case .search:
            navigate(s.url ?? store.settings.searchEngine.searchURL(typed))
        case .history, .topDomain:
            navigate(s.url ?? "")
        case .command(let id):
            app.perform(id)
        case .switchSpace(let id):
            TypeTravelRanking.recordExecution(s.kind, in: store)
            store.focusSpace(id)
        case .moveToSpace(let id):
            TypeTravelRanking.recordExecution(s.kind, in: store)
            promote(to: id)
        case .openFolder(let id):
            TypeTravelRanking.recordExecution(s.kind, in: store)
            let target = app.resolveMainWindow(ownerStore: store, privateSessionID: privateSessionID, show: true)
            target.openSidebarFolder(id)
        case .moveToFolder:
            break
        }
    }

    private func navigate(_ url: String) {
        guard !url.isEmpty else { return }
        showPagePresentation()
        if let browser { browser.loadURL(url) }
        else { createLocalContent(url: url, sourceID: nil, popup: false, background: false) }
        state.url = url
        focusPage()
    }

    private enum HistoryDirection {
        case back, forward
        func target(in browser: CrackBrowser) -> String? {
            self == .back ? browser.backNavigationURL() : browser.forwardNavigationURL()
        }
        func navigate(_ browser: CrackBrowser) {
            if self == .back { browser.goBack() } else { browser.goForward() }
        }
    }

    private func navigateHistory(_ direction: HistoryDirection) {
        guard let browser, let sourceID = localID(of: browser), !browser.isClosed else { return }
        let step = LittleHistoryStep.decide(back: direction == .back, canGoBack: browser.canGoBack, referrer: {
            guard localSidebar.canReturnToLinkReferrer(for: sourceID),
                  let referrer = localSidebar.linkReferrerBackTarget(for: sourceID),
                  localContents[referrer] != nil else { return nil }
            return referrer
        }, target: { direction.target(in: browser) })
        let targetString: String, target: URL
        switch step {
        case .none:
            return
        case .returnToReferrer(let referrer):
            let identity = ObjectIdentifier(browser)
            guard closeRequests.register(tabID: sourceID, identity: identity, completion: { [weak self] accepted in
                guard let self, accepted, !self.closingWindow else { return }
                self.archiveLocalContent(sourceID)
                _ = self.localSidebar.commitLinkReferrerBackClose(closing: sourceID, referrerID: referrer,
                                                               retainingInArchive: false)
                // This is the local model's existing consistency repair when
                // the captured source disappeared; no global tab is created.
                if let selected = self.localSidebar.selectedTabID { self.selectLocalContent(selected) }
            }) != nil else { return }
            browser.requestClose()
            return
        case .navigate:
            direction.navigate(browser)
            return
        case .route(let string, let url):
            targetString = string
            target = url
        }
        let input = CrackLinkNavigationPolicy.Input(phase: .navigationAction, disposition: .currentTab,
            targetURL: target, sourceContext: .today, windowKind: .little,
            currentURL: browser.visibleURL.flatMap(URL.init(string:)),
            authenticationFlowIsUnlocked: linkAuthenticationLock.isUnlocked,
            targetIsNativeURL: target.scheme?.lowercased() == "crack",
            preferences: .init(modalEnabled: store.settings.modalEnabled,
                disableShiftClickToOpenLinksInModal: store.settings.disableShiftClickToOpenLinksInModal,
                optionCommandClickLittleArcEntryPointEnabled: store.settings.optionCommandClickLittleArcEntryPointEnabled))
        switch LinkInternalRoutingPolicy.resolveHistory(input, settings: store.settings,
            currentSpaceID: routingSpace.id, orderedSpaces: [routingSpace]) {
        case .navigate: direction.navigate(browser)
        case .createNewTabInLittleWindow(let profile):
            guard profile == nil || store.profile(profile!) != nil else { return }
            app.openLittleWindow(url: targetString, ownerStore: store, profileID: profile,
                privateSessionID: privateSessionID)
        case .createNewTab(let space):
            // Native insertion resolves the Little container. A foreign or
            // dangling Space cannot be materialized in a regular window here.
            guard space == routingSpace.id,
                  pendingHistoryClones.insert(ObjectIdentifier(browser)).inserted else { return }
            browser.cloneForHistory(frame: shell.page.bounds) { [weak self, weak browser] clone, error in
                guard let self else { clone?.close(); return }
                if let browser { self.pendingHistoryClones.remove(ObjectIdentifier(browser)) }
                guard let browser, !self.closingWindow, !browser.isClosed,
                      self.localContents[sourceID]?.browser === browser,
                      direction.target(in: browser) == targetString,
                      let clone, !clone.isClosed, direction.target(in: clone) == targetString,
                      clone.profileCachePath == AppPaths.chromiumCache(for: self.engineProfileID).standardizedFileURL.path,
                      clone.privateSessionID == self.privateSessionID else {
                    clone?.close()
                    if let error { NSLog("Crack Little history clone failed: %@", error) }
                    return
                }
                self.createLocalContent(url: clone.currentURL, sourceID: sourceID,
                    popup: false, background: false, existingBrowser: clone)
                // Fresh WebContentState starts intrinsic; the engine clone
                // preserves the original actual context and navigation stack.
                direction.navigate(clone)
            }
        }
    }

    private func archiveLocalContent(_ id: UUID) {
        guard privateSessionID == nil, var item = localSidebar.item(id),
              let tab = item.tab, !tab.url.isEmpty, tab.url != "about:blank" else { return }
        item.parentID = nil
        store.appendArchived(ArchivedItem(archivedAt: Date(), reason: .manual, sourceSpaceID: nil,
            item: item, fromLittleWindow: true))
        store.touchAfterImport()
    }

    // MARK: Spaces popup (Arc: LittleBrowserMoveMenu)

    func togglePopup() {
        if popup != nil { closePopup() } else { openPopup() }
    }

    private func openPopup() {
        guard let window, popup == nil, hasPage, store.orderedSpaces.count > 1 else { return }
        commandBar.close()
        let panel = LittlePopupPanel()
        let view = LittleSpacesPopup(state: state, onPick: { [weak self] sid in self?.closePopup(); self?.promote(to: sid) },
                                     onClose: { [weak self] in self?.closePopup() })
            .environment(store)
        let host = NSHostingView(rootView: AnyView(view.focusEffectDisabled()))
        panel.contentView = host
        panel.delegate = self
        panel.setFrame(LittleWindowPresentation.spacesMenuFrame(windowFrame: window.frame, spaceCount: store.orderedSpaces.count),
                       display: true)
        window.addChildWindow(panel, ordered: .above)
        popup = panel
        state.popupOpen = true
        panel.makeKeyAndOrderFront(nil)
    }

    func closePopup() {
        guard let panel = popup else { return }
        popup = nil
        state.popupOpen = false
        window?.removeChildWindow(panel)
        panel.orderOut(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Promote / close

    /// Move the page into a space (nil = the window's target space) as a Today
    /// tab. The live browser goes with it, so history, scroll position and
    /// logins stay.
    func promote(to spaceID: UUID?) {
        linkStatus.hideImmediately()
        guard let b = browser, hasPage else { return }
        closePopup()
        commandBar.close()
        let target = app.resolveMainWindow(ownerStore: store, privateSessionID: privateSessionID)
        let sid = LittlePromotion.destinationSpace(requested: spaceID, windowTarget: state.targetSpaceID,
                                                   destinationHas: { target.store.space($0) != nil },
                                                   destinationFocused: { target.store.focusedSpaceID })
        let tab = target.store.createTab(url: b.currentURL, title: b.currentTitle, in: sid, select: false)
        if privateSessionID == nil, let favicon, let key = FaviconCache.key(for: b.currentURL) { app.favicons.store(favicon, forKey: key) }
        promoted = true
        if let id = localID(of: b) { localContents[id] = nil }
        browser = nil
        let targetSession = target.privateSessionID?.uuidString
        if LittlePromotion.keepsLivePage(tabProfile: target.store.profileID(for: tab.id), littleProfile: profileID,
                                         destinationSession: targetSession, littleSession: privateSessionID) {
            if let runtime = target.browsers.adoptExistingNativeFrame(b, for: tab.id,
                logicalSourceProfileID: profileID, engineProfileID: engineProfileID), runtime.browser === b {
                runtime.linkAuthenticationLock = linkAuthenticationLock
                runtime.lastCommittedURL = lastCommittedURL
                runtime.lastVisibleURL = lastVisibleURL
            }
        } else {
            // Re-open through the destination's browsing identity. A private
            // owner that was closed cannot donate its old authenticated context.
            b.close()
        }
        target.store.selectTab(tab.id)
        window?.close()
        target.showWindow(nil)
        target.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Archive the page to the Library (Arc keeps closed Little Cracks there too).
    func archivePage() {
        guard hasPage, !promoted else { return }
        store.archiveLittleWindowPage(url: currentURL, title: browser?.currentTitle ?? state.title)
        if privateSessionID == nil, let favicon, let key = FaviconCache.key(for: currentURL) { app.favicons.store(favicon, forKey: key) }
        promoted = true  // archived once; a later close must not archive again
    }

    /// Menu / key actions while this window is key. Returns false for actions
    /// that are not the little crack's (the app handles those).
    func handle(action id: String) -> Bool {
        guard let command = LittleWindowCommand(action: id) else { return false }
        switch command {
        case .close: closeWindow()
        case .openCommandBar: openCommandBar()
        case .goBack: navigateHistory(.back)
        case .goForward: navigateHistory(.forward)
        case .reload: browser?.reload()
        case .hardReload: browser?.reloadIgnoringCache()
        case .clearSiteData:
            // Arc's Little window owns the same clear action as a full window.
            // Consume it even before browser creation to avoid a main-window fallthrough.
            browser?.sendDevToolsMethod("CrackSiteData.clearAndReload", params: "{}") { _, error in
                if let error { NSLog("Crack: clearing site data failed: %@", error) }
            }
        case .clearCache: browser?.reloadIgnoringCache()
        case .stop: browser?.stopLoading()
        case .zoomIn, .zoomOut:
            if let b = browser, let factor = BrowserZoom.nextFactor(from: contentCommandState.zoomFactor, increasing: command == .zoomIn) {
                b.setZoomLevel(BrowserZoom.cefLevel(for: factor))
            }
        case .resetZoom: browser?.setZoomLevel(0)
        case .copyURL: copy(currentURL)
        case .copyURLMarkdown: copy("[\(browser?.currentTitle ?? state.title)](\(currentURL))")
        case .viewSource: browser?.viewSource()
        case .devTools: browser?.showDevTools()
        case .print: browser?.print()
        case .promote: promote(to: nil)
        // No find bar or capture in little cracks; keep them off the main window.
        case .ignored: break
        }
        return true
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    /// ⌘W / Close Window: the same path as the close button. (performClose is
    /// skipped: it refuses to act while the standard buttons are dimmed.)
    func closeWindow() {
        guard let window, window.isVisible, windowShouldClose(window) else { return }
        window.close()
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === window else { return true }
        closingWindow = true
        closePopup()
        commandBar.close()
        archivePage()
        for content in Array(localContents.values) {
            let b = content.browser
            b.containerView.isHidden = true
            if let w = b.hostWindow, w.parent === sender { sender.removeChildWindow(w); w.orderOut(nil) }
            b.close()  // -browserDidClose: drops the controller
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        linkStatus.hideImmediately()
        guard (notification.object as? NSWindow) === window else { return }
        closingWindow = true
        // Promotion may already have removed the active donated Frame.
        for content in Array(localContents.values) where !content.browser.isClosed { content.browser.close() }
        if browser == nil { app.removeLittleWindow(self) }
    }

    func windowDidResize(_ notification: Notification) {
        guard let window, (notification.object as? NSWindow) === window, !window.styleMask.contains(.fullScreen) else { return }
        if commandBar.isOpen { positionCommandPanel() }
        if popup != nil { closePopup() }
    }

    /// Only a drag by the user sets the remembered size, not placement clamping
    /// or the open animation.
    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window, (notification.object as? NSWindow) === window, !window.styleMask.contains(.fullScreen) else { return }
        guard !isCompact else { return }
        store.prefs.littleWindowSize = NSStringFromSize(window.frame.size)
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        browser?.probeBackgroundColor()
    }

    func windowDidMove(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        if commandBar.isOpen { positionCommandPanel() }
        if popup != nil { closePopup() }
    }

    func windowDidResignKey(_ notification: Notification) {
        let w = notification.object as? NSWindow
        if w === popup {
            DispatchQueue.main.async { [weak self] in
                guard let self, let p = self.popup, !p.isKeyWindow else { return }
                self.closePopup()
            }
            return
        }
        guard w === commandPanel, commandBar.isOpen else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.commandPanel.isKeyWindow, !self.commandBar.isCommitting else { return }
            self.commandBar.close()
        }
    }

    // MARK: CrackBrowserDelegate

    func browser(_ browser: CrackBrowser, didChangeTitle title: String) {
        guard let id = localID(of: browser) else { return }
        localSidebar.updateTab(id, title: title, canGoBack: browser.canGoBack, isLoading: browser.isLoading)
        guard self.browser === browser else { return }
        state.title = title
        window?.title = title.isEmpty ? "Little Crack" : title
    }

    func browser(_ browser: CrackBrowser, didChangeURL url: String) {
        guard let id = localID(of: browser), let content = localContents[id] else { return }
        if url.hasPrefix("data:text/html;base64,") { return }
        localSidebar.updateTab(id, url: url)
        content.lastCommittedURL = URL(string: url)
        guard self.browser === browser else { return }
        lastCommittedURL = URL(string: url)
        state.url = url == "about:blank" ? "" : url
    }

    func browser(_ browser: CrackBrowser, didChangeVisibleURL url: String?) {
        guard let id = localID(of: browser), let content = localContents[id] else { return }
        let target = url.flatMap(URL.init(string:))
        content.authenticationLock.update(currentURL: content.lastVisibleURL, targetURL: target,
            savedPinnedURL: nil, sourceContext: .today)
        LinkNavigationDiagnostics.recordVisibleURL(sourceID: id, sourceKind: "little",
            previous: content.lastVisibleURL, visible: target, committed: browser.currentURL,
            authenticationUnlocked: content.authenticationLock.isUnlocked)
        content.lastVisibleURL = target
        guard self.browser === browser else { return }
        linkAuthenticationLock = content.authenticationLock
        lastVisibleURL = target
    }

    func browser(_ browser: CrackBrowser, didChangeLoading loading: Bool, canGoBack: Bool, canGoForward: Bool) {
        guard self.browser === browser, let id = localID(of: browser) else { return }
        state.isLoading = loading
        state.canGoBack = canGoBack || localSidebar.canReturnToLinkReferrer(for: id)
        state.canGoForward = canGoForward
        if !loading { state.progress = 0 }
    }

    func browser(_ browser: CrackBrowser, didChangeProgress progress: Double) {
        if self.browser === browser { state.progress = progress }
    }

    func browser(_ browser: CrackBrowser, didFinishLoadingURL url: String, title: String, statusCode: Int) {
        if privateSessionID == nil { store.recordVisit(url: url, title: title, profileID: profileID) }
    }

    func browser(_ browser: CrackBrowser, didLoadFavicon image: NSImage, forURL iconURL: String) {
        if let id = localID(of: browser) { localContents[id]?.favicon = image }
        if self.browser === browser { favicon = image }
        if privateSessionID == nil, let key = FaviconCache.key(for: browser.currentURL) { app.favicons.store(image, forKey: key) }
    }

    func browser(_ browser: CrackBrowser, didReportThemeColor hex: String) {
        if let id = localID(of: browser) { localContents[id]?.themeColor = hex }
        if self.browser === browser { state.themeColor = hex }
    }
    /// The page window trails the shell during a fast resize; the gap shows the page's colour.
    func browser(_ browser: CrackBrowser, didReportBackgroundColor hex: String) {
        guard self.browser === browser else { return }
        shell.page.layer?.backgroundColor = NSColor(Color(hex: hex)).cgColor
    }
    func browser(_ browser: CrackBrowser, didChangeStatusMessage message: String) {
        guard self.browser === browser, store.settings.showStatusBar,
              let parent = browser.hostWindow ?? window else { linkStatus.hideImmediately(); return }
        linkStatus.update(status: message, sourceView: shell.page, parentWindow: parent,
                          treatment: .littleCrack, policy: store.settings.linkHoverPolicy, overlayColor: nil)
    }

    // Little windows never dock DevTools (CEF opens its own window for them).
    func browser(_ browser: CrackBrowser, devToolsPageBounds bounds: NSRect) {}
    func browser(_ browser: CrackBrowser, devToolsDocked docked: Bool) {}
    func browser(_ browser: CrackBrowser, didChangeFullscreen fullscreen: Bool) {
        guard let window else { return }
        if fullscreen != window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
    }

    func browser(_ browser: CrackBrowser, handleLinkNavigation navigation: CrackLinkNavigation) -> Bool {
        recordLinkAdmission(navigation, sourceID: localID(of: browser))
        if IncognitoLinkOpening.handle(navigation) { return true }
        if navigation.url.hasPrefix("crack://") {
            if let url = URL(string: navigation.url) { app.handleInternalURL(url) }
            return true
        }
        if !navigation.newContent && (!navigation.mainFrame || navigation.ownerInitiated || navigation.redirect) { return false }
        return openLinkNavigation(browser, navigation: navigation, popup: false).handled
    }

    func browser(_ browser: CrackBrowser, popupHostForLinkNavigation navigation: CrackLinkNavigation) -> CrackBrowser? {
        recordLinkAdmission(navigation, sourceID: localID(of: browser))
        if IncognitoLinkOpening.handle(navigation) { return nil }
        return openLinkNavigation(browser, navigation: navigation, popup: true).host
    }

    private func recordLinkAdmission(_ navigation: CrackLinkNavigation, sourceID: UUID?) {
        LinkNavigationDiagnostics.recordAdmission(navigation, sourceKind: "little", sourceID: sourceID,
            logicalProfileID: profileID, engineProfileID: engineProfileID)
    }

    private func openLinkNavigation(_ browser: CrackBrowser, navigation: CrackLinkNavigation,
                                    popup: Bool) -> (handled: Bool, host: CrackBrowser?) {
        guard let sourceID = localID(of: browser), let source = localContents[sourceID],
              !promoted, !closingWindow, !browser.isClosed else { return (true, nil) }
        guard let scheme = URL(string: navigation.url)?.scheme?.lowercased(),
              ["http", "https", "file"].contains(scheme),
              let input = LinkNavigationAdapter.input(navigation, sourceContext: .today,
                currentURL: browser.visibleURL,
                savedURL: nil, sourceInSplit: false, authenticationUnlocked: source.authenticationLock.isUnlocked,
                hasActivePeek: false, windowKind: .little, settings: store.settings) else { return (false, nil) }
        let plan = LinkInternalRoutingPolicy.resolve(input, settings: store.settings,
            currentSpaceID: routingSpace.id, orderedSpaces: [routingSpace],
            applicationSpaceIDs: store.linkRoutingApplicationSpaceIDs)
        let outcome = plan.outcome
        LinkNavigationDiagnostics.record(navigation, sourceID: sourceID, input: input, outcome: outcome)
        if plan.hasExplicitOwnerRoute {
            if outcome == .open(.littleWindow) {
                let targetProfile = plan.littleProfileID ?? store.focusedProfileID
                guard store.profile(targetProfile) != nil else { return (true, nil) }
                // The delegate URL payload creates fresh content. The nil
                // Profile fallback retains the standard-window owner used by
                // the existing Little factory's last-used-profile boundary.
                let little = app.makeLittleWindow(url: navigation.url, ownerStore: store,
                    profileID: targetProfile, privateSessionID: privateSessionID)
                little.show()
                return (true, nil)
            }
            // The native owning container is local to Little. Do not turn a
            // foreign Space insertion failure into a regular main window.
            guard plan.destinationSpaceID == routingSpace.id else { return (true, nil) }
        }
        switch outcome {
        case .open(.currentTab):
            guard navigation.newContent else { return (false, nil) }
            // A request with a body loads as that request in this page.
            if popup && navigation.carriesRequestBody { return (true, browser) }
            // CEF cannot adopt a popup into an existing browser. Navigate the
            // current Little content and cancel creation of the spare popup.
            browser.loadURL(navigation.url)
            return (true, nil)
        case .open(.newForegroundTab), .open(.newBackgroundTab):
            let background = outcome == .open(.newBackgroundTab)
            let child = createLocalContent(url: navigation.url, sourceID: sourceID,
                popup: popup, background: background)
            return (true, popup ? child : nil)
        case .open(.newWindow):
            // Native Little always requests a standard window here. Crack also
            // permits private Little owners; keep that transport-only state
            // private rather than storing its URL in the shared normal model.
            return (true, app.openLinkWindow(url: navigation.url, popup: false, incognito: privateSessionID != nil))
        case .open(.littleWindow), .open(.splitView):
            // Explicit Little creates a different Little owner. Little Split's
            // complete pane presentation remains a separately recorded gap;
            // retain its existing fallback without fabricating a main tab.
            if popup {
                let little = app.makeLittleWindow(url: nil, ownerStore: store, profileID: profileID,
                    privateSessionID: privateSessionID, engineProfileID: engineProfileID)
                little.state.url = navigation.url
                little.show(pendingNativePopup: true)
                return (true, little.browser)
            }
            app.openLittleWindow(url: navigation.url, ownerStore: store, profileID: profileID,
                privateSessionID: privateSessionID, engineProfileID: engineProfileID)
            return (true, nil)
        case .open(.ignore): return (true, nil)
        default: return (false, nil)
        }
    }

    /// The compatibility callback uses the same ordinary local create-tab path.
    func browser(_ browser: CrackBrowser, requestsNewTabWithURL url: String, inBackground background: Bool) {
        if url.hasPrefix("crack://") { if let u = URL(string: url) { app.handleInternalURL(u) }; return }
        guard let sourceID = localID(of: browser) else { return }
        createLocalContent(url: url, sourceID: sourceID, popup: false, background: background)
    }

    func browser(_ browser: CrackBrowser, popupHostForURL url: String, inBackground background: Bool) -> CrackBrowser? {
        if url.hasPrefix("crack://") { if let u = URL(string: url) { app.handleInternalURL(u) }; return nil }
        guard let sourceID = localID(of: browser) else { return nil }
        return createLocalContent(url: url, sourceID: sourceID, popup: true, background: background)
    }

    func devToolsHostView(for browser: CrackBrowser) -> NSView? { nil }
    func browser(_ browser: CrackBrowser, didCreateDevToolsView view: NSView) {}
    func browserDidCloseDevTools(_ browser: CrackBrowser) {}
    func browser(_ browser: CrackBrowser, didAcknowledgeKeyEvent event: NSEvent, type: Int,
                 consumed: Bool, fromDebugger: Bool, focusedEditableField editable: Bool) {
        guard let window else { return }
        app.handleAcknowledgedKey(event, type: type, consumed: consumed, fromDebugger: fromDebugger,
                                  ownerWindow: window, contentAnchor: browser.containerView, theme: store.focusedSpace.theme)
    }
    func browser(_ browser: CrackBrowser, handleKeyEvent event: NSEvent) -> Bool { app.handleReservedKey(event) }
    func browser(_ browser: CrackBrowser, handleUnhandledKeyEvent event: NSEvent) -> Bool { app.handleUnhandledKey(event) }
    func browser(_ browser: CrackBrowser, didUpdateDownload download: CrackDownloadInfo) {
        if let privateSessionID {
            if let owner = app.mainWindows.last(where: { $0.privateSessionID?.uuidString == privateSessionID }) {
                owner.browserManager(download: download, profileID: profileID)
            } else {
                _ = app.downloads.update(download, profileID: profileID, isIncognito: true)
            }
        } else if let target = app.mainWindows.first(where: { !$0.isIncognito && $0.store === store })
            ?? app.mainWindows.first(where: { !$0.isIncognito }) {
            target.browserManager(download: download, profileID: profileID)
        } else {
            _ = app.downloads.update(download, profileID: profileID)
        }
    }

    func browser(_ browser: CrackBrowser, requestsSitePermission request: CrackSitePermissionRequest) {
        guard localID(of: browser) != nil, !closingWindow else { request.respond(.dismiss); return }
        SitePermissionPresenter.shared.enqueue(request, for: browser) { [weak self, weak browser] in
            guard let self, let browser, self.browser === browser, !self.closingWindow else { return nil }
            return .init(view: self.shell.toolbarHost, rect: self.shell.toolbarHost.bounds,
                         dark: self.store.focusedSpace.theme.palette.isDark,
                         pageTitle: browser.currentTitle, compact: true)
        }
    }

    func browser(_ browser: CrackBrowser, didCloseSitePermission request: CrackSitePermissionRequest) {
        SitePermissionPresenter.shared.engineClosed(request, for: browser)
    }

    func browserDidReceiveFocus(_ browser: CrackBrowser) {}

    func browser(_ browser: CrackBrowser, requestsNativeDialog request: CrackNativeDialogRequest) {
        guard localID(of: browser) != nil, !closingWindow else { NativeBrowserDialogRouter.dismissUnpresented(request); return }
        NativeBrowserDialogRouter.shared.present(request, for: browser, in: window)
    }

    func browser(_ browser: CrackBrowser, didCancelNativeDialog request: CrackNativeDialogRequest) {
        NativeBrowserDialogRouter.shared.cancel(request, for: browser)
    }

    func browser(_ browser: CrackBrowser, requestsHTTPAuthentication request: CrackHTTPAuthenticationRequest) {
        guard localID(of: browser) != nil, !closingWindow else { request.cancel(); return }
        NativeHTTPAuthenticationDialogs.shared.present(request, for: browser, in: window)
    }

    func browserWillResetHTTPAuthentication(_ browser: CrackBrowser) {
        NativeHTTPAuthenticationDialogs.shared.reset(for: browser)
    }

    func browser(_ browser: CrackBrowser, requestsJavaScriptDialog kind: CrackJavaScriptDialogKind,
                 origin: String, message: String, defaultText: String,
                 completion: @escaping (Bool, String?) -> Void) {
        guard localID(of: browser) != nil, !closingWindow else { completion(false, nil); return }
        NativeJavaScriptDialogs.shared.present(kind: kind, title: origin, message: message,
            defaultText: defaultText, for: browser, in: window, completion: completion)
    }

    func browserWillResetJavaScriptDialogs(_ browser: CrackBrowser) {
        NativeJavaScriptDialogs.shared.reset(for: browser)
    }

    func browser(_ browser: CrackBrowser, requestsExternalProtocolLaunch request: CrackExternalProtocolRequest) {
        guard localID(of: browser) != nil, !closingWindow else { _ = request.respond(.cancel); return }
        ExternalProtocolPrompts.shared.present(request, in: window)
    }

    func browser(_ browser: CrackBrowser, didWithdrawExternalProtocolLaunch request: CrackExternalProtocolRequest) {
        ExternalProtocolPrompts.shared.withdraw(request)
    }

    func browserShouldHandleBeforeUnloadConfirmation(_ browser: CrackBrowser) -> Bool {
        closeRequests.ticket(for: ObjectIdentifier(browser)) != nil
    }

    func browser(_ browser: CrackBrowser, requestsBeforeUnloadConfirmation isReload: Bool,
                 completion: @escaping (Bool) -> Void) {
        let identity = ObjectIdentifier(browser)
        let ticket = closeRequests.ticket(for: identity)
        // Before a quit the page is asked without a close of its own.
        let quitting = ticket == nil && CrackCEFRuntime.isAskingPagesBeforeTermination()
        guard let id = localID(of: browser), ticket?.tabID == id || quitting, let window, !closingWindow else {
            completion(false)
            if let ticket { closeRequests.take(ticket)?(false) }
            return
        }
        // The question has to be seen to be answered.
        if quitting { window.makeKeyAndOrderFront(nil) }
        let alert = NativeJavaScriptDialogs.confirmationAlert(
            title: isReload ? "Reload this page?" : "Leave this page?",
            message: "Changes you made may not be saved.")
        alert.beginSheetModal(for: window) { [weak self, weak browser] response in
            guard let self, let browser, self.localContents[id]?.browser === browser,
                  self.closeRequests.ticket(for: identity) == ticket else { completion(false); return }
            let leave = response.rawValue == 1
            completion(leave)
            if !leave, let ticket { self.closeRequests.take(ticket)?(false) }
        }
    }

    func browserDidClose(_ browser: CrackBrowser) {
        browser.containerView.removeFromSuperview()
        guard let id = localID(of: browser) else { return }
        localContents[id] = nil
        let identity = ObjectIdentifier(browser)
        let closeCompletion = closeRequests.ticket(for: identity).flatMap { closeRequests.take($0) }
        if let closeCompletion { closeCompletion(true); return }
        if closingWindow {
            if localContents.isEmpty { self.browser = nil; app.removeLittleWindow(self) }
            return
        }
        guard self.browser === browser else {
            localSidebar.archiveTab(id, reason: .manual, retainingInArchive: false)
            return
        }
        self.browser = nil
        if let window, window.isVisible {
            // The page closed itself (window.close()); the window goes with it.
            archivePage()
            window.close()
        }
        app.removeLittleWindow(self)
    }

    #if CRACK_SIDEBAR_LAB
    var testingLocalContentIDs: Set<UUID> { Set(localContents.keys) }
    func testingLocalBrowser(for id: UUID) -> CrackBrowser? { localContents[id]?.browser }
    #endif
}

/// The full-window theme sits behind the toolbar and page, preserving the native
/// background renderer's coordinate space.
private struct LittleWindowBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        // Invalidate the default-theme renderer when the application appearance changes.
        let _ = colorScheme
        SpaceCreationDefaults.theme().managedSpaceBackground
    }
}

// MARK: - SwiftUI

/// The strip: search pill with puzzle + link icons, split "Open in <Space> ⌘O | ⌄".
struct LittleToolbar: View {
    let state: LittleWindowState
    let actions: LittleWindowActions
    let commandBar: CommandBarController
    let profileName: String
    @Environment(SidebarStore.self) private var store
    @Environment(KeyBindingRegistry.self) private var bindings
    private var hoverPill: Bool { state.hover == .pill }
    private var hoverOpen: Bool { state.hover == .open }
    private var hoverChevron: Bool { state.hover == .chevron }

    private var human: String { URL(string: state.url)?.host ?? SuggestionEngine.humanURL(state.url) }
    private var targetSpace: Space { store.space(state.targetSpaceID) ?? store.focusedSpace }

    private func tooltip(_ title: String, shortcut: Shortcut? = nil) -> SidebarTooltipContent? {
        guard !state.popupOpen, !commandBar.isOpen else { return nil }
        let palette = LittlePalette.palette
        return SidebarTooltipContent(title: title, foreground: NSColor(palette.foregroundPrimary), isDark: palette.isDark,
            keys: shortcut?.tooltipKeys ?? [], theme: palette.arcTooltipTheme)
    }

    var body: some View {
        HStack(spacing: LittleMetrics.pillGap) {
            pill
            openIn
        }
        .padding(.leading, LittleMetrics.pillLeft)
        .padding(.trailing, LittleMetrics.rightMargin)
        .frame(height: LittleMetrics.barHeight)
        .frame(maxWidth: .infinity)
        .ignoresSafeArea()
    }

    private var pill: some View {
        ZStack {
            Button { actions.openCommandBar() } label: {
                HStack(spacing: 0) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(LittlePalette.icon)
                        .opacity(state.canGoBack ? 0 : 1)
                        .frame(width: 34, alignment: .center)
                    Spacer(minLength: 0)
                }
                .overlay {
                    Text(state.url.isEmpty ? "" : human)
                        .font(.system(size: 13))
                        .foregroundStyle(LittlePalette.urlText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 80)
                }
                .frame(maxWidth: .infinity)
                .frame(height: LittleMetrics.controlHeight)
                .contentShape(Rectangle())
            }.focusable(false)
            .buttonStyle(.plain)
            HStack(spacing: 5) {
                if state.canGoBack {
                    LittleIcon(symbol: "chevron.left", size: 13) { actions.goBack() }
                        .accessibilityLabel("Back")
                }
                Spacer(minLength: 0)
                if !profileName.isEmpty {
                    Text(profileName).font(.system(size: 11)).foregroundStyle(LittlePalette.icon)
                        .lineLimit(1).accessibilityLabel("Profile: \(profileName)")
                }
                LittleIcon(symbol: "puzzlepiece.extension", size: 15, hover: state.hover == .puzzle) {}
                    .disabled(true) // No Little-window extension UI is implemented.
                    .accessibilityLabel("Extensions")
                    .arcTooltip(tooltip("Extensions"), anchor: .bottom)
                LittleIcon(symbol: "link", size: 14, hover: state.hover == .link) { actions.copyURL() }
                    .disabled(state.url.isEmpty)
                    .accessibilityLabel("Copy URL")
                    .arcTooltip(tooltip("Copy URL", shortcut: bindings.validShortcut(for: "copyURL")), anchor: .bottom)
            }
            .padding(.trailing, 2)
        }
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hoverPill ? LittlePalette.pillHover : LittlePalette.pill))
        .arcTooltip(state.hover == .pill ? tooltip(state.url) : nil, anchor: .bottom)
    }

    private var openIn: some View {
        let space = targetSpace
        return HStack(spacing: 0) {
            Button { actions.promote(nil) } label: {
                HStack(spacing: 0) {
                    (Text("Open in ").font(.system(size: 13, weight: .medium)).foregroundStyle(LittlePalette.label)
                        + Text(space.title).font(.system(size: 13, weight: .bold)).foregroundStyle(LittlePalette.spaceName(space.theme)))
                        .lineLimit(1)
                    if let shortcut = bindings.validShortcut(for: "promoteLittleWindow") {
                        Text(shortcut.display)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(LittlePalette.badgeText)
                            .padding(.horizontal, 5)
                            .frame(height: 16)
                            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(LittlePalette.badge))
                            .padding(.leading, 6)
                    }
                }
                .padding(.leading, 10)
                .padding(.trailing, 8)
                .frame(height: LittleMetrics.controlHeight)
                .background(hoverOpen ? LittlePalette.buttonHover : .clear)
                .contentShape(Rectangle())
            }.focusable(false)
            .buttonStyle(.plain)
            .disabled(state.url.isEmpty)
            .arcTooltip(tooltip("Open this page in \(space.title) as a tab",
                                shortcut: bindings.validShortcut(for: "promoteLittleWindow")))
            Rectangle().fill(LittlePalette.buttonBorder).frame(width: 1, height: LittleMetrics.controlHeight)
            Button { actions.togglePopup() } label: {
                Image(systemName: state.popupOpen ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(LittlePalette.label)
                    .frame(width: LittleMetrics.chevronWidth, height: LittleMetrics.controlHeight)
                    .background(hoverChevron ? LittlePalette.buttonHover : .clear)
                    .contentShape(Rectangle())
            }.focusable(false)
            .buttonStyle(.plain)
            .disabled(state.url.isEmpty || store.orderedSpaces.count <= 1)
            .accessibilityLabel("More Spaces")
            .arcTooltip(tooltip("More Spaces"))
        }
        .background(LittlePalette.button)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(LittlePalette.buttonBorder, lineWidth: 1))
        .fixedSize()
        .background(GeometryReader { g in
            Color.clear
                .onAppear { state.openButtonWidth = g.size.width }
                .onChange(of: g.size.width) { _, w in state.openButtonWidth = w }
        })
    }
}

/// Icon in the pill: 26pt hover square, brighter glyph.
struct LittleIcon: View {
    let symbol: String
    let size: CGFloat
    var hover = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .regular))
                .foregroundStyle(hover ? LittlePalette.iconHot : LittlePalette.icon)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hover ? LittlePalette.iconHover : .clear))
                .contentShape(Rectangle())
        }.focusable(false)
        .buttonStyle(.plain)
    }
}

/// Full destination list, including destinations below the visible viewport.
struct LittleSpacesPopup: View {
    let state: LittleWindowState
    let onPick: (UUID) -> Void
    let onClose: () -> Void
    @Environment(SidebarStore.self) private var store
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool

    private var spaces: [Space] {
        LittleSpacesMenu.list(store.orderedSpaces, targetID: state.targetSpaceID, query: query, id: \.id, title: \.title)
    }

    var body: some View {
        let list = spaces
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium)).foregroundStyle(LittlePalette.icon)
                TextField("Search Spaces…", text: $query)
                    .textFieldStyle(.plain).font(.system(size: 13)).focused($focused)
                    .onSubmit { if list.indices.contains(selected) { onPick(list[selected].id) } }
                    .onExitCommand { onClose() }
                    .onMoveCommand { dir in
                        guard !list.isEmpty else { return }
                        if dir == .down { selected = (selected + 1) % list.count }
                        if dir == .up { selected = (selected - 1 + list.count) % list.count }
                    }
                Button(action: onClose) {
                    Image(systemName: "chevron.up").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(LittlePalette.label).frame(width: 28, height: 28)
                }.buttonStyle(.plain).focusable(false).accessibilityLabel("Close Spaces")
            }
            .padding(.horizontal, 10)
            .frame(height: LittleMetrics.popupHeaderHeight)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, space in
                            Button { onPick(space.id) } label: {
                                HStack(spacing: 10) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(space.theme.palette.commandHighlight)
                                        SidebarCustomIconView(icon: space.displayIcon, size: 16)
                                    }.frame(width: 26, height: 26)
                                    Text(space.title).font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(LittlePalette.text).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10).frame(height: LittleMetrics.popupRowHeight)
                                .background(i == selected ? LittlePalette.buttonHover : .clear)
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain).focusable(false).id(space.id)
                                .onHover { if $0 { selected = i } }
                        }
                    }
                }
                .onChange(of: selected) { _, index in
                    if list.indices.contains(index) { proxy.scrollTo(list[index].id) }
                }
            }
        }
        .frame(width: LittleMetrics.popupWidth)
        .background(LittlePalette.button)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(LittlePalette.buttonBorder, lineWidth: 1))
        .onAppear { focused = true }
        .onChange(of: query) { _, _ in selected = 0 }
    }
}
