import AppKit
import CrackCEF
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, CrackApplicationNativeKeyRouting, CrackApplicationNativeWindowRouting {
    let rootStore = SidebarStore()
    let downloads = DownloadCenter(persistent: true)
    var store: SidebarStore { main?.store ?? rootStore }
    let bindings = KeyBindingRegistry()
    let favicons = FaviconCache()
    private lazy var initialEngine = SuggestionEngine(store: rootStore, bindings: bindings)
    var engine: SuggestionEngine { main?.suggestionEngine ?? initialEngine }

    private(set) var main: MainWindowController!
    /// Every browser window in creation order.
    private(set) var mainWindows: [MainWindowController] = []
    /// Arc reads IncognitoModeAvailability once while its browser application
    /// starts. Only 1 disables incognito windows; Arc has no branch for 2.
    let incognitoDisabled = UserDefaults.standard.integer(forKey: "IncognitoModeAvailability") == 1
    /// The incognito session new incognito windows of each profile join. Arc
    /// keys its off-the-record browser context by profile; the context ends
    /// when its last user closes, so the next window starts a fresh session.
    private var incognitoSessions: [UUID: UUID] = [:]
    /// The last standard (non-incognito) window that became key.
    private weak var lastKeyStandardWindow: MainWindowController?
    private(set) var isQuitting = false
    private let sessionFile = JSONStore<[UUID]>("browser-windows.json")
    private var bootstrapped = false
    private var pendingURLs: [String] = []
    private var autoArchiveTimer: Timer?
    private var settingsWindow: NSWindow?
    private var aboutController: AboutWindowController?
    private var aboutWindow: NSWindow? { aboutController?.window }
    private var settingsController: SettingsWindowController?
    private var toastCoordinators: [ObjectIdentifier: CrackToastCoordinator] = [:]
    private weak var settingsStoreOwner: SidebarStore?
    private var isRelaunching = false
    /// Starts Crack again once this process is gone; stopped when a page refuses the quit.
    private var relaunchWatcher: Process?
    /// Every page that prompts before it is left has agreed to the quit under way.
    private var pagesAgreedToQuit = false
    /// Arc's pending quit sheet.
    private var quitDialog: BrowserDialogToken?
    /// The "Downloads in progress" sheet answered from applicationShouldTerminate:.
    private var downloadsDialog: BrowserDialogToken?
    /// Set by that sheet's Close for the termination request it starts again.
    private var downloadsCloseConfirmed = false
    private var applicationAppearanceController: ApplicationAppearanceController?
    private var contextMenuAppearance: ContextMenuAppearance?
    private lazy var extensionsMenu = ExtensionsMenu(app: self)
    /// Arc's Little Arc windows: small, sidebar-less, disposable (see LittleCrackWindowController).
    private(set) var littleWindows: [LittleCrackWindowController] = []

    override init() {
        super.init()
        // main.swift has created NSApplication; no Chromium or browser window
        // exists yet. Install the persisted application appearance first.
        applicationAppearanceController = ApplicationAppearanceController(readName: { [weak self] in
            self?.rootStore.settings.applicationAppearance
        }, didApply: { [weak self] in
            self?.mainWindows.forEach { $0.refreshForApplicationAppearanceChange() }
        })
    }

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) { bootstrapIfNeeded() }

    func bootstrapIfNeeded() {
        guard !bootstrapped else { return }
        bootstrapped = true
        if ProcessInfo.processInfo.environment["CRACK_DATA_DIR"] == nil,
           Bundle.main.object(forInfoDictionaryKey: "CRACKIsolatedDataSubdirectory") == nil {
            let upgrades = ArcImporter.sidebarColorUpgrades(for: rootStore.orderedSpaces)
            for var space in rootStore.orderedSpaces {
                if let colors = upgrades[space.id] { space.theme.sidebarColors = colors; rootStore.updateSpace(space) }
            }
            for upgrade in ArcImporter.sidebarIconUpgrades(for: rootStore.orderedSpaces) {
                if var space = rootStore.spaces[upgrade.spaceID] {
                    space.setIcon(upgrade.icon); rootStore.updateSpace(space)
                }
            }
        }
        NSApp.setActivationPolicy(.regular)
        AppIconStore.shared.applyAtLaunch()
        installURLEventHandler()
        downloads.askUser = { [weak self] question, answer in
            guard let self else { answer(nil); return }
            self.presentFolderQuestion(question, answer: answer)
        }
        buildMenus()
        contextMenuAppearance = ContextMenuAppearance { [weak self] window in
            let theme = self?.mainController(for: window)?.store.focusedSpace.theme
            return theme?.libraryWindowAppearance(in: NSApp.effectiveAppearance) ?? NSApp.effectiveAppearance
        }
        NotificationCenter.default.addObserver(forName: .crackKeyBindingsChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateMenuKeyEquivalents() }
        }
        let restoredIDs = sessionFile.load(or: { [] })
        if restoredIDs.isEmpty {
            _ = createMainWindow(show: false)
        } else {
            for id in restoredIDs { _ = createMainWindow(id: id, show: false, restoring: true) }
            saveWindowSession()
        }
        rootStore.unregisterWindow()
        // First launch: the default browser step and the import are the onboarding and
        // the browser window appears once they are done (Dia does the same).
        if needsOnboarding {
            main.showImport(firstRun: true)
        } else {
            // Arc plays its launch highlight on restored windows and on the
            // window it creates at launch, but not on later new windows.
            for w in mainWindows {
                w.playsLaunchShimmer = true
                w.showWindow(nil)
            }
        }
        installKeyFallbackMonitor()
        installCommandFileWatcher()
        #if CRACK_SIDEBAR_LAB
        if ProcessInfo.processInfo.environment["CRACK_TAB_SWITCHER_LAB"] == "1"
            || Bundle.main.object(forInfoDictionaryKey: "CRACKTabSwitcherLab") as? Bool == true {
            Task { @MainActor in await TabSwitcherLab.run(main: main) }
        }
        if ProcessInfo.processInfo.environment["CRACK_LINK_INTERACTION_LAB"] == "1"
            || Bundle.main.object(forInfoDictionaryKey: "CRACKLinkInteractionLab") as? Bool == true {
            Task { @MainActor in await LinkInteractionLab.run(main: main) }
        }
        if ProcessInfo.processInfo.environment["CRACK_LINK_LIFECYCLE_LAB_OUTPUT"] != nil {
            Task { @MainActor in await LinkNavigationLifecycleLab.run(main: main) }
        }
        if ProcessInfo.processInfo.environment["CRACK_LITTLE_LINK_LAB_OUTPUT"] != nil {
            Task { @MainActor in await LittleLinkNavigationLifecycleLab.run(main: main) }
        }
        if ProcessInfo.processInfo.environment["CRACK_LINK_PHYSICAL_LAB_OUTPUT"] != nil {
            Task { @MainActor in await LinkPhysicalNavigationLab.run(main: main) }
        }
        if ProcessInfo.processInfo.environment["CRACK_TOAST_LAB"] == "1"
            || Bundle.main.object(forInfoDictionaryKey: "CRACKToastLab") as? Bool == true {
            Task { @MainActor in await CrackToastLab.run(main: main) }
        }
        if ProcessInfo.processInfo.environment["CRACK_SPLIT_RESIZE_LAB"] == "1"
            || Bundle.main.object(forInfoDictionaryKey: "CRACKSplitResizeLab") as? Bool == true {
            Task { @MainActor in await SplitResizeLab.run(main: main) }
        }
        if ProcessInfo.processInfo.environment["CRACK_CONTENT_LAB"] == "1" {
            Task { @MainActor in await ContentPresentationLab.run(main: main) }
        }
        if ProcessInfo.processInfo.environment["CRACK_KEYBOARD_LAB"] == "1" {
            Task { @MainActor in await KeyboardShortcutLab.run(main: main) }
        }
        #endif
        store.runAutoArchive()
        autoArchiveTimer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.store.runAutoArchive() }
        }
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.installURLEventHandler() }
        // Extension welcome pages and chrome.tabs.create land in Crack, not in a Chrome window.
        CrackCEFRuntime.setProfileStrayPageHandler { [weak self] url, cachePath, privateSessionID in
            Task { @MainActor in
                guard let self else { return }
                let target: MainWindowController
                if let privateSessionID {
                    guard let candidate = self.mainWindows.last(where: { $0.privateSessionID?.uuidString == privateSessionID }) else { return }
                    target = candidate
                } else {
                    guard !cachePath.isEmpty else { return }
                    target = self.mainWindows.first(where: { !$0.isIncognito && $0 === self.main })
                        ?? self.mainWindows.first(where: { !$0.isIncognito }) ?? self.createMainWindow()
                }
                guard let profile = target.store.orderedProfiles.first(where: { AppPaths.chromiumCache(for: $0.id).path == cachePath }),
                      let space = target.store.orderedSpaces.first(where: { $0.profileID == profile.id }) else { return }
                target.store.createTab(url: url, in: space.id, select: true)
                target.showWindow(nil)
            }
        }
        CrackCEFRuntime.setRelaunchHandler { [weak self] urls in
            Task { @MainActor in
                guard let self else { return }
                // Each URL decides what to raise: a Little Crack keeps the main
                // window where it is (Arc), crack://action/… keeps the key window.
                if urls.isEmpty { _ = self.ensureMainWindow(); NSApp.activate(ignoringOtherApps: true) }
                for u in urls { self.openExternalURL(u, activates: true) }
            }
        }
        let urls = pendingURLs
        pendingURLs = []
        for u in urls { openExternalURL(u) }
    }

    /// A fresh install runs Dia's onboarding (cover, default browser, privacy,
    /// import, pinned tabs, personalization, outro).
    private var needsOnboarding: Bool {
        !store.settings.hasSeenImportPrompt && store.allTabs().count <= 2
    }

    /// End of the import flow. Onboarding counts as done only here, so quitting halfway
    /// shows it again on the next launch.
    func importFinished(_ outcome: ImportOutcome, firstRun: Bool, owner: MainWindowController? = nil) {
        let target = owner.map { resolveMainWindow(ownerStore: $0.store, privateSessionID: $0.privateSessionID?.uuidString) }
            ?? ensureMainWindow(show: false)
        if firstRun { target.store.settings.hasSeenImportPrompt = true }
        if let id = outcome.focusSpaceID { target.store.focusSpace(id) }
        // Imported passwords and cookies go into Chromium's databases before
        // it starts (CredentialImport). Native extension installs need no restart.
        if outcome.needsRelaunch { relaunch(); return }
        target.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Saves, quits and starts again once this process is gone (the CEF profile is
    /// single-instance). A CRACK_DATA_DIR instance is re-executed directly so it keeps
    /// its environment; an installed one goes through LaunchServices.
    func relaunch() {
        store.saveAll()
        let custom = ProcessInfo.processInfo.environment["CRACK_DATA_DIR"] != nil
        let target = custom ? (Bundle.main.executablePath ?? "") : Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; sleep 0.3; " + (custom ? "exec \"$2\"" : "exec /usr/bin/open \"$2\""),
                       "crack-relaunch", String(ProcessInfo.processInfo.processIdentifier), target]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { _ = ensureMainWindow(); return }
        isRelaunching = true
        relaunchWatcher = p
        NSApp.terminate(nil)
    }

    private func installURLEventHandler() {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleGetURLEvent(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidBecomeActive(_ notification: Notification) { installURLEventHandler() }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue else { return }
        if bootstrapped { openExternalURL(s) } else { pendingURLs.append(s) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for u in urls {
            if bootstrapped { openExternalURL(u.absoluteString) } else { pendingURLs.append(u.absoluteString) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if main?.raiseImport() == true { return true }
        _ = ensureMainWindow()
        return true
    }

    /// With a download in progress and a browser window, the "Downloads in progress"
    /// sheet decides: Close continues the termination, Keep browsing cancels it. Every
    /// other quit goes straight on; the "Warn before quitting" sheet belongs to the Quit
    /// command (userQuitApp), not to this path.
    /// Then the pages that prompt before they are left are asked, one at a time; one
    /// refusal cancels the quit and nothing has been closed or saved for it.
    /// Crack adaptations: Arc answers .terminateLater and replies later, but CrackCEF's
    /// NSApplication terminate: (CrackCEF.mm) quits on anything except Cancel, so Crack
    /// cancels and, after Close or the pages' agreement, starts the termination again.
    /// An engine relaunch skips the downloads sheet (Arc's relaunch-with-downloads
    /// branch belongs to its auto updater).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Closing the browsers reaches terminate: again; the approved quit goes on.
        if isQuitting { return .terminateNow }
        if downloadsDialog != nil { return .terminateCancel }
        // A quit that is waiting for its pages is not started again.
        if CrackCEFRuntime.isAskingPagesBeforeTermination() { return .terminateCancel }
        let pagesAgreed = pagesAgreedToQuit
        pagesAgreedToQuit = false
        if !pagesAgreed {
            let confirmed = downloadsCloseConfirmed
            downloadsCloseConfirmed = false
            if !isRelaunching, !confirmed, downloads.hasDownloadsInProgress, let window = quitDialogWindow() {
                presentDownloadsDialog(on: window)
                return .terminateCancel
            }
            if askPagesBeforeQuitting() { return .terminateCancel }
        }
        prepareForTermination()
        return .terminateNow
    }

    /// True while pages are being asked; their agreement starts the termination again.
    private func askPagesBeforeQuitting() -> Bool {
        CrackCEFRuntime.askPagesBeforeTermination { [weak self] proceed in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard proceed else {
                    // Nothing was closed. A relaunch that was refused is off as well.
                    self.relaunchWatcher?.terminate()
                    self.relaunchWatcher = nil
                    self.isRelaunching = false
                    return
                }
                self.pagesAgreedToQuit = true
                NSApp.terminate(nil)
                // Something else stopped the quit: the pages stay and are asked again.
                if !self.isQuitting {
                    self.pagesAgreedToQuit = false
                    CrackCEFRuntime.cancelTerminationConfirmation()
                }
            }
        }
    }

    private func prepareForTermination() {
        // Little Crack windows are not in the sidebar; keep their pages in the Library.
        for w in littleWindows { w.archivePage() }
        isQuitting = true
        saveWindowSession()
        for w in mainWindows { w.store.saveAll() }
        store.saveAll()
        downloads.flush()
    }

    /// Close <app> sends true, Keep browsing false; the result continues or cancels
    /// the termination.
    private func presentDownloadsDialog(on window: NSWindow) {
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Crack"
        downloadsDialog = BrowserDialogPresenter.shared.present(.downloadsInProgress(appName: appName), for: window) {
            [weak self] response in
            guard let self else { return }
            self.downloadsDialog = nil
            guard response == .primary else { return }
            self.downloadsCloseConfirmed = true
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    /// The Quit menu command: with "Warn before quitting" on, a browser window and
    /// no quit sheet yet, ask first. Otherwise (on the next main-queue turn) end a
    /// pending quit sheet, so a second ⌘Q quits, and terminate.
    func userQuitApp() {
        // The quit is already under way and waiting for a page's answer.
        if CrackCEFRuntime.isAskingPagesBeforeTermination() { return }
        if store.settings.warnBeforeQuitting, quitDialog == nil, !isRelaunching, let window = quitDialogWindow() {
            presentQuitDialog(on: window)
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.quitDialog?.dismiss()
            NSApp.terminate(nil)
        }
    }

    func applicationWillShutdown() {
        saveWindowSession(); for w in mainWindows { w.store.saveAll() }; store.saveAll()
    }

    /// The quit sheet on a browser window. Quit terminates. "Quit, and don’t ask
    /// again" is the auxiliary button: it turns the warning off and terminates.
    /// Cancel only clears the pending sheet.
    private func presentQuitDialog(on window: NSWindow) {
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Crack"
        quitDialog = BrowserDialogPresenter.shared.present(.quit(appName: appName, appIcon: NSApp.applicationIconImage),
                                                           for: window) { [weak self] response in
            guard let self else { return }
            self.quitDialog = nil
            guard response == .primary || response == .auxiliary else { return }
            if response == .auxiliary { self.store.settings.warnBeforeQuitting = false }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    /// The key window, else the main window, else the frontmost ordered window,
    /// each only when it is a browser window. Crack counts its main and Little
    /// windows.
    private func quitDialogWindow() -> NSWindow? {
        let browserWindows = Set((mainWindows.compactMap(\.window) + littleWindows.compactMap(\.window)).map(ObjectIdentifier.init))
        func browser(_ window: NSWindow?) -> NSWindow? {
            window.flatMap { browserWindows.contains(ObjectIdentifier($0)) ? $0 : nil }
        }
        return browser(NSApp.keyWindow) ?? browser(NSApp.mainWindow)
            ?? NSApp.orderedWindows.first { browserWindows.contains(ObjectIdentifier($0)) }
    }

    /// Explains a folder permission on the Settings window when a switch there
    /// asked, otherwise on a browser window. Without a window nothing is asked.
    private func presentFolderQuestion(_ question: DownloadFolderQuestion, answer: @escaping @MainActor (Bool?) -> Void) {
        guard let window = question.fromSettings ? settingsWindow : quitDialogWindow() else { answer(nil); return }
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Crack"
        let configuration = BrowserDialogConfiguration.folderAccess(question, appName: appName,
                                                                    appIcon: NSApp.applicationIconImage)
        BrowserDialogPresenter.shared.presentWithOutcome(configuration, for: window) { response, dismissed in
            answer(dismissed ? nil : response == .primary)
        }
    }

    /// `activates` is for URLs forwarded by another Crack process, which the
    /// system does not activate this process for.
    func openExternalURL(_ url: String, activates: Bool = false) {
        if let u = URL(string: url), u.scheme == "crack" {
            handleInternalURL(u)
            return
        }
        openExternalRoutedURL(url, activates: activates)
    }

    // MARK: Little Crack windows

    /// The little crack that owns the key window (the window itself, or its
    /// Chrome-style page window, which is a child).
    var keyLittleWindow: LittleCrackWindowController? {
        if let key = NSApp.keyWindow {
            return littleWindows.first { $0.window === key || $0.window === key.parent }
        }
        // No key window while the app is inactive (e.g. during a crack:// handoff from a
        // second launch): the frontmost window stands in for it.
        guard let front = NSApp.orderedWindows.first(where: { $0.isVisible && (!($0 is NSPanel) || $0 is LittleWindow) }) else { return nil }
        return littleWindows.first { $0.window === front || $0.window === front.parent }
    }

    /// Creates a little crack without showing it (`url` nil = popup host).
    func makeLittleWindow(url: String?, ownerStore: SidebarStore? = nil, profileID: UUID? = nil, privateSessionID: String? = nil,
                          engineProfileID: UUID? = nil) -> LittleCrackWindowController {
        let context = ownerStore ?? store
        let session = ownerStore == nil && main?.isIncognito == true ? main?.privateSessionID?.uuidString : privateSessionID
        let w = LittleCrackWindowController(app: self, url: url, store: context,
            profileID: profileID ?? context.focusedProfileID, privateSessionID: session, engineProfileID: engineProfileID)
        littleWindows.append(w)
        return w
    }

    @discardableResult
    func openLittleWindow(url: String, activate: Bool = true, ownerStore: SidebarStore? = nil, profileID: UUID? = nil, privateSessionID: String? = nil,
                          engineProfileID: UUID? = nil) -> LittleCrackWindowController {
        let w = makeLittleWindow(url: url, ownerStore: ownerStore, profileID: profileID, privateSessionID: privateSessionID,
                                 engineProfileID: engineProfileID)
        if activate { w.show() } else { w.window?.orderFront(nil) }
        return w
    }

    func removeLittleWindow(_ w: LittleCrackWindowController) {
        removeToastCoordinator(for: w.window)
        littleWindows.removeAll { $0 === w }
        if let session = w.privateSessionID.flatMap(UUID.init(uuidString:)) { releaseIncognitoSessionIfUnused(session) }
    }

    func closeLittleWindows() {
        for w in littleWindows { w.closeWindow() }
    }

    /// Arc's Dock menu: New Window, New Incognito Window (left out while
    /// incognito is disabled), Show Little Arc Windows and Close Little Arc
    /// Windows, each with a tooltip. The Little window items are disabled
    /// while none is open.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ toolTip: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.toolTip = toolTip
            menu.addItem(item)
        }
        add("New Window", "Creates a new window", #selector(createNewWindowFromDock))
        if !incognitoDisabled {
            add("New Incognito Window", "Creates a new incognito window", #selector(createNewIncognitoWindowFromDock))
        }
        add("Show Little Crack Windows", "Makes all Little Crack windows visible", #selector(showAllLittleWindows))
        add("Close Little Crack Windows", "Closes all open Little Crack windows", #selector(closeAllLittleWindows))
        return menu
    }

    @objc private func createNewWindowFromDock() {
        createMainWindow()
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func createNewIncognitoWindowFromDock() {
        guard createIncognitoWindow() != nil else { return }
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showAllLittleWindows() {
        for w in littleWindows {
            w.window?.deminiaturize(nil)
            w.window?.orderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func closeAllLittleWindows() { closeLittleWindows() }

    /// crack://commandbar?query=…&mode=edit, crack://action/<id>, crack://open?url=…,
    /// crack://dismiss.
    func handleInternalURL(_ u: URL) {
        let comps = URLComponents(url: u, resolvingAgainstBaseURL: false)
        func q(_ name: String) -> String? { comps?.queryItems?.first { $0.name == name }?.value }
        // Test-only opaque occlusion fixture. Handle before activation so that
        // clearing it cannot itself turn a background source into a key page.
        if u.host == "media-visibility-lab" {
            if let command = q("command") {
                MediaWindowOcclusionLab.shared.handle(command, window: main?.window)
            }
            return
        }
        if u.host == "debug", let label = q("commandState") {
            recordCommandAvailability(label: label)
            return
        }
        // Route Little Crack actions before creating or raising a main window.
        if u.host == "action" { perform(String(u.path.dropFirst())); return }
        if u.host == "open", q("little") == "1", let url = q("url") { openLittleWindow(url: url); return }
        if u.host == "dismiss" {
            main?.dismissTransientUI(); settingsWindow?.close(); return
        }
        let main = ensureMainWindow()
        NSApp.activate(ignoringOtherApps: true)
        switch u.host {
        case "commandbar":
            main.openCommandBar(q("mode") == "edit" ? .editURL : .newTab)
            if let text = q("query") { main.commandBar.setQuery(text) }
        case "action":
            perform(String(u.path.dropFirst()))
        case "navigate":
            // Load a URL in the focused tab / split pane (scripting).
            if let url = q("url") { main.loadInSelectedTab(url) }
        case "open":
            if let url = q("url"), q("little") == "1" {
                openLittleWindow(url: url)
            } else if let url = q("url") {
                let tab = store.createTab(url: url, select: q("background") != "1")
                if q("background") == "1" { store.markUnread(tab.id, true); main.browsers.ensureRuntime(for: tab.id) }
            }
        case "key":
            // Scripted key press through the normal event path (testing).
            guard let chars = q("chars"), let window = main.window else { break }
            var flags: NSEvent.ModifierFlags = []
            if q("cmd") == "1" { flags.insert(.command) }
            if q("shift") == "1" { flags.insert(.shift) }
            if q("opt") == "1" { flags.insert(.option) }
            if q("ctrl") == "1" { flags.insert(.control) }
            let codes: [String: UInt16] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
                                           "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
                                           "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
                                           "k": 40, ";": 41, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "\t": 48, "\r": 36, "\u{1b}": 53]
            let code = codes[chars] ?? 0
            window.makeKeyAndOrderFront(nil)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let ev = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                             isARepeat: false, keyCode: code) {
                    NSApp.sendEvent(ev)
                }
            }
        case "import":
            // Headless import (scripting): crack://import?source=arc&archive=1&settings=1
            let plan = try? (q("source") == "dia" ? DiaImporter.plan() : ArcImporter.plan())
            if let plan {
                let r = store.apply(plan, includeArchive: q("archive") != "0", includeSettings: q("settings") != "0")
                favicons.reset()
                NSLog("Crack: imported %d spaces, %d tabs, %d folders, %d archived", r.spaces, r.tabs, r.folders, r.archived)
            }
        case "debug":
            var dict: [String: String] = [:]
            for item in comps?.queryItems ?? [] { if let v = item.value { dict[item.name] = v } }
            if let js = dict["devtoolsjs"] { main.debugRunInDevTools(js) }
            if dict["cornerState"] == "1" { main.debugContentCornerState(); return }
            if let id = dict["extensionAction"] { main.runExtensionAction(id); return }
            if let f = dict["floatingSidebar"] { if f == "1" { main.floatingSidebar?.show() } else { main.floatingSidebar?.hide(animated: true) }; return }
            if let method = dict["bcdp"] {
                CrackCEFRuntime.sendBrowserDevToolsMethod(method, params: dict["params"] ?? "{}") { result, error in
                    NSLog("Crack bcdp %@ → %@", method, result ?? "error: \(error ?? "?")")
                }
                return
            }
            if let method = dict["cdp"] {
                main.currentBrowser?.sendDevToolsMethod(method, params: dict["params"] ?? "{}") { result, error in
                    NSLog("Crack cdp %@ → %@", method, result ?? "error: \(error ?? "?")")
                }
                return
            }
            if dict["windows"] != nil {
                for w in NSApp.windows {
                    let line = "Crack windows: \(w.windowController.map { String(describing: type(of: $0)) } ?? "-") '\(w.title)' frame=\(NSStringFromRect(w.frame)) parent=\(w.parent.map { NSStringFromRect($0.frame) } ?? "-") visible=\(w.isVisible) key=\(w.isKeyWindow) mask=\(w.styleMask.rawValue) class=\(NSStringFromClass(type(of: w))) children=\(w.childWindows?.count ?? 0) contentView=\(w.contentView.map { NSStringFromClass(type(of: $0)) } ?? "-")"
                    NSLog("%@", line)
                }
                let summary = "Crack windows: little=\(littleWindows.count) tabs=\(store.allTabs().count) runtimes=\(main.browsers.runtimes.count) hosts=\(main.browsers.runtimes.values.map { $0.browser.hostWindow.map { NSStringFromRect($0.frame) } ?? "nil" })"
                NSLog("%@", summary)
                return
            }
            CrackTuning.shared.apply(dict)
            main.refresh()
            if let w = main.window {
                let v = main.shell.vibrancy
                NSLog("Crack debug: opaque=%d bg=%@ key=%d main=%d vibHidden=%d state=%ld material=%ld blend=%ld appearance=%@ shellLayerOpaque=%d contentViewIsShell=%d",
                      w.isOpaque ? 1 : 0, String(describing: w.backgroundColor), w.isKeyWindow ? 1 : 0, w.isMainWindow ? 1 : 0,
                      v.isHidden ? 1 : 0, v.state.rawValue, v.material.rawValue, v.blendingMode.rawValue, String(describing: v.effectiveAppearance.name.rawValue),
                      (main.shell.layer?.isOpaque ?? false) ? 1 : 0, (w.contentView === main.shell) ? 1 : 0)
            }
        case "dismiss":
            main.dismissTransientUI()
            settingsWindow?.close()
        default:
            break
        }
    }

    // MARK: Actions

    /// The change is undoable in the browser window it was made from.
    private func setApplicationAppearance(_ name: String?) {
        if let owner = commandMainWindow {
            owner.store.setApplicationAppearance(name)
        } else {
            rootStore.setApplicationAppearance(name, registersUndo: false)
        }
    }

    @objc func menuAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        #if CRACK_SIDEBAR_LAB
        KeyboardShortcutLab.record("menuAction", actionID: id)
        #endif
        perform(id)
    }

    /// The app-owned helper window that is key, if any. Browser actions do
    /// not reach a background browser window from either of them.
    private var keyAuxiliaryWindow: KeyboardShortcutRouting.AuxiliaryWindow? {
        guard let key = NSApp.keyWindow else { return nil }
        if key.windowController is SettingsWindowController { return .settings }
        if key.windowController is AboutWindowController { return .about }
        return nil
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(showAllLittleWindows) || item.action == #selector(closeAllLittleWindows) {
            return !littleWindows.isEmpty
        }
        guard let id = item.representedObject as? String else { return true }
        return validateCommand(id, item: item)
    }

    func isCommandEnabled(_ id: String, in owner: MainWindowController? = nil) -> Bool {
        validateCommand(id, owner: owner)
    }

    var commandMainWindow: MainWindowController? {
        guard keyLittleWindow == nil else { return nil }
        return mainController(for: NSApp.keyWindow) ?? main
    }

    /// Opt-in isolated regression observation; no timer or production logging.
    private func recordCommandAvailability(label: String) {
        guard let path = ProcessInfo.processInfo.environment["CRACK_COMMAND_STATE_LOG"],
              ProcessInfo.processInfo.environment["CRACK_COMMAND_FILE"] != nil else { return }
        let target = commandMainWindow
        let content = keyLittleWindow?.contentCommandState ?? target?.contentCommandState() ?? .init()
        var rows: [String: Any] = [:]
        for action in bindings.actions {
            let menu = item(action.id)
            rows[action.id] = ["enabled": validateMenuItem(menu), "hidden": menu.isHidden, "title": menu.title]
        }
        let snapshot: [String: Any] = ["label": label, "actions": rows,
            "selectedTab": target?.store.selectedTabID?.uuidString ?? "",
            "little": keyLittleWindow != nil, "hasWebContent": content.hasWebContent,
            "hasLiveBrowser": content.hasLiveBrowser, "loading": content.isLoading,
            "zoomFactor": content.zoomFactor, "canBack": content.canGoBack, "canForward": content.canGoForward,
            "sidebarReloadEnabled": target?.sidebarUI.contentCommands.canReload ?? false,
            "url": content.url ?? ""]
        guard var data = try? JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys]) else { return }
        data.append(10)
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        guard let file = FileHandle(forWritingAtPath: path) else { return }
        defer { try? file.close() }
        try? file.seekToEnd(); try? file.write(contentsOf: data)
    }

    /// Resolve the target before reading any page or selection state. A Little
    /// window never borrows the background main window's capabilities.
    private func validateCommand(_ id: String, item: NSMenuItem? = nil,
                                 owner: MainWindowController? = nil) -> Bool {
        let auxiliary = keyAuxiliaryWindow
        guard KeyboardShortcutRouting.allowsMenuAction(id, whileKey: auxiliary) else { return false }
        switch id {
        case "quitApp", "hideApp", "hideOthers", "settings", "newWindow", "newLittleWindow", "profiles",
             "airTrafficControl": return true
        case "newIncognitoWindow": return !incognitoDisabled
        case "setDefaultBrowser":
            SystemIntegration.shared.refresh()
            item?.state = SystemIntegration.shared.isDefaultBrowser ? .on : .off
            return !SystemIntegration.shared.isDefaultBrowser
        case "closeLittleWindows": return !littleWindows.isEmpty
        case "closeTab" where auxiliary != nil: return true
        case "automaticMode", "lightMode", "darkMode":
            // Checked against the application's own appearance, like Arc.
            let command = ApplicationAppearanceCommand(rawValue: id)
            item?.state = command?.isSelected(applicationAppearanceName: NSApp.appearance?.name.rawValue) == true ? .on : .off
            return true
        default: break
        }
        if NSApp.keyWindow?.isSheet == true || NSApp.modalWindow != nil { return false }
        // Arc's Exit is the browser window's own route (its cancelOperation:).
        // An extension window resolves to its owner here, so its unhandled
        // Escape must not reach the owner's Exit.
        if id == "exit", let key = NSApp.keyWindow, key is BrowserExtensionWindow || CrackCEFRuntime.isExtensionWindow(key) {
            return false
        }
        let little = owner == nil ? keyLittleWindow : nil
        let mainOwner = owner ?? mainController(for: NSApp.keyWindow)
        let main = mainOwner ?? self.main
        let targetWindow = little?.window ?? mainOwner?.window ?? NSApp.keyWindow
        if id == "minimizeWindow" { return targetWindow?.styleMask.contains(.miniaturizable) == true && targetWindow?.isMiniaturized == false }
        if id == "fullscreen" {
            item?.title = targetWindow?.styleMask.contains(.fullScreen) == true ? "Exit Full Screen" : "Enter Full Screen"
            return targetWindow?.styleMask.contains(.resizable) == true
        }
        if id == "closeTab", let key = NSApp.keyWindow, little == nil, mainController(for: key) == nil { return true }
        if let little {
            let content = little.contentCommandState
            // These routes currently consume without an implementation in Little.
            // Arc's page guards alone are insufficient under the no-op rule.
            switch id {
            case "newTab", "editURL", "closeTab", "closeWindow": return little.window?.isVisible == true
            case "copyURL", "copyURLMarkdown": return little.hasPage && content.canCopyURL
            case "promoteLittleWindow":
                item?.title = "Open Little Crack in Space"
                item?.isHidden = !little.hasPage
                return little.hasPage && content.canOperatePage
            case "reload", "hardReload", "clearCookies", "clearCache", "stop", "zoomIn", "zoomOut", "resetZoom",
                 "goBack", "goBack_Alternate", "goForward", "goForward_Alternate", "viewSource", "devTools", "jsConsole", "inspectElement", "print":
                if id == "clearCookies" || id == "clearCache" { item?.isHidden = !content.hasWebContent }
                return content.allows(id) == true && (!id.hasSuffix("_Alternate") || !nativeTextOwnsArrowKeys)
            default: return false
            }
        }
        // Creating a browser is an effective action for these commands.
        if id == "newTab" || id == "editURL" { return true }
        guard let main, mainWindows.contains(where: { $0 === main }), main.window != nil else { return false }
        let store = main.store
        let ui = main.sidebarUI
        let content = main.contentCommandState()
        let current = store.selectedTabID
        let splitIDs = store.visiblePaneTabIDs(in: store.focusedSpaceID)
        let inSplit = main.peek == nil && current.map { splitIDs.contains($0) } == true && splitIDs.count > 1
        if main.isLibraryVisible && (id == "goBack" || id == "goBack_Alternate") {
            return !id.hasSuffix("_Alternate") || !nativeTextOwnsArrowKeys
        }
        if id == "clearCookies" || id == "clearCache" { item?.isHidden = !content.hasWebContent }
        if let enabled = content.allows(id) {
            if id == "pictureInPicture" { item?.title = main.currentBrowser?.isInPictureInPicture == true ? "Exit Picture in Picture" : "Picture in Picture" }
            return enabled && (!id.hasSuffix("_Alternate") || !nativeTextOwnsArrowKeys)
        }
        switch id {
        case "reopenClosedTab": return store.canRestoreLastClosedItem
        case "resetTab", "replacePinnedTab":
            return main.peek == nil && current.map { main.canResetPinnedTab($0) } == true
        case "favoriteTab", "removeFromTopApps":
            return store.favoriteCommand(id == "favoriteTab" ? .favorite : .unfavorite,
                selectedIDs: ui.multiSelection, fallbackItemID: current) != nil
        case "pinTab":
            guard let command = store.pinTabCommand(selectedIDs: ui.multiSelection, fallbackItemID: current) else { return false }
            item?.title = command.menuTitle
            return true
        case "toggleSidebar":
            item?.title = store.prefs.sidebarVisible ? "Hide Sidebar" : "Show Sidebar"
            return true
        // Enabled only when Exit closes a Peek or leaves fullscreen.
        case "exit": return main.canPerformExit
        case "focusSidebar": return !store.settings.showToolbar || current != nil || main.isLibraryVisible
        case "collapseAllFolders":
            return store.canCollapseAllFolders
        case "toggleToolbar":
            item?.title = store.settings.showToolbar ? "Hide Toolbar" : "Show Toolbar"
            return splitIDs.count <= 1
        case "toggleDeveloperMode":
            item?.isHidden = !content.hasWebContent
            let on = content.url.map { store.settings.isDeveloperMode(url: $0) } ?? false
            item?.title = on ? "Turn off Developer Mode for this Site" : "Turn on Developer Mode for this Site"
            return content.canOperatePage && content.url.flatMap(AppSettings.developerModeHost(for:)) != nil
        case "selectReloadMode", "selectForceReloadMode":
            return content.canReload && content.url.map { store.settings.isDeveloperMode(url: $0) } == true
        case "promoteLittleWindow":
            let canPromote = main.peek?.session.phase == .presented || main.peek?.session.phase == .presenting
            item?.title = "Open Peek as Tab"
            item?.isHidden = !canPromote
            return canPromote && content.canOperatePage
        case "closeSplitPane", "separateFromSplit", "flipSplitOrientation", "nextSplitPane", "previousSplitPane": return inSplit
        case "addSplitView": return content.canOperatePage && splitIDs.count < 4
        case "copyURL", "copyURLMarkdown":
            let pages = commandURLs(in: main)
            item?.title = id == "copyURL" ? (pages.count > 1 ? "Copy URLs" : "Copy URL")
                : (pages.count > 1 ? "Copy URLs as Markdown" : "Copy URL as Markdown")
            return !pages.isEmpty
        case "renameTab": return renameCommandTarget(in: main) != nil
        case "duplicateTab": return !duplicateCommandTargets(in: main).isEmpty
        case "muteTab":
            item?.title = store.selectedTab?.tab?.muted == true ? "Unmute Tab" : "Mute Tab"
            return main.peek == nil && store.selectedTab?.tab != nil
        case "newFolder":
            // Titled from the multi-selection: fewer than two picks read "New Folder…".
            item?.title = ui.multiSelection.count < 2 ? "New Folder…" : "New Folder from Selection…"
            return !main.isIncognito && ui.spaceCreationSession == nil
        case "newSpace", "editSpace": return !main.isIncognito && ui.spaceCreationSession == nil
        case "deleteSpace": return !main.isIncognito && ui.spaceCreationSession == nil && store.spaceOrder.count > 1
        case "archiveSpace":
            return !main.isIncognito && ui.spaceCreationSession == nil && store.canArchiveSpace(store.focusedSpaceID)
        case "nextSpace", "previousSpace": return !main.isIncognito && store.spaceOrder.count > 1 && ui.spaceCreationSession == nil
        case "manageSpaces": return !main.isIncognito && store.spaceOrder.count > 1
        case "viewHistory", "viewArchive", "viewArchivedSpaces", "openLibrary", "viewDownloads", "importData", "manageExtensions", "addExtension": return !main.isIncognito
        case "newBoost", "editBoost", "viewBoosts", "newBoostInSiteControlCenter", "editBoostInSiteControlCenter":
            return main.isBoostCommandEnabled(id)
        case "runExtension": return !main.isIncognito && content.canOperatePage
        case "closeTab", "closeWindow": return main.window?.isVisible == true
        case "nextTab", "previousTab": return store.visibleTabs(in: store.focusedSpaceID).count > 1
        case "recentTab", "recentTabBackward": return !store.tabSwitcherCandidates().isEmpty
        default:
            if id.hasPrefix("item"), let n = Int(id.dropFirst(4)), n > 0 {
                let tabs = store.visibleTabs(in: store.focusedSpaceID)
                return n <= tabs.count && tabs[n - 1].id != current
            }
            if id.hasPrefix("space"), let n = Int(id.dropFirst(5)), n > 0 {
                return !main.isIncognito && ui.spaceCreationSession == nil
                    && n <= store.spaceOrder.count && store.spaceOrder[n - 1] != store.focusedSpaceID
            }
            return false
        }
    }

    private var nativeTextOwnsArrowKeys: Bool {
        NSApp.keyWindow?.firstResponder is NSTextView
    }

    private func commandSelection(in main: MainWindowController) -> [UUID] {
        let store = main.store
        if main.sidebarUI.multiSelection.isEmpty {
            return store.selectedTabID.map { [store.splitContaining($0)?.id ?? $0] } ?? []
        }
        let selected = main.sidebarUI.multiSelection
        var result: [UUID] = []
        func visit(_ id: UUID) {
            guard let item = store.item(id) else { return }
            if selected.contains(id) { result.append(id); return }
            for child in item.children { visit(child) }
        }
        visit(store.focusedProfile.favoritesContainerID)
        visit(store.focusedSpace.pinnedContainerID)
        visit(store.focusedSpace.todayContainerID)
        return result
    }

    private func renameCommandTarget(in main: MainWindowController) -> UUID? {
        let selected = commandSelection(in: main)
        guard selected.count == 1, let id = selected.first, let item = main.store.item(id),
              item.isTab || item.isFolder || item.isSplit else { return nil }
        return id
    }

    private func duplicateCommandTargets(in main: MainWindowController) -> [UUID] {
        let selected = commandSelection(in: main)
        guard !selected.isEmpty, selected.allSatisfy({ id in
            guard let item = main.store.item(id), item.parentID != nil else { return false }
            return item.isTab || (item.isSplit && !main.store.isFavorite(id) && item.children.count > 1)
        }) else { return [] }
        return selected
    }

    private func commandURLs(in main: MainWindowController) -> [(title: String, url: String)] {
        if main.sidebarUI.multiSelection.isEmpty, let peek = main.peek,
           let url = peek.contentCommandState.url, !url.isEmpty {
            return [(peek.browser?.currentTitle ?? url, url)]
        }
        var result: [(String, String)] = []
        func visit(_ id: UUID) {
            guard let item = main.store.item(id) else { return }
            if let tab = item.tab, !item.isEmptyTab, !tab.url.isEmpty {
                result.append((item.displayTitle, main.browsers.runtime(for: id)?.browser.visibleURL ?? tab.url))
            } else { for child in item.children { visit(child) } }
        }
        commandSelection(in: main).forEach(visit)
        return result
    }

    /// Testing aid: with CRACK_COMMAND_FILE set, every line appended to that file
    /// is handled like a crack:// URL (a second instance run with CRACK_DATA_DIR
    /// cannot receive crack:// URLs, which LaunchServices routes to the installed app).
    private var commandFileOffset: UInt64 = 0
    private var commandFileTimer: Timer?
    private func installCommandFileWatcher() {
        guard let path = ProcessInfo.processInfo.environment["CRACK_COMMAND_FILE"], !path.isEmpty else { return }
        FileManager.default.createFile(atPath: path, contents: nil)
        commandFileOffset = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? UInt64) ?? 0
        commandFileTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let h = FileHandle(forReadingAtPath: path) else { return }
                defer { try? h.close() }
                let size = (try? h.seekToEnd()) ?? 0
                guard size > self.commandFileOffset else { return }
                try? h.seek(toOffset: self.commandFileOffset)
                let data = h.readDataToEndOfFile()
                self.commandFileOffset = size
                for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                    if let u = URL(string: line.trimmingCharacters(in: .whitespaces)) { self.handleInternalURL(u) }
                }
            }
        }
    }

    /// CrackApplication calls inside CefScopedSendingEvent, before AppKit menu
    /// equivalents. Only the actual, source-bound PiP proxy can consume here.
    func crackApplication(_ application: NSApplication, handleNativeKeyEvent event: NSEvent) -> Bool {
        if event.type == .keyDown, event.keyCode == 48 {
            let eventWindow = event.window.map { "\(type(of: $0))#\($0.windowNumber)" } ?? "nil"
            let keyWindow = application.keyWindow.map { "\(type(of: $0))#\($0.windowNumber)" } ?? "nil"
            PictureInPictureDiagnostics.log("pip-native-key-preflight code=48 flags=\(event.modifierFlags.rawValue) eventWindow=\(eventWindow) keyWindow=\(keyWindow) timestamp=\(event.timestamp)")
        }
        guard event.type == .keyDown, let proxy = event.window as? PictureInPictureProxyKeyWindow else { return false }
        return proxy.preflightKeyEvent(event)
    }

    /// Arc's browser document remains the target of native window operations
    /// while its content or omnibox has focus. Crack's separate docked windows
    /// are a CEF transport detail, not additional document windows.
    func crackApplication(_ application: NSApplication, windowForNativeWindowCommand nativeWindow: NSWindow) -> NSWindow? {
        guard application.keyWindow === nativeWindow, !nativeWindow.isSheet,
              application.modalWindow == nil else { return nil }
        var candidate = nativeWindow.parent
        while let window = candidate {
            guard !window.isSheet else { return nil }
            if let owner = mainWindows.first(where: { $0.window === window }) {
                guard window.isVisible, window.attachedSheet == nil, !owner.isPageCaptureActive else { return nil }
                return window
            }
            if littleWindows.contains(where: { $0.window === window }) {
                guard window.isVisible, window.attachedSheet == nil else { return nil }
                return window
            }
            candidate = window.parent
        }
        return nil
    }

    /// Menu key equivalents match characters, so ⌃⇧= and friends fail on
    /// layouts where "=" lives on another key (Danish: ⇧0). When the key
    /// window is one of ours (sidebar focused, no page), fall back to the
    /// physical-key matching in `Shortcut` for ⌘/⌃ shortcuts the menus missed.
    private var keyFallbackMonitor: Any?
    private func installKeyFallbackMonitor() {
        guard keyFallbackMonitor == nil else { return }
        keyFallbackMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // An ArcMenu window owns its keys (arrows, Return, Escape) while it
            // is key; its parent would otherwise resolve to the browser owner.
            guard !(event.window is CrackArcMenuPanel) else { return event }
            // An extension popup window owns its keys too: its page gets them
            // first and ⌘W closes the popup (Arc closeCurrentItem:), not the
            // tab of the main window it hangs from.
            guard !(event.window is BrowserExtensionWindow) else { return event }
            guard let self, let owner = self.mainController(for: event.window) else { return event }
            // Native browser sheets own their Return/Escape responders. A
            // sheet's parent still resolves to the browser controller; letting
            // Peek's fallback see Escape would dismiss the source underneath
            // the confirmation instead of cancelling its native request.
            guard event.window?.isSheet != true, NSApp.keyWindow?.isSheet != true else { return event }
            #if CRACK_SIDEBAR_LAB
            KeyboardShortcutLab.record("localMonitor", event: event)
            #endif
            // The CEF host owns both Command and Control key routing. Taking a
            // key here would bypass the page's chance to consume it and the
            // configured action priority (including inside Peek).
            guard !CrackCEFRuntime.isWebContentKeyboardEvent(event) else { return event }
            // The command field owns Escape while its panel receives input.
            if event.keyCode == 53, event.window is CommandBarPanel, owner.commandBar.isOpen { return event }
            // Peek owns Escape throughout its window family, including native
            // controls/sidebar focus where Chromium's key callbacks never run.
            if owner.peek?.handleKey(event) == true { return nil }
            if event.keyCode == 53, owner.isLibraryVisible, owner.window?.attachedSheet == nil {
                owner.handleLibraryEscape()
                return nil
            }
            // An open sidebar rename field owns Escape (Crack routing: the
            // picks stay after "New Folder with N Items", whose untitled
            // folder starts editing; the next Escape clears the picks).
            if event.keyCode == 53, !owner.sidebarUI.multiSelection.isEmpty, owner.sidebarUI.renamingID == nil {
                owner.sidebarUI.clearPicks()
                return nil
            }
            guard !event.modifierFlags.intersection([.command, .control]).isEmpty,
                  let action = self.bindings.action(for: event) else { return event }
            guard KeyboardShortcutRouting.mayOverrideWebContent(event: event) else { return event }
            self.activateMainWindow(owner)
            if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return nil }
            return self.performShortcut(action) ? nil : event
        }
    }

    /// Before the renderer: only the registered Prefer Crack priority wins here.
    /// Arc's source is KeyBinding.Priority, not a hard-coded command whitelist.
    func handleReservedKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53, let main, main.isLibraryVisible, main.window?.attachedSheet == nil {
            main.handleLibraryEscape()
            return true
        }
        if main?.peek?.handleKey(event) == true { return true }
        guard let action = bindings.action(for: event),
              KeyboardShortcutRouting.disposition(priority: action.priority, stage: .beforeWebContent, enabled: true,
                  mayOverrideWebContent: KeyboardShortcutRouting.mayOverrideWebContent(event: event)) == .performAction else { return false }
        return performShortcut(action)
    }

    /// Keys the page let through (CEF OnKeyEvent). Anything we know runs here;
    /// returning false lets CEF pass the key on to the menu bar (⌘Q, ⌘H…).
    func handleUnhandledKey(_ event: NSEvent) -> Bool {
        guard let action = bindings.action(for: event),
              KeyboardShortcutRouting.disposition(priority: action.priority, stage: .unhandledByWebContent, enabled: true) == .performAction else { return false }
        return performShortcut(action)
    }

    /// Arc shows an extension popup in the window that hosts the page;
    /// Chrome-initiated popups without a Crack page use the frontmost main window.
    /// The window an extension popup hangs from and what anchors it there: the
    /// main window showing `browser`; a Little window showing it, unanchored
    /// (as in Little Arc); else the frontmost main window.
    func extensionPopupOwner(for browser: CrackBrowser?) -> (window: NSWindow, anchor: BrowserExtensionWindowAnchoring?)? {
        if let window = browser?.containerView.window {
            if let owner = mainWindows.first(where: { $0.window === window }) { return (window, owner) }
            if window is LittleWindow { return (window, nil) }
        }
        guard let owner = commandMainWindow ?? main, let window = owner.window else { return nil }
        return (window, owner)
    }

    /// Only the native engine bridge invokes this entry point. A missing
    /// OnKeyEvent, a timeout or a DOM listener must never synthesize an ACK.
    func handleAcknowledgedKey(_ event: NSEvent, type: Int, consumed: Bool, fromDebugger: Bool,
                               ownerWindow: NSWindow, contentAnchor: NSView, theme: SpaceTheme) {
        guard consumed, !fromDebugger, type == 0,
              !event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
              let action = bindings.action(for: event), action.priority == .promptAfterConsumedByWebView,
              let menuItem = shortcutMenuItem(action.id) else { return }
        let wasEnabled = refreshCommandAvailability(menuItem)
        guard wasEnabled, let payload = consumedShortcutPayload(menuItem) else { return }
        let coordinator = toastCoordinator(ownerWindow: ownerWindow, contentAnchor: contentAnchor, theme: theme)
        coordinator.acknowledgedConsumed(menuItem: menuItem, payload: payload, priority: action.priority,
            isRawKeyDown: true, hasModifiers: true, enabled: wasEnabled)
    }

    private func toastCoordinator(ownerWindow: NSWindow, contentAnchor: NSView, theme: SpaceTheme) -> CrackToastCoordinator {
        let key = ObjectIdentifier(ownerWindow)
        let coordinator: CrackToastCoordinator
        if let existing = toastCoordinators[key] { coordinator = existing }
        else {
            coordinator = CrackToastCoordinator(ownerWindow: ownerWindow, contentAnchor: contentAnchor,
                theme: theme,
                currentPayload: { [weak self] in self?.consumedShortcutPayload($0) },
                performAction: { menuItem in
                    guard let selector = menuItem.action else { return }
                    NSApp.sendAction(selector, to: menuItem.target, from: menuItem)
                },
                editShortcut: { [weak self] id in
                    self?.showSettingsWindow(pane: .shortcuts)
                    self?.settingsController?.selectShortcut(actionID: id)
                })
            toastCoordinators[key] = coordinator
        }
        coordinator.update(contentAnchor: contentAnchor, theme: theme)
        return coordinator
    }

    func showToast(_ content: CrackToastContent, ownerWindow: NSWindow, contentAnchor: NSView, theme: SpaceTheme,
                   activate: (() -> Void)? = nil, windowScoped: Bool = false) {
        let coordinator = toastCoordinator(ownerWindow: ownerWindow, contentAnchor: contentAnchor, theme: theme)
        if windowScoped { coordinator.showWindowToast(content, activate: activate) }
        else { coordinator.show(content, activate: activate) }
    }

    func removeToasts(for window: NSWindow?, where matches: (CrackToastContent) -> Bool) {
        guard let window else { return }
        toastCoordinators[ObjectIdentifier(window)]?.removeToasts(where: matches)
    }

    func updateToastTheme(for window: NSWindow?, theme: SpaceTheme) {
        guard let window else { return }
        toastCoordinators[ObjectIdentifier(window)]?.update(theme: theme)
    }

    private func consumedShortcutPayload(_ item: NSMenuItem) -> ConsumedShortcutToastPayload? {
        guard let shortcut = CrackKeyboardCharacters.menuShortcut(keyEquivalent: item.keyEquivalent,
                                                               modifiers: item.keyEquivalentModifierMask)
        else { return nil }
        return ConsumedShortcutToastPayload(actionID: item.representedObject as? String,
                                            shortcut: shortcut, actionTitle: item.title)
    }

    private func shortcutMenuItem(_ id: String, in menu: NSMenu? = nil) -> NSMenuItem? {
        guard let menu = menu ?? NSApp.mainMenu else { return nil }
        for item in menu.items {
            if item.representedObject as? String == id { return item }
            if let submenu = item.submenu, let match = shortcutMenuItem(id, in: submenu) { return match }
        }
        return nil
    }

    private func updateMenuKeyEquivalents() {
        func update(_ menu: NSMenu) {
            for item in menu.items {
                if let id = item.representedObject as? String, bindings.action(id) != nil {
                    let shortcut = bindings.validShortcuts(for: id).first
                    item.keyEquivalent = shortcut?.key ?? ""
                    item.keyEquivalentModifierMask = shortcut?.flags ?? []
                }
                if let submenu = item.submenu { update(submenu) }
            }
        }
        if let menu = NSApp.mainMenu { update(menu) }
    }

    func removeToastCoordinator(for window: NSWindow?) {
        guard let window else { return }
        toastCoordinators.removeValue(forKey: ObjectIdentifier(window))?.invalidate()
    }

    /// Use the same enabled command and target as the menu. CEF fallback is an
    /// input transport; it must not execute commands disabled by the responder.
    @discardableResult
    private func refreshCommandAvailability(_ item: NSMenuItem) -> Bool {
        // NSMenu.update() can retain the last tracking session's enabled bits
        // while closed. Resolve our commands directly at the execution boundary.
        if item.target === self, item.representedObject is String {
            item.isEnabled = validateMenuItem(item)
        } else {
            item.menu?.update()
        }
        return item.isEnabled
    }

    private func performShortcut(_ action: KeyAction) -> Bool {
        if let item = shortcutMenuItem(action.id), let selector = item.action {
            guard refreshCommandAvailability(item) else { return false }
            return NSApp.sendAction(selector, to: item.target, from: item)
        }
        // Crack also exposes existing command-bar actions without a visible menu.
        let item = item(action.id)
        guard validateMenuItem(item) else { return false }
        perform(action.id)
        return true
    }

    func perform(_ requestedID: String) {
        guard isCommandEnabled(requestedID) else { return }
        let id = ["goBack_Alternate": "goBack", "goForward_Alternate": "goForward"][requestedID] ?? requestedID
        focusKeyMainWindow()
        switch id {
        case "quitApp": userQuitApp(); return
        case "hideApp": NSApp.hide(nil); return
        case "hideOthers": NSApp.hideOtherApplications(nil); return
        case "settings": showSettingsWindow(); return
        case "profiles": showSettingsWindow(pane: .profiles); return
        case "airTrafficControl": showSettingsWindow(pane: .links, presentsAirTrafficControl: true); return
        case "setDefaultBrowser": Task { await SystemIntegration.shared.makeDefaultBrowser() }; return
        case "automaticMode", "lightMode", "darkMode":
            if let command = ApplicationAppearanceCommand(rawValue: id) { setApplicationAppearance(command.appearanceName) }
            return
        case "minimizeWindow":
            (mainController(for: NSApp.keyWindow)?.window ?? NSApp.keyWindow)?.performMiniaturize(nil)
            return
        case "fullscreen":
            (mainController(for: NSApp.keyWindow)?.window ?? NSApp.keyWindow)?.toggleFullScreen(nil)
            return
        default: break
        }
        if ["closeTab", "closeWindow"].contains(id), let key = NSApp.keyWindow,
           key === settingsWindow || key === aboutWindow {
            key.performClose(nil)
            return
        }
        // An extension's own window (Arc: BrowserExtensionWindowController.closeCurrentItem:)
        // closes on ⌘W instead of the tab behind it.
        if ["closeTab", "closeWindow"].contains(id), let key = NSApp.keyWindow, CrackCEFRuntime.isExtensionWindow(key) {
            key.performClose(nil)
            return
        }
        // A key Little Crack takes the page/window actions first (⌘W, ⌘L, ⌘R…).
        if let little = keyLittleWindow, little.handle(action: id) { return }
        // Arc's closeCurrentItem: closes an actual auxiliary key window before
        // falling back to a browser. Child page/command panels retain their owner.
        if id == "closeTab", let key = NSApp.keyWindow, mainController(for: key) == nil {
            key.close()
            return
        }
        if id == "newWindow" { createMainWindow(); return }
        if id == "newIncognitoWindow" { createIncognitoWindow(); return }
        if id == "newLittleWindow" { openLittleWindow(url: ""); return }
        if id == "closeLittleWindows" { closeLittleWindows(); return }
        if ["closeWindow", "closeTab", "promoteLittleWindow"].contains(id), mainWindows.isEmpty { return }
        let main = ensureMainWindow(show: mainWindows.isEmpty)
        if main.peek?.handle(action: id) == true { return }
        let current = main.store.selectedTabID
        switch id {
        case "newLittleWindow": openLittleWindow(url: "")
        case "closeLittleWindows": closeLittleWindows()
        case "promoteLittleWindow": break  // only meaningful while a little crack is key
        case "newTab": main.openCommandBar(.newTab)
        case "editURL": main.openCommandBar(.editURL)
        case "newFolder":
            // New Folder runs the create-folder command, which shows the New Folder…
            // sheet; its submit places the folder.
            main.presentNewFolderDialog()
        case "newSpace": main.showSpaceEditor(space: nil)
        case "profiles": showSettingsWindow(pane: .profiles)
        case "editSpace": main.showSpaceEditor(space: store.focusedSpace)
        case "deleteSpace": confirmDeleteSpace(store.focusedSpace, in: main.window)
        case "archiveSpace": confirmArchiveSpace(main.store.focusedSpace, in: main)
        case "closeTab":
            if main.isLibraryVisible { main.hideLibrary(); return }
            // Arc: "Close current tab or window".
            if current != nil { main.closeCurrentTab() } else { main.window?.performClose(nil) }
        case "closeWindow": main.window?.performClose(nil)
        case "reopenClosedTab": store.reopenLastArchived()
        case "copyURL", "copyURLMarkdown":
            let pages = commandURLs(in: main)
            guard !pages.isEmpty else { return }
            copy(pages.map { id == "copyURL" ? $0.url : "[\($0.title)](\($0.url))" }.joined(separator: "\n"))
            // A selection of several items that are not all tabs gets its own wording.
            let urls = pages.compactMap { URL(string: $0.url) }
            let selection = main.sidebarUI.multiSelection.isEmpty ? [] : commandSelection(in: main)
            let mixed = selection.count > 1 && selection.contains { main.store.item($0)?.isTab != true }
            main.showToast(mixed ? .copiedItemURLs(urls) : .copiedURLs(urls))
        case "print": main.currentBrowser?.print()
        case "capturePage": main.capturePage()
        case "captureFullPage": main.captureFullPage()
        case "capturePrettyScreenshot": main.showPortraitCapture()
        case "find": main.showFindBar()
        case "findNext": main.findNext(forward: true)
        case "findPrevious": main.findNext(forward: false)
        case "toggleSidebar": main.toggleSidebar()
        case "exit": main.performExit()
        case "focusSidebar": main.revealCurrentTab()
        case "collapseAllFolders": main.store.collapseAllFolders()
        case "toggleToolbar": main.setToolbarVisible(!main.store.settings.showToolbar)
        case "toggleDeveloperMode": if let url = main.contentCommandState().url { store.settings.toggleDeveloperMode(url: url) }
        case "reload": main.reloadCurrentPage()
        case "hardReload": main.forceReloadCurrentPage()
        case "selectReloadMode": main.selectDeveloperReloadMode(.reload)
        case "selectForceReloadMode": main.selectDeveloperReloadMode(.forceReload)
        case "clearCookies": main.clearSiteData(cookies: true)
        case "clearCache": main.clearSiteData(cookies: false)
        case "stop": main.currentBrowser?.stopLoading()
        case "zoomIn": main.zoom(by: 0.5)
        case "zoomOut": main.zoom(by: -0.5)
        case "resetZoom": main.resetZoom()
        case "viewSource": main.currentBrowser?.viewSource()
        case "devTools":
            // Toggle, like Chrome: ⌥⌘I closes the dock when it is already open.
            if let b = main.currentBrowser { b.hasDevTools ? b.closeDevTools() : b.showDevTools() }
        case "jsConsole": main.currentBrowser?.toggleDevToolsPanel("console")
        case "inspectElement": main.currentBrowser?.toggleInspectElement()
        // Arc: View History opens the history page in a new tab.
        case "viewHistory": main.store.createTab(url: "chrome://history", select: true)
        case "viewArchive": main.showLibrary(section: .archive, toggle: true)
        case "openLibrary": main.toggleLibrary()
        case "manageSpaces": main.showLibrary(section: .spaces, toggle: true)
        case "viewArchivedSpaces": main.showLibrary(section: .archivedSpaces, toggle: true)
        case "viewDownloads":
            main.showLibrary(section: .downloads, toggle: true)
        case "newBoost", "editBoost", "viewBoosts": main.performBoostCommand(id)
        case "goBack":
            if main.isLibraryVisible { main.hideLibrary() } else { main.navigateBack() }
        case "goForward": main.navigateForward()
        case "pinTab": main.togglePinnedSelection(fallbackItemID: current)
        case "favoriteTab":
            store.performFavoriteCommand(.favorite, selectedIDs: main.sidebarUI.multiSelection, fallbackItemID: current)
        case "removeFromTopApps":
            store.performFavoriteCommand(.unfavorite, selectedIDs: main.sidebarUI.multiSelection, fallbackItemID: current)
        case "renameTab":
            // Rename Current Tab shows the Rename Tab… sheet instead of the inline field.
            // Crack keeps its target rule.
            if let id = renameCommandTarget(in: main) { main.presentRenameTabDialog(id) }
        case "duplicateTab": duplicateCommandTargets(in: main).forEach { store.duplicateSidebarItem($0) }
        case "resetTab": if let c = current { main.resetPinnedTab(c) }
        case "replacePinnedTab": if let c = current { main.replacePinnedTab(c) }
        case "muteTab":
            if let c = current, let t = store.item(c)?.tab {
                store.setMuted(c, !t.muted)
                main.liveRuntime(for: c)?.browser.setAudioMuted(!t.muted)
            }
        case "pictureInPicture": main.currentBrowser?.requestPictureInPicture(automatic: false)
        case "nextTab": main.cycleTab(1)
        case "previousTab": main.cycleTab(-1)
        case "recentTab": main.cycleRecentTabs(forward: true)
        case "recentTabBackward": main.cycleRecentTabs(forward: false)
        case "nextSpace": store.focusSpace(offset: 1)
        case "previousSpace": store.focusSpace(offset: -1)
        case "addSplitView": main.addSplitPane()
        case "closeSplitPane": if let c = current { main.closeSplitPane(c) }
        case "separateFromSplit": if let c = current { main.separatePane(c) }
        case "flipSplitOrientation": if let c = current, let s = store.splitContaining(c) { store.flipSplitOrientation(s.id) }
        case "nextSplitPane": main.cycleSplitPane(1)
        case "previousSplitPane": main.cycleSplitPane(-1)
        case "settings": showSettingsWindow()
        case "importData": main.showImport()
        case "addExtension": main.store.createTab(url: "https://chromewebstore.google.com/category/extensions", select: true)
        case "manageExtensions": main.store.createTab(url: "chrome://extensions", select: true)
        case "setDefaultBrowser": Task { await SystemIntegration.shared.makeDefaultBrowser() }
        default:
            if id.hasPrefix("item"), let n = Int(id.dropFirst(4)) {
                let tabs = store.visibleTabs(in: store.focusedSpaceID)
                if n - 1 < tabs.count { store.selectTab(tabs[n - 1].id) }
            } else if id.hasPrefix("space"), let n = Int(id.dropFirst(5)) {
                if n - 1 < store.spaceOrder.count { store.focusSpace(store.spaceOrder[n - 1]) }
            }
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    func confirmDeleteSpace(_ space: Space, in window: NSWindow?) {
        guard store.spaceOrder.count > 1 else {
            let a = NSAlert()
            a.messageText = "You need at least one space."
            a.runModal()
            return
        }
        guard store.spaceDeletionRequiresConfirmation(space.id) else { store.deleteSpace(space.id); return }
        SpaceActionsButton.confirmDeletion(of: space, in: window) { [weak self] in
            guard let self, self.store.spaces[space.id] != nil, self.store.spaceOrder.count > 1 else { return }
            self.store.deleteSpace(space.id)
        }
    }

    /// Crack-specific (Arc has no Space archive). Always asks first; restoring
    /// from the Library is the inverse, so there is no Undo to fall back on.
    func confirmArchiveSpace(_ space: Space, in main: MainWindowController) {
        guard main.store.canArchiveSpace(space.id) else { return }
        SpaceActionsButton.confirmArchive(of: space, in: main.window) { [weak main] in
            guard let store = main?.store, store.canArchiveSpace(space.id) else { return }
            store.archiveSpace(space.id)
        }
    }

    // MARK: Windows

    /// All external entry points use a live controller; a closed controller's
    /// observers, event monitors and browser runtimes have already been retired.
    @discardableResult
    func ensureMainWindow(show: Bool = true) -> MainWindowController {
        let target: MainWindowController
        if let current = main, mainWindows.contains(where: { $0 === current }) { target = current }
        else if let existing = mainWindows.last { target = existing; main = existing }
        else { return createMainWindow(show: show) }
        if show { target.showWindow(nil) }
        return target
    }

    /// Resolve an auxiliary window's owner without changing another window's
    /// selection or carrying a private page into a different private session.
    func resolveMainWindow(ownerStore: SidebarStore, privateSessionID: String? = nil, show: Bool = false) -> MainWindowController {
        let target: MainWindowController
        if let privateSessionID {
            // A page of a session whose windows are all closed (in a Little
            // window, for example) reopens in a window of that same session.
            target = mainWindows.last { $0.privateSessionID?.uuidString == privateSessionID }
                ?? makeIncognitoWindow(profileID: incognitoSessions.first { $0.value.uuidString == privateSessionID }?.key
                                           ?? ownerStore.focusedProfileID,
                                       session: UUID(uuidString: privateSessionID), show: show, showCommandBar: false)
        } else {
            target = mainWindows.first { !$0.isIncognito && $0.store === ownerStore }
                ?? main.flatMap { candidate in !candidate.isIncognito && mainWindows.contains(where: { $0 === candidate }) ? candidate : nil }
                ?? mainWindows.first { !$0.isIncognito }
                ?? createMainWindow(show: show)
        }
        if show { target.showWindow(nil) }
        return target
    }

    /// Every standard window shares the application's one set of Spaces and
    /// their single Pinned and Today tab data.
    @discardableResult
    func createMainWindow(id: UUID = UUID(), show: Bool = true, restoring: Bool = false) -> MainWindowController {
        let source = mainController(for: NSApp.keyWindow).flatMap { $0.isIncognito ? nil : $0.store }
        let preferences = restoring ? nil : rootStore.newWindowPreferences(inheriting: source)
        let facade = SidebarStore(sharing: rootStore, windowID: id, prefs: preferences, restoring: restoring)
        let controller = MainWindowController(app: self, store: facade, scriptID: id)
        mainWindows.append(controller)
        main = controller
        if !restoring { saveWindowSession() }
        if show {
            controller.showWindow(nil)
            controller.window?.makeKeyAndOrderFront(nil)
            // Arc's normal New Window action sets showCommandBar = true.
            if !restoring { controller.openCommandBar(.newTab) }
        }
        return controller
    }

    /// Arc's incognito window creation. Every entry point passes this guard,
    /// and none creates a window while incognito is disabled. The menu, command
    /// bar and AppleScript entry points open the Command Bar in the new window;
    /// a window opened for a link shows its page.
    @discardableResult
    func createIncognitoWindow(show: Bool = true, showCommandBar: Bool = true) -> MainWindowController? {
        guard !incognitoDisabled else {
            NSLog("Attempted to create an incognito window but incognito is disabled.")
            return nil
        }
        return makeIncognitoWindow(profileID: lastFocusedProfileID, session: nil, show: show, showCommandBar: showCommandBar)
    }

    /// A new incognito window uses the focused profile of the last key
    /// standard (non-incognito) window.
    private var lastFocusedProfileID: UUID {
        let live = lastKeyStandardWindow.flatMap { candidate in mainWindows.contains { $0 === candidate } ? candidate : nil }
        let window = live ?? (main.flatMap { $0.isIncognito ? nil : $0 }) ?? mainWindows.last { !$0.isIncognito }
        return window?.store.focusedProfileID ?? BrowserProfile.defaultID
    }

    private func makeIncognitoWindow(profileID: UUID, session requested: UUID?, show: Bool,
                                     showCommandBar: Bool) -> MainWindowController {
        let profile = rootStore.profile(profileID) ?? rootStore.profile(BrowserProfile.defaultID)
            ?? BrowserProfile(id: BrowserProfile.defaultID, name: "Default", favoritesContainerID: UUID())
        let session = requested ?? currentIncognitoSession(for: profile.id)
        let store = SidebarStore(incognitoWindowProfile: profile, applicationStore: rootStore, theme: .incognito)
        let controller = MainWindowController(app: self, store: store, scriptID: UUID(), privateSessionID: session)
        mainWindows.append(controller)
        main = controller
        if show {
            controller.showWindow(nil)
            controller.window?.makeKeyAndOrderFront(nil)
            if showCommandBar { controller.openCommandBar(.newTab) }
        }
        return controller
    }

    /// The live session of a profile's incognito windows, or a new one.
    private func currentIncognitoSession(for profileID: UUID) -> UUID {
        if let session = incognitoSessions[profileID], isIncognitoSessionInUse(session) { return session }
        let session = UUID()
        incognitoSessions[profileID] = session
        return session
    }

    private func isIncognitoSessionInUse(_ session: UUID) -> Bool {
        mainWindows.contains { $0.privateSessionID == session }
            || littleWindows.contains { $0.privateSessionID == session.uuidString }
    }

    /// Chromium discards an off-the-record profile, with its cookies and
    /// storage, once nothing uses it. Forget the session when its last window
    /// closes so that no later page can reopen the discarded context.
    private func releaseIncognitoSessionIfUnused(_ session: UUID) {
        guard !isIncognitoSessionInUse(session) else { return }
        incognitoSessions = incognitoSessions.filter { $0.value != session }
        CrackCEFRuntime.releasePrivateSession(session.uuidString)
    }

    /// Open Link in Incognito Window: the link opens as a new tab of the last
    /// incognito window in creation order (activation does not reorder it),
    /// which comes to the front; with none, a new incognito window opens with
    /// that page.
    func openLinkInIncognitoWindow(url: String) {
        guard let target = mainWindows.last(where: \.isIncognito) else {
            _ = openLinkWindow(url: url, popup: false, incognito: true)
            return
        }
        let tab = target.store.createTab(url: url)
        target.browsers.ensureRuntime(for: tab.id)
        target.showWindow(nil)
        target.window?.makeKeyAndOrderFront(nil)
        activateMainWindow(target)
    }

    func activateMainWindow(_ controller: MainWindowController) {
        guard mainWindows.contains(where: { $0 === controller }) else { return }
        main = controller
        if !controller.isIncognito {
            controller.store.recordWindowActivation()
            lastKeyStandardWindow = controller
        }
    }

    /// Link-created windows carry initial URLs. Arc's creation consumer skips
    /// the command-bar appearance action for that nonempty URL array. Its
    /// options contain no existing FrameID: CEF cancels any pending popup and
    /// creates fresh content in the new window's own context.
    func openLinkWindow(url: String, popup _: Bool, incognito: Bool) -> CrackBrowser? {
        let created: MainWindowController
        if incognito {
            guard let window = createIncognitoWindow(show: false, showCommandBar: false) else { return nil }
            created = window
        } else {
            created = createMainWindow(show: false)
        }
        let tab = created.store.createTab(url: url)
        created.browsers.ensureRuntime(for: tab.id)
        created.showWindow(nil)
        created.window?.makeKeyAndOrderFront(nil)
        activateMainWindow(created)
        return nil
    }

    private func mainController(for window: NSWindow?) -> MainWindowController? {
        var candidate = window
        while let window = candidate {
            if let controller = mainWindows.first(where: { $0.window === window }) { return controller }
            candidate = window.parent
        }
        return nil
    }

    func focusKeyMainWindow() {
        if let controller = mainController(for: NSApp.keyWindow) { main = controller }
    }

    func mainWindowClosed(_ controller: MainWindowController) {
        removeToastCoordinator(for: controller.window)
        if !isQuitting {
            mainWindows.removeAll { $0 === controller }
            if main === controller { main = mainWindows.last }
            saveWindowSession()
        }
        controller.store.saveAll()
        controller.store.unregisterWindow()
        if let session = controller.privateSessionID { releaseIncognitoSessionIfUnused(session) }
    }

    private func saveWindowSession() {
        let ids = mainWindows.filter { !$0.isIncognito }.map(\.scriptID)
        sessionFile.saveNow(ids)
    }

    func showSettingsWindow(pane: SettingsPane? = nil, presentsAirTrafficControl: Bool = false) {
        let owner = ensureMainWindow(show: false)
        let context = owner.store
        let privateSessionID = owner.privateSessionID?.uuidString
        if settingsController == nil || settingsStoreOwner !== context {
            settingsWindow?.close()
            let actions = SettingsActions(
                importData: { [weak self, weak context] in
                    guard let self, let context else { return }
                    self.resolveMainWindow(ownerStore: context, privateSessionID: privateSessionID, show: true).showImport()
                },
                openURL: { [weak self, weak context] url in
                    guard let self, let context else { return }
                    let target = self.resolveMainWindow(ownerStore: context, privateSessionID: privateSessionID, show: true)
                    target.store.createTab(url: url, select: true)
                    self.settingsWindow?.close()
                },
                openProfileNotifications: { [weak self, weak context] profileID in
                    guard let self, let context, context.profile(profileID) != nil else { return }
                    self.settingsWindow?.close()
                    self.resolveMainWindow(ownerStore: context, privateSessionID: privateSessionID)
                        .openProfileSettingsPage("chrome://settings/content/notifications", profileID: profileID)
                })
            let controller = SettingsWindowController(store: context, bindings: bindings, downloads: downloads, actions: actions)
            settingsController = controller; settingsWindow = controller.window; settingsStoreOwner = context
        }
        if let pane { settingsController?.showPane(pane) }
        settingsController?.prepareForPresentation()
        settingsWindow?.makeKeyAndOrderFront(nil)
        if presentsAirTrafficControl { settingsController?.presentAirTrafficControl() }
    }

    // MARK: Menus (Arc's layout)

    private func item(_ id: String) -> NSMenuItem {
        guard let a = bindings.action(id) else { return NSMenuItem() }
        let m = NSMenuItem(title: a.name, action: #selector(menuAction(_:)), keyEquivalent: "")
        m.representedObject = a.id
        m.target = self
        if let s = bindings.validShortcuts(for: id).first {
            m.keyEquivalent = s.key
            m.keyEquivalentModifierMask = s.flags
        }
        return m
    }

    private func std(_ title: String, _ sel: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let m = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        m.keyEquivalentModifierMask = mods
        return m
    }

    func buildMenus() {
        let menubar = NSMenu()

        let appMenu = NSMenu(title: "Crack")
        appMenu.addItem(withTitle: "About Crack", action: #selector(showAbout), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(item("settings"))
        appMenu.addItem(item("setDefaultBrowser"))
        appMenu.addItem(.separator())
        appMenu.addItem(item("importData"))
        appMenu.addItem(.separator())
        appMenu.addItem(item("hideApp"))
        appMenu.addItem(item("hideOthers"))
        appMenu.addItem(std("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        appMenu.addItem(.separator())
        appMenu.addItem(item("quitApp"))
        menubar.addItem(submenu: appMenu, title: "Crack")

        let file = NSMenu(title: "File")
        for id in ["newTab", "newWindow", "newIncognitoWindow", "newLittleWindow", "reopenClosedTab", "editURL",
                   "newFolder", "newSpace"] { file.addItem(item(id)) }
        file.addItem(.separator())
        file.addItem(item("closeWindow")); file.addItem(item("closeTab"))
        file.addItem(.separator())
        file.addItem(item("capturePage")); file.addItem(item("print"))
        menubar.addItem(submenu: file, title: "File")

        let edit = NSMenu(title: "Edit")
        edit.addItem(std("Undo", Selector(("undo:")), "z"))
        edit.addItem(std("Redo", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(std("Cut", #selector(NSText.cut(_:)), "x"))
        edit.addItem(std("Copy", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("copyURL")); edit.addItem(item("copyURLMarkdown"))
        edit.addItem(std("Paste", #selector(NSText.paste(_:)), "v"))
        edit.addItem(std("Paste and Match Style", Selector(("pasteAsPlainText:")), "v", [.command, .shift]))
        edit.addItem(std("Delete", #selector(NSText.delete(_:))))
        edit.addItem(std("Select All", #selector(NSText.selectAll(_:)), "a"))
        edit.addItem(.separator())
        let find = NSMenu(title: "Find")
        find.addItem(item("find")); find.addItem(item("findNext")); find.addItem(item("findPrevious"))
        edit.addItem(submenu: find, title: "Find")
        menubar.addItem(submenu: edit, title: "Edit")

        let view = NSMenu(title: "View")
        // Arc's View menu begins with Appearance: a caption, then Automatic,
        // Light and Dark. Arc's caption also names Easels and Notes.
        let appearance = NSMenu(title: "Appearance")
        appearance.addItem(withTitle: "Websites will use:", action: nil, keyEquivalent: "")
        for command in ApplicationAppearanceCommand.allCases {
            let entry = NSMenuItem(title: command.menuTitle, action: #selector(menuAction(_:)), keyEquivalent: "")
            entry.representedObject = command.rawValue
            entry.target = self
            appearance.addItem(entry)
        }
        view.addItem(submenu: appearance, title: "Appearance")
        view.addItem(.separator())
        view.addItem(item("toggleSidebar")); view.addItem(item("toggleToolbar"))
        let revealCurrentTab = item("focusSidebar")
        revealCurrentTab.isHidden = true
        revealCurrentTab.allowsKeyEquivalentWhenHidden = true
        view.addItem(revealCurrentTab)
        let collapseAllFolders = item("collapseAllFolders")
        collapseAllFolders.isHidden = true
        collapseAllFolders.allowsKeyEquivalentWhenHidden = true
        view.addItem(collapseAllFolders)
        view.addItem(.separator())
        view.addItem(item("stop")); view.addItem(item("reload")); view.addItem(item("hardReload"))
        view.addItem(item("clearCookies")); view.addItem(item("clearCache"))
        view.addItem(.separator())
        view.addItem(item("resetZoom")); view.addItem(item("zoomIn")); view.addItem(item("zoomOut"))
        view.addItem(.separator())
        view.addItem(item("pictureInPicture"))
        view.addItem(.separator())
        for id in ["addSplitView", "closeSplitPane", "separateFromSplit", "flipSplitOrientation"] { view.addItem(item(id)) }
        view.addItem(.separator())
        let dev = NSMenu(title: "Developer")
        for id in ["viewSource", "devTools", "inspectElement", "jsConsole"] { dev.addItem(item(id)) }
        dev.addItem(.separator())
        dev.addItem(item("toggleDeveloperMode"))
        view.addItem(submenu: dev, title: "Developer")
        view.addItem(.separator())
        view.addItem(item("fullscreen"))
        view.addItem(item("exit"))
        menubar.addItem(submenu: view, title: "View")

        let spaces = NSMenu(title: "Spaces")
        spaces.addItem(item("nextSpace")); spaces.addItem(item("previousSpace"))
        spaces.addItem(.separator())
        spaces.addItem(item("editSpace")); spaces.addItem(item("archiveSpace")); spaces.addItem(item("deleteSpace"))
        spaces.addItem(.separator())
        for n in 1...9 { spaces.addItem(item("space\(n)")) }
        spaces.addItem(.separator())
        spaces.addItem(item("manageSpaces"))
        spaces.addItem(item("viewArchivedSpaces"))
        menubar.addItem(submenu: spaces, title: "Spaces")

        let tabs = NSMenu(title: "Tabs")
        for id in ["newTab", "pinTab", "nextTab", "previousTab", "recentTab", "recentTabBackward"] {
            let entry = item(id)
            if id == "recentTab" || id == "recentTabBackward" {
                // Arc's unchanged MainMenu resource keeps both switcher menu
                // items hidden while allowing their key equivalents.
                entry.isHidden = true
                entry.allowsKeyEquivalentWhenHidden = true
            }
            tabs.addItem(entry)
        }
        tabs.addItem(.separator())
        for id in ["favoriteTab", "removeFromTopApps", "renameTab", "duplicateTab", "resetTab", "muteTab"] {
            let entry = item(id)
            if id == "favoriteTab" || id == "removeFromTopApps" {
                // These dedicated native TypeTravel candidates have no visible
                // MainMenu entries; retain Crack's configurable command transport.
                entry.isHidden = true
                entry.allowsKeyEquivalentWhenHidden = true
            }
            if id == "resetTab" {
                // Arc keeps this action in Tabs, hidden from the menu while
                // preserving a user's configured key equivalent.
                entry.isHidden = true
                entry.allowsKeyEquivalentWhenHidden = true
            }
            tabs.addItem(entry)
        }
        tabs.addItem(.separator())
        for n in 1...9 { tabs.addItem(item("item\(n)")) }
        menubar.addItem(submenu: tabs, title: "Tabs")

        let archive = NSMenu(title: "Archive")
        archive.addItem(item("goBack")); archive.addItem(item("goForward"))
        // Arc's MainMenu.nib registers the arrow-key variants separately with
        // website-first priority, NSIsHidden=true and NSKEAllowedWhenHidden=true.
        for id in ["goBack_Alternate", "goForward_Alternate"] {
            let alternate = item(id)
            alternate.isHidden = true
            alternate.allowsKeyEquivalentWhenHidden = true
            archive.addItem(alternate)
        }
        // Arc: a separator, then View History, View Archive and Clear Archive.
        // View Archive is titled View Archived Tabs here.
        archive.addItem(.separator())
        archive.addItem(item("viewHistory")); archive.addItem(item("viewArchive"))
        menubar.addItem(submenu: archive, title: "Archive")

        // Dia: Extensions sits just before Window.
        menubar.addItem(submenu: extensionsMenu.makeMenu(), title: "Extensions")

        let window = NSMenu(title: "Window")
        window.addItem(item("minimizeWindow"))
        window.addItem(std("Zoom", #selector(NSWindow.performZoom(_:))))
        window.addItem(.separator())
        // Arc: Open Library…, View Downloads…, View Easels…, View Media…, View Boosts….
        window.addItem(item("openLibrary")); window.addItem(item("viewDownloads")); window.addItem(item("viewBoosts"))
        window.addItem(.separator())
        window.addItem(item("promoteLittleWindow")); window.addItem(item("closeLittleWindows"))
        window.addItem(.separator())
        window.addItem(std("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        menubar.addItem(submenu: window, title: "Window")
        NSApp.windowsMenu = window

        let help = NSMenu(title: "Help")
        help.addItem(withTitle: "Chromium \(CrackCEFRuntime.chromiumVersion()) · CEF \(CrackCEFRuntime.cefVersion())", action: nil, keyEquivalent: "")
        menubar.addItem(submenu: help, title: "Help")
        NSApp.helpMenu = help

        NSApp.mainMenu = menubar
    }

    @objc private func showAbout() {
        if aboutController == nil { aboutController = AboutWindowController() }
        NSApp.activate(ignoringOtherApps: true)
        aboutController?.showWindow(nil)
    }
}

private extension NSMenu {
    func addItem(submenu: NSMenu, title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        addItem(item)
    }
}
