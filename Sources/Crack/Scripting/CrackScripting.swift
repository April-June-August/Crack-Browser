import AppKit
import CrackCEF

/// Script wrappers retain IDs, not snapshots of the sidebar. Every window gets
/// its own wrappers so `select` and `focus` target the window in the specifier.
@MainActor
enum CrackScripting {
    static var app: AppDelegate? { NSApp.delegate as? AppDelegate }
    private static let littleIDs = NSMapTable<LittleCrackWindowController, NSUUID>(keyOptions: .weakMemory,
                                                                           valueOptions: .strongMemory)

    static func littleID(_ controller: LittleCrackWindowController) -> UUID {
        if let id = littleIDs.object(forKey: controller) { return id as UUID }
        let id = UUID()
        littleIDs.setObject(id as NSUUID, forKey: controller)
        return id
    }

    static func fail(_ message: String, number: Int = -1708, command: NSScriptCommand? = nil) {
        let command = command ?? NSScriptCommand.current()
        command?.scriptErrorNumber = number
        command?.scriptErrorString = message
    }

    static func specifier(containerClass: AnyClass, container: NSScriptObjectSpecifier?,
                          key: String, id: String) -> NSScriptObjectSpecifier? {
        guard let description = NSScriptClassDescription(for: containerClass) else { return nil }
        return NSUniqueIDSpecifier(containerClassDescription: description,
                                   containerSpecifier: container, key: key, uniqueID: id)
    }

    /// NSApp.orderedWindows is a synchronous WindowServer query. Cocoa
    /// Scripting reads the window element twice per `window N` resolution
    /// (count, then index), so one ordering serves the current run-loop turn,
    /// i.e. the Apple Event being handled. Window creation and closing clear it.
    private static var cachedWindows: [CrackScriptWindow]?

    static func invalidateWindowOrder() { cachedWindows = nil }

    static var windows: [CrackScriptWindow] {
        if let cachedWindows { return cachedWindows }
        guard let app else { return [] }
        let wrappers = app.mainWindows.map(CrackScriptWindow.init) + app.littleWindows.map(CrackScriptWindow.init)
        var rank: [ObjectIdentifier: Int] = [:]
        for (index, window) in NSApp.orderedWindows.enumerated() { rank[ObjectIdentifier(window)] = index }
        let result = wrappers.sorted {
            let a = $0.nativeWindow.flatMap { rank[ObjectIdentifier($0)] } ?? Int.max
            let b = $1.nativeWindow.flatMap { rank[ObjectIdentifier($0)] } ?? Int.max
            return a < b
        }
        cachedWindows = result
        DispatchQueue.main.async { cachedWindows = nil }
        return result
    }
}

/// Inherits CEF's required CefAppProtocol implementation. This instance must be
/// created before CrackCEFRuntime initializes Chromium.
@objc(CrackScriptApplication)
@MainActor
final class CrackScriptApplication: CrackApplication {
    /// Crack's chrome is driven by explicit shortcuts and menu actions. Keep
    /// AppKit/SwiftUI from automatically focusing activation-only controls
    /// (and turning an otherwise unrelated Space into a button press). Text
    /// editors and deliberately opened menus retain their normal key handling.
    override var isFullKeyboardAccessEnabled: Bool { false }


    @objc dynamic var appleScriptWindows: [CrackScriptWindow] { CrackScripting.windows }
    @objc dynamic var appleScriptTabs: [CrackScriptTab] { [] }

    @objc(valueInAppleScriptWindowsWithUniqueID:)
    func scriptingWindow(id: String) -> CrackScriptWindow? { appleScriptWindows.first { $0.id == id } }

    @objc(insertInAppleScriptWindows:)
    func insertWindow(_ object: CrackScriptWindow) { object.create() }

    @objc(insertObject:inAppleScriptWindowsAtIndex:)
    func insertWindow(_ object: CrackScriptWindow, at index: Int) {
        object.create()
        object.orderedIndex = index + 1
    }

    @objc(insertInAppleScriptTabs:)
    func insertTab(_ object: CrackScriptTab) { object.createLittleWindow() }

    @objc(insertObject:inAppleScriptTabsAtIndex:)
    func insertTab(_ object: CrackScriptTab, at index: Int) { object.createLittleWindow() }
}

@objc(CrackScriptWindow)
@MainActor
final class CrackScriptWindow: NSObject {
    private(set) weak var main: MainWindowController?
    private(set) weak var little: LittleCrackWindowController?
    /// Arc creates an incognito window only for `incognito: true` in the
    /// creation properties; a `mode` property is stored but never read.
    private var pendingIncognito = false
    private var pendingMinimized: Bool?
    private var pendingVisible: Bool?
    private var pendingZoomed: Bool?
    private var pendingIndex: Int?
    private var stableID = UUID()
    private var realized = false

    override init() { super.init() }
    init(_ controller: MainWindowController) {
        main = controller; stableID = controller.scriptID; realized = true
        super.init()
    }
    init(_ controller: LittleCrackWindowController) {
        little = controller; stableID = CrackScripting.littleID(controller); realized = true
        super.init()
    }

    var nativeWindow: NSWindow? { main?.window ?? little?.window }
    @objc dynamic var id: String { stableID.uuidString }
    @objc dynamic var title: String { nativeWindow?.title ?? "" }
    @objc dynamic var hasCloseBox: Bool { nativeWindow?.styleMask.contains(.closable) ?? false }
    @objc dynamic var isMiniaturizable: Bool { nativeWindow?.styleMask.contains(.miniaturizable) ?? false }
    @objc dynamic var isResizable: Bool { nativeWindow?.styleMask.contains(.resizable) ?? false }
    @objc dynamic var isZoomable: Bool { nativeWindow?.isZoomable ?? false }
    @objc dynamic var isMiniaturized: Bool {
        get { nativeWindow?.isMiniaturized ?? pendingMinimized ?? false }
        set {
            guard let window = nativeWindow else { pendingMinimized = newValue; return }
            CrackScripting.invalidateWindowOrder()
            if newValue { window.miniaturize(nil) } else { window.deminiaturize(nil) }
        }
    }
    @objc dynamic var isVisible: Bool {
        get { nativeWindow?.isVisible ?? pendingVisible ?? false }
        set {
            guard let window = nativeWindow else { pendingVisible = newValue; return }
            CrackScripting.invalidateWindowOrder()
            if newValue { window.orderFront(nil) } else { window.orderOut(nil) }
        }
    }
    @objc dynamic var isZoomed: Bool {
        get { nativeWindow?.isZoomed ?? pendingZoomed ?? false }
        set {
            guard let window = nativeWindow else { pendingZoomed = newValue; return }
            if newValue != window.isZoomed { window.zoom(nil) }
        }
    }
    @objc dynamic var orderedIndex: Int {
        get { (CrackScripting.windows.firstIndex { $0.id == id } ?? -1) + 1 }
        set {
            guard let window = nativeWindow else { pendingIndex = newValue; return }
            let others = CrackScripting.windows.filter { $0.id != id }
            defer { CrackScripting.invalidateWindowOrder() }
            if newValue <= 1 { raise() }
            else if newValue > others.count { window.orderBack(nil) }
            else if let target = others[newValue - 1].nativeWindow { window.order(.above, relativeTo: target.windowNumber) }
        }
    }
    @objc dynamic var isIncognito: Bool {
        get {
            if let main { return main.isIncognito }
            if let little { return little.privateSessionID != nil }
            return pendingIncognito
        }
        set {
            // Arc's window wrapper has no incognito setter: setting it on an
            // existing window fails with a generic handler error.
            guard !realized else { CrackScripting.fail("Window incognito cannot be changed.", number: -10000); return }
            pendingIncognito = newValue
        }
    }
    /// Reading reports the window's actual type. Setting it, on creation or
    /// later, changes nothing and reports no error, as in Arc.
    @objc dynamic var mode: String {
        get { isIncognito ? "incognito" : "normal" }
        set {}
    }

    @objc dynamic var appleScriptSpaces: [CrackScriptSpace] {
        guard let main else { return [] }
        return main.store.orderedSpaces.map { CrackScriptSpace(window: self, id: $0.id) }
    }
    /// A lazy NSArray: Cocoa Scripting counts the element through valueForKey
    /// on every `tab N` resolution, so wrappers are created only when read.
    @objc dynamic var appleScriptTabs: NSArray {
        if little != nil { return [CrackScriptTab(window: self, id: stableID)] }
        let ids = tabIDSegments.flatMap { $0 }
        return CrackLazyScriptArray(count: ids.count) { [self] in CrackScriptTab(window: self, id: ids[$0]) }
    }
    /// Favorites are those of the focused profile. Pinned and Today tabs
    /// remain addressable across all Spaces, in their sidebar order. Segments
    /// are cached ID lists, so indexed access never builds 18,000 wrappers.
    private var tabIDSegments: [[UUID]] {
        guard let main else { return [] }
        let store = main.store
        var segments = [store.scriptTabIDs(under: store.focusedSpace.favoritesContainerID)]
        for space in store.orderedSpaces {
            segments.append(store.scriptTabIDs(under: space.pinnedContainerID))
            segments.append(store.scriptTabIDs(under: space.todayContainerID))
        }
        return segments
    }
    // Cocoa Scripting resolves `count tabs` and `tab i` through these indexed
    // accessors instead of materializing the whole element array per event.
    @objc var countOfAppleScriptTabs: Int {
        if little != nil { return 1 }
        return tabIDSegments.reduce(0) { $0 + $1.count }
    }
    @objc(objectInAppleScriptTabsAtIndex:)
    func objectInAppleScriptTabs(at index: Int) -> CrackScriptTab? {
        if little != nil { return index == 0 ? CrackScriptTab(window: self, id: stableID) : nil }
        var offset = index
        for segment in tabIDSegments {
            if offset < segment.count { return CrackScriptTab(window: self, id: segment[offset]) }
            offset -= segment.count
        }
        return nil
    }
    @objc(valueInAppleScriptTabsAtIndex:)
    func valueInAppleScriptTabs(at index: Int) -> CrackScriptTab? { objectInAppleScriptTabs(at: index) }
    @objc dynamic var activeTab: CrackScriptTab? {
        if little != nil { return objectInAppleScriptTabs(at: 0) }
        guard let id = main?.store.selectedTabID else { return nil }
        return CrackScriptTab(window: self, id: id)
    }
    @objc dynamic var activeSpace: CrackScriptSpace? {
        guard let id = main?.store.focusedSpaceID else { return nil }
        return CrackScriptSpace(window: self, id: id)
    }
    @objc(valueInAppleScriptTabsWithUniqueID:)
    func scriptingTab(id: String) -> CrackScriptTab? {
        // A stored ID remains usable after the window switches profiles, even
        // though enumeration shows only the active profile's Favorites.
        if let main, let uuid = UUID(uuidString: id), main.store.item(uuid)?.isTab == true {
            return CrackScriptTab(window: self, id: uuid)
        }
        if little != nil, id == stableID.uuidString { return CrackScriptTab(window: self, id: stableID) }
        return nil
    }
    @objc(valueInAppleScriptSpacesWithUniqueID:)
    func scriptingSpace(id: String) -> CrackScriptSpace? { appleScriptSpaces.first { $0.id == id } }
    @objc(insertInAppleScriptTabs:)
    func insertTab(_ object: CrackScriptTab) { object.create(in: self, spaceID: nil, index: nil) }
    @objc(insertObject:inAppleScriptTabsAtIndex:)
    func insertTab(_ object: CrackScriptTab, at index: Int) { object.create(in: self, spaceID: nil, index: index) }

    override var objectSpecifier: NSScriptObjectSpecifier? {
        CrackScripting.specifier(containerClass: CrackScriptApplication.self, container: nil, key: "appleScriptWindows", id: id)
    }

    func create() {
        guard !realized, let app = CrackScripting.app else { return }
        guard (NSScriptCommand.current()?.scriptErrorNumber ?? 0) == 0 else { return }
        let created: MainWindowController? = pendingIncognito ? app.createIncognitoWindow() : app.createMainWindow()
        guard let controller = created else { return }
        CrackScripting.invalidateWindowOrder()
        main = controller; stableID = controller.scriptID; realized = true
        if let pendingIndex { orderedIndex = pendingIndex }
        if let pendingZoomed { isZoomed = pendingZoomed }
        if let pendingMinimized { isMiniaturized = pendingMinimized }
        if let pendingVisible { isVisible = pendingVisible }
    }

    @objc(close:)
    func close(_ command: NSScriptCommand) {
        defer { CrackScripting.invalidateWindowOrder() }
        if let little { little.closeWindow() }
        else { nativeWindow?.performClose(nil) }
    }

    func raise() {
        defer { CrackScripting.invalidateWindowOrder() }
        if let main { CrackScripting.app?.activateMainWindow(main) }
        nativeWindow?.deminiaturize(nil)
        nativeWindow?.makeKeyAndOrderFront(nil)
        main?.focusVisiblePageIfBrowsing()
        if let main {
            DispatchQueue.main.async { [weak main] in
                // AppleEvent window ordering may settle after the setter
                // returns. The helper verifies this window still owns focus.
                main?.focusVisiblePageIfBrowsing()
            }
        }
    }
}

@objc(CrackScriptSpace)
@MainActor
final class CrackScriptSpace: NSObject {
    let owner: CrackScriptWindow
    let spaceID: UUID
    init(window: CrackScriptWindow, id: UUID) { owner = window; spaceID = id; super.init() }
    @objc dynamic var id: String { spaceID.uuidString }
    @objc dynamic var title: String { owner.main?.store.space(spaceID)?.title ?? "" }
    @objc dynamic var appleScriptTabs: NSArray {
        let ids = tabIDs
        return CrackLazyScriptArray(count: ids.count) { [self] in CrackScriptTab(window: owner, id: ids[$0], space: self) }
    }
    private var tabIDs: [UUID] {
        guard let store = owner.main?.store, let space = store.space(spaceID) else { return [] }
        return store.scriptTabIDs(under: space.pinnedContainerID) + store.scriptTabIDs(under: space.todayContainerID)
    }
    @objc var countOfAppleScriptTabs: Int { tabIDs.count }
    @objc(objectInAppleScriptTabsAtIndex:)
    func objectInAppleScriptTabs(at index: Int) -> CrackScriptTab? {
        let ids = tabIDs
        return ids.indices.contains(index) ? CrackScriptTab(window: owner, id: ids[index], space: self) : nil
    }
    @objc(valueInAppleScriptTabsAtIndex:)
    func valueInAppleScriptTabs(at index: Int) -> CrackScriptTab? { objectInAppleScriptTabs(at: index) }
    @objc(valueInAppleScriptTabsWithUniqueID:)
    func scriptingTab(id: String) -> CrackScriptTab? {
        // Membership check against this Space's pinned/today tree only.
        guard let store = owner.main?.store, let uuid = UUID(uuidString: id), store.item(uuid)?.isTab == true,
              let space = store.space(spaceID),
              store.isDescendant(uuid, of: space.pinnedContainerID) || store.isDescendant(uuid, of: space.todayContainerID)
        else { return nil }
        return CrackScriptTab(window: owner, id: uuid, space: self)
    }
    @objc(insertInAppleScriptTabs:)
    func insertTab(_ object: CrackScriptTab) { object.create(in: owner, spaceID: spaceID, index: nil) }
    @objc(insertObject:inAppleScriptTabsAtIndex:)
    func insertTab(_ object: CrackScriptTab, at index: Int) { object.create(in: owner, spaceID: spaceID, index: index) }
    /// Every folder of this Space, nested folders included, in sidebar order.
    /// A folder's own `folders` element holds only its direct child folders.
    @objc dynamic var appleScriptFolders: [CrackScriptFolder] {
        guard let store = owner.main?.store else { return [] }
        return store.scriptFolderIDs(in: spaceID).map { CrackScriptFolder(window: owner, id: $0) }
    }
    @objc(valueInAppleScriptFoldersWithUniqueID:)
    func scriptingFolder(id: String) -> CrackScriptFolder? {
        guard let store = owner.main?.store, let uuid = UUID(uuidString: id),
              store.scriptFolderSpaceID(uuid) == spaceID else { return nil }
        return CrackScriptFolder(window: owner, id: uuid)
    }
    override var objectSpecifier: NSScriptObjectSpecifier? {
        CrackScripting.specifier(containerClass: CrackScriptWindow.self, container: owner.objectSpecifier,
                              key: "appleScriptSpaces", id: id)
    }
    @objc(focus:)
    func focus(_ command: NSScriptCommand) { owner.main?.store.focusSpace(spaceID); owner.raise() }
}

/// A sidebar folder. Crack-specific: Arc's dictionary has no folder class.
/// The wrapper keeps the folder's UUID and resolves its Space, parent and
/// name on every read, so a rename or move is reflected and a deleted folder
/// stops resolving.
@objc(CrackScriptFolder)
@MainActor
final class CrackScriptFolder: NSObject {
    let owner: CrackScriptWindow
    let folderID: UUID
    init(window: CrackScriptWindow, id: UUID) { owner = window; folderID = id; super.init() }
    private var store: SidebarStore? { owner.main?.store }

    @objc dynamic var id: String { folderID.uuidString }
    @objc dynamic var title: String { store?.item(folderID)?.displayTitle ?? "" }
    @objc dynamic var space: CrackScriptSpace? {
        store?.scriptFolderSpaceID(folderID).map { CrackScriptSpace(window: owner, id: $0) }
    }
    /// The folder directly containing this one; missing value at the top level.
    @objc dynamic var parentFolder: CrackScriptFolder? {
        store?.scriptFolderAncestorIDs(of: folderID).last.map { CrackScriptFolder(window: owner, id: $0) }
    }
    /// Containing folders from the outermost down to the direct parent.
    @objc dynamic var ancestorFolders: [CrackScriptFolder] {
        (store?.scriptFolderAncestorIDs(of: folderID) ?? []).map { CrackScriptFolder(window: owner, id: $0) }
    }
    /// Names from the Space through every containing folder to this folder.
    @objc dynamic var path: [String] {
        guard let store, let spaceID = store.scriptFolderSpaceID(folderID) else { return [] }
        let folders = store.scriptFolderAncestorIDs(of: folderID) + [folderID]
        return [store.space(spaceID)?.title ?? ""] + folders.map { store.item($0)?.displayTitle ?? "" }
    }
    /// Direct child folders, in sidebar order.
    @objc dynamic var appleScriptFolders: [CrackScriptFolder] {
        (store?.scriptChildFolderIDs(of: folderID) ?? []).map { CrackScriptFolder(window: owner, id: $0) }
    }
    @objc(valueInAppleScriptFoldersWithUniqueID:)
    func scriptingFolder(id: String) -> CrackScriptFolder? {
        guard let store, let uuid = UUID(uuidString: id), store.item(uuid)?.isFolder == true,
              store.item(uuid)?.parentID == folderID else { return nil }
        return CrackScriptFolder(window: owner, id: uuid)
    }

    /// Addressed through its Space: `folder id F of space id S of window id W`.
    override var objectSpecifier: NSScriptObjectSpecifier? {
        guard let space else { return nil }
        return CrackScripting.specifier(containerClass: CrackScriptSpace.self, container: space.objectSpecifier,
                                        key: "appleScriptFolders", id: id)
    }

    /// The command bar's Open-folder action: switch to the folder's Space,
    /// expand its containing folders, scroll it into view and play the
    /// horizontal attention animation.
    @objc(focus:)
    func focus(_ command: NSScriptCommand) {
        guard let main = owner.main, main.store.scriptFolderSpaceID(folderID) != nil else {
            CrackScripting.fail("The folder no longer exists.", number: -1728, command: command); return
        }
        main.openSidebarFolder(folderID)
        owner.raise()
    }
}

@objc(CrackScriptTab)
@MainActor
final class CrackScriptTab: NSObject {
    private var owner: CrackScriptWindow?
    private var space: CrackScriptSpace?
    // Assigned by each initializer. A property default would generate a
    // random UUID for every wrapper, including the 18,000 built by `every tab`.
    private var tabID: UUID
    private var pendingURL = "about:blank"
    private var pendingLocation = "unpinned"
    override init() { tabID = UUID(); super.init() }
    init(window: CrackScriptWindow, id: UUID, space: CrackScriptSpace? = nil) {
        owner = window; tabID = id; self.space = space; super.init()
    }
    private var store: SidebarStore? { owner?.main?.store }
    private var browser: CrackBrowser? {
        owner?.little?.browser ?? owner?.main.flatMap { main in
            main.liveRuntime(for: tabID)?.browser ?? main.browsers.ensureRuntime(for: tabID, allowEmpty: true)?.browser
        }
    }
    @objc dynamic var id: String { tabID.uuidString }
    @objc dynamic var title: String {
        owner?.little.map { $0.browser?.currentTitle ?? $0.state.title } ?? store?.item(tabID)?.displayTitle ?? ""
    }
    @objc dynamic var URL: String {
        get { owner?.little?.currentURL ?? store?.item(tabID)?.tab?.url ?? pendingURL }
        set {
            pendingURL = newValue
            store?.updateTab(tabID, url: newValue)
            browser?.loadURL(newValue)
        }
    }
    @objc dynamic var loading: Bool {
        owner?.little?.state.isLoading ?? owner?.main?.liveRuntime(for: tabID)?.browser.isLoading ?? false
    }
    @objc dynamic var location: String {
        get {
            guard let store else { return pendingLocation }
            return store.isFavorite(tabID) ? "topApp" : store.isPinned(tabID) ? "pinned" : "unpinned"
        }
        set {
            guard ["topApp", "pinned", "unpinned"].contains(newValue) else {
                CrackScripting.fail("Tab location must be topApp, pinned, or unpinned.", number: -1700); return
            }
            pendingLocation = newValue
            guard let store, let sid = store.spaceID(ofItem: tabID), let target = store.space(sid) else {
                if owner?.little != nil && newValue != "unpinned" {
                    CrackScripting.fail("A Little Crack tab has no sidebar location.", number: -10006)
                }
                return
            }
            let parent = newValue == "topApp" ? target.favoritesContainerID : newValue == "pinned" ? target.pinnedContainerID : target.todayContainerID
            store.moveItem(tabID, to: parent, index: nil)
        }
    }

    override var objectSpecifier: NSScriptObjectSpecifier? {
        if let space {
            return CrackScripting.specifier(containerClass: CrackScriptSpace.self, container: space.objectSpecifier,
                                         key: "appleScriptTabs", id: id)
        }
        guard let owner else { return nil }
        return CrackScripting.specifier(containerClass: CrackScriptWindow.self, container: owner.objectSpecifier,
                                     key: "appleScriptTabs", id: id)
    }

    func createLittleWindow() {
        guard owner == nil, let app = CrackScripting.app else { return }
        guard (NSScriptCommand.current()?.scriptErrorNumber ?? 0) == 0 else { return }
        guard pendingLocation == "unpinned" else {
            CrackScripting.fail("Create sidebar tabs in a window or Space.", number: -10006); return
        }
        let little = app.openLittleWindow(url: pendingURL)
        CrackScripting.invalidateWindowOrder()
        let wrapper = CrackScriptWindow(little)
        owner = wrapper; tabID = CrackScripting.littleID(little)
    }
    func create(in window: CrackScriptWindow, spaceID: UUID?, index: Int?) {
        guard owner == nil else { CrackScripting.fail("This tab already belongs to a window.", number: -10006); return }
        guard (NSScriptCommand.current()?.scriptErrorNumber ?? 0) == 0 else { return }
        guard let controller = window.main else {
            CrackScripting.fail("Create a tab in a main window or at application level.", number: -10006); return
        }
        let store = controller.store
        let sid = spaceID ?? store.focusedSpaceID
        guard let target = store.space(sid) else { return }
        let parent = pendingLocation == "topApp" ? target.favoritesContainerID : pendingLocation == "pinned" ? target.pinnedContainerID : target.todayContainerID
        store.focusSpace(sid)
        let tab = store.createTab(url: pendingURL, in: sid, pinned: pendingLocation != "unpinned", parent: parent, index: index)
        owner = window; tabID = tab.id
        // Use the window as the returned container: moving location later must
        // not leave the newly created object with a stale Space specifier.
        window.raise()
    }

    @objc(select:)
    func select(_ command: NSScriptCommand) {
        store?.selectTab(tabID)
        owner?.main?.hideLibrary()
        owner?.main?.refresh()
        owner?.main?.takeSelectedContentForScript()
        owner?.raise()
        if owner?.little != nil { browser?.setFocused(true) }
    }
    @objc(goBack:)
    func goBack(_ command: NSScriptCommand) { browser?.goBack() }
    @objc(goForward:)
    func goForward(_ command: NSScriptCommand) { browser?.goForward() }
    @objc(reload:)
    func reload(_ command: NSScriptCommand) { browser?.reload() }
    @objc(stopLoading:)
    func stopLoading(_ command: NSScriptCommand) { browser?.stopLoading() }
    @objc(close:)
    func close(_ command: NSScriptCommand) {
        if let little = owner?.little { little.closeWindow() }
        else { owner?.main?.closeTab(tabID) }
    }
    /// Called once per receiver; see CrackScriptJavaScript for how `every tab`
    /// is dispatched and returned.
    @objc(executeJavascript:)
    func executeJavascript(_ command: NSScriptCommand) -> Any? {
        // The page is resolved only after the arguments are valid: resolving
        // it creates the tab's runtime.
        CrackScriptJavaScript.execute(command) { [self] in
            browser.map { browser in
                { javascript, completion in browser.evaluateJavaScript(javascript, completion: completion) }
            }
        }
    }
}

/// Read-only NSArray whose elements are created on access. Cocoa Scripting's
/// element count and index lookups stay O(1); `every tab` still enumerates.
final class CrackLazyScriptArray: NSArray {
    private let elementCount: Int
    private let element: @MainActor (Int) -> AnyObject

    init(count: Int, element: @escaping @MainActor (Int) -> AnyObject) {
        elementCount = count
        self.element = element
        super.init()
    }

    override init() { elementCount = 0; element = { _ in NSNull() }; super.init() }
    override init(objects: UnsafePointer<AnyObject>?, count cnt: Int) {
        elementCount = 0; element = { _ in NSNull() }
        super.init(objects: objects, count: 0)
    }
    required init?(coder: NSCoder) { nil }
    override var count: Int { elementCount }
    // Cocoa Scripting evaluates on the main thread.
    override func object(at index: Int) -> Any { MainActor.assumeIsolated { element(index) } }
}
