#if CRACK_SIDEBAR_LAB
import AppKit
import CrackCEF

/// Fresh isolated test data only. Local controller probes are distinguished
/// from the final system-input phase; no global input is synthesized by this lab.
@MainActor enum TabSwitcherLab {
    static func run(main: MainWindowController) async {
        guard AppPaths.supportDir.lastPathComponent.hasPrefix("crack-tab-switcher-"),
              let marker = try? Data(contentsOf: AppPaths.file("tab-switcher-lab.json")),
              let config = try? JSONSerialization.jsonObject(with: marker) as? [String: Any],
              config["synthetic"] as? Bool == true,
              config["baseURL"] as? String == "http://127.0.0.1:18779/",
              let idsData = try? Data(contentsOf: AppPaths.file("fixture-ids.json")),
              let ids = try? JSONDecoder().decode([String: UUID].self, from: idsData) else { return }
        let output = ProcessInfo.processInfo.environment["CRACK_TAB_SWITCHER_LAB_OUTPUT"]
            ?? Bundle.main.object(forInfoDictionaryKey: "CRACKTabSwitcherLabOutput") as? String
            ?? AppPaths.file("tab-switcher-result.json").path
        var checks: [[String: Any]] = [], stage = "awaiting-operator-ready", complete = false
        var details: [String: Any] = [:]
        var appResignActiveEvents: [[String: Any]] = []
        func save() {
            let report: [String: Any] = ["stage": stage, "complete": complete,
                "passed": complete && checks.allSatisfy { $0["passed"] as? Bool == true },
                "checks": checks, "details": details, "appActive": NSApp.isActive,
                "appResignActiveCount": appResignActiveEvents.count,
                "appResignActiveEvents": appResignActiveEvents,
                "keyWindow": NSApp.keyWindow?.windowNumber ?? -1,
                "systemModifierFlags": NSEvent.modifierFlags.rawValue,
                "selectedTabID": main.store.selectedTabID?.uuidString ?? "nil",
                "switcherActive": main.tabSwitcher?.isActive ?? false,
                "switcherVisible": main.tabSwitcher?.isVisible ?? false,
                "switcherPanel": main.tabSwitcher?.testingPanelDiagnostics ?? [:],
                "scope": "real CEF plus native controller; final physical phase requires independent system input; local NSEvents and synthetic notifications are explicitly labeled"]
            try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: URL(fileURLWithPath: output), options: .atomic)
        }
        func check(_ passed: Bool, _ name: String, _ values: [String: Any] = [:]) {
            checks.append(["name": name, "passed": passed, "details": values]); save()
        }
        func pause(_ seconds: Double = 0.05) async {
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1e9))
        }
        func until(_ seconds: Double = 10, _ predicate: () -> Bool) async -> Bool {
            let end = ProcessInfo.processInfo.systemUptime + seconds
            while !predicate(), ProcessInfo.processInfo.systemUptime < end { await pause() }
            return predicate()
        }
        func evaluate(_ browser: CrackBrowser?, _ script: String) async -> Any? {
            guard let browser else { return nil }
            var finished = false, result: Any?
            browser.evaluateJavaScript(script) { value, _ in result = value; finished = true }
            _ = await until(8) { finished }; return result
        }
        func event(_ code: UInt16, _ flags: NSEvent.ModifierFlags = .control, _ text: String = "",
                   type: NSEvent.EventType = .keyDown) -> NSEvent {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: NSApp.keyWindow?.windowNumber ?? 0,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
        }
        func select(_ id: UUID) async -> CrackBrowser? {
            main.store.selectTab(id); main.refresh()
            let ready = await until(15) { main.browsers.runtime(for: id)?.hostWindow != nil
                && main.browsers.runtime(for: id)?.browser.isLoading == false }
            let browser = ready ? main.browsers.runtime(for: id)?.browser : nil
            browser?.hostWindow?.makeKey(); browser?.setFocused(true)
            _ = await evaluate(browser, "document.getElementById('editor')?.focus();true")
            return browser
        }
        func postNativeEditorClick(_ browser: CrackBrowser?) async -> Bool {
            guard let window = browser?.hostWindow,
                  let bounds = await evaluate(browser, "(() => { const e=document.getElementById('editor'); if(!e)return null; const r=e.getBoundingClientRect(); return {x:r.x+r.width/2,y:r.y+r.height/2,w:innerWidth,h:innerHeight}; })()") as? [String: NSNumber],
                  let x = bounds["x"], let y = bounds["y"], let width = bounds["w"], let height = bounds["h"],
                  width.doubleValue > 0, height.doubleValue > 0 else { return false }
            let screenPoint = NSPoint(x: window.frame.minX + CGFloat(x.doubleValue / width.doubleValue) * window.frame.width,
                                      y: window.frame.maxY - CGFloat(y.doubleValue / height.doubleValue) * window.frame.height)
            // App-local native mouse delivery, not DOM click(), CDP input,
            // global CGEvent injection or a physical mouse interaction.
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: screenPoint),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else { return false }
                NSApp.postEvent(event, atStart: false)
            }
            return true
        }
        save()
        let operatorReady = await until(180) {
            guard let data = try? Data(contentsOf: AppPaths.file("operator-ready.json")),
                  let ready = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  ready["ready"] as? Bool == true else { return false }
            return NSApp.isActive && main.window?.isVisible == true && NSApp.keyWindow != nil
        }
        check(operatorReady, "Operator readiness gate completes before warming or interaction tests")
        guard operatorReady else { stage = "failed-operator-ready"; complete = true; save(); return }
        let interruptionObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main
        ) { notification in
            guard notification.userInfo?["CRACKSyntheticTabSwitcherLabNotification"] as? Bool != true else { return }
            MainActor.assumeIsolated {
                appResignActiveEvents.append([
                    "timestamp": Date.timeIntervalSinceReferenceDate,
                    "stage": stage,
                    "appActive": NSApp.isActive,
                    "frontmostPID": NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1,
                    "keyWindow": NSApp.keyWindow?.windowNumber ?? -1,
                    "systemModifierFlags": NSEvent.modifierFlags.rawValue])
                save()
            }
        }
        defer { NotificationCenter.default.removeObserver(interruptionObserver) }
        stage = "startup"; save()
        let active = await until(120) { NSApp.isActive && main.window?.isVisible == true && NSApp.keyWindow != nil }
        check(active, "Isolated fixture is active with a key window")
        guard active, let owner = main.window, let first = ids["tab1"], let second = ids["tab2"], let third = ids["tab3"] else {
            stage = "failed-startup"; complete = true; save(); return
        }
        stage = "warming-real-cef"; save()
        for index in 1...7 {
            guard let id = ids["tab\(index)"] else { continue }
            let browser = await select(id)
            check(browser != nil, "Fixture tab \(index) has a loaded real CEF host")
        }
        let firstBrowser = await select(first)
        let nativeKey = firstBrowser?.hostWindow
        check(nativeKey != nil && NSApp.keyWindow === nativeKey, "Source CEF child owns native keyboard focus")
        check(await evaluate(firstBrowser, "document.hasFocus()") as? Bool == true,
              "Source real renderer has DOM focus")
        stage = "programmatic-activity-clock-probes"; save()
        if let clock = main.testingTabSwitcherActivityTimer {
            check(clock.timeInterval == 60 && clock.tolerance == 60,
                  "Activity clock has Arc's 60-second interval and tolerance")
            let visible = await until(8) { owner.occlusionState.contains(.visible) }
            let beforeVisible = main.store.itemLastActiveDates[first]
            clock.fire()
            let afterVisible = main.store.itemLastActiveDates[first]
            check(visible && afterVisible != nil && (beforeVisible == nil || afterVisible! > beforeVisible!),
                  "Programmatic clock fire advances visible-window activity")
            owner.orderOut(nil)
            let occluded = await until(8) { !owner.occlusionState.contains(.visible) }
            let beforeOccluded = main.store.itemLastActiveDates[first]
            clock.fire()
            check(occluded && main.store.itemLastActiveDates[first] == beforeOccluded,
                  "Programmatic clock fire leaves occluded-window activity unchanged")
            main.showWindow(nil)
            _ = await select(first)
            check(main.testingTabSwitcherActivityTimer === clock && clock.isValid,
                  "Showing the window retains the existing activity clock")
        } else { check(false, "First window show installs the activity clock") }
        let noModifiers = await until(30) { !NSEvent.modifierFlags.contains(.control)
            && !NSEvent.modifierFlags.contains(.command) && !NSEvent.modifierFlags.contains(.option) }
        check(noModifiers, "Immediate-entry probe begins without a held initiating modifier")
        if noModifiers {
            let source = main.store.selectedTabID
            main.cycleRecentTabs(forward: true)
            await pause(0.2)
            check(main.tabSwitcher == nil && main.store.selectedTabID != source,
                  "Programmatic entry without held modifiers commits and has no delayed panel")
        }
        _ = await select(second); _ = await select(third); _ = await select(first)
        stage = "awaiting-system-control"; save()
        let held = await until(120) { NSEvent.modifierFlags.contains(.control) }
        check(held, "System Control modifier is held for native delayed-controller probes")
        guard held else { stage = "failed-system-control"; complete = true; save(); return }
        let items = [first, second, third].map { TabSwitcherItem(id: $0,
            components: [.init(id: $0, title: "Native controller probe", icon: nil, snapshot: nil)]) }
        let forward = Shortcut(Shortcut.tab, .control), backward = Shortcut(Shortcut.tab, [.control, .shift])
        var completions: [(UUID?, Bool)] = []
        func controller(_ request: Date = Date()) -> TabSwitcherController {
            TabSwitcherController(ownerWindow: owner, items: items, focusedItemID: second,
                requestedAt: request, palette: main.store.focusedSpace.theme.palette,
                bindings: { (forward, backward) },
                onComplete: { completions.append(($0, $1)) }, onClose: { _ in })
        }
        stage = "native-controller-probes"; save()
        let pending = controller(); pending.start(); pending.start()
        check(!pending.session.isPresented && !pending.isVisible, "New session waits until original request plus 100ms")
        check(pending.handle(event(48, .control, "\t")) && pending.session.focusedItemID == third,
              "Local native Tab advances while presentation is pending")
        let before = completions.count
        _ = pending.handle(event(53))
        pending.cancel()
        await pause(0.18)
        check(!pending.isActive && !pending.isVisible && !pending.session.isPresented,
              "Local Escape cancels pending timer and prevents stale presentation")
        check(completions.count == before + 1 && completions.last?.1 == false,
              "Repeated start/cancel produces exactly one cancellation callback")
        check(!pending.handle(event(48, .control, "\t")), "Retired controller rejects delayed key input")
        pending.updateSnapshot(tabID: first, image: NSImage(size: NSSize(width: 9, height: 9)))
        check(pending.items[0].components[0].snapshot == nil, "Retired controller rejects asynchronous snapshot updates")
        let visible = controller(Date().addingTimeInterval(-0.5)); visible.start()
        await pause(0.08)
        check(visible.isVisible && visible.session.isPresented, "Overdue request presents immediately")
        check(NSApp.keyWindow === nativeKey, "Non-key switcher panel preserves CEF key window")
        check(visible.panelFrame.width > 0 && visible.panelFrame.height > 0,
              "Native switcher panel has nonempty constrained geometry")
        let priorFocus = visible.session.focusedItemID
        check(!visible.handle(event(48, .control, "\t", type: .keyUp))
            && visible.session.focusedItemID == priorFocus, "Local Tab release preserves highlighted target")
        _ = visible.handle(event(48, [.control, .shift], "\u{19}"))
        check(visible.session.focusedItemID == first, "Local Shift-Tab reverses from the highlighted target")
        _ = visible.handle(event(123)); check(visible.session.focusedItemID == third, "Local left arrow wraps")
        let countBeforeFinish = completions.count
        _ = visible.handle(event(59, [], type: .flagsChanged)); visible.cancel()
        await pause(0.08)
        check(completions.count == countBeforeFinish + 1 && completions.last?.0 == third
            && completions.last?.1 == true && !visible.isVisible,
              "Local modifier release commits once and removes native panel")
        let resign = controller(Date().addingTimeInterval(-0.5)); resign.start()
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp,
            userInfo: ["CRACKSyntheticTabSwitcherLabNotification": true])
        check(!resign.isActive && completions.last?.1 == false,
              "Synthetic app-resign notification cancels without committing")
        // Parent integration remains on a real CEF source, while the controller
        // consumes local test events. Real system-key entry is a separate phase.
        let source = main.store.selectedTabID
        main.cycleRecentTabs(forward: true)
        let parent = main.tabSwitcher
        await pause(0.15)
        check(parent?.isVisible == true && main.store.selectedTabID == source,
              "Parent integration previews without selecting any real tab")
        if let parent {
            let snapshotsReady = await until(8) {
                parent.items.flatMap(\.components).contains { $0.snapshot != nil }
            }
            let images = parent.items.flatMap(\.components).compactMap(\.snapshot)
            check(snapshotsReady && !images.isEmpty, "Real CEF viewport snapshot stream populates preview images")
            let previewDirectory = AppPaths.supportDir.appendingPathComponent("switcher-preview-images", isDirectory: true)
            try? FileManager.default.createDirectory(at: previewDirectory, withIntermediateDirectories: true)
            var distinctImages = 0
            for (index, image) in images.enumerated() {
                guard let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) else { continue }
                var colors = Set<String>()
                for y in stride(from: 0, to: bitmap.pixelsHigh, by: max(1, bitmap.pixelsHigh / 12)) {
                    for x in stride(from: 0, to: bitmap.pixelsWide, by: max(1, bitmap.pixelsWide / 12)) {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                        colors.insert("\(Int(color.redComponent * 255)),\(Int(color.greenComponent * 255)),\(Int(color.blueComponent * 255))")
                    }
                }
                if colors.count > 3 { distinctImages += 1 }
                if let png = bitmap.representation(using: .png, properties: [:]) {
                    try? png.write(to: previewDirectory.appendingPathComponent("preview-\(index).png"))
                }
            }
            check(distinctImages > 0, "Captured preview contains rendered page pixels rather than a blank surface",
                  ["imageCount": images.count, "imagesWithColorVariation": distinctImages])
            let initial = parent.session.focusedItemID
            let count = parent.items.filter { !$0.isHidden }.count
            for _ in 0..<count { _ = parent.handle(event(48, .control, "\t")) }
            check(count > 0 && parent.session.focusedItemID == initial,
                  "Parent candidate order stays fixed through a complete forward cycle", ["count": count])
            _ = parent.handle(event(48, [.control, .shift], "\u{19}"))
            _ = parent.handle(event(48, .control, "\t"))
            check(parent.session.focusedItemID == initial, "Parent reverse/forward is reversible")
            _ = parent.handle(event(59, [], type: .flagsChanged))
            await pause(0.25)
            check(main.tabSwitcher == nil && main.store.selectedTabID == initial,
                  "Parent completion selects the highlighted tab and retires the session")
            check(main.currentBrowser?.hostWindow === NSApp.keyWindow,
                  "Committed real CEF host receives native key focus")
            check(await evaluate(main.currentBrowser, "document.hasFocus()") as? Bool == true,
                  "Committed real renderer receives DOM focus")
        }
        stage = "parent-close-probes"; save()
        let closeA = main.store.createTab(url: "http://127.0.0.1:18779/7", title: "Close A")
        _ = await select(closeA.id)
        let closeB = main.store.createTab(url: "http://127.0.0.1:18779/7", title: "Close B")
        _ = await select(closeB.id); _ = await select(first)
        main.cycleRecentTabs(forward: true)
        if let closing = main.tabSwitcher {
            let beforeIDs = closing.items.filter { !$0.isHidden }.map(\.id)
            check(closing.session.focusedItemID == closeB.id, "Most recent temporary tab is highlighted before W")
            _ = closing.handle(event(13, .control, "w"))
            let removed = await until(8) { main.store.item(closeB.id) == nil }
            check(removed && main.store.selectedTabID == first, "Local W closes the highlighted Today tab without selecting it")
            check(main.tabSwitcher === closing && closing.isActive,
                  "Successful close rebuilds the existing session instead of completing it")
            check(closing.session.focusedItemID == closeA.id,
                  "Closing middle slot focuses the next surviving item in the same slot")
            let afterIDs = closing.items.filter { !$0.isHidden }.map(\.id)
            check(!afterIDs.contains(closeB.id) && afterIDs.count == beforeIDs.count,
                  "Close removes the closed candidate and promotes a reserve without shrinking visible capacity")
            closing.cancel()
        } else { check(false, "Parent close probe creates a held session") }
        _ = await select(second); _ = await select(first)
        main.cycleRecentTabs(forward: true)
        if let pinned = main.tabSwitcher {
            check(pinned.session.focusedItemID == second, "Pinned tab is highlighted before W")
            _ = pinned.handle(event(13, .control, "w"))
            _ = await until(8) { main.browsers.runtime(for: second) == nil }
            check(main.store.item(second)?.isTab == true && main.browsers.runtime(for: second) == nil,
                  "W on a pinned tab preserves its model and unloads its real CEF runtime")
            check(pinned.isActive && pinned.session.focusedItemID != second,
                  "Pinned close removes its switcher candidacy and advances focus")
            pinned.cancel()
        } else { check(false, "Pinned close probe creates a held session") }
        stage = "beforeunload-native-activation"; save()
        let guarded = main.store.createTab(url: "http://127.0.0.1:18779/7", title: "Beforeunload guard")
        details["beforeUnloadGuardID"] = guarded.id.uuidString
        let guardedBrowser = await select(guarded.id)
        _ = await evaluate(guardedBrowser, "window.__nativeActivationClicks=[];document.getElementById('editor').addEventListener('click',e=>window.__nativeActivationClicks.push(e.isTrusted));window.onbeforeunload=e=>{e.preventDefault();e.returnValue='';return '';};true")
        let postedActivation = await postNativeEditorClick(guardedBrowser)
        var trustedActivation = false
        let activationEnd = ProcessInfo.processInfo.systemUptime + 10
        while !trustedActivation && ProcessInfo.processInfo.systemUptime < activationEnd {
            trustedActivation = await evaluate(guardedBrowser,
                "navigator.userActivation.hasBeenActive && window.__nativeActivationClicks.includes(true)") as? Bool == true
            if !trustedActivation { await pause() }
        }
        check(postedActivation && trustedActivation,
              "App-local native click gives the real CEF guard page trusted user activation")
        _ = await select(first)
        if trustedActivation {
            main.cycleRecentTabs(forward: true)
            if let guardedSwitcher = main.tabSwitcher {
                check(guardedSwitcher.session.focusedItemID == guarded.id,
                      "Beforeunload guard is highlighted while the source page remains selected")
                stage = "beforeunload-cancel"; save()
                _ = guardedSwitcher.handle(event(13, .control, "w"))
                let cancelPrompt = await until(10) { main.testingBeforeUnloadAlert != nil }
                check(cancelPrompt && main.store.item(guarded.id) != nil
                    && main.browsers.runtime(for: guarded.id)?.browser === guardedBrowser,
                      "Real CEF beforeunload defers logical removal and runtime teardown")
                if let alert = main.testingBeforeUnloadAlert {
                    alert.buttons.first(where: { $0.title == "Cancel" })?.performClick(nil)
                }
                let cancelled = await until(10) { main.testingBeforeUnloadAlert == nil }
                let cancellationPreserved = cancelPrompt && cancelled && main.store.item(guarded.id) != nil
                    && main.browsers.runtime(for: guarded.id)?.browser === guardedBrowser
                    && main.tabSwitcher === guardedSwitcher && guardedSwitcher.isActive
                    && guardedSwitcher.session.focusedItemID == guarded.id && main.store.selectedTabID == first
                check(cancellationPreserved,
                      "Cancelling real beforeunload preserves model, browser, source and switcher focus")
                if cancellationPreserved {
                    stage = "beforeunload-leave"; save()
                    _ = guardedSwitcher.handle(event(13, .control, "w"))
                    let leavePrompt = await until(10) { main.testingBeforeUnloadAlert != nil }
                    check(leavePrompt, "A second W requests the real beforeunload confirmation again")
                    if let alert = main.testingBeforeUnloadAlert {
                        alert.buttons.first(where: { $0.title == "Leave" })?.performClick(nil)
                    }
                    let closedGuard = await until(10) { main.testingBeforeUnloadAlert == nil
                        && main.store.item(guarded.id) == nil && main.browsers.runtime(for: guarded.id) == nil }
                    check(leavePrompt && closedGuard && main.store.selectedTabID == first
                        && main.tabSwitcher === guardedSwitcher && guardedSwitcher.isActive
                        && !guardedSwitcher.items.contains(where: { $0.id == guarded.id })
                        && guardedSwitcher.session.focusedItemID != guarded.id,
                          "Leave waits for real CEF close before removing and rebuilding the highlighted card")
                    let nativeSourceFocus = await until(10) { main.browsers.runtime(for: first)?.hostWindow === NSApp.keyWindow }
                    let domSourceFocus = await evaluate(main.browsers.runtime(for: first)?.browser, "document.hasFocus()") as? Bool == true
                    let sourceHost = main.browsers.runtime(for: first)?.hostWindow
                    check(nativeSourceFocus && domSourceFocus,
                          "Beforeunload completion returns native and DOM focus to the unchanged source",
                          ["appActive": NSApp.isActive,
                           "frontmostPID": NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1,
                           "processPID": ProcessInfo.processInfo.processIdentifier,
                           "keyWindow": NSApp.keyWindow?.windowNumber ?? -1,
                           "hostNumber": sourceHost?.windowNumber ?? -1,
                           "mainWindow": NSApp.mainWindow?.windowNumber ?? -1,
                           "ownerWindow": owner.windowNumber,
                           "windowVisible": owner.isVisible,
                           "sourceHostVisible": sourceHost?.isVisible ?? false,
                           "currentSelected": main.store.selectedTabID?.uuidString ?? "nil",
                           "sourceID": first.uuidString,
                           "nativeSourceFocus": nativeSourceFocus,
                           "domSourceFocus": domSourceFocus])
                }
                guardedSwitcher.cancel()
            } else { check(false, "Beforeunload probe creates a held switcher session") }
        }
        // Retire a failed test without leaving a confirmation or a handler
        // behind; all assertions above remain recorded as failures.
        if let alert = main.testingBeforeUnloadAlert {
            alert.buttons.first(where: { $0.title == "Cancel" })?.performClick(nil)
            _ = await until(10) { main.testingBeforeUnloadAlert == nil }
        }
        main.tabSwitcher?.cancel()
        if main.store.item(guarded.id) != nil {
            _ = await evaluate(guardedBrowser, "window.onbeforeunload=null;true")
            main.closeTab(guarded.id)
        }
        stage = "awaiting-system-control-release"; save()
        _ = await until(120) { !NSEvent.modifierFlags.contains(.control) }
        for reverse in [false, true] {
            _ = await select(second); let browser = await select(first)
            _ = await evaluate(browser, "window.keys=[];window.consume=true;document.getElementById('editor').focus();true")
            let entrySource = main.store.selectedTabID
            let visibleCandidates = main.store.tabSwitcherCandidates().filter { !$0.isHidden }
            let expectedInitial = reverse ? visibleCandidates.last?.id : second
            stage = reverse ? "awaiting-physical-backward" : "awaiting-physical-forward"; save()
            let started = await until(120) { main.tabSwitcher != nil }
            check(started, reverse ? "System Control-Shift-Tab enters from focused real CEF"
                  : "System Control-Tab enters despite a consuming webpage")
            guard started, let physical = main.tabSwitcher else { break }
            await pause(0.16)
            details[reverse ? "physicalBackwardInitial" : "physicalForwardInitial"] = physical.session.focusedItemID?.uuidString ?? "nil"
            check(expectedInitial != nil && physical.session.focusedItemID == expectedInitial,
                  reverse ? "One system backward shortcut initially highlights the final visible candidate"
                    : "One system forward shortcut initially highlights the previous tab exactly once",
                  ["expected": expectedInitial?.uuidString ?? "nil",
                   "actual": physical.session.focusedItemID?.uuidString ?? "nil"])
            check(physical.isVisible && main.store.selectedTabID == entrySource,
                  "System held modifier presents previews without committing")
            let escapedKeys = await evaluate(browser, "window.keys.filter(e=>e.ctrl&&e.key==='Tab').length") as? NSNumber
            check(escapedKeys?.intValue == 0, "Preferred Crack Control-Tab is not delivered to consuming DOM")
            if !reverse {
                let initialPhysical = physical.session.focusedItemID
                let initialIndex = visibleCandidates.firstIndex { $0.id == initialPhysical }
                let expectedNext = initialIndex.flatMap { index in
                    visibleCandidates.isEmpty ? nil : visibleCandidates[(index + 1) % visibleCandidates.count].id
                }
                stage = "physical-forward-ready-cycle"; save()
                let advanced = await until(10) { physical.isActive && physical.session.focusedItemID != initialPhysical }
                check(advanced && expectedNext != nil && physical.session.focusedItemID == expectedNext,
                      "System Tab under held Control advances one visible candidate",
                      ["expected": expectedNext?.uuidString ?? "nil",
                       "actual": physical.session.focusedItemID?.uuidString ?? "nil"])
                stage = "physical-forward-ready-reverse"; save()
                let restored = await until(10) { physical.isActive && physical.session.focusedItemID == initialPhysical }
                check(advanced && restored, "System Shift-Tab under held Control reverses to the initial candidate")
            }
            stage = reverse ? "physical-backward-ready-release" : "physical-forward-ready-release"; save()
            let target = physical.session.focusedItemID
            let ended = await until(120) { main.tabSwitcher == nil }
            check(ended && main.store.selectedTabID == target,
                  "System modifier release commits the visible highlighted target")
            check(await evaluate(main.currentBrowser, "document.hasFocus()") as? Bool == true,
                  "System completion restores real DOM focus")
        }
        main.tabSwitcher?.cancel()
        stage = "activity-clock-close-probe"; save()
        let auxiliary = main.app.createMainWindow(show: true)
        let closingClock = auxiliary.testingTabSwitcherActivityTimer
        auxiliary.close()
        _ = await until(8) { closingClock?.isValid == false }
        check(closingClock != nil && closingClock?.isValid == false,
              "Closing an auxiliary window invalidates its activity clock")
        main.showWindow(nil)
        _ = await select(first)
        stage = "complete"; complete = true; save()
        if Bundle.main.object(forInfoDictionaryKey: "CRACKTabSwitcherLabQuit") as? Bool == true { NSApp.terminate(nil) }
    }
}
#endif
