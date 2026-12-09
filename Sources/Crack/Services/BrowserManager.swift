import AppKit
import CrackCEF

/// One live Chromium browser for a tab. Tabs that have not been opened since
/// launch have no runtime; archiving a tab destroys its runtime.
@MainActor
final class TabRuntime {
    private(set) var tabID: UUID
    let browser: CrackBrowser
    /// Sidebar/WebContentState ownership. A native cloned frame can retain a
    /// different live engine context while binding to this destination Profile.
    let profileID: UUID
    let engineProfileID: UUID
    let mediaSession: BrowserMediaSession
    var lastModelURL: String
    var progress: Double = 0
    let loadingIndicator = LoadingIndicatorState()
    var themeColor: String = ""
    /// What the page paints behind its content ("#RRGGBB", "" until reported).
    var backgroundColor: String = ""
    /// Crack popped this tab's video out because the user left the tab (Arc's
    /// auto Picture in Picture); coming back brings the video home.
    var autoPictureInPicture = false
    var pendingAutoPictureInPicture = false
    var cancelledAutoPictureInPictureRequests: Set<UUID> = []
    var claimedPictureInPicturePresentationID: UUID?
    var lastMediaVisibility: Bool?
    var mediaVisibilityGeneration: UInt64 = 0
    var mediaRegistrationGeneration: UInt64 = 0
    var pendingAutoPictureInPictureRequestID: UUID?
    var pendingPictureInPicturePresentation: (id: UUID, sourceRect: CGRect?, autoRequestID: UUID?)?
    var pictureInPictureHistory = PictureInPictureSessionHistory()
    var lastNativePictureInPictureActive = false
    /// The engine handed over this tab's Picture in Picture video and the panel
    /// is showing it. The generation names one such showing.
    var pictureInPictureHosted = false
    var pictureInPictureHostGeneration: UInt64 = 0
    var linkAuthenticationLock: CrackLinkAuthenticationLock = .intrinsic
    /// This is engine commit provenance. lastModelURL may already contain an
    /// imperative application request before the engine changes its live URL.
    var lastCommittedURL: URL?
    /// Arc's URL ownership follows the actual visible entry, which can be a
    /// pending browser navigation before the document commits.
    var lastVisibleURL: URL?
    var pendingPictureInPictureExit: (id: UUID, phase: PictureInPictureSessionPhase, accepted: Bool?)?
    /// CEF's active camera and microphone signal; ordinary media playback
    /// does not set it.
    var mediaCapture = MediaCaptureState()
    /// Media controls and Picture in Picture treat either device as recording.
    var isRecordingMediaInput: Bool { mediaCapture.isActive }
    /// The page's Escape status, fed only by real consumed key ACKs. A new
    /// page starts as possibly consuming Escape since its creation.
    var escapeHeuristics = PeekEscapeHeuristics(status: .possiblyConsumed(Date()))
    /// Chrome-style hosting: the page's own window (nil until created, or for Alloy).
    var hostWindow: NSWindow? { browser.hostWindow }
    init(tabID: UUID, browser: CrackBrowser, profileID: UUID, modelURL: String, engineProfileID: UUID? = nil) {
        self.tabID = tabID
        self.browser = browser
        self.mediaSession = BrowserMediaSession(browser: browser)
        self.profileID = profileID
        self.engineProfileID = engineProfileID ?? profileID
        self.lastModelURL = modelURL
        self.lastVisibleURL = browser.visibleURL.flatMap(URL.init(string:))
        loadingIndicator.setLoading(browser.isLoading, at: ProcessInfo.processInfo.systemUptime)
    }
    func reassign(to id: UUID, modelURL: String) {
        tabID = id
        lastModelURL = modelURL
    }
}

@MainActor
protocol BrowserManagerDelegate: AnyObject {
    func browserManagerPeek(url: String, parentID: UUID, popup: Bool, sourceRect: NSRect?) -> CrackBrowser?
    func browserManagerDidUpdate(_ tabID: UUID)
    func browserManagerSnapshotNeedsUpdate(_ tabID: UUID)
    func browserManagerWillHideTab(_ tabID: UUID)
    func browserManagerDidUnloadTab(_ tabID: UUID)
    func browserManagerConfirmBeforeUnload(tabID: UUID, isReload: Bool, completion: @escaping (Bool) -> Void)
    func browserManager(statusMessage: String, tabID: UUID)
    func browserManagerStatusInvalidated(_ tabID: UUID)
    func browserManagerHandleModifiedLink(url: String, parentID: UUID, disposition: CrackModifiedLinkDisposition, modifierFlags: UInt) -> Bool
    func browserManagerModifiedLinkHost(url: String, parentID: UUID, disposition: CrackModifiedLinkDisposition, modifierFlags: UInt) -> CrackBrowser?
    func browserManagerHasActivePeek() -> Bool
    func browserManagerOpenLinkWindow(url: String, parentID: UUID, popup: Bool) -> CrackBrowser?
    func browserManagerOpenRoutedLink(url: String, parentID: UUID?, sourceProfileID: UUID,
                                     plan: LinkInternalRoutingPolicy.Plan, popup: Bool) -> CrackBrowser?
    /// Find in page results for one content; -1 = no new value.
    func browserManager(findMatches count: Int, activeMatch: Int, tabID: UUID)
    func browserManager(download: CrackDownloadInfo, profileID: UUID)
    func browserManager(fullscreen: Bool, tabID: UUID)
    func browserManager(pointerLocked: Bool, tabID: UUID)
    func browserManagerDevToolsHost(for tabID: UUID) -> NSView?
    /// A DevTools pane appeared or closed; the shell decides whether to show the dock.
    func browserManagerDevToolsChanged()
    /// Chrome's docked frontend moved its page placeholder (streamed while its splitter is dragged).
    func browserManagerDevToolsPageBoundsChanged()
    /// Chrome-style hosting: page windows appeared/changed; the shell re-attaches and orders them.
    func browserManagerPageWindowsChanged(focus: Bool)
    func browserManagerPermissionAnchor(for tabID: UUID) -> SitePermissionPresenter.Anchor?
    func browserManagerHandleKey(_ event: NSEvent) -> Bool
    func browserManagerHandleUnhandledKey(_ event: NSEvent) -> Bool
    func browserManagerDidAcknowledgeKey(_ event: NSEvent, type: Int, consumed: Bool, fromDebugger: Bool, contentAnchor: NSView?)
    /// A page of the window consumed Escape (after its Escape heuristics).
    func browserManager(consumedEscape escape: WindowExitRouting.ConsumedEscape, tabID: UUID)
    func browserManagerFocusedBrowser(_ tabID: UUID)
    func browserManagerOpenInternalURL(_ url: String)
    /// The page closed itself (window.close()).
    func browserManagerPageClosedTab(_ tabID: UUID)
}

extension BrowserManagerDelegate {
    func browserManagerPermissionAnchor(for tabID: UUID) -> SitePermissionPresenter.Anchor? { nil }
    func browserManagerHasActivePeek() -> Bool { false }
    func browserManagerOpenLinkWindow(url: String, parentID: UUID, popup: Bool) -> CrackBrowser? { nil }
    func browserManagerOpenRoutedLink(url: String, parentID: UUID?, sourceProfileID: UUID,
                                     plan: LinkInternalRoutingPolicy.Plan, popup: Bool) -> CrackBrowser? { nil }
    func browserManagerWillHideTab(_ tabID: UUID) {}
    func browserManagerDidUnloadTab(_ tabID: UUID) {}
    func browserManagerConfirmBeforeUnload(tabID: UUID, isReload: Bool, completion: @escaping (Bool) -> Void) {
        completion(false)
    }
}

extension WindowExitRouting.ConsumedEscape {
    init(_ action: PeekEscapeHeuristics.Action) {
        let status: WindowExitRouting.EscapeStatus
        switch action.status {
        case .possiblyConsumed: status = .possiblyConsumed
        case .unconsumed: status = .unconsumed
        case .consuming: status = .consuming
        }
        self.init(status: status, isTextFieldActive: action.isTextFieldActive,
                  isRepeated: action.repeatStatus == .repeated)
    }
}

extension WindowExitRouting.Via {
    var peekReason: PeekDismissalGate.Reason {
        switch self {
        case .escape(let prefersConfirmation): return .escape(prefersConfirmation: prefersConfirmation)
        case .exit: return .exit
        }
    }
}

// BEGIN BrowserCloseRequestRegistry — independently compiled by its focused tests.
@MainActor
final class BrowserCloseRequestRegistry {
    struct Ticket: Equatable {
        let tabID: UUID
        let identity: ObjectIdentifier
        let nonce: UUID
    }
    private struct Pending {
        let ticket: Ticket
        let completion: (Bool) -> Void
    }
    private var pending: [ObjectIdentifier: Pending] = [:]

    func register(tabID: UUID, identity: ObjectIdentifier, completion: @escaping (Bool) -> Void) -> Ticket? {
        guard pending[identity] == nil else { completion(false); return nil }
        let ticket = Ticket(tabID: tabID, identity: identity, nonce: UUID())
        pending[identity] = Pending(ticket: ticket, completion: completion)
        return ticket
    }

    func ticket(for identity: ObjectIdentifier) -> Ticket? { pending[identity]?.ticket }

    /// Remove before delivering a result so synchronous native callbacks and
    /// callbacks that start the next close cannot complete the old request twice.
    func take(_ ticket: Ticket) -> ((Bool) -> Void)? {
        guard pending[ticket.identity]?.ticket == ticket else { return nil }
        return pending.removeValue(forKey: ticket.identity)?.completion
    }
}
// END BrowserCloseRequestRegistry

/// Creates, shows, hides and tears down CEF browsers inside a container view.
@MainActor
final class BrowserManager: NSObject, @preconcurrency CrackBrowserDelegate {
    let store: SidebarStore
    let favicons: FaviconCache
    let privateSessionID: UUID?
    let container: NSView
    weak var delegate: BrowserManagerDelegate?
    var deferredRuntimeIDs: Set<UUID> = []
    private(set) var runtimes: [UUID: TabRuntime] = [:] {
        didSet {
            guard let onRuntimeSetChanged, oldValue.count != runtimes.count
                    || !oldValue.keys.allSatisfy({ runtimes[$0] != nil }) else { return }
            onRuntimeSetChanged()
        }
    }
    /// Window content reparenting: another standard window sharing this
    /// sidebar holds the tab's only live page. Such a tab is never created
    /// here; the window controller pulls the page over or shows a placeholder.
    var isHeldElsewhere: ((UUID) -> Bool)?
    /// The set of tabs with a live page in this window changed.
    var onRuntimeSetChanged: (() -> Void)?
    /// Tabs this window shows as placeholders. Their pane keeps its last
    /// output underneath the placeholder instead of being cleared.
    var placeholderIDs: Set<UUID> = []
    /// The focused pane's tab (the one toolbar actions and DevTools apply to).
    private(set) var visibleTabID: UUID?
    /// Every tab on screen, in pane order (one entry outside split view).
    private(set) var visibleTabIDs: [UUID] = []
    /// Split view: the view a tab's Alloy-hosted Chromium view should live in.
    var paneHost: ((UUID) -> NSView?)?
    private var byBrowser: [ObjectIdentifier: UUID] = [:]
    /// An exit from another pane must not clear the hovered page's status.
    private var statusOwnerID: UUID?
    /// Closing CEF browsers outlive their logical tab; keep them alive until OnBeforeClose.
    private var retiringBrowsers: [ObjectIdentifier: CrackBrowser] = [:]
    private let closeRequests = BrowserCloseRequestRegistry()
    /// Synchronous CEF creation can announce its host before show() has
    /// committed the visible panes. Reconcile native windows once the outer
    /// show finishes, rather than ordering them against that outgoing list.
    private var pageWindowUpdateDepth = 0
    private var pendingPageWindowFocus: Bool?
    private var pendingMediaWindowVisibility: Bool?
    private var mediaWindowVisibilityObserver: BrowserMediaWindowVisibilityObserver?
    /// Native MediaControlsDataStore has a separate controls identity/source map.
    private var mediaControlRegistrations: [UUID: UUID] = [:]
    private var mediaControlSourceMap: [UUID: UUID] = [:]
    private var mediaControlOrder: [UUID] = []

    init(store: SidebarStore, favicons: FaviconCache, container: NSView, privateSessionID: UUID? = nil) {
        self.store = store
        self.favicons = favicons
        self.container = container
        self.privateSessionID = privateSessionID
        super.init()
        mediaWindowVisibilityObserver = BrowserMediaWindowVisibilityObserver(
            windowProvider: { [weak self] in self?.container.window },
            diagnostic: { PictureInPictureDiagnostics.log("window-visibility \($0)") },
            onVisibilityChanged: { [weak self] visible in
                self?.mediaVisibilityChanged(windowVisible: visible)
            })
    }

    func runtime(for tabID: UUID) -> TabRuntime? { runtimes[tabID] }
    var visibleRuntime: TabRuntime? { visibleTabID.flatMap { runtimes[$0] } }

    /// A separated pinned page retains the very same Chromium browser and
    /// runtime (navigation history, DOM, loading state and media included).
    /// Arc makes the analogous change in windowContentSidebarItemMap.
    func canReassignRuntime(from source: UUID, toProfileID profileID: UUID) -> Bool {
        guard let runtime = runtimes[source], runtime.profileID == profileID else { return false }
        return closeRequests.ticket(for: ObjectIdentifier(runtime.browser)) == nil
    }

    @discardableResult
    func reassignRuntime(from source: UUID, to destination: UUID) -> Bool {
        guard source != destination, let runtime = runtimes[source], runtimes[destination] == nil,
              let tab = store.item(destination)?.tab,
              canReassignRuntime(from: source, toProfileID: store.profileID(for: destination)) else { return false }
        runtimes[source] = nil
        runtimes[destination] = runtime
        runtime.reassign(to: destination, modelURL: tab.url)
        runtime.browser.userInfo = destination.uuidString
        byBrowser[ObjectIdentifier(runtime.browser)] = destination
        if visibleTabID == source { visibleTabID = destination }
        visibleTabIDs = visibleTabIDs.map { $0 == source ? destination : $0 }
        if statusOwnerID == source { statusOwnerID = destination }
        if let value = devToolsViews.removeValue(forKey: source) { devToolsViews[destination] = value }
        if let value = devToolsPlaceholders.removeValue(forKey: source) { devToolsPlaceholders[destination] = value }
        if let value = devToolsDockedState.removeValue(forKey: source) { devToolsDockedState[destination] = value }
        return true
    }

    /// Switcher W uses Chromium's non-forced close boundary. A confirmation's
    /// Leave response is not acceptance: wait for this browser's actual close.
    /// The caller owns logical model changes and releases deferred IDs afterward.
    func requestCloseForTab(_ tabID: UUID, completion: @escaping (Bool) -> Void) {
        guard let browser = runtimes[tabID]?.browser else {
            deferredRuntimeIDs.insert(tabID)
            completion(true)
            return
        }
        guard closeRequests.register(tabID: tabID, identity: ObjectIdentifier(browser), completion: completion) != nil else { return }
        browser.requestClose()
    }

    @discardableResult
    func ensureRuntime(for tabID: UUID, allowEmpty: Bool = false, engineProfileID: UUID? = nil) -> TabRuntime? {
        guard !deferredRuntimeIDs.contains(tabID) else { return nil }
        if let r = runtimes[tabID] {
            if r.profileID == store.profileID(for: tabID) { return r }
            unload(tabID)
        }
        // One live page per sidebar item across the windows that share it.
        if isHeldElsewhere?(tabID) == true { return nil }
        // An empty split pane has no page yet (Arc shows the tinted card and the command bar).
        guard let item = store.item(tabID), let tab = item.tab, allowEmpty || !item.isEmptyTab else { return nil }
        let profileID = engineProfileID ?? store.profileID(for: tabID)
        let browser = CrackBrowser(frame: container.bounds, url: tab.url.isEmpty ? "about:blank" : tab.url,
                                 profileCachePath: AppPaths.chromiumCache(for: profileID).path,
                                 privateSessionID: privateSessionID?.uuidString, delegate: self)
        return register(browser: browser, tabID: tabID, engineProfileID: profileID)
    }

    /// Take over a live browser from elsewhere (a Little Crack being promoted
    /// to a tab): it keeps its history, scroll position and page state.
    @discardableResult
    func adopt(_ browser: CrackBrowser, for tabID: UUID) -> TabRuntime? {
        guard store.item(tabID)?.isTab == true else { browser.close(); return nil }
        if let existing = runtimes[tabID], existing.browser !== browser { unload(tabID) }
        let expectedPath = AppPaths.chromiumCache(for: store.profileID(for: tabID)).standardizedFileURL.path
        if browser.profileCachePath != expectedPath || browser.privateSessionID != privateSessionID?.uuidString {
            // Never carry a live authenticated page across a profile or private-session boundary.
            browser.close()
            return ensureRuntime(for: tabID, allowEmpty: true)
        }
        if browser.delegate !== self {
            NativeBrowserDialogRouter.shared.cancelAll(for: browser)
            SitePermissionPresenter.shared.detach(browser)
            NativeJavaScriptDialogs.shared.reset(for: browser)
            browser.cancelHTTPAuthenticationRequests()
            NativeHTTPAuthenticationDialogs.shared.reset(for: browser)
        }
        guard !browser.isClosed else { return nil }
        browser.containerView.removeFromSuperview()
        browser.delegate = self
        let rt = register(browser: browser, tabID: tabID)
        store.updateTab(tabID, url: browser.currentURL)
        updatePageTitle(browser.currentTitle, browser: browser, tabID: tabID)
        return rt
    }

    /// Bind an existing cloned Frame to its destination logical Profile while
    /// retaining the source's actual BrowserContext, as Arc's clone does.
    /// This never invokes ordinary adoption's URL-only replacement branch.
    @discardableResult
    func adoptHistoryClone(_ browser: CrackBrowser, for tabID: UUID, sourceProfileID: UUID) -> TabRuntime? {
        adoptNativeFrame(browser, for: tabID, engineProfileID: sourceProfileID)
    }

    /// Promotion transfers the same existing Frame. Its logical Profile must
    /// stay the source's logical Profile even if its actual context differs.
    @discardableResult
    func adoptExistingNativeFrame(_ browser: CrackBrowser, for tabID: UUID,
                                  logicalSourceProfileID: UUID, engineProfileID: UUID) -> TabRuntime? {
        guard store.profileID(for: tabID) == logicalSourceProfileID else { browser.close(); return nil }
        return adoptNativeFrame(browser, for: tabID, engineProfileID: engineProfileID)
    }

    private func adoptNativeFrame(_ browser: CrackBrowser, for tabID: UUID, engineProfileID: UUID) -> TabRuntime? {
        let expectedPath = AppPaths.chromiumCache(for: engineProfileID).standardizedFileURL.path
        guard !browser.isClosed, store.item(tabID)?.isTab == true,
              browser.profileCachePath == expectedPath,
              browser.privateSessionID == privateSessionID?.uuidString else {
            browser.close()
            return nil
        }
        if let existing = runtimes[tabID] {
            guard existing.browser === browser,
                  existing.engineProfileID == engineProfileID,
                  existing.profileID == store.profileID(for: tabID) else {
                browser.close()
                return nil
            }
            return existing
        }
        if browser.delegate !== self {
            NativeBrowserDialogRouter.shared.cancelAll(for: browser)
            SitePermissionPresenter.shared.detach(browser)
            NativeJavaScriptDialogs.shared.reset(for: browser)
            browser.cancelHTTPAuthenticationRequests()
            NativeHTTPAuthenticationDialogs.shared.reset(for: browser)
        }
        guard !browser.isClosed else { return nil }
        browser.containerView.removeFromSuperview()
        browser.delegate = self
        let runtime = register(browser: browser, tabID: tabID, engineProfileID: engineProfileID)
        store.updateTab(tabID, url: browser.currentURL)
        updatePageTitle(browser.currentTitle, browser: browser, tabID: tabID)
        return runtime
    }

    // MARK: Window content reparenting

    /// A live page leaving this window for another standard window that shares
    /// the sidebar. Everything that belongs to the content moves with it:
    /// the same Chromium browser (history, DOM, scroll, media), its media and
    /// Picture in Picture records, Escape heuristics and DevTools state.
    struct DetachedContent {
        let runtime: TabRuntime
        let devToolsView: NSView?
        let devToolsPlaceholder: DevToolsPlaceholder?
        let devToolsDocked: Bool?
    }

    /// A page that is closing (beforeunload, a pending close request) or
    /// whose logical tab is being torn down stays where it is.
    func canTransferRuntime(_ tabID: UUID) -> Bool {
        guard let runtime = runtimes[tabID], !deferredRuntimeIDs.contains(tabID), !runtime.browser.isClosed,
              runtime.profileID == store.profileID(for: tabID) else { return false }
        return closeRequests.ticket(for: ObjectIdentifier(runtime.browser)) == nil
    }

    /// Removes the page from this window without closing it. The pane it
    /// leaves keeps its last output until another page is presented there.
    func detachRuntime(_ tabID: UUID) -> DetachedContent? {
        guard canTransferRuntime(tabID), let runtime = runtimes[tabID] else { return nil }
        removeMediaControls(for: runtime.mediaSession.id)
        if statusOwnerID == tabID { clearStatus(immediately: true) }
        runtime.browser.cancelPendingPanePresentation()
        if let host = paneHost?(tabID), visibleTabIDs.contains(tabID) { emptiedPanes.insert(ObjectIdentifier(host)) }
        runtime.mediaSession.onUpdate = nil
        let content = DetachedContent(runtime: runtime,
                                      devToolsView: devToolsViews.removeValue(forKey: tabID),
                                      devToolsPlaceholder: devToolsPlaceholders.removeValue(forKey: tabID),
                                      devToolsDocked: devToolsDockedState.removeValue(forKey: tabID))
        byBrowser[ObjectIdentifier(runtime.browser)] = nil
        visibleTabIDs.removeAll { $0 == tabID }
        if visibleTabID == tabID { visibleTabID = visibleTabIDs.first }
        runtimes[tabID] = nil
        let view = runtime.browser.containerView
        view.isHidden = true
        view.removeFromSuperview()
        return content
    }

    /// Installs a page detached from another window. It stays hidden in the
    /// parking view until show() mounts it in this window's pane.
    func attachRuntime(_ content: DetachedContent) {
        let runtime = content.runtime, browser = runtime.browser, tabID = runtime.tabID
        if let existing = runtimes[tabID], existing !== runtime { unload(tabID) }
        if browser.delegate !== self {
            // Dialogs and prompts are presented on the window the page left.
            NativeBrowserDialogRouter.shared.cancelAll(for: browser)
            SitePermissionPresenter.shared.detach(browser)
            NativeJavaScriptDialogs.shared.reset(for: browser)
            browser.cancelHTTPAuthenticationRequests()
            NativeHTTPAuthenticationDialogs.shared.reset(for: browser)
        }
        browser.delegate = self
        let view = browser.containerView
        view.removeFromSuperview()
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        view.isHidden = true
        container.addSubview(view)
        byBrowser[ObjectIdentifier(browser)] = tabID
        runtimes[tabID] = runtime
        runtime.mediaSession.onUpdate = { [weak self, weak runtime] state in
            guard let self, let runtime, self.runtimes[runtime.tabID] === runtime else { return }
            self.mediaSessionUpdated(runtime, state: state)
        }
        if let value = content.devToolsView { devToolsViews[tabID] = value }
        if let value = content.devToolsPlaceholder { devToolsPlaceholders[tabID] = value }
        if let value = content.devToolsDocked { devToolsDockedState[tabID] = value }
    }

    /// The page moved to a window that does not show it (its holder closed).
    func pauseMedia(for tabID: UUID) {
        // Read the current session first; pausing idle media is a no-op.
        guard let media = runtimes[tabID]?.mediaSession else { return }
        media.refresh { [weak media] _ in media?.perform("pause") }
    }

    /// Popup host: a browser shell CEF will fill with window.open content.
    func makePopupHost(for tabID: UUID, engineProfileID: UUID? = nil) -> CrackBrowser {
        let profileID = engineProfileID ?? store.profileID(for: tabID)
        let browser = CrackBrowser(frame: container.bounds, url: nil,
                                 profileCachePath: AppPaths.chromiumCache(for: profileID).path,
                                 privateSessionID: privateSessionID?.uuidString, delegate: self)
        register(browser: browser, tabID: tabID, engineProfileID: profileID)
        return browser
    }

    @discardableResult
    private func register(browser: CrackBrowser, tabID: UUID, engineProfileID: UUID? = nil) -> TabRuntime {
        browser.userInfo = tabID.uuidString
        let v = browser.containerView
        v.frame = container.bounds
        v.autoresizingMask = [.width, .height]
        v.isHidden = true
        container.addSubview(v)
        let profileID = store.profileID(for: tabID)
        browser.downloadDirectory = store.profile(profileID)?.downloadDirectory
        let rt = TabRuntime(tabID: tabID, browser: browser, profileID: profileID,
                            modelURL: store.item(tabID)?.tab?.url ?? browser.currentURL,
                            engineProfileID: engineProfileID)
        runtimes[tabID] = rt
        byBrowser[ObjectIdentifier(browser)] = tabID
        rt.mediaSession.onUpdate = { [weak self, weak rt] state in
            guard let self, let rt, self.runtimes[rt.tabID] === rt else { return }
            self.mediaSessionUpdated(rt, state: state)
        }
        if let t = store.item(tabID)?.tab, t.muted { browser.setAudioMuted(true) }
        return rt
    }

    func show(_ tabID: UUID?, focus: Bool) {
        show(tabID.map { [$0] } ?? [], focused: tabID, focus: focus)
    }

    /// Show several tabs at once (split view); `focused` gets keyboard focus.
    func show(_ tabIDs: [UUID], focused: UUID?, focus: Bool) {
        // Arc attaches a page from its pane, i.e. after the window content has been
        // bound to that pane. An engine callback that selects a new tab (popup/new-tab
        // routing) runs before the shell has bound a pane card to it; committing
        // visibleTabIDs now would leave the pane on the outgoing page while refresh()
        // sees nothing to change. Leave the switch to the refresh that the selection
        // already scheduled.
        if let paneHost, tabIDs.contains(where: { paneHost($0) == nil }) { return }
        pageWindowUpdateDepth += 1
        defer { finishPageWindowUpdates() }
        let newSet = Set(tabIDs)
        if newSet != Set(visibleTabIDs) { clearStatus(immediately: true) }
        // A single page replacing a single page in the same pane (pane hosting).
        let outgoing = visibleTabIDs.filter { !newSet.contains($0) }
        let replacedBrowser = outgoing.count == 1 && tabIDs.filter({ !visibleTabIDs.contains($0) }).count == 1
            ? runtimes[outgoing[0]]?.browser : nil
        for previous in visibleTabIDs where !newSet.contains(previous) {
            leaveTab(previous)
            // Cancel a delayed create/present for a tab that is no longer selected.
            // Keep the shared pane output until its replacement is ready.
            runtimes[previous]?.browser.cancelPendingPanePresentation()
        }
        let wasVisible = Set(visibleTabIDs)
        var shown: [UUID] = []
        for id in tabIDs {
            guard let rt = ensureRuntime(for: id) else {
                if let host = paneHost?(id), !placeholderIDs.contains(id) {
                    CrackCEFRuntime.clearPaneHost(host)
                    emptiedPanes.remove(ObjectIdentifier(host))
                    paneLastPresented[ObjectIdentifier(host)] = nil
                }
                shown.append(id)
                continue
            }
            if !wasVisible.contains(id) {
                returnToTab(rt)
            }
            let v = rt.browser.containerView
            // Each page's native view lives in its visible pane's view hierarchy.
            if let host = paneHost?(id), v.superview !== host {
                v.removeFromSuperview()
                host.addSubview(v)
            }
            v.frame = v.superview?.bounds ?? container.bounds
            v.isHidden = false
            // The visible slot owns the compositor. Present after mounting the
            // native view; a delayed CEF create keeps the old pane output until
            // the exact selected browser becomes ready.
            if let host = paneHost?(id) {
                let pane = ObjectIdentifier(host)
                if emptiedPanes.remove(pane) != nil, paneLastPresented[pane] != id {
                    // The pane kept its last output while it had no page. A
                    // different page must not reveal or borrow that content.
                    CrackCEFRuntime.clearPaneHost(host)
                }
                rt.browser.present(in: host, from: wasVisible.contains(id) ? nil : replacedBrowser)
                paneLastPresented[pane] = id
            }
            shown.append(id)
        }
        for (id, other) in runtimes where !newSet.contains(id) {
            other.browser.containerView.isHidden = true
            if other.browser.containerView.superview !== container {
                other.browser.containerView.removeFromSuperview()
                container.addSubview(other.browser.containerView)
            }
        }
        visibleTabIDs = shown
        visibleTabID = focused.flatMap { newSet.contains($0) ? $0 : nil } ?? shown.first
        SitePermissionPresenter.shared.refreshSoon()
        if focus, let f = visibleTabID, let rt = runtimes[f] { rt.browser.setFocused(true) }
        syncDevToolsVisibility()
        notifyPageWindowsChanged(focus: focus)
    }

    /// Pane roots (PaneCardView.webArea) whose page left without a successor,
    /// and the tab each pane root last presented.
    private var emptiedPanes: Set<ObjectIdentifier> = []
    private var paneLastPresented: [ObjectIdentifier: UUID] = [:]

    /// A visible pane lost its page (no-tab state, an empty split pane, Space
    /// creation). Arc's ordinary detach keeps the pane compositor and its
    /// output; the card hides the web host instead of clearing it. The pane is
    /// cleared lazily only if a different page is presented into it next.
    func paneBecameEmpty(_ host: NSView) {
        emptiedPanes.insert(ObjectIdentifier(host))
    }

    /// Park pages that are about to leave the visible panes before the shell
    /// relayouts its cards. A reused card can change its web area (standard vs
    /// developer toolbar, the no-tab toolbar); resizing the outgoing page on its
    /// way out, and back while it is hidden, makes Chromium advance that page's
    /// fallback to an empty surface (DelegatedFrameHost::EmbedSurface hidden
    /// resize branch), so returning to it shows only its background until it
    /// paints again. The parking view does not autoresize, so a parked page
    /// keeps the size of its last frame. Arc detaches the outgoing host view
    /// before attaching the next one.
    func parkPagesLeaving(for nextIDs: [UUID]) {
        let next = Set(nextIDs)
        for id in visibleTabIDs where !next.contains(id) {
            guard let view = runtimes[id]?.browser.containerView, view.superview !== container else { continue }
            view.isHidden = true
            view.removeFromSuperview()
            container.addSubview(view)
        }
    }

    /// True when a visible pane's page is not actually mounted in that pane,
    /// even though the visible tab IDs already match (for example a page whose
    /// switch arrived through an engine callback before its pane existed).
    func panesNeedPresentation(_ ids: [UUID]) -> Bool {
        guard let paneHost else { return false }
        return ids.contains { id in
            guard let rt = runtimes[id], let host = paneHost(id) else { return false }
            let view = rt.browser.containerView
            return view.superview !== host || view.isHidden
        }
    }

    private func notifyPageWindowsChanged(focus: Bool) {
        guard pageWindowUpdateDepth == 0 else {
            // Preserve the final caller's focus intent, including false. The
            // enclosing show writes its final intent after committing its IDs.
            pendingPageWindowFocus = focus
            return
        }
        delegate?.browserManagerPageWindowsChanged(focus: focus)
    }

    private func finishPageWindowUpdates() {
        pageWindowUpdateDepth -= 1
        guard pageWindowUpdateDepth == 0 else { return }
        let visibility = pendingMediaWindowVisibility
        let focus = pendingPageWindowFocus
        // Clear before delivery: either callback may reenter show(). The
        // visible IDs are committed now, so a native key event generated while
        // mounting a CEF page cannot restore the outgoing source's visibility.
        pendingMediaWindowVisibility = nil
        pendingPageWindowFocus = nil
        if let visibility { mediaVisibilityChanged(windowVisible: visibility) }
        if let focus { delegate?.browserManagerPageWindowsChanged(focus: focus) }
    }

    func unload(_ tabID: UUID) {
        guard let rt = runtimes[tabID] else { return }
        removeMediaControls(for: rt.mediaSession.id)
        rt.mediaSession.stop()
        PictureInPictureChrome.shared.deactivate(sessionID: rt.mediaSession.id)
        let identity = ObjectIdentifier(rt.browser)
        let cancellation = closeRequests.ticket(for: identity).flatMap { closeRequests.take($0) }
        if statusOwnerID == tabID { clearStatus(immediately: true) }
        if visibleTabID == tabID { visibleTabID = nil }
        visibleTabIDs.removeAll { $0 == tabID }
        rt.browser.containerView.isHidden = true
        runtimes[tabID] = nil
        delegate?.browserManagerDidUnloadTab(tabID)
        devToolsViews[tabID] = nil
        devToolsPlaceholders[tabID] = nil
        devToolsDockedState[tabID] = nil
        retiringBrowsers[identity] = rt.browser
        rt.browser.close()
        // Profile replacement can call unload from inside ensureRuntime. Deliver
        // cancellation after that synchronous replacement has finished, avoiding
        // a reentrant refresh that creates a second runtime for the same tab.
        if let cancellation { DispatchQueue.main.async { cancellation(false) } }
    }

    /// Reconcile each window's live pages with the shared logical tabs. A profile
    /// change always destroys the old context's page before creating a replacement.
    func pruneMissingTabs() {
        for (id, runtime) in Array(runtimes) {
            guard let tab = store.item(id)?.tab, runtime.profileID == store.profileID(for: id) else {
                unload(id)
                continue
            }
            runtime.browser.downloadDirectory = store.profile(runtime.profileID)?.downloadDirectory
            guard runtime.lastModelURL != tab.url else { continue }
            runtime.lastModelURL = tab.url
            if runtime.browser.currentURL != tab.url { runtime.browser.loadURL(tab.url) }
        }
    }

    func closeAll() {
        mediaWindowVisibilityObserver?.stop()
        mediaWindowVisibilityObserver = nil
        pendingMediaWindowVisibility = nil
        for id in Array(runtimes.keys) { unload(id) }
    }

    func layoutVisible() {
        for id in visibleTabIDs {
            guard let v = runtimes[id]?.browser.containerView else { continue }
            v.frame = v.superview?.bounds ?? container.bounds
        }
    }

    private func tabID(of browser: CrackBrowser) -> UUID? {
        guard let id = byBrowser[ObjectIdentifier(browser)], let runtime = runtimes[id], runtime.browser === browser,
              store.item(id)?.isTab == true, runtime.profileID == store.profileID(for: id) else { return nil }
        return id
    }

    // MARK: Native media sessions and Picture in Picture

    private func invalidatePendingPictureInPicture(_ runtime: TabRuntime, newVisibility: Bool? = nil) {
        if let newVisibility, runtime.lastMediaVisibility != newVisibility {
            runtime.pendingPictureInPicturePresentation = nil
        }
        if let requestID = runtime.pendingAutoPictureInPictureRequestID {
            runtime.cancelledAutoPictureInPictureRequests.insert(requestID)
        }
        runtime.pendingAutoPictureInPicture = false
        runtime.pendingAutoPictureInPictureRequestID = nil
    }

    private func leaveTab(_ tabID: UUID) {
        delegate?.browserManagerWillHideTab(tabID)
        guard let runtime = runtimes[tabID] else { return }
        invalidatePendingPictureInPicture(runtime, newVisibility: false)
        runtime.mediaVisibilityGeneration &+= 1
        runtime.mediaRegistrationGeneration &+= 1
        let visibilityGeneration = runtime.mediaVisibilityGeneration
        let registrationGeneration = runtime.mediaRegistrationGeneration
        runtime.lastMediaVisibility = false
        runtime.mediaSession.refresh { [weak self, weak runtime] state in
            guard let self, let runtime, self.runtimes[runtime.tabID] === runtime,
                  runtime.mediaVisibilityGeneration == visibilityGeneration,
                  !self.isMediaContentVisible(runtime) else { return }
            self.updateAutomaticPictureInPicture(runtime, state: state, visible: false)
            if runtime.mediaRegistrationGeneration == registrationGeneration {
                self.updateMediaControlsRegistration(runtime, state: state, visible: false)
            }
        }
    }

    private func returnToTab(_ runtime: TabRuntime) {
        invalidatePendingPictureInPicture(runtime, newVisibility: true)
        runtime.mediaVisibilityGeneration &+= 1
        runtime.mediaRegistrationGeneration &+= 1
        let visibilityGeneration = runtime.mediaVisibilityGeneration
        let registrationGeneration = runtime.mediaRegistrationGeneration
        runtime.lastMediaVisibility = true
        // Keep an outstanding request's ownership until it answers. A late
        // enter must be closed rather than mistaken for a manual request.
        runtime.mediaSession.refresh { [weak self, weak runtime] state in
            guard let self, let runtime, self.runtimes[runtime.tabID] === runtime,
                  runtime.mediaVisibilityGeneration == visibilityGeneration,
                  self.isMediaContentVisible(runtime) else { return }
            self.updateAutomaticPictureInPicture(runtime, state: state, visible: true)
            if runtime.mediaRegistrationGeneration == registrationGeneration {
                self.updateMediaControlsRegistration(runtime, state: state, visible: true)
            }
        }
    }

    /// Invoke on actual source/window visibility changes, not on media polling:
    /// Arc permits manual PiP while the source page is already visible.
    func mediaVisibilityChanged(windowVisible: Bool) {
        guard pageWindowUpdateDepth == 0 else {
            pendingMediaWindowVisibility = windowVisible
            return
        }
        // Arc's key/app/occlusion updater obtains its candidate IDs from the
        // current WindowContents split/modal content, not every live source
        // in the browser. Hidden tabs get their explicit leaveTab transition.
        // Replaying those hidden sources here can resurrect an evicted/closed
        // card and reorder the shelf during the button's mouse-down/up pair.
        var evaluated: Set<UUID> = []
        for id in visibleTabIDs where evaluated.insert(id).inserted {
            guard let runtime = runtimes[id] else { continue }
            let visible = windowVisible
            PictureInPictureDiagnostics.log("mini-visibility-evaluate source=\(runtime.mediaSession.id) previous=\(String(describing: runtime.lastMediaVisibility)) visible=\(visible) explicitWindow=\(String(describing: windowVisible)) selected=\(visibleTabIDs.contains(runtime.tabID)) key=\(container.window?.isKeyWindow ?? false) event=\(NSApp.currentEvent?.type.rawValue ?? 0)")
            invalidatePendingPictureInPicture(runtime, newVisibility: visible)
            runtime.lastMediaVisibility = visible
            runtime.mediaVisibilityGeneration &+= 1
            runtime.mediaRegistrationGeneration &+= 1
            let visibilityGeneration = runtime.mediaVisibilityGeneration
            let registrationGeneration = runtime.mediaRegistrationGeneration
            runtime.mediaSession.refresh { [weak self, weak runtime] state in
                guard let self, let runtime, self.runtimes[runtime.tabID] === runtime,
                      runtime.mediaVisibilityGeneration == visibilityGeneration,
                      self.visibleTabIDs.contains(runtime.tabID) else { return }
                // The lifecycle action carries an explicit visibility value.
                // In particular, app resumption publishes true before macOS
                // necessarily updates its physical occlusion flag. Preserve
                // that action through the asynchronous CEF state refresh.
                self.updateAutomaticPictureInPicture(runtime, state: state, visible: visible)
                if runtime.mediaRegistrationGeneration == registrationGeneration {
                    self.updateMediaControlsRegistration(runtime, state: state, visible: visible)
                }
            }
        }
    }

    private func isMediaContentVisible(_ runtime: TabRuntime) -> Bool {
        // WindowProviding.window(WindowState.id) is Arc's top-level browser
        // window. CEF's page windows are rendering transport, whose temporary
        // attach/occlusion changes must not create product visibility events.
        guard visibleTabIDs.contains(runtime.tabID), container.window != nil else { return false }
        return runtime.lastMediaVisibility ?? isBrowserWindowPhysicallyVisible
    }

    private var isBrowserWindowPhysicallyVisible: Bool {
        guard let window = container.window else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    private func updateAutomaticPictureInPicture(_ runtime: TabRuntime, state: BrowserMediaState, visible: Bool) {
        let site = PictureInPictureSiteConfiguration.configuration(for: state.routedURL ?? state.url)
        let kinds = Set(state.contentTypes ?? [])
        // A mixed multi-player content type remains unresolved. Never invent
        // a first/largest DOM-video selection rule.
        let kind = kinds.count == 1 ? kinds.first.flatMap(PictureInPictureAutomaticContext.MediaContentType.init(rawValue:)) : nil
        let context = PictureInPictureAutomaticContext(
            hasSourceURL: !state.url.isEmpty, sourceMatchesDisallowList: site.disallowed,
            globallyDisabled: !store.settings.autoPictureInPicture, sitePermissionBlocked: state.autoPiPPermission == 2,
            isWebContentVisible: visible, isWebContentFullscreen: state.fullscreen,
            isApplicationHidden: NSApp.isHidden, isPictureInPictureActive: state.pip,
            isRecording: runtime.isRecordingMediaInput, hasWebContent: state.available,
            mediaSessionIsActive: state.status == 0, mediaContentType: kind,
            isMuted: state.muted, isAudible: state.audible,
            activatesWhenInaudible: site.customAttributes.contains("activatesWhenInaudible"), suppressRequest: false)
        switch PictureInPictureAutomaticPolicy.evaluate(context) {
        case .request:
            guard !state.pip, !runtime.pendingAutoPictureInPicture,
                  runtime.pendingPictureInPicturePresentation == nil else { return }
            runtime.pendingAutoPictureInPicture = true
            let requestID = UUID()
            runtime.pendingAutoPictureInPictureRequestID = requestID
            runtime.mediaSession.perform("enterPiP") { [weak self, weak runtime] accepted in
                guard let self, let runtime, self.runtimes[runtime.tabID] === runtime else { return }
                if !accepted { runtime.cancelledAutoPictureInPictureRequests.remove(requestID) }
                guard runtime.pendingAutoPictureInPictureRequestID == requestID else { return }
                runtime.pictureInPictureHistory.append(accepted ? .pendingActive : .requestFailed)
                if !accepted {
                    runtime.pendingAutoPictureInPicture = false
                    runtime.pendingAutoPictureInPictureRequestID = nil
                    if runtime.pendingPictureInPicturePresentation?.autoRequestID == requestID {
                        runtime.pendingPictureInPicturePresentation = nil
                    }
                }
                self.delegate?.browserManagerDidUpdate(runtime.tabID)
            }
        case .exit:
            requestPictureInPictureExit(runtime, phase: .pendingHidden)
        case .none: break
        }
    }

    private func requestPictureInPictureExit(_ runtime: TabRuntime,
                                            phase: PictureInPictureSessionPhase,
                                            pause: Bool? = nil,
                                            completion: (() -> Void)? = nil) {
        guard runtime.mediaSession.state.pip || runtime.pictureInPictureHosted,
              runtime.pendingPictureInPictureExit == nil else {
            completion?()
            return
        }
        let requestID = UUID()
        runtime.pendingPictureInPictureExit = (requestID, phase, nil)
        runtime.mediaSession.perform(pause == nil ? "exitPiP" : "closePiP", pause: pause) { [weak self, weak runtime] accepted in
            defer { completion?() }
            guard let self, let runtime, self.runtimes[runtime.tabID] === runtime,
                  runtime.pendingPictureInPictureExit?.id == requestID else { return }
            runtime.pendingPictureInPictureExit?.accepted = accepted
            runtime.pictureInPictureHistory.append(accepted ? phase : .closeFailed)
            // The native close can complete before the transport reply arrives.
            // Preserve Arc's request -> callback ordering in that case.
            if accepted && !runtime.mediaSession.state.pip {
                runtime.pictureInPictureHistory.append(PictureInPictureSessionHistory.terminalPhase(
                    after: phase, optionKeyHeld: NSApp.currentEvent?.modifierFlags.contains(.option) == true))
            }
            if !accepted || !runtime.mediaSession.state.pip { runtime.pendingPictureInPictureExit = nil }
            self.delegate?.browserManagerDidUpdate(runtime.tabID)
        }
    }

    /// Turning automatic Picture in Picture off for a site: with the PiP content's
    /// URL present, block automatic PiP for that URL, then leave the session as
    /// pending hidden. Minimize leaves it the same way with a different reason,
    /// so the exit transport matches Minimize's.
    private func turnOffAutomaticPictureInPicture(_ runtime: TabRuntime) {
        let url = runtime.mediaSession.state.url
        guard runtimes[runtime.tabID] === runtime, runtime.mediaSession.state.pip,
              !url.isEmpty, URL(string: url) != nil else { return }
        runtime.browser.setAutoPictureInPictureSetting(.block, for: url)
        PictureInPictureDiagnostics.log("pip-turn-off url=\(url) setting=\(runtime.browser.autoPictureInPictureSetting(for: url).rawValue)")
        requestPictureInPictureExit(runtime, phase: .pendingHidden, pause: false)
        runtime.mediaSession.refresh()
    }

    /// Mutes the source web content, as the sidebar media control does.
    private func togglePictureInPictureMute(_ runtime: TabRuntime) {
        guard runtimes[runtime.tabID] === runtime else { return }
        let muted = !runtime.mediaSession.state.muted
        store.setMuted(runtime.tabID, muted)
        runtime.browser.setAudioMuted(muted)
        runtime.mediaSession.refresh()
        delegate?.browserManagerDidUpdate(runtime.tabID)
    }

    private func bringToFront(_ tabID: UUID, fromPictureInPicture: Bool = false) {
        // Arc's Back to Tab: the PiP window stays until the session has left
        // (DOM leavepictureinpicture), then the source is shown already
        // displaying its video; no in-page PiP placeholder frame is exposed.
        // Selecting first exposes Chromium's black placeholder instead.
        if fromPictureInPicture, let runtime = runtimes[tabID], runtime.mediaSession.state.pip {
            requestPictureInPictureExit(runtime, phase: .userRequestedClose) { [weak self] in
                guard let self, self.store.item(tabID)?.tab != nil else { return }
                self.selectAndRaise(tabID)
            }
            return
        }
        selectAndRaise(tabID)
    }

    private func selectAndRaise(_ tabID: UUID) {
        store.selectTab(tabID)
        container.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func updateMediaControlsRegistration(_ runtime: TabRuntime, state: BrowserMediaState, visible: Bool) {
        guard state.available else {
            removeMediaControls(for: runtime.mediaSession.id)
            return
        }
        let types = Set(state.contentTypes ?? [])
        let type = types.count == 1 ? types.first.flatMap(MediaControlsRegistrationContext.MediaContentType.init(rawValue:)) : nil
        let source = runtime.mediaSession.id
        let context = MediaControlsRegistrationContext(
            isWebContentVisible: visible, isRecording: runtime.isRecordingMediaInput,
            recordingControlsEnabled: true, hasWebContent: state.available,
            mediaContentType: type, mediaSessionIsActive: state.status == 0,
            isMuted: state.muted, isCurrentlyRegistered: mediaControlSourceMap[source] != nil)
        let decision = MediaControlsRegistrationPolicy.evaluate(context)
        PictureInPictureDiagnostics.log("mini-registration source=\(source) decision=\(decision) visible=\(visible) status=\(state.status) existing=\(mediaControlSourceMap[source] != nil) count=\(mediaControlOrder.count)")
        switch decision {
        case .present:
            if mediaControlSourceMap[source] == nil {
                let control = UUID()
                mediaControlSourceMap[source] = control
                mediaControlRegistrations[control] = source
                mediaControlOrder.append(control)
                while mediaControlOrder.count > 5 { removeMediaControl(mediaControlOrder[0]) }
            }
        case .dismiss: removeMediaControls(for: source)
        case .none: break
        }
        delegate?.browserManagerDidUpdate(runtime.tabID)
    }

    private func removeMediaControls(for source: UUID) {
        if let control = mediaControlSourceMap[source] { removeMediaControl(control) }
    }

    private func removeMediaControl(_ control: UUID) {
        guard let source = mediaControlRegistrations.removeValue(forKey: control) else { return }
        PictureInPictureDiagnostics.log("mini-unregister control=\(control) source=\(source) countBefore=\(mediaControlOrder.count)")
        if mediaControlSourceMap[source] == control { mediaControlSourceMap[source] = nil }
        mediaControlOrder.removeAll { $0 == control }
    }

    /// Polling changes a registered child's snapshot, never its registration.
    private func canReturnToPictureInPicture(_ runtime: TabRuntime, state: BrowserMediaState) -> Bool {
        !runtime.isRecordingMediaInput && !state.url.isEmpty
            && Set(state.contentTypes ?? []) == [2]
            && !PictureInPictureSiteConfiguration.configuration(for: state.routedURL ?? state.url).disallowed
    }

    func mediaControlsPresentation() -> (sessions: [UUID: SidebarMediaSessionSnapshot], visible: [UUID]) {
        var snapshots: [UUID: SidebarMediaSessionSnapshot] = [:]
        var visible: [UUID] = []
        for control in mediaControlOrder {
            guard let source = mediaControlRegistrations[control],
                  let runtime = runtimes.values.first(where: { $0.mediaSession.id == source }),
                  let item = store.item(runtime.tabID), let tab = item.tab else { continue }
            let state = runtime.mediaSession.state
            let status: SidebarMediaSessionSnapshot.Status
            switch state.status { case 0: status = .active; case 1: status = .ducking; case 2: status = .suspended; default: status = .inactive }
            let icon = CrackIconResources.nsImage(for: item.customIcon, size: 16)
                ?? favicons.image(forKey: tab.customIconKey ?? tab.faviconKey)
            snapshots[control] = SidebarMediaSessionSnapshot(
                id: control, tabID: runtime.tabID, title: item.displayTitle, icon: icon,
                url: URL(string: state.url), volume: state.volume ?? 1, isTabMuted: state.muted,
                mediaType: runtime.isRecordingMediaInput ? .recording : .audioVideo,
                status: status, hasNextTrack: state.supports(3), hasPreviousTrack: state.supports(2),
                canToggleMicrophone: state.supports(13), canToggleCamera: state.supports(14),
                isMicrophoneOn: state.microphone == 2, isCameraOn: state.camera == 1,
                isBackToPictureInPictureEnabled: canReturnToPictureInPicture(runtime, state: state))
            if runtime.pictureInPictureHistory.permitsMediaControls && !state.pip { visible.append(control) }
        }
        return (snapshots, visible)
    }

    func performMediaControl(_ control: UUID, action: SidebarMediaSessionAction) {
        guard let source = mediaControlRegistrations[control],
              let runtime = runtimes.values.first(where: { $0.mediaSession.id == source }) else { return }
        let media = runtime.mediaSession
        PictureInPictureDiagnostics.log("mini-action control=\(control) source=\(source) action=\(action)")
        switch action {
        case .setVolume(let volume): media.perform("volume", volume: volume)
        case .setPaused(let paused): media.perform(paused ? "pause" : "play")
        case .nextTrack: media.perform("next")
        case .previousTrack: media.perform("previous")
        case .backToTab: bringToFront(runtime.tabID)
        case .backToPictureInPicture(let sourceRect):
            if !media.state.pip && canReturnToPictureInPicture(runtime, state: media.state) {
                let requestID = UUID()
                runtime.pendingPictureInPicturePresentation = (requestID, sourceRect, runtime.pendingAutoPictureInPictureRequestID)
                PictureInPictureDiagnostics.log("mini-pip-request sourceRect=\(String(describing: sourceRect)) autoPending=\(runtime.pendingAutoPictureInPicture)")
                // A key-window visibility evaluation may already have sent the
                // same source's native request. Preserve the card rectangle
                // for that presentation instead of issuing a second request.
                if runtime.pendingAutoPictureInPicture { break }
                media.perform("enterPiP") { [weak self, weak runtime] accepted in
                    guard let self, let runtime, self.runtimes[runtime.tabID] === runtime,
                          runtime.pendingPictureInPicturePresentation?.id == requestID else { return }
                    runtime.pictureInPictureHistory.append(accepted
                        ? (runtime.lastNativePictureInPictureActive ? .active : .pendingActive) : .requestFailed)
                    if !accepted { runtime.pendingPictureInPicturePresentation = nil }
                    self.delegate?.browserManagerDidUpdate(runtime.tabID)
                }
            }
        case .toggleMuted:
            let muted = !media.state.muted
            store.setMuted(runtime.tabID, muted)
            runtime.browser.setAudioMuted(muted)
            media.refresh()
        case .toggleCamera: media.perform("camera")
        case .toggleMicrophone: media.perform("microphone")
        case .close:
            runtime.mediaRegistrationGeneration &+= 1
            removeMediaControl(control)
        }
        delegate?.browserManagerDidUpdate(runtime.tabID)
    }

    private func mediaSessionUpdated(_ runtime: TabRuntime, state: BrowserMediaState) {
        let media = runtime.mediaSession
        if state.pip != runtime.lastNativePictureInPictureActive {
            runtime.lastNativePictureInPictureActive = state.pip
            if state.pip { runtime.pictureInPictureHistory.append(.active) }
            else if let pending = runtime.pendingPictureInPictureExit {
                runtime.pendingPictureInPicturePresentation = nil
                if pending.accepted == true {
                    runtime.pictureInPictureHistory.append(PictureInPictureSessionHistory.terminalPhase(
                        after: pending.phase, optionKeyHeld: NSApp.currentEvent?.modifierFlags.contains(.option) == true))
                    runtime.pendingPictureInPictureExit = nil
                }
            } else {
                runtime.pendingPictureInPicturePresentation = nil
                runtime.pictureInPictureHistory.append(PictureInPictureSessionHistory.terminalPhase(
                    after: runtime.pictureInPictureHistory.latest,
                    optionKeyHeld: NSApp.currentEvent?.modifierFlags.contains(.option) == true))
            }
        }
        if state.pip {
            if !runtime.cancelledAutoPictureInPictureRequests.isEmpty && isMediaContentVisible(runtime) {
                runtime.cancelledAutoPictureInPictureRequests.removeAll()
                requestPictureInPictureExit(runtime, phase: .pendingHidden)
                return
            }
            runtime.cancelledAutoPictureInPictureRequests.removeAll()
            if runtime.pendingAutoPictureInPicture {
                runtime.autoPictureInPicture = true
                runtime.pendingAutoPictureInPicture = false
                runtime.pendingAutoPictureInPictureRequestID = nil
                if isMediaContentVisible(runtime) {
                    runtime.cancelledAutoPictureInPictureRequests.removeAll()
                    requestPictureInPictureExit(runtime, phase: .pendingHidden)
                    return
                }
            }
            syncPictureInPicturePresentation(runtime, state: state)
        } else {
            // The panel is not taken down here: the engine reports the end of
            // the session itself, and a snapshot can be older than a showing.
            runtime.autoPictureInPicture = false
            runtime.claimedPictureInPicturePresentationID = nil
        }
        if !state.available {
            invalidatePendingPictureInPicture(runtime)
            runtime.pendingPictureInPicturePresentation = nil
            runtime.pendingPictureInPictureExit = nil
            runtime.cancelledAutoPictureInPictureRequests.removeAll()
            removeMediaControls(for: media.id)
        }
        if media.sidebarStateChanged { delegate?.browserManagerDidUpdate(runtime.tabID) }
    }

    private func pictureInPicturePlayback(_ state: BrowserMediaState) -> PictureInPicturePlaybackSnapshot {
        let attributes = PictureInPictureSiteConfiguration.configuration(for: state.routedURL ?? state.url).customAttributes
        let showMeeting = state.pipMicrophoneVisible == true || state.pipCameraVisible == true || state.pipHangUpVisible == true
        return PictureInPicturePlaybackSnapshot(
            isPlaying: state.playing, duration: state.duration ?? 0,
            playbackTime: state.time ?? 0, showPlaybackControls: state.pipPlayPauseVisible == true,
            closeEnabled: !attributes.contains("disableCloseButton"),
            playPauseEnabled: !attributes.contains("disablePlayButton"),
            skipEnabled: !attributes.contains("disableSkipButton"), seekEnabled: !attributes.contains("disableScrubButton"),
            showNextButton: state.pipNextTrackVisible == true, showPreviousButton: state.pipPreviousTrackVisible == true,
            microphoneEnabled: state.supports(13), cameraEnabled: state.supports(14),
            hangUpEnabled: state.supports(15), microphoneOn: state.microphone == 2,
            cameraOn: state.camera == 1, originHost: URL(string: state.origin ?? state.url)?.host,
            sourceURL: state.url.isEmpty ? nil : state.url,
            isMuted: state.muted, minimizeEnabled: true, showMeetingControls: showMeeting)
    }

    /// The panel's commands for one showing of the tab's video. They stop
    /// applying once that showing is over.
    private func pictureInPictureActions(_ runtime: TabRuntime, generation: UInt64) -> PictureInPictureActions {
        let media = runtime.mediaSession
        return PictureInPictureActions(
            backToTab: { [weak self, weak runtime] in if let runtime { self?.bringToFront(runtime.tabID, fromPictureInPicture: true) } },
            togglePlayback: { [weak media] in guard let media else { return }; media.perform(media.state.playing ? "pause" : "play") },
            close: { [weak self, weak runtime] in
                if let runtime {
                    self?.requestPictureInPictureExit(runtime, phase: .userRequestedClose, pause: false)
                    // Native Close's pause effect is independent
                    // of whether its exit request is accepted.
                    runtime.mediaSession.perform("pause")
                }
            },
            seek: { [weak media] in media?.perform("seek", seconds: $0) },
            next: { [weak media] in media?.perform("next") }, previous: { [weak media] in media?.perform("previous") },
            toggleMicrophone: { [weak media] in media?.perform("microphone") },
            toggleCamera: { [weak media] in media?.perform("camera") }, hangUp: { [weak media] in media?.perform("hangUp") },
            minimize: { [weak self, weak runtime] in if let runtime { self?.requestPictureInPictureExit(runtime, phase: .userRequestedMinimize, pause: false) } },
            setPlayback: { [weak media] in media?.perform($0 ? "play" : "pause") },
            isSourceValid: { [weak self, weak runtime] in
                guard let self, let runtime else { return false }
                return self.runtimes[runtime.tabID] === runtime && runtime.pictureInPictureHosted
                    && runtime.pictureInPictureHostGeneration == generation
            },
            turnOffAutomatic: { [weak self, weak runtime] in
                if let runtime { self?.turnOffAutomaticPictureInPicture(runtime) }
            },
            toggleMute: { [weak self, weak runtime] in
                if let runtime { self?.togglePictureInPictureMute(runtime) }
            })
    }

    /// Brings the panel's controls up to date with the page's media state and,
    /// once per showing, asks the page to play.
    private func syncPictureInPicturePresentation(_ runtime: TabRuntime, state: BrowserMediaState) {
        let media = runtime.mediaSession
        guard state.pip, runtime.pictureInPictureHosted,
              PictureInPictureChrome.shared.sessionID == media.id else { return }
        if state.sessionID != nil, let presentationID = PictureInPictureChrome.shared.presentationID,
           runtime.claimedPictureInPicturePresentationID != presentationID {
            runtime.claimedPictureInPicturePresentationID = presentationID
            // Arc's ObservablePlayer construction explicitly requests
            // play, including when manual PiP starts from a paused page.
            media.perform("play")
        }
        PictureInPictureChrome.shared.update(sessionID: media.id, state: pictureInPicturePlayback(state))
    }

    /// The runtime that owns `browser`, also while its tab is on the way out.
    private func pictureInPictureRuntime(of browser: CrackBrowser) -> TabRuntime? {
        guard let id = byBrowser[ObjectIdentifier(browser)], let runtime = runtimes[id],
              runtime.browser === browser else { return nil }
        return runtime
    }

    // Older page-console PiP notifications are not authoritative. The private
    // engine snapshot also covers browser-initiated PiP and cross-origin frames.
    func browser(_ browser: CrackBrowser, didChangePictureInPicture active: Bool) {
        if let id = tabID(of: browser) { runtimes[id]?.mediaSession.refresh() }
    }
    func browser(_ browser: CrackBrowser, didChangePictureInPicturePlayback playing: Bool) {}

    /// Videos of tabs are shown in Crack's own Picture in Picture panel. Pages
    /// without a tab's runtime keep Chromium's Picture in Picture window.
    func browserHostsPictureInPictureVideo(_ browser: CrackBrowser) -> Bool {
        tabID(of: browser) != nil
    }

    /// The engine started a Picture in Picture session of the tab and waits for
    /// its video view to be visible in a window.
    func browser(_ browser: CrackBrowser, showPictureInPictureVideoView videoView: NSView,
                 videoSize: NSSize) -> Bool {
        guard let id = tabID(of: browser), let runtime = runtimes[id] else { return false }
        let media = runtime.mediaSession
        runtime.pictureInPictureHostGeneration &+= 1
        let generation = runtime.pictureInPictureHostGeneration
        let shown = PictureInPictureChrome.shared.activate(sessionID: media.id, sourceTabID: runtime.tabID,
            videoView: videoView, contentSize: videoSize, state: pictureInPicturePlayback(media.state),
            actions: pictureInPictureActions(runtime, generation: generation),
            presentation: .init(sourceRectInScreen: runtime.pendingPictureInPicturePresentation?.sourceRect),
            screen: browser.containerView.window?.screen,
            viewport: { [weak browser] size in _ = browser?.setPictureInPictureViewportSize(size) })
        runtime.pictureInPictureHosted = shown
        PictureInPictureDiagnostics.log("pip-host-show source=\(media.id) shown=\(shown) video=\(videoSize) generation=\(generation)")
        guard shown else {
            // The engine gives the session up; nothing of an earlier showing of
            // this tab stays on screen.
            PictureInPictureChrome.shared.deactivate(sessionID: media.id)
            return false
        }
        runtime.pendingPictureInPicturePresentation = nil
        // The snapshot is older than this showing; the controls and the play
        // request follow the next one.
        media.refresh { [weak self, weak runtime] state in
            guard let self, let runtime, self.runtimes[runtime.tabID] === runtime,
                  runtime.pictureInPictureHostGeneration == generation else { return }
            self.syncPictureInPicturePresentation(runtime, state: state)
        }
        return true
    }

    /// The engine ended the session, or the page is going away.
    func browserHidePictureInPictureVideo(_ browser: CrackBrowser) {
        guard let runtime = pictureInPictureRuntime(of: browser) else { return }
        PictureInPictureDiagnostics.log("pip-host-hide source=\(runtime.mediaSession.id) hosted=\(runtime.pictureInPictureHosted)")
        runtime.pictureInPictureHosted = false
        PictureInPictureChrome.shared.deactivate(sessionID: runtime.mediaSession.id)
        runtime.mediaSession.refresh()
    }

    func browser(_ browser: CrackBrowser, didChangePictureInPictureVideoSize videoSize: NSSize) {
        guard let runtime = pictureInPictureRuntime(of: browser), runtime.pictureInPictureHosted else { return }
        PictureInPictureChrome.shared.updateContentSize(videoSize, sessionID: runtime.mediaSession.id)
    }

    // MARK: CrackBrowserDelegate

    func browser(_ browser: CrackBrowser, didChangeTitle title: String) {
        guard let id = tabID(of: browser) else { return }
        updatePageTitle(title, browser: browser, tabID: id)
        delegate?.browserManagerDidUpdate(id)
    }

    private func updatePageTitle(_ title: String, browser: CrackBrowser, tabID: UUID) {
        let succeeded: Bool?
        switch browser.navigationResult {
        case .loaded: succeeded = true
        case .failed: succeeded = false
        default: succeeded = nil
        }
        store.updateTab(tabID, title: title, canGoBack: browser.canGoBack,
                        isLoading: browser.isLoading, navigationSucceeded: succeeded)
    }

    func browser(_ browser: CrackBrowser, didChangeURL url: String) {
        guard let id = tabID(of: browser) else { return }
        // Our own error page is a data: URL; keep the real address in the model.
        if url.hasPrefix("data:text/html;base64,") { return }
        runtimes[id]?.lastCommittedURL = URL(string: url)
        // Mark this copy before publishing, so a shared-model refresh cannot
        // replay the navigation back into the page that originated it.
        runtimes[id]?.lastModelURL = url
        store.updateTab(id, url: url)
        delegate?.browserManagerDidUpdate(id)
    }

    func browser(_ browser: CrackBrowser, didChangeVisibleURL url: String?) {
        guard let id = tabID(of: browser), let runtime = runtimes[id] else { return }
        let target = url.flatMap(URL.init(string:))
        runtime.linkAuthenticationLock.update(currentURL: runtime.lastVisibleURL, targetURL: target,
            savedPinnedURL: store.item(id)?.tab.flatMap { URL(string: $0.savedURL) },
            sourceContext: LinkNavigationAdapter.sourceContext(id, store: store))
        LinkNavigationDiagnostics.recordVisibleURL(sourceID: id, sourceKind: "sidebar",
            previous: runtime.lastVisibleURL, visible: target, committed: browser.currentURL,
            authenticationUnlocked: runtime.linkAuthenticationLock.isUnlocked)
        runtime.lastVisibleURL = target
    }

    func browser(_ browser: CrackBrowser, didChangeLoading loading: Bool, canGoBack: Bool, canGoForward: Bool) {
        guard let id = tabID(of: browser) else { return }
        runtimes[id]?.loadingIndicator.setLoading(loading, at: ProcessInfo.processInfo.systemUptime)
        if !loading { runtimes[id]?.progress = 0 }
        if !loading { updatePageTitle(browser.currentTitle, browser: browser, tabID: id) }
        delegate?.browserManagerDidUpdate(id)
        if !loading { delegate?.browserManagerSnapshotNeedsUpdate(id) }
    }

    func browser(_ browser: CrackBrowser, didChangeProgress progress: Double) {
        guard let id = tabID(of: browser) else { return }
        runtimes[id]?.progress = progress
        delegate?.browserManagerDidUpdate(id)
    }

    func browser(_ browser: CrackBrowser, didFinishLoadingURL url: String, title: String, statusCode: Int) {
        guard let id = tabID(of: browser), let runtime = runtimes[id] else { return }
        updatePageTitle(title, browser: browser, tabID: id)
        guard privateSessionID == nil else { return }
        store.recordVisit(url: url, title: title.isEmpty ? (store.item(id)?.tab?.savedTitle ?? "") : title,
                          profileID: runtime.profileID)
    }

    func browser(_ browser: CrackBrowser, didFailLoadingURL url: String, errorCode: Int) {
        guard let id = tabID(of: browser) else { return }
        updatePageTitle(browser.currentTitle, browser: browser, tabID: id)
        delegate?.browserManagerDidUpdate(id)
    }

    func browser(_ browser: CrackBrowser, didLoadFavicon image: NSImage, forURL iconURL: String) {
        guard privateSessionID == nil else { return }
        guard let id = tabID(of: browser), let tab = store.item(id)?.tab else { return }
        let hasSavedFavicon = favicons.image(forKey: tab.pinnedFaviconKey) != nil
        let key = favicons.storePageImage(image, previousKey: tab.faviconKey)
        if let hostKey = FaviconCache.key(for: tab.url) { favicons.store(image, forKey: hostKey) }
        store.updateTabFavicon(id, key: key, canGoBack: browser.canGoBack, hasSavedFavicon: hasSavedFavicon)
    }

    func browser(_ browser: CrackBrowser, didReportThemeColor hex: String) {
        guard let id = tabID(of: browser) else { return }
        runtimes[id]?.themeColor = hex
        delegate?.browserManagerDidUpdate(id)
    }

    func browser(_ browser: CrackBrowser, didReportBackgroundColor hex: String) {
        guard let id = tabID(of: browser), let rt = runtimes[id], rt.backgroundColor != hex else { return }
        rt.backgroundColor = hex
        delegate?.browserManagerDidUpdate(id)
    }

    func browser(_ browser: CrackBrowser, didChangeStatusMessage message: String) {
        guard let id = tabID(of: browser), visibleTabIDs.contains(id) else { return }
        if message.isEmpty {
            guard statusOwnerID == id else { return }
            clearStatus()
        } else {
            statusOwnerID = id
            delegate?.browserManager(statusMessage: message, tabID: id)
        }
    }

    private func clearStatus(immediately: Bool = false) {
        guard let id = statusOwnerID else { return }
        if immediately {
            statusOwnerID = nil
            delegate?.browserManagerStatusInvalidated(id)
        } else {
            // Keep presentation ownership through the debounced/fading exit:
            // switching or unloading during that interval must still reset it.
            delegate?.browserManager(statusMessage: "", tabID: id)
        }
    }

    func browser(_ browser: CrackBrowser, didFindMatches count: Int, activeMatch: Int) {
        guard let id = tabID(of: browser) else { return }
        delegate?.browserManager(findMatches: count, activeMatch: activeMatch, tabID: id)
    }

    func browser(_ browser: CrackBrowser, didChangeFullscreen fullscreen: Bool) {
        guard let id = tabID(of: browser) else { return }
        delegate?.browserManager(fullscreen: fullscreen, tabID: id)
    }

    func browser(_ browser: CrackBrowser, didChangePointerLock locked: Bool) {
        guard let id = tabID(of: browser) else { return }
        delegate?.browserManager(pointerLocked: locked, tabID: id)
    }

    func browser(_ browser: CrackBrowser, didChangeCameraAccess camera: Bool, microphoneAccess microphone: Bool) {
        guard let id = tabID(of: browser), let runtime = runtimes[id], runtime.browser === browser else { return }
        let capture = MediaCaptureState(camera: camera, microphone: microphone)
        guard runtime.mediaCapture != capture else { return }
        runtime.mediaCapture = capture
        delegate?.browserManagerDidUpdate(id)
    }

    func browser(_ browser: CrackBrowser, requestsNewTabWithURL url: String, inBackground background: Bool) {
        // CEF may finish a legacy callback after this SID's runtime has been
        // replaced. Never borrow the replacement browser's source context.
        guard let sourceID = tabID(of: browser), let source = runtimes[sourceID],
              source.browser === browser else { return }
        if url.hasPrefix("crack://") { delegate?.browserManagerOpenInternalURL(url); return }
        let sourceSpace = store.spaceID(ofItem: sourceID)
        // The actual opener is independent of the selected tab. The store's
        // default inserts after its contiguous referrer descendants.
        let tab = store.createTab(url: url, in: sourceSpace, select: false,
                                  referrerID: sourceID)
        if background { store.markUnread(tab.id, true) }
        ensureRuntime(for: tab.id, engineProfileID: source.engineProfileID)
        if !background { store.selectTab(tab.id) }
    }

    /// A standard window's tab offers Arc's Split View and Little entries in
    /// its link menu. Whether Arc also offers them in Little windows and in
    /// Peek is not established, so those owners offer none.
    func linkMenuCommands(for browser: CrackBrowser) -> CrackLinkMenuCommands {
        tabID(of: browser) == nil ? [] : [.splitView, .littleWindow]
    }

    func browser(_ browser: CrackBrowser, handleLinkNavigation navigation: CrackLinkNavigation) -> Bool {
        recordLinkAdmission(browser, navigation: navigation)
        if IncognitoLinkOpening.handle(navigation) { return true }
        if navigation.url.hasPrefix("crack://") {
            delegate?.browserManagerOpenInternalURL(navigation.url)
            return true
        }
        // Arc invokes product policy for renderer OpenURLFromTab and
        // AddNewContents, separately from direct app loads/history. A server
        // redirect continues the admitted engine request; script navigation is
        // not is_redirect and remains eligible even without a user gesture.
        if !navigation.newContent && (!navigation.mainFrame || navigation.ownerInitiated || navigation.redirect) { return false }
        return openLinkNavigation(browser, navigation: navigation, popup: false).handled
    }

    func browser(_ browser: CrackBrowser, popupHostForLinkNavigation navigation: CrackLinkNavigation) -> CrackBrowser? {
        recordLinkAdmission(browser, navigation: navigation)
        if IncognitoLinkOpening.handle(navigation) { return nil }
        return openLinkNavigation(browser, navigation: navigation, popup: true).host
    }

    private func recordLinkAdmission(_ browser: CrackBrowser, navigation: CrackLinkNavigation) {
        let id = tabID(of: browser)
        let runtime = id.flatMap { runtimes[$0] }
        LinkNavigationDiagnostics.recordAdmission(navigation, sourceKind: "sidebar", sourceID: id,
            logicalProfileID: runtime?.profileID, engineProfileID: runtime?.engineProfileID)
    }

    private func openLinkNavigation(_ browser: CrackBrowser, navigation: CrackLinkNavigation,
                                    popup: Bool) -> (handled: Bool, host: CrackBrowser?) {
        guard let sourceID = tabID(of: browser), let runtime = runtimes[sourceID],
              runtime.browser === browser, store.item(sourceID)?.isTab == true,
              let scheme = URL(string: navigation.url)?.scheme?.lowercased(),
              ["http", "https", "file"].contains(scheme),
              let input = LinkNavigationAdapter.input(navigation,
                sourceContext: LinkNavigationAdapter.sourceContext(sourceID, store: store),
                currentURL: browser.visibleURL, savedURL: store.item(sourceID)?.tab?.savedURL,
                sourceInSplit: store.splitContaining(sourceID) != nil,
                authenticationUnlocked: runtime.linkAuthenticationLock.isUnlocked,
                hasActivePeek: delegate?.browserManagerHasActivePeek() == true, settings: store.settings) else {
            return (false, nil)
        }
        let plan = LinkInternalRoutingPolicy.resolve(input, settings: store.settings,
            currentSpaceID: store.focusedSpaceID, orderedSpaces: store.orderedSpaces,
            applicationSpaceIDs: store.linkRoutingApplicationSpaceIDs)
        let outcome = plan.outcome
        LinkNavigationDiagnostics.record(navigation, sourceID: sourceID, input: input, outcome: outcome)
        if plan.hasExplicitOwnerRoute {
            return (true, delegate?.browserManagerOpenRoutedLink(url: navigation.url, parentID: sourceID,
                sourceProfileID: runtime.engineProfileID, plan: plan, popup: popup))
        }
        switch outcome {
        case .peek:
            // A source invalidated/hidden during asynchronous renderer dispatch
            // cannot borrow another visible tab's modal presentation.
            return (true, self.browser(browser, peekHostForURL: navigation.url, isPopup: popup))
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
            return (true, delegate?.browserManagerOpenLinkWindow(url: navigation.url, parentID: sourceID, popup: false))
        case .open(.splitView):
            if popup {
                return (true, delegate?.browserManagerModifiedLinkHost(url: navigation.url, parentID: sourceID,
                    disposition: .splitView, modifierFlags: 0))
            }
            _ = delegate?.browserManagerHandleModifiedLink(url: navigation.url, parentID: sourceID,
                disposition: .splitView, modifierFlags: 0)
            return (true, nil)
        case .open(.littleWindow):
            // The policy has already chosen Little, from Option-Command or from
            // the link menu's entry, so the owner opens it without asking the
            // modifier keys again.
            if popup {
                return (true, delegate?.browserManagerModifiedLinkHost(url: navigation.url, parentID: sourceID,
                    disposition: .littleWindow, modifierFlags: 0))
            }
            _ = delegate?.browserManagerHandleModifiedLink(url: navigation.url, parentID: sourceID,
                disposition: .littleWindow, modifierFlags: 0)
            return (true, nil)
        case .open(.ignore): return (true, nil)
        default: return (false, nil)
        }
    }

    func browser(_ browser: CrackBrowser, peekHostForURL url: String, isPopup popup: Bool) -> CrackBrowser? {
        guard let id = tabID(of: browser), visibleTabIDs.contains(id),
              let scheme = URL(string: url)?.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) else { return nil }
        return delegate?.browserManagerPeek(url: url, parentID: id, popup: popup, sourceRect: nil)
    }

    func browser(_ browser: CrackBrowser, handleModifiedLinkURL url: String,
                 disposition: CrackModifiedLinkDisposition, modifierFlags: UInt) -> Bool {
        // A native response can arrive after its pane/Space has been removed.
        // Accept cancellation instead of falling back to an unrelated new tab.
        guard let ownerID = tabID(of: browser), visibleTabIDs.contains(ownerID),
              store.visiblePaneTabIDs(in: store.focusedSpaceID).contains(ownerID) else { return true }
        guard let id = modifiedLinkSource(browser, url: url) else { return false }
        return delegate?.browserManagerHandleModifiedLink(url: url, parentID: id,
            disposition: disposition, modifierFlags: modifierFlags) ?? false
    }

    func browser(_ browser: CrackBrowser, popupHostForModifiedLinkURL url: String,
                 disposition: CrackModifiedLinkDisposition, modifierFlags: UInt) -> CrackBrowser? {
        guard let id = modifiedLinkSource(browser, url: url) else { return nil }
        return delegate?.browserManagerModifiedLinkHost(url: url, parentID: id,
            disposition: disposition, modifierFlags: modifierFlags)
    }

    private func modifiedLinkSource(_ browser: CrackBrowser, url: String) -> UUID? {
        guard let id = tabID(of: browser), visibleTabIDs.contains(id),
              store.visiblePaneTabIDs(in: store.focusedSpaceID).contains(id),
              let scheme = URL(string: url)?.scheme?.lowercased(),
              ["http", "https", "file"].contains(scheme) else { return nil }
        return id
    }

    func browser(_ browser: CrackBrowser, popupHostForURL url: String, inBackground background: Bool) -> CrackBrowser? {
        guard let sourceID = tabID(of: browser), let source = runtimes[sourceID],
              source.browser === browser else { return nil }
        if url.hasPrefix("crack://") { delegate?.browserManagerOpenInternalURL(url); return nil }
        let sourceSpace = store.spaceID(ofItem: sourceID)
        let tab = store.createTab(url: url, in: sourceSpace, select: false, referrerID: sourceID)
        if background { store.markUnread(tab.id, true) }
        let host = makePopupHost(for: tab.id, engineProfileID: source.engineProfileID)
        if !background { store.selectTab(tab.id); show(tab.id, focus: true) }
        return host
    }

    func devToolsHostView(for browser: CrackBrowser) -> NSView? {
        guard let id = tabID(of: browser) else { return nil }
        return delegate?.browserManagerDevToolsHost(for: id)
    }

    private(set) var devToolsViews: [UUID: NSView] = [:]
    var visibleTabHasDevTools: Bool { visibleTabID.flatMap { devToolsViews[$0] } != nil }

    func browser(_ browser: CrackBrowser, didCreateDevToolsView view: NSView) {
        guard let id = tabID(of: browser) else { return }
        devToolsViews[id] = view
        delegate?.browserManagerDevToolsChanged()
    }

    func browserDidCloseDevTools(_ browser: CrackBrowser) {
        guard let id = tabID(of: browser) else { return }
        devToolsViews[id] = nil
        devToolsPlaceholders[id] = nil
        devToolsDockedState[id] = nil
        delegate?.browserManagerDevToolsChanged()
    }

    /// Chrome's docked frontend reported where the page goes: `bounds` are points with a
    /// top-left origin inside a DevTools window whose content measured `frontendSize`.
    struct DevToolsPlaceholder: Equatable {
        var bounds: NSRect
        var frontendSize: NSSize
    }
    private(set) var devToolsPlaceholders: [UUID: DevToolsPlaceholder] = [:]
    /// False once the user undocked Chrome's frontend into its own window.
    private(set) var devToolsDockedState: [UUID: Bool] = [:]

    func browser(_ browser: CrackBrowser, devToolsPageBounds bounds: NSRect) {
        guard let id = tabID(of: browser) else { return }
        // Undocked frontends still report bounds (device mode); only setIsDocked changes the dock state.
        guard devToolsDockedState[id] != false else { return }
        // Pane hosting: the frontend fills the view itself, not a window of its own.
        let frontend = devToolsViews[id]?.bounds.size
        let size = frontend ?? NSSize(width: bounds.maxX, height: bounds.maxY)
        devToolsPlaceholders[id] = DevToolsPlaceholder(bounds: bounds, frontendSize: size)
        delegate?.browserManagerDevToolsPageBoundsChanged()
    }

    func browser(_ browser: CrackBrowser, devToolsDocked docked: Bool) {
        guard let id = tabID(of: browser) else { return }
        if !docked { devToolsPlaceholders[id] = nil }
        guard devToolsDockedState[id] != docked else { return }
        devToolsDockedState[id] = docked
        delegate?.browserManagerDevToolsChanged()
    }

    /// CEF's window for the visible tab's DevTools, if any. Pane hosting keeps a docked
    /// frontend as a view (no window); only an undocked frontend has a window.
    var visibleDevToolsWindow: NSWindow? {
        guard let id = visibleTabID, devToolsViews[id] != nil else { return nil }
        return runtimes[id]?.browser.devToolsDetachedWindow
    }

    private func syncDevToolsVisibility() {
        delegate?.browserManagerDevToolsChanged()
    }

    func browser(_ browser: CrackBrowser, handleKeyEvent event: NSEvent) -> Bool {
        delegate?.browserManagerHandleKey(event) ?? false
    }

    func applicationUndoManager(for browser: CrackBrowser) -> UndoManager? {
        guard tabID(of: browser) != nil else { return nil }
        return store.undoManager
    }

    func browser(_ browser: CrackBrowser, handleUnhandledKeyEvent event: NSEvent) -> Bool {
        delegate?.browserManagerHandleUnhandledKey(event) ?? false
    }

    func browser(_ browser: CrackBrowser, didAcknowledgeKeyEvent event: NSEvent, type: Int,
                 consumed: Bool, fromDebugger: Bool, focusedEditableField editable: Bool) {
        guard let id = tabID(of: browser) else { return }
        // Escape goes through the page's Escape heuristics first; a modified
        // Escape can still reach the shortcut branch below.
        if event.keyCode == 53, consumed, !fromDebugger, let runtime = runtimes[id],
           let kind = PeekEscapeHeuristics.EventType(rawValue: type),
           let action = runtime.escapeHeuristics.consume(kind, isTextFieldActive: editable, now: Date(),
                                                         keyRepeatDelay: NSEvent.keyRepeatDelay) {
            delegate?.browserManager(consumedEscape: WindowExitRouting.ConsumedEscape(action), tabID: id)
        }
        delegate?.browserManagerDidAcknowledgeKey(event, type: type, consumed: consumed, fromDebugger: fromDebugger,
                                                  contentAnchor: browser.containerView)
    }

    func browser(_ browser: CrackBrowser, didUpdateDownload download: CrackDownloadInfo) {
        guard let id = tabID(of: browser), let runtime = runtimes[id] else { return }
        delegate?.browserManager(download: download, profileID: runtime.profileID)
    }

    func browser(_ browser: CrackBrowser, requestsNativeDialog request: CrackNativeDialogRequest) {
        guard tabID(of: browser) != nil else { NativeBrowserDialogRouter.dismissUnpresented(request); return }
        NativeBrowserDialogRouter.shared.present(request, for: browser, in: container.window)
    }

    func browser(_ browser: CrackBrowser, didCancelNativeDialog request: CrackNativeDialogRequest) {
        NativeBrowserDialogRouter.shared.cancel(request, for: browser)
    }

    func browser(_ browser: CrackBrowser, requestsHTTPAuthentication request: CrackHTTPAuthenticationRequest) {
        guard tabID(of: browser) != nil else { request.cancel(); return }
        NativeHTTPAuthenticationDialogs.shared.present(request, for: browser, in: container.window)
    }

    func browserWillResetHTTPAuthentication(_ browser: CrackBrowser) {
        NativeHTTPAuthenticationDialogs.shared.reset(for: browser)
    }

    func browser(_ browser: CrackBrowser, requestsJavaScriptDialog kind: CrackJavaScriptDialogKind,
                 origin: String, message: String, defaultText: String,
                 completion: @escaping (Bool, String?) -> Void) {
        guard tabID(of: browser) != nil else { completion(false, nil); return }
        NativeJavaScriptDialogs.shared.present(kind: kind, title: origin, message: message,
            defaultText: defaultText, for: browser, in: container.window, completion: completion)
    }

    func browserWillResetJavaScriptDialogs(_ browser: CrackBrowser) {
        NativeJavaScriptDialogs.shared.reset(for: browser)
    }

    func browser(_ browser: CrackBrowser, requestsExternalProtocolLaunch request: CrackExternalProtocolRequest) {
        guard tabID(of: browser) != nil else { _ = request.respond(.cancel); return }
        ExternalProtocolPrompts.shared.present(request, in: container.window)
    }

    func browser(_ browser: CrackBrowser, didWithdrawExternalProtocolLaunch request: CrackExternalProtocolRequest) {
        ExternalProtocolPrompts.shared.withdraw(request)
    }

    func browser(_ browser: CrackBrowser, requestsSitePermission request: CrackSitePermissionRequest) {
        guard let id = tabID(of: browser), delegate != nil else { request.respond(.dismiss); return }
        SitePermissionPresenter.shared.enqueue(request, for: browser) { [weak self, weak browser] in
            guard let self, let browser, self.runtimes[id]?.browser === browser,
                  self.visibleTabID == id else { return nil }
            return self.delegate?.browserManagerPermissionAnchor(for: id)
        }
    }

    func browser(_ browser: CrackBrowser, didCloseSitePermission request: CrackSitePermissionRequest) {
        SitePermissionPresenter.shared.engineClosed(request, for: browser)
    }

    func browserDidReceiveFocus(_ browser: CrackBrowser) {
        guard let id = tabID(of: browser) else { return }
        delegate?.browserManagerFocusedBrowser(id)
    }

    func browserShouldHandleBeforeUnloadConfirmation(_ browser: CrackBrowser) -> Bool {
        closeRequests.ticket(for: ObjectIdentifier(browser)) != nil
    }

    func browser(_ browser: CrackBrowser, requestsBeforeUnloadConfirmation isReload: Bool,
                 completion: @escaping (Bool) -> Void) {
        let identity = ObjectIdentifier(browser)
        let ticket = closeRequests.ticket(for: identity)
        guard let id = tabID(of: browser) else {
            completion(false)
            if let ticket { closeRequests.take(ticket)?(false) }
            return
        }
        var answered = false
        let answer: (Bool) -> Void = { [weak self, weak browser] leave in
            guard !answered else { return }
            answered = true
            guard let self, let browser, self.runtimes[id]?.browser === browser,
                  ticket == nil || self.closeRequests.ticket(for: identity) == ticket else {
                completion(false)
                if let self, let ticket { self.closeRequests.take(ticket)?(false) }
                return
            }
            completion(leave)
            if !leave, let ticket { self.closeRequests.take(ticket)?(false) }
        }
        if let delegate {
            delegate.browserManagerConfirmBeforeUnload(tabID: id, isReload: isReload, completion: answer)
        } else {
            answer(false)
        }
    }

    func browserDidClose(_ browser: CrackBrowser) {
        let identity = ObjectIdentifier(browser)
        guard let id = byBrowser.removeValue(forKey: identity) else { return }
        retiringBrowsers[identity] = nil
        browser.containerView.removeFromSuperview()
        // A profile switch may already have installed a replacement for this ID.
        guard runtimes[id]?.browser === browser else {
            if let ticket = closeRequests.ticket(for: identity) { closeRequests.take(ticket)?(false) }
            return
        }
        if let runtime = runtimes[id] { removeMediaControls(for: runtime.mediaSession.id) }
        runtimes[id]?.mediaSession.stop()
        if let media = runtimes[id]?.mediaSession { PictureInPictureChrome.shared.deactivate(sessionID: media.id) }
        runtimes[id] = nil
        if visibleTabID == id { visibleTabID = nil }
        visibleTabIDs.removeAll { $0 == id }
        let closeCompletion = closeRequests.ticket(for: identity).flatMap { closeRequests.take($0) }
        if let closeCompletion {
            deferredRuntimeIDs.insert(id)
            closeCompletion(true)
        }
        delegate?.browserManagerDidUnloadTab(id)
        delegate?.browserManagerDidUpdate(id)
        if closeCompletion == nil, browser.closedByPage { delegate?.browserManagerPageClosedTab(id) }
    }
}
