#if CRACK_SIDEBAR_LAB
import AppKit
import CrackCEF

/// Release-only isolated integration. It invokes production owner actions and
/// inspects real CEF documents/controllers; it injects no keyboard/mouse input.
@MainActor enum LinkNavigationLifecycleLab {
    static func run(main: MainWindowController) async {
        let env = ProcessInfo.processInfo.environment
        guard let directory = env["CRACK_DATA_DIR"],
              URL(fileURLWithPath: directory).lastPathComponent.hasPrefix("crack-links-"),
              let output = env["CRACK_LINK_LIFECYCLE_LAB_OUTPUT"],
              let ready = env["CRACK_LINK_LIFECYCLE_LAB_READY_FILE"],
              let base = URL(string: env["CRACK_LINK_LIFECYCLE_LAB_BASE_URL"] ?? "http://127.0.0.1:8791/"),
              base.scheme == "http", ["127.0.0.1", "localhost"].contains(base.host ?? ""),
              base.user == nil, base.password == nil else { return }
        await LinkLifecycleSession(main: main, output: output, ready: ready, base: base, env: env).run()
    }
}

@MainActor private final class LinkLifecycleSession {
    let main: MainWindowController
    let output: URL
    let readyFile: URL
    let base: URL
    let env: [String: String]
    let runID = UUID().uuidString
    var rows: [[String: Any]] = []
    var stage = "waiting-for-foreground-ready-file"
    var stageDetails: [String: Any] = [:]
    var readyProof: [String: Any] = [:]
    var store: SidebarStore { main.store }

    init(main: MainWindowController, output: String, ready: String, base: URL, env: [String: String]) {
        self.main = main; self.output = URL(fileURLWithPath: output)
        readyFile = URL(fileURLWithPath: ready); self.base = base; self.env = env
    }

    func save(complete: Bool = false) {
        let required = rows.filter { $0["required"] as? Bool == true }
        let result: [String: Any] = [
            "kind": "programmatic lifecycle integration with live CEF DOM and NavigationEntries",
            "physicalClicks": false, "globalInputInjection": false,
            "complete": complete, "stage": stage, "stageDetails": stageDetails,
            "runID": runID, "pid": ProcessInfo.processInfo.processIdentifier,
            "caseFilter": env["CRACK_LINK_LIFECYCLE_LAB_CASE"] ?? "all",
            "mainWindowNumber": main.window?.windowNumber ?? -1,
            "readyFile": readyFile.path, "readyProof": readyProof,
            "readyFileContract": ["pid": ProcessInfo.processInfo.processIdentifier,
                "mainWindowNumber": main.window?.windowNumber ?? -1,
                "runID": runID, "verifiedForeground": true],
            "appActive": NSApp.isActive, "keyWindowNumber": NSApp.keyWindow?.windowNumber ?? -1,
            "passed": complete && !required.isEmpty && required.allSatisfy { $0["status"] as? String == "passed" },
            "checks": rows, "model": model()]
        do {
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: output, options: .atomic)
        } catch { NSLog("Crack link lifecycle lab could not save: %@", String(describing: error)) }
    }

    func check(_ condition: Bool, _ name: String, _ details: [String: Any] = [:], required: Bool = true) {
        row(condition ? "passed" : "failed", name, details, required: required)
    }
    func row(_ status: String, _ name: String, _ details: [String: Any] = [:], required: Bool = true) {
        rows.append(["name": name, "status": status, "required": required, "details": details]); save()
    }
    func enter(_ name: String, _ details: [String: Any] = [:]) { stage = name; stageDetails = details; save() }
    func pause(_ seconds: Double = 0.1) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
    func until(_ seconds: Double = 10, _ predicate: () -> Bool) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !predicate(), ProcessInfo.processInfo.systemUptime < deadline { await pause(0.05) }
        return predicate()
    }
    func evaluate(_ browser: CrackBrowser?, _ script: String) async -> [String: Any] {
        // The ordinary evaluateJavaScript bridge sets userGesture=true. It
        // cannot be used to establish genuine beforeunload activation here.
        let params: [String: Any] = ["expression": script, "awaitPromise": true,
            "returnByValue": true, "userGesture": false, "timeout": 8000]
        let encoded = String(data: try! JSONSerialization.data(withJSONObject: params), encoding: .utf8)!
        let response = await cdp(browser, "Runtime.evaluate", params: encoded)
        let body = response["value"] as? [String: Any]
        let remote = body?["result"] as? [String: Any]
        return ["completed": response["completed"] ?? false, "value": remote?["value"] ?? NSNull(),
                "error": body?["exceptionDetails"] ?? response["error"] ?? NSNull(), "userGesture": false]
    }
    func cdp(_ browser: CrackBrowser?, _ method: String, params: String = "{}") async -> [String: Any] {
        guard let browser, !browser.isClosed else { return ["error": "no live browser"] }
        var json: String?, error: String?, done = false
        browser.sendOneShotDevToolsMethod(method, params: params) { value, failure in json = value; error = failure; done = true }
        let completed = await until(8) { done }
        let parsed = json.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONSerialization.jsonObject(with: $0) }
        return ["completed": completed, "value": parsed ?? NSNull(), "raw": json ?? NSNull(), "error": error ?? NSNull()]
    }
    func quoted(_ text: String) -> String { String(data: try! JSONEncoder().encode(text), encoding: .utf8)! }
    func url(_ path: String, _ label: String, alternateHost: Bool = false) -> String {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = path; components.queryItems = [.init(name: "lab", value: runID), .init(name: "case", value: label)]
        if alternateHost { components.host = base.host == "localhost" ? "127.0.0.1" : "localhost" }
        return components.url!.absoluteString
    }
    func model() -> [String: Any] {
        ["selectedID": store.selectedTabID?.uuidString ?? "nil", "focusedSpaceID": store.focusedSpaceID.uuidString,
         "tabs": store.allTabs().map { item in
             ["id": item.id.uuidString, "url": item.tab?.url ?? "", "referrerID": item.tab?.referrerID?.uuidString ?? "nil",
              "activeBeforeID": item.tab?.activeTabBeforeCreationID?.uuidString ?? "nil",
              "structuralParentID": item.parentID?.uuidString ?? "nil", "pinned": store.isPinned(item.id)] as [String: Any]
         }, "spaces": store.orderedSpaces.map { space in
             ["id": space.id.uuidString, "profileID": space.profileID.uuidString,
              "todayOrder": store.item(space.todayContainerID)?.children.map(\.uuidString) ?? [],
              "pinnedOrder": store.item(space.pinnedContainerID)?.children.map(\.uuidString) ?? []] as [String: Any]
         }, "archive": store.archive.map { item in
             ["id": item.item.id.uuidString, "referrerID": item.item.tab?.referrerID?.uuidString ?? "nil",
              "sourceSpaceID": item.sourceSpaceID?.uuidString ?? "nil", "reason": String(describing: item.reason)] as [String: Any]
         }]
    }
    func snapshot(_ id: UUID, browser held: CrackBrowser? = nil) async -> [String: Any] {
        let runtime = main.browsers.runtime(for: id), browser = held ?? runtime?.browser
        var value: [String: Any] = ["tabID": id.uuidString, "itemExists": store.item(id) != nil,
            "pinned": store.isPinned(id), "referrerID": store.item(id)?.tab?.referrerID?.uuidString ?? "nil",
            "backCapability": main.canNavigateBack(for: id), "selectedID": store.selectedTabID?.uuidString ?? "nil",
            "spaceID": store.spaceID(ofItem: id)?.uuidString ?? "nil",
            "logicalProfileID": runtime?.profileID.uuidString ?? "nil", "engineProfileID": runtime?.engineProfileID.uuidString ?? "nil",
            "authenticationUnlocked": runtime?.linkAuthenticationLock.isUnlocked ?? false,
            "modelURL": store.item(id)?.tab?.url ?? "nil", "savedURL": store.item(id)?.tab?.savedURL ?? "nil"]
        if let browser {
            value["browser"] = ["identity": String(describing: ObjectIdentifier(browser)), "closed": browser.isClosed,
                "created": browser.isCreated, "canGoBack": browser.canGoBack, "canGoForward": browser.canGoForward,
                "currentURL": browser.currentURL, "visibleURL": browser.visibleURL ?? "nil",
                "cachePath": browser.profileCachePath, "hostWindow": browser.hostWindow?.windowNumber ?? -1]
            value["dom"] = await evaluate(browser, "({url:location.href,ready:document.readyState,length:history.length,cookie:document.cookie,marker:window.__linkLifecycleMarker||null,userActivation:navigator.userActivation.hasBeenActive,documentID:typeof documentID==='string'?documentID:null,timeOrigin:performance.timeOrigin})")
            value["navigationEntries"] = await cdp(browser, "Page.getNavigationHistory")
        }
        return value
    }
    func ready(_ browser: CrackBrowser?, at target: String) async -> Bool {
        guard let browser else { return false }
        let deadline = ProcessInfo.processInfo.systemUptime + 12
        while ProcessInfo.processInfo.systemUptime < deadline {
            if browser.isClosed { return false }
            if browser.isCreated && !browser.isLoading {
                let result = await evaluate(browser, "({url:location.href,ready:document.readyState})")
                if let document = result["value"] as? [String: Any], document["url"] as? String == target,
                   document["ready"] as? String == "complete" { return true }
            }
            await pause()
        }
        return false
    }
    func source(_ label: String, pinned: Bool = false) async -> (UUID, CrackBrowser)? {
        let target = url("/source", label)
        let item = store.createTab(url: target, title: "Lifecycle " + label, pinned: pinned)
        main.refresh()
        let browser = main.browsers.ensureRuntime(for: item.id)?.browser
        let loaded = await ready(browser, at: target)
        check(loaded, label + ": real source DOM loads", ["source": await snapshot(item.id, browser: browser)])
        guard loaded, let browser else { return nil }
        _ = await evaluate(browser, "window.__linkLifecycleMarker=" + quoted(label) + ";true")
        return (item.id, browser)
    }
    func child(_ sourceID: UUID, _ source: CrackBrowser, label: String, background: Bool = false,
               path: String = "/image.svg") async -> (UUID, CrackBrowser)? {
        let before = Set(store.allTabs().map(\.id)), target = url(path, label)
        // Production delegate entry, not a hand-built model/formula. This is
        // explicitly programmatic and does not validate physical click routing.
        main.browsers.browser(source, requestsNewTabWithURL: target, inBackground: background)
        main.refresh()
        let created = store.allTabs().filter { !before.contains($0.id) }
        guard created.count == 1, let item = created.first,
              let browser = main.browsers.runtime(for: item.id)?.browser else {
            check(false, label + ": production child creation returns one live browser", ["model": model()]); return nil
        }
        let loaded = await ready(browser, at: target)
        check(loaded && store.item(item.id)?.tab?.referrerID == sourceID, label + ": production child has real DOM and actual source referrer",
              ["entry": "BrowserManager.requestsNewTabWithURL programmatic delegate", "child": await snapshot(item.id)])
        return loaded ? (item.id, browser) : nil
    }

    func run() async {
        save()
        let authorized = await until(180) {
            guard let data = try? Data(contentsOf: self.readyFile),
                  let proof = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  proof["runID"] as? String == self.runID,
                  (proof["pid"] as? NSNumber)?.int32Value == ProcessInfo.processInfo.processIdentifier,
                  (proof["mainWindowNumber"] as? NSNumber)?.intValue == self.main.window?.windowNumber,
                  proof["verifiedForeground"] as? Bool == true, NSApp.isActive else { return false }
            var key = NSApp.keyWindow
            while let window = key {
                if window === self.main.window { self.readyProof = proof; return true }
                key = window.parent
            }
            return false
        }
        guard authorized else {
            row("unresolved", "External foreground/window verification ready gate", ["reason": "No matching ready proof plus active own window within 180 seconds"])
            enter("ready-timeout"); save(complete: true)
            if env["CRACK_LINK_LIFECYCLE_LAB_QUIT"] == "1" { NSApp.terminate(nil) }
            return
        }
        check(true, "External foreground/window verification ready gate", readyProof)
        store.settings.autoArchiveEnabled = false
        if !["beforeunload", "beforeunload-source-deleted"].contains(env["CRACK_LINK_LIFECYCLE_LAB_CASE"] ?? "") {
            await actualBackAndReferrer()
            await ordering()
            await deletedSource()
            await pinnedChild()
            await movedChild()
            await nativeClone()
        }
        await beforeUnload()
        enter("complete"); save(complete: true)
        if env["CRACK_LINK_LIFECYCLE_LAB_QUIT"] == "1" { NSApp.terminate(nil) }
    }

    func actualBackAndReferrer() async {
        enter("actual-back-then-source-return")
        guard let (parentID, parent) = await source("back-priority"),
              let (childID, browser) = await child(parentID, parent, label: "back-priority") else { return }
        let firstURL = browser.currentURL, landing = url("/landing", "back-priority-second-entry")
        let initial = await snapshot(childID)
        guard !browser.canGoBack else { check(false, "Initial child fixture has no earlier engine entry", initial); return }
        browser.loadURL(landing)
        let loaded = await ready(browser, at: landing)
        check(loaded && browser.canGoBack, "Child obtains genuine engine Back history", ["initial": initial, "afterLoad": await snapshot(childID)])
        guard loaded && browser.canGoBack else { return }
        let archiveCount = store.archive.count
        main.navigateBack(for: childID)
        let returned = await ready(browser, at: firstURL)
        check(returned && store.item(childID) != nil && !browser.isClosed && store.selectedTabID == childID && store.archive.count == archiveCount,
              "Actual CEF Back wins over source-close fallback", ["child": await snapshot(childID), "source": await snapshot(parentID)])
        guard returned && !browser.canGoBack else { row("unresolved", "Terminal child Back precondition", ["child": await snapshot(childID)]); return }
        main.navigateBack(for: childID)
        let closed = await until { browser.isClosed && self.store.item(childID) == nil }
        let archived = store.archive.first { $0.item.id == childID }
        check(closed && store.selectedTabID == parentID && archived?.item.tab?.referrerID == parentID,
              "Terminal Back closes actual child, selects source, and archives source lineage",
              ["child": await snapshot(childID, browser: browser), "source": await snapshot(parentID), "model": model()])
    }

    func ordering() async {
        enter("repeated-and-nested-source-order")
        guard let (p, source) = await self.source("ordering"),
              let (a, ab) = await child(p, source, label: "ordering-a"),
              let (b, _) = await child(p, source, label: "ordering-repeat", background: true),
              let (n, _) = await child(a, ab, label: "ordering-nested", background: true),
              let (c, _) = await child(p, source, label: "ordering-repeat", background: true) else { return }
        let expected = [p, a, n, b, c]
        let today = store.item(store.focusedSpace.todayContainerID)?.children ?? []
        let actual = today.firstIndex(of: p).map { Array(today.dropFirst($0).prefix(expected.count)) } ?? []
        check(actual == expected && Set(today).count == today.count
              && b != c && store.item(b)?.tab?.url == store.item(c)?.tab?.url && store.selectedTabID == a,
              "Repeated URLs and nested source children retain contiguous identity-based insertion order",
              ["expected": expected.map(\.uuidString), "actualContiguousSlice": actual.map(\.uuidString),
               "completeTodayOrder": today.map(\.uuidString), "model": model(), "nested": await snapshot(n)])
    }

    func deletedSource() async {
        enter("deleted-source")
        guard let (p, source) = await self.source("source-deletion"),
              let (c, browser) = await child(p, source, label: "source-deletion") else { return }
        main.closeTab(p); main.refresh()
        let sourceClosed = await until { source.isClosed && self.store.item(p) == nil }
        let before = await snapshot(c)
        main.navigateBack(for: c); await pause(0.2)
        check(sourceClosed && store.item(p) == nil && store.item(c)?.tab?.referrerID == p && !main.canNavigateBack(for: c)
              && !browser.isClosed && store.item(c) != nil && !store.archive.contains { $0.item.id == c },
              "Deleted source disables terminal Back without closing the surviving child",
              ["beforeBack": before, "afterBack": await snapshot(c), "deletedSource": await snapshot(p, browser: source), "model": model()])
    }

    func pinnedChild() async {
        enter("child-pin-and-unpin")
        guard let (p, source) = await self.source("pin-cycle"),
              let (c, browser) = await child(p, source, label: "pin-cycle") else { return }
        store.pinTab(c); main.refresh()
        let pinned = await snapshot(c)
        check(store.isPinned(c) && store.item(c)?.tab?.referrerID == p && !main.canNavigateBack(for: c)
              && main.browsers.runtime(for: c)?.browser === browser,
              "Pin keeps source metadata and live browser while disabling terminal source Back", pinned)
        store.unpinTab(c); main.refresh()
        check(!store.isPinned(c) && main.canNavigateBack(for: c) && main.browsers.runtime(for: c)?.browser === browser,
              "Unpin restores source Back on the same live CEF browser", ["child": await snapshot(c)])
        main.navigateBack(for: c)
        let closed = await until { browser.isClosed && self.store.item(c) == nil }
        check(closed && store.selectedTabID == p && store.archive.contains { $0.item.id == c },
              "Unpinned child terminal Back returns and archives", ["child": await snapshot(c, browser: browser), "model": model()])
    }

    func movedChild() async {
        enter("child-same-profile-cross-space-move")
        guard let (p, source) = await self.source("move-space"),
              let (c, browser) = await child(p, source, label: "move-space") else { return }
        let sourceSpace = store.focusedSpaceID
        let destination = store.createSpace(title: "Lifecycle same Profile", emoji: "", focus: false, profileID: store.profileID(for: c))
        store.moveTab(c, toSpace: destination.id); store.focusSpace(destination.id); store.selectTab(c); main.refresh()
        check(store.spaceID(ofItem: c) == destination.id && store.item(c)?.tab?.referrerID == p
              && main.browsers.runtime(for: c)?.browser === browser && main.canNavigateBack(for: c),
              "Same-Profile Space move retains actual browser and source capability", ["child": await snapshot(c), "model": model()])
        main.navigateBack(for: c)
        let closed = await until { browser.isClosed && self.store.item(c) == nil }
        check(closed && store.selectedTabID == p && store.focusedSpaceID == sourceSpace,
              "Moved child Back returns to the actual source Space", ["child": await snapshot(c, browser: browser), "source": await snapshot(p), "model": model()])
    }

    func nativeClone() async {
        enter("native-clone-capability")
        guard let (p, browser) = await source("native-clone", pinned: true) else { return }
        let capability = await cdp(browser, "CrackHistory.capabilities")
        guard let value = capability["value"] as? [String: Any], (value["webContentsClone"] as? NSNumber)?.intValue == 1 else {
            row("unresolved", "Required native engine history clone", ["reason": "Matched WebContents clone capability unavailable; no URL-only substitute attempted", "capability": capability]); return
        }
        enter("native-clone-cross-logical-profile")
        let a = browser.currentURL, b = url("/landing", "native-clone-b", alternateHost: true), c = url("/source", "native-clone-c")
        let cookieName = "crack_lifecycle_" + runID.replacingOccurrences(of: "-", with: "")
        _ = await evaluate(browser, "document.cookie=" + quoted(cookieName + "=source; Path=/; SameSite=Lax") + ";({cookie:document.cookie})")
        browser.loadURL(b); let atB = await ready(browser, at: b)
        browser.loadURL(c); let atC = await ready(browser, at: c)
        guard atB && atC else { check(false, "Clone source A→B→C commits", ["source": await snapshot(p)]); return }
        let sourceSpaceID = store.focusedSpaceID
        let targetProfile = store.createProfile(name: "Lifecycle clone logical target")
        let targetSpace = store.createSpace(title: "Lifecycle clone target", emoji: "", focus: false, profileID: targetProfile.id)
        let fresh = store.createTab(url: a, title: "Independent target context", in: targetSpace.id, select: false)
        let freshBrowser = main.browsers.ensureRuntime(for: fresh.id)?.browser
        let freshReady = await ready(freshBrowser, at: a)
        let freshCookie = await evaluate(freshBrowser, "({cookie:document.cookie})")
        let cookieValue = (freshCookie["value"] as? [String: Any])?["cookie"] as? String
        let cookieReadSucceeded = freshCookie["completed"] as? Bool == true && freshCookie["error"] is NSNull && cookieValue != nil
        check(freshReady && cookieReadSucceeded && cookieValue?.contains(cookieName + "=source") == false,
              "Fresh destination Profile context does not inherit source cookie", ["fresh": await snapshot(fresh.id), "cookie": freshCookie])
        let routes = store.settings.linkRoutes
        let historyRoute = LinkRoute(match: .equals, text: b, destination: .space(targetSpace.id))
        // Detect an engine-owned clone initial reload accidentally entering
        // product ATC after adoption. The explicit history target is B; an
        // unowned C load would instead route back to the source logical Profile.
        store.settings.linkRoutes = [LinkRoute(match: .equals, text: c, destination: .space(sourceSpaceID)), historyRoute]
        defer { store.settings.linkRoutes = routes }
        let sourceBefore = await snapshot(p), beforeHistory = await cdp(browser, "Page.getNavigationHistory")
        let ids = Set(store.allTabs().map(\.id))
        main.navigateBack(for: p)
        let created = await until(15) { self.store.allTabs().contains { !ids.contains($0.id) } }
        guard created, let cloneItem = store.allTabs().first(where: { !ids.contains($0.id) }),
              let clone = main.browsers.runtime(for: cloneItem.id)?.browser else {
            check(false, "Native history route creates a real cloned tab", ["before": sourceBefore, "after": await snapshot(p), "capability": capability]); return
        }
        let cloneReady = await ready(clone, at: b), sourceAfter = await snapshot(p)
        let newlyCreatedIDs = store.allTabs().filter { !ids.contains($0.id) }.map(\.id)
        check(newlyCreatedIDs == [cloneItem.id], "Clone initial engine load does not create an additional ATC-routed tab",
              ["createdIDs": newlyCreatedIDs.map(\.uuidString), "clone": await snapshot(cloneItem.id)])
        store.settings.linkRoutes = [historyRoute]
        let cloneHistory = await cdp(clone, "Page.getNavigationHistory"), afterHistory = await cdp(browser, "Page.getNavigationHistory")
        let originalBefore = beforeHistory["value"] as? [String: Any], originalAfter = afterHistory["value"] as? [String: Any]
        let copyHistory = cloneHistory["value"] as? [String: Any]
        let originalEntries = (originalBefore?["entries"] as? [[String: Any]])?.map { $0["url"] as? String }
        let originalAfterEntries = (originalAfter?["entries"] as? [[String: Any]])?.map { $0["url"] as? String }
        let copiedEntries = (copyHistory?["entries"] as? [[String: Any]])?.map { $0["url"] as? String }
        let sourceFullEntriesUnchanged: Bool
        if let before = originalBefore?["entries"] as? NSArray,
           let after = originalAfter?["entries"] as? NSArray {
            sourceFullEntriesUnchanged = before.isEqual(after)
        } else {
            sourceFullEntriesUnchanged = false
        }
        let originalIndex = (originalBefore?["currentIndex"] as? NSNumber)?.intValue
        let afterIndex = (originalAfter?["currentIndex"] as? NSNumber)?.intValue
        let cloneIndex = (copyHistory?["currentIndex"] as? NSNumber)?.intValue
        let runtime = main.browsers.runtime(for: cloneItem.id)
        check(cloneReady && browser.currentURL == c && originalIndex != nil && afterIndex == originalIndex
              && cloneIndex == originalIndex.map { $0 - 1 }
              && originalEntries == [a, b, c] && originalEntries == originalAfterEntries && sourceFullEntriesUnchanged
              && originalEntries == copiedEntries && clone.canGoBack && clone.canGoForward,
              "Native clone preserves full A/B/C history and moves only the new clone to B",
              ["sourceBefore": sourceBefore, "sourceAfter": sourceAfter, "clone": await snapshot(cloneItem.id), "sourceHistoryBefore": beforeHistory, "sourceHistoryAfter": afterHistory, "cloneHistory": cloneHistory])
        check(runtime?.profileID == targetProfile.id && runtime?.engineProfileID == main.browsers.runtime(for: p)?.engineProfileID
              && clone.profileCachePath == browser.profileCachePath && store.item(cloneItem.id)?.tab?.referrerID == p,
              "Native clone separates destination logical Profile from preserved source actual context", ["clone": await snapshot(cloneItem.id)])
        main.navigateBack(for: cloneItem.id)
        let atA = await ready(clone, at: a), cookie = await evaluate(clone, "({cookie:document.cookie})")
        check(atA && (((cookie["value"] as? [String: Any])?["cookie"] as? String ?? "").contains(cookieName + "=source")),
              "Clone own Back reaches A with the source actual-context cookie", ["clone": await snapshot(cloneItem.id), "cookie": cookie])
        main.navigateBack(for: cloneItem.id)
        let terminalClose = await until { clone.isClosed && self.store.item(cloneItem.id) == nil }
        let returnedSource = await snapshot(p)
        let beforeDocument = (sourceBefore["dom"] as? [String: Any])?["value"] as? [String: Any]
        let returnedDocument = (returnedSource["dom"] as? [String: Any])?["value"] as? [String: Any]
        let beforeOrigin = beforeDocument?["timeOrigin"] as? Double
        let returnedOrigin = returnedDocument?["timeOrigin"] as? Double
        check(terminalClose && store.selectedTabID == p && main.browsers.runtime(for: p)?.browser === browser
              && browser.currentURL == c && beforeOrigin != nil && beforeOrigin == returnedOrigin
              && store.archive.contains { $0.item.id == cloneItem.id && $0.item.tab?.referrerID == p },
              "Exhausted native clone Back closes and archives clone, returning the original unchanged C document",
              ["sourceBefore": sourceBefore, "sourceReturned": returnedSource, "clone": await snapshot(cloneItem.id, browser: clone), "model": model()])
    }

    func beforeUnload() async {
        guard env["CRACK_LINK_LIFECYCLE_LAB_BEFOREUNLOAD"] == "1" else {
            if ["beforeunload", "beforeunload-source-deleted"].contains(env["CRACK_LINK_LIFECYCLE_LAB_CASE"] ?? "") {
                row("unresolved", "Requested beforeunload case is enabled", ["reason": "Single beforeunload case requires BEFOREUNLOAD=1"]); return
            }
            row("unverified", "Optional beforeunload cancel/accept", ["reason": "No genuine document activation requested; programmatic evaluation is not user activation"], required: false); return
        }
        let deletesSource = env["CRACK_LINK_LIFECYCLE_LAB_CASE"] == "beforeunload-source-deleted"
        let label = deletesSource ? "beforeunload-source-deleted" : "beforeunload"
        guard let (p, source) = await self.source(label),
              let (c, browser) = await child(p, source, label: label, path: "/landing") else { return }
        guard !browser.canGoBack else {
            row("unresolved", "Beforeunload terminal-source Back fixture", ["reason": "Unexpected own engine Back entry", "child": await snapshot(c)]); return
        }
        let button = "(() => { const baselineActivated=navigator.userActivation.hasBeenActive; const token=\(quoted(runID)); const e=document.createElement('button'); e.id='crack-lifecycle-activate'; e.textContent='Activate lifecycle beforeunload test'; e.style='position:fixed;left:20px;top:20px;z-index:2147483647;padding:20px'; window.__crackLifecycleActivation=null; e.addEventListener('click',event=>{window.__crackLifecycleActivation={runID:token,targetID:event.currentTarget.id,trusted:event.isTrusted,at:Date.now(),url:location.href};}); document.documentElement.append(e); const r=e.getBoundingClientRect(); return {x:r.x+r.width/2,y:r.y+r.height/2,width:innerWidth,height:innerHeight,url:location.href,baselineActivated,activationToken:token}; })()"
        let geometry = await evaluate(browser, button)
        guard let point = geometry["value"] as? [String: Any], let x = point["x"] as? Double,
              let y = point["y"] as? Double, let width = point["width"] as? Double,
              let height = point["height"] as? Double, width > 0, height > 0,
              let page = browser.hostWindow, let window = main.window else {
            row("unresolved", "Beforeunload activation target geometry", ["observation": geometry]); return
        }
        let relative: [String: CGFloat] = ["x": page.frame.minX - window.frame.minX + CGFloat(x / width) * page.frame.width,
            "y": window.frame.maxY - page.frame.maxY + CGFloat(y / height) * page.frame.height]
        guard point["baselineActivated"] as? Bool == false else {
            row("unresolved", "Beforeunload false activation baseline", ["observation": geometry]); return
        }
        enter("beforeunload-awaiting-real-document-activation", ["tabID": c.uuidString, "hostWindow": browser.hostWindow?.windowNumber ?? -1,
            "activationPointInMain": relative, "activationDocument": point,
            "instruction": "Operator must genuinely click the Activate lifecycle beforeunload test button; the lab injects no input."])
        // Bounded operator/transport allowance, not an Arc interaction constant.
        let deadline = ProcessInfo.processInfo.systemUptime + 180
        var activated = false
        var activationProof: [String: Any] = [:]
        while ProcessInfo.processInfo.systemUptime < deadline {
            let proof = await evaluate(browser, "({activated:navigator.userActivation.hasBeenActive,click:window.__crackLifecycleActivation})")
            let value = proof["value"] as? [String: Any]
            let click = value?["click"] as? [String: Any]
            activated = value?["activated"] as? Bool == true && click?["runID"] as? String == runID
                && click?["targetID"] as? String == "crack-lifecycle-activate" && click?["trusted"] as? Bool == true
            if activated { activationProof = proof }
            if activated { break }; await pause(0.25)
        }
        guard activated else { row("unresolved", "Requested beforeunload genuine activation", ["reason": "No real document activation observed", "child": await snapshot(c)]); return }
        check(true, "Genuine target click activates beforeunload document", ["baseline": point, "activation": activationProof])
        _ = await evaluate(browser, "window.onbeforeunload=(event)=>{event.preventDefault();event.returnValue='';return '';};true")
        let beforeIDs = Set(store.allTabs().map(\.id)), beforeArchiveIDs = Set(store.archive.map(\.id))
        let sourceBeforeClose = await snapshot(p), childBeforeClose = await snapshot(c)
        func documentIdentity(_ value: [String: Any]) -> (String, Double)? {
            guard let dom = value["dom"] as? [String: Any], dom["completed"] as? Bool == true,
                  dom["error"] is NSNull, let document = dom["value"] as? [String: Any],
                  let id = document["documentID"] as? String, !id.isEmpty,
                  let origin = document["timeOrigin"] as? Double else { return nil }
            return (id, origin)
        }
        let sourceDocument = documentIdentity(sourceBeforeClose), childDocument = documentIdentity(childBeforeClose)
        check(sourceDocument != nil && childDocument != nil,
              "Beforeunload source and child have valid original document identities",
              ["source": sourceBeforeClose, "child": childBeforeClose])
        enter("beforeunload-cancel")
        main.navigateBack(for: c)
        let prompt = await until { self.main.testingBeforeUnloadAlert != nil }
        guard prompt, let alert = main.testingBeforeUnloadAlert, let cancel = alert.buttons.first else {
            check(false, "Actual CEF requests beforeunload confirmation after genuine activation", ["child": await snapshot(c)]); return
        }
        check(true, "Actual CEF requests beforeunload confirmation after genuine activation")
        if deletesSource {
            enter("beforeunload-delete-source-while-pending")
            main.closeTab(p)
            let sourceClosed = await until { source.isClosed && self.store.item(p) == nil }
            check(sourceClosed && main.testingBeforeUnloadAlert === alert
                  && main.testingPendingReferrerBackIDs.contains(c) && !browser.isClosed
                  && store.item(c)?.tab?.referrerID == p && !main.canNavigateBack(for: c)
                  && main.browsers.runtime(for: c)?.browser === browser
                  && Set(store.allTabs().map(\.id)) == beforeIDs.subtracting([p]),
                  "Deleting source while real beforeunload waits preserves the pending child close",
                  ["source": await snapshot(p, browser: source), "child": await snapshot(c)])
            guard sourceClosed, alert.buttons.count == 2 else { cancel.performClick(nil); return }
            enter("beforeunload-accept-after-source-deletion")
            alert.buttons[1].performClick(nil)
            let closed = await until { browser.isClosed && self.store.item(c) == nil }
            let archived = store.archive.filter { $0.item.id == c }
            let validSelection = store.selectedTabID.map { store.item($0) != nil } ?? true
            check(closed && store.item(p) == nil && source.isClosed
                  && main.browsers.runtime(for: c) == nil && !main.testingPendingReferrerBackIDs.contains(c)
                  && archived.count == 1 && archived.first?.item.tab?.referrerID == p
                  && archived.first?.reason == .manual && validSelection
                  && Set(store.allTabs().map(\.id)) == beforeIDs.subtracting([p, c]),
                  "Real CEF beforeunload Leave commits child close after source deletion",
                  ["responseTransport": "NSAlert button.performClick; no physical response claimed",
                   "selectionBoundary": "Existing CEF model consistency repair; no native neighbor choice asserted",
                   "source": await snapshot(p, browser: source), "child": await snapshot(c, browser: browser), "model": model()])
            return
        }
        cancel.performClick(nil)
        let cancelled = await until { self.main.testingBeforeUnloadAlert == nil && !self.main.testingPendingReferrerBackIDs.contains(c) }
        let sourceAfterCancel = await snapshot(p), childAfterCancel = await snapshot(c)
        let sourceRetained = sourceDocument.map { before in documentIdentity(sourceAfterCancel).map { $0 == before } ?? false } ?? false
        let childRetained = childDocument.map { before in documentIdentity(childAfterCancel).map { $0 == before } ?? false } ?? false
        check(cancelled && store.item(p) != nil && !source.isClosed
              && main.browsers.runtime(for: p)?.browser === source && sourceRetained
              && store.item(c) != nil && !browser.isClosed && main.browsers.runtime(for: c)?.browser === browser && childRetained
              && store.item(c)?.tab?.referrerID == p && store.selectedTabID == c
              && Set(store.allTabs().map(\.id)) == beforeIDs && Set(store.archive.map(\.id)) == beforeArchiveIDs,
              "Real CEF beforeunload Cancel retains child and source metadata",
              ["responseTransport": "NSAlert button.performClick; no physical response claimed",
               "sourceBefore": sourceBeforeClose, "sourceAfter": sourceAfterCancel,
               "childBefore": childBeforeClose, "childAfter": childAfterCancel])
        enter("beforeunload-accept")
        main.navigateBack(for: c)
        let repeated = await until { self.main.testingBeforeUnloadAlert?.buttons.count == 2 }
        guard repeated, let buttons = main.testingBeforeUnloadAlert?.buttons, buttons.count == 2 else {
            check(false, "Beforeunload can be requested again after Cancel"); return
        }
        buttons[1].performClick(nil)
        let closed = await until { browser.isClosed && self.store.item(c) == nil }
        check(closed && store.selectedTabID == p && store.archive.contains { $0.item.id == c },
              "Real CEF beforeunload Leave closes child, archives and returns source", ["responseTransport": "NSAlert button.performClick; no physical response claimed", "child": await snapshot(c, browser: browser), "model": model()])
    }
}
#endif
