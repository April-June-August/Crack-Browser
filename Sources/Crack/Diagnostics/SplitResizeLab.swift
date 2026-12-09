#if CRACK_SIDEBAR_LAB
import AppKit
import CrackCEF
import Darwin

/// Programmatic AppKit input with real CEF hosts. This deliberately does not
/// claim WindowServer physical-input, renderer CPU or frame-presentation timing.
@MainActor enum SplitResizeLab {
    private final class ResizeNotifications: NSObject {
        var ids: [ObjectIdentifier: UUID] = [:]
        var counts: [UUID: Int] = [:]
        init(_ windows: [UUID: NSWindow]) {
            super.init()
            ids = Dictionary(uniqueKeysWithValues: windows.map { (ObjectIdentifier($0.value), $0.key) })
            NotificationCenter.default.addObserver(self, selector: #selector(resized(_:)), name: NSWindow.didResizeNotification, object: nil)
        }
        @objc private func resized(_ notification: Notification) {
            guard let window = notification.object as? NSWindow, let id = ids[ObjectIdentifier(window)] else { return }
            counts[id, default: 0] += 1
        }
        func reset() { counts = [:] }
        deinit { NotificationCenter.default.removeObserver(self) }
    }
    private static func resources() -> [String: Double] {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return ["appCPUSeconds": Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6,
                "appPeakRSSMiB": Double(usage.ru_maxrss) / 1048576,
                "uptimeSeconds": ProcessInfo.processInfo.systemUptime]
    }
    static func run(main: MainWindowController) async {
        let env = ProcessInfo.processInfo.environment
        let marker = AppPaths.file("split-resize-lab.json")
        guard AppPaths.supportDir.path.contains("crack-split-resize-"),
              let data = try? Data(contentsOf: marker),
              let fixture = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              fixture["synthetic"] as? Bool == true else { return }
        let output = env["CRACK_SPLIT_RESIZE_LAB_OUTPUT"].map { URL(fileURLWithPath: $0) }
            ?? AppPaths.file("split-resize-result.json")
        let hiddenCount = min(80, max(0, Int(env["CRACK_SPLIT_RESIZE_HIDDEN"] ?? "24") ?? 24))
        var checks: [[String: Any]] = []
        var measurements: [[String: Any]] = []
        var stage = "startup"
        func save(_ complete: Bool = false) {
            let result: [String: Any] = ["kind": "programmatic AppKit divider / real CEF child-window integration",
                "physicalInput": false, "rendererCPUProfile": false, "framePresentationTiming": false,
                "hiddenTabsRequested": hiddenCount, "stage": stage, "complete": complete,
                "passed": complete && checks.allSatisfy { $0["passed"] as? Bool == true },
                "checks": checks, "measurements": measurements, "resources": resources()]
            try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: output, options: .atomic)
        }
        func check(_ condition: Bool, _ name: String, _ details: [String: Any] = [:]) {
            checks.append(["name": name, "passed": condition, "details": details]); save()
        }
        func pause(_ seconds: Double = 0.15) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        func until(_ seconds: Double = 12, _ condition: () -> Bool) async -> Bool {
            let end = ProcessInfo.processInfo.systemUptime + seconds
            while !condition(), ProcessInfo.processInfo.systemUptime < end { await pause(0.05) }
            return condition()
        }
        func evaluate(_ browser: CrackBrowser?, _ script: String) async -> Any? {
            guard let browser else { return nil }
            var result: Any?, complete = false
            browser.evaluateJavaScript(script) { value, _ in result = value; complete = true }
            _ = await until { complete }
            return result
        }
        func descendants(_ view: NSView) -> [SplitDraggerHandleView] {
            (view as? SplitDraggerHandleView).map { [$0] } ?? view.subviews.flatMap(descendants)
        }
        func handle() -> SplitDraggerHandleView? { descendants(main.shell.contentContainer).first { !$0.isHidden } }
        func event(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1) -> NSEvent? {
            guard let window = main.window else { return nil }
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1)
        }
        func end(_ handle: SplitDraggerHandleView, _ point: NSPoint) { if let e = event(.leftMouseUp, point) { handle.mouseUp(with: e) } }
        func factor(_ splitID: UUID, _ tabID: UUID) -> Double? { main.store.item(splitID)?.split?.widthFactors[tabID] }
        save()
        main.window?.setContentSize(NSSize(width: 1400, height: 900))
        main.store.settings.autoArchiveEnabled = false
        main.store.settings.warnBeforeQuitting = false
        main.store.settings.showToolbar = true
        main.refresh()
        let html = "<!doctype html><meta charset=utf-8><title>Split Resize CEF Fixture</title><style>body{font:20px system-ui;margin:0;background:#d8e8ec}main{padding:32px}#size{font:16px monospace}</style><main><h1>Split resize fixture</h1><p id=size></p></main><script>window.__crackResizeCount=0;function show(){document.querySelector('#size').textContent=innerWidth+'×'+innerHeight;}addEventListener('resize',()=>{window.__crackResizeCount++;show()});show();</script>"
        let url = "data:text/html;base64," + Data(html.utf8).base64EncodedString()
        let store = main.store
        let first = store.createTab(url: url, title: "Resize first")
        let second = store.createTab(url: url, title: "Resize second", select: false)
        guard let split = store.createSplit(with: [first.id, second.id], at: first.id) else {
            check(false, "Create two-pane split"); save(true); return
        }
        store.selectTab(first.id); main.refresh()
        let visible = [first.id, second.id]
        let visibleReady = await until { visible.allSatisfy { main.browsers.runtime(for: $0)?.hostWindow != nil && main.browsers.runtime(for: $0)?.browser.isLoading == false } }
        check(visibleReady, "Two visible panes have real loaded CEF host windows")
        guard visibleReady else { save(true); return }
        stage = "load-hidden"
        var hidden: [UUID] = []
        for index in 0..<hiddenCount {
            let item = store.createTab(url: url, title: "Hidden resize \(index)", select: false)
            hidden.append(item.id)
            _ = main.browsers.ensureRuntime(for: item.id)
            _ = await until { main.browsers.runtime(for: item.id)?.hostWindow != nil && main.browsers.runtime(for: item.id)?.browser.isLoading == false }
        }
        main.refresh(); await pause(0.7)
        let all = visible + hidden
        let windows = Dictionary(uniqueKeysWithValues: all.compactMap { id in main.browsers.runtime(for: id)?.hostWindow.map { (id, $0) } })
        check(windows.count == all.count, "Every benchmark tab has a real CEF host", ["hosts": windows.count])
        check(hidden.allSatisfy { windows[$0]?.isVisible == false }, "Background CEF windows are hidden before measurement")
        guard let h = handle(), let owner = main.window else { check(false, "Find actual native split handle"); save(true); return }
        let observer = ResizeNotifications(windows)
        let hiddenFrames = Dictionary(uniqueKeysWithValues: hidden.compactMap { id in windows[id].map { (id, $0.frame) } })
        let beforeFirstFrame = windows[first.id]!.frame
        var jsBefore: [UUID: Int] = [:]
        for id in all { jsBefore[id] = (await evaluate(main.browsers.runtime(for: id)?.browser, "window.__crackResizeCount" ) as? NSNumber)?.intValue ?? -1 }
        observer.reset()
        stage = "resize-burst"
        let origin = h.convert(NSPoint(x: h.bounds.midX, y: h.bounds.midY), to: nil)
        guard let down = event(.leftMouseDown, origin) else { check(false, "Create divider input"); save(true); return }
        h.mouseDown(with: down)
        let resourcesBefore = resources()
        let deltas = (1...60).map { CGFloat($0) * 2 }
        for delta in deltas {
            if let e = event(.leftMouseDragged, NSPoint(x: origin.x + delta, y: origin.y)) { h.mouseDragged(with: e) }
            await pause(0.005)
        }
        let resourcesAfter = resources()
        let finalPoint = NSPoint(x: origin.x + 120, y: origin.y)
        let beforeEndNotifications = observer.counts
        let beforeEndHiddenFramesUnchanged = hidden.allSatisfy { windows[$0]?.frame == hiddenFrames[$0] }
        let renderedWidthDelta = windows[first.id]!.frame.width - beforeFirstFrame.width
        check(abs(renderedWidthDelta - 120) <= 2, "Actual moving handle follows120pt window-coordinate movement", ["renderedWidthDelta": renderedWidthDelta])
        check(beforeEndHiddenFramesUnchanged, "No hidden CEF host frame changes during divider resize")
        check(hidden.allSatisfy { beforeEndNotifications[$0, default: 0] == 0 }, "No hidden CEF host resize notifications during divider resize")
        check(visible.allSatisfy { beforeEndNotifications[$0, default: 0] > 0 }, "Both visible CEF hosts receive resize notifications")
        end(h, finalPoint)
        await pause(0.45)
        let currentFactor = factor(split.id, first.id)
        check(currentFactor.map { $0 > 0.5 } == true, "Finishing resize commits the source split factor")
        store.saveAll()
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let saved = (try? Data(contentsOf: AppPaths.file("sidebar.json"))).flatMap { try? decoder.decode(SidebarDocument.self, from: $0) }
        check(saved?.items.first(where: { $0.id == split.id })?.split?.widthFactors[first.id] == currentFactor, "Committed factor is present in persisted sidebar JSON")
        var jsAfter: [UUID: Int] = [:]
        for id in all { jsAfter[id] = (await evaluate(main.browsers.runtime(for: id)?.browser, "window.__crackResizeCount") as? NSNumber)?.intValue ?? -1 }
        measurements.append(["phase": "60 paced AppKit mouseDragged events", "visibleHosts": visible.count, "hiddenHosts": hidden.count,
            "wallSecondsIncludingIntentionalPacing": resourcesAfter["uptimeSeconds"]! - resourcesBefore["uptimeSeconds"]!,
            "appCPUSecondsIncludingAppKitAndCEFUI": resourcesAfter["appCPUSeconds"]! - resourcesBefore["appCPUSeconds"]!,
            "appPeakRSSMiB": resourcesAfter["appPeakRSSMiB"]!, "intentionalPacingSeconds": 0.3,
            "resizeNotificationsBeforeMouseUp": Dictionary(uniqueKeysWithValues: beforeEndNotifications.map { ($0.key.uuidString, $0.value) }),
            "hiddenFramesUnchangedBeforeMouseUp": beforeEndHiddenFramesUnchanged,
            "rendererResizeEventDeltas": Dictionary(uniqueKeysWithValues: all.map { ($0.uuidString, jsAfter[$0, default: -1] - jsBefore[$0, default: -1]) })])
        stage = "cancel-restructure"
        if let handle = handle() {
            let start = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
            if let e = event(.leftMouseDown, start) { handle.mouseDown(with: e) }
            if let e = event(.leftMouseDragged, NSPoint(x: start.x - 60, y: start.y)) { handle.mouseDragged(with: e) }
            let otherFirst = store.createTab(url: url, title: "Other first", select: false)
            let otherSecond = store.createTab(url: url, title: "Other second", select: false)
            if let other = store.createSplit(with: [otherFirst.id, otherSecond.id], at: otherFirst.id) {
                store.selectTab(otherFirst.id); main.refresh(); await pause(0.35)
                let otherFactors = store.item(other.id)?.split?.widthFactors ?? [:]
                if let e = event(.leftMouseDragged, NSPoint(x: start.x + 200, y: start.y)) { handle.mouseDragged(with: e) }
                end(handle, start)
                check(store.item(other.id)?.split?.widthFactors == otherFactors, "Late input from replaced split cannot mutate newly selected split")
                check(factor(split.id, first.id).map { $0 < currentFactor! } == true, "Restructure terminates resize against original split identity")
                store.selectTab(first.id); main.refresh(); await pause(0.4)
            } else { check(false, "Create second split for cancellation") }
        } else { check(false, "Find handle for cancellation") }
        stage = "interrupt-doubleclick-transition"
        store.selectTab(first.id)
        store.setSplitWidthFactors(split.id, [first.id: 0.65, second.id: 0.35])
        main.refresh(); await pause(0.35)
        if let animatedHandle = handle() {
            let point = animatedHandle.convert(NSPoint(x: animatedHandle.bounds.midX, y: animatedHandle.bounds.midY), to: nil)
            if let e = event(.leftMouseDown, point, clicks: 2) { animatedHandle.mouseDown(with: e) }
            await pause(0.05)
            let visibleBefore = main.shell.paneCards.first(where: { $0.tabID == first.id })!.frame
            let targetWidth = (main.shell.contentContainer.bounds.width - SplitPaneLayout.Constants.gap) / 2
            check(abs(visibleBefore.width - targetWidth) > 2, "Interrupt begins before doubleclick animation reaches its model target", ["renderedWidth": visibleBefore.width, "targetWidth": targetWidth])
            let start = animatedHandle.convert(NSPoint(x: animatedHandle.bounds.midX, y: animatedHandle.bounds.midY), to: nil)
            if let e = event(.leftMouseDown, start) { animatedHandle.mouseDown(with: e) }
            let afterBegin = main.shell.paneCards.first(where: { $0.tabID == first.id })!.frame
            check(afterBegin == visibleBefore, "Beginning resize preserves the interrupted rendered card frame")
            if let e = event(.leftMouseDragged, NSPoint(x: start.x + 4, y: start.y)) { animatedHandle.mouseDragged(with: e) }
            let afterStep = main.shell.paneCards.first(where: { $0.tabID == first.id })!.frame
            check(abs(afterStep.width - visibleBefore.width - 4) <= 2, "First resize step continues from rendered midpoint instead of doubleclick target", ["beforeWidth": visibleBefore.width, "afterWidth": afterStep.width])
            await pause(0.25)
            check(main.shell.paneCards.first(where: { $0.tabID == first.id })!.frame == afterStep, "Interrupted timer cannot overwrite the new resize session")
            end(animatedHandle, NSPoint(x: start.x + 4, y: start.y)); await pause(0.2)
        } else { check(false, "Find handle for mid-transition resize") }
        stage = "three-pane-pair-reset"
        let third = store.createTab(url: url, title: "Third pane", select: false)
        if let triple = store.createSplit(with: [first.id, second.id, third.id], at: first.id) {
            main.refresh(); await pause(0.07)
            if let insertingHandle = handle() {
                let before = main.shell.paneCards.first(where: { $0.tabID == first.id })!.frame
                let inserted = main.shell.paneCards.first(where: { $0.tabID == third.id })!.frame
                let targetWidth = (main.shell.contentContainer.bounds.width - 2 * SplitPaneLayout.Constants.gap) / 3
                check(abs(inserted.width - targetWidth) > 2, "Insert transition is still between rendered and model endpoints", ["renderedInsertedWidth": inserted.width, "targetWidth": targetWidth])
                let start = insertingHandle.convert(NSPoint(x: insertingHandle.bounds.midX, y: insertingHandle.bounds.midY), to: nil)
                if let e = event(.leftMouseDown, start) { insertingHandle.mouseDown(with: e) }
                if let e = event(.leftMouseDragged, NSPoint(x: start.x + 4, y: start.y)) { insertingHandle.mouseDragged(with: e) }
                let after = main.shell.paneCards.first(where: { $0.tabID == first.id })!.frame
                check(abs(after.width - before.width - 4) <= 2, "Resize during insert starts from rendered lengths", ["beforeWidth": before.width, "afterWidth": after.width])
                end(insertingHandle, NSPoint(x: start.x + 4, y: start.y)); await pause(0.25)
            } else { check(false, "Find handle while pane insertion animates") }
            store.setSplitWidthFactors(triple.id, [first.id: 0.25, second.id: 0.35, third.id: 0.4])
            store.selectTab(first.id); main.refresh(); await pause(0.5)
            if let handle = handle() {
                let start = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
                if let e = event(.leftMouseDown, start, clicks: 2) { handle.mouseDown(with: e) }
                await pause(0.4)
                let factors = store.item(triple.id)?.split?.widthFactors ?? [:]
                check(abs(factors[first.id, default: 0] - factors[second.id, default: 0]) < 0.0001, "Doubleclick equalizes actual adjoining pair")
                check(abs(factors[third.id, default: 0] - 0.4) < 0.0001, "Doubleclick preserves third pane factor")
            } else { check(false, "Find three-pane handle") }
            store.flipSplitOrientation(triple.id); main.refresh(); await pause(0.4)
            check(descendants(main.shell.contentContainer).allSatisfy { $0.orientation == .vertical }, "Reused divider handles follow vertical orientation")
        } else { check(false, "Create three-pane split") }
        _ = owner
        stage = "complete"
        save(true)
        if env["CRACK_SPLIT_RESIZE_LAB_QUIT"] == "1" { NSApp.terminate(nil) }
    }
}
#endif
