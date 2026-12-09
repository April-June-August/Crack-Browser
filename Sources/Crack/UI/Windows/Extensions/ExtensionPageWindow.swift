import AppKit
import CrackCEF

/// Crack fallback (no Arc counterpart) when an action cannot run for a page (an engine
/// without the extension-popup layer, or an action Chrome does not list): a Crack browser
/// on the popup URL in a titled window like BrowserExtensionWindow, sized the way Chrome
/// sizes popups (the page's own size, 25×25 to 800×600, following it as it changes) and
/// closed when it loses focus. It is not a real popup (no activeTab grant).
@MainActor
final class ExtensionPageWindow: NSWindow, NSWindowDelegate, @preconcurrency CrackBrowserDelegate {
    private static var current: ExtensionPageWindow?
    nonisolated static let minSize = NSSize(width: 25, height: 25)
    nonisolated static let maxSize = NSSize(width: 800, height: 600)
    static let titleBarHeight: CGFloat = 28

    private unowned let app: AppDelegate
    private let ownerStore: SidebarStore
    private let profileID: UUID
    private let privateSessionID: String?
    private var browser: CrackBrowser?
    private var topLeft: NSPoint
    private var pageSize: NSSize?
    private var measureTimer: Timer?
    private var closing = false
    private let linkStatus = LinkHoverStatusPresenter()

    /// The page's natural size: its max-content width, then its height at that width.
    private static let measureScript = """
        (() => { const d = document.documentElement, b = document.body; if (!b) return null;
          const old = d.style.width; d.style.width = 'max-content';
          const w = Math.ceil(d.getBoundingClientRect().width); d.style.width = old;
          const h = Math.ceil(Math.max(b.getBoundingClientRect().bottom + parseFloat(getComputedStyle(b).marginBottom || '0'),
                                       b.scrollHeight));
          return [w, h]; })()
        """

    static func open(url: String, anchor: NSPoint, app: AppDelegate, owner: MainWindowController? = nil) {
        current?.close()
        let w = ExtensionPageWindow(url: url, anchor: anchor, app: app, owner: owner ?? app.ensureMainWindow(show: false))
        current = w
    }

    private init(url: String, anchor: NSPoint, app: AppDelegate, owner: MainWindowController) {
        self.app = app
        ownerStore = owner.store
        profileID = owner.store.focusedProfileID
        privateSessionID = owner.browsers.privateSessionID?.uuidString
        let start = NSSize(width: 360, height: 240)
        topLeft = NSPoint(x: anchor.x - start.width, y: anchor.y)
        super.init(contentRect: NSRect(origin: .zero, size: start), styleMask: [.titled, .closable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        titlebarSeparatorStyle = .none
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        standardWindowButton(.miniaturizeButton)?.isEnabled = false
        standardWindowButton(.zoomButton)?.isEnabled = false
        delegate = self
        alphaValue = 0   // shown once the page has a size
        setFrame(frame(for: start), display: false)

        let b = CrackBrowser(frame: pageRect, url: url,
                           profileCachePath: AppPaths.chromiumCache(for: profileID).path,
                           privateSessionID: privateSessionID, delegate: self)
        b.downloadDirectory = ownerStore.profile(profileID)?.downloadDirectory
        browser = b
        let v = b.containerView
        v.frame = pageRect
        v.autoresizingMask = [.width, .height]
        contentView?.addSubview(v)
        if let host = b.hostWindow { attach(host) }
        makeKeyAndOrderFront(nil)
        // Pane hosting: the popup page is a view of this window; it takes the
        // first responder as soon as its view is attached.
        if CrackCEFRuntime.paneHosting() { b.setFocused(true) }
        // Show it even if the page never reports a size.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.alphaValue = 1 }
        measureTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.measure() }
        }
    }

    /// The area under the title bar, in window coordinates.
    private var pageRect: NSRect {
        NSRect(x: 0, y: 0, width: frame.width, height: max(0, frame.height - Self.titleBarHeight))
    }

    private func frame(for page: NSSize) -> NSRect {
        let h = page.height + Self.titleBarHeight
        var tl = topLeft
        if let screen = (screen ?? NSScreen.main)?.visibleFrame {
            tl.x = min(max(tl.x, screen.minX + 4), screen.maxX - page.width - 4)
            tl.y = min(max(tl.y, screen.minY + h + 4), screen.maxY)
        }
        return NSRect(x: tl.x, y: tl.y - h, width: page.width, height: h)
    }

    private func measure() {
        guard let b = browser, !closing else { return }
        let params = String(decoding: (try? JSONSerialization.data(withJSONObject: ["expression": Self.measureScript, "returnByValue": true])) ?? Data(), as: UTF8.self)
        b.sendOneShotDevToolsMethod("Runtime.evaluate", params: params) { [weak self] result, _ in
            guard let result, let o = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any],
                  let value = (o["result"] as? [String: Any])?["value"] as? [Double], value.count == 2 else { return }
            let size = NSSize(width: min(max(value[0], Self.minSize.width), Self.maxSize.width),
                              height: min(max(value[1], Self.minSize.height), Self.maxSize.height))
            DispatchQueue.main.async { self?.apply(size) }
        }
    }

    private func apply(_ size: NSSize) {
        guard !closing else { return }
        if let old = pageSize, abs(old.width - size.width) < 1, abs(old.height - size.height) < 1 { return }
        pageSize = size
        setFrame(frame(for: size), display: true)
        positionHost()
        alphaValue = 1
    }

    private func attach(_ host: NSWindow) {
        guard host.parent !== self else { return }
        // As MainWindowController does for tabs: borderless (a titled window keeps a title
        // bar strip above the page), the bottom corners following the frame's.
        host.styleMask.remove([.titled, .resizable])
        host.styleMask.insert(.fullSizeContentView)
        ChromiumWindowCorners.setSquare(true, for: host)
        ChromiumChildHover.setDocked(true, for: host)
        host.titlebarAppearsTransparent = true
        host.titleVisibility = .hidden
        host.isMovable = false
        host.hasShadow = false
        host.isOpaque = false
        host.backgroundColor = .clear
        if let cv = host.contentView {
            cv.isHidden = false
            cv.wantsLayer = true
            cv.layer?.cornerRadius = 12
            cv.layer?.cornerCurve = .continuous
            cv.layer?.maskedCorners = cv.isFlipped ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner] : [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            cv.layer?.masksToBounds = true
        }
        addChildWindow(host, ordered: .above)
        positionHost()
        host.orderFront(nil)
        host.makeKey()
        browser?.setFocused(true)
    }

    private func positionHost() {
        guard let host = browser?.hostWindow, host.parent === self else { return }
        let onScreen = convertToScreen(pageRect)
        if host.frame != onScreen { host.setFrame(onScreen, display: true) }
        // Chrome leaves its content view where the title bar used to end (22 pt down).
        let full = NSRect(origin: .zero, size: onScreen.size)
        if let cv = host.contentView, cv.frame != full { cv.frame = full }
    }

    // MARK: Window

    func windowDidMove(_ notification: Notification) {
        topLeft = NSPoint(x: frame.minX, y: frame.maxY)
    }

    /// Like a popup: clicking anywhere else closes it (the page's own window is a child,
    /// so focus moving into it is not "elsewhere").
    func windowDidResignKey(_ notification: Notification) { closeIfFocusLeft() }

    private func closeIfFocusLeft() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closing else { return }
            let key = NSApp.keyWindow
            if key === self || (key != nil && key === self.browser?.hostWindow) { return }
            self.close()
        }
    }

    override func close() {
        guard !closing else { return }
        closing = true
        linkStatus.hideImmediately()
        measureTimer?.invalidate()
        if let host = browser?.hostWindow { removeChildWindow(host); host.orderOut(nil) }
        browser?.close()
        browser = nil
        super.close()
        if Self.current === self { Self.current = nil }
    }

    // MARK: CrackBrowserDelegate

    func browser(_ browser: CrackBrowser, didChangeTitle title: String) {}
    func browser(_ browser: CrackBrowser, didChangeURL url: String) {}
    func browser(_ browser: CrackBrowser, didChangeLoading loading: Bool, canGoBack: Bool, canGoForward: Bool) {}
    func browser(_ browser: CrackBrowser, didChangeProgress progress: Double) {}
    func browser(_ browser: CrackBrowser, didFinishLoadingURL url: String, title: String, statusCode: Int) { measure() }
    func browser(_ browser: CrackBrowser, didLoadFavicon image: NSImage, forURL iconURL: String) {}
    func browser(_ browser: CrackBrowser, didChangeStatusMessage message: String) {
        guard self.browser === browser, ownerStore.settings.showStatusBar else { linkStatus.hideImmediately(); return }
        linkStatus.update(status: message, sourceView: browser.containerView,
                          parentWindow: browser.hostWindow ?? self, treatment: .regular,
                          policy: ownerStore.settings.linkHoverPolicy, overlayColor: nil)
    }
    func browser(_ browser: CrackBrowser, didReportThemeColor hex: String) {}
    func browser(_ browser: CrackBrowser, didChangeFullscreen fullscreen: Bool) {}
    private func destination(background: Bool) -> (MainWindowController, UUID)? {
        let target = app.resolveMainWindow(ownerStore: ownerStore, privateSessionID: privateSessionID, show: !background)
        let sid = target.store.focusedProfileID == profileID ? target.store.focusedSpaceID
            : target.store.orderedSpaces.first(where: { $0.profileID == profileID })?.id
        guard let sid else { return nil }
        return (target, sid)
    }
    func browser(_ browser: CrackBrowser, requestsNewTabWithURL url: String, inBackground background: Bool) {
        guard let (target, sid) = destination(background: background) else { return }
        target.store.createTab(url: url, in: sid, select: !background)
    }
    /// The popup retains its opener and profile for authentication flows.
    func browser(_ browser: CrackBrowser, popupHostForURL url: String, inBackground background: Bool) -> CrackBrowser? {
        guard let (target, sid) = destination(background: background) else { return nil }
        let tab = target.store.createTab(url: url, in: sid, select: !background)
        guard target.browsers.privateSessionID?.uuidString == privateSessionID else {
            // Its original private window closed. The replacement session gets
            // a fresh navigation, never this popup's authenticated context.
            return nil
        }
        return target.browsers.makePopupHost(for: tab.id)
    }
    func devToolsHostView(for browser: CrackBrowser) -> NSView? { nil }
    func browser(_ browser: CrackBrowser, didCreateDevToolsView view: NSView) {}
    func browserDidCloseDevTools(_ browser: CrackBrowser) {}
    func browser(_ browser: CrackBrowser, devToolsPageBounds bounds: NSRect) {}
    func browser(_ browser: CrackBrowser, devToolsDocked docked: Bool) {}
    func browser(_ browser: CrackBrowser, handleKeyEvent event: NSEvent) -> Bool {
        if let action = app.bindings.action(for: event), action.priority == .overrideWebView,
           ["closeTab", "closeWindow"].contains(action.id) { close(); return true }
        return app.handleReservedKey(event)
    }
    func browser(_ browser: CrackBrowser, handleUnhandledKeyEvent event: NSEvent) -> Bool {
        if let action = app.bindings.action(for: event), ["closeTab", "closeWindow"].contains(action.id) { close(); return true }
        return app.handleUnhandledKey(event)
    }
    func browser(_ browser: CrackBrowser, didUpdateDownload download: CrackDownloadInfo) {
        if let privateSessionID {
            if let owner = app.mainWindows.last(where: { $0.privateSessionID?.uuidString == privateSessionID }) {
                owner.browserManager(download: download, profileID: profileID)
            } else {
                _ = app.downloads.update(download, profileID: profileID, isIncognito: true)
            }
        } else if let target = app.mainWindows.first(where: { !$0.isIncognito && $0.store === ownerStore })
            ?? app.mainWindows.first(where: { !$0.isIncognito }) {
            target.browserManager(download: download, profileID: profileID)
        } else {
            _ = app.downloads.update(download, profileID: profileID)
        }
    }
    func browser(_ browser: CrackBrowser, requestsPermissionForOrigin origin: String, kinds: UInt, completion: @escaping (Bool) -> Void) { completion(false) }
    func browserDidReceiveFocus(_ browser: CrackBrowser) {}
    func browser(_ browser: CrackBrowser, requestsExternalProtocolLaunch request: CrackExternalProtocolRequest) {
        ExternalProtocolPrompts.shared.present(request, in: self)
    }
    func browser(_ browser: CrackBrowser, didWithdrawExternalProtocolLaunch request: CrackExternalProtocolRequest) {
        ExternalProtocolPrompts.shared.withdraw(request)
    }
    func browserDidClose(_ browser: CrackBrowser) {
        // window.close() from the popup page.
        browser.containerView.removeFromSuperview()
        if !closing { close() }
    }
}
