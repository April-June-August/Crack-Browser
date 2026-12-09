#if CRACK_SIDEBAR_LAB
import AppKit
import CrackCEF

/// Isolated, bounded integration. App-local NSEvents are not physical hardware
/// input. Only the final phase reads a real system modifier held by the operator.
@MainActor enum LinkInteractionLab {
    static func run(main: MainWindowController) async {
        let environment = ProcessInfo.processInfo.environment
        let marker = AppPaths.file("link-interaction-lab.json")
        guard AppPaths.supportDir.lastPathComponent.hasPrefix("crack-link-interaction-"),
              let data = try? Data(contentsOf: marker),
              let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              config["synthetic"] as? Bool == true,
              let base = config["baseURL"] as? String, base == "http://127.0.0.1:18778/",
              let directory = config["downloadDirectory"] as? String,
              URL(fileURLWithPath: directory).standardizedFileURL.path.hasPrefix(AppPaths.supportDir.standardizedFileURL.path + "/") else { return }
        let output = environment["CRACK_LINK_INTERACTION_LAB_OUTPUT"]
            ?? (Bundle.main.object(forInfoDictionaryKey: "CRACKLinkInteractionLabOutput") as? String)
            ?? AppPaths.file("link-interaction-result.json").path
        var rows: [[String: Any]] = [], stage = "startup"
        var observedWindows: [[String: Any]] = []
        func save(_ complete: Bool = false) {
            let result: [String: Any] = ["kind": "isolated AppKit / real CEF link and download integration",
                "complete": complete, "stage": stage, "physicalHardwareInput": false,
                "globalMouseInjection": false, "mandatorySystemOptionPhase": true,
                "appActive": NSApp.isActive, "keyWindow": NSApp.keyWindow?.windowNumber ?? -1,
                "passed": complete && rows.allSatisfy { $0["passed"] as? Bool == true },
                "checks": rows, "observedNewDownloadWindows": observedWindows,
                "downloadDirectory": directory, "downloadFiles": files()]
            try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                .write(to: URL(fileURLWithPath: output), options: .atomic)
        }
        func check(_ value: Bool, _ name: String, _ details: [String: Any] = [:]) {
            rows.append(["name": name, "passed": value, "details": details]); save()
        }
        func pause(_ seconds: Double = 0.15) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        func until(_ seconds: Double = 10, _ predicate: () -> Bool) async -> Bool {
            let deadline = ProcessInfo.processInfo.systemUptime + seconds
            while !predicate(), ProcessInfo.processInfo.systemUptime < deadline { await pause(0.05) }
            return predicate()
        }
        func evaluate(_ browser: CrackBrowser?, _ script: String) async -> Any? {
            guard let browser else { return nil }
            var result: Any?, done = false
            browser.evaluateJavaScript(script) { value, _ in result = value; done = true }
            _ = await until(8) { done }; return result
        }
        func files() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []).sorted()
        }
        func ready(_ id: UUID) async -> CrackBrowser? {
            let found = await until { main.browsers.runtime(for: id)?.hostWindow != nil
                && main.browsers.runtime(for: id)?.browser.isLoading == false }
            return found ? main.browsers.runtime(for: id)?.browser : nil
        }
        func newSource(_ title: String, pinned: Bool = false) async -> (UUID, CrackBrowser?) {
            let item = main.store.createTab(url: base + "?source=" + title.replacingOccurrences(of: " ", with: "-"),
                                           title: title, pinned: pinned)
            main.refresh(); let browser = await ready(item.id); await pause(0.3)
            browser?.hostWindow?.makeKey(); browser?.setFocused(true)
            return (item.id, browser)
        }
        func point(_ browser: CrackBrowser?, _ id: String) async -> NSPoint? {
            guard let window = browser?.hostWindow,
                  let result = await evaluate(browser, "(() => { const e=document.getElementById('\(id)'); if(!e)return null; const r=e.getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2,w:innerWidth,h:innerHeight};})()") as? [String: NSNumber],
                  let x = result["x"], let y = result["y"], let width = result["w"], let height = result["h"],
                  width.doubleValue > 0, height.doubleValue > 0 else { return nil }
            return NSPoint(x: window.frame.minX + CGFloat(x.doubleValue / width.doubleValue) * window.frame.width,
                           y: window.frame.maxY - CGFloat(y.doubleValue / height.doubleValue) * window.frame.height)
        }
        func click(_ browser: CrackBrowser?, _ point: NSPoint?, flags: NSEvent.ModifierFlags = []) -> Bool {
            guard let window = browser?.hostWindow, let point else { return false }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: point),
                    modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseDown ? 1 : 0) else { return false }
                NSApp.postEvent(event, atStart: false)
            }
            return true
        }
        func inputProof(_ browser: CrackBrowser?, label: String) async {
            _ = await evaluate(browser, "scrollTo(0,0);true"); await pause(0.1)
            browser?.hostWindow?.makeKey(); browser?.setFocused(true)
            let before = (await evaluate(browser, "window.__clicks || 0") as? NSNumber)?.intValue ?? -1
            let submitted = click(browser, await point(browser, "click-proof"))
            await pause(0.35)
            let after = (await evaluate(browser, "window.__clicks || 0") as? NSNumber)?.intValue ?? -1
            check(submitted && before >= 0 && after == before + 1, label + ": app-local mouse reaches real CEF DOM", ["before": before, "after": after])
            guard let page = browser?.hostWindow, let center = await point(browser, "click-proof"),
                  let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -180, wheel2: 0, wheel3: 0) else {
                check(false, label + ": construct local native wheel payload"); return
            }
            cg.location = NSPoint(x: center.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - center.y)
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(page.windowNumber))
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(page.windowNumber))
            guard let event = NSEvent(cgEvent: cg) else { check(false, label + ": wrap local native wheel payload"); return }
            let wheelBefore = (await evaluate(browser, "window.__wheels || 0") as? NSNumber)?.intValue ?? -1
            // Deliberately send only inside this app. No CGEvent.post or system
            // mouse movement is used; geometry coverage is checked separately.
            page.sendEvent(event)
            await pause(0.35)
            let wheelAfter = (await evaluate(browser, "window.__wheels || 0") as? NSNumber)?.intValue ?? -1
            let scroll = (await evaluate(browser, "scrollY") as? NSNumber)?.doubleValue ?? -1
            check(wheelBefore >= 0 && wheelAfter > wheelBefore && scroll > 0,
                  label + ": app-local native wheel reaches real CEF and scrolls", ["wheelBefore": wheelBefore, "wheelAfter": wheelAfter, "scrollY": scroll])
            _ = await evaluate(browser, "scrollTo(0,0);true")
        }
        func overlayInvariant(_ browser: CrackBrowser?, _ label: String) {
            guard let page = browser?.hostWindow else { check(false, label + ": source host available"); return }
            let covering = (main.window?.childWindows ?? []).filter {
                $0 is NSPanel && $0.isVisible && $0.frame.width > page.frame.width * 0.5
                    && $0.frame.height > page.frame.height * 0.5
            }
            check(covering.allSatisfy(\.ignoresMouseEvents), label + ": no interactive page-sized panel",
                  ["panels": covering.map { ["number": $0.windowNumber, "class": NSStringFromClass(type(of: $0)), "ignoresMouseEvents": $0.ignoresMouseEvents] }])
        }
        func finish() {
            stage = "complete"; save(true)
            if environment["CRACK_LINK_INTERACTION_LAB_QUIT"] == "1"
                || Bundle.main.object(forInfoDictionaryKey: "CRACKLinkInteractionLabQuit") as? Bool == true { NSApp.terminate(nil) }
        }
        stage = "waiting-for-activation"; save()
        let activated = await until(90) { NSApp.isActive && NSApp.keyWindow != nil }
        check(activated, "App is active with an existing key window before integration")
        guard activated else { finish(); return }
        await pause(0.5)
        let store = main.store
        check(store.profile(store.focusedProfileID)?.downloadDirectory == directory,
              "All normal downloads use the fresh isolated fixture directory")
        let initialFiles = files()
        stage = "programmatic-routing-controls"; save()
        let (sourceID, source) = await newSource("routing-controls")
        check(source != nil, "Programmatic routing control has a loaded real CEF source")
        guard let source else { finish(); return }
        let option = NSEvent.ModifierFlags.option.rawValue
        let optionCommand = NSEvent.ModifierFlags([.option, .command]).rawValue
        let initialURL = source.currentURL
        let handled = main.browsers.browser(source, handleModifiedLinkURL: base + "page?case=option-control",
            disposition: .download, modifierFlags: option)
        main.refresh(); await pause(0.4)
        var panes = store.paneTabIDs(for: sourceID)
        check(handled && panes.count == 2 && panes.first == sourceID, "Injected-flag control: Option creates a source-preserving two-pane split")
        let firstDestination = panes.last
        if let id = firstDestination { _ = await ready(id) }
        check(firstDestination.flatMap { main.browsers.runtime(for: $0)?.browser.currentURL }.map { $0.contains("option-control") } == true,
              "Injected-flag control: destination actually loads in CEF")
        check(source.currentURL == initialURL && !source.isClosed, "Injected-flag control: source document stays live at original URL")
        let beforeThird = panes
        let explicit = main.browsers.browser(source, handleModifiedLinkURL: base + "page?case=explicit-split",
            disposition: .splitView, modifierFlags: 0)
        main.refresh(); await pause(0.4); panes = store.paneTabIDs(for: sourceID)
        check(explicit && panes.count == 3 && Array(panes.prefix(2)) == beforeThird, "Explicit native split disposition appends after existing panes")
        store.settings.optionCommandClickLittleArcEntryPointEnabled = false
        let beforeFourth = panes
        let fourth = main.browsers.browser(source, handleModifiedLinkURL: base + "page?case=option-command-split",
            disposition: .newBackgroundTab, modifierFlags: optionCommand)
        main.refresh(); await pause(0.4); panes = store.paneTabIDs(for: sourceID)
        check(fourth && panes.count == 4 && Array(panes.prefix(3)) == beforeFourth, "Injected-flag control: disabled Little Crack preference appends fourth pane")
        let tabsBeforeLimit = store.allTabs().count
        let limit = main.browsers.browser(source, handleModifiedLinkURL: base + "page?case=over-limit",
            disposition: .download, modifierFlags: option)
        check(limit && store.paneTabIDs(for: sourceID) == panes && store.allTabs().count == tabsBeforeLimit,
              "Four-pane limit handles the action without a fifth pane or fallback tab")
        store.settings.optionCommandClickLittleArcEntryPointEnabled = true
        let littleCount = main.app.littleWindows.count
        let littleHandled = main.browsers.browser(source, handleModifiedLinkURL: base + "page?case=little-control",
            disposition: .newBackgroundTab, modifierFlags: optionCommand)
        _ = await until { main.app.littleWindows.count > littleCount && main.app.littleWindows.last?.browser?.isLoading == false
            && main.app.littleWindows.last?.browser?.hostWindow != nil }
        let little = main.app.littleWindows.last
        check(littleHandled && main.app.littleWindows.count == littleCount + 1
              && little?.browser?.currentURL.contains("little-control") == true,
              "Injected-flag control: enabled Option+Command opens a real loaded Little Crack")
        check(little?.browser?.profileCachePath == source.profileCachePath, "Little Crack retains source Profile identity")
        little?.window?.close(); await pause(0.3)
        check(files() == initialFiles, "Routing controls produce no unexpected download files")

        let (pinnedID, pinnedBrowser) = await newSource("pinned-source", pinned: true)
        let pinnedParent = store.item(pinnedID)?.parentID
        let pinnedHandled = pinnedBrowser.map { main.browsers.browser($0, handleModifiedLinkURL: base + "page?case=pinned-option", disposition: .download, modifierFlags: option) } ?? false
        main.refresh(); await pause(0.4)
        let visible = store.visiblePaneTabIDs(in: store.focusedSpaceID)
        check(pinnedHandled && store.isPinned(pinnedID) && store.item(pinnedID)?.parentID == pinnedParent,
              "Pinned source remains in its original pinned container")
        check(visible.count == 2 && visible.first != pinnedID
              && visible.first.flatMap { store.item($0)?.tab?.activeTabBeforeCreationID } == pinnedID,
              "Pinned split uses Arc's source-copy model")

        stage = "download-and-input"; save()
        let (downloadSourceID, downloadSource) = await newSource("download-source")
        guard let downloadSource else { check(false, "Real download source loads"); finish(); return }
        let synthetic = CrackDownloadInfo()
        synthetic.identifier = UInt32.max - 1; synthetic.url = base + "synthetic"
        synthetic.fullPath = directory + "/synthetic-proof.txt"; synthetic.suggestedName = "synthetic-proof.txt"
        synthetic.receivedBytes = 3; synthetic.totalBytes = 10; synthetic.percent = 30; synthetic.state = .inProgress
        main.browserManager(download: synthetic, profileID: store.focusedProfileID); await pause(0.2)
        overlayInvariant(downloadSource, "During synthetic progress")
        check(main.downloads.entries.first(where: { $0.name == "synthetic-proof.txt" })?.percent == 30,
              "Download Center receives progress")
        let keyBefore = NSApp.keyWindow
        synthetic.state = .complete; synthetic.percent = 100
        main.browserManager(download: synthetic, profileID: store.focusedProfileID); await pause(0.2)
        check(NSApp.keyWindow === keyBefore, "Download updates preserve the key window")
        await inputProof(downloadSource, label: "During terminal download update")
        if let probe = await point(downloadSource, "click-proof"), NSApp.isActive {
            let number = NSWindow.windowNumber(at: probe, belowWindowWithWindowNumber: 0)
            check(number == downloadSource.hostWindow?.windowNumber,
                  "Active WindowServer hit probe outside card resolves the actual page window",
                  ["observedWindow": number, "pageWindow": downloadSource.hostWindow?.windowNumber ?? -1,
                   "scope": "If another app/window occludes this point, this assertion remains failed; no relaxed fallback."])
        } else { check(false, "Active WindowServer hit probe is available") }
        let priorWindows = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
        var observedWindowIDs: Set<Int> = []
        for (anchorID, name) in [("attachment", "normal.txt"),
                                 ("redirect-attachment", "redirect.txt"),
                                 ("post-button", "post.txt")] {
            stage = "download-native-" + anchorID; save()
            // Each file must originate from its own accepted native user click.
            // Repeated location.assign()/form.submit() calls instead exercise
            // Chromium's automatic-multiple-download permission policy.
            _ = await evaluate(downloadSource, "document.getElementById('\(anchorID)').scrollIntoView({block:'center'});true")
            await pause(0.1)
            downloadSource.hostWindow?.makeKey(); downloadSource.setFocused(true)
            let clickScript = "window.__events.filter(e=>e.id==='\(anchorID)'&&e.type==='click'&&e.trusted).length"
            let beforeClick = (await evaluate(downloadSource, clickScript) as? NSNumber)?.intValue ?? -1
            let submitted = click(downloadSource, await point(downloadSource, anchorID))
            await pause(0.2)
            let afterClick = (await evaluate(downloadSource, clickScript) as? NSNumber)?.intValue ?? -1
            check(submitted && beforeClick >= 0 && afterClick > beforeClick,
                  "Real attachment starts from an app-local trusted native click: " + name,
                  ["anchorID": anchorID, "trustedClicksBefore": beforeClick, "trustedClicksAfter": afterClick])
            let downloaded = await until(12) { files().contains(name) }
            check(downloaded, "Real server attachment downloads: " + name)
            for _ in 0..<5 {
                await pause(0.1)
                for window in NSApp.windows where window.isVisible && !window.ignoresMouseEvents
                    && !priorWindows.contains(window.windowNumber)
                    && observedWindowIDs.insert(window.windowNumber).inserted {
                    observedWindows.append(["number": window.windowNumber, "class": NSStringFromClass(type(of: window)),
                                            "title": window.title, "frame": NSStringFromRect(window.frame)])
                }
            }
        }
        check(observedWindows.isEmpty, "Real downloads create no additional visible Chromium automatic bubble", ["newWindows": observedWindows])
        overlayInvariant(downloadSource, "After real downloads")
        await inputProof(downloadSource, label: "After real downloads")
        let (_, otherBrowser) = await newSource("other-tab-after-download")
        await inputProof(otherBrowser, label: "Other tab after downloads")
        store.selectTab(downloadSourceID); main.refresh(); await pause(0.4)
        _ = await ready(downloadSourceID)
        let completedNames = Set(main.downloads.entries.filter { $0.state == .complete }.map(\.name))
        check(completedNames.isSuperset(of: ["normal.txt", "redirect.txt", "post.txt"]),
              "Completed Chromium attachments remain available in Download Center")
        overlayInvariant(downloadSource, "After terminal updates")
        await inputProof(downloadSource, label: "After terminal updates")

        stage = "prepare-native-option"; save()
        let (nativeID, nativeSource) = await newSource("native-option-source")
        let second = store.createTab(url: base + "page?case=native-second", title: "Native second", select: false)
        let third = store.createTab(url: base + "page?case=native-third", title: "Native third", select: false)
        _ = store.createSplit(with: [nativeID, second.id, third.id], at: nativeID)
        store.selectTab(nativeID); main.refresh()
        _ = await ready(nativeID); _ = await ready(second.id); _ = await ready(third.id); await pause(0.7)
        let nativeBefore = store.paneTabIDs(for: nativeID), filesBefore = files()
        let cancelledPoint = await point(nativeSource, "cancelled")
        let shortPoint = await point(nativeSource, "short")
        let nativePrepared = nativeSource != nil && nativeBefore.count == 3 && cancelledPoint != nil && shortPoint != nil
        check(nativePrepared, "Mandatory native Option phase has three loaded panes and both actual link rectangles")
        guard nativePrepared else { finish(); return }
        nativeSource?.hostWindow?.makeKey(); nativeSource?.setFocused(true)
        stage = "waiting-for-option"; save()
        let optionHeld = await until(90) {
            NSEvent.modifierFlags.contains(.option) && NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty
        }
        check(optionHeld, "Mandatory real system Option phase triggered before90-second timeout")
        guard optionHeld else { finish(); return }
        stage = "native-option-running"; save()
        let nativeFlags = NSEvent.modifierFlags
        let cancelledPosted = click(nativeSource, cancelledPoint, flags: nativeFlags)
        await pause(0.4)
        let cancelledSeen = (await evaluate(nativeSource, "window.__events.filter(e=>e.id==='cancelled'&&e.type==='click'&&e.alt).length") as? NSNumber)?.intValue ?? 0
        check(cancelledPosted && cancelledSeen > 0 && store.paneTabIDs(for: nativeID) == nativeBefore && files() == filesBefore,
              "System Option plus app-local native click respects website preventDefault", ["nativeFlags": nativeFlags.rawValue, "observedClicks": cancelledSeen])
        let stillHeld = NSEvent.modifierFlags.contains(.option)
        let posted = stillHeld && click(nativeSource, shortPoint, flags: NSEvent.modifierFlags)
        let actualRouted = await until(12) { store.paneTabIDs(for: nativeID).count == 4 }
        let nativeAfter = store.paneTabIDs(for: nativeID)
        if let last = nativeAfter.last { _ = await ready(last) }
        check(posted && actualRouted && Array(nativeAfter.prefix(3)) == nativeBefore,
              "System Option plus app-local native link click traverses real Chromium CanDownload and appends fourth pane last",
              ["before": nativeBefore.map(\.uuidString), "after": nativeAfter.map(\.uuidString), "systemModifierWithTargetedAppKitMouse": true])
        await pause(0.6)
        check(files() == filesBefore, "Real native Option path creates no HTML download")
        check(nativeAfter.last.flatMap { main.browsers.runtime(for: $0)?.browser.currentURL }.map { $0.contains("case=short") } == true,
              "Real native Option destination loads correct local target")
        if let destinationID = nativeAfter.last, let destination = main.browsers.runtime(for: destinationID)?.browser {
            check(store.selectedTabID == destinationID && main.browsers.visibleTabID == destinationID,
                  "New native split destination remains selected after window setup settles",
                  ["expected": destinationID.uuidString, "selected": store.selectedTabID?.uuidString ?? "",
                   "visible": main.browsers.visibleTabID?.uuidString ?? ""])
            check(NSApp.keyWindow === destination.hostWindow,
                  "New native split destination owns the key page window",
                  ["key": NSApp.keyWindow?.windowNumber ?? -1, "destination": destination.hostWindow?.windowNumber ?? -1])
            let documentFocused = await evaluate(destination, "document.hasFocus()") as? Bool
            check(documentFocused == true, "New native split destination DOM has keyboard focus")
            nativeSource?.hostWindow?.makeKey(); nativeSource?.setFocused(true)
            await pause(0.15)
            check(store.selectedTabID == nativeID && main.browsers.visibleTabID == nativeID,
                  "Explicit native focus outside window setup can select another existing pane")
        } else { check(false, "Native destination available for focus regression") }
        finish()
    }
}
#endif
