import AppKit
import CrackCEF
import SwiftUI

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, BrowserManagerDelegate {
    unowned let app: AppDelegate
    let store: SidebarStore
    let scriptID: UUID
    /// The incognito browsing session this window's pages use. Arc's incognito
    /// windows of one profile share one off-the-record browser context, so the
    /// session belongs to the profile, not to the window.
    let privateSessionID: UUID?
    var isIncognito: Bool { privateSessionID != nil }
    let suggestionEngine: SuggestionEngine
    private(set) var closed = false
    private(set) var peek: PeekController?
    /// ModalV2 stores a separate live document for each sidebar source ID.
    /// Only the focused source's card is currently attached to this window.
    private var peeksBySource: [UUID: PeekController] = [:]
    private(set) var splitDropController: ContentDropController?
    var pendingContentSplit: PendingContentSplit?
    let sidebarUI = SidebarUIState()
    let sidebarActions = SidebarActions()
    var downloads: DownloadCenter { app.downloads }
    /// Arc WindowContent.findInPageState, one per content (tab).
    private(set) var findStates: [UUID: FindInPageState] = [:]
    /// Window content reparenting (MainWindowController+ContentReparenting).
    var contentHandoff = WindowContentHandoffState()
    let findView = FindInPageView()
    private let linkStatus = LinkHoverStatusPresenter()
    private(set) var tabSwitcher: TabSwitcherController?
    private let tabSwitcherSnapshots = TabSwitcherSnapshots()
    private var tabSwitcherToken: UUID?
    private var tabSwitcherProfileID: UUID?
    private var tabSwitcherCandidates: [TabSwitcherCandidate] = []
    private var tabSwitcherOriginalCurrentRowID: UUID?
    private var tabSwitcherExcludedIDs = Set<UUID>()
    private var tabSwitcherActivityTimer: WindowRecencyClock?
    private var tabSwitcherClosingRows = Set<UUID>()
    /// Sidebar items whose pages were asked to close and have not all answered.
    private var itemsClosingAfterPages = Set<UUID>()
    private var tabSwitcherArchiveObserver: UUID?
    @MainActor private final class BeforeUnloadRequest {
        let tabID: UUID
        let isReload: Bool
        /// Asked before the app quits rather than before the tab closes.
        let beforeQuit: Bool
        private let completion: (Bool) -> Void
        private var completed = false
        init(tabID: UUID, isReload: Bool, beforeQuit: Bool, completion: @escaping (Bool) -> Void) {
            self.tabID = tabID; self.isReload = isReload; self.beforeQuit = beforeQuit; self.completion = completion
        }
        func finish(_ leave: Bool) {
            guard !completed else { return }
            completed = true
            completion(leave)
        }
    }
    private var beforeUnloadQueue: [BeforeUnloadRequest] = []
    private var activeBeforeUnloadRequest: BeforeUnloadRequest?
    private var beforeUnloadAlert: NSAlert?
    let commandBar: CommandBarController
    private(set) var browsers: BrowserManager!
    private(set) var shell: ShellView!
    private var commandPanel: CommandBarPanel!
    private var commandHost: NSHostingView<AnyView>!
    private var spaceEditor: NSWindow?
    private var importWindow: ImportWindowController?
    private var spaceSwiper: WindowSpaceSwipeController?
    private var childClickMonitor: Any?
    private var peekBlockedMouseButtons = Set<Int>()
    /// Reveal Current Tab's sidebar keyboard navigation (toolbar hidden).
    private let sidebarKeyboard = SidebarKeyboardNavigationView()
    private(set) var isSidebarKeyboardNavigating = false
    private var sidebarKeyboardMouseMonitor: Any?
    private var webContentWindowDrag: WebContentWindowDrag?
    private var windowFamilyObservers: [NSObjectProtocol] = []
    /// The window's fullscreen state, kept per window as in Arc (nil: windowed).
    private(set) var fullscreenState: WindowFullscreenState?
    private var lastSidebarVisible = true
    private var lastSidebarWidth: CGFloat = 0
    /// The sidebar resize drag in progress and the width it last produced
    /// (zero while it previews the hidden sidebar).
    private var sidebarResize: SidebarResizeGesture?
    private var sidebarResizeWidth: CGFloat = 0
    private var commandBarFocusGeneration = UUID()
    private var commandBarOpenedAt = Date.distantPast
    private var commandObserving = false
    private var librarySection: LibrarySection?
    private var libraryPagingSection: LibrarySection = .spaces
    private var libraryPagingHost: NSHostingView<AnyView>?
    private let libraryNameEditing = ManagedSpaceNameEditing()
    private var spaceCreationMovingItems: [UUID] = []
    private var committingSpaceCreation = false
    private var spaceSwipeFeedbackView: SpaceSwipeEdgeFeedbackView?
    private var librarySelection: (space: UUID, tab: UUID?)?
    private var focusAfterLibraryClose = false
    var isLibraryVisible: Bool { librarySection != nil || shell?.libraryVisible == true }

    var currentBrowser: CrackBrowser? {
        guard !isLibraryVisible, !isSpaceCreationSelected else { return nil }
        if let peek { return peek.browser }
        guard let id = store.selectedTabID, store.item(id)?.isEmptyTab == false,
              store.visiblePaneTabIDs(in: store.focusedSpaceID).contains(id) else { return nil }
        return browsers?.runtime(for: id)?.browser
    }

    func contentCommandState(for paneID: UUID? = nil) -> BrowserContentCommandState {
        guard !isLibraryVisible, !isSpaceCreationSelected else { return .init() }
        if paneID == nil, let peek { return peek.contentCommandState }
        guard let id = paneID ?? store.selectedTabID, let item = store.item(id),
              item.tab != nil, !item.isEmptyTab,
              store.visiblePaneTabIDs(in: store.focusedSpaceID).contains(id) else { return .init() }
        let browser = browsers?.runtime(for: id)?.browser
        return .init(hasWebContent: true,
                     hasLiveBrowser: browser?.isCreated == true && browser?.isClosed == false,
                     url: browser?.visibleURL ?? item.tab?.url,
                     isLoading: browser?.isLoading ?? false,
                     canGoBack: browser?.canGoBack == true || store.canReturnToLinkReferrer(for: id),
                     canGoForward: browser?.canGoForward ?? false,
                     zoomFactor: BrowserZoom.factor(forCEFLevel: browser?.zoomLevel() ?? 0),
                     canFindNext: findStates[id].map { !$0.text.isEmpty && id == findContentID } ?? false,
                     canPictureInPicture: browser?.isInPictureInPicture == true
                         || browsers?.runtime(for: id)?.mediaSession.state.supports(10) == true)
    }

    /// Feed the same addressed content snapshot to observable controls. Menus
    /// pull a fresh snapshot; they do not depend on a previous SwiftUI update.
    func contentCommandStateDidChange() { syncSidebarUI() }
    private var pendingReferrerBack = Set<UUID>()
    private var pendingHistoryClones = Set<ObjectIdentifier>()

    @MainActor private enum HistoryDirection {
        case back, forward

        func targetURL(in browser: CrackBrowser) -> String? {
            switch self {
            case .back: return browser.backNavigationURL()
            case .forward: return browser.forwardNavigationURL()
            }
        }

        func navigate(_ browser: CrackBrowser) {
            switch self {
            case .back: browser.goBack()
            case .forward: browser.goForward()
            }
        }
    }

    /// Arc combines real page history with the current temporary tab's
    /// referrer capability. Structural parent and close-selection fallback
    /// fields are deliberately not substituted for the saved link source.
    func canNavigateBack(for tabID: UUID? = nil) -> Bool {
        if tabID == nil, let peek { return peek.browser?.canGoBack == true }
        guard let id = tabID ?? browsers.visibleTabID,
              let browser = browsers.runtime(for: id)?.browser else { return false }
        return browser.canGoBack || store.canReturnToLinkReferrer(for: id)
    }

    func navigateBack(for tabID: UUID? = nil) {
        if tabID == nil, let peek {
            if let browser = peek.browser { navigateRealHistory(browser, direction: .back, tabID: nil, peekController: peek) }
            return
        }
        guard let id = tabID ?? browsers.visibleTabID,
              let browser = browsers.runtime(for: id)?.browser else { return }
        if browser.canGoBack { navigateRealHistory(browser, direction: .back, tabID: id); return }
        guard store.canReturnToLinkReferrer(for: id),
              let sourceID = store.linkReferrerBackTarget(for: id),
              pendingReferrerBack.insert(id).inserted else { return }
        // CEF owns beforeunload. Wait for actual engine close acceptance;
        // cancelling the prompt must retain both the model and the source.
        browsers.requestCloseForTab(id) { [weak self] accepted in
            guard let self else { return }
            self.pendingReferrerBack.remove(id)
            if accepted, !self.closed {
                _ = self.store.commitLinkReferrerBackClose(closing: id, referrerID: sourceID,
                                                         retainingInArchive: !self.isIncognito)
            }
            self.browsers.deferredRuntimeIDs.remove(id)
            guard !self.closed else { return }
            self.refresh()
            if NSApp.isActive { self.focusVisiblePageIfBrowsing() }
        }
    }

    func navigateForward(for tabID: UUID? = nil) {
        if tabID == nil, let peek {
            if let browser = peek.browser { navigateRealHistory(browser, direction: .forward, tabID: nil, peekController: peek) }
            return
        }
        guard let id = tabID ?? browsers.visibleTabID,
              let browser = browsers.runtime(for: id)?.browser else { return }
        navigateRealHistory(browser, direction: .forward, tabID: id)
    }

    private func navigateRealHistory(_ browser: CrackBrowser, direction: HistoryDirection,
                                     tabID: UUID?, peekController: PeekController? = nil) {
        guard !browser.isClosed,
              let targetString = direction.targetURL(in: browser), let target = URL(string: targetString) else {
            if !browser.isClosed { direction.navigate(browser) }
            return
        }
        // SharedWindow classifies the focused Frame, including a Peek Frame.
        // Its history route never applies didCreate's automatic Peek phase.
        let input: CrackLinkNavigationPolicy.Input
        let sourceLogicalProfile: UUID
        let sourceEngineProfile: UUID
        if let tabID, let runtime = browsers.runtime(for: tabID), runtime.browser === browser {
            sourceLogicalProfile = runtime.profileID
            sourceEngineProfile = runtime.engineProfileID
            input = CrackLinkNavigationPolicy.Input(phase: .navigationAction, disposition: .currentTab,
                targetURL: target, sourceContext: LinkNavigationAdapter.sourceContext(tabID, store: store),
                currentURL: browser.visibleURL.flatMap(URL.init(string:)),
                savedPinnedURL: (store.item(tabID)?.tab?.savedURL).flatMap(URL.init(string:)),
                sourceIsInSplitView: store.splitContaining(tabID) != nil,
                authenticationFlowIsUnlocked: runtime.linkAuthenticationLock.isUnlocked,
                hasActivePeek: peek != nil, targetIsNativeURL: target.scheme?.lowercased() == "crack",
                preferences: .init(modalEnabled: store.settings.modalEnabled,
                    disableShiftClickToOpenLinksInModal: store.settings.disableShiftClickToOpenLinksInModal,
                    optionCommandClickLittleArcEntryPointEnabled: store.settings.optionCommandClickLittleArcEntryPointEnabled))
        } else if let peekController,
                  let peekInput = peekController.historyNavigationInput(browser, targetURL: target) {
            sourceLogicalProfile = peekController.session.profileID
            sourceEngineProfile = peekController.engineProfileID
            input = peekInput
        } else { return }
        switch LinkInternalRoutingPolicy.resolveHistory(input, settings: store.settings,
            currentSpaceID: store.focusedSpaceID, orderedSpaces: store.orderedSpaces) {
        case .navigate: direction.navigate(browser)
        case .createNewTab(let destination):
            cloneHistory(browser, direction: direction, tabID: tabID, peekController: peekController,
                         sourceLogicalProfile: sourceLogicalProfile, sourceEngineProfile: sourceEngineProfile,
                         targetURL: targetString, destinationSpaceID: destination)
        case .createNewTabInLittleWindow(let profileID):
            guard profileID == nil || store.profile(profileID!) != nil else { return }
            app.openLittleWindow(url: targetString, ownerStore: store, profileID: profileID,
                privateSessionID: privateSessionID?.uuidString)
        }
    }

    private func cloneHistory(_ browser: CrackBrowser, direction: HistoryDirection, tabID: UUID?,
                              peekController: PeekController?, sourceLogicalProfile: UUID, sourceEngineProfile: UUID,
                              targetURL: String, destinationSpaceID: UUID) {
        // Arc clones the live source context, then binds that Frame to the
        // destination's logical Profile. Do not use ordinary strict adoption.
        guard let destinationProfile = store.space(destinationSpaceID)?.profileID,
              browser.profileCachePath == AppPaths.chromiumCache(for: sourceEngineProfile).standardizedFileURL.path,
              browser.privateSessionID == privateSessionID?.uuidString else {
            NSLog("Crack history clone has no valid source engine context or destination")
            return
        }
        let sourceIdentity = ObjectIdentifier(browser)
        guard pendingHistoryClones.insert(sourceIdentity).inserted else { return }
        browser.cloneForHistory(frame: browser.containerView.bounds) { [weak self, weak browser, weak peekController] clone, error in
            guard let self else { clone?.close(); return }
            self.pendingHistoryClones.remove(sourceIdentity)
            guard let browser, !browser.isClosed, !self.closed,
                  direction.targetURL(in: browser) == targetURL,
                  self.store.space(destinationSpaceID)?.profileID == destinationProfile else { clone?.close(); return }
            if let tabID {
                guard self.browsers.runtime(for: tabID)?.browser === browser,
                      self.browsers.runtime(for: tabID)?.profileID == sourceLogicalProfile,
                      self.browsers.runtime(for: tabID)?.engineProfileID == sourceEngineProfile,
                      self.store.profileID(for: tabID) == sourceLogicalProfile,
                      self.store.item(tabID)?.isTab == true else { clone?.close(); return }
            } else {
                guard peekController?.isHistorySource(browser) == true,
                      peekController?.session.profileID == sourceLogicalProfile,
                      peekController?.engineProfileID == sourceEngineProfile else { clone?.close(); return }
            }
            guard let clone else {
                NSLog("Crack history clone failed: %@", error ?? "No native cloned browser")
                return
            }
            // Validate the clone's own controller entry and immutable context
            // before creating a model item. A source check alone cannot prove
            // that the asynchronous native clone retained the same history.
            guard !clone.isClosed, direction.targetURL(in: clone) == targetURL,
                  clone.profileCachePath == AppPaths.chromiumCache(for: sourceEngineProfile).standardizedFileURL.path,
                  clone.privateSessionID == self.privateSessionID?.uuidString else {
                clone.close()
                return
            }
            // Clone -> create sidebar item -> move only the clone's history.
            // Register before selecting so refresh cannot create a URL-only
            // browser for the destination item in between these operations.
            let tab = self.store.createTab(url: clone.currentURL, title: clone.currentTitle,
                in: destinationSpaceID, select: false, referrerID: tabID)
            if let clonedRuntime = self.browsers.adoptHistoryClone(clone, for: tab.id, sourceProfileID: sourceEngineProfile),
               clonedRuntime.browser === clone {
                // Fresh Frame/WebContentState initializes URLlockState to
                // intrinsic; a native engine clone does not copy Swift state.
                self.store.selectTab(tab.id)
                direction.navigate(clone)
                self.browsers.show(tab.id, focus: true)
            }
        }
    }

    #if CRACK_SIDEBAR_LAB
    var testingTabSwitcherActivityTimer: WindowRecencyClock? { tabSwitcherActivityTimer }
    var testingBeforeUnloadAlert: NSAlert? { beforeUnloadAlert }
    var testingPendingReferrerBackIDs: Set<UUID> { pendingReferrerBack }
    #endif

    func showToast(_ content: CrackToastContent, activate: (() -> Void)? = nil) {
        guard let window else { return }
        let anchor = browsers.visibleTabID.flatMap { shell.card(for: $0)?.webArea } ?? shell.contentContainer
        app.showToast(content, ownerWindow: window, contentAnchor: anchor, theme: store.focusedSpace.theme, activate: activate)
    }

    /// A toast at the window's corner rather than over a page.
    func showWindowToast(_ content: CrackToastContent, activate: (() -> Void)? = nil) {
        guard let window else { return }
        app.showToast(content, ownerWindow: window, contentAnchor: shell.contentContainer,
                      theme: store.focusedSpace.theme, activate: activate, windowScoped: true)
    }

    /// The sidebar is neither anchored nor floating in view.
    var isSidebarPresentationHidden: Bool { !store.prefs.sidebarVisible && floatingSidebar?.isShown != true }

    /// Pin Tab and Unpin Tab. While the sidebar is out of view the result is
    /// named in a toast, with the Space's name.
    func togglePinnedSelection(fallbackItemID: UUID?) {
        let command = store.pinTabCommand(selectedIDs: sidebarUI.multiSelection, fallbackItemID: fallbackItemID)
        let spaceName = command?.itemIDs.first.flatMap { store.spaceID(ofItem: $0) }.flatMap { store.space($0)?.title }
        guard store.togglePinnedSelection(selectedIDs: sidebarUI.multiSelection, fallbackItemID: fallbackItemID,
                                          followActive: !isLibraryVisible),
              isSidebarPresentationHidden, let command, let spaceName, !spaceName.isEmpty else { return }
        showWindowToast(command.operation == .pin ? .tabPinned(toSpaceName: spaceName)
                                                  : .tabUnpinned(fromSpaceName: spaceName))
    }

    /// A command moved the current tab to a Space other than the one in view:
    /// a toast offers to go there. Clicking it shows that Space with the tab's
    /// row expanded and scrolled into view; the tab is not selected.
    private func showTabMovedToast(_ id: UUID) {
        showWindowToast(.clickToReveal(id, message: CrackToastContent.tabMovedMessage)) { [weak self] in
            guard let self, self.store.item(id) != nil else { return }
            self.store.revealCurrentSidebarItem(id)
            self.refresh()
        }
    }

    /// A Space created while the sidebar is out of view is announced. Clicking
    /// the toast shows the sidebar and that Space.
    private func showNewSpaceToastIfSidebarHidden(_ id: UUID) {
        guard isSidebarPresentationHidden else { return }
        showWindowToast(.newSpaceCreated(id)) { [weak self] in
            guard let self, self.store.space(id) != nil else { return }
            if self.isSidebarPresentationHidden { self.toggleSidebar() }
            if self.store.focusedSpaceID != id {
                self.store.focusSpace(id)
                self.refresh()
            }
        }
    }

    /// Restore a tab from the Archive and say where it went. Unselected, the
    /// toast adds "Click to view." Clicking the toast selects the restored
    /// tab, which also shows its Space when another one is in view.
    @discardableResult
    func restoreArchivedTab(_ id: UUID, select: Bool = true) -> SidebarItem? {
        guard let item = store.restoreArchived(id, select: select) else { return nil }
        if let location = store.spaceID(ofItem: item.id).flatMap({ store.space($0)?.title }), !location.isEmpty {
            showWindowToast(.tabUnarchived(item.id, location: location, isSelected: store.selectedTabID == item.id)) { [weak self] in
                // A tab closed again before the click is left alone. Selecting
                // it also leaves the Library, as any selection does.
                guard let self, self.store.item(item.id)?.isTab == true else { return }
                self.store.selectTab(item.id)
            }
        }
        return item
    }

    init(app: AppDelegate, store: SidebarStore, scriptID: UUID, privateSessionID: UUID? = nil) {
        self.app = app
        self.store = store
        self.scriptID = scriptID
        self.privateSessionID = privateSessionID
        suggestionEngine = SuggestionEngine(store: store, bindings: app.bindings)
        commandBar = CommandBarController(engine: suggestionEngine, store: store)
        let savedFrame = store.prefs.windowFrame.map { NSRectFromString($0) }
        let window = CrackWindow(contentRect: NSRect(origin: .zero, size: BrowserWindowPlacement.defaultSize),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                               backing: .buffered, defer: false)
        super.init(window: window)
        suggestionEngine.livePageURL = { [weak self] id in self?.browsers?.runtime(for: id)?.browser.currentURL }
        suggestionEngine.selectedSidebarItems = { [weak self] in self?.sidebarUI.multiSelection ?? [] }
        suggestionEngine.isCommandEnabled = { [weak self] id in
            guard let self else { return false }
            return self.app.isCommandEnabled(id, in: self)
        }
        window.delegate = self
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 640, height: 420)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.title = "Crack"
        // An incognito window takes no part in macOS window restoration and has
        // its own accessibility identifier prefix.
        window.isRestorable = privateSessionID == nil
        window.setAccessibilityIdentifier((privateSessionID == nil ? "bigBrowserWindow-" : "bigIncognitoBrowserWindow-")
                                          + scriptID.uuidString)
        window.onDidAppear = { [weak self] in self?.windowDidAppear() }
        window.onCancelOperation = { [weak self] in self?.performExit() }

        let palette = store.focusedSpace.theme.palette
        let env: (AnyView) -> AnyView = { v in
            AnyView(v.environment(store).environment(self.sidebarUI).environment(app.favicons).environment(app.bindings).environment(\.sidebarActions, self.sidebarActions))
        }
        shell = ShellView(frame: window.contentView!.bounds,
                          background: SpaceBackground(palette: palette, pager: SpacePager(store: store, ui: sidebarUI)),
                          sidebar: env(AnyView(SidebarRootView().environment(commandBar).environment(downloads))),
                          toolbar: env(AnyView(ContentToolbarView(palette: palette))),
                          placeholder: AnyView(EmptyContentView(space: store.focusedSpace)),
                          status: AnyView(EmptyView()),
                          find: findView)
        findView.onQueryUpdated = { [weak self] q in self?.findQueryUpdated(q) }
        findView.onNextResult = { [weak self] in self?.findNext(forward: true) }
        findView.onPreviousResult = { [weak self] in self?.findNext(forward: false) }
        findView.onDismiss = { [weak self] in self?.dismissFindInPage() }
        let sidebarMenu = SpaceActionsButton.Coordinator(store: store, spaceID: store.focusedSpaceID)
        sidebarMenu.sidebarUI = sidebarUI
        shell.sidebarHost.spaceMenuProvider = { [weak self] in
            // The incognito Space cannot be renamed, themed or given a profile.
            guard let self, !self.isIncognito else { return nil }
            sidebarMenu.spaceID = self.store.focusedSpaceID
            sidebarMenu.manageSpaces = self.sidebarActions.showArchive
            return sidebarMenu.makeMenu(from: self.shell.sidebarHost)
        }
        shell.sidebarWidth = CGFloat(store.prefs.sidebarWidth)
        shell.sidebarVisible = store.prefs.sidebarVisible
        shell.showToolbar = store.settings.showToolbar
        shell.developerToolbarPaneIDs = developerToolbarPaneIDs(in: store.visiblePaneTabIDs(in: store.focusedSpaceID))
        lastSidebarVisible = store.prefs.sidebarVisible
        window.trafficLightsHidden = !store.prefs.sidebarVisible
        lastSidebarWidth = CGFloat(store.prefs.sidebarWidth)
        window.contentView = shell
        window.backgroundColor = NSColor(palette.gradientColors.first ?? .gray)

        browsers = BrowserManager(store: store, favicons: app.favicons, container: shell.parkingView,
                                  privateSessionID: privateSessionID)
        browsers.delegate = self
        browsers.isHeldElsewhere = { [weak self] id in self?.liveHolder(of: id) != nil }
        browsers.onRuntimeSetChanged = { [weak self] in self?.reparentingRuntimeSetDidChange() }
        PictureInPictureChrome.shared.configure(positionData: app.rootStore.settings.pictureInPicturePosition) { [weak app] data in
            app?.rootStore.settings.pictureInPicturePosition = data
        }
        browsers.paneHost = { [weak self] id in self?.shell.card(for: id)?.webArea }
        shell.makeToolbar = { [weak self] id in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(ContentToolbarView(palette: self.store.focusedSpace.theme.palette, paneTabID: id)
                .environment(self.store).environment(self.sidebarUI).environment(app.favicons).environment(app.bindings).environment(\.sidebarActions, self.sidebarActions))
        }
        shell.onPaneResizeBegan = { [weak self] in
            guard let self else { return }
            self.resizingSplitID = self.store.selectedTabID.flatMap { self.store.splitContaining($0)?.id }
        }
        shell.onPaneResizeEnded = { [weak self] factors in
            guard let self else { return }
            let splitID = self.resizingSplitID
            self.resizingSplitID = nil
            if let splitID, let split = self.store.item(splitID),
               split.split != nil, Set(split.children) == Set(factors.keys) {
                self.store.setSplitWidthFactors(splitID, factors.mapValues { Double($0) })
            }
        }

        commandPanel = CommandBarPanel()
        commandHost = NSHostingView(rootView: AnyView(CommandBarView(controller: commandBar).environment(app.favicons).focusEffectDisabled()))
        commandPanel.contentView = commandHost
        commandPanel.delegate = self
        commandPanel.onMarginMouseDown = { [weak self] in self?.commandBar.close() }

        wireActions()
        wireSidebarResize(shell.resizeHandle)

        installSwipeMonitor()
        installChildClickMonitor()
        installWindowFamilyFocus()
        installWebContentWindowDrag()
        installCaptureGesture()
        splitDropController = ContentDropController(owner: self)
        sidebarUI.onExternalSidebarTabsCreated = { [weak self] ids in
            guard let self, !self.closed else { return }
            // Arc's background drop creation still loads title/favicon. Start
            // only this commit's fresh tabs; leave existing unloaded tabs alone.
            for id in ids { _ = self.browsers.ensureRuntime(for: id) }
        }
        installFloatingSidebar()
        tabSwitcherArchiveObserver = store.observeTabSwitcherArchiveCompletions { [weak self] ids in
            self?.reconcileTabSwitcherAfterArchive(ids)
        }
        observeStore()
        refresh()
        shell.onPaneFrames = { [weak self] frames in
            self?.positionPageWindows(frames)
            self?.linkStatus.reposition()
        }
        shell.onLibraryTransitionFinished = { [weak self] in
            guard let self, !self.closed, self.librarySection == nil else { return }
            (self.window as? CrackWindow)?.trafficLightsHidden = !self.store.prefs.sidebarVisible
            self.updateDevToolsWindows(activate: false)
            let ownsKeyWindow = NSApp.keyWindow === self.window || NSApp.keyWindow?.parent === self.window
            let focus = self.focusAfterLibraryClose && NSApp.isActive && ownsKeyWindow
                && self.window?.attachedSheet == nil && !self.commandBar.isOpen && !self.isFindBarVisible
            self.focusAfterLibraryClose = false
            self.browserManagerPageWindowsChanged(focus: focus)
            if focus { self.currentBrowser?.setFocused(true) }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.sidebarUI.appActive = true
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.sidebarUI.appActive = false }
        }
        // Placed once the shell exists, since a frame change reaches the
        // resize and move delegate methods. A window restored from the session
        // then takes its own saved frame.
        placeInitialFrame()
        if let savedFrame { window.setFrame(savedFrame, display: false) }
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Placement and appearance

    /// Set at launch for the windows shown then; played once, the first time
    /// the window appears.
    var playsLaunchShimmer = false

    /// Arc's standard window frame setup. Every standard window shares one
    /// frame autosave name; a further window copies the current browser
    /// window's frame and is cascaded from it.
    private func placeInitialFrame() {
        guard let window else { return }
        let name = (Bundle.main.bundleIdentifier ?? "") + ".mainWindowAutosaveFrame"
        windowFrameAutosaveName = name
        if !window.setFrameUsingName(name) {
            window.setFrame(BrowserWindowPlacement.defaultFrame(mainVisibleFrame: NSScreen.main?.visibleFrame), display: false)
        }
        guard let current = Self.currentBrowserWindow() else { return }
        window.setFrame(current.frame, display: false)
        let next = current.cascadeTopLeft(from: .zero)
        window.cascadeTopLeft(from: next)
    }

    /// The key window, else the main window, else the first window in
    /// `NSApp.orderedWindows`, that is a standard or Little browser window.
    /// That list also holds windows not yet shown, so with no key or main
    /// browser window a new window can find itself and is cascaded from its
    /// own frame, as in Arc. Closed windows are skipped, since Arc's are
    /// released and no longer listed.
    private static func currentBrowserWindow() -> NSWindow? {
        func isBrowserWindow(_ window: NSWindow) -> Bool {
            if let window = window as? CrackWindow { return !window.hasClosed }
            return window is LittleWindow
        }
        if let key = NSApp.keyWindow, isBrowserWindow(key) { return key }
        if let main = NSApp.mainWindow, isBrowserWindow(main) { return main }
        return NSApp.orderedWindows.first(where: isBrowserWindow)
    }

    /// Runs each time the window goes from hidden to on screen: starts the
    /// launch highlight on the next main-queue turn, then keeps the window on
    /// its screen.
    private func windowDidAppear() {
        guard let window, !closed else { return }
        if playsLaunchShimmer {
            playsLaunchShimmer = false
            DispatchQueue.main.async { [weak self, weak window] in
                guard self != nil, let window else { return }
                WindowLaunchShimmer.play(on: window)
            }
        }
        guard let screen = window.screen else { return }
        let frame = BrowserWindowPlacement.constrainedFrame(window.frame, visibleFrame: screen.visibleFrame,
                                                            isResizable: window.isResizable)
        if frame != window.frame { window.setFrame(frame, display: true) }
    }

    override func showWindow(_ sender: Any?) {
        guard !closed else { return }
        super.showWindow(sender)
        guard tabSwitcherActivityTimer == nil else { return }
        // Arc willAppear installs a window-scoped Clock timer: 60-second
        // interval, 60-second tolerance, first tick after one interval. The
        // provider guard checks NSWindow.occlusionState.visible, not key/app
        // activation. ContinuousClock preserves the full tolerance, unlike
        // Foundation's repeating Timer, which clamps it to half the interval.
        let timer = WindowRecencyClock(timeInterval: 60, tolerance: 60) { [weak self] in
            guard let self, !self.closed, self.window?.occlusionState.contains(.visible) == true,
                  let id = self.store.selectedTabID else { return }
            self.store.recordTabSwitcherActivation(for: id)
        }
        tabSwitcherActivityTimer = timer
    }

    // MARK: Wiring

    private func wireActions() {
        store.onWillFocusSpace = { [weak self] id in
            guard let self else { return }
            if id != self.store.focusedSpaceID { self.sidebarUI.cancelPendingFolderRename() }
            self.resolveSpaceCreationBeforeFocus(id)
        }
        store.hasLivePageForCloseSelection = { [weak self] id in
            self?.browsers.runtime(for: id) != nil
        }
        store.onDidDeleteSpace = { [weak self] in
            guard let self, !self.closed, let window = self.window else { return }
            // A window-scoped undo toast has no WindowContentID. Anchor to
            // the stable content container, as the deleted page is retiring.
            self.app.showToast(.undo("Space deleted"), ownerWindow: window,
                contentAnchor: self.shell.contentContainer, theme: self.store.focusedSpace.theme, windowScoped: true)
        }
        store.onConfirmRedoSpaceDeletion = { [weak self] space in
            SpaceActionsButton.confirmDeletionModally(of: space, in: self?.window)
        }
        store.onDidArchiveSpace = { [weak self] in
            guard let self, !self.closed, let window = self.window else { return }
            // Crack-specific. Window-scoped like the Delete Space toast: the
            // archived Space's page is retiring, so anchor to the container.
            self.app.showToast(.spaceArchived, ownerWindow: window,
                contentAnchor: self.shell.contentContainer, theme: self.store.focusedSpace.theme, windowScoped: true)
        }
        sidebarActions.titleBarDoubleClick = { [weak self] in (self?.window as? CrackWindow)?.performTitleDoubleClickAction() }
        sidebarActions.openCommandBar = { [weak self] mode in self?.openCommandBar(mode) }
        sidebarActions.closeTab = { [weak self] id in
            self?.closeWhenPagesAgree([id]) { agreed in if agreed.contains(id) { self?.closeTab(id) } }
        }
        sidebarActions.closeSplitGroup = { [weak self] id in
            self?.closeWhenPagesAgree([id]) { agreed in if agreed.contains(id) { self?.closeSplitGroup(id) } }
        }
        sidebarActions.closeWhenPagesAgree = { [weak self] ids, close in self?.closeWhenPagesAgree(ids, close: close) }
        sidebarActions.goBack = { [weak self] in self?.navigateBack() }
        sidebarActions.goForward = { [weak self] in self?.navigateForward() }
        sidebarActions.reload = { [weak self] in
            guard let self, let b = self.currentBrowser else { return }
            // The buttons send reloadCurrentTab / forceReloadCurrentTab; only
            // the options menu writes devModeReloadState.
            if b.isLoading { b.stopLoading() }
            else if self.store.settings.isDeveloperMode(url: b.currentURL), self.store.settings.devModeReloadState == .forceReload {
                self.forceReloadCurrentPage()
            } else { self.reloadCurrentPage() }
        }
        sidebarActions.editSpace = { [weak self] s in self?.showSpaceEditor(space: s) }
        sidebarActions.plusButtonMouseDown = { [weak self] view, event in
            self?.sidebarPlusButtonMouseDown(anchor: view, event: event)
        }
        sidebarActions.moreButtonMouseDown = { [weak self] view in
            self?.sidebarMoreButtonMouseDown(anchor: view)
        }
        sidebarActions.completeSpaceCreation = { [weak self] in self?.completeSpaceCreation() }
        sidebarActions.cancelSpaceCreation = { [weak self] in self?.cancelSpaceCreation() }
        sidebarActions.selectSpaceCreation = { [weak self] in
            guard let self, self.sidebarUI.spaceCreationSession != nil else { return }
            self.setSpaceSwipeLibrarySelected(false)
            self.setSpaceCreationSelected(true)
            self.refresh()
        }
        sidebarActions.toggleSidebar = { [weak self] in self?.toggleSidebar() }
        sidebarActions.showArchive = { [weak self] in self?.showLibrary(section: .spaces, toggle: true) }
        sidebarActions.showLibrary = { [weak self] in self?.toggleLibrary() }
        sidebarActions.showDownloads = { [weak self] in self?.showLibrary(section: .downloads) }
        sidebarUI.renameTitleProvider = { [weak self] id in
            guard let self, let item = self.store.item(id) else { return "" }
            return self.sidebarTabDisplayTitle(item)
        }
        sidebarActions.tabDisplayTitle = { [weak self] item in
            self?.sidebarTabDisplayTitle(item) ?? item.sidebarDisplayTitle(livePage: nil)
        }
        // Rows read their own SidebarRowState.isLoaded instead of the window's
        // whole loadedTabIDs set (SidebarRowStateCenter).
        sidebarActions.rowTabDisplayTitle = { [weak self] item in
            self?.sidebarTabDisplayTitle(item, observesLoadedTabs: false) ?? item.sidebarDisplayTitle(livePage: nil)
        }
        sidebarUI.rowStates.attach(store)
        sidebarActions.editPinnedPage = { [weak self] id in self?.editPinnedPage(id) }
        sidebarActions.renameFavorite = { [weak self] id in self?.renameFavoriteInDialog(id) }
        sidebarActions.deleteFolder = { [weak self] id in self?.deleteFolderConfirmingIfNeeded(id) }
        sidebarActions.resetPinnedTab = { [weak self] id in self?.resetPinnedTab(id) }
        sidebarActions.canReplacePinnedTab = { [weak self] id in self?.canResetPinnedTab(id) ?? false }
        sidebarActions.replacePinnedTab = { [weak self] id in self?.replacePinnedTab(id) }
        sidebarActions.separateCurrentPageFromPinned = { [weak self] id in self?.separateCurrentPageFromPinned(id) }
        sidebarActions.openInSplitAsLastPane = { [weak self] id in self?.openSidebarItemAsLastPane(id) }
        sidebarActions.favoriteMouseDown = { [weak self] id, event in self?.favoriteMouseDown(id, event: event) ?? false }
        sidebarActions.openURL = { [weak self] url in self?.store.createTab(url: url) }
        sidebarActions.focusPane = { [weak self] id in
            guard let self, self.store.selectedTabID != id else { return }
            self.store.selectTab(id)
        }
        sidebarActions.closePane = { [weak self] id in self?.closeSplitPane(id) }
        sidebarActions.separatePane = { [weak self] id in self?.separatePane(id) }
        sidebarActions.paneNavigate = { [weak self] id, what in
            guard let self, self.contentCommandState(for: id).allows(what) == true else { return }
            if self.store.selectedTabID != id { self.store.selectTab(id) }
            guard let b = self.browsers.runtime(for: id)?.browser else { return }
            switch what {
            case "goBack": self.navigateBack(for: id)
            case "goForward": self.navigateForward(for: id)
            case "reload":
                if b.isLoading { b.stopLoading() }
                else {
                    b.reload()
                    self.sidebarUI.lastRefreshedTime = CACurrentMediaTime()
                }
            default: break
            }
        }
        sidebarActions.paneToolbarAction = { [weak self] id, action in
            guard let self else { return }
            if action == "hideToolbar" {
                guard self.app.isCommandEnabled("toggleToolbar", in: self) else { return }
                self.setToolbarVisible(false)
                return
            }
            if action == "showFullToolbarURL" || action == "hideFullToolbarURL" {
                self.store.settings.toolbarShowFullURLsEnabled = action == "showFullToolbarURL"
                return
            }
            if let id {
                guard self.browsers.visibleTabIDs.contains(id), self.store.item(id)?.tab != nil else { return }
                if self.store.selectedTabID != id || self.browsers.visibleTabID != id {
                    self.store.selectTab(id)
                    // The store observer is deferred. Resolve the clicked pane
                    // before actions read currentBrowser or popup geometry.
                    self.refresh()
                }
            }
            switch action {
            case "capturePage", "captureFullPage", "capturePrettyScreenshot", "manageExtensions":
                self.app.activateMainWindow(self)
                self.app.perform(action)
            default: self.performDeveloperToolbarAction(action)
            }
        }
        sidebarActions.focusDeveloperURL = { [weak self] id, session, editing in
            guard let self else { return }
            if !editing {
                if self.sidebarUI.developerURLEditSession == session { self.sidebarUI.developerURLEditSession = nil }
                return
            }
            if let id {
                guard self.browsers.visibleTabIDs.contains(id), self.store.item(id)?.tab != nil else { return }
            }
            self.sidebarUI.developerURLEditSession = session
            if let id, self.store.selectedTabID != id || self.browsers.visibleTabID != id {
                self.store.selectTab(id)
                self.refresh()
            }
        }
        sidebarActions.editDeveloperURL = { [weak self] id, text, selection, submit in
            guard let self else { return }
            if let id {
                guard self.browsers.visibleTabIDs.contains(id), self.store.item(id)?.tab != nil else { return }
            }
            // Keep the originating field editor alive until the command panel
            // takes over, including a programmatic edit without beginEditing.
            if self.sidebarUI.developerURLEditSession == nil { self.sidebarUI.developerURLEditSession = UUID() }
            if let id, self.store.selectedTabID != id || self.browsers.visibleTabID != id {
                self.store.selectTab(id)
                self.refresh()
            }
            self.openCommandBar(.editURL)
            self.commandBar.setQuery(text, selection: selection, allowCompletion: false)
            // Finish the text/selection/first-responder transfer before the
            // next input event, including a paste or a fast typed character.
            self.commandHost.layoutSubtreeIfNeeded()
            self.commandBar.synchronizeNativeTextInput(focus: true)
            self.sidebarUI.developerURLEditSession = nil
            if submit { self.commandBar.commit(forceNewTab: false) }
        }
        sidebarActions.editPaneURL = { [weak self] id in
            guard let self else { return }
            if self.pendingContentSplit?.emptyPaneID == id {
                self.openCommandBar(.newTab)
                return
            }
            if self.store.selectedTabID != id { self.store.selectTab(id) }
            self.openCommandBar(.editURL)
        }
        sidebarActions.runExtension = { [weak self] id in self?.runExtensionAction(id) }
        sidebarActions.pageBrowser = { [weak self] id in
            guard let self else { return nil }
            guard let id else { return self.currentBrowser }
            return self.browsers.runtime(for: id)?.browser
        }
        sidebarActions.showExtensionsMenu = { [weak self] in self?.showSiteControlCenter(fromSidebar: true) }
        sidebarActions.captureFullPage = { [weak self] in self?.captureFullPage() }
        sidebarActions.showToolbar = { [weak self] in self?.setToolbarVisible(true) }
        sidebarActions.isCommandEnabled = { [weak self] action, paneID in
            guard let self else { return false }
            if let paneID, let allowed = self.contentCommandState(for: paneID).allows(action) { return allowed }
            return self.app.isCommandEnabled(action, in: self)
        }
        sidebarActions.performAction = { [weak self] id in
            guard let self else { return }
            if id.hasPrefix("muteTab:"), let uuid = UUID(uuidString: String(id.dropFirst(8))) {
                let muted = self.store.item(uuid)?.tab?.muted ?? false
                self.liveRuntime(for: uuid)?.browser.setAudioMuted(muted)
            } else if id.hasPrefix("copyLink:"), let uuid = UUID(uuidString: String(id.dropFirst(9))) {
                // A row's Copy Link confirms with the same toast as Copy URL.
                guard let link = self.store.item(uuid)?.tab?.url, !link.isEmpty else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link, forType: .string)
                self.showToast(.copiedURLs(URL(string: link).map { [$0] } ?? []))
            } else {
                self.app.activateMainWindow(self)
                self.app.perform(id)
            }
        }
        sidebarUI.onMediaSessionAction = { [weak self] control, action in
            self?.browsers.performMediaControl(control, action: action)
        }
        sidebarActions.moveToNewSpace = { [weak self] ids in
            self?.showSpaceEditor(space: nil, movingSidebarItems: ids)
        }
        commandBar.onCommit = { [weak self] s, typed, mode, force in self?.handleCommit(s, typed: typed, mode: mode, forceNewTab: force) }
        commandBar.onClose = { [weak self] in self?.hideCommandPanel() }
        sidebarKeyboard.onCommand = { [weak self] command in self?.performSidebarKeyboardCommand(command) }
        sidebarKeyboard.onResignFocus = { [weak self] in
            self?.endSidebarKeyboardNavigation(returningFocus: false, hidingFloatingSidebar: false)
        }
        commandBar.spaceName = { [weak self] id in self?.store.space(id)?.title ?? "" }
    }

    // MARK: Observation

    private func observeStore() {
        withObservationTracking {
            _ = store.revision
            _ = store.prefs
            _ = store.settings
            _ = store.spaces
            _ = sidebarUI.spaceCreationSession?.theme
            _ = sidebarUI.spaceCreationSelected
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refresh()
                self?.observeStore()
            }
        }
    }

    func refreshForApplicationAppearanceChange() {
        // Recompute the browser window's resolved palette/appearance. Cached
        // default-theme views track ApplicationAppearanceInvalidation directly,
        // preserving their host, scroll ownership and editing state.
        refresh()
    }

    func refresh() {
        guard !closed else { return }
        if !isIncognito { downloads.monitorFolders(for: Array(store.profiles.values)) }
        CommandInputTrace.record("owner.refresh.begin", window: window, controller: commandBar,
                                 values: ["pendingPane": pendingContentSplit == nil ? 0 : 1])
        defer {
            CommandInputTrace.record("owner.refresh.end", window: window, controller: commandBar,
                                     values: ["pendingPane": pendingContentSplit == nil ? 0 : 1])
        }
        reconcilePageCapture()
        let refreshStart = ProcessInfo.processInfo.systemUptime
        defer { spaceSwiper?.recordRefreshDuration(ProcessInfo.processInfo.systemUptime - refreshStart) }
        if let profile = tabSwitcherProfileID, profile != store.focusedProfileID {
            tabSwitcher?.cancel()
        }
        reconcileTabSwitcher()
        app.updateToastTheme(for: window, theme: store.focusedSpace.theme)
        if let selection = librarySelection,
           selection.space != store.focusedSpaceID || selection.tab != store.selectedTabID {
            hideLibrary(focusPage: false)
        }
        reconcilePeekSelection()
        let space = store.focusedSpace
        let creating = sidebarUI.spaceCreationSelected && sidebarUI.spaceCreationSession != nil
        let palette = SpacePager(store: store, ui: sidebarUI).selectedPalette
        shell.backgroundHost.rootView = SpaceBackground(palette: palette, pager: SpacePager(store: store, ui: sidebarUI))
        var placeholderSpace = space
        if creating, let theme = sidebarUI.spaceCreationSession?.theme { placeholderSpace.theme = theme }
        shell.placeholderHost.rootView = AnyView(AnyView(EmptyContentView(space: placeholderSpace)).focusEffectDisabled())
        shell.isDarkTheme = palette.isDark
        shell.dropPlaceholderBorderColor = NSColor(palette.maxContrast).withAlphaComponent(0.5)
        window?.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
        shell.setLibraryTheme(space.theme)
        linkStatus.configure(policy: store.settings.linkHoverPolicy, overlayColor: store.focusedSpace.theme.linkStatusBackground)
        if !store.settings.showStatusBar || isLibraryVisible || peek != nil { linkStatus.hideImmediately() }
        // Vibrant themes see through to the desktop like Arc; others are opaque.
        SpacePager(store: store, ui: sidebarUI).configureBackdrop(shell.vibrancy)
        window?.isOpaque = !palette.vibrant
        window?.backgroundColor = palette.vibrant ? .clear : NSColor(palette.gradientColors.first ?? .gray)

        browsers.pruneMissingTabs()
        reconcilePendingContentSplit()
        let selected = creating ? nil : store.selectedTabID
        if let id = sidebarUI.revealAttentionID, store.item(id) == nil { sidebarUI.revealAttentionID = nil }
        if isSidebarKeyboardNavigating && (store.settings.showToolbar
            || sidebarUI.revealKeyboardItemID.map { store.item($0) == nil } == true) {
            endSidebarKeyboardNavigation()
        }
        // A closed fullscreen page leaves fullscreen; CEF does not report that
        // exit when the page itself goes away.
        if fullscreenState?.isWebContentFullscreen == true,
           let id = fullscreenState?.mode.restoration?.fullscreenPaneID, store.item(id) == nil {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.fullscreenState?.mode.restoration?.fullscreenPaneID == id else { return }
                self.pageFullscreenChanged(false, tabID: id, isPeek: false)
            }
        }
        // Split view: the selected tab's split decides which panes are on screen.
        // A fullscreen page is the only pane until the window restores the others.
        let panes = creating ? [] : WindowFullscreenMachine.visiblePanes(
            pendingContentSplit?.paneIDs ?? store.visiblePaneTabIDs(in: store.focusedSpaceID), state: fullscreenState)
        let split = selected.flatMap { store.splitContaining($0) }
        let factors = SplitPaneLayout.normalizedFactors(ids: panes, stored: split?.split?.widthFactors ?? [:])
        let empty = Set(panes.filter { store.item($0)?.isEmptyTab == true || $0 == pendingContentSplit?.emptyPaneID })
        let focusedPane = pendingContentSplit?.emptyPaneID ?? selected
        shell.showToolbar = store.settings.showToolbar && !creating
        // The shell applies the sidebar half of the rule (not anchored) itself,
        // so the card animates with ⌘S.
        shell.fullscreenSinglePane = WindowFullscreenMachine.hidesContentMargins(
            fullscreenState, paneCount: panes.count, sidebarAnchored: false)
        shell.developerToolbarPaneIDs = developerToolbarPaneIDs(in: panes)
        let displayed = panes.filter { $0 != pendingContentSplit?.emptyPaneID && store.item($0)?.isEmptyTab == false }
        prepareContentForDisplay(displayed)
        shell.withRetainedPaneHosts {
            // Before the cards relayout: an outgoing page must not be resized
            // to its successor's web area on its way out.
            browsers.parkPagesLeaving(for: panes)
            shell.setPanes(panes, factors: factors, orientation: pendingContentSplit?.orientation ?? split?.split?.orientation ?? .horizontal, focused: focusedPane, empty: empty, animated: true, reusePaneHosts: peek == nil)
            // Lay out the incoming card before BrowserManager sizes its native view.
            shell.layoutContentChildren()
            for c in shell.paneCards {
                if !c.hasPage { browsers.paneBecameEmpty(c.webArea) }
                c.toolbarHost.rootView = AnyView((shell.makeToolbar?(c.tabID == ShellView.noTabID ? nil : c.tabID) ?? AnyView(EmptyView())).focusEffectDisabled())
            }
            sidebarUI.splitPaneIDs = panes.count > 1 ? panes : []
            if panes != browsers.visibleTabIDs || focusedPane != browsers.visibleTabID
                || panes.contains(where: { browsers.runtime(for: $0) == nil && store.item($0)?.isEmptyTab == false
                    && contentHandoff.placeholders[$0] == nil })
                || browsers.panesNeedPresentation(panes) {
                let ownsKey = NSApp.keyWindow === window || NSApp.keyWindow?.parent === window
                browsers.show(panes, focused: focusedPane, focus: ownsKey && !commandBar.isOpen && !isLibraryVisible && peek == nil
                              && sidebarUI.developerURLEditSession == nil && !isPageCaptureActive)
            }
            shell.layoutContentChildren()
        }
        contentDidChangeDisplay(displayed)
        syncSidebarUI()
        // Arc titles an incognito window with its page title alone, without
        // an Incognito prefix.
        window?.title = creating ? space.title : (store.selectedTab?.displayTitle ?? space.title)

        if store.prefs.sidebarVisible != lastSidebarVisible {
            lastSidebarVisible = store.prefs.sidebarVisible
            (window as? CrackWindow)?.trafficLightsHidden = !lastSidebarVisible && !isLibraryVisible
            // Anchoring while the sidebar floats: bring it home first so it slides from there.
            if lastSidebarVisible { floatingSidebar?.prepareForAnchoring() }
            shell.animateSidebar(visible: lastSidebarVisible, floating: false, fullscreen: shell.contentFullscreen, width: shell.sidebarWidth)
        }
        if CGFloat(store.prefs.sidebarWidth) != lastSidebarWidth {
            lastSidebarWidth = CGFloat(store.prefs.sidebarWidth)
            shell.sidebarWidth = lastSidebarWidth
        }
        spaceSwiper?.synchronize()
    }

    private func developerToolbarPaneIDs(in panes: [UUID]) -> Set<UUID> {
        Set(panes.filter { id in
            guard let item = store.item(id), !item.isEmptyTab, let tab = item.tab else { return false }
            return store.settings.isDeveloperMode(url: tab.url)
        })
    }

    private func syncSidebarUI() {
        reconcileBoostEditor()
        shell.setLoadingIndicators(browsers.runtimes.mapValues(\.loadingIndicator))
        sidebarUI.loadedTabIDs = Set(browsers.runtimes.keys)
        updateLiveElsewhere()
        sidebarUI.audibleTabIDs = Set(browsers.runtimes.compactMap { id, runtime in
            runtime.mediaSession.state.audible ? id : nil
        })
        let mediaCapture = browsers.runtimes.compactMapValues { $0.mediaCapture.isActive ? $0.mediaCapture : nil }
        if sidebarUI.mediaCaptureByTabID != mediaCapture { sidebarUI.mediaCaptureByTabID = mediaCapture }
        let media = browsers.mediaControlsPresentation()
        sidebarUI.mediaSessions = media.sessions
        if sidebarUI.orderedVisibleMediaSessionIDs != media.visible { sidebarUI.orderedVisibleMediaSessionIDs = media.visible }
        let commands = contentCommandState()
        sidebarUI.contentCommands = commands
        sidebarUI.canGoBack = commands.allows("goBack") == true
        sidebarUI.canGoForward = commands.allows("goForward") == true
        sidebarUI.isLoading = commands.isLoading
        sidebarUI.pageThemeColor = browsers.visibleRuntime?.themeColor ?? ""
        for (id, rt) in browsers.runtimes { sidebarUI.progress[id] = rt.progress }
        var nav: [UUID: TabNavState] = [:]
        var paneCommands: [UUID: BrowserContentCommandState] = [:]
        for id in browsers.visibleTabIDs {
            paneCommands[id] = contentCommandState(for: id)
            guard let rt = browsers.runtime(for: id) else { continue }
            nav[id] = TabNavState(canGoBack: canNavigateBack(for: id), canGoForward: rt.browser.canGoForward, isLoading: rt.browser.isLoading, themeColor: rt.themeColor)
        }
        if nav != sidebarUI.navStates { sidebarUI.navStates = nav }
        sidebarUI.paneContentCommands = paneCommands
        syncFindBar()
    }

    func browserManagerPeek(url: String, parentID: UUID, popup: Bool, sourceRect: NSRect? = nil) -> CrackBrowser? {
        linkStatus.hideImmediately()
        peeksBySource[parentID]?.dismissImmediately()
        if let active = peek {
            peek = nil
            active.hideForSourceSelection()
        }
        let controller = PeekController(owner: self, parentID: parentID, url: url, popup: popup, sourceRect: sourceRect,
                                        engineProfileID: browsers.runtime(for: parentID)?.engineProfileID)
        peeksBySource[parentID] = controller
        peek = controller
        syncSidebarUI()
        peekBadgeImageDidChange(controller)
        reconcilePageCapture()
        return controller.browser
    }
    func peekDidFinish(_ controller: PeekController) {
        if peeksBySource[controller.session.parentID] === controller {
            peeksBySource.removeValue(forKey: controller.session.parentID)
            sidebarUI.peekBadgeImages.removeValue(forKey: controller.session.parentID)
        }
        if peek === controller {
            peek = nil
            syncSidebarUI()
            reconcilePageCapture()
        }
    }

    func peekBadgeImageDidChange(_ controller: PeekController) {
        let source = controller.session.parentID
        guard peeksBySource[source] === controller else { return }
        let next = controller.sidebarBadgeImage
        if sidebarUI.peekBadgeImages[source] !== next { sidebarUI.peekBadgeImages[source] = next }
    }

    private func reconcilePeekSelection() {
        // CEF ownership guard: a removed source or a changed profile cannot
        // retain a hidden browser in an unrelated owner/context.
        for controller in Array(peeksBySource.values) where
            store.item(controller.session.parentID)?.isTab != true
            || store.profileID(for: controller.session.parentID) != controller.session.profileID {
            controller.dismissImmediately()
        }
        let focused = store.selectedTabID
        if let active = peek, active.session.parentID != focused
            || active.session.spaceID != store.focusedSpaceID {
            peek = nil
            active.hideForSourceSelection()
        }
        if peek == nil, let focused, let retained = peeksBySource[focused],
           store.visiblePaneTabIDs(in: store.focusedSpaceID).contains(focused),
           retained.session.phase != .dismissed {
            peek = retained
            // Layout refresh installs the focused source pane before its CEF
            // child-window backdrop is reattached.
            DispatchQueue.main.async { [weak self, weak retained] in
                guard let self, let retained, self.peek === retained,
                      self.store.selectedTabID == retained.session.parentID else { return }
                retained.restoreForSourceSelection(spaceID: self.store.focusedSpaceID)
            }
        }
    }

    private func closeRetainedPeeks() {
        for controller in Array(peeksBySource.values) { controller.dismissImmediately() }
        peeksBySource.removeAll()
        peek = nil
    }

    /// What follows a tab's content to another window: its Peek (Arc's
    /// ModalV2 content for that source) and its find in page state.
    struct ContentCompanions {
        var peek: PeekController?
        var find: FindInPageState?
    }

    func releaseContentCompanions(for id: UUID) -> ContentCompanions {
        var companions = ContentCompanions()
        if let controller = peeksBySource.removeValue(forKey: id) {
            if peek === controller { peek = nil }
            controller.hideForSourceSelection()
            sidebarUI.peekBadgeImages.removeValue(forKey: id)
            companions.peek = controller
        }
        if let find = findStates.removeValue(forKey: id) {
            companions.find = find
            syncFindBar()
        }
        return companions
    }

    func receiveContentCompanions(_ companions: ContentCompanions, for id: UUID) {
        if let controller = companions.peek {
            if let existing = peeksBySource[id], existing !== controller { existing.dismissImmediately() }
            controller.rehome(to: self)
            peeksBySource[id] = controller
            peekBadgeImageDidChange(controller)
        }
        if let find = companions.find {
            findStates[id] = find
            syncFindBar()
        }
    }

    // MARK: Split view

    /// Arc's "Add Split View" (⌃⇧=): a new empty pane opens after the focused
    /// one, with the command bar ready to fill it.
    func addSplitPane() {
        guard let current = store.selectedTabID else { openCommandBar(.newTab); return }
        if store.paneTabIDs(for: current).count == 1,
           beginPendingContentSplit(sourceID: current, sourceIndex: 0, orientation: .horizontal) { return }
        if store.paneTabIDs(for: current).count >= 4 {
            showToast(.maximumPanes)
            return
        }
        guard store.addEmptyPane(nextTo: current) != nil else { return }
        refresh()
        openCommandBar(.editURL)
    }

    /// Arc's "Close this Split Pane" (⌃⇧-): the pane's tab closes like any tab;
    /// the split keeps the other panes.
    func closeSplitPane(_ id: UUID) {
        // The pane's page is asked first, like any tab close (closeWhenPagesAgree).
        closeWhenPagesAgree([id]) { [weak self] agreed in
            guard let self, agreed.contains(id) else { return }
            guard self.store.splitContaining(id) != nil else { self.closeTab(id); return }
            if self.store.item(id)?.isEmptyTab == true {
                self.store.archiveTab(id, reason: .manual)
            } else {
                self.closeTab(id)
            }
        }
    }

    /// Arc's "Separate Page from Split View": the pane becomes a normal tab again.
    func separatePane(_ id: UUID) {
        guard store.splitContaining(id) != nil else { return }
        store.separateFromSplit(id)
        store.selectTab(id)
    }

    func cycleSplitPane(_ delta: Int) {
        guard let current = store.selectedTabID else { return }
        let panes = store.paneTabIDs(for: current)
        guard panes.count > 1, let idx = panes.firstIndex(of: current) else { return }
        let n = panes.count
        store.selectTab(panes[((idx + delta) % n + n) % n])
    }

    // MARK: BrowserManagerDelegate

    func browserManagerHasActivePeek() -> Bool { peek != nil }

    func browserManagerOpenLinkWindow(url: String, parentID: UUID, popup: Bool) -> CrackBrowser? {
        guard store.item(parentID)?.isTab == true else { return nil }
        return app.openLinkWindow(url: url, popup: popup, incognito: isIncognito)
    }

    func browserManagerDidUpdate(_ tabID: UUID) {
        watchFindInPageNavigation(tabID)
        reconcilePageCapture()
        syncSidebarUI()
        let colors = browsers.runtimes.compactMapValues { $0.backgroundColor.isEmpty ? nil : $0.backgroundColor }
        if colors != shell.pageColors { shell.pageColors = colors }
        // Same rule as ContentToolbarView.cardHex.
        let bars = browsers.runtimes.compactMapValues { rt in HexColor.components(rt.themeColor) != nil ? rt.themeColor : nil }
        if bars != shell.toolbarColors { shell.toolbarColors = bars }
        if tabID == browsers.visibleTabID { window?.title = store.item(tabID)?.displayTitle ?? "Crack" }
    }

    func browserManagerSnapshotNeedsUpdate(_ tabID: UUID) {
        guard browsers.visibleTabIDs.contains(tabID) else { return }
        cacheVisibleTabSnapshot(tabID)
    }

    func browserManagerWillHideTab(_ tabID: UUID) { cacheVisibleTabSnapshot(tabID) }
    func browserManagerDidUnloadTab(_ tabID: UUID) {
        contentWasUnloaded(tabID)
        // Tearing the content down dismisses find in page.
        findStates[tabID] = nil
        tabSwitcherSnapshots.remove(tabID)
        let retired = beforeUnloadQueue.filter { $0.tabID == tabID }
        beforeUnloadQueue.removeAll { $0.tabID == tabID }
        for request in retired { request.finish(false) }
        if let request = activeBeforeUnloadRequest, request.tabID == tabID {
            request.finish(false)
            if let alert = beforeUnloadAlert, window?.attachedSheet === alert.window {
                window?.endSheet(alert.window, returnCode: .abort)
            }
            activeBeforeUnloadRequest = nil
            beforeUnloadAlert = nil
            DispatchQueue.main.async { [weak self] in self?.presentNextBeforeUnloadPrompt() }
        }
    }

    func browserManagerConfirmBeforeUnload(tabID: UUID, isReload: Bool, completion: @escaping (Bool) -> Void) {
        guard !closed else { completion(false); return }
        let beforeQuit = CrackCEFRuntime.isAskingPagesBeforeTermination()
        beforeUnloadQueue.append(BeforeUnloadRequest(tabID: tabID, isReload: isReload,
                                                     beforeQuit: beforeQuit, completion: completion))
        // A page asked before a quit can be in any window; the question has to
        // be seen to be answered.
        if beforeQuit { window?.makeKeyAndOrderFront(nil) }
        presentNextBeforeUnloadPrompt()
    }

    private func presentNextBeforeUnloadPrompt() {
        guard !closed, activeBeforeUnloadRequest == nil, let window,
              window.attachedSheet == nil, !beforeUnloadQueue.isEmpty else { return }
        let request = beforeUnloadQueue.removeFirst()
        // A page that is not on screen is brought into view first: Arc selects
        // its tab, then asks. This is how a quit goes to each page it asks, and
        // how closing a background tab goes to that tab.
        if store.item(request.tabID)?.isTab == true,
           isSpaceLibrarySelected || !browsers.visibleTabIDs.contains(request.tabID) {
            if isSpaceLibrarySelected, let space = store.spaceID(ofItem: request.tabID) {
                leaveLibrary(for: space, selecting: request.tabID)
            } else {
                store.selectTab(request.tabID)
            }
            // The window follows the store on the next turn; show the page now
            // so it is on screen behind the question.
            refresh()
        }
        // A page is usually the key window (a child docked over this one). A
        // sheet begun over it took its first click only to become key, so
        // Cancel or OK had to be clicked twice; make this window key first,
        // as the question before a quit already does.
        if NSApp.isActive { window.makeKeyAndOrderFront(nil) }
        // Public CEF does not supply Arc's finished title; the existing title
        // and body remain transport adaptations. Native actions/tags follow
        // the confirmed normal beforeunload NSAlert helper.
        let alert = NativeJavaScriptDialogs.confirmationAlert(
            title: request.isReload ? "Reload this page?" : "Leave this page?",
            message: "Changes you made may not be saved.")
        activeBeforeUnloadRequest = request
        beforeUnloadAlert = alert
        alert.beginSheetModal(for: window) { [weak self, weak request] response in
            guard let request else { return }
            request.finish(response.rawValue == 1)
            guard let self, self.activeBeforeUnloadRequest === request else { return }
            self.activeBeforeUnloadRequest = nil
            self.beforeUnloadAlert = nil
            self.presentNextBeforeUnloadPrompt()
            // AppKit returns a sheet's key status to its owner. CEF pages are
            // separate children, so hand input back only while this family
            // still owns the active key window. The helper never activates
            // another app/window or overrides another sheet.
            if NSApp.isActive { self.focusVisiblePageIfBrowsing() }
        }
    }

    private func cacheVisibleTabSnapshot(_ tabID: UUID) {
        let scale = window?.backingScaleFactor ?? 1
        tabSwitcherSnapshots.storeVisibleSnapshot(tabID,
            maximumPixelSize: NSSize(width: TabSwitcherLayout.itemWidth * scale,
                                     height: TabSwitcherLayout.itemHeight * scale),
            browser: { [weak self] id in self?.browsers.runtime(for: id)?.browser },
            update: { [weak self] id, image in self?.tabSwitcher?.updateSnapshot(tabID: id, image: image) })
    }

    func browserManagerStatusInvalidated(_ tabID: UUID) {
        linkStatus.hideImmediately()
    }

    func browserManager(statusMessage: String, tabID: UUID) {
        guard store.settings.showStatusBar, !isLibraryVisible, peek == nil,
              let page = shell.card(for: tabID)?.webArea,
              let parent = browsers.runtime(for: tabID)?.hostWindow ?? window else {
            linkStatus.hideImmediately(); return
        }
        linkStatus.update(status: statusMessage, sourceView: page, parentWindow: parent,
                          treatment: .regular, policy: store.settings.linkHoverPolicy,
                          overlayColor: store.focusedSpace.theme.linkStatusBackground)
        shell.layoutContentChildren()
    }

    func browserManager(findMatches count: Int, activeMatch: Int, tabID: UUID) {
        guard findStates[tabID] != nil else { return }
        findStates[tabID]?.apply(numMatches: count, activeMatchOrdinal: activeMatch)
        if tabID == findContentID { syncFindBar() }
    }

    func browserManager(download: CrackDownloadInfo, profileID: UUID) {
        guard downloads.update(download, profileID: profileID, isIncognito: isIncognito) != nil,
              download.state == .inProgress || download.state == .complete,
              let window, NSApp.isActive, window.isVisible, !isLibraryVisible,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              NSApp.keyWindow === window || NSApp.keyWindow?.parent === window,
              let view = currentBrowser?.containerView, let page = view.window else { return }
        let pageRect = window.convertFromScreen(page.convertToScreen(view.convert(view.bounds, to: nil)))
        let pointer = window.mouseLocationOutsideOfEventStream
        let source = pageRect.contains(pointer) ? CGRect(origin: pointer, size: .zero) : pageRect
        DownloadStartAnimation.present(in: window, from: source,
                                       showsBin: !store.prefs.sidebarVisible && floatingSidebar?.isShown != true,
                                       palette: store.focusedSpace.theme.palette)
    }

    /// A page that hides the pointer is told how to get it back; the toast
    /// goes away when the page releases the pointer.
    func browserManager(pointerLocked: Bool, tabID: UUID) {
        if pointerLocked {
            guard browsers.visibleTabIDs.contains(tabID) else { return }
            showWindowToast(.didEnterPointerLock)
        } else {
            app.removeToasts(for: window) { $0 == .didEnterPointerLock }
        }
    }

    func browserManager(fullscreen: Bool, tabID: UUID) {
        pageFullscreenChanged(fullscreen, tabID: tabID, isPeek: false)
    }

    // MARK: Fullscreen

    /// A page of this window entered or left element fullscreen. The page's
    /// pane becomes the only pane on screen and the sidebar hides; the window
    /// follows the state (see `fullscreenStateDidChange`).
    func pageFullscreenChanged(_ fullscreen: Bool, tabID: UUID, isPeek: Bool) {
        let panes = store.visiblePaneTabIDs(in: store.focusedSpaceID)
        runFullscreen { state in
            WindowFullscreenMachine.pageFullscreenChanged(
                fullscreen, state: &state, sidebarVisible: store.prefs.sidebarVisible,
                focusedPaneID: tabID, otherPaneIDs: panes.filter { $0 != tabID }, focusedIsPeek: isPeek)
        }
    }

    private func runFullscreen(_ change: (inout WindowFullscreenState?) -> [WindowFullscreenMachine.Effect]) {
        let before = fullscreenState
        // The page that is (or was) fullscreen is the one asked to exit.
        let pageID = before?.mode.restoration?.fullscreenPaneID ?? store.selectedTabID
        let effects = change(&fullscreenState)
        for effect in effects {
            switch effect {
            case .setSidebarVisible(let visible):
                guard store.prefs.sidebarVisible != visible else { break }
                store.prefs.sidebarVisible = visible
                if !visible { setFloatingSidebar(false) }
            case .exitPageFullscreen:
                // CEF can report the exit synchronously; the state already changed above.
                if let pageID, let browser = browsers.runtime(for: pageID)?.browser, browser.isPageFullscreen {
                    browser.exitPageFullscreen()
                }
            case .showEnteredFullScreenToast:
                // The shortcut is the Exit binding's, Escape when it has none.
                // A window toast: it sits at the window's top-right corner, not
                // over a page, and stays there while the window leaves fullscreen.
                guard let window else { break }
                let exitShortcut = app.bindings.validShortcut(for: "exit") ?? Shortcut("\u{1b}", [])
                app.showToast(.didEnterFullScreen(exitShortcut: exitShortcut), ownerWindow: window,
                    contentAnchor: shell.contentContainer, theme: store.focusedSpace.theme, windowScoped: true)
            }
        }
        if fullscreenState != before || !effects.isEmpty { fullscreenStateDidChange() }
    }

    // MARK: Exit and Escape

    /// Whether Exit does anything: it closes the Peek, or leaves fullscreen.
    var canPerformExit: Bool {
        if let peek { return peek.canDismissForExit }
        return fullscreenState?.phase == .expanded
    }

    /// Arc's Exit (View > Exit, and Escape that no control takes): the Peek
    /// closes, else a fullscreen window or page leaves fullscreen.
    func performExit() {
        if let peek, !peek.canDismissForExit { return }
        runExit(via: .exit, escapeStatus: nil, modal: peek == nil ? .none : .addressed)
    }

    private func runExit(via: WindowExitRouting.Via, escapeStatus: WindowExitRouting.EscapeStatus?,
                         modal: WindowExitRouting.Modal) {
        switch WindowExitRouting.exit(via: via, escapeStatus: escapeStatus, modal: modal, fullscreen: fullscreenState) {
        case .none: break
        case .closeModal(let via): peek?.requestDismiss(reason: via.peekReason)
        case .leaveFullscreen: runFullscreen { WindowFullscreenMachine.exit(state: &$0) }
        }
    }

    /// The window's Exit binding, as Arc reads it for a consumed Escape.
    var exitBinding: WindowExitRouting.ExitBinding? {
        guard let priority = app.bindings.priority(for: "exit") else { return nil }
        return WindowExitRouting.ExitBinding(isUnset: app.bindings.state(for: "exit") == .unset, priority: priority)
    }

    /// The "⎋ again to exit fullscreen" prompt over the page that consumed
    /// Escape. The shortcut is always Escape, not the binding's.
    func showExitFullscreenPrompt(over anchor: NSView) {
        guard let window else { return }
        let payload = ConsumedShortcutToastPayload(actionID: "exit", shortcut: Shortcut("\u{1b}", []),
                                                   actionTitle: WindowExitRouting.fullscreenPromptTitle)
        app.showToast(.consumedShortcut(payload), ownerWindow: window, contentAnchor: anchor,
                      theme: store.focusedSpace.theme)
    }

    /// An Escape that a page of this window consumed, after that page's
    /// Escape heuristics. Peek pages run their own copy (PeekController).
    func browserManager(consumedEscape escape: WindowExitRouting.ConsumedEscape, tabID: UUID) {
        let decision = WindowExitRouting.escapeKeyPressed(escape, currentPageIsLoading: currentBrowser?.isLoading == true,
            binding: exitBinding, hasModal: peek != nil, fullscreen: fullscreenState)
        switch decision {
        case .none: break
        case .stopLoading: currentBrowser?.stopLoading()
        case .exit(let via, let status, let prompt):
            if prompt {
                showExitFullscreenPrompt(over: browsers.runtime(for: tabID)?.browser.containerView ?? shell.contentContainer)
            }
            runExit(via: via, escapeStatus: status, modal: peek == nil ? .none : .other)
        }
    }

    /// Lay out for the new state, then take the window into or out of
    /// fullscreen as the state asks.
    private func fullscreenStateDidChange() {
        shell.contentFullscreen = fullscreenState?.isWebContentFullscreen ?? false
        refresh()
        guard let window, let fullscreen = WindowFullscreenMachine.requestedWindowFullscreen(fullscreenState),
              window.styleMask.contains(.fullScreen) != fullscreen else { return }
        window.toggleFullScreen(nil)
    }

    /// CEF owns the DevTools window (embedding in our NSView trips a Chromium CHECK on macOS).
    /// DevTools docks inside the content card (Chrome's default), to the right of the page.
    func browserManagerDevToolsHost(for tabID: UUID) -> NSView? {
        shell.devToolsVisible = true
        shell.needsLayout = true
        shell.layoutSubtreeIfNeeded()
        return shell.devToolsHost
    }

    // MARK: Embedded page panes

    private var paneFirstResponderObservation: NSKeyValueObservation?
    /// Page area per visible tab, window coordinates (one entry per pane).
    private var lastPaneFrames: [UUID: NSRect] = [:]
    private var resizingSplitID: UUID?

    /// Page content and overlays share the shell window. Only transient UI such
    /// as Peek or a split-drop indicator may need separate-window ordering.
    func browserManagerPageWindowsChanged(focus: Bool) {
        installPaneFirstResponderDefault()
        peek?.raise()
        splitDropController?.raise()
        reconcilePageCapture()
    }

    /// Diagnostic log shared with the bridge: `defaults write com.mayjunejuly.crack devToolsLog -bool YES`.
    private static let devToolsLogEnabled = UserDefaults.standard.bool(forKey: "devToolsLog")
    private func devToolsLog(_ message: @autoclosure () -> String) {
        guard Self.devToolsLogEnabled else { return }
        let path = NSTemporaryDirectory() + "crack-devtools.log"
        let line = String(format: "%.3f shell: %@\n", Date().timeIntervalSince1970, message())
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
        else { try? line.write(toFile: path, atomically: true, encoding: .utf8) }
    }

    func debugContentCornerState() {
        let pages = browsers.visibleTabIDs.compactMap { browsers.runtimes[$0]?.hostWindow }
        ContentCornerDiagnostics.capture(mainWindow: window, pageWindows: pages,
                                         devToolsWindow: browsers.visibleDevToolsWindow)
    }

    /// Native page views follow their pane directly. The docked DevTools
    /// frontend reports the inspected page's subrectangle in the same window.
    private func positionPageWindows(_ frames: [UUID: NSRect]) {
        guard !frames.isEmpty else { return }
        lastPaneFrames = frames
        let focusRect = (browsers.visibleTabID.flatMap { frames[$0] }) ?? frames.values.first!
        let focusPage = browsers.visibleTabID.map { pageRect(forBody: focusRect, tab: $0) } ?? focusRect
        let page: NSRect? = shell.devToolsFrontendDocked ? focusPage : nil
        if shell.frontendPageRect != page { shell.frontendPageRect = page }
    }

    /// Where a page goes inside its pane body: the whole body, or, with Chrome's docked
    /// frontend, the placeholder the frontend reported. The placeholder keeps its offsets
    /// from the body's edges while the body is still resizing, so the page follows at
    /// once instead of waiting for the frontend's next layout.
    private func pageRect(forBody body: NSRect, tab: UUID) -> NSRect {
        guard tab == browsers.visibleTabID, shell.devToolsFrontendDocked,
              browsers.devToolsDockedState[tab] ?? true,
              let p = browsers.devToolsPlaceholders[tab] else { return body }
        let right = max(0, p.frontendSize.width - p.bounds.maxX)
        let bottom = max(0, p.frontendSize.height - p.bounds.maxY)
        let w = max(1, body.width - p.bounds.minX - right)
        let h = max(1, body.height - p.bounds.minY - bottom)
        let r = NSRect(x: body.minX + p.bounds.minX, y: body.minY + bottom, width: w, height: h).intersection(body)
        return r.isEmpty ? body : r
    }

    /// Docked DevTools is embedded beneath the inspected page in its card.
    func browserManagerDevToolsChanged() {
        updateDevToolsWindows(activate: true)
    }

    private func updateDevToolsWindows(activate: Bool) {
        updateDevToolsPanes(activate: activate)
    }

    /// Pane hosting: a docked frontend is a view in the focused card, under the page
    /// (Crack/CEF adaptation of Arc's same-window DevTools). Only "undock into separate
    /// window" uses a window, the frontend's own Chrome window.
    private func updateDevToolsPanes(activate: Bool) {
        let visibleID = isLibraryVisible ? nil : browsers.visibleTabID
        for (id, view) in browsers.devToolsViews where id != visibleID {
            view.isHidden = true
            browsers.runtime(for: id)?.browser.devToolsDetachedWindow?.orderOut(nil)
        }
        guard !isLibraryVisible else { return }
        guard let id = visibleID, let view = browsers.devToolsViews[id],
              let browser = browsers.runtime(for: id)?.browser else {
            shell.devToolsEmbedded = false
            shell.devToolsFrontendDocked = false
            shell.devToolsVisible = false
            if shell.frontendPageRect != nil { shell.frontendPageRect = nil }
            shell.needsLayout = true
            shell.layoutSubtreeIfNeeded()
            positionPageWindows(lastPaneFrames)
            return
        }
        let docked = browsers.devToolsDockedState[id] ?? true
        devToolsLog("devToolsChanged pane tab=\(id.uuidString.prefix(8)) docked=\(docked)")
        shell.devToolsFrontendDocked = true
        shell.devToolsEmbedded = docked
        shell.devToolsVisible = docked
        if docked {
            if let w = browser.devToolsDetachedWindow {
                styledDetachedDevToolsWindows.remove(w)
                _ = browser.setDevToolsDetached(false)
                setDevToolsTitleBarInset(nil)
            }
            if view.superview !== shell.devToolsHost {
                view.removeFromSuperview()
                view.frame = shell.devToolsHost.bounds
                view.autoresizingMask = [.width, .height]
                shell.devToolsHost.addSubview(view)
            }
            view.isHidden = false
        } else {
            view.isHidden = true
            if let w = browser.setDevToolsDetached(true) {
                if !styledDetachedDevToolsWindows.contains(w) {
                    styledDetachedDevToolsWindows.add(w)
                    styleDetachedDevToolsWindow(w)
                }
                if activate { w.makeKeyAndOrderFront(nil) }
                else { w.order(.above, relativeTo: window?.windowNumber ?? 0) }
            }
        }
        shell.needsLayout = true
        shell.layoutSubtreeIfNeeded()
        positionPageWindows(lastPaneFrames)
    }
    /// Undocked frontend windows that already got their standalone styling and frame.
    private let styledDetachedDevToolsWindows = NSHashTable<NSWindow>.weakObjects()

    /// The docked frontend moved its placeholder (also streamed while its splitter is dragged).
    func browserManagerDevToolsPageBoundsChanged() {
        positionPageWindows(lastPaneFrames)
        if Self.devToolsLogEnabled, devToolsTreeDumps < 2 {
            devToolsTreeDumps += 1
            if let dev = browsers.visibleDevToolsWindow { devToolsLog("devtools win \(dev.windowNumber) style \(dev.styleMask.rawValue) close=\(buttonState(dev)) opaque=\(dev.isOpaque)\n" + viewTree(dev.contentView)) }
            if let page = browsers.visibleRuntime?.hostWindow { devToolsLog("page win \(page.windowNumber) style \(page.styleMask.rawValue) close=\(buttonState(page)) opaque=\(page.isOpaque) key=\(page.isKeyWindow)\n" + viewTree(page.contentView)) }
        }
    }
    private var devToolsTreeDumps = 0
    private func buttonState(_ w: NSWindow) -> String {
        guard let b = w.standardWindowButton(.closeButton) else { return "none" }
        return "hidden=\(b.isHidden) alpha=\(b.alphaValue) frame=\(b.frame) superHidden=\(b.superview?.isHidden ?? false)"
    }
    private func viewTree(_ v: NSView?, depth: Int = 0, max: Int = 3) -> String {
        guard let v else { return "(nil)\n" }
        var s = String(repeating: "  ", count: depth) + "\(type(of: v)) \(v.frame) hidden=\(v.isHidden)\n"
        if depth < max { for sub in v.subviews { s += viewTree(sub, depth: depth + 1, max: max) } }
        return s
    }

    /// A normal titled window, like Chrome's undocked "DevTools - <url>" (the
    /// frontend draws under a real title bar).
    private func styleDetachedDevToolsWindow(_ w: NSWindow) {
        guard let window else { return }
        w.styleMask.remove(.fullSizeContentView)
        w.styleMask.insert([.titled, .closable, .miniaturizable, .resizable])
        ChromiumWindowCorners.setSquare(false, for: w)
        ChromiumChildHover.setDocked(false, for: w)
        w.titlebarAppearsTransparent = false
        w.titleVisibility = .visible
        if let url = store.selectedTab?.tab?.url {
            w.title = "DevTools - " + url.replacingOccurrences(of: "^[a-z]+://", with: "", options: .regularExpression)
        }
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { w.standardWindowButton(type)?.isHidden = false }
        w.hasShadow = true
        w.isMovable = true
        w.isOpaque = true
        w.backgroundColor = .windowBackgroundColor
        if let cv = w.contentView {
            cv.layer?.cornerRadius = 0
            cv.layer?.masksToBounds = false
        }
        let f = window.frame
        let size = NSSize(width: min(1100, f.width * 0.8), height: min(760, f.height * 0.8))
        w.setFrame(NSRect(x: f.midX - size.width / 2 + 40, y: f.midY - size.height / 2 - 20, width: size.width, height: size.height), display: true)
        setDevToolsTitleBarInset(w)
    }

    /// CEF's frame view keeps a frameless window's content view at full window size, so
    /// the undocked window's title bar covers the top of the frontend; move the
    /// frontend's layout down by the title bar's height instead (0 when docked).
    private func setDevToolsTitleBarInset(_ w: NSWindow?) {
        let inset = w.map { max(0, $0.frame.height - $0.contentLayoutRect.height) } ?? 0
        let css = inset > 0 ? "body{margin-top:\(Int(inset))px!important;height:calc(100% - \(Int(inset))px)!important}" : ""
        currentBrowser?.executeJavaScript("(function(){var s=document.getElementById('crack-titlebar-inset');"
            + "if(!s){s=document.createElement('style');s.id='crack-titlebar-inset';document.head.appendChild(s);}"
            + "s.textContent='\(css)';})();", inDevTools: true)
    }

    func browserManagerDidAcknowledgeKey(_ event: NSEvent, type: Int, consumed: Bool, fromDebugger: Bool,
                                         contentAnchor: NSView? = nil) {
        guard let window else { return }
        app.handleAcknowledgedKey(event, type: type, consumed: consumed, fromDebugger: fromDebugger,
                                  ownerWindow: window, contentAnchor: contentAnchor ?? shell.contentContainer,
                                  theme: store.focusedSpace.theme)
    }

    func browserManagerHandleKey(_ event: NSEvent) -> Bool {
        #if CRACK_SIDEBAR_LAB
        KeyboardShortcutLab.record("cef.pre", event: event)
        #endif
        app.activateMainWindow(self)
        if tabSwitcher?.handle(event) == true { return true }
        if peek?.handleKey(event) == true { return true }
        return app.handleReservedKey(event)
    }
    func browserManagerHandleUnhandledKey(_ event: NSEvent) -> Bool {
        #if CRACK_SIDEBAR_LAB
        KeyboardShortcutLab.record("cef.unhandled", event: event)
        #endif
        app.activateMainWindow(self)
        if tabSwitcher?.handle(event) == true { return true }
        return app.handleUnhandledKey(event)
    }
    /// A hidden page asked for focus: the Picture in Picture window's "back to tab" button.
    func browserManagerFocusedBrowser(_ tabID: UUID) {
        guard tabID != browsers.visibleTabID else { return }
        // Split view: clicking into another pane focuses it (Arc: focusedContentID
        // follows the click); its toolbar gets the options button and shortcuts act on it.
        // CEF can restore an old child window while show() is creating its
        // replacement, before BrowserManager publishes the new runtime list.
        // Qualify that focus against the committed model, so a detached pane
        // cannot reselect itself through the stale runtime list.
        if store.visiblePaneTabIDs(in: store.focusedSpaceID).contains(tabID) {
            store.selectTab(tabID)
            return
        }
        guard browsers.runtime(for: tabID)?.browser.isInPictureInPicture == true else { return }
        store.selectTab(tabID)
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func browserManagerOpenInternalURL(_ url: String) {
        if let u = URL(string: url) { app.handleInternalURL(u) }
    }

    func browserManagerPageClosedTab(_ tabID: UUID) { closeTab(tabID) }

    // MARK: Tabs

    /// crack://debug?devtoolsjs=…: run script in the current tab's DevTools frontend.
    func debugRunInDevTools(_ script: String) { currentBrowser?.executeJavaScript(script, inDevTools: true) }

    func closeCurrentTab() {
        // ⌘W with tabs picked in the sidebar closes all of them.
        if !sidebarUI.multiSelection.isEmpty {
            let picks = sidebarUI.closablePicks(in: store)
            sidebarUI.clearPicks()
            closeWhenPagesAgree(Array(picks)) { [weak self] agreed in self?.closePickedRows(Set(agreed)) }
            return
        }
        guard let id = store.selectedTabID else { return }
        // A pinned split leaf closes its whole split (closeFocusedTab).
        let row = store.isPinned(id) ? (store.splitContaining(id)?.id ?? id) : id
        closeWhenPagesAgree([row]) { [weak self] agreed in
            guard let self, agreed.contains(row), self.store.item(id)?.isTab == true else { return }
            self.closeFocusedTab(id)
        }
    }

    private func closePickedRows(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        // Picks are sidebar rows: a split row stands for its panes and
        // closes as its group; the open row still goes last.
        let open = store.selectedTabID
        let openRow = open.map { store.splitContaining($0)?.id ?? $0 }
        store.withTabSwitcherArchiveBatch {
            store.withClosedItemsUndo {
                for id in ids where id != openRow {
                    if store.item(id)?.isSplit == true { closeSplitGroup(id) } else { closeTab(id, excluding: ids) }
                }
                if let open, let openRow, ids.contains(openRow) {
                    if openRow != open { closeSplitGroup(openRow) } else { closeFocusedTab(open, excluding: ids) }
                }
            }
        }
    }

    /// Arc closes an item's pages before it removes the item. A page with a
    /// beforeunload handler asks the user first, and an item whose page asks
    /// to stay keeps its place. `close` runs once every page has answered,
    /// with the items whose pages all agreed. Items with no live page close
    /// at once, as before.
    func closeWhenPagesAgree(_ itemIDs: [UUID], close: @escaping ([UUID]) -> Void) {
        var seen = Set<UUID>()
        // An item already waiting for its pages is not asked again.
        let items = itemIDs.filter { !itemsClosingAfterPages.contains($0) && seen.insert($0).inserted }
        var pagesByItem: [UUID: [UUID]] = [:]
        for id in items { pagesByItem[id] = pagesClosing(with: id) }
        let pages = Array(Set(pagesByItem.values.joined()))
        guard pages.contains(where: { browsers.runtime(for: $0) != nil }) else { close(items); return }
        itemsClosingAfterPages.formUnion(items)
        var unanswered = pages.count
        var refused = Set<UUID>()
        // The close itself waits for each page's engine close, as the tab
        // switcher's close does (BrowserManager.requestCloseForTab).
        for page in pages {
            browsers.requestCloseForTab(page) { [weak self] agreed in
                guard let self else { return }
                if !agreed { refused.insert(page) }
                unanswered -= 1
                guard unanswered == 0 else { return }
                self.itemsClosingAfterPages.subtract(items)
                let closing = items.filter { pagesByItem[$0, default: []].allSatisfy { !refused.contains($0) } }
                if !self.closed { close(closing) }
                self.browsers.deferredRuntimeIDs.subtract(pages)
                if !self.closed { self.refresh() }
            }
        }
    }

    private func pagesClosing(with itemID: UUID) -> [UUID] {
        guard let item = store.item(itemID) else { return [] }
        if item.isSplit { return item.children.filter { store.item($0)?.isTab == true } }
        return item.isTab ? [itemID] : []
    }

    private func closeFocusedTab(_ id: UUID, excluding: Set<UUID> = []) {
        // Cmd-W requests the focused leaf. Arc tears down its saved split,
        // but the leaf-only request cannot supply a previous-row destination.
        if store.isPinned(id), let split = store.splitContaining(id) {
            deselectPinnedSplit(split, selecting: nil)
        } else {
            closeTab(id, excluding: excluding)
        }
    }

    /// Today tabs are archived. Pinned tabs and favorites stay; they unload
    /// and return to their pinned page (Arc's close-on-pinned behaviour).
    func closeTab(_ id: UUID, excluding: Set<UUID> = []) {
        guard let item = store.item(id), item.isTab else { return }
        let standalone = store.splitContaining(id) == nil
        if store.isPinned(id) {
            let wasSelected = store.selectedTabID == id
            let destination = wasSelected ? store.pinnedDeselectDestination(id, excluding: excluding) : nil
            _ = store.resetPinnedTab(id)
            unloadLiveContent(id)
            if wasSelected {
                store.selectTab(nil)
                if let destination { store.selectTab(destination) }
            }
        } else {
            store.archiveTab(id, reason: .manual, excluding: excluding)
        }
        if standalone { store.recordTabSwitcherClosure(id) }
    }

    /// The parent cell's control targets the whole split, unlike pane close.
    /// Native pinned deselect preserves the saved group and closes its pages.
    func closeSplitGroup(_ id: UUID) {
        guard let group = store.item(id), group.isSplit else { return }
        guard store.sidebarCloseAction(for: id) == .closeAndKeepPinned else {
            store.archiveSidebarItem(id, reason: .manual)
            return
        }
        deselectPinnedSplit(group, selecting: store.pinnedDeselectDestination(id))
    }

    private func deselectPinnedSplit(_ group: SidebarItem, selecting destination: UUID?) {
        for child in group.children where store.item(child)?.isTab == true {
            _ = store.resetPinnedTab(child)
            unloadLiveContent(child)
        }
        store.recordTabSwitcherClosure(group.id)
        store.selectTab(nil)
        if let destination { store.selectTab(destination) }
    }

    /// Arc presents a text-input sheet. Save converts the text with
    /// URL(looseString:) and does nothing when that yields no URL.
    func editPinnedPage(_ id: UUID) {
        guard let tab = store.item(id)?.tab, store.isPinned(id), let window else { return }
        // The pinned home's favicon. Which image Arc passes is not known.
        let favicon = app.favicons.image(forKey: tab.pinnedFaviconKey ?? FaviconCache.key(for: tab.savedURL))
            ?? app.favicons.image(forKey: tab.faviconKey)
        var token: BrowserDialogToken?
        token = BrowserDialogPresenter.shared.present(.editPinnedURL(tab.savedURL, favicon: favicon), for: window) {
            [weak self] response in
            defer { token = nil }
            guard response == .primary, let self, let text = token?.text,
                  let url = SidebarExternalNavigation.looseURL(text),
                  self.store.editPinnedURL(id, to: url.absoluteString) else { return }
            if let url = self.store.item(id)?.tab?.url { self.browsers.runtime(for: id)?.browser.loadURL(url) }
        }
    }

    func sidebarTabDisplayTitle(_ item: SidebarItem, observesLoadedTabs: Bool = true) -> String {
        // Register binding lifetime changes with SwiftUI's observation scope.
        // Looking up a runtime never creates or activates a browser. Sidebar
        // rows observe only their own binding through SidebarRowState.isLoaded.
        if observesLoadedTabs { _ = sidebarUI.loadedTabIDs }
        let source = browsers.runtime(for: item.id).map {
            SidebarPageTitleSource(title: $0.browser.currentTitle, url: $0.browser.currentURL)
        }
        return item.sidebarDisplayTitle(livePage: source)
    }

    func canResetPinnedTab(_ id: UUID) -> Bool {
        store.canResetPinnedTab(id, currentURL: browsers.runtime(for: id)?.browser.currentURL)
    }

    func replacePinnedTab(_ id: UUID) {
        guard store.isPinned(id), let tab = store.item(id)?.tab,
              let runtime = browsers.runtime(for: id),
              let page = PinnedPageSnapshot(url: runtime.browser.currentURL, title: runtime.browser.currentTitle,
                                            faviconKey: tab.siteFaviconSnapshotKey) else { return }
        // This is a save, so reconciliation must not schedule a browser load.
        runtime.lastModelURL = page.url
        store.setPinnedHomeToCurrent(id, page: page)
    }

    func resetPinnedTab(_ id: UUID) {
        guard let tab = store.item(id)?.tab, store.isPinned(id) else { return }
        // Own this model navigation before publishing it. A refresh can run
        // before Chromium reports the new address and must not load it again.
        let runtime = browsers.runtime(for: id)
        runtime?.lastModelURL = tab.savedURL
        guard let home = store.resetPinnedTab(id) else { return }
        runtime?.browser.loadURL(home)
        if !store.visiblePaneTabIDs(in: store.focusedSpaceID).contains(id) { store.selectTab(id) }
    }

    func separateCurrentPageFromPinned(_ id: UUID) {
        _ = transferCurrentSavedPage(id, fromFavoriteSelection: false)
    }

    private func favoriteMouseDown(_ id: UUID, event: NSEvent) -> Bool {
        guard store.isFavorite(id),
              FavoriteSelectionAction(modifiers: event.modifierFlags, clickCount: event.clickCount,
                                      isMouseDown: event.type == .leftMouseDown,
                                      isMultiSelected: sidebarUI.multiSelection.contains(id),
                                      isSpacesPresentation: !isLibraryVisible) == .resetAndSeparate else { return false }
        // Native's missing-WebContent branch selects only an item that is not
        // already visible. Preserve an existing pane's focus/activation state.
        if browsers.runtime(for: id)?.browser.currentURL.isEmpty != false
            || !transferCurrentSavedPage(id, fromFavoriteSelection: true) {
            if !store.visiblePaneTabIDs(in: store.focusedSpaceID).contains(id) { store.selectTab(id) }
        }
        return true
    }

    @discardableResult
    private func transferCurrentSavedPage(_ id: UUID, fromFavoriteSelection: Bool) -> Bool {
        // There must be a live page to detach; creating another browser from
        // its URL would lose the state/history that Arc transfers intact.
        guard browsers.canReassignRuntime(from: id, toProfileID: store.focusedProfileID),
              let separated = fromFavoriteSelection
                ? store.separateCurrentPageFromFavoriteSelection(id)
                : store.separateCurrentPageFromPinned(id) else { return false }
        guard browsers.reassignRuntime(from: id, to: separated.id) else { return false }
        sidebarUI.clearPicks(anchor: id)
        refresh()
        showToast(.backgroundTabCreated(separated.id)) { [weak self] in
            guard let self, self.store.item(separated.id)?.isTab == true else { return }
            self.store.selectTab(separated.id)
        }
        return true
    }

    func cycleTab(_ delta: Int) {
        let tabs = store.visibleTabs(in: store.focusedSpaceID)
        guard !tabs.isEmpty else { return }
        let idx = store.selectedTabID.flatMap { id in tabs.firstIndex { $0.id == id } } ?? -1
        let n = tabs.count
        store.selectTab(tabs[((idx + delta) % n + n) % n].id)
    }

    /// The two registered recent-tab commands share one modal session. Their
    /// input priority was already resolved by AppDelegate/CEF before entry.
    func cycleRecentTabs(forward: Bool) {
        guard !closed, let window else { return }
        if let tabSwitcher, tabSwitcher.isActive { tabSwitcher.advance(forward: forward); return }
        let candidates = store.tabSwitcherCandidates()
        guard !candidates.isEmpty else { return }
        let token = UUID()
        tabSwitcherToken = token
        tabSwitcherProfileID = store.focusedProfileID
        tabSwitcherOriginalCurrentRowID = store.selectedTabID.map { store.splitContaining($0)?.id ?? $0 }
        tabSwitcherExcludedIDs = []
        tabSwitcherCandidates = candidates
        let controller = TabSwitcherController(ownerWindow: window,
            items: makeTabSwitcherItems(candidates),
            focusedItemID: store.tabSwitcherInitialFocus(in: candidates, forward: forward),
            requestedAt: Date(), palette: store.focusedSpace.theme.palette,
            bindings: { [weak self] in
                (self?.app.bindings.validShortcut(for: "recentTab"),
                 self?.app.bindings.validShortcut(for: "recentTabBackward"))
            }, onComplete: { [weak self] id, shouldSelect in
                guard let self, self.tabSwitcherToken == token else { return }
                self.tabSwitcherToken = nil
                self.tabSwitcherProfileID = nil
                self.tabSwitcher = nil
                self.tabSwitcherCandidates = []
                self.tabSwitcherOriginalCurrentRowID = nil
                self.tabSwitcherExcludedIDs = []
                self.tabSwitcherSnapshots.cancel()
                guard shouldSelect, !self.closed, let id, let row = self.store.item(id) else { return }
                let target: UUID?
                if row.isTab { target = row.id }
                else if row.isSplit {
                    target = row.split?.focusTabID.flatMap { self.store.item($0)?.isTab == true ? $0 : nil }
                        ?? row.children.first { self.store.item($0)?.isTab == true }
                } else { target = nil }
                guard let target else { return }
                self.store.selectTab(target)
                self.refresh()
                self.focusVisiblePageIfBrowsing()
            }, onClose: { [weak self] id in self?.closeTabSwitcherItem(id) })
        tabSwitcher = controller
        controller.start()
        guard controller.isActive else { return }
        requestTabSwitcherSnapshots()
    }

    private func makeTabSwitcherItems(_ candidates: [TabSwitcherCandidate]) -> [TabSwitcherItem] {
        candidates.map { candidate in
            let components = candidate.componentIDs.compactMap { id -> TabSwitcherItem.Component? in
                guard let item = store.item(id), let tab = item.tab else { return nil }
                let icon = CrackIconResources.nsImage(for: item.customIcon, size: 16)
                    ?? app.favicons.image(forKey: tab.faviconKey)
                let snapshot = tabSwitcherSnapshots.cachedImage(for: id, browser: browsers.runtime(for: id)?.browser)
                return .init(id: id, title: item.displayTitle, icon: icon, snapshot: snapshot,
                             templateTitle: isIncognito && snapshot == nil ? item.displayTitle : nil,
                             captureIndicator: browsers.runtime(for: id)?.mediaCapture.indicator)
            }
            var result = TabSwitcherItem(id: candidate.id, components: components,
                isVertical: candidate.orientation == .vertical, isHidden: candidate.isHidden)
            if let row = store.item(candidate.id), row.isSplit,
               row.customIcon != nil || row.title?.isEmpty == false {
                result.customInfo = .init(icon: CrackIconResources.nsImage(for: row.customIcon, size: 16),
                                          title: row.title.flatMap { $0.isEmpty ? nil : $0 } ?? row.displayTitle)
            }
            return result
        }
    }

    private func requestTabSwitcherSnapshots(refreshing tabID: UUID? = nil) {
        guard let controller = tabSwitcher, controller.isActive else { return }
        let scale = window?.backingScaleFactor ?? 1
        let size = NSSize(width: TabSwitcherLayout.itemWidth * scale, height: TabSwitcherLayout.itemHeight * scale)
        let browser: (UUID) -> CrackBrowser? = { [weak self] id in self?.browsers.runtime(for: id)?.browser }
        let update: (UUID, NSImage) -> Void = { [weak controller] id, image in controller?.updateSnapshot(tabID: id, image: image) }
        if let tabID {
            tabSwitcherSnapshots.refresh(tabID, maximumPixelSize: size, browser: browser, update: update)
        } else {
            tabSwitcherSnapshots.request(Set(controller.items.flatMap { $0.components.map(\.id) }),
                freshIDs: Set(browsers.visibleTabIDs),
                maximumPixelSize: size, browser: browser, update: update)
        }
    }

    /// Arc's switcher delegates to the normal item-close subsystem. The Crack
    /// adapter delegates each pane to that same existing close path; it does
    /// not select a highlighted background item in order to close it.
    private func closeTabSwitcherItem(_ id: UUID) {
        guard let candidate = tabSwitcherCandidates.first(where: { $0.id == id }),
              tabSwitcherClosingRows.insert(id).inserted else { return }
        let current = store.selectedTabID
        let order = candidate.componentIDs.filter { $0 != current } + candidate.componentIDs.filter { $0 == current }
        closeTabSwitcherComponents(rowID: id, remaining: order, accepted: [])
    }

    private func closeTabSwitcherComponents(rowID: UUID, remaining: [UUID], accepted: [UUID]) {
        guard !closed else {
            browsers.deferredRuntimeIDs.subtract(accepted)
            tabSwitcherClosingRows.remove(rowID)
            return
        }
        guard let first = remaining.first else {
            // Mutate the sidebar only after the engine accepted every pane.
            // A pending beforeunload confirmation keeps the card and order.
            store.withTabSwitcherArchiveBatch {
                let closedIDs = Set(accepted)
                let closeAccepted = {
                    for tabID in accepted { self.closeTab(tabID, excluding: closedIDs) }
                }
                // A switcher card with multiple components closes a split row. Like
                // archiving the row from the sidebar, it is one closed step, so Undo
                // and Restore Last Closed bring the split back whole.
                store.withClosedItemsUndo {
                    if accepted.count > 1 { store.withClosedRowStep(rowID: rowID, redo: .sidebarItem(rowID), closeAccepted) }
                    else { closeAccepted() }
                }
                if let selected = store.selectedTabID, accepted.contains(selected) { store.selectTab(nil) }
                store.recordTabSwitcherClosure(rowID)
                if tabSwitcher?.isActive == true { tabSwitcherExcludedIDs.insert(rowID) }
            }
            browsers.deferredRuntimeIDs.subtract(accepted)
            tabSwitcherClosingRows.remove(rowID)
            reconcileTabSwitcher()
            refresh()
            if NSApp.isActive { focusVisiblePageIfBrowsing() }
            return
        }
        browsers.requestCloseForTab(first) { [weak self] success in
            guard let self else { return }
            if success {
                self.closeTabSwitcherComponents(rowID: rowID, remaining: Array(remaining.dropFirst()),
                                                accepted: accepted + [first])
            } else {
                self.browsers.deferredRuntimeIDs.subtract(accepted)
                self.tabSwitcherClosingRows.remove(rowID)
                self.refresh()
                if NSApp.isActive { self.focusVisiblePageIfBrowsing() }
            }
        }
    }

    private func reconcileTabSwitcher() {
        guard let controller = tabSwitcher, controller.isActive else { return }
        let previous = tabSwitcherCandidates
        let candidates = store.tabSwitcherCandidates(excluding: tabSwitcherExcludedIDs,
            priorOrder: previous.map(\.id), originalCurrentRowID: tabSwitcherOriginalCurrentRowID)
        guard !candidates.isEmpty else { controller.cancel(); return }
        let focused: UUID?
        if let id = controller.session.focusedItemID, candidates.contains(where: { $0.id == id }) {
            focused = id
        } else {
            // First/exact(oldIndex)/last target after removal.
            let index = previous.firstIndex { $0.id == controller.session.focusedItemID } ?? 0
            if index == 0 { focused = candidates.first?.id }
            else if index == previous.count - 1 { focused = candidates.last?.id }
            else if candidates.indices.contains(index) { focused = candidates[index].id }
            else {
                // A CEF/model batch can remove more than one row before this
                // facade observes it. Reject an invalid ordinal rather than
                // passing it into Arc's bounds-checked exact-index branch.
                controller.cancel()
                return
            }
        }
        let oldItems = Dictionary(uniqueKeysWithValues: controller.items.map { ($0.id, $0) })
        let items = makeTabSwitcherItems(candidates).map { fresh -> TabSwitcherItem in
            // Arc reuses the old card payload, including addressed snapshot
            // updates, and changes only its reserve visibility on rebuild.
            var item = oldItems[fresh.id] ?? fresh
            item.isHidden = fresh.isHidden
            return item
        }
        let changedComponents = Set(controller.items.flatMap { $0.components.map(\.id) })
            != Set(items.flatMap { $0.components.map(\.id) })
        tabSwitcherCandidates = candidates
        controller.rebuild(items: items, focusedItemID: focused,
                           palette: store.focusedSpace.theme.palette)
        if changedComponents { requestTabSwitcherSnapshots() }
    }

    /// Arc completeCloseSidebarItems/completeDeleteSpace, not a general model
    /// refresh: compute the old ordinal, remove the old focused key and payload,
    /// then append current recency and apply that ordinal unconditionally.
    private func reconcileTabSwitcherAfterArchive(_ closedIDs: Set<UUID>) {
        guard !closed, !closedIDs.isEmpty, let controller = tabSwitcher, controller.isActive else { return }
        guard tabSwitcherProfileID == store.focusedProfileID else { controller.cancel(); return }
        let plan = TabSwitcherCloseRebuild(priorOrder: controller.items.map(\.id),
                                          focusedItemID: controller.session.focusedItemID)
        let currentRow = store.selectedTabID.map { store.splitContaining($0)?.id ?? $0 }
        let candidates = store.tabSwitcherCandidates(excluding: tabSwitcherExcludedIDs.union(closedIDs),
            priorOrder: plan.priorOrder, originalCurrentRowID: currentRow)
        // Arc's exact-index branch traps on an invalid index. A coalesced Crack
        // model batch instead cancels when that ordinal no longer exists.
        guard let focused = plan.focusedID(in: candidates) else { controller.cancel(); return }
        let oldItems = Dictionary(uniqueKeysWithValues: controller.items
            .filter { $0.id != plan.discardedPayloadID }.map { ($0.id, $0) })
        let items = makeTabSwitcherItems(candidates).map { fresh -> TabSwitcherItem in
            var item = oldItems[fresh.id] ?? fresh
            item.isHidden = fresh.isHidden
            return item
        }
        tabSwitcherOriginalCurrentRowID = currentRow
        tabSwitcherCandidates = candidates
        controller.rebuild(items: items, focusedItemID: focused, palette: store.focusedSpace.theme.palette)
        requestTabSwitcherSnapshots()
    }

    /// Zoom In and Zoom Out show the resulting zoom, also at either end of the scale.
    func zoom(by delta: Double) {
        guard let b = currentBrowser else { return }
        let current = BrowserZoom.factor(forCEFLevel: b.zoomLevel())
        let next = BrowserZoom.nextFactor(from: current, increasing: delta > 0)
        if let next { b.setZoomLevel(BrowserZoom.cefLevel(for: next)) }
        showToast(.zoomChanged(CrackToastContent.zoomLabel(factor: next ?? BrowserZoom.step(nearest: current))))
    }

    /// Actual Size shows the zoom only when it changes it.
    func resetZoom() {
        guard let b = currentBrowser else { return }
        let current = BrowserZoom.factor(forCEFLevel: b.zoomLevel())
        b.setZoomLevel(0)
        if !BrowserZoom.equal(current, 1) { showToast(.zoomChanged(CrackToastContent.zoomLabel(factor: 1))) }
    }

    /// Arc's interactive page capture; rendering comes from the addressed CEF viewport.
    func capturePage() { showPageCapture() }

    func setToolbarVisible(_ visible: Bool) {
        guard store.settings.showToolbar != visible else { return }
        store.settings.showToolbar = visible
    }

    // MARK: Sidebar

    /// Arc MainMenuAction.focusSidebar (0x26), not revealTabInSidebar (0x4f).
    /// With the toolbar shown it rings the current row for 3 seconds, as in Arc.
    /// With it hidden the sidebar takes the keyboard (SidebarKeyboardNavigationView),
    /// Crack's own behavior; pressing it again ends that.
    func revealCurrentTab() {
        guard !closed, window?.attachedSheet == nil else { return }
        hideLibrary(focusPage: false)
        let row = store.selectedTabID.flatMap { store.revealCurrentSidebarItem($0) }
        if store.settings.showToolbar {
            if let row {
                sidebarUI.toggleRevealAttention(row)
                if sidebarUI.revealAttentionID != nil { setFloatingSidebar(true) }
            }
            return
        }
        if isSidebarKeyboardNavigating {
            endSidebarKeyboardNavigation()
            return
        }
        beginSidebarKeyboardNavigation(highlighting: row)
    }

    private func beginSidebarKeyboardNavigation(highlighting row: UUID?) {
        guard let window else { return }
        if commandBar.isOpen { commandBar.close() }
        if sidebarKeyboard.superview !== shell { shell.addSubview(sidebarKeyboard) }
        window.makeKeyAndOrderFront(nil)
        guard window.makeFirstResponder(sidebarKeyboard) else { return }
        isSidebarKeyboardNavigating = true
        sidebarUI.revealKeyboardItemID = row
        setFloatingSidebar(true)
        // Any press ends the navigation before it is handled, as leaving a
        // text field would.
        sidebarKeyboardMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            MainActor.assumeIsolated { self?.endSidebarKeyboardNavigation(hidingFloatingSidebar: false) }
            return event
        }
    }

    /// Ends the navigation and, unless another responder is taking it, gives
    /// the keyboard back to the page. Keys hide a floating sidebar at once;
    /// after a press or a focus change it follows the pointer as usual.
    private func endSidebarKeyboardNavigation(returningFocus: Bool = true, hidingFloatingSidebar: Bool = true) {
        guard isSidebarKeyboardNavigating else { return }
        isSidebarKeyboardNavigating = false
        sidebarUI.revealKeyboardItemID = nil
        if let sidebarKeyboardMouseMonitor { NSEvent.removeMonitor(sidebarKeyboardMouseMonitor) }
        sidebarKeyboardMouseMonitor = nil
        if returningFocus, !closed, let window, window.firstResponder === sidebarKeyboard {
            window.makeFirstResponder(nil)
            currentBrowser?.setFocused(true)
        }
        if hidingFloatingSidebar { setFloatingSidebar(false) }
    }

    /// Up and Down follow the sidebar's displayed order without wrapping;
    /// past either end nothing is highlighted, and from there Up takes the
    /// last row and Down the first. Return with no highlight only ends the
    /// navigation; a folder toggles and keeps it; any other row ends it and
    /// is selected.
    private func performSidebarKeyboardCommand(_ command: SidebarKeyboardNavigationView.Command) {
        guard isSidebarKeyboardNavigating else { return }
        switch command {
        case .move(let delta):
            let next = store.adjacentSidebarRevealItem(to: sidebarUI.revealKeyboardItemID, forward: delta > 0)
            sidebarUI.revealKeyboardItemID = next
            if let next { store.scrollToHighlightedSidebarItem(next) }
        case .open:
            guard let id = sidebarUI.revealKeyboardItemID, let item = store.item(id) else {
                endSidebarKeyboardNavigation()
                return
            }
            if item.isFolder {
                store.setExpanded(id, !store.isExpanded(id))
            } else {
                let tab = item.split?.focusTabID ?? (item.isTab ? id : item.children.first)
                endSidebarKeyboardNavigation()
                if let tab { store.selectTab(tab) }
            }
        case .end:
            endSidebarKeyboardNavigation()
        }
    }

    func toggleSidebar() {
        store.prefs.sidebarVisible.toggle()
        if !store.prefs.sidebarVisible { setFloatingSidebar(false) }
    }

    /// Arc's floating sidebar lives in its own panel above the page windows (see FloatingSidebarController).
    private(set) var floatingSidebar: FloatingSidebarController?

    private func setFloatingSidebar(_ show: Bool) {
        guard !show || !isLibraryVisible else { return }
        guard let floatingSidebar else { return }
        if show { if !store.prefs.sidebarVisible { floatingSidebar.show() } } else { floatingSidebar.hide(animated: true) }
    }

    private func installFloatingSidebar() {
        guard let window, floatingSidebar == nil else { return }
        let f = FloatingSidebarController(shell: shell, window: window, palette: { [weak self] in
            self?.store.focusedSpace.theme.palette ?? SpaceCreationDefaults.theme().palette
        })
        f.pager = SpacePager(store: store, ui: sidebarUI)
        f.sidebarHidden = { [weak self] in self.map { !$0.store.prefs.sidebarVisible && !$0.isLibraryVisible } ?? false }
        f.keepShown = { [weak self] in
            guard let self else { return false }
            return self.isSidebarKeyboardNavigating || self.sidebarUI.revealAttentionID != nil
                || self.sidebarMenuIsOpen
        }
        f.forwardedSpaceSwipeScroll = { [weak self] event in
            self?.spaceSwiper?.receiveForwardedScroll(event) ?? false
        }
        wireSidebarResize(f.resizeRegion)
        f.install()
        floatingSidebar = f
    }

    // MARK: Sidebar resizing

    /// The anchored sidebar's strip and the floating sidebar's strip drive the
    /// same gesture.
    private func wireSidebarResize(_ region: SidebarResizeRegionView) {
        region.onBegin = { [weak self] in self?.beginSidebarResize() }
        region.onChange = { [weak self] translation, velocity in
            self?.changeSidebarResize(translation: translation, velocity: velocity)
        }
        region.onEnd = { [weak self] translation, cancelled in
            self?.endSidebarResize(translation: translation, cancelled: cancelled)
        }
        region.onDoubleClick = { [weak self] in
            self?.commitSidebarWidth(SidebarResizeGesture.Metrics.defaultWidth)
        }
    }

    private func beginSidebarResize() {
        sidebarResize = SidebarResizeGesture(widthOnBegin: shell.sidebarWidth, anchoredOnBegin: store.prefs.sidebarVisible)
        sidebarResizeWidth = shell.sidebarWidth
        floatingSidebar?.isResizing = true
    }

    private func changeSidebarResize(translation: CGFloat, velocity: CGFloat) {
        guard var gesture = sidebarResize else { return }
        let change = gesture.changed(translation: translation, velocity: velocity, now: ProcessInfo.processInfo.systemUptime)
        sidebarResize = gesture
        if change.haptic { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }
        guard change.width != sidebarResizeWidth else { return }
        sidebarResizeWidth = change.width
        layoutSidebarResize(width: change.width, anchored: gesture.anchoredOnBegin)
    }

    /// A zero width previews the hidden sidebar: the anchored sidebar gives its
    /// room to the page, the floating one disappears. Neither is animated.
    private func layoutSidebarResize(width: CGFloat, anchored: Bool) {
        let previewsHidden = width == 0
        if anchored {
            shell.sidebarResizePreviewsHidden = previewsHidden
            if shell.sidebarVisible == previewsHidden { shell.sidebarVisible = !previewsHidden }
        } else {
            floatingSidebar?.resizePreviewsHidden = previewsHidden
        }
        if !previewsHidden { shell.sidebarWidth = width }
        shell.layoutSubtreeIfNeeded()
        floatingSidebar?.reposition()
    }

    private func endSidebarResize(translation: CGFloat, cancelled: Bool) {
        guard let gesture = sidebarResize else { return }
        sidebarResize = nil
        let completion = cancelled ? gesture.cancelled : gesture.ended(translation: translation, currentWidth: sidebarResizeWidth)
        if gesture.anchoredOnBegin {
            shell.sidebarResizePreviewsHidden = false
            // Dragged narrow and released: the window already shows the hidden layout.
            if !completion.hidesSidebar, !shell.sidebarVisible { shell.sidebarVisible = true }
        } else {
            floatingSidebar?.resizePreviewsHidden = false
        }
        commitSidebarWidth(completion.width)
        floatingSidebar?.isResizing = false
        if completion.hidesSidebar, store.prefs.sidebarVisible {
            toggleSidebar()
            showHideSidebarShortcutToastOnce()
        }
    }

    /// The first time the sidebar is hidden by dragging its edge, a toast at
    /// the window's corner names the shortcut that shows and hides it. The
    /// mark is the application's, not the window's or an incognito session's.
    private func showHideSidebarShortcutToastOnce() {
        let settings = app.rootStore.settings
        guard !settings.hasHiddenSidebarWithGesture, let window,
              let shortcut = app.bindings.validShortcut(for: "toggleSidebar") else { return }
        app.showToast(.didHideSidebarWithGesture(shortcut: shortcut), ownerWindow: window,
                      contentAnchor: shell.contentContainer, theme: store.focusedSpace.theme, windowScoped: true)
        app.rootStore.settings.hasHiddenSidebarWithGesture = true
    }

    private func commitSidebarWidth(_ width: CGFloat) {
        shell.sidebarWidth = width
        lastSidebarWidth = width
        store.prefs.sidebarWidth = Double(width)
        shell.layoutSubtreeIfNeeded()
        floatingSidebar?.reposition()
    }

    /// Preserve page focus for non-selecting sidebar presses and route native
    /// transient-window clicks only while this browser window already owns focus.
    private func installChildClickMonitor() {
        childClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseUp, .rightMouseUp, .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                if self.peek?.interceptSourceMouseDown(event) == true {
                    self.peekBlockedMouseButtons.insert(event.buttonNumber)
                    return nil
                }
                // A release can occur outside the application. A fresh press
                // starts a new sequence even if that old release was not seen.
                self.peekBlockedMouseButtons.remove(event.buttonNumber)
            case .leftMouseUp, .rightMouseUp, .otherMouseUp:
                if self.peekBlockedMouseButtons.remove(event.buttonNumber) != nil { return nil }
                return event
            default:
                return self.peekBlockedMouseButtons.contains(event.buttonNumber) ? nil : event
            }
            if self.ownsCaptureTransient(event.window) { return event }
            if self.isLibraryVisible, event.window === self.window,
               self.window?.attachedSheet == nil,
               self.shell.contentContainer.frame.contains(self.shell.convert(event.locationInWindow, from: nil)) {
                self.hideLibrary()
                return nil
            }
            // Sidebar presses that retain the selected page must preserve its
            // first responder before AppKit dispatch, avoiding a DOM blur.
            if event.type == .leftMouseDown, NSApp.isActive,
               let shellWindow = self.window as? CrackWindow, let target = event.window,
               target === shellWindow || (target is FloatingSidebarPanel && target.parent === shellWindow),
               let key = NSApp.keyWindow,
               self.peek?.ownsNativeInputWindow(key) == true ||
                  (key === shellWindow && self.pageHoldsFirstResponder(in: shellWindow)),
               shellWindow.attachedSheet == nil, let content = target.contentView {
                // Pane hosting: the page is the shell window's first responder, so the
                // press must not move the first responder instead of the key window.
                let pageInShell = key === shellWindow
                let hit = content.hitTest(content.convert(event.locationInWindow, from: nil))
                if hit is SidebarOverflowHostingView, !event.modifierFlags.contains(.control) {
                    if let panel = target as? FloatingSidebarPanel {
                        panel.preserveChildKey(forSidebarPress: event)
                        return event
                    }
                    if pageInShell { shellWindow.preservePageFirstResponder(forSidebarPress: event) }
                    else { shellWindow.preserveChildKey(forSidebarPress: event) }
                } else if target === shellWindow, let row = hit as? SidebarRowInteractionView,
                          row.preservesKeyWindow(for: event) {
                    if pageInShell { shellWindow.preservePageFirstResponder(forSidebarPress: event) }
                    else { shellWindow.preserveChildKey(forSidebarPress: event) }
                } else if hit is SidebarResizeRegionView, let panel = target as? FloatingSidebarPanel {
                    // Resizing the floating sidebar leaves the page its keyboard focus.
                    panel.preserveChildKey(forSidebarPress: event)
                    return event
                }
            }
            guard let window = self.window, let target = event.window, target.parent === window,
                  !target.isKeyWindow, target.canBecomeKey, NSApp.isActive,
                  let key = NSApp.keyWindow, key === window || key.parent === window else { return event }
            target.makeKey()
            return event
        }
    }

    /// Pane hosting. Arc observes the window's first responder and, when nothing
    /// holds it, defaults to the focused window content. Arc's responder registry
    /// and pending window are not reproduced; the eligibility checks below are
    /// Crack's existing page-focus conditions.
    private func installPaneFirstResponderDefault() {
        guard paneFirstResponderObservation == nil, let window else { return }
        paneFirstResponderObservation = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
            // The change is still being delivered; decide once it has settled.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.focusPageIfNothingHoldsFocus() } }
        }
    }

    private func focusPageIfNothingHoldsFocus() {
        guard let window, !closed, NSApp.isActive, window.isKeyWindow,
              window.firstResponder == nil || window.firstResponder === window,
              window.attachedSheet == nil, !isLibraryVisible, peek == nil, !commandBar.isOpen,
              !isFindBarVisible, sidebarUI.developerURLEditSession == nil, !isPageCaptureActive,
              NSEvent.pressedMouseButtons == 0 else { return }
        currentBrowser?.setFocused(true)
    }

    /// Pane hosting: whether a page view of this controller is `window`'s first responder.
    private func pageHoldsFirstResponder(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder as? NSView else { return false }
        return browsers.runtimes.values.contains { responder.isDescendant(of: $0.browser.containerView) }
    }

    /// Page focus stays inside the main document window. Transient panels retain
    /// the existing window-family restoration and sheet lifecycle.
    private func installWindowFamilyFocus() {
        installPaneFirstResponderDefault()
        windowFamilyObservers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let target = notification.object as? NSWindow else { return }
                self?.resignDeveloperURLFieldIfPageBecameKey(target)
            }
        })
        if let window {
            windowFamilyObservers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didResignMainNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.sidebarUI.cancelPendingFolderRename() }
            })
            windowFamilyObservers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didEndSheetNotification, object: window, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.presentNextBeforeUnloadPrompt() }
            })
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            windowFamilyObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window,
                          let target = notification.object as? NSWindow,
                          !self.ownsCaptureTransient(target),
                          target.parent === window, target.isKeyWindow,
                          !window.isMainWindow else { return }
                    // AppKit can notify while _changeJustMain/orderOut is
                    // still active. Promoting its parent synchronously here
                    // re-enters that transaction and raises an exception.
                    DispatchQueue.main.async { [weak self, weak window, weak target] in
                        guard let self, !self.closed, let window, let target,
                              window.isVisible, target.isVisible, target.parent === window,
                              target.isKeyWindow, !window.isMainWindow else { return }
                        window.makeMain()
                    }
                }
            })
        }
    }

    private func installWebContentWindowDrag() {
        let drag = WebContentWindowDrag { [weak self] event in
            guard let self, !self.closed, !self.isLibraryVisible,
                  !self.commandBar.isOpen, !self.shell.contentFullscreen,
                  let window = self.window, !window.styleMask.contains(.fullScreen),
                  window.attachedSheet == nil else { return nil }
            // The grabber is the top strip of the pressed page view.
            guard event.window === window else { return nil }
            guard event.type == .leftMouseDown else { return window }
            let point = window.convertPoint(toScreen: event.locationInWindow)
            guard let hit = window.contentView?.hitTest(event.locationInWindow),
                  let paneID = self.browsers.visibleTabIDs.first(where: {
                      guard let view = self.browsers.runtime(for: $0)?.browser.containerView else { return false }
                      return hit.isDescendant(of: view)
                  }),
                  let view = self.browsers.runtime(for: paneID)?.browser.containerView else { return nil }
            let pageFrame = window.convertToScreen(view.convert(view.bounds, to: nil))
            guard WebContentWindowDrag.containsStart(point, pageFrame: pageFrame,
                                                    toolbarHeight: self.shell.toolbarHeight(for: paneID)) else { return nil }
            return window
        }
        drag.install()
        webContentWindowDrag = drag
    }

    private func installSwipeMonitor() {
        spaceSwiper = WindowSpaceSwipeController(owner: self)
        (window as? CrackWindow)?.forwardedSpaceSwipeScroll = { [weak self] event in
            self?.spaceSwiper?.receiveForwardedScroll(event) ?? false
        }
    }

    // MARK: Extensions

    private let siteControlCenter = SiteControlCenterPopover()
    /// The open Boost editor of this window, if any (MainWindowController+Boosts.swift).
    var boostEditor: BoostEditorPanelController?
    /// The dock plus button's ArcMenu while shown or dismissing (Arc
    /// SidebarDockViewController.plusButtonMenu).
    var plusMenu: CrackArcMenu?
    /// The narrow sidebar header's More menu while shown or dismissing (Arc
    /// BrowserNavigationButtons.moreButtonMenu).
    var moreMenu: CrackArcMenu?

    /// Screen y of the focused card's toolbar bottom (its top edge when the toolbar is hidden),
    /// and the card's right edge.
    private func toolbarBottomOnScreen() -> (y: CGFloat, cardMaxX: CGFloat)? {
        guard let window else { return nil }
        let card = shell.focusedCard.map { shell.contentContainer.convert($0.frame, to: nil) }
            ?? shell.convert(shell.contentContainer.frame, to: nil)
        let onScreen = window.convertToScreen(card)
        return (onScreen.maxY - shell.focusedToolbarHeight, onScreen.maxX)
    }

    /// The sidebar pill can coexist with a Developer ContentPanel or split toolbar.
    private func sidebarURLBarBottomOnScreen() -> CGFloat? {
        let host = shell.sidebarHost
        guard let w = host.window else { return nil }
        let rect = w.convertToScreen(host.convert(host.bounds, to: nil))
        // SidebarTopBar: title area, 2 pt, then the 36 pt pill.
        return rect.maxY - CrackMetrics.titleAreaHeight - 2 - 36
    }

    func browserManagerPermissionAnchor(for tabID: UUID) -> SitePermissionPresenter.Anchor? {
        guard !isLibraryVisible, peek == nil, !commandBar.isOpen,
              let card = shell.card(for: tabID), let runtime = browsers.runtime(for: tabID) else { return nil }
        let dark = store.focusedSpace.theme.palette.isDark
        let toolbar = card.toolbarHost
        if !toolbar.isHidden, !toolbar.bounds.isEmpty {
            return .init(view: toolbar, rect: toolbar.bounds, dark: dark, pageTitle: runtime.browser.currentTitle)
        }
        let sidebar = shell.sidebarHost
        if let sidebarWindow = sidebar.window, sidebarWindow.isVisible,
           !sidebar.isHiddenOrHasHiddenAncestor, let y = sidebarURLBarBottomOnScreen() {
            let screen = sidebarWindow.convertToScreen(sidebar.convert(sidebar.bounds, to: nil))
            let bar = NSRect(x: screen.minX, y: y, width: screen.width, height: 36)
            return .init(view: sidebar, rect: sidebar.convert(sidebarWindow.convertFromScreen(bar), from: nil),
                         dark: dark, pageTitle: runtime.browser.currentTitle)
        }
        let bounds = card.bounds
        let top = NSRect(x: bounds.midX, y: card.isFlipped ? bounds.minY : bounds.maxY - 1, width: 1, height: 1)
        return .init(view: card, rect: top, dark: dark, pageTitle: runtime.browser.currentTitle)
    }

    /// Runs an extension's toolbar action on the focused page (Arc's toolbar and Site
    /// Control Center buttons, the Extensions menu). Its popup opens in a
    /// BrowserExtensionWindow wherever it was clicked from (Arc anchors it to the
    /// window, not to the button).
    func runExtensionAction(_ id: String) {
        guard app.isCommandEnabled("runExtension", in: self),
              ExtensionStore.forProfile(store.focusedProfile.id).entries.contains(where: { $0.extensionID == id }) else { return }
        if let browser = currentBrowser, ExtensionActions.shared.run(id, on: browser) { return }
        openExtensionPopupPage(id, anchor: extensionFallbackAnchor())
    }

    /// The fallback window's top-right point, where a BrowserExtensionWindow of its
    /// width would hang (40 pt in from the anchor's right edge, 10 pt below its top).
    private func extensionFallbackAnchor() -> NSPoint? {
        guard let window else { return nil }
        switch browserExtensionWindowAnchor {
        case .sidebar(let maxX):
            return window.convertPoint(toScreen: NSPoint(x: max(maxX - 40, 40 + 360), y: window.frame.height - 10))
        case .content(let view):
            let rect = view.convert(view.bounds, to: nil)
            return window.convertPoint(toScreen: NSPoint(x: rect.maxX - 40, y: rect.maxY - 10))
        case nil:
            return window.convertPoint(toScreen: NSPoint(x: window.frame.width - 40, y: window.frame.height - 10))
        }
    }

    /// No page for Chrome's popup to attach to (no tab open, no DevTools pipe, a page it
    /// cannot reach): the popup page in a popup-sized window under the button, else the
    /// options page, else Chrome's details page for the extension.
    private func openExtensionPopupPage(_ id: String, anchor: NSPoint?) {
        guard let e = ExtensionStore.forProfile(store.focusedProfile.id).entries.first(where: { $0.extensionID == id }) else { return }
        let base = "chrome-extension://\(id)/"
        if let popup = e.popupPath {
            let fallback = window.map { NSPoint(x: $0.frame.maxX - 16, y: $0.frame.maxY - CrackMetrics.toolbarHeight) } ?? .zero
            ExtensionPageWindow.open(url: base + popup, anchor: anchor ?? fallback, app: app, owner: self)
        } else {
            store.createTab(url: e.optionsPath.map { base + $0 } ?? "chrome://extensions/?id=\(id)", select: true)
        }
    }

    /// Arc's sliders button (toolbar and URL pill): the Site Control Center, hung under the
    /// button the pointer is on (buttons are 32 × 28).
    func showSiteControlCenter(fromSidebar: Bool = false) {
        let anchorWindow = fromSidebar ? shell.sidebarHost.window : window
        let bottom = fromSidebar ? sidebarURLBarBottomOnScreen() : toolbarBottomOnScreen()?.y
        guard let anchorWindow, let content = anchorWindow.contentView, let y = bottom else { return }
        ExtensionStore.forProfile(store.focusedProfile.id).reload()
        let mouse = NSEvent.mouseLocation
        // Arc's popover overlaps the bar by 4 pt (popover top 71 under a bar ending at 75).
        let onScreen = NSRect(x: mouse.x - 16, y: y + 4, width: 32, height: 28)
        let rect = content.convert(anchorWindow.convertFromScreen(onScreen), from: nil)
        let tabID = browsers.visibleTabID
        let runtime = browsers.visibleRuntime
        let browser = runtime?.browser
        let url = browser?.currentURL ?? ""
        let origin = SitePermissionOrigin.webOrigin(url)
        let selectedBrowser: () -> CrackBrowser? = { [weak self, weak browser] in
            guard let self, let browser, let origin,
                  self.browsers.visibleTabID == tabID, self.browsers.visibleRuntime?.browser === browser,
                  SitePermissionOrigin.webOrigin(browser.currentURL) == origin else { return nil }
            return browser
        }
        var actions = SiteControlCenterActions()
        actions.isEnabled = { [weak self] action in
            guard let self else { return false }
            if action == "siteSettings" { return selectedBrowser() != nil }
            return self.app.isCommandEnabled(action, in: self)
        }
        actions.share = { [weak self] in self?.shareCurrentPage(from: rect, in: content) }
        actions.copyURL = { [weak self] in self?.sidebarActions.performAction("copyURL") }
        actions.newBoost = { [weak self] in self?.performBoostCommand("newBoostInSiteControlCenter") }
        actions.setBoostActive = { BoostStore.shared.setActive($0, $1) }
        actions.editBoost = { [weak self] id in self?.editBoost(id) }
        actions.manageBoosts = { [weak self] in self?.showLibrary(section: .boosts) }
        actions.capture = { [weak self] in self?.sidebarActions.performAction("capturePage") }
        actions.captureFullPage = { [weak self] in self?.sidebarActions.performAction("captureFullPage") }
        actions.runExtension = { [weak self] id in self?.runExtensionAction(id) }
        actions.addExtension = { [weak self] in self?.sidebarActions.performAction("addExtension") }
        actions.manageExtensions = { [weak self] in self?.sidebarActions.performAction("manageExtensions") }
        actions.clearCache = { [weak self] in self?.sidebarActions.performAction("clearCache") }
        actions.clearCookies = { [weak self] in self?.sidebarActions.performAction("clearCookies") }
        actions.readSiteRules = {
            guard let origin else { return [] }
            return selectedBrowser()?.changedSiteSettings(for: origin) ?? []
        }
        actions.setSiteRule = { rule in
            guard let origin, rule.isEditable else { return }
            selectedBrowser()?.setSiteSetting(rule.value == .allow ? .block : .allow, type: rule.type, origin: origin)
        }
        // Arc writes content setting 0x1d with the web content's URL.
        actions.readAutoPictureInPictureBlocked = {
            guard let browser = selectedBrowser() else { return false }
            return browser.autoPictureInPictureSetting(for: browser.currentURL) == .block
        }
        actions.canSetAutoPictureInPicture = { selectedBrowser() != nil }
        actions.setAutoPictureInPicture = { value in
            guard let browser = selectedBrowser() else { return }
            browser.setAutoPictureInPictureSetting(value, for: browser.currentURL)
        }
        actions.siteSettings = { [weak self] in
            guard let self, let runtime, self.browsers.visibleRuntime === runtime else { return }
            let details = SitePermissionOrigin.detailsURL(runtime.browser.currentURL)
            self.openProfileSettingsPage(details, profileID: runtime.engineProfileID)
        }
        siteControlCenter.show(relativeTo: rect, of: content, url: url, dark: store.focusedSpace.theme.palette.isDark,
                               store: store, bindings: app.bindings,
                               boostHost: boostsAvailable ? BoostEntry.host(forPageURL: url) : nil,
                               boostsEnabled: boostsAvailable, browser: browser, actions: actions)
    }

    private func openTab(_ url: String) {
        store.createTab(url: url, select: true)
        showWindow(nil)
    }

    func openProfileSettingsPage(_ url: String, profileID: UUID) {
        let tab = store.createTab(url: url, select: false)
        _ = browsers.ensureRuntime(for: tab.id, engineProfileID: profileID)
        store.selectTab(tab.id)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    private func shareCurrentPage(from rect: NSRect, in view: NSView) {
        guard let url = store.selectedTabID.flatMap({ store.item($0)?.tab?.url }).flatMap(URL.init(string:)) else { return }
        NSSharingServicePicker(items: [url]).show(relativeTo: rect, of: view, preferredEdge: .minY)
    }

    /// The developer refresh menu changes its application-wide button mode and
    /// performs that reload immediately. Keyboard reload actions remain separate.
    func selectDeveloperReloadMode(_ mode: DeveloperReloadMode) {
        if mode == .forceReload { forceReloadCurrentPage() }
        else { reloadCurrentPage() }
        store.settings.devModeReloadState = mode
        refresh()
    }

    /// Arc's WindowData+ContentNavigation effects call ADKClient
    /// reloadWebContents / forceReloadWebContents / clearCookiesAndRefreshPage,
    /// then immediately send CACurrentMediaTime(), which becomes the window's
    /// lastRefreshedTime. Stop and page-initiated reloads do not report it.
    func reloadCurrentPage() {
        guard let browser = currentBrowser else { return }
        browser.reload()
        sidebarUI.lastRefreshedTime = CACurrentMediaTime()
    }

    func forceReloadCurrentPage() {
        guard let browser = currentBrowser else { return }
        browser.reloadIgnoringCache()
        sidebarUI.lastRefreshedTime = CACurrentMediaTime()
    }

    /// Clear Cache and Refresh shares Arc's force-reload operation; it does not
    /// flush the profile cache or change the developer button's selected mode.
    func clearSiteData(cookies: Bool) {
        guard let browser = currentBrowser else { return }
        if !cookies { forceReloadCurrentPage(); return }
        // The engine binds its own current WebContents origin/context and calls
        // Chromium ClearSiteData(All); it reloads after completion. A second app
        // reload or a profile-wide cache flush would change Arc's operation.
        browser.sendDevToolsMethod("CrackSiteData.clearAndReload", params: "{}") { _, error in
            if let error { NSLog("Crack: clearing site data failed: %@", error) }
        }
        sidebarUI.lastRefreshedTime = CACurrentMediaTime()
    }

    /// Arc's "Capture the full page": the whole document (beyond the viewport) as a PNG in Downloads.
    func captureFullPage() {
        guard let b = currentBrowser else { return }
        b.sendOneShotDevToolsMethod("Page.getLayoutMetrics", params: "{}") { result, _ in
            guard let result, let m = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any],
                  let size = (m["cssContentSize"] ?? m["contentSize"]) as? [String: Any],
                  let w = size["width"] as? Double, let h = size["height"] as? Double else { return }
            let params = #"{"format":"png","captureBeyondViewport":true,"clip":{"x":0,"y":0,"width":\#(w),"height":\#(min(h, 16384)),"scale":1}}"#
            b.sendOneShotDevToolsMethod("Page.captureScreenshot", params: params) { shot, error in
                guard let shot, let o = try? JSONSerialization.jsonObject(with: Data(shot.utf8)) as? [String: Any],
                      let b64 = o["data"] as? String, let png = Data(base64Encoded: b64) else {
                    NSLog("Crack: full-page capture failed: %@", error ?? "no data")
                    return
                }
                DispatchQueue.main.async {
                    let f = DateFormatter()
                    f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
                    let url = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("Crack Capture \(f.string(from: Date())).png")
                    try? png.write(to: url)
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        }
    }

    // MARK: Command bar

    func openCommandBar(_ mode: CommandBarMode) {
        CommandInputTrace.record("owner.open.begin", controller: commandBar,
                                 values: ["pendingPane": pendingContentSplit == nil ? 0 : 1])
        endSidebarKeyboardNavigation()
        hideLibrary(focusPage: false)
        guard let window else { return }
        commandBarFocusGeneration = UUID()
        // An empty split pane gets Arc's "Search or Enter URL…" bar; the result fills the pane.
        let fillingEmptyPane = store.selectedTab?.isEmptyTab == true
        let prefill = mode == .editURL && !fillingEmptyPane ? store.selectedTab?.tab?.url : nil
        let effectiveMode: CommandBarMode = (mode == .editURL && (store.selectedTab == nil || fillingEmptyPane)) ? .newTab : mode
        commandBar.highlight = Color(nsColor: store.focusedSpace.theme.nativeFocusColor)
        commandBar.focusedSpaceID = store.focusedSpaceID
        commandBar.open(mode: effectiveMode, prefill: prefill)
        // Always centred in the window, also when opened from the toolbar.
        commandBar.panelWidth = min(CrackMetrics.commandBarWidth, window.frame.width - 80)
        // Arc: CommandBarContainer.appearance = theme content appearance,
        // resolved against the BrowserWindow appearance (Theme.swift).
        commandPanel.appearance = store.focusedSpace.theme.commandBarAppearance(in: NSApp.effectiveAppearance)
        positionCommandPanel()
        if commandPanel.parent == nil { window.addChildWindow(commandPanel, ordered: .above) }
        commandBarOpenedAt = Date()
        NSApp.activate(ignoringOtherApps: true)
        focusCommandBarInput()
        observeCommandBar()
        CommandInputTrace.record("owner.open.end", window: commandPanel, controller: commandBar)
    }

    /// Complete native input setup synchronously. Menu actions also call this
    /// after AppKit ends tracking,
    /// because dismissing the menu can restore its previous key window.
    @discardableResult
    func focusCommandBarInput() -> Bool {
        CommandInputTrace.record("owner.focus.begin", window: commandPanel, controller: commandBar)
        guard commandBar.isOpen else { return false }
        // Realize the native field before focus, including the first open.
        commandHost.layoutSubtreeIfNeeded()
        CommandInputTrace.record("owner.focus.afterLayout", window: commandPanel, controller: commandBar)
        commandPanel.makeKeyAndOrderFront(nil)
        CommandInputTrace.record("owner.focus.afterKey", window: commandPanel, controller: commandBar)
        commandHost.layoutSubtreeIfNeeded()
        let ready = commandBar.synchronizeNativeTextInput(focus: true)
        CommandInputTrace.record("owner.focus.end", window: commandPanel, controller: commandBar,
                                 values: ["ready": ready ? 1 : 0])
        return ready
    }

    private func ownsCommandBarFocusWindow(_ candidate: NSWindow?) -> Bool {
        guard let window else { return false }
        var candidate = candidate
        while let current = candidate {
            if current === window { return true }
            candidate = current.parent
        }
        return false
    }

    private func observeCommandBar() {
        guard !commandObserving else { return }
        commandObserving = true
        withObservationTracking {
            _ = commandBar.result.items.count
            _ = commandBar.query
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
        guard let window else { return }
        let rows = commandBar.result.items.count
        let h = CommandBarView.height(forRows: rows)
        let w = commandBar.panelWidth
        if let pending = pendingContentSplit, let rootView = window.contentView {
            shell.layoutSubtreeIfNeeded()
            if let paneFrame = shell.targetFrame(forPane: pending.emptyPaneID) {
                let anchor = window.convertToScreen(shell.contentContainer.convert(paneFrame, to: nil))
                // Arc passes WindowViewController.view to its required bounds
                // factory. Crack's equivalent is the window's root contentView
                // (ShellView), not its narrower contentContainer or pane.
                let root = window.convertToScreen(rootView.convert(rootView.bounds, to: nil))
                if let frame = PendingCommandBarLayout.frame(anchor: anchor, root: root, height: h) {
                    commandBar.panelWidth = frame.width
                    commandPanel.placeBar(frame, in: window.frame, controller: commandBar)
                    return
                }
            }
        }
        let wf = window.frame
        commandPanel.placeBar(NSRect(x: wf.midX - w / 2, y: wf.midY - h / 2 + 40, width: w, height: h),
                              in: wf, controller: commandBar)
    }

    private func hideCommandPanel() {
        CommandInputTrace.record("owner.hide.begin", window: commandPanel, controller: commandBar)
        let restoreFocus = !closed && ownsCommandBarFocusWindow(NSApp.keyWindow)
        commandBarFocusGeneration = UUID()
        if commandPanel.parent != nil { window?.removeChildWindow(commandPanel) }
        let panel = commandPanel!
        // Let CommandBarView's fade-out (0.08 s) play before the panel goes away.
        panel.orderOut(nil)
        if !commandBar.isCommitting { cancelPendingContentSplit() }
        if restoreFocus {
            window?.makeKeyAndOrderFront(nil)
            currentBrowser?.setFocused(true)
        }
        CommandInputTrace.record("owner.hide.end", window: commandPanel, controller: commandBar)
    }

    private func handleCommit(_ s: Suggestion?, typed: String, mode: CommandBarMode, forceNewTab: Bool) {
        defer { if !commandBar.isOpen { cancelPendingContentSplit() } }
        let query = commandBar.query
        func open(_ url: String) {
            if !forceNewTab, completePendingContentSplit(url: url) { return }
            let fillsEmptyPane = store.selectedTab?.isEmptyTab == true
            if (mode == .editURL || fillsEmptyPane) && !forceNewTab, store.selectedTabID != nil {
                loadInSelectedTab(url)
            } else {
                store.createTab(url: url)
            }
        }
        guard let s else {
            guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            open(SuggestionEngine.looksLikeURL(typed) ? SuggestionEngine.urlFromInput(typed) : store.settings.searchEngine.searchURL(typed))
            return
        }
        switch s.kind {
        case .switchToTab(let id):
            store.selectTab(id)
        case .archived(let id):
            restoreArchivedTab(id)
        case .navigate:
            let url = typed == query ? (s.url ?? SuggestionEngine.urlFromInput(typed)) : SuggestionEngine.urlFromInput(typed)
            open(url)
        case .search:
            open(s.url ?? store.settings.searchEngine.searchURL(typed))
        case .history, .topDomain:
            open(s.url ?? "")
        case .command(let id):
            app.perform(id)
        case .switchSpace(let id):
            // Arc's executedTypeTravelAction: the usage feeds the command
            // bar's recently-used boost. Recorded for the Profile in focus
            // when the result was chosen.
            TypeTravelRanking.recordExecution(s.kind, in: store)
            store.focusSpace(id)
        case .moveToSpace(let id):
            if let t = store.selectedTabID {
                TypeTravelRanking.recordExecution(s.kind, in: store)
                let leavesView = id != store.focusedSpaceID
                store.moveTab(t, toSpace: id)
                if leavesView, store.spaceID(ofItem: t) == id { showTabMovedToast(t) }
            }
        case .openFolder(let id):
            TypeTravelRanking.recordExecution(s.kind, in: store)
            openSidebarFolder(id)
        case .moveToFolder(let id):
            let previousReveal = store.sidebarScrollToItemRequest?.id
            let profile = store.focusedProfileID
            if store.performFolderMoveCommand(to: id, selectedIDs: sidebarUI.multiSelection,
                                              fallbackItemID: store.selectedTabID, followActive: !isLibraryVisible) {
                TypeTravelRanking.recordExecution(s.kind, in: store, profileID: profile)
                sidebarUI.clearPicks()
                if let reveal = store.sidebarScrollToItemRequest, reveal.id != previousReveal {
                    setFloatingSidebar(true)
                }
                if let name = store.item(id)?.title, !name.isEmpty {
                    showWindowToast(.tabPinnedToFolder(named: name))
                }
            }
        }
    }

    func openSidebarFolder(_ id: UUID) {
        if store.openSidebarFolder(id) { setFloatingSidebar(true) }
    }

    /// Navigate the focused tab (an empty split pane gets its first page here).
    func loadInSelectedTab(_ url: String) {
        guard let id = store.selectedTabID else { return }
        // The page this window shows may be held by another window.
        takeContentIfHeldElsewhere(id)
        let wasEmpty = store.item(id)?.isEmptyTab == true
        store.updateTab(id, url: url)
        if let rt = browsers.ensureRuntime(for: id), !wasEmpty { rt.browser.loadURL(url) }
        refresh()
        browsers.show(store.visiblePaneTabIDs(in: store.focusedSpaceID), focused: id, focus: true)
    }

    // MARK: Find

    /// Arc's find target is the focused content only. Peek and Library are not
    /// web contents of this window here.
    var findContentID: UUID? {
        guard !isLibraryVisible, !isSpaceCreationSelected, peek == nil,
              let id = store.selectedTabID, let item = store.item(id), item.tab != nil, !item.isEmptyTab,
              store.visiblePaneTabIDs(in: store.focusedSpaceID).contains(id) else { return nil }
        return id
    }

    var isFindBarVisible: Bool { findContentID.flatMap { findStates[$0] } != nil }

    private func findBrowser(_ id: UUID) -> CrackBrowser? {
        guard let browser = browsers.runtime(for: id)?.browser, browser.isCreated, !browser.isClosed else { return nil }
        return browser
    }

    private func historyCounts(_ id: UUID) -> FindInPageHistoryCounts? {
        guard let browser = findBrowser(id) else { return nil }
        var back = 0, forward = 0
        guard browser.getBackListCount(&back, forwardListCount: &forward) else { return nil }
        return .init(back: back, forward: forward)
    }

    /// The find command. While the field edits, the find bar selects its text;
    /// otherwise the window begins find in page, which keeps an existing query.
    func showFindBar() {
        if isFindBarVisible, findView.isEditing { findView.selectAllText(); return }
        guard let id = findContentID, findBrowser(id) != nil else { return }
        var state = findStates[id] ?? FindInPageState()
        // The begin effect restarts the navigation watcher (cancelInFlight).
        state.history = historyCounts(id)
        findStates[id] = state
        syncFindBar()
        findView.focusField()
    }

    /// The state becomes nil and the engine stops.
    func dismissFindInPage(_ id: UUID? = nil) {
        guard let id = id ?? findContentID, findStates[id] != nil else { return }
        let focused = id == findContentID
        findStates[id] = nil
        findBrowser(id)?.stopFinding(true)
        syncFindBar()
        if focused { findBrowser(id)?.setFocused(true) }
    }

    /// onQueryUpdated: text = q, then performFindInPage(.current, findMatch: true).
    private func findQueryUpdated(_ q: String) {
        guard let id = findContentID, findStates[id] != nil else { return }
        findStates[id]?.text = q
        guard let browser = findBrowser(id) else { return }
        if q.isEmpty { browser.stopFinding(true) } else { browser.findText(q, forward: true, matchCase: false, findNext: true) }
        syncFindBar()
    }

    /// Next / previous result: .forward / .backward, findMatch true. CEF's
    /// findNext is Chromium's find_match.
    func findNext(forward: Bool) {
        guard let id = findContentID, let state = findStates[id], !state.text.isEmpty,
              let browser = findBrowser(id) else { return }
        browser.findText(state.text, forward: forward, matchCase: false, findNext: true)
    }

    /// The begin effect's AsyncStream<ArcBackForwardList?> watcher: any change
    /// of the back or forward list size dismisses (classifyBackStackMutation 0, 1, 2).
    private func watchFindInPageNavigation(_ id: UUID) {
        guard let state = findStates[id] else { return }
        let counts = historyCounts(id)
        let mutation = FindInPageNavigation.classify(old: state.history, new: counts)
        if mutation.dismissesFindInPage { dismissFindInPage(id); return }
        if let counts { findStates[id]?.history = counts }
    }

    func syncFindBar() {
        guard shell != nil else { return }
        let stale = findStates.keys.filter { store.item($0) == nil }
        for id in stale { findStates[id] = nil }
        let state = findContentID.flatMap { findStates[$0] }
        if let state { findView.configure(text: state.text, result: state.result) }
        let visible = state != nil
        // A hidden field editor must not keep receiving the window's keys.
        if !visible, findView.isEditing { window?.makeFirstResponder(nil) }
        if shell.findVisible != visible || findView.isHidden == visible {
            shell.findVisible = visible
            shell.layoutContentChildren()
        }
    }

    // MARK: Sheets

    func showSpaceEditor(space: Space?, movingSidebarItems: [UUID] = []) {
        guard window != nil else { return }
        if let space {
            let controller = SpaceActionsButton.Coordinator(store: store, spaceID: space.id)
            controller.showTheme(from: shell.sidebarHost)
            return
        }
        let focused = store.spaceOrder.firstIndex(of: store.focusedSpaceID) ?? 0
        beginSpaceCreation(insertionIndex: focused + 1, movingSidebarItems: movingSidebarItems)
    }

    private func beginSpaceCreation(insertionIndex: Int, movingSidebarItems: [UUID] = []) {
        if sidebarUI.spaceCreationSession != nil {
            setSpaceSwipeLibrarySelected(false)
            setSpaceCreationSelected(true)
            refresh()
            return
        }
        let session = SpaceCreationSession(theme: SpaceCreationDefaults.theme(), profileID: store.focusedProfileID,
            previousSpaceID: store.focusedSpaceID, previousSelectedItemID: store.selectedTabID,
            insertionIndex: min(store.spaceOrder.count, max(0, insertionIndex)))
        spaceCreationMovingItems = movingSidebarItems
        sidebarUI.spaceCreationSession = session
        setSpaceCreationSelected(true)
        // Arc replaces the presented split with a blank content while editing.
        // Keep the tab records/runtimes cached, but clear this window's content
        // selection. Cancelling the draft leaves that blank content in place.
        store.selectTab(nil)
        setSpaceSwipeLibrarySelected(false)
        commandBar.close()
        reconcilePeekSelection()
        refresh()
    }

    private func completeSpaceCreation() {
        guard let session = sidebarUI.spaceCreationSession, session.phase == .complete,
              !session.isCancelled else { return }
        commitSpaceCreation(session, focusCreated: true)
    }

    private func commitSpaceCreation(_ session: SpaceCreationSession, focusCreated: Bool) {
        guard sidebarUI.spaceCreationSession?.id == session.id, !committingSpaceCreation,
              !session.isCancelled else { return }
        committingSpaceCreation = true
        defer { committingSpaceCreation = false }
        let moving = spaceCreationMovingItems
        spaceCreationMovingItems = []
        sidebarUI.spaceCreationSession = nil
        setSpaceCreationSelected(false)
        var created = store.createSpace(title: session.title ?? "", emoji: "", theme: session.theme,
                                        focus: false, profileID: session.profileID)
        created.setIcon(session.icon)
        store.updateSpace(created)
        store.moveSpace(created.id, to: min(store.spaceOrder.count - 1, session.insertionIndex))
        if store.moveSidebarItems(moving, fromSpace: session.previousSpaceID, toSpace: created.id) {
            sidebarUI.clearPicks()
        }
        if focusCreated {
            store.focusSpace(created.id)
            refresh()
        }
        showNewSpaceToastIfSidebarHidden(created.id)
    }

    private func cancelSpaceCreation() {
        guard let session = sidebarUI.spaceCreationSession else { return }
        if session.phase == .animating || session.phase == .complete {
            _ = session.completeCreation()
            commitSpaceCreation(session, focusCreated: true)
            return
        }
        session.cancel()
        sidebarUI.spaceCreationSession = nil
        spaceCreationMovingItems = []
        setSpaceCreationSelected(false)
        refresh()
    }

    private func resolveSpaceCreationBeforeFocus(_ id: UUID) {
        if isSpaceLibrarySelected {
            setSpaceSwipeLibrarySelected(false)
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }
        guard let session = sidebarUI.spaceCreationSession, !committingSpaceCreation else { return }
        if session.phase == .animating {
            _ = session.completeCreation()
            commitSpaceCreation(session, focusCreated: false)
        } else {
            session.cancel()
            sidebarUI.spaceCreationSession = nil
            spaceCreationMovingItems = []
            setSpaceCreationSelected(false)
        }
        // Even a focus request for the previously focused Space resolves a
        // draft, although SidebarStore then needs no persistent focus write.
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    /// Dia-style import window (UI/Onboarding): browser, spaces, extensions, progress.
    /// `firstRun` makes it the onboarding: shown instead of this window, not closable.
    func showImport(firstRun: Bool = false) {
        if let existing = importWindow { existing.window?.makeKeyAndOrderFront(nil); return }
        let controller = ImportWindowController(store: store, favicons: app.favicons, bindings: app.bindings, firstRun: firstRun,
                                                onFinish: { [weak self] outcome in self?.app.importFinished(outcome, firstRun: firstRun, owner: self) },
                                                onClosed: { [weak self] in self?.importWindow = nil })
        importWindow = controller
        controller.show(over: firstRun ? nil : window)
    }

    /// Brings the import window forward if one is open (Dock clicks during onboarding).
    func raiseImport() -> Bool {
        guard let w = importWindow?.window else { return false }
        w.makeKeyAndOrderFront(nil)
        return true
    }

    var isImportVisible: Bool { importWindow?.window?.isVisible == true }

    /// Close whatever transient UI is up (used by crack://dismiss for scripting).
    func dismissTransientUI() {
        dismissPageCapture()
        tabSwitcher?.cancel()
        SpaceThemePopover.shared.dismiss()
        if let sheet = window?.attachedSheet { window?.endSheet(sheet) }
        importWindow?.close()
        commandBar.close()
        if isFindBarVisible { dismissFindInPage() }
        cancelSpaceCreation()
        hideLibrary()
    }

    // MARK: In-window Library

    var isSpaceLibrarySelected: Bool { librarySection != nil }
    var isSpaceCreationSelected: Bool { sidebarUI.spaceCreationSelected }

    /// Leave the Library for a Space, selecting a tab there when one is given.
    /// The Library, the focused Space and the selection change in one step, so
    /// the sidebar pages settle straight on that Space.
    private func leaveLibrary(for spaceID: UUID, selecting tabID: UUID?) {
        setSpaceSwipeLibrarySelected(false)
        store.focusSpace(spaceID)
        if let tabID { store.selectTab(tabID) }
        spaceSwiper?.selectionChanged()
    }

    private func makeSpaceLibraryHost(section: LibrarySection = .spaces) -> NSHostingView<AnyView> {
        if let host = libraryPagingHost { return host }
        let host = NSHostingView(rootView: AnyView(LibraryView(initialSection: section, nameEditing: libraryNameEditing,
                                                               downloads: downloads, onRestore: { [weak self] id in
            // The Library stays open and the restored tab is not selected, so
            // several tabs can be put back in a row.
            self?.restoreArchivedTab(id, select: false)
        }, onOpen: { [weak self] spaceID, tabID in
            self?.leaveLibrary(for: spaceID, selecting: tabID)
        }, onEdit: { [weak self] space in
            self?.showSpaceEditor(space: space)
        }, boostActions: LibraryBoostActions(open: { [weak self] boost in
            self?.openBoostFromLibrary(boost)
        }, rename: { [weak self] id in
            BoostDialogs.rename(id, in: self?.window)
        }, delete: { [weak self] id in
            BoostDialogs.confirmDelete(id, in: self?.window)
        }), archivedSpaceActions: LibraryArchivedSpaceActions(restore: { [weak self] id in
            self?.restoreArchivedSpace(id)
        }, delete: { [weak self] id in
            self?.confirmDeleteArchivedSpace(id)
        }), onBack: { [weak self] in self?.hideLibrary() }, onSectionChange: { [weak self] section in
            guard let self else { return }
            self.librarySection = section
            self.libraryPagingSection = section
            self.spaceSwiper?.synchronize()
        })
            .environment(store).environment(app.favicons)
            .environment(sidebarUI).environment(app.bindings)
            .environment(\.sidebarActions, sidebarActions).focusEffectDisabled()))
        host.sizingOptions = []
        shell.setLibraryTheme(store.focusedSpace.theme)
        host.setAccessibilityIdentifier("crack-library")
        libraryPagingHost = host
        return host
    }

    // MARK: Archived Spaces (Crack-specific)

    /// Puts the Space back and shows it. A Space whose Profile is gone needs
    /// the user to choose another Profile first.
    func restoreArchivedSpace(_ id: UUID, profileID: UUID? = nil) {
        guard let record = store.archivedSpaces.first(where: { $0.id == id }) else { return }
        let title = record.space.title
        let reason: String
        switch store.restoreArchivedSpace(id, profileID: profileID, focus: false) {
        case .restored:
            // The same order as opening a Space from the Library's Spaces page.
            setSpaceSwipeLibrarySelected(false)
            store.focusSpace(id)
            spaceSwiper?.selectionChanged()
            return
        case .notFound: return
        case .profileRequired:
            chooseProfileForArchivedSpace(record)
            return
        case .contentUnavailable:
            reason = "Its saved tabs and folders could not be read. You can delete it from Archived Spaces."
        case .identityConflict:
            reason = "Some of its tabs or folders are already open in Crack. Nothing was changed."
        }
        BrowserDialogPresenter.shared.present(
            .archivedSpaceRestoreFailed(named: title, reason: reason, appPicture: CrackDialogPictures.appMark),
            for: window) { _ in }
    }

    /// The Space's Profile is gone: Arc's Change Profile sheet, with Crack's
    /// text, picks the Profile to restore it with. Cancel leaves it archived.
    private func chooseProfileForArchivedSpace(_ record: ArchivedSpace) {
        let id = record.id
        ProfileChangeSheet.present(
            on: window,
            profiles: store.orderedProfiles.map { ChangeProfileDialogOption(id: $0.id, name: $0.name) },
            selected: store.focusedSpace.profileID,
            text: .restoreArchivedSpace(named: record.space.title, missingProfileName: record.profileName),
            onComplete: { [weak self] profileID in self?.restoreArchivedSpace(id, profileID: profileID) })
    }

    func confirmDeleteArchivedSpace(_ id: UUID) {
        guard let record = store.archivedSpaces.first(where: { $0.id == id }) else { return }
        BrowserDialogPresenter.shared.present(
            .deleteArchivedSpace(named: record.space.title, appPicture: CrackDialogPictures.appMark),
            for: window) { [weak self] response in
            if response == .primary { self?.store.deleteArchivedSpace(id) }
        }
    }

    var spaceSwipeHomeWidth: CGFloat {
        // Home's intrinsic width is supplied by its content layout; Shell applies
        // Arc's 417 / window-width-minus-56 bounds.
        let intrinsic = libraryPagingSection == .spaces
            ? CGFloat(store.spaceOrder.count) * 264 + 216 : 417
        shell.setLibraryIntrinsicWidth(intrinsic, animated: spaceSwiper?.isTrackingOrAnimatingSidebarPages != true)
        return shell.effectiveLibraryWidth
    }

    func showLibrary(section: LibrarySection = .spaces, toggle: Bool = false) {
        guard window != nil, !closed else { return }
        if toggle, librarySection == section { hideLibrary(); return }
        if librarySection != section {
            libraryNameEditing.clear()
            libraryPagingHost = nil
        }
        libraryPagingSection = section
        _ = makeSpaceLibraryHost(section: section)
        setSpaceSwipeLibrarySelected(true, section: section)
        spaceSwiper?.selectionChanged()
    }

    func toggleLibrary() {
        if isLibraryVisible { hideLibrary() }
        else { showLibrary(section: libraryPagingSection) }
    }

    func setSpaceSwipeLibrarySelected(_ selected: Bool, section: LibrarySection? = nil) {
        if selected {
            // Physical settlement reselects Home without changing its section.
            // Section selection is a separate Library action; preserve the
            // Archive host/417pt width when a partial swipe returns to Home.
            let section = section ?? librarySection ?? libraryPagingSection
            sidebarUI.lastLibraryCloseDate = nil
            linkStatus.hideImmediately()
            if commandBar.isOpen { commandBar.close() }
            floatingSidebar?.hide(animated: false)
            focusAfterLibraryClose = false
            librarySection = section
            libraryPagingSection = section
            librarySelection = (store.focusedSpaceID, store.selectedTabID)
            _ = makeSpaceLibraryHost(section: section)
            currentBrowser?.setFocused(false)
            for (id, view) in browsers.devToolsViews {
                view.isHidden = true
                browsers.runtime(for: id)?.browser.devToolsDetachedWindow?.orderOut(nil)
            }
            window?.makeKeyAndOrderFront(nil)
        } else {
            if librarySection != nil { sidebarUI.lastLibraryCloseDate = Date() }
            librarySection = nil
            librarySelection = nil
            focusAfterLibraryClose = true
        }
    }

    func presentSpaceSwipeLibrary(progress: CGFloat) {
        if progress > 0 || isSpaceLibrarySelected {
            let wasVisible = shell.libraryVisible
            let host = makeSpaceLibraryHost(section: libraryPagingSection)
            shell.setLibraryPresentation(view: host, progress: progress)
            (window as? CrackWindow)?.trafficLightsHidden = false
            if !wasVisible {
                currentBrowser?.setFocused(false)
                browserManagerPageWindowsChanged(focus: false)
            }
        } else if shell.libraryVisible {
            shell.setLibraryPresentation(view: nil, progress: 0)
            libraryNameEditing.clear()
            libraryPagingHost = nil
        }
    }

    func spaceSwipeSettlementFinished() {
        if isSpaceLibrarySelected, let host = libraryPagingHost {
            window?.makeFirstResponder(host)
        } else if !shell.libraryVisible {
            (window as? CrackWindow)?.trafficLightsHidden = !store.prefs.sidebarVisible
            focusVisiblePageIfBrowsing()
        }
    }

    func updateSpaceSwipeThemeSurfaces() {
        let pager = SpacePager(store: store, ui: sidebarUI)
        pager.configureBackdrop(shell.vibrancy)
        // CEF's parent window must permit the material while either rendered
        // endpoint is translucent; focused Space alone can still be opaque.
        let vibrant = !shell.vibrancy.isHidden
        window?.isOpaque = !vibrant
        window?.backgroundColor = vibrant ? .clear : NSColor(pager.selectedPalette.gradientColors.first ?? .gray)
        floatingSidebar?.refreshTheme()
    }

    func handleLibraryEscape() {
        guard isLibraryVisible else { return }
        if let preview = NSApp.keyWindow as? LibraryDownloadPreviewPanel {
            preview.dismiss()
            return
        }
        if libraryNameEditing.cancelCurrent() { return }
        hideLibrary()
    }

    func hideLibrary(focusPage: Bool = true) {
        guard isLibraryVisible else { return }
        (window?.childWindows ?? []).compactMap { $0 as? LibraryDownloadPreviewPanel }.forEach { $0.discard() }
        SpaceThemePopover.shared.dismiss()
        setSpaceSwipeLibrarySelected(false)
        focusAfterLibraryClose = focusPage
        spaceSwiper?.selectionChanged()
    }

    /// Arc hosts the trailing edge feedback inside the sidebar, pinned to its
    /// trailing/top/bottom edges with an 85pt width, and maps its colors from the
    /// sidebar's semantic palette. The sidebar host keeps the strip when Crack
    /// detaches it into the floating sidebar panel.
    func updateSpaceSwipeFeedback(_ state: SpaceSwipeEdgeFeedback) {
        let colors = SpaceSwipeEdgeFeedbackColors(palette: store.focusedSpace.theme.palette)
        // A zero amount draws nothing; create the feedback view only when visible.
        guard state.presentationAmount > 0 else {
            spaceSwipeFeedbackView?.configure(amount: 0, progress: state.progress,
                                              activated: state.isActivated, colors: colors)
            return
        }
        let host = shell.sidebarHost
        let view = spaceSwipeFeedbackView ?? SpaceSwipeEdgeFeedbackView(frame: .zero)
        if view.superview !== host {
            view.removeFromSuperview()
            host.addSubview(view)
            spaceSwipeFeedbackView = view
        }
        view.frame = SpaceSwipeEdgeFeedbackGeometry.hostFrame(sidebarWidth: host.bounds.width,
                                                              sidebarHeight: host.bounds.height)
        view.autoresizingMask = [.minXMargin, .height]
        view.configure(amount: state.presentationAmount, progress: state.progress,
                       activated: state.isActivated, colors: colors)
    }

    func finishSpaceSwipeFeedback() {
        spaceSwipeFeedbackView?.animateReturn()
    }

    func resetSpaceSwipeFeedback() {
        spaceSwipeFeedbackView?.configure(amount: 0, progress: 0, activated: false,
                                          colors: SpaceSwipeEdgeFeedbackColors(
                                            palette: SpacePager(store: store, ui: sidebarUI).selectedPalette))
    }

    func setSpaceCreationSelected(_ selected: Bool) {
        sidebarUI.spaceCreationSelected = selected
    }

    func beginSpaceCreationFromSwipe() {
        beginSpaceCreation(insertionIndex: store.spaceOrder.count)
    }

    /// Restore the selected page's responder after activating the browser window.
    func focusVisiblePageIfBrowsing() {
        if ProcessInfo.processInfo.environment["CRACK_FOCUS_DIAGNOSTICS"] != nil {
            NSLog("Crack focus helper owner=%ld key=%ld keyParent=%ld library=%d command=%d find=%d sheet=%d",
                  window?.windowNumber ?? -1, NSApp.keyWindow?.windowNumber ?? -1,
                  NSApp.keyWindow?.parent?.windowNumber ?? -1, isLibraryVisible ? 1 : 0,
                  commandBar.isOpen ? 1 : 0, isFindBarVisible ? 1 : 0, window?.attachedSheet == nil ? 0 : 1)
        }
        guard !isLibraryVisible, !isSpaceCreationSelected, !commandBar.isOpen, !isFindBarVisible,
              sidebarUI.developerURLEditSession == nil, !isPageCaptureActive,
              window?.attachedSheet == nil,
              NSApp.keyWindow === window || NSApp.keyWindow?.parent === window else { return }
        browserManagerPageWindowsChanged(focus: true)
        currentBrowser?.setFocused(true)
    }

    // MARK: NSWindowDelegate

    func windowDidResize(_ notification: Notification) {
        boostEditor?.layout()
        guard (notification.object as? NSWindow) === window else { return }
        shell.needsLayout = true
        browsers.layoutVisible()
        spaceSwiper?.synchronize()
        if commandBar.isOpen { positionCommandPanel() }
        floatingSidebar?.reposition()
        saveFrame()
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        // The area under the pages shows while they catch up; make sure it has their current colour.
        for id in browsers.visibleTabIDs { browsers.runtime(for: id)?.browser.probeBackgroundColor() }
    }

    func windowDidMove(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        if commandBar.isOpen { positionCommandPanel() }
        floatingSidebar?.reposition()
        saveFrame()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        CommandInputTrace.record("owner.didBecomeKey", window: notification.object as? NSWindow,
                                 controller: commandBar)
        if (notification.object as? NSWindow) === window {
            app.activateMainWindow(self)
            takeDisplayedContentOnBecomingKey()
            browsers.mediaVisibilityChanged(windowVisible: true)
        }
    }

    func windowWillReturnUndoManager(_ sender: NSWindow) -> UndoManager? {
        // Arc's UndoManagerProvider resolves the manager by WindowID. Native
        // text editors keep their own window/field-editor undo history. The
        // separate command panel must not register typing into sidebar actions.
        sender === window ? store.undoManager : nil
    }

    func windowDidResignKey(_ notification: Notification) {
        CommandInputTrace.record("owner.didResignKey", window: notification.object as? NSWindow,
                                 controller: commandBar)
        if (notification.object as? NSWindow) === window { endSidebarKeyboardNavigation(hidingFloatingSidebar: false) }
        guard (notification.object as? NSWindow) === commandPanel, commandBar.isOpen else { return }
        if Date().timeIntervalSince(commandBarOpenedAt) < 0.6 {
            let generation = commandBarFocusGeneration
            CommandInputTrace.record("owner.rekey.queued", window: commandPanel, controller: commandBar)
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.closed, self.commandBar.isOpen,
                      self.commandBarFocusGeneration == generation,
                      NSApp.keyWindow == nil || self.ownsCommandBarFocusWindow(NSApp.keyWindow) else { return }
                CommandInputTrace.record("owner.rekey.running", window: self.commandPanel,
                                         controller: self.commandBar)
                self.commandPanel.makeKeyAndOrderFront(nil)
                CommandInputTrace.record("owner.rekey.end", window: self.commandPanel,
                                         controller: self.commandBar)
            }
            return
        }
        commandBar.close()
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        runFullscreen { WindowFullscreenMachine.windowWillEnter(state: &$0) }
    }
    func windowDidEnterFullScreen(_ notification: Notification) {
        runFullscreen { WindowFullscreenMachine.windowDidEnter(state: &$0) }
        shell.needsLayout = true
    }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        runFullscreen { WindowFullscreenMachine.windowDidFailToEnter(state: &$0) }
    }
    func windowWillExitFullScreen(_ notification: Notification) {
        runFullscreen { WindowFullscreenMachine.windowWillExit(state: &$0) }
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        runFullscreen { WindowFullscreenMachine.windowDidExit(state: &$0) }
        shell.needsLayout = true
    }

    private func saveFrame() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        store.prefs.windowFrame = NSStringFromRect(window.frame)
    }

    func windowWillClose(_ notification: Notification) {
        boostEditor?.close(dismissingPeek: false)
        guard (notification.object as? NSWindow) === window else { return }
        closed = true
        pendingContentSplit = nil
        sidebarUI.pendingEmptyPaneID = nil
        libraryNameEditing.clear()
        sidebarUI.spaceCreationSession?.cancel()
        sidebarUI.spaceCreationSession = nil
        store.onWillFocusSpace = nil
        store.hasLivePageForCloseSelection = nil
        store.onDidDeleteSpace = nil
        store.onDidArchiveSpace = nil
        store.onConfirmRedoSpaceDeletion = nil
        store.discardWindowUndoHistory()
        if let tabSwitcherArchiveObserver { store.removeTabSwitcherArchiveObserver(tabSwitcherArchiveObserver) }
        tabSwitcherArchiveObserver = nil
        activeBeforeUnloadRequest?.finish(false)
        activeBeforeUnloadRequest = nil
        for request in beforeUnloadQueue { request.finish(false) }
        beforeUnloadQueue.removeAll()
        if let alert = beforeUnloadAlert { window?.endSheet(alert.window, returnCode: .abort) }
        beforeUnloadAlert = nil
        tabSwitcherActivityTimer?.invalidate()
        tabSwitcherActivityTimer = nil
        tabSwitcher?.cancel()
        tabSwitcherSnapshots.invalidate()
        linkStatus.hideImmediately()
        commandBar.close()
        handOffContentBeforeClosing()
        browsers.closeAll()
        (window as? CrackWindow)?.forwardedSpaceSwipeScroll = nil
        floatingSidebar?.forwardedSpaceSwipeScroll = nil
        spaceSwiper?.invalidate()
        spaceSwiper = nil
        if let childClickMonitor { NSEvent.removeMonitor(childClickMonitor) }
        endSidebarKeyboardNavigation(returningFocus: false, hidingFloatingSidebar: false)
        closeRetainedPeeks()
        splitDropController?.uninstall()
        splitDropController = nil
        sidebarUI.onExternalSidebarTabsCreated = nil
        webContentWindowDrag?.uninstall()
        webContentWindowDrag = nil
        for observer in windowFamilyObservers { NotificationCenter.default.removeObserver(observer) }
        windowFamilyObservers.removeAll()
        app.mainWindowClosed(self)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === window { commandBar.close() }
        return true
    }
}


/// Window with Arc's taller title row: the traffic lights sit 24pt from the top.
/// They always show in colour, like Dia (Arc mutes them to grey discs until hovered).
final class CrackWindow: NSWindow {
    private var keyPreservingSidebarPress: NSEvent?

    /// Called after an ordering request brings the hidden window on screen.
    var onDidAppear: (() -> Void)?

    /// Set once the window has closed. Crack keeps closed windows alive
    /// (`isReleasedWhenClosed` is false), so they stay in
    /// `NSApp.orderedWindows`. Arc keeps AppKit's default, under which a
    /// closed window is released.
    private(set) var hasClosed = false

    override func close() {
        hasClosed = true
        super.close()
    }

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        let wasVisible = isVisible
        super.order(place, relativeTo: otherWin)
        if !wasVisible, isVisible { onDidAppear?() }
    }

    override var canBecomeKey: Bool { keyPreservingSidebarPress == nil && super.canBecomeKey }

    /// Escape that no control in the window takes. Arc's browser window
    /// sends its Exit command here instead of AppKit's default handling.
    var onCancelOperation: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        guard let onCancelOperation else { return super.cancelOperation(sender) }
        onCancelOperation()
    }

    func preserveChildKey(forSidebarPress event: NSEvent) {
        keyPreservingSidebarPress = event
        // Fallback for a press AppKit consumes without calling sendEvent.
        // Identity prevents an older cleanup from ending a newer dispatch.
        DispatchQueue.main.async { [weak self] in
            if self?.keyPreservingSidebarPress === event { self?.keyPreservingSidebarPress = nil }
        }
    }

    /// Pane hosting: the page is this window's first responder, not a key child
    /// window. The same sidebar presses must leave it there, so AppKit's
    /// mouse-down first-responder change is refused for this one dispatch.
    private var responderPreservingSidebarPress: NSEvent?

    func preservePageFirstResponder(forSidebarPress event: NSEvent) {
        responderPreservingSidebarPress = event
        DispatchQueue.main.async { [weak self] in
            if self?.responderPreservingSidebarPress === event { self?.responderPreservingSidebarPress = nil }
        }
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if responderPreservingSidebarPress != nil, responder !== firstResponder { return false }
        return super.makeFirstResponder(responder)
    }

    /// Arc starts PageSwipe from WindowViewController.scrollWheel:, after
    /// descendant NSScrollViews have resolved native gesture ownership. Crack's
    /// shell has no NSViewController, so its window supplies that responder hop.
    var forwardedSpaceSwipeScroll: ((NSEvent) -> Bool)?

    override func wantsForwardedScrollEvents(for axis: NSEvent.GestureAxis) -> Bool {
        axis == .horizontal
    }

    override func scrollWheel(with event: NSEvent) {
        if forwardedSpaceSwipeScroll?(event) == true { return }
        super.scrollWheel(with: event)
    }

    /// AppKit's private per-button hook: the window buttons keep their colours
    /// while the window or the app is inactive. Nothing else about the window's
    /// inactive look changes.
    @objc(_hasActiveAppearanceForStandardWindowButton:)
    func hasActiveAppearance(forStandardWindowButton type: UInt) -> Bool { true }

    /// The real title bar is hidden under the content, so double-clicks on the
    /// header strip never reach AppKit's zoom handling. The SwiftUI header rows
    /// call this on a double-click of their empty parts; it performs the system
    /// "double-click a window's title bar" action from System Settings.
    func performTitleDoubleClickAction() {
        guard !styleMask.contains(.fullScreen) else { return }
        let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
        switch action {
        case "None": break
        case "Minimize": miniaturize(nil)
        default: zoom(nil)   // "Maximize" and "Fill"
        }
    }

    /// The strip above the content card (the window's inset margin) stands in for the
    /// title bar there. It reaches 4 pt into the toolbar card, above its buttons, so a
    /// press just past the card's edge still counts. Movable-by-background only drags,
    /// and the toolbar takes a click as "edit URL", so the strip's presses are handled
    /// here: a double-click runs the title bar action, anything else drags the window.
    private static let titleStripHeight = CrackMetrics.contentInset + 4

    override func sendEvent(_ event: NSEvent) {
        defer {
            if keyPreservingSidebarPress === event { keyPreservingSidebarPress = nil }
        }
        if event.type == .leftMouseDown, !styleMask.contains(.fullScreen),
           let content = contentView, event.locationInWindow.y >= content.bounds.height - Self.titleStripHeight,
           isTitleStrip(content.hitTest(content.convert(event.locationInWindow, from: nil))) {
            if event.clickCount == 2 { performTitleDoubleClickAction() } else { performDrag(with: event) }
            return
        }
        super.sendEvent(event)
    }

    /// False over the sidebar (its header handles its own clicks) and while the page
    /// fills the window (no margin, no toolbar).
    private func isTitleStrip(_ view: NSView?) -> Bool {
        var v = view
        while let current = v {
            if current is SidebarHostingView { return false }
            if let shell = current as? ShellView, shell.contentFullscreen { return false }
            v = current.superview
        }
        return view != nil
    }

    /// Arc hides the traffic lights with the sidebar; the floating sidebar carries its
    /// own set (FloatingSidebarController). Full screen keeps them in the revealed title bar.
    var trafficLightsHidden = false {
        didSet { if trafficLightsHidden != oldValue { updateTrafficLights(animated: isVisible) } }
    }
    private var appliedTrafficLightsHidden = false

    private func updateTrafficLights(animated: Bool) {
        let hide = trafficLightsHidden && !styleMask.contains(.fullScreen)
        guard hide != appliedTrafficLightsHidden else { return }
        appliedTrafficLightsHidden = hide
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { standardWindowButton($0) }
        // Hidden buttons rest at alpha 1: AppKit refuses to miniaturize a window whose
        // minimize button has alpha 0 (⌘M and the floating sidebar's yellow button did nothing).
        guard animated else {
            for b in buttons { b.alphaValue = 1; b.isHidden = hide }
            return
        }
        if !hide { for b in buttons where b.isHidden { b.alphaValue = 0; b.isHidden = false } }
        // Same timing as the sidebar's slide (ShellView.animateSidebar).
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.085
            for b in buttons { b.animator().alphaValue = hide ? 0 : 1 }
        } completionHandler: { [weak self] in
            guard let self, self.appliedTrafficLightsHidden == hide else { return }
            for b in buttons { b.isHidden = hide; b.alphaValue = 1 }
        }
    }

    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        positionTrafficLights()
        updateTrafficLights(animated: false)
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        CommandInputTrace.record("shell.makeKeyAndOrderFront.begin", window: self, captureStack: true)
        super.makeKeyAndOrderFront(sender)
        positionTrafficLights()
        CommandInputTrace.record("shell.makeKeyAndOrderFront.end", window: self)
    }

    private func positionTrafficLights() {
        guard !styleMask.contains(.fullScreen) else { return }
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (i, type) in buttons.enumerated() {
            guard let b = standardWindowButton(type), let sv = b.superview else { continue }
            let x: CGFloat = 13 + CGFloat(i) * 24
            let y = sv.bounds.height - CrackMetrics.titleRowCenter - b.frame.height / 2
            let target = NSPoint(x: x, y: y)
            if abs(b.frame.origin.x - target.x) > 0.5 || abs(b.frame.origin.y - target.y) > 0.5 {
                b.setFrameOrigin(target)
            }
        }
    }
}
