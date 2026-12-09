#if CRACK_SIDEBAR_LAB
import AppKit
import CrackCEF

/// Isolated, programmatic owner acceptance with real CEF documents/history.
/// The external operator verifies foreground/stacking and supplies readiness;
/// this helper generates no mouse or keyboard input.
@MainActor enum LittleLinkNavigationLifecycleLab {
    static func run(main: MainWindowController) async {
        let env = ProcessInfo.processInfo.environment
        guard let directory = env["CRACK_DATA_DIR"],
              URL(fileURLWithPath: directory).lastPathComponent.hasPrefix("crack-links-"),
              let output = env["CRACK_LITTLE_LINK_LAB_OUTPUT"],
              let ready = env["CRACK_LITTLE_LINK_LAB_READY_FILE"],
              let base = URL(string: env["CRACK_LITTLE_LINK_LAB_BASE_URL"] ?? "http://127.0.0.1:8791/"),
              base.scheme == "http", ["127.0.0.1", "localhost"].contains(base.host ?? ""),
              base.user == nil, base.password == nil, !main.isIncognito else { return }
        await LittleLinkLifecycleSession(main: main, output: output, ready: ready, base: base, env: env).run()
    }
}

@MainActor private final class LittleLinkLifecycleSession {
    let main: MainWindowController
    let output: URL, readyFile: URL, base: URL
    let env: [String: String]
    let runID = UUID().uuidString
    var little: LittleCrackWindowController?
    var rows: [[String: Any]] = []
    var stage = "initializing-little-owner"
    var readyProof: [String: Any] = [:]
    var store: SidebarStore { main.store }

    init(main: MainWindowController, output: String, ready: String, base: URL, env: [String: String]) {
        self.main = main; self.output = URL(fileURLWithPath: output)
        readyFile = URL(fileURLWithPath: ready); self.base = base; self.env = env
    }

    func save(complete: Bool = false) {
        let required = rows.filter { $0["required"] as? Bool == true }
        let value: [String: Any] = [
            "kind": "programmatic Little local-owner acceptance with live CEF DOM and NavigationEntries",
            "physicalClicks": false, "globalInputInjection": false,
            "complete": complete, "stage": stage, "runID": runID,
            "pid": ProcessInfo.processInfo.processIdentifier,
            "mainWindowNumber": main.window?.windowNumber ?? -1,
            "littleWindowNumber": little?.window?.windowNumber ?? -1,
            "readyFile": readyFile.path, "readyProof": readyProof,
            "readyFileContract": ["pid": ProcessInfo.processInfo.processIdentifier,
                "mainWindowNumber": main.window?.windowNumber ?? -1,
                "littleWindowNumber": little?.window?.windowNumber ?? -1,
                "runID": runID, "verifiedForeground": true],
            "appActive": NSApp.isActive, "keyWindowNumber": NSApp.keyWindow?.windowNumber ?? -1,
            "passed": complete && !required.isEmpty && required.allSatisfy { $0["status"] as? String == "passed" },
            "checks": rows, "localModel": model(),
            "mainTabIDs": store.allTabs().map { $0.id.uuidString },
        ]
        do {
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
                .write(to: output, options: .atomic)
        } catch { NSLog("Crack Little link lab could not save: %@", String(describing: error)) }
    }
    func row(_ status: String, _ name: String, _ details: [String: Any] = [:], required: Bool = true) {
        rows.append(["name": name, "status": status, "required": required, "details": details]); save()
    }
    func check(_ condition: Bool, _ name: String, _ details: [String: Any] = [:]) {
        row(condition ? "passed" : "failed", name, details)
    }
    func enter(_ name: String) { stage = name; save() }
    func pause() async { try? await Task.sleep(nanoseconds: 50_000_000) }
    func until(_ seconds: Double = 12, _ predicate: () -> Bool) async -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while !predicate(), ProcessInfo.processInfo.systemUptime < end { await pause() }
        return predicate()
    }
    func quoted(_ value: String) -> String { String(data: try! JSONEncoder().encode(value), encoding: .utf8)! }
    func url(_ path: String, _ label: String) -> String {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        parts.path = path; parts.queryItems = [.init(name: "lab", value: runID), .init(name: "case", value: label)]
        return parts.url!.absoluteString
    }
    func cdp(_ browser: CrackBrowser?, _ method: String, params: String = "{}") async -> [String: Any] {
        guard let browser, !browser.isClosed else { return ["completed": false, "error": "no live browser"] }
        var raw: String?, error: String?, done = false
        browser.sendOneShotDevToolsMethod(method, params: params) { value, failure in raw = value; error = failure; done = true }
        let completed = await until(8) { done }
        let parsed = raw.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONSerialization.jsonObject(with: $0) }
        return ["completed": completed, "value": parsed ?? NSNull(), "raw": raw ?? NSNull(), "error": error ?? NSNull()]
    }
    func evaluate(_ browser: CrackBrowser?, _ script: String) async -> [String: Any] {
        let params: [String: Any] = ["expression": script, "returnByValue": true,
            "awaitPromise": true, "userGesture": false, "timeout": 8000]
        let response = await cdp(browser, "Runtime.evaluate",
            params: String(data: try! JSONSerialization.data(withJSONObject: params), encoding: .utf8)!)
        let body = response["value"] as? [String: Any], remote = body?["result"] as? [String: Any]
        return ["completed": response["completed"] ?? false, "value": remote?["value"] ?? NSNull(),
            "error": body?["exceptionDetails"] ?? response["error"] ?? NSNull(), "userGesture": false]
    }
    func successful(_ result: [String: Any]) -> Bool {
        result["completed"] as? Bool == true && result["error"] is NSNull
    }
    func ready(_ browser: CrackBrowser?, at target: String) async -> Bool {
        guard let browser else { return false }
        let end = ProcessInfo.processInfo.systemUptime + 12
        while ProcessInfo.processInfo.systemUptime < end {
            if browser.isClosed { return false }
            if browser.isCreated && !browser.isLoading {
                let value = await evaluate(browser, "({url:location.href,ready:document.readyState})")
                if successful(value), let document = value["value"] as? [String: Any],
                   document["url"] as? String == target, document["ready"] as? String == "complete" { return true }
            }
            await pause()
        }
        return false
    }
    func model() -> [String: Any] {
        guard let little else { return [:] }
        let local = little.localSidebar
        return ["spaceID": little.routingSpace.id.uuidString, "profileID": little.profileID.uuidString,
            "engineProfileID": little.engineProfileID.uuidString,
            "selectedID": local.selectedTabID?.uuidString ?? "nil",
            "liveIDs": little.testingLocalContentIDs.map(\.uuidString).sorted(),
            "todayOrder": local.item(local.focusedSpace.todayContainerID)?.children.map(\.uuidString) ?? [],
            "tabs": local.allTabs().map { item in
                ["id": item.id.uuidString, "url": item.tab?.url ?? "", "referrerID": item.tab?.referrerID?.uuidString ?? "nil",
                 "parentID": item.parentID?.uuidString ?? "nil"] as [String: Any]
            }]
    }
    func snapshot(_ id: UUID, _ browser: CrackBrowser) async -> [String: Any] {
        ["id": id.uuidString, "browserIdentity": String(describing: ObjectIdentifier(browser)),
         "closed": browser.isClosed, "created": browser.isCreated, "currentURL": browser.currentURL,
         "visibleURL": browser.visibleURL ?? "nil", "canGoBack": browser.canGoBack, "canGoForward": browser.canGoForward,
         "cachePath": browser.profileCachePath, "hostWindowNumber": browser.hostWindow?.windowNumber ?? -1,
         "dom": await evaluate(browser, "({url:location.href,ready:document.readyState,marker:window.__littleLinkMarker||null,cookie:document.cookie})"),
         "history": await cdp(browser, "Page.getNavigationHistory")]
    }

    func run() async {
        let mainIDs = Set(store.allTabs().map(\.id))
        let target = url("/source", "little-source")
        little = main.app.makeLittleWindow(url: target, ownerStore: store, profileID: store.focusedProfileID)
        little?.show()
        enter("waiting-for-little-foreground-ready-file")
        let authorized = await until(180) {
            guard let data = try? Data(contentsOf: self.readyFile),
                  let proof = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  proof["runID"] as? String == self.runID,
                  (proof["pid"] as? NSNumber)?.int32Value == ProcessInfo.processInfo.processIdentifier,
                  (proof["mainWindowNumber"] as? NSNumber)?.intValue == self.main.window?.windowNumber,
                  (proof["littleWindowNumber"] as? NSNumber)?.intValue == self.little?.window?.windowNumber,
                  proof["verifiedForeground"] as? Bool == true, NSApp.isActive else { return false }
            var key = NSApp.keyWindow
            while let window = key {
                if window === self.little?.window { self.readyProof = proof; return true }
                key = window.parent
            }
            return false
        }
        guard authorized, let little, let source = little.browser, let sourceID = little.localSourceID else {
            row("unresolved", "External Little foreground/window verification gate", ["reason": "No matching ready proof plus active Little window within 180 seconds"])
            finish(); return
        }
        check(true, "External Little foreground/window verification gate", readyProof)
        let loaded = await ready(source, at: target)
        check(loaded && little.localSidebar.rootContainer(of: sourceID) == .today(spaceID: little.routingSpace.id)
              && store.item(sourceID) == nil && store.space(little.routingSpace.id) == nil,
              "Initial Little URL has a real local Today SID and isolated synthetic Space", ["source": await snapshot(sourceID, source)])
        guard loaded else { finish(); return }
        let marker = await evaluate(source, "window.__littleLinkMarker=" + quoted(runID) + ";({marker:window.__littleLinkMarker})")
        check(successful(marker) && (marker["value"] as? [String: Any])?["marker"] as? String == runID,
              "Retained source DOM marker is installed without renderer activation", marker)
        await childAndBack(little, sourceID: sourceID, source: source)
        await nativeHistory(little, sourceID: sourceID, source: source)
        check(Set(store.allTabs().map(\.id)) == mainIDs, "Little owner operations never fabricate a regular sidebar tab", model())
        finish()
    }

    func childAndBack(_ little: LittleCrackWindowController, sourceID: UUID, source: CrackBrowser) async {
        enter("local-child-own-history-and-source-return")
        let before = little.testingLocalContentIDs, windowCount = main.app.littleWindows.count
        let target = url("/landing", "little-child")
        // A real production owner delegate entry, explicitly programmatic.
        // The separate physical matrix validates modifier/CEF callback routing.
        little.browser(source, requestsNewTabWithURL: target, inBackground: false)
        let created = little.testingLocalContentIDs.subtracting(before)
        guard created.count == 1, let childID = created.first,
              let child = little.testingLocalBrowser(for: childID) else {
            check(false, "Production Little child creation returns exactly one local live Frame", model()); return
        }
        let loaded = await ready(child, at: target)
        check(loaded && little.localSourceID == childID && main.app.littleWindows.count == windowCount
              && little.testingLocalBrowser(for: sourceID) === source
              && little.localSidebar.item(childID)?.tab?.referrerID == sourceID,
              "Foreground child uses the same Little owner and retains the exact source Frame", ["child": await snapshot(childID, child), "model": model()])
        guard loaded else { return }
        let next = url("/source", "little-child-next")
        child.loadURL(next)
        let nextReady = await ready(child, at: next)
        check(nextReady && child.canGoBack, "Child's actual Chromium history precedes source fallback", ["child": await snapshot(childID, child)])
        guard nextReady else { return }
        _ = little.handle(action: "goBack")
        let backReady = await ready(child, at: target)
        check(backReady && little.localSourceID == childID && little.testingLocalBrowser(for: childID) === child
              && !child.canGoBack && !store.archive.contains(where: { $0.id == childID }),
              "First Back moves the child controller without archiving or closing it", ["child": await snapshot(childID, child)])
        guard backReady else { return }
        _ = little.handle(action: "goBack")
        let returned = await until { little.localSourceID == sourceID && child.isClosed && !little.testingLocalContentIDs.contains(childID) }
        let sourceDOM = await evaluate(source, "({marker:window.__littleLinkMarker||null})")
        let archive = store.archive.filter { $0.id == childID }
        check(returned && little.browser === source && little.localSidebar.item(childID) == nil
              && little.localSidebar.item(sourceID) != nil && successful(sourceDOM)
              && (sourceDOM["value"] as? [String: Any])?["marker"] as? String == runID,
              "Terminal Back closes only the local child and restores the same source DOM/browser", ["source": await snapshot(sourceID, source), "childClosed": child.isClosed, "model": model()])
        check(archive.count == 1 && archive.first?.item.tab?.referrerID == sourceID
              && archive.first?.fromLittleWindow == true && archive.first?.sourceSpaceID == nil
              && archive.first?.reason == .manual,
              "Accepted terminal Back archives the exact child SID/referrer with Little provenance", ["archiveIDs": archive.map { $0.id.uuidString }])
    }

    func nativeHistory(_ little: LittleCrackWindowController, sourceID: UUID, source: CrackBrowser) async {
        enter("local-native-history-clone-unresolved")
        guard little.localSourceID == sourceID, little.browser === source, !source.isClosed else {
            row("unresolved", "Required native Little history clone", ["reason": "Retained source was not restored"]); return
        }
        let capability = await cdp(source, "CrackHistory.capabilities")
        // Pinned Chromium 156 preloads arc.net with include_subdomains. A
        // resolver MAP cannot prevent search.arc.net HTTP from upgrading to
        // HTTPS on the test port. Do not send TLS to the plain HTTP test server,
        // bypass HSTS/trust, or manufacture a source URL to force this branch.
        row("unresolved", "Required native Little history clone", [
            "reason": "The isolated HTTP fixture cannot commit the required search.arc.net source because the pinned engine preloads arc.net HSTS including subdomains. No such navigation was attempted.",
            "capability": capability, "searchSourceNavigationAttempted": false,
            "securityOrTrustOverrideApplied": false, "fakeSourceURLApplied": false,
            "separateCoverage": "Main lifecycle lab tests real native clone history with loopback URLs; this additional Little owner branch remains unresolved."
        ])
    }
    func finish() {
        stage = "complete"; save(complete: true)
        if env["CRACK_LITTLE_LINK_LAB_QUIT"] == "1" { NSApp.terminate(nil) }
    }
}
#endif
