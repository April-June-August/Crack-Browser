import AppKit
import Observation
import SwiftUI

// The onboarding and import flow, after Dia's onboarding. First launch uses:
// cover page, default browser, import (browser → Safari export / unlock
// passwords → spaces → extensions → progress → passwords result),
// personalization, outro. Crack omits the privacy and suggested favorites
// steps. Import from the menu runs only the import part.

enum ImportStep: Int, Comparable {
    case cover, defaultBrowser
    case source, safariExport, passwordsFile, unlock, spaces, extensions, progress, credentialsResult
    case personalization, outro
    static func < (a: ImportStep, b: ImportStep) -> Bool { a.rawValue < b.rawValue }
}

/// One tile on the progress step (Dia's CategoryItemView).
struct ImportCategory: Identifiable {
    enum State { case waiting, working, done, needsAction, failed }
    let id: String
    let title: String
    let symbol: String
    var detail: String
    var state: State = .waiting
}

extension ImportPlan {
    /// The plan restricted to what the user picked.
    func selecting(spaces: Set<Int>, favorites: Bool) -> ImportPlan {
        var p = self
        p.spaces = spaces.sorted().compactMap { $0 < self.spaces.count ? self.spaces[$0] : nil }
        if !favorites {
            p.favorites = []
            for i in p.profiles.indices { p.profiles[i].favorites = [] }
            for i in p.spaces.indices { p.spaces[i].favorites = [] }
        }
        return p
    }

    var isEmpty: Bool { spaces.isEmpty && profiles.isEmpty && favorites.isEmpty && archive.isEmpty }
}

extension ImportedSpace {
    var itemCount: Int {
        func count(_ items: [ImportedItem]) -> Int { items.reduce(0) { $0 + ($1.isFolder ? count($1.children) : 1) } }
        return count(pinned) + count(today)
    }
}

/// What the app does once the flow ends: focus the first imported space and,
/// when passwords and cookies were staged, relaunch so Chromium loads them.
struct ImportOutcome {
    var focusSpaceID: UUID?
    var credentialsStaged = false
    var skipped = false
    var needsRelaunch: Bool { credentialsStaged }
}

@MainActor
@Observable
final class ImportFlowModel {
    let sources = ImportSource.allCases.filter(\.isAvailable)
    var step: ImportStep
    /// Direction of the last step change, for the slide transition.
    var forward = true
    private(set) var source: ImportSource?
    private(set) var plan: ImportPlan?
    private(set) var loadError: String?

    var selectedSpaces: Set<Int> = []
    var includeFavorites = true
    var includeArchive = true
    var includeSettings = true
    /// The space the preview shows: the last one hovered or toggled.
    var previewSpace: Int?

    private(set) var extensions: [ImportableExtension] = []
    var selectedExtensions: Set<String> = []

    private(set) var categories: [ImportCategory] = []
    private(set) var failures: [String] = []
    private(set) var finished = false
    private(set) var manualExtensionInstructions: [String] = []
    private var importedSpaceID: UUID?

    // Default browser step: Dia's NewDefaultBrowserViewModel options.
    var setAsDefault = false
    var addToDock = false
    var launchAtLogin = false
    private(set) var applyingSystemOptions = false
    private(set) var systemError: String?
    let system = SystemIntegration.shared

    // Unlock step (Dia's ImportProfilePickerView): profiles whose passwords and cookies come over.
    private(set) var credentialProfiles: [ChromiumProfile] = []
    var selectedProfiles: Set<String> = []
    private(set) var unlocking = false
    /// Read and decrypted, staged for the next launch once the import runs.
    private(set) var credentials = ImportedCredentials()
    private(set) var credentialError: String?
    private(set) var credentialsAttempted = false
    private(set) var credentialsStaged = false

    // Safari export / Firefox passwords file.
    private(set) var exportFileName: String?
    private(set) var exportError: String?
    private(set) var readingExport = false

    // Personalization step.
    private(set) var chosenTheme: Int?

    private var faviconCache: [String: NSImage] = [:]
    private let store: SidebarStore
    private let favicons: FaviconCache
    private let bindings: KeyBindingRegistry
    /// First launch: the flow is the onboarding, so it cannot be closed, only skipped or finished.
    let firstRun: Bool
    let onClose: () -> Void
    private let onFinish: (ImportOutcome) -> Void

    /// Nothing to offer once Crack already opens links and sits in the Dock.
    static var offersDefaultBrowserStep: Bool {
        let s = SystemIntegration.shared
        s.refresh()
        return !(s.isDefaultBrowser && s.isInDock)
    }

    init(store: SidebarStore, favicons: FaviconCache, bindings: KeyBindingRegistry, firstRun: Bool, onClose: @escaping () -> Void,
         onFinish: @escaping (ImportOutcome) -> Void) {
        self.store = store
        self.favicons = favicons
        self.bindings = bindings
        self.firstRun = firstRun
        self.onClose = onClose
        self.onFinish = onFinish
        step = firstRun ? .cover : .source
    }

    func finish() {
        onFinish(ImportOutcome(focusSpaceID: importedSpaceID,
                               credentialsStaged: credentialsStaged))
    }

    func go(_ s: ImportStep) {
        forward = s > step
        withAnimation(.easeInOut(duration: 0.28)) { step = s }
    }

    /// Return belongs to the current step, independently of which control last
    /// received a click. Keep routing outside the buttons reconstructed during
    /// animated step changes.
    func performPrimaryAction() {
        switch step {
        case .cover: continueFromCover()
        case .defaultBrowser:
            guard !applyingSystemOptions else { return }
            continueFromDefaultBrowser()
        case .source: continueFromSource()
        case .safariExport, .passwordsFile:
            guard exportFileName != nil, !readingExport else { return }
            continueFromExport()
        case .unlock:
            guard !unlocking else { return }
            unlock()
        case .spaces:
            guard hasAnythingSelected else { return }
            continueFromSpaces()
        case .extensions: startImport(withExtensions: true)
        case .progress:
            guard finished else { return }
            continueFromProgress()
        case .credentialsResult:
            if credentialsSucceeded { afterImport() } else { retryCredentials() }
        case .personalization: continueFromPersonalization()
        case .outro: finish()
        }
    }

    // MARK: Onboarding steps

    func continueFromCover() { go(Self.offersDefaultBrowserStep ? .defaultBrowser : .source) }

    /// Applies the ticked options in Dia's order (the default browser prompt
    /// first, then Dock and login item), then moves on.
    func continueFromDefaultBrowser(applying: Bool = true) {
        guard !applyingSystemOptions else { return }
        Task { @MainActor in
            // After a refusal has been shown, Continue moves on instead of asking again.
            if applying && systemError == nil {
                applyingSystemOptions = true
                systemError = nil
                if setAsDefault && !system.isDefaultBrowser { await system.makeDefaultBrowser() }
                if addToDock && !system.isInDock && !system.addToDock() { systemError = "Crack could not be added to the Dock." }
                if launchAtLogin && !system.launchesAtLogin, let err = system.setLaunchAtLogin(true) { systemError = err }
                applyingSystemOptions = false
                // A refusal is worth reading before the step goes away.
                if systemError != nil { return }
            }
            go(.source)
        }
    }

    /// Skipping the import on first launch still shows the rest of the onboarding.
    func skipImport() {
        if firstRun { goToOnboardingTail() } else { onClose() }
    }

    private func goToOnboardingTail() {
        go(.personalization)
    }

    /// Ends the import part: the rest of the onboarding, or close.
    func afterImport() {
        if firstRun { goToOnboardingTail() } else { finish() }
    }

    // MARK: Source

    func select(_ s: ImportSource) {
        guard s != source else { return }
        source = s
        loadError = nil
        credentials = ImportedCredentials()
        credentialError = nil
        credentialsAttempted = false
        exportFileName = nil
        exportError = nil
        if s.needsExportedFile {
            plan = nil
        } else {
            do {
                setPlan(try s.plan())
            } catch {
                plan = nil
                loadError = error.localizedDescription
            }
        }
        credentialProfiles = s.credentialProfiles
        selectedProfiles = Set(credentialProfiles.map(\.id))
        extensions = s.extensions()
        selectedExtensions = Set(extensions.filter { $0.isEnabled }.map(\.selectionID))
    }

    private func setPlan(_ p: ImportPlan) {
        plan = p
        selectedSpaces = Set(p.spaces.indices)
        previewSpace = p.spaces.isEmpty ? nil : 0
        includeFavorites = !p.favorites.isEmpty || p.profiles.contains { !$0.favorites.isEmpty } || p.spaces.contains { !$0.favorites.isEmpty }
        includeArchive = !p.archive.isEmpty
        includeSettings = !p.settings.isEmpty
    }

    var canContinueFromSource: Bool { source != nil && (plan != nil || source?.needsExportedFile == true) }

    func continueFromSource() {
        guard canContinueFromSource, let source else { return }
        switch source.kind {
        case .safari: go(.safariExport)
        case .firefox, .zen: go(.passwordsFile)
        case .arc, .dia, .chromium: credentialProfiles.isEmpty ? goToSpaces() : go(.unlock)
        }
    }

    /// The space picker, or straight on when the browser had nothing for the sidebar.
    func goToSpaces() {
        if plan?.isEmpty ?? true { continueFromSpaces() } else { go(.spaces) }
    }

    func toggleSpace(_ i: Int) {
        if selectedSpaces.contains(i) { selectedSpaces.remove(i) } else { selectedSpaces.insert(i) }
        previewSpace = i
    }

    func toggleExtension(_ id: String) {
        if selectedExtensions.contains(id) { selectedExtensions.remove(id) } else { selectedExtensions.insert(id) }
    }

    var hasAnythingSelected: Bool {
        !selectedSpaces.isEmpty || (includeFavorites && !(plan?.favorites.isEmpty ?? true)) || includeArchive || includeSettings
    }

    func continueFromSpaces() { if extensions.isEmpty { startImport(withExtensions: false) } else { go(.extensions) } }

    // MARK: Passwords and cookies

    func toggleProfile(_ id: String) {
        if selectedProfiles.contains(id) { selectedProfiles.remove(id) } else { selectedProfiles.insert(id) }
    }

    /// Reads the Keychain secret (macOS asks for the login password) and
    /// decrypts the picked profiles' passwords and cookies, then moves on.
    func unlock() {
        guard let source, let service = source.keychainService, let account = source.keychainAccount, !unlocking else { return }
        let profiles = credentialProfiles.filter { selectedProfiles.contains($0.id) }
        guard !profiles.isEmpty else { goToSpaces(); return }
        unlocking = true
        credentialError = nil
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<ImportedCredentials, Error> in
                Result { try ChromiumImporter.credentials(browser: source.name, profiles: profiles, keychainService: service,
                                                          keychainAccount: account, cookies: true, passwords: true) }
            }.value
            unlocking = false
            credentialsAttempted = true
            switch result {
            case .success(let c): credentials = c
            case .failure(let e): credentials = ImportedCredentials(); credentialError = e.localizedDescription
            }
            goToSpaces()
        }
    }

    func skipCredentials() {
        credentials = ImportedCredentials()
        credentialsAttempted = false
        goToSpaces()
    }

    /// Safari's exported .zip or folder (bookmarks, history, passwords) or
    /// Firefox's (or Zen's) exported passwords CSV.
    func readExport(_ url: URL) {
        guard let source, !readingExport else { return }
        readingExport = true
        exportError = nil
        let kind = source.kind
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { () -> Result<SafariExport, Error> in
                Result {
                    if kind == .safari { return try SafariImporter.read(url) }
                    guard url.pathExtension.lowercased() == "csv", let text = try? String(contentsOf: url, encoding: .utf8) else {
                        throw SafariExportError.invalid
                    }
                    let logins = PasswordCSV.logins(in: text)
                    if logins.isEmpty { throw SafariExportError.invalid }
                    return SafariExport(plan: ImportPlan(source: source.name), logins: logins, topSites: [])
                }
            }.value
            readingExport = false
            switch result {
            case .success(let export):
                exportFileName = url.lastPathComponent
                if kind == .safari { setPlan(export.plan) }
                credentials = ImportedCredentials(logins: export.logins)
                credentialsAttempted = !export.logins.isEmpty
            case .failure(let e):
                exportFileName = nil
                exportError = e.localizedDescription
            }
        }
    }

    func clearExport() {
        exportFileName = nil
        exportError = nil
        credentials = ImportedCredentials()
        credentialsAttempted = false
        if source?.kind == .safari { plan = nil }
    }

    func continueFromExport() { goToSpaces() }

    func skipExport() {
        clearExport()
        if source?.kind == .safari { afterImport() } else { goToSpaces() }
    }

    /// Back to the step that produced the passwords, for "Try Again".
    func retryCredentials() {
        guard let source else { return }
        credentialsStaged = false
        switch source.kind {
        case .safari: go(.safariExport)
        case .firefox, .zen: go(.passwordsFile)
        default: go(.unlock)
        }
    }

    var credentialsSucceeded: Bool { credentialError == nil && credentialsStaged }

    func continueFromProgress() {
        if credentialsAttempted { go(.credentialsResult) } else { afterImport() }
    }

    // MARK: Preview data

    var previewTheme: SpaceTheme? {
        // Personalization previews the picked swatch, or the space's current theme.
        if step == .personalization { return chosenTheme.map { Self.theme(forSwatch: $0) } ?? store.focusedSpace.theme }
        guard let plan, let i = previewSpace, i < plan.spaces.count else { return nil }
        return plan.spaces[i].theme
    }

    func favicon(for item: ImportedItem) -> NSImage? {
        guard let url = item.url else { return nil }
        let key = item.faviconPath ?? url
        if let img = faviconCache[key] { return img }
        let img = item.faviconPath.flatMap { NSImage(contentsOfFile: $0) } ?? favicons.image(for: url)
        if let img { faviconCache[key] = img }
        return img
    }

    // MARK: Importing

    func startImport(withExtensions: Bool) {
        let plan = self.plan ?? ImportPlan(source: source?.name ?? "")
        let chosen = withExtensions ? extensions.filter { selectedExtensions.contains($0.selectionID) } : []
        let selection = plan.selecting(spaces: selectedSpaces, favorites: includeFavorites)
        var cats: [ImportCategory] = []
        if !selection.spaces.isEmpty {
            cats.append(ImportCategory(id: "spaces", title: "Spaces", symbol: "square.stack.fill",
                                       detail: count(selection.spaces.count, "space")))
            cats.append(ImportCategory(id: "tabs", title: "Tabs & Folders", symbol: "pin.fill",
                                       detail: count(selection.spaces.reduce(0) { $0 + $1.itemCount }, "tab")))
        }
        let favoriteCount = selection.spaces.reduce(selection.profiles.reduce(selection.favorites.count) { $0 + $1.favorites.count }) { $0 + $1.favorites.count }
        if favoriteCount > 0 {
            cats.append(ImportCategory(id: "favorites", title: "Favorites", symbol: "star.fill", detail: count(favoriteCount, "favorite")))
        }
        if includeArchive && !plan.archive.isEmpty {
            cats.append(ImportCategory(id: "archive", title: "Archive", symbol: "archivebox.fill", detail: count(plan.archive.count, "tab")))
        }
        if !credentials.logins.isEmpty {
            cats.append(ImportCategory(id: "passwords", title: "Passwords", symbol: "key.fill", detail: count(credentials.logins.count, "password")))
        }
        if !credentials.cookies.isEmpty {
            cats.append(ImportCategory(id: "cookies", title: "Sign-ins", symbol: "person.badge.key.fill", detail: count(credentials.cookies.count, "cookie")))
        }
        if !chosen.isEmpty {
            cats.append(ImportCategory(id: "extensions", title: "Extensions", symbol: "puzzlepiece.extension.fill", detail: count(chosen.count, "extension")))
        }
        if includeSettings && !plan.settings.isEmpty {
            cats.append(ImportCategory(id: "settings", title: "Settings", symbol: "gearshape.fill", detail: plan.settings.arcKeyBindingsData == nil ? "Browser settings" : "Browser settings and shortcuts"))
        }
        categories = cats
        failures = []
        manualExtensionInstructions = []
        finished = false
        go(.progress)

        // A fresh install starts with one empty space; once real spaces arrive it only gets in the way.
        let emptyBefore = firstRun && !selection.spaces.isEmpty
            ? store.orderedSpaces.filter { store.tabs(under: $0.pinnedContainerID).isEmpty && store.tabs(under: $0.todayContainerID).isEmpty }
            : []
        let result = store.apply(selection, includeArchive: includeArchive, includeSettings: includeSettings)
        let importedTitles = Set(selection.spaces.map { $0.title.lowercased() })
        for space in emptyBefore where !importedTitles.contains(space.title.lowercased()) {
            store.deleteSpace(space.id, source: .internalCleanup)
        }
        importedSpaceID = selection.spaces.first.flatMap { first in
            store.orderedSpaces.first { $0.title.caseInsensitiveCompare(first.title) == .orderedSame }?.id
        }
        favicons.reset()
        let creds = credentials
        let targetProfileID = store.focusedProfileID
        Task { @MainActor in
            // Dia paces the tiles (ImportProgressController.progressUIIntervals) so
            // each category visibly lands; the sidebar work above is already done.
            for i in categories.indices {
                categories[i].state = .working
                switch categories[i].id {
                case "settings":
                    if let data = selection.settings.arcKeyBindingsData {
                        do {
                            let imported = try bindings.importArc(data: data)
                            if !imported.unsupportedActionIDs.isEmpty {
                                failures.append("Shortcuts for actions Crack does not yet support: " + imported.unsupportedActionIDs.joined(separator: ", "))
                            }
                            if !imported.rejectedActionIDs.isEmpty {
                                failures.append("Reserved shortcuts could not be imported: " + imported.rejectedActionIDs.joined(separator: ", "))
                            }
                            categories[i].state = imported.unsupportedActionIDs.isEmpty && imported.rejectedActionIDs.isEmpty ? .done : .failed
                        } catch {
                            failures.append("Shortcuts: " + error.localizedDescription)
                            categories[i].state = .failed
                        }
                    } else {
                        categories[i].state = .done
                    }
                case "extensions":
                    await importExtensions(chosen, profileIDs: result.profileIDs, fallbackProfileID: targetProfileID, tile: i)
                case "passwords", "cookies":
                    // Both land in one staged file; the first tile writes it.
                    if !credentialsStaged && credentialError == nil {
                        let ok = await Task.detached(priority: .userInitiated) {
                            CredentialImport.stage(creds, targetProfileID: targetProfileID, sourceProfileIDs: result.profileIDs)
                        }.value
                        credentialsStaged = ok
                        if !ok { credentialError = "Crack could not save the imported passwords and cookies." }
                    }
                    try? await Task.sleep(nanoseconds: 420_000_000)
                    categories[i].state = credentialsStaged ? .done : .failed
                default:
                    if categories[i].id == "spaces" { categories[i].detail = count(selection.spaces.count, "space") + (result.spaces < selection.spaces.count ? " (\(result.spaces) new)" : "") }
                    if categories[i].id == "tabs" { categories[i].detail = count(result.tabs, "new tab") }
                    try? await Task.sleep(nanoseconds: 420_000_000)
                    categories[i].state = .done
                }
            }
            finished = true
        }
    }

    private func importExtensions(_ chosen: [ImportableExtension], profileIDs: [String: UUID], fallbackProfileID: UUID, tile i: Int) async {
        var failed: [String] = []
        var copied = 0
        for ext in chosen {
            let target: UUID
            if let key = ext.sourceProfileKey {
                guard let mapped = profileIDs[key] else {
                    failed.append("\(ext.name) (\(ext.sourceProfileName ?? key): no matching imported profile)")
                    continue
                }
                target = mapped
            } else { target = fallbackProfileID }
            let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
                (try? ExtensionStore.importExtension(ext, profileID: target)) != nil
            }.value
            guard ok else { failed.append(ext.name); continue }
            copied += 1
            let path = ExtensionStore.directory(for: target).appendingPathComponent(ext.id).path
            let profile = store.profile(target)?.name ?? target.uuidString
            manualExtensionInstructions.append("\(ext.name) → \(profile): select a Space using this profile, open chrome://extensions, enable Developer mode, choose Load unpacked, and select:\n\(path)")
        }
        categories[i].detail = count(copied, "copied extension") + (manualExtensionInstructions.isEmpty ? "" : " · installation needed")
        categories[i].state = !failed.isEmpty ? .failed : (manualExtensionInstructions.isEmpty ? .done : .needsAction)
        if !failed.isEmpty { failures.append("Extensions import failed for \(failed.joined(separator: ", "))") }
        if !manualExtensionInstructions.isEmpty {
            try? manualExtensionInstructions.joined(separator: "\n\n").write(to: AppPaths.file("extension-import-instructions.txt"), atomically: true, encoding: .utf8)
        }
    }

    private func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    /// Native extension installation is immediate; only staged credentials need a restart.
    var needsRelaunch: Bool { credentialsStaged }

    // MARK: Personalization (Dia's PersonalizationView)

    /// The swatches: the first page of the Space style editor's colour presets.
    static let swatchColors = ThemeColorWheel.standard

    /// The theme the Space style editor makes when that preset is picked.
    static func theme(forSwatch index: Int) -> SpaceTheme {
        var theme = SpaceCreationDefaults.theme()
        ThemeEditorRules.apply(ThemeEditorRules.preset(swatchColors[index], page: 0), to: &theme)
        return theme
    }

    func chooseTheme(_ i: Int) {
        chosenTheme = i
        var space = store.focusedSpace
        space.theme = Self.theme(forSwatch: i)
        store.updateSpace(space)
    }

    var classicLayout: Bool {
        get { store.settings.showToolbar }
        set { store.settings.showToolbar = newValue }
    }

    func continueFromPersonalization() { go(.outro) }
}

/// Dia shows the import as its own 928×544 window with no title bar.
@MainActor
final class ImportWindowController: NSWindowController, NSWindowDelegate {
    static let size = NSSize(width: 928, height: 544)
    private let model: ImportFlowModel
    private let onClosed: () -> Void
    private var primaryActionMonitor: Any?

    init(store: SidebarStore, favicons: FaviconCache, bindings: KeyBindingRegistry, firstRun: Bool,
         onFinish: @escaping (ImportOutcome) -> Void, onClosed: @escaping () -> Void) {
        self.onClosed = onClosed
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: firstRun ? [.titled, .fullSizeContentView] : [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = firstRun ? "Welcome to Crack" : "Import"
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(b)?.isHidden = true }
        var closeWindow: () -> Void = {}
        model = ImportFlowModel(store: store, favicons: favicons, bindings: bindings, firstRun: firstRun,
                                onClose: { closeWindow() },
                                onFinish: { outcome in closeWindow(); onFinish(outcome) })
        super.init(window: window)
        closeWindow = { [weak window] in window?.close() }
        window.delegate = self
        let host = NSHostingView(rootView: ImportFlowView(model: model))
        host.sizingOptions = []
        window.contentView = host
        // A titled window adds the title bar to the content rect; Dia's is 544 pt overall.
        window.setFrame(NSRect(origin: .zero, size: Self.size), display: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(over parent: NSWindow?) {
        guard let window else { return }
        installPrimaryActionMonitor()
        if let p = parent {
            let f = p.frame
            window.setFrameOrigin(NSPoint(x: f.midX - Self.size.width / 2, y: f.midY - Self.size.height / 2))
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func installPrimaryActionMonitor() {
        guard primaryActionMonitor == nil else { return }
        primaryActionMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window,
                  event.window === window, window.isKeyWindow,
                  window.attachedSheet == nil,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  event.keyCode == 36 || event.keyCode == 76 else { return event }
            // Keep an editable field's own submission behavior if one is added
            // to this flow; selectable import notes are not editable fields.
            if let editor = window.firstResponder as? NSTextView, editor.isEditable { return event }
            if !event.isARepeat { self.model.performPrimaryAction() }
            return nil
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let primaryActionMonitor { NSEvent.removeMonitor(primaryActionMonitor) }
        primaryActionMonitor = nil
        onClosed()
    }

    deinit {
        if let primaryActionMonitor { NSEvent.removeMonitor(primaryActionMonitor) }
    }
}
