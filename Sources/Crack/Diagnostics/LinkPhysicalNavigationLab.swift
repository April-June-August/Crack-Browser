#if CRACK_SIDEBAR_LAB
import AppKit
import CrackCEF

/// Test setup and read-only observations around external system-pointer
/// input. This helper never sends input or changes the Links preferences.
@MainActor enum LinkPhysicalNavigationLab {
    static func run(main: MainWindowController) async {
        let env = ProcessInfo.processInfo.environment
        guard Bundle.main.bundleIdentifier?.hasPrefix("local.crack.links.20261105.") == true,
              Bundle.main.object(forInfoDictionaryKey: "CRACKIsolatedDataSubdirectory") != nil,
              let output = env["CRACK_LINK_PHYSICAL_LAB_OUTPUT"],
              let control = env["CRACK_LINK_PHYSICAL_LAB_CONTROL"],
              let ready = env["CRACK_LINK_PHYSICAL_LAB_READY_FILE"] else { return }
        await PhysicalLinkSession(main: main, output: output, control: control, ready: ready).run()
    }
}

@MainActor private final class PhysicalLinkSession {
    let main: MainWindowController
    let output: URL, control: URL, ready: URL
    let runID = UUID().uuidString
    var sequence = 0
    var sourceID: UUID?
    var sourceBrowser: CrackBrowser?
    var captureSplitID: UUID?
    var captureOtherID: UUID?
    var caseID = ""
    var target = ""
    var initialIDs: Set<UUID> = []
    var ownedIDs: Set<UUID> = []
    var store: SidebarStore { main.store }

    init(main: MainWindowController, output: String, control: String, ready: String) {
        self.main = main; self.output = URL(fileURLWithPath: output)
        self.control = URL(fileURLWithPath: control); self.ready = URL(fileURLWithPath: ready)
    }
    func pause() async { try? await Task.sleep(nanoseconds: 50_000_000) }
    func save(_ stage: String, _ values: [String: Any] = [:]) {
        var result: [String: Any] = ["stage": stage, "sequence": sequence, "runID": runID,
            "pid": ProcessInfo.processInfo.processIdentifier, "mainWindowNumber": main.window?.windowNumber ?? -1,
            "mainWindowID": main.scriptID.uuidString, "caseID": caseID,
            "inputGeneratedByLab": false, "appActive": NSApp.isActive,
            "keyWindowNumber": NSApp.keyWindow?.windowNumber ?? -1,
            "settings": ["modalEnabled": store.settings.modalEnabled,
                "shiftEnabled": !store.settings.disableShiftClickToOpenLinksInModal],
            "readyFileContract": ["pid": ProcessInfo.processInfo.processIdentifier,
                "mainWindowNumber": main.window?.windowNumber ?? -1, "runID": runID, "verifiedForeground": true]]
        result.merge(values) { _, new in new }
        try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: output, options: .atomic)
    }
    func evaluate(_ browser: CrackBrowser?, _ script: String) async -> [String: Any] {
        guard let browser, !browser.isClosed else { return ["error": "no live browser"] }
        let params: [String: Any] = ["expression": script, "returnByValue": true, "userGesture": false, "timeout": 5000]
        let json = String(data: try! JSONSerialization.data(withJSONObject: params), encoding: .utf8)!
        var raw: String?, error: String?, done = false
        browser.sendOneShotDevToolsMethod("Runtime.evaluate", params: json) { value, failure in
            raw = value; error = failure; done = true
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        while !done && ProcessInfo.processInfo.systemUptime < deadline { await pause() }
        guard done, error == nil, let data = raw?.data(using: .utf8),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              body["exceptionDetails"] == nil,
              let remote = body["result"] as? [String: Any], let value = remote["value"] as? [String: Any] else {
            return ["error": error ?? raw ?? "evaluation timed out", "completed": done]
        }
        return value
    }
    func document(_ browser: CrackBrowser?) async -> [String: Any] {
        await evaluate(browser, "({url:location.href,ready:document.readyState,title:document.title,visibility:document.visibilityState,documentID:typeof documentID==='string'?documentID:null,timeOrigin:performance.timeOrigin})")
    }
    func loaded(_ browser: CrackBrowser?, url: String) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 12
        while ProcessInfo.processInfo.systemUptime < deadline {
            let state = await document(browser)
            if state["url"] as? String == url && state["ready"] as? String == "complete" { return true }
            await pause()
        }
        return false
    }
    func cleanup() async {
        main.dismissPageCapture(); main.peek?.dismissImmediately()
        for window in main.app.mainWindows where window !== main { window.window?.close() }
        for window in main.app.littleWindows { window.closeWindow() }
        for id in ownedIDs where store.item(id) != nil { store.archiveTab(id, reason: .manual) }
        ownedIDs.removeAll(); sourceID = nil; sourceBrowser = nil
        captureSplitID = nil; captureOtherID = nil
        main.refresh()
        main.window?.makeKeyAndOrderFront(nil)
        await pause()
    }
    func prepare(_ command: [String: Any]) async {
        guard let kind = command["source"] as? String, ["Favorite", "Pinned", "Today"].contains(kind),
              let link = command["link"] as? String, ["same", "cross", "same-blank", "cross-blank", "image"].contains(link),
              let name = command["caseID"] as? String,
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
              NSApp.isActive else { save("rejected-prepare"); return }
        await cleanup(); caseID = name
        let sourceURL = "http://127.0.0.1:8791/source?source=\(kind)&lab=\(runID)&case=\(caseID)"
        let parent = kind == "Favorite" ? store.focusedSpace.favoritesContainerID :
            kind == "Pinned" ? store.focusedSpace.pinnedContainerID : store.focusedSpace.todayContainerID
        let item = store.createTab(url: sourceURL, title: "Physical \(kind)", parent: parent)
        sourceID = item.id; ownedIDs.insert(item.id); main.refresh()
        let browser = main.browsers.ensureRuntime(for: item.id)?.browser
        sourceBrowser = browser
        guard await loaded(browser, url: sourceURL), let browser, let page = browser.hostWindow,
              let window = main.window else { save("source-load-failed"); return }
        target = "http://\(link.hasPrefix("cross") ? "localhost" : "127.0.0.1"):8791/\(link == "image" ? "image.svg" : "landing")?lab=\(runID)&case=\(caseID)"
        let targetJSON = String(data: try! JSONEncoder().encode(target), encoding: .utf8)!
        let point = await evaluate(browser, "(() => {const a=document.getElementById('\(link)');a.href=\(targetJSON);const r=a.getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2,width:innerWidth,height:innerHeight,href:a.href,target:a.target,documentID};})()")
        guard let x = point["x"] as? Double, let y = point["y"] as? Double,
              let width = point["width"] as? Double, let height = point["height"] as? Double,
              width > 0, height > 0 else { save("source-point-failed", ["point": point]); return }
        page.makeKey(); browser.setFocused(true)
        let relative = ["x": page.frame.minX - window.frame.minX + CGFloat(x / width) * page.frame.width,
            "y": window.frame.maxY - page.frame.maxY + CGFloat(y / height) * page.frame.height]
        initialIDs = Set(store.allTabs().map(\.id))
        save("awaiting-physical-click", ["point": relative, "source": kind, "link": link,
            "sourceID": item.id.uuidString, "sourceURL": sourceURL, "targetURL": target,
            "sourceDocument": await document(browser), "anchor": point,
            "sourceHostWindowNumber": page.windowNumber, "mainWindowFrame": NSStringFromRect(window.frame)])
    }
    func browserIdentity(_ id: UUID, _ browser: CrackBrowser?) -> [String: Any] {
        let runtime = main.browsers.runtime(for: id)
        return ["tabID": id.uuidString, "browserIdentity": browser.map { String(describing: ObjectIdentifier($0)) } ?? "nil",
            "runtimeMatches": runtime?.browser === browser, "created": browser?.isCreated ?? false,
            "closed": browser?.isClosed ?? true, "currentURL": browser?.currentURL ?? "",
            "visibleURL": browser?.visibleURL ?? "", "hostWindowNumber": browser?.hostWindow?.windowNumber ?? -1,
            "hostVisible": browser?.hostWindow?.isVisible ?? false,
            "logicalProfileID": runtime?.profileID.uuidString ?? "nil",
            "engineProfileID": runtime?.engineProfileID.uuidString ?? "nil"]
    }
    func rectValue(_ rect: NSRect) -> [String: CGFloat] {
        ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]
    }
    func screenRect(_ view: NSView) -> NSRect? {
        guard let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
    /// Coordinates consumed by the existing external pointer helper: measured
    /// from the actual main window's top-left, in Cocoa points. The additional
    /// screen fields deliberately retain Cocoa's bottom-left convention.
    func inputPoint(_ screen: NSPoint) -> [String: Any]? {
        guard let window = main.window else { return nil }
        return ["x": screen.x - window.frame.minX, "y": window.frame.maxY - screen.y,
            "coordinateSystem": "main-window-top-left", "screenCocoaX": screen.x, "screenCocoaY": screen.y]
    }
    func pagePoint(_ browser: CrackBrowser, x: Double, y: Double, width: Double, height: Double) -> [String: Any]? {
        let host = browser.hostWindow?.contentView ?? browser.containerView
        guard width > 0, height > 0, let rect = screenRect(host), rect.width > 0, rect.height > 0 else { return nil }
        return inputPoint(NSPoint(x: rect.minX + CGFloat(x / width) * rect.width,
            y: rect.maxY - CGFloat(y / height) * rect.height))
    }
    func viewGeometry(_ view: NSView) -> [String: Any] {
        var result: [String: Any] = ["class": String(describing: type(of: view)),
            "identity": String(describing: ObjectIdentifier(view)), "hidden": view.isHiddenOrHasHiddenAncestor,
            "windowNumber": view.window?.windowNumber ?? -1,
            "accessibilityIdentifier": view.accessibilityIdentifier()]
        if let rect = screenRect(view) { result["screenCocoaRect"] = rectValue(rect) }
        return result
    }
    /// Read the actual native result tree. A published click point must hit the
    /// named real view, so an overlapping actions menu cannot produce a false
    /// image/background acceptance point. No mouse event is constructed here.
    func captureGeometry() -> [String: Any] {
        guard let browser = sourceBrowser else { return ["sourceBrowserPresent": false] }
        let host = browser.hostWindow?.contentView ?? browser.containerView
        let result = host.subviews.first { $0 is CapturedImageOverlay }
        let selection = host.subviews.first { $0 is CaptureSelectionOverlay }
        var value: [String: Any] = ["sourceBrowserPresent": true, "host": viewGeometry(host),
            "selectionPresent": selection != nil, "resultPresent": result != nil]
        if let selection { value["selection"] = viewGeometry(selection) }
        guard let result else { return value }
        value["result"] = viewGeometry(result)
        value["children"] = result.subviews.map(viewGeometry)
        for (identifier, key) in [("capturedImage", "imageClick"), ("captureResultBackground", "sourceBackgroundClick")] {
            guard let target = result.subviews.first(where: { $0.accessibilityIdentifier() == identifier }),
                  !target.isHiddenOrHasHiddenAncestor, let window = target.window else { continue }
            // Diagnostic candidate sampling only; these fractions do not define
            // any product gesture threshold, layout, or Arc behavior.
            var found: [String: Any]?
            for fy in [0.5, 0.2, 0.8, 0.05, 0.95] {
                for fx in [0.5, 0.2, 0.8, 0.05, 0.95] {
                    let local = NSPoint(x: target.bounds.minX + target.bounds.width * fx,
                        y: target.bounds.minY + target.bounds.height * fy)
                    let rootPoint = target.convert(local, to: result.superview)
                    guard result.hitTest(rootPoint) === target,
                          let point = inputPoint(window.convertPoint(toScreen: target.convert(local, to: nil))) else { continue }
                    found = point; break
                }
                if found != nil { break }
            }
            if let found { value[key] = found }
            else { value[key + "Unavailable"] = true }
        }
        return value
    }
    /// Prepare two real production panes and expose their measured geometry.
    /// This command does not start Capture, send input, or assert an outcome.
    func prepareCaptureSplit(_ command: [String: Any]) async {
        guard let name = command["caseID"] as? String, !name.isEmpty,
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
              NSApp.isActive else { save("rejected-capture-split-prepare"); return }
        await cleanup(); caseID = name; target = ""
        let base = "http://127.0.0.1:8791/source?lab=\(runID)&case=\(caseID)"
        let sourceURL = base + "&source=CaptureSource"
        let otherURL = base + "&source=CaptureOther"
        let source = store.createTab(url: sourceURL, title: "Capture SOURCE", select: false,
            parent: store.focusedSpace.todayContainerID)
        let other = store.createTab(url: otherURL, title: "Capture OTHER", select: false,
            parent: store.focusedSpace.todayContainerID)
        ownedIDs.formUnion([source.id, other.id]); sourceID = source.id; captureOtherID = other.id
        guard let split = store.createSplit(with: [source.id, other.id], focusing: source.id) else {
            save("capture-split-create-failed"); return
        }
        captureSplitID = split.id; main.refresh()
        let sourcePage = main.browsers.ensureRuntime(for: source.id)?.browser
        let otherPage = main.browsers.ensureRuntime(for: other.id)?.browser
        sourceBrowser = sourcePage
        guard await loaded(sourcePage, url: sourceURL), await loaded(otherPage, url: otherURL),
              let sourcePage, let otherPage else { save("capture-split-load-failed"); return }
        // This CSS is test layout only. It removes navigation targets from
        // both panes and sizes the existing non-selecting surface to viewport.
        let script = """
        (() => {for(const s of ['.links','#image','#status'])document.querySelector(s).style.display='none';
        const d=document.getElementById('drag');Object.assign(d.style,{left:'20px',top:'80px',width:'calc(100vw - 40px)',height:'calc(100vh - 120px)'});
        document.getElementById('heading').textContent=new URL(location.href).searchParams.get('source');
        d.textContent='Capture fixture surface — no link or input action';
        const r=d.getBoundingClientRect(),x=Math.max(0,r.left),y=Math.max(0,r.top),right=Math.min(innerWidth,r.right),bottom=Math.min(innerHeight,r.bottom);
        return {x,y,width:Math.max(0,right-x),height:Math.max(0,bottom-y),viewportWidth:innerWidth,viewportHeight:innerHeight,documentID,visibility:document.visibilityState};})()
        """
        let sourceSurface = await evaluate(sourcePage, script)
        let otherSurface = await evaluate(otherPage, script)
        func surfacePoint(_ browser: CrackBrowser, _ surface: [String: Any], _ fx: Double, _ fy: Double) -> [String: Any]? {
            guard let x = surface["x"] as? Double, let y = surface["y"] as? Double,
                  let width = surface["width"] as? Double, let height = surface["height"] as? Double,
                  let viewportWidth = surface["viewportWidth"] as? Double,
                  let viewportHeight = surface["viewportHeight"] as? Double,
                  width > 0, height > 0 else { return nil }
            return pagePoint(browser, x: x + width * fx, y: y + height * fy, width: viewportWidth, height: viewportHeight)
        }
        guard sourcePage.hostWindow?.isVisible == true, otherPage.hostWindow?.isVisible == true,
              Set(main.browsers.visibleTabIDs) == Set([source.id, other.id]),
              Set(store.visiblePaneTabIDs(in: store.focusedSpaceID)) == Set([source.id, other.id]),
              sourceSurface["visibility"] as? String == "visible", otherSurface["visibility"] as? String == "visible",
              let from = surfacePoint(sourcePage, sourceSurface, 0.15, 0.2),
              let to = surfacePoint(sourcePage, sourceSurface, 0.7, 0.7),
              let otherClick = surfacePoint(otherPage, otherSurface, 0.5, 0.5) else {
            save("capture-split-geometry-failed", ["sourceSurface": sourceSurface, "otherSurface": otherSurface,
                "sourceBrowser": browserIdentity(source.id, sourcePage), "otherBrowser": browserIdentity(other.id, otherPage),
                "visiblePaneIDs": main.browsers.visibleTabIDs.map(\.uuidString)]); return
        }
        sourcePage.hostWindow?.makeKey(); sourcePage.setFocused(true)
        initialIDs = Set(store.allTabs().map(\.id))
        save("awaiting-physical-capture-split", ["source": "CaptureSplit", "splitID": split.id.uuidString,
            "sourceID": source.id.uuidString, "otherPaneID": other.id.uuidString,
            "sourceURL": sourceURL, "otherPaneURL": otherURL, "pan": ["from": from, "to": to], "otherPaneClick": otherClick,
            "sourceBrowser": browserIdentity(source.id, sourcePage), "otherBrowser": browserIdentity(other.id, otherPage),
            "sourceSurface": sourceSurface, "otherSurface": otherSurface,
            "sourceDocument": await document(sourcePage), "otherDocument": await document(otherPage),
            "visiblePaneIDs": main.browsers.visibleTabIDs.map(\.uuidString), "nativeCapture": captureGeometry(),
            "mainWindowFrame": main.window.map { NSStringFromRect($0.frame) } ?? "nil"])
    }
    func observe() async {
        guard let sourceID else { save("no-prepared-source"); return }
        let added = store.allTabs().filter { !initialIDs.contains($0.id) }
        ownedIDs.formUnion(added.map(\.id))
        var pages: [[String: Any]] = []
        var observed = [(sourceID, sourceBrowser, "source")] + added.map { ($0.id, main.browsers.runtime(for: $0.id)?.browser, "tab") }
        if let other = captureOtherID { observed.append((other, main.browsers.runtime(for: other)?.browser, "other-pane")) }
        for (id, browser, kind) in observed {
            pages.append(["id": id.uuidString, "kind": kind, "document": await document(browser),
                "currentURL": browser?.currentURL ?? "", "isLoading": browser?.isLoading ?? false,
                "referrerID": store.item(id)?.tab?.referrerID?.uuidString ?? "",
                "structuralParentID": store.item(id)?.parentID?.uuidString ?? "",
                "hostVisible": browser?.hostWindow?.isVisible ?? false])
        }
        if let peek = main.peek {
            pages.append(["kind": "peek", "sourceID": peek.session.parentID.uuidString,
                "document": await document(peek.browser), "phase": String(describing: peek.session.phase),
                "hostVisible": peek.browser?.hostWindow?.isVisible ?? false,
                "hostWindowNumber": peek.browser?.hostWindow?.windowNumber ?? -1,
                "hiddenForSourceSelection": peek.isHiddenForSourceSelection])
        }
        for owner in main.app.mainWindows where owner !== main {
            pages.append(["kind": "window", "document": await document(owner.currentBrowser),
                "windowNumber": owner.window?.windowNumber ?? -1,
                "isPrivate": owner.isIncognito, "isVisible": owner.window?.isVisible ?? false])
        }
        var values: [String: Any] = ["sourceID": sourceID.uuidString, "targetURL": target,
            "selectedID": store.selectedTabID?.uuidString ?? "", "pages": pages,
            "captureActive": main.isPageCaptureActive,
            "extraWindowCount": main.app.mainWindows.filter { $0 !== main }.count,
            "todayOrder": store.item(store.focusedSpace.todayContainerID)?.children.map(\.uuidString) ?? []]
        if let captureSplitID, let other = captureOtherID {
            values["splitID"] = captureSplitID.uuidString; values["otherPaneID"] = other.uuidString
            values["visiblePaneIDs"] = main.browsers.visibleTabIDs.map(\.uuidString)
            values["sourceBrowser"] = browserIdentity(sourceID, sourceBrowser)
            values["otherBrowser"] = browserIdentity(other, main.browsers.runtime(for: other)?.browser)
            values["nativeCapture"] = captureGeometry()
        }
        save("observed", values)
    }
    func run() async {
        save("waiting-for-foreground-ready-file")
        let deadline = ProcessInfo.processInfo.systemUptime + 300
        var permitted = false
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let data = try? Data(contentsOf: ready),
               let proof = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               proof["pid"] as? Int32 == ProcessInfo.processInfo.processIdentifier,
               proof["runID"] as? String == runID,
               proof["mainWindowNumber"] as? Int == main.window?.windowNumber,
               proof["verifiedForeground"] as? Bool == true, NSApp.isActive { permitted = true; break }
            await pause()
        }
        guard permitted else { save("foreground-timeout"); return }
        save("idle")
        let end = ProcessInfo.processInfo.systemUptime + 7200
        while ProcessInfo.processInfo.systemUptime < end {
            if let data = try? Data(contentsOf: control),
               let command = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               command["runID"] as? String == runID,
               let next = command["sequence"] as? Int, next == sequence + 1 {
                sequence = next
                switch command["action"] as? String {
                case "prepare": await prepare(command)
                case "prepare-capture-split": await prepareCaptureSplit(command)
                case "observe": await observe()
                case "settings": save("settings-observed")
                case "cleanup": await cleanup(); save("idle")
                case "finish": await cleanup(); save("complete"); return
                default: save("rejected-action")
                }
            }
            await pause()
        }
        await cleanup(); save("session-timeout")
    }
}
#endif
