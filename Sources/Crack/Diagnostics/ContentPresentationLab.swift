#if CRACK_SIDEBAR_LAB
import AppKit
import CrackCEF
import UniformTypeIdentifiers

/// Test double calls AppKit destination methods; it does not claim to reproduce
/// the WindowServer's physical drag tracking or native drag-image timing.
@MainActor final class ContentTestDraggingInfo: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingLocation: NSPoint
    var draggingSourceOperationMask: NSDragOperation { [.copy, .move] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    init(value: ContentDropController.Payload, point: NSPoint, window: NSWindow?) {
        draggingLocation = point; draggingDestinationWindow = window
        super.init()
        switch value {
        case .tab(let id): draggingPasteboard.setData(try! JSONEncoder().encode(SidebarDragItem(id: id)), forType: .init(UTType.crackSidebarItem.identifier))
        }
    }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}

@MainActor enum ContentPresentationLab {
    static func run(main: MainWindowController) async {
        guard let output = ProcessInfo.processInfo.environment["CRACK_CONTENT_LAB_OUTPUT"],
              ProcessInfo.processInfo.environment["CRACK_DATA_DIR"]?.contains("crack-peek-") == true else { return }
        var results: [[String: Any]] = []
        var stage = "running"
        func save(_ complete: Bool) {
            let result: [String: Any] = ["kind": "programmatic AppKit destination and live CEF integration",
                "physicalDrag": false, "complete": complete, "checks": results,
                "stage": stage, "appActive": NSApp.isActive,
                "keyWindow": NSApp.keyWindow?.windowNumber ?? -1,
                "keyWindowClass": NSApp.keyWindow.map { NSStringFromClass(type(of: $0)) } ?? "nil",
                "passed": complete && results.allSatisfy { $0["passed"] as? Bool == true }]
            try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                .write(to: URL(fileURLWithPath: output), options: .atomic)
        }
        func check(_ condition: Bool, _ name: String, details: [String: Any] = [:]) {
            var row: [String: Any] = ["name": name, "passed": condition]
            if !details.isEmpty { row["details"] = details }
            results.append(row)
            save(false)
        }
        func pause(_ seconds: Double = 0.4) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        func until(_ condition: () -> Bool) async {
            let deadline = ProcessInfo.processInfo.systemUptime + 8
            while !condition(), ProcessInfo.processInfo.systemUptime < deadline { await pause(0.05) }
        }
        func evaluate(_ browser: CrackBrowser?, _ script: String) async -> Any? {
            guard let browser else { return nil }
            var value: Any?, finished = false
            browser.evaluateJavaScript(script) { result, _ in value = result; finished = true }
            await until { finished }
            return value
        }
        func near(_ a: NSRect, _ b: NSRect, tolerance: CGFloat = 1) -> Bool {
            abs(a.minX - b.minX) < tolerance && abs(a.minY - b.minY) < tolerance
                && abs(a.width - b.width) < tolerance && abs(a.height - b.height) < tolerance
        }
        func sendEscape(to window: NSWindow?) {
            guard let window else { return }
            window.makeKey()
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil,
                                                  characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                  isARepeat: false, keyCode: 53) else { continue }
                NSApp.postEvent(event, atStart: false)
            }
        }
        // Unlike sendEscape(to:), this deliberately leaves AppKit's current
        // key window untouched. Otherwise a focus regression repairs itself
        // before the Escape assertion can observe it.
        func sendEscapeFromCurrentFocus() -> Bool {
            guard let window = NSApp.keyWindow else { return false }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                    isARepeat: false, keyCode: 53) else { return false }
                NSApp.postEvent(event, atStart: false)
            }
            return true
        }
        func postMouse(_ type: NSEvent.EventType, to window: NSWindow?, at screenPoint: NSPoint) -> Bool {
            guard let window, let event = NSEvent.mouseEvent(with: type,
                location: window.convertPoint(fromScreen: screenPoint), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseUp || type == .rightMouseUp || type == .otherMouseUp ? 0 : 1) else { return false }
            NSApp.postEvent(event, atStart: false)
            return true
        }
        func keyIsInPeek(_ browser: CrackBrowser?) -> Bool {
            guard let page = browser?.hostWindow, let panel = page.parent else { return false }
            var window = NSApp.keyWindow
            while let candidate = window {
                if candidate === panel { return true }
                window = candidate.parent
            }
            return false
        }
        func focusDetails(_ browser: CrackBrowser?) -> [String: Any] {
            ["keyWindow": NSApp.keyWindow?.windowNumber ?? -1,
             "keyClass": NSApp.keyWindow.map { NSStringFromClass(type(of: $0)) } ?? "nil",
             "peekWindow": browser?.hostWindow?.windowNumber ?? -1,
             "sourceWindow": main.browsers.visibleRuntime?.hostWindow?.windowNumber ?? -1]
        }
        func exposedSourcePoint(_ controller: PeekController?, window: NSWindow?) -> NSPoint? {
            guard let controller, let window else { return nil }
            let frame = window.frame
            let card = controller.testingCardFrame.offsetBy(dx: controller.testingPanelFrame.minX,
                                                            dy: controller.testingPanelFrame.minY)
            return [NSPoint(x: frame.minX + 4, y: frame.midY),
                    NSPoint(x: frame.maxX - 4, y: frame.midY),
                    NSPoint(x: frame.minX + 4, y: frame.minY + 36),
                    NSPoint(x: frame.maxX - 4, y: frame.minY + 36)]
                .first { frame.insetBy(dx: 2, dy: 2).contains($0) && !card.contains($0) }
        }
        if ProcessInfo.processInfo.environment["CRACK_CONTENT_LAB_WAIT_FOR_ACTIVATION"] == "1" {
            stage = "waiting-for-activation"
            save(false)
            let deadline = ProcessInfo.processInfo.systemUptime + 90
            let readyFile = ProcessInfo.processInfo.environment["CRACK_CONTENT_LAB_READY_FILE"]
            func externallyVerified() -> Bool {
                readyFile.map { FileManager.default.fileExists(atPath: $0) } ?? true
            }
            while !(NSApp.isActive && NSApp.keyWindow != nil && externallyVerified()), ProcessInfo.processInfo.systemUptime < deadline {
                await pause(0.1)
            }
            let activated = NSApp.isActive && NSApp.keyWindow != nil && externallyVerified()
            stage = activated ? "running" : "activation-timeout"
            check(activated, "Optional startup activation guard observes an active app and existing key window before input tests",
                  details: ["appActive": NSApp.isActive,
                            "keyWindow": NSApp.keyWindow?.windowNumber ?? -1,
                            "keyClass": NSApp.keyWindow.map { NSStringFromClass(type(of: $0)) } ?? "nil",
                            "activationWaitLimitSeconds": 90,
                            "focusWasChangedByGuard": false])
            if !activated {
                // Leave the single failed precondition visible, without running
                // a cascade of keyboard assertions in an inactive application.
                save(true)
                main.store.settings.warnBeforeQuitting = false
                NSApp.terminate(nil)
                return
            }
        }
        await pause(1)
        let store = main.store
        let parent = store.createTab(url: "http://127.0.0.1:8765/index.html", title: "Lab parent")
        main.refresh()
        await until { main.browsers.runtime(for: parent.id)?.browser.hostWindow != nil && main.browsers.runtime(for: parent.id)?.browser.isLoading == false }
        store.selectTab(parent.id); main.refresh(); await pause()
        let source = main.browsers.runtime(for: parent.id)?.browser
        let initialCount = store.allTabs().count
        if ProcessInfo.processInfo.environment["CRACK_CONTENT_LAB_CASE"] == "peek-cache" {
            stage = "peek-cache"
            let second = store.createTab(url: "http://127.0.0.1:8765/second.html", title: "Other Peek source", select: false)
            let firstBrowser = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id, popup: false)
            await until { main.peek?.session.phase == .presented && firstBrowser?.hostWindow != nil && firstBrowser?.isLoading == false }
            let first = main.peek
            let proofScript = "JSON.stringify({marker:window.__peekCacheMarker,origin:performance.timeOrigin,url:location.href,length:history.length})"
            _ = await evaluate(firstBrowser, "window.__peekCacheMarker='first'; history.pushState({},'', '#cache-history'); true")
            await until { firstBrowser?.canGoBack == true }
            let firstProof = await evaluate(firstBrowser, proofScript) as? String
            check(first != nil && firstBrowser?.canGoBack == true && firstProof != nil,
                  "Retained Peek fixture has live DOM and a real Chromium history entry")
            store.selectTab(second.id); main.refresh(); await pause()
            check(main.peek == nil && first?.isHiddenForSourceSelection == true,
                  "Selecting another source removes the active Peek presentation")
            check(firstBrowser?.isClosed == false && firstBrowser?.hostWindow?.isVisible == false
                  && first?.testingSourceRestored == true && first?.testingSourceInputBlocked == false,
                  "Hidden Peek retains its browser while restoring the old source and releasing its input blocker")
            let secondBrowser = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: second.id, popup: false)
            await until { main.peek?.session.phase == .presented && secondBrowser?.hostWindow != nil && secondBrowser?.isLoading == false }
            let secondPeek = main.peek
            check(secondPeek != nil && secondPeek !== first && secondBrowser !== firstBrowser,
                  "Different source IDs retain independent Peek browsers")
            store.selectTab(parent.id); main.refresh()
            await until { main.peek === first && first?.isHiddenForSourceSelection == false }
            let restoredProof = await evaluate(firstBrowser, proofScript) as? String
            check(main.peek === first && main.peek?.browser === firstBrowser && firstBrowser?.isClosed == false,
                  "Returning to a source restores the exact retained controller and Chromium browser")
            check(firstProof == restoredProof && firstBrowser?.canGoBack == true,
                  "Source selection preserves Peek DOM, document time origin, URL and history")
            check(secondPeek?.isHiddenForSourceSelection == true && secondBrowser?.isClosed == false,
                  "Restoring one source hides and retains the other source's Peek")
            store.pinTab(parent.id); main.refresh(); await pause()
            check(main.peek === first && first?.session.parentID == parent.id,
                  "Pinning the same source ID retains its Peek association")
            let movedSpace = store.createSpace(title: "Retained Peek Space", emoji: "", focus: false, profileID: first?.session.profileID)
            store.moveTab(parent.id, toSpace: movedSpace.id)
            store.focusSpace(movedSpace.id); store.selectTab(parent.id); main.refresh()
            await until { main.peek === first && first?.session.spaceID == movedSpace.id }
            check(main.peek === first && first?.session.spaceID == movedSpace.id && first?.browser === firstBrowser,
                  "Moving the source into a same-profile Space keeps its ID association and updates presentation context")
            store.archiveTab(second.id, reason: .manual); main.refresh()
            await until { secondBrowser?.isClosed == true }
            check(secondBrowser?.isClosed == true && main.peek === first,
                  "CEF removed-source guard closes only the invalid hidden owner")
            let replacementBrowser = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id, popup: false)
            await until { main.peek?.session.phase == .presented && replacementBrowser?.hostWindow != nil }
            check(firstBrowser?.isClosed == true && main.peek !== first && main.peek?.browser === replacementBrowser,
                  "Replacing a source's Peek retires its previous browser without confusing the new cache entry")
            main.peek?.dismissImmediately(); main.refresh(); await pause()
            store.selectTab(parent.id); main.refresh(); await pause()
            check(main.peek == nil && replacementBrowser?.isClosed == true,
                  "A committed dismissal removes the source association and cannot be restored by selection")
            check(store.allTabs().count == initialCount,
                  "Retained Peek browsers never become extra sidebar tabs")
            stage = "complete"
            save(true)
            store.settings.warnBeforeQuitting = false
            NSApp.terminate(nil)
            return
        }
        let transient = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id, popup: false)
        await until { main.peek?.session.phase == .presented && transient?.hostWindow != nil && transient?.isLoading == false }
        check(main.peek?.session.phase == .presented && store.allTabs().count == initialCount, "Peek presents without a sidebar model")
        main.peek?.promote(); main.peek?.promote()
        main.window?.setContentSize(NSSize(width: 1220, height: 820))
        await until { main.peek == nil && main.currentBrowser === transient }
        check(main.peek == nil && main.currentBrowser === transient, "Promotion during resize adopts the exact browser")
        check(store.allTabs().count == initialCount + 1, "Repeated promotion creates one tab")
        store.selectTab(parent.id); main.refresh(); await pause()
        check(main.currentBrowser === source, "Parent browser survives Peek")
        let liveBeforeEarlyDismiss = CrackCEFRuntime.liveBrowserCount()
        _ = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id, popup: false)
        main.peek?.requestDismiss(); await pause(0.6)
        check(main.peek == nil && store.allTabs().count == initialCount + 1, "Dismiss during presentation creates no tab")
        await until { CrackCEFRuntime.liveBrowserCount() == liveBeforeEarlyDismiss }
        check(CrackCEFRuntime.liveBrowserCount() == liveBeforeEarlyDismiss, "Late browser creation after dismissal leaves no live orphan")

        // These checks exercise the real panel/Chromium window family and event
        // queue. They are programmatic key events, not physical keyboard input.
        _ = await evaluate(source, "window.__crackPeekProof='survived'; document.body.style.minHeight='4000px'; window.scrollTo(0,137); true")
        await pause(0.1)
        let sourceProofScript = "JSON.stringify({marker:window.__crackPeekProof,scrollY:window.scrollY,origin:performance.timeOrigin,url:location.href})"
        let sourceProof = await evaluate(source, sourceProofScript) as? String
        let retainedFrame = source?.hostWindow?.frame
        let contentOnScreen = main.window!.convertToScreen(main.shell.contentContainer.convert(main.shell.contentContainer.bounds, to: nil))
        let linkRect = NSRect(x: contentOnScreen.minX + contentOnScreen.width * 0.28,
                              y: contentOnScreen.minY + contentOnScreen.height * 0.72, width: 91, height: 19)
        let anchored = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id, popup: false, sourceRect: linkRect)
        await until { main.peek?.session.phase == .presented && anchored?.hostWindow != nil && anchored?.isLoading == false }
        let anchoredController = main.peek
        let containerOnScreen = main.window!.convertToScreen(main.shell.convert(main.shell.contentsContainerFrame, to: nil))
        let expectedTarget = linkRect.offsetBy(dx: -containerOnScreen.minX, dy: -containerOnScreen.minY)
        let windowFrame = main.window!.frame
        check(anchoredController.map { near($0.testingPanelFrame, containerOnScreen) } == true
              && abs(containerOnScreen.height - windowFrame.height) < 1 && abs(containerOnScreen.maxX - windowFrame.maxX) < 1
              && containerOnScreen.minX >= contentOnScreen.minX - 1,
              "Peek overlay covers the window contents container: full height, to the trailing edge, excluding the sidebar",
              details: ["panel": anchoredController.map { NSStringFromRect($0.testingPanelFrame) } ?? "nil",
                        "container": NSStringFromRect(containerOnScreen), "window": NSStringFromRect(windowFrame)])
        if let anchoredController {
            let panel = anchoredController.testingPanelFrame
            let card = anchoredController.testingCardFrame
            check(abs(card.width - panel.width * 0.8) <= 1 && abs(card.minY - 12) <= 0.5 && abs(card.height - (panel.height - 24)) <= 1
                  && abs(card.midX - panel.width / 2) <= 0.5,
                  "Peek card is 80 percent of the container width, 12 pt from its top and bottom",
                  details: ["panel": NSStringFromRect(panel), "card": NSStringFromRect(card)])
        }
        check(anchoredController.map { near($0.testingSourceTarget, expectedTarget) } == true,
              "Link origin is converted from screen coordinates into the content panel")
        check(source?.isClosed == false && source?.hostWindow?.frame == retainedFrame,
              "Opening Peek retains the source browser and native viewport geometry")
        check(anchoredController?.testingControlFrames.count == 3,
              "Peek exposes all three native action controls")
        sendEscape(to: anchored?.hostWindow?.parent)
        await until { main.peek == nil }
        check(main.peek == nil && anchoredController?.testingSourceRestored == true,
              "Escape routed through the native Peek panel dismisses and restores the source")
        check(main.browsers.runtime(for: parent.id)?.browser === source && source?.isClosed == false
              && source?.hostWindow?.frame == retainedFrame,
              "Dismissal preserves source identity, liveness and native geometry")
        let sourceAfterDismiss = await evaluate(source, sourceProofScript) as? String
        check(sourceProof != nil && sourceProof == sourceAfterDismiss,
              "Dismissal preserves source DOM, scroll position, URL and document time origin")

        // Targeted AppKit events exercise the source Chromium window even when
        // WindowServer would route a transparent gutter to that child window.
        // A separate CUA run verifies the actual screen hit test. Do not make
        // either the source or Peek key while checking these event sequences.
        _ = await evaluate(source, """
        (() => {
            if (!window.__peekBackgroundEvents) {
                window.__peekBackgroundEvents = [];
                for (const type of ['pointerdown','pointerup','mousedown','mouseup','click','contextmenu','wheel','keydown']) {
                    document.addEventListener(type, event => window.__peekBackgroundEvents.push({
                        type:event.type,button:event.button ?? null,key:event.key ?? null
                    }), true);
                }
            }
            window.__peekBackgroundEvents.length = 0;
            window.__peekBackgroundProof = () => JSON.stringify({
                events:window.__peekBackgroundEvents,selection:String(getSelection()),
                scrollX,scrollY,origin:performance.timeOrigin,token:window.__crackPeekProof,url:location.href
            });
            return true;
        })()
        """)
        let blockedPeek = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id,
                                                  popup: false, sourceRect: linkRect)
        await until { main.peek?.session.phase == .presented && blockedPeek?.hostWindow != nil && blockedPeek?.isLoading == false }
        let blockedController = main.peek
        await pause(0.1)
        let blockedProof = await evaluate(source, "window.__peekBackgroundProof()") as? String
        let sourcePoint = exposedSourcePoint(blockedController, window: source?.hostWindow)
        let blockers = blockedController?.testingSourceBackgroundViews ?? []
        check(blockedController?.testingSourceInputBlocked == true && !blockers.isEmpty && sourcePoint != nil,
              "Presented Peek installs a native source input barrier with an exposed background test point",
              details: ["blockerClasses": blockers.map { NSStringFromClass(type(of: $0)) },
                        "blockerWindows": blockers.map { $0.window?.windowNumber ?? -1 },
                        "sourcePoint": sourcePoint.map(NSStringFromPoint) ?? "nil"])
        if let point = sourcePoint {
            var queued = true
            for type in [NSEvent.EventType.rightMouseDown, .rightMouseDragged, .rightMouseUp,
                         .otherMouseDown, .otherMouseDragged, .otherMouseUp, .leftMouseDragged, .leftMouseUp] {
                queued = postMouse(type, to: source?.hostWindow, at: point) && queued
            }
            await pause(0.2)
            let afterOtherInput = await evaluate(source, "window.__peekBackgroundProof()") as? String
            check(queued && main.peek === blockedController && blockedController?.session.phase == .presented
                  && blockedProof != nil && blockedProof == afterOtherInput,
                  "Source background right, other, drag and mouse-up events neither dismiss Peek nor reach its original page",
                  details: ["before": blockedProof ?? "nil", "after": afterOtherInput ?? "nil"])
            check(keyIsInPeek(blockedPeek), "Non-dismissing background mouse events preserve Peek keyboard focus",
                  details: focusDetails(blockedPeek))

            // NSEvent has no public targeted scroll-wheel constructor. Call the
            // actual native barrier entry with a bounded payload; that method
            // ignores its event fields. This is not a system-scroll injection.
            if let sourceWindow = source?.hostWindow,
               let payload = NSEvent.mouseEvent(with: .leftMouseDown,
                    location: sourceWindow.convertPoint(fromScreen: point), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sourceWindow.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 0) {
                for blocker in blockers { blocker.scrollWheel(with: payload) }
                await pause(0.1)
                let afterNativeScroll = await evaluate(source, "window.__peekBackgroundProof()") as? String
                check(main.peek === blockedController && blockedController?.session.phase == .presented
                      && blockedProof != nil && blockedProof == afterNativeScroll,
                      "Native source barrier scrollWheel entry retains Peek and leaves page scroll and DOM input unchanged",
                      details: ["inputKind": "direct native responder entry; mouse event payload is not read",
                                "before": blockedProof ?? "nil", "after": afterNativeScroll ?? "nil"])
            } else { check(false, "Native source barrier scrollWheel payload is available") }

            if let panel = blockedPeek?.hostWindow?.parent {
                // Exercise AppKit's native sheet boundary without requesting
                // hardware permission or claiming a real permission-dialog test.
                let sheetProbe = NSAlert()
                sheetProbe.messageText = "Synthetic Peek sheet boundary"
                sheetProbe.addButton(withTitle: "Cancel")
                var sheetFinished = false
                sheetProbe.beginSheetModal(for: panel) { _ in sheetFinished = true }
                await until { panel.attachedSheet === sheetProbe.window }
                let sheetDown = postMouse(.leftMouseDown, to: source?.hostWindow, at: point)
                let sheetUp = postMouse(.leftMouseUp, to: source?.hostWindow, at: point)
                await pause(0.15)
                let afterSheetInput = await evaluate(source, "window.__peekBackgroundProof()") as? String
                check(sheetDown && sheetUp && panel.attachedSheet === sheetProbe.window
                      && main.peek === blockedController && blockedController?.session.phase == .presented
                      && blockedPeek?.isClosed == false && blockedProof != nil && blockedProof == afterSheetInput,
                      "A synthetic native Peek sheet blocks background dismissal and source input before AppKit sheet dispatch",
                      details: ["inputKind": "synthetic native NSAlert sheet and targeted AppKit events",
                                "sheetAttached": panel.attachedSheet === sheetProbe.window,
                                "before": blockedProof ?? "nil", "after": afterSheetInput ?? "nil"])
                panel.endSheet(sheetProbe.window, returnCode: .cancel)
                sheetProbe.window.orderOut(nil)
                await until { sheetFinished && panel.attachedSheet == nil }
                blockedPeek?.hostWindow?.makeKey()
                blockedPeek?.setFocused(true)
            } else { check(false, "Native sheet regression requires the live Peek panel") }

            let down = postMouse(.leftMouseDown, to: source?.hostWindow, at: point)
            let drag = postMouse(.leftMouseDragged, to: source?.hostWindow, at: NSPoint(x: point.x + 2, y: point.y + 30))
            let up = postMouse(.leftMouseUp, to: source?.hostWindow, at: NSPoint(x: point.x + 2, y: point.y + 30))
            await until { main.peek == nil }
            let afterBackgroundClose = await evaluate(source, "window.__peekBackgroundProof()") as? String
            check(down && drag && up && main.peek == nil && blockedController?.testingSourceInputBlocked == false
                  && blockedProof != nil && blockedProof == afterBackgroundClose,
                  "Source background left-click dismisses Peek without delivering its drag, selection or click to the original page",
                  details: ["before": blockedProof ?? "nil", "after": afterBackgroundClose ?? "nil"])
            check(main.browsers.runtime(for: parent.id)?.browser === source && source?.isClosed == false
                  && blockedController?.testingSourceRestored == true,
                  "Background dismissal removes the input barrier and restores the same live source")
            // A positive control proves the event construction can reach the
            // real source page once its Peek barrier has gone away.
            _ = postMouse(.leftMouseDown, to: source?.hostWindow, at: point)
            _ = postMouse(.leftMouseUp, to: source?.hostWindow, at: point)
            await pause(0.2)
            let delivered = await evaluate(source, "window.__peekBackgroundEvents.length") as? NSNumber
            check((delivered?.intValue ?? 0) > 0,
                  "The same targeted mouse sequence reaches the source page after background dismissal",
                  details: ["sourceDOMEventCount": delivered ?? -1])
        } else {
            check(false, "Source background event sequence requires an exposed source point")
            blockedController?.dismissImmediately()
        }

        let mediaPeek = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id,
                                                popup: false, sourceRect: linkRect)
        await until { main.peek?.session.phase == .presented && mediaPeek?.hostWindow != nil && mediaPeek?.isLoading == false }
        let mediaController = main.peek
        if let mediaController, let mediaPeek, let point = exposedSourcePoint(mediaController, window: source?.hostWindow) {
            // Inject the production media-access delegate state, without asking
            // for device permission or claiming a hardware-capture test.
            mediaController.browser(mediaPeek, didChangeCameraAccess: true, microphoneAccess: false)
            await pause(0.1)
            let beforeMediaInput = await evaluate(source, "window.__peekBackgroundProof()") as? String
            _ = postMouse(.leftMouseDown, to: source?.hostWindow, at: point)
            _ = postMouse(.leftMouseUp, to: source?.hostWindow, at: point)
            await pause(0.15)
            check(main.peek === mediaController && mediaController.session.phase == .awaitingConfirmation
                  && keyIsInPeek(mediaPeek),
                  "Background dismissal with injected camera state asks for confirmation while retaining Peek focus",
                  details: focusDetails(mediaPeek))
            _ = postMouse(.leftMouseDown, to: source?.hostWindow, at: point)
            _ = postMouse(.leftMouseDragged, to: source?.hostWindow, at: NSPoint(x: point.x + 2, y: point.y + 30))
            _ = postMouse(.leftMouseUp, to: source?.hostWindow, at: NSPoint(x: point.x + 2, y: point.y + 30))
            await pause(0.15)
            let afterMediaInput = await evaluate(source, "window.__peekBackgroundProof()") as? String
            check(main.peek === mediaController && mediaController.session.phase == .awaitingConfirmation
                  && keyIsInPeek(mediaPeek) && beforeMediaInput != nil && beforeMediaInput == afterMediaInput,
                  "Repeated media-confirmation background clicks retain focus and cannot select or operate the source",
                  details: ["before": beforeMediaInput ?? "nil", "after": afterMediaInput ?? "nil",
                            "focus": focusDetails(mediaPeek)])
            let escapeQueued = sendEscapeFromCurrentFocus()
            await until { main.peek == nil }
            check(escapeQueued && main.peek == nil && mediaController.testingSourceInputBlocked == false,
                  "Escape from the actual retained focus confirms background dismissal without re-focusing Peek first",
                  details: ["nativeKeyboardEvents": mediaController.testingKeyboardEvents])
            if main.peek === mediaController { mediaController.dismissImmediately() }
        } else {
            check(false, "Media background confirmation fixture has a live Peek and exposed source point")
            mediaController?.dismissImmediately()
        }

        let inputPeek = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id, popup: false, sourceRect: linkRect)
        await until { main.peek?.session.phase == .presented && inputPeek?.hostWindow != nil && inputPeek?.isLoading == false }
        let inputController = main.peek
        let focusedInput = await evaluate(inputPeek, "var input=document.createElement('input'); input.id='peek-escape-input'; document.body.append(input); input.focus(); document.activeElement.id") as? String
        check(focusedInput == "peek-escape-input", "Peek web input receives focus before Escape")
        sendEscape(to: inputPeek?.hostWindow)
        await pause(0.15)
        check(main.peek?.session.phase == .awaitingConfirmation && inputPeek?.isClosed == false,
              "First Escape in an active web input retains Peek for dismissal confirmation",
              details: ["nativeKeyboardEvents": inputController?.testingKeyboardEvents ?? []])
        let inputEvents = inputController?.testingKeyboardEvents ?? []
        check(inputEvents.first == "pre(editable=true)" && inputEvents.contains("unhandled(editable=true)"),
              "Programmatic input Escape reaches CEF pre-key then unhandled callbacks with native editable focus",
              details: ["nativeKeyboardEvents": inputEvents])
        sendEscape(to: inputPeek?.hostWindow)
        await until { main.peek == nil }
        check(main.peek == nil, "Second Escape confirms dismissal from the focused Chromium input")

        // A renderer-consumed Escape must not reach the CEF unhandled callback.
        // This checks the available CEF contract; Arc's consumed-ACK stream is not exposed here.
        let consumedPeek = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id, popup: false)
        await until { main.peek?.session.phase == .presented && consumedPeek?.hostWindow != nil && consumedPeek?.isLoading == false }
        let consumedController = main.peek
        _ = await evaluate(consumedPeek, "window.__escapeCount=0; window.__consumeEscape=e=>{if(e.key==='Escape'){window.__escapeCount++;e.preventDefault();}}; document.addEventListener('keydown',window.__consumeEscape); document.body.tabIndex=0; document.body.focus(); true")
        sendEscape(to: consumedPeek?.hostWindow)
        await pause(0.3)
        let consumedCount = await evaluate(consumedPeek, "window.__escapeCount") as? NSNumber
        let consumedEvents = consumedController?.testingKeyboardEvents ?? []
        check(consumedCount?.intValue == 1 && main.peek?.session.phase == .presented
              && consumedEvents.contains("pre(editable=false)")
              && !consumedEvents.contains("unhandled(editable=false)"),
              "Renderer preventDefault consumes Escape after CEF pre-key without dismissing Peek",
              details: ["nativeKeyboardEvents": consumedEvents, "domEscapeCount": consumedCount ?? -1])
        _ = await evaluate(consumedPeek, "document.removeEventListener('keydown',window.__consumeEscape); true")
        sendEscape(to: consumedPeek?.hostWindow)
        await until { main.peek == nil }
        check(main.peek == nil && consumedController?.testingKeyboardEvents.contains("unhandled(editable=false)") == true,
              "Ordinary unhandled Escape from the Chromium child dismisses Peek after the page listener is removed",
              details: ["nativeKeyboardEvents": consumedController?.testingKeyboardEvents ?? []])

        // The slow server holds its response body open for at least eight seconds.
        // The first Escape must stop navigation before the modal dismissal policy.
        let loadingPeek = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id, popup: false)
        await until { main.peek?.session.phase == .presented && loadingPeek?.hostWindow != nil && loadingPeek?.isLoading == false }
        let loadingController = main.peek
        loadingPeek?.loadURL("http://127.0.0.1:8766/slow")
        await until { loadingPeek?.isLoading == true }
        check(loadingPeek?.isLoading == true, "Slow response enters a real loading state before Escape")
        sendEscape(to: loadingPeek?.hostWindow)
        await until { loadingPeek?.isLoading == false }
        check(main.peek === loadingController && loadingController?.session.phase == .presented
              && loadingPeek?.isClosed == false && loadingPeek?.isLoading == false,
              "First Escape during navigation stops loading while retaining the presented Peek",
              details: ["nativeKeyboardEvents": loadingController?.testingKeyboardEvents ?? []])
        sendEscape(to: loadingPeek?.hostWindow)
        await until { main.peek == nil }
        check(main.peek == nil && loadingController?.testingSourceRestored == true,
              "Escape after loading has stopped dismisses Peek and restores its source",
              details: ["nativeKeyboardEvents": loadingController?.testingKeyboardEvents ?? []])

        // Exercise controller confirmation/timer independently of synthesized key delivery.
        let gatePeek = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id, popup: false)
        await until { main.peek?.session.phase == .presented && gatePeek?.hostWindow != nil && gatePeek?.isLoading == false }
        let gateController = main.peek
        gateController?.requestDismiss(reason: .escape(prefersConfirmation: true))
        await pause(0.2)
        check(gateController?.session.phase == .awaitingConfirmation,
              "Controller Escape preference enters dismissal confirmation before its reset deadline")
        await pause(1.05)
        check(main.peek === gateController && gateController?.session.phase == .presented,
              "Unconfirmed Escape returns to the presented state after Arc's one-second reset")
        gateController?.requestDismiss(reason: .escape(prefersConfirmation: true))
        gateController?.requestDismiss(reason: .escape(prefersConfirmation: true))
        await until { main.peek == nil }
        check(main.peek == nil && gateController?.testingSourceRestored == true,
              "Two controller Escape requests confirm dismissal and restore the source independently of key delivery")

        let inactivePeek = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id,
                                                   popup: false, sourceRect: linkRect)
        await until { main.peek?.session.phase == .presented && inactivePeek?.hostWindow != nil && inactivePeek?.isLoading == false }
        let inactiveController = main.peek
        let focusProbe = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 240, height: 120),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
        focusProbe.title = "Peek focus lifecycle probe"
        focusProbe.isReleasedWhenClosed = false
        focusProbe.makeKeyAndOrderFront(nil)
        main.refresh()
        await pause(0.15)
        check(NSApp.keyWindow === focusProbe,
              "Refreshing a source window while another native window is key does not steal focus for its Peek or source",
              details: ["probeWindow": focusProbe.windowNumber, "focus": focusDetails(inactivePeek)])
        // A same-owner auxiliary child is distinct from the source/Peek input
        // owner even though it belongs to the same main-window family.
        main.window?.addChildWindow(focusProbe, ordered: .above)
        focusProbe.makeKeyAndOrderFront(nil)
        inactiveController?.requestDismiss()
        await until { main.peek == nil }
        check(main.peek == nil && NSApp.keyWindow === focusProbe && inactiveController?.testingSourceInputBlocked == false,
              "Asynchronous Peek dismissal releases its source barrier without stealing a same-owner auxiliary child's focus",
              details: ["probeWindow": focusProbe.windowNumber, "probeParent": focusProbe.parent?.windowNumber ?? -1,
                        "focus": focusDetails(inactivePeek)])
        if main.peek === inactiveController { inactiveController?.dismissImmediately() }
        main.window?.removeChildWindow(focusProbe)
        focusProbe.close()
        // The following cases intentionally resume interaction in the source
        // window after the independent focus-preservation assertion above.
        main.window?.makeKeyAndOrderFront(nil)
        main.browserManagerPageWindowsChanged(focus: true)

        let resizePeek = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id, popup: false, sourceRect: linkRect)
        await until { main.peek?.session.phase == .presented && resizePeek?.hostWindow != nil }
        let resizeOriginalPanel = main.peek?.testingPanelFrame
        let resizeOriginalTarget = main.peek?.testingSourceTarget
        let resizeOriginalOwnerFrame = main.window?.frame
        main.window?.setContentSize(NSSize(width: 1160, height: 760))
        await pause(0.45)
        let resizeDetails: [String: Any] = [
            "originalPanel": resizeOriginalPanel.map(NSStringFromRect) ?? "nil",
            "afterPanel": main.peek.map { NSStringFromRect($0.testingPanelFrame) } ?? "nil",
            "originalTarget": resizeOriginalTarget.map(NSStringFromRect) ?? "nil",
            "target": main.peek.map { NSStringFromRect($0.testingSourceTarget) } ?? "nil",
            "originalOwnerFrame": resizeOriginalOwnerFrame.map(NSStringFromRect) ?? "nil",
            "ownerFrame": main.window.map { NSStringFromRect($0.frame) } ?? "nil",
            "contentBounds": NSStringFromRect(main.shell.contentContainer.bounds)
        ]
        if let resized = main.peek {
            let after = resized.testingPanelFrame, target = resized.testingSourceTarget
            check(near(target, NSRect(x: after.width / 2 - 40, y: after.height / 2 - 20, width: 80, height: 40)),
                  "Resize invalidates the cached link bounds and uses Arc's centered dismissal fallback", details: resizeDetails)
        } else { check(false, "Resize invalidates the cached link bounds and uses Arc's centered dismissal fallback", details: resizeDetails) }
        main.peek?.requestDismiss()
        await until { main.peek == nil }
        check(main.peek == nil && source?.isClosed == false, "Dismiss after resize leaves a live source document")

        let countBeforeReplacement = CrackCEFRuntime.liveBrowserCount()
        _ = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id, popup: false)
        let replacementPeek = main.browserManagerPeek(url: "http://127.0.0.1:8765/second.html", parentID: parent.id, popup: false)
        await until { main.peek?.session.phase == .presented && replacementPeek?.hostWindow != nil }
        main.peek?.requestDismiss(); main.peek?.requestDismiss()
        await until { main.peek == nil && CrackCEFRuntime.liveBrowserCount() == countBeforeReplacement }
        check(main.peek == nil && CrackCEFRuntime.liveBrowserCount() == countBeforeReplacement,
              "Immediate replacement and repeated dismissal release every transient browser")

        let originalSpace = store.focusedSpaceID
        _ = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id, popup: false)
        let temporarySpace = store.createSpace(title: "Peek lifecycle test", emoji: "🔬")
        main.refresh(); await until { main.peek == nil }
        check(main.peek == nil && source?.isClosed == false, "Changing Space cancels Peek without closing its source")
        store.focusSpace(originalSpace); store.deleteSpace(temporarySpace.id, source: .internalCleanup)
        store.selectTab(parent.id); main.refresh(); await pause()
        let dragged = store.createTab(url: "http://127.0.0.1:8765/second.html", select: false)
        main.refresh(); await pause()
        let controller = main.splitDropController!
        var bounds = main.shell.contentContainer.bounds
        let (cancelInfo, cancelOp) = controller.testingBegin(.tab(dragged.id), at: NSPoint(x: bounds.maxX - 20, y: bounds.midY))
        let before = store.allTabs().count
        await pause()
        check(cancelOp == .move && main.shell.paneCards[0].frame.width < bounds.width * 0.75, "Drag enter opens a live insertion preview")
        check(store.splitContaining(parent.id) == nil && store.allTabs().count == before, "Preview does not mutate the model")
        controller.testingCancel(); await pause()
        check(abs(main.shell.paneCards[0].frame.width - bounds.width) < 1, "Cancellation restores full-width content")
        let (info, op) = controller.testingBegin(.tab(dragged.id), at: cancelInfo.draggingLocation)
        await pause(0.25)
        check(op == .move && controller.testingCommit(info), "Native destination commit accepts matching tab payload",
              details: ["operation": op.rawValue, "bounds": NSStringFromRect(bounds),
                        "point": NSStringFromPoint(info.draggingLocation)])
        await pause()
        let panes = store.visiblePaneTabIDs(in: store.focusedSpaceID)
        check(panes == [parent.id, dragged.id] && main.shell.paneCards.count == 2, "Commit produces two matching model and visible panes")
        check(main.browsers.runtime(for: parent.id)?.browser === source, "Splitting preserves the existing browser")
        let frames = main.shell.paneCards.map(\.frame)
        guard frames.count == 2 else {
            check(false, "Split geometry fixture requires two panes before dependent operations",
                  details: ["frames": frames.map(NSStringFromRect), "paneIDs": panes.map(\.uuidString)])
            store.settings.warnBeforeQuitting = false
            NSApp.terminate(nil)
            return
        }
        check(abs(frames[0].width - frames[1].width) < 1 && abs(frames[1].minX - frames[0].maxX - 10) < 1, "Split geometry and gap match")
        let splitPeek = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id, popup: false)
        await until { main.peek?.session.phase == .presented && splitPeek?.hostWindow != nil && splitPeek?.isLoading == false }
        let splitPeekController = main.peek
        let splitBlockers = splitPeekController?.testingSourceBackgroundViews ?? []
        let otherPaneWindow = main.browsers.runtime(for: dragged.id)?.hostWindow
        let barrierFrames = splitBlockers.compactMap { view -> NSRect? in
            guard let window = view.window else { return nil }
            return window.convertToScreen(view.convert(view.bounds, to: nil))
        }
        check(splitPeekController?.testingSourceInputBlocked == true
              && splitBlockers.contains(where: { $0.window === source?.hostWindow })
              && otherPaneWindow != nil
              && !splitBlockers.contains(where: { $0.window === otherPaneWindow })
              && barrierFrames.allSatisfy { $0.intersection(otherPaneWindow!.frame).isEmpty },
              "Split Peek blocks only its originating pane and leaves the other pane without a source barrier",
              details: ["barrierFrames": barrierFrames.map(NSStringFromRect),
                        "otherPaneFrame": otherPaneWindow.map { NSStringFromRect($0.frame) } ?? "nil"])
        splitPeekController?.requestDismiss()
        await until { main.peek == nil }
        check(main.peek == nil && store.visiblePaneTabIDs(in: store.focusedSpaceID) == panes
              && splitPeekController?.testingSourceInputBlocked == false,
              "Dismissing a source-scoped Peek preserves both split panes and releases their input barrier")
        let switchingPeek = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: parent.id, popup: false)
        await until { main.peek?.session.phase == .presented && switchingPeek?.hostWindow != nil && switchingPeek?.isLoading == false }
        let switchingController = main.peek
        switchingController?.requestDismiss()
        await until { switchingController?.session.phase == .dismissing || main.peek == nil }
        let switchedDuringDismissal = switchingController?.session.phase == .dismissing
        // Programmatic selection and native focus changes exercise the closing
        // animation's completion race; this does not simulate a physical click.
        store.selectTab(dragged.id)
        main.refresh()
        let newlyFocusedPane = main.browsers.runtime(for: dragged.id)?.browser
        newlyFocusedPane?.hostWindow?.makeKey()
        newlyFocusedPane?.setFocused(true)
        await until { main.peek == nil }
        check(switchedDuringDismissal && main.peek == nil && store.selectedTabID == dragged.id
              && newlyFocusedPane?.hostWindow != nil && NSApp.keyWindow === newlyFocusedPane?.hostWindow,
              "Peek dismissal completion preserves a different split pane selected and focused during its closing animation",
              details: ["switchedDuringDismissal": switchedDuringDismissal,
                        "selectedTab": store.selectedTabID?.uuidString ?? "nil",
                        "expectedTab": dragged.id.uuidString,
                        "keyWindow": NSApp.keyWindow?.windowNumber ?? -1,
                        "expectedWindow": newlyFocusedPane?.hostWindow?.windowNumber ?? -1])
        store.selectTab(parent.id)
        main.refresh()
        source?.hostWindow?.makeKey()
        source?.setFocused(true)
        await pause(0.1)
        let replacement = store.createTab(url: "http://127.0.0.1:8765/target.html", select: false)
        func replacementState() -> [String: Any] {
            let ids = [parent.id, dragged.id, replacement.id]
            return [
                "visiblePaneIDs": store.visiblePaneTabIDs(in: store.focusedSpaceID).map(\.uuidString),
                "selectedTabID": store.selectedTabID?.uuidString ?? "nil",
                "draggedItemExists": store.item(dragged.id) != nil,
                "cardFrames": main.shell.paneCards.map { ["tabID": $0.tabID.uuidString, "frame": NSStringFromRect($0.frame)] },
                "parentIDs": Dictionary(uniqueKeysWithValues: ids.map {
                    ($0.uuidString, store.item($0)?.parentID?.uuidString ?? "nil")
                }),
                "splitIDs": Dictionary(uniqueKeysWithValues: ids.map {
                    ($0.uuidString, store.splitContaining($0)?.id.uuidString ?? "nil")
                }),
                "splitChildren": Dictionary(uniqueKeysWithValues: ids.map {
                    ($0.uuidString, store.splitContaining($0)?.children.map(\.uuidString) ?? [])
                })
            ]
        }
        let replacementDropPoint = NSPoint(x: frames[1].midX, y: frames[1].midY)
        let replacementBeforeBegin = replacementState()
        let (replace, replaceOp) = controller.testingBegin(.tab(replacement.id), at: replacementDropPoint)
        let replacementBeforeCommit = replacementState()
        check(replaceOp == .move && controller.testingCommit(replace), "Center drop replaces an existing pane")
        await pause()
        check(store.visiblePaneTabIDs(in: store.focusedSpaceID) == [parent.id, replacement.id] && store.item(dragged.id) != nil,
              "Replaced pane is separated without closing",
              details: ["actualPaneIDs": store.visiblePaneTabIDs(in: store.focusedSpaceID).map(\.uuidString),
                        "expectedPaneIDs": [parent.id, replacement.id].map(\.uuidString),
                        "draggedTabID": dragged.id.uuidString,
                        "replacementTabID": replacement.id.uuidString,
                        "snapshotFrames": frames.map(NSStringFromRect),
                        "dropPoint": NSStringFromPoint(replacementDropPoint),
                        "beforeBegin": replacementBeforeBegin,
                        "beforeCommit": replacementBeforeCommit,
                        "afterCommit": replacementState()])
        // Arc registers no URL type on its split destination: a link dragged from a
        // page never proposes a pane.
        let linkDrag = ContentTestDraggingInfo(value: .tab(UUID()), point: NSPoint(x: 5, y: bounds.midY), window: nil)
        linkDrag.draggingPasteboard.clearContents()
        linkDrag.draggingPasteboard.setString("http://127.0.0.1:8765/second.html", forType: .URL)
        check(ContentDropController.read(linkDrag.draggingPasteboard) == nil, "A page link is not a split payload")
        store.separateFromSplit(replacement.id); store.selectTab(parent.id); main.refresh(); await pause()
        bounds = main.shell.contentContainer.bounds
        let verticalTab = store.createTab(url: "http://127.0.0.1:8765/second.html", select: false)
        main.refresh(); await pause()
        let (vertical, verticalOp) = controller.testingBegin(.tab(verticalTab.id), at: NSPoint(x: bounds.midX, y: bounds.maxY - 10))
        check(verticalOp == .move && controller.testingCommit(vertical), "Sidebar tab drop on the top edge inserts vertically")
        await pause()
        check(main.shell.splitOrientation == .vertical && main.shell.paneCards.count == 2, "Vertical split reaches its final layout")
        let previousPanes = store.visiblePaneTabIDs(in: store.focusedSpaceID)
        let firstPane = previousPanes[0]
        store.selectTab(firstPane); main.refresh()
        let thirdBrowser = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: firstPane, popup: false)
        await pause()
        main.peek?.promote(intoSplit: true); await pause(0.6)
        let threePanes = store.visiblePaneTabIDs(in: store.focusedSpaceID)
        check(threePanes.count == 3 && threePanes.first == firstPane && threePanes.last == previousPanes.last,
              "Peek inserts immediately after its source in an existing split")
        check(threePanes.count == 3 && main.browsers.runtime(for: threePanes[1])?.browser === thirdBrowser,
              "Existing split promotion transfers the exact browser")
        let (_, selfOp) = controller.testingBegin(.tab(UUID()), at: NSPoint(x: 5, y: 5))
        check(selfOp == [], "Missing model is rejected")
        controller.testingCancel()
        let sidebarTarget = store.createTab(url: "http://127.0.0.1:8765/index.html")
        let sidebarDonor = store.createTab(url: "http://127.0.0.1:8765/second.html", select: false)
        main.refresh(); await pause()
        let drop = SidebarListDrop(draggedID: sidebarDonor.id, target: .split(with: sidebarTarget.id, leading: true),
                                   line: nil, rowAbove: nil, rowBelow: nil)
        main.sidebarUI.listDrop = drop; await pause()
        check(main.shell.paneCards[0].frame.width < main.shell.contentContainer.bounds.width * 0.75,
              "Sidebar combine previews the visible target")
        main.sidebarUI.onSidebarDropCommit?(drop); main.sidebarUI.listDrop = nil
        SidebarListDropDelegate(space: store.focusedSpace, store: store, ui: main.sidebarUI,
                                autoscroller: DragAutoscroller()).apply(drop)
        main.refresh(); await pause()
        check(store.visiblePaneTabIDs(in: store.focusedSpaceID) == [sidebarDonor.id, sidebarTarget.id] && main.shell.paneCards.count == 2,
              "Sidebar combine commits the same pane order and displays the group")
        let deletedParent = store.createTab(url: "http://127.0.0.1:8765/index.html", title: "Disposable Peek source")
        main.refresh()
        await until { main.browsers.runtime(for: deletedParent.id)?.browser.hostWindow != nil }
        _ = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: deletedParent.id, popup: false)
        store.archiveTab(deletedParent.id, reason: .manual)
        main.refresh(); await until { main.peek == nil }
        check(main.peek == nil && store.item(deletedParent.id) == nil, "Deleting the source during presentation cancels Peek without resurrection")
        save(true)
        store.settings.warnBeforeQuitting = false
        NSApp.terminate(nil)
    }
}
#endif
