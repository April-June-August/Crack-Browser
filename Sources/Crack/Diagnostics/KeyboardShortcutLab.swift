#if CRACK_SIDEBAR_LAB
import AppKit
import CrackCEF

/// Isolated application/renderer integration. NSEvents are programmatically
/// posted, so these results do not establish physical keyboard or Arc parity.
@MainActor enum KeyboardShortcutLab {
    private static var trace: [[String: Any]] = []
    static func record(_ stage: String, event: NSEvent? = nil, actionID: String? = nil) {
        guard ProcessInfo.processInfo.environment["CRACK_KEYBOARD_LAB"] == "1" else { return }
        let key = NSApp.keyWindow
        var row: [String: Any] = ["stage": stage, "active": NSApp.isActive,
            "keyWindow": key?.windowNumber ?? -1,
            "firstResponder": key?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"]
        if let actionID { row["actionID"] = actionID }
        if let event {
            row["eventWindow"] = event.windowNumber
            row["keyCode"] = event.keyCode
            row["isWebContentKeyboardEvent"] = CrackCEFRuntime.isWebContentKeyboardEvent(event)
        }
        trace.append(row)
    }
    static func run(main: MainWindowController) async {
        guard let output = ProcessInfo.processInfo.environment["CRACK_KEYBOARD_LAB_OUTPUT"],
              ProcessInfo.processInfo.environment["CRACK_DATA_DIR"]?.contains("crack-keyboard-") == true else { return }
        trace = []
        var checks: [[String: Any]] = []
        func check(_ passed: Bool, _ name: String, details: [String: Any] = [:]) {
            checks.append(["name": name, "passed": passed, "details": details])
        }
        func pause(_ seconds: Double = 0.2) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        func until(_ condition: () -> Bool) async {
            let deadline = ProcessInfo.processInfo.systemUptime + 8
            while !condition(), ProcessInfo.processInfo.systemUptime < deadline { await pause(0.05) }
        }
        func evaluate(_ browser: CrackBrowser?, _ script: String) async -> Any? {
            guard let browser else { return nil }
            var result: Any?, finished = false
            browser.evaluateJavaScript(script) { value, _ in result = value; finished = true }
            await until { finished }
            return result
        }
        func send(_ shortcut: Shortcut, keyCode: UInt16, window: NSWindow?) {
            guard let window else { return }
            window.makeKey()
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: shortcut.flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: shortcut.key, charactersIgnoringModifiers: shortcut.key, isARepeat: false, keyCode: keyCode) else { continue }
                if type == .keyDown { record("posted", event: event) }
                NSApp.postEvent(event, atStart: false)
            }
        }
        func menuItem(_ id: String, in menu: NSMenu? = nil) -> NSMenuItem? {
            guard let menu = menu ?? NSApp.mainMenu else { return nil }
            for item in menu.items {
                if item.representedObject as? String == id { return item }
                if let submenu = item.submenu, let result = menuItem(id, in: submenu) { return result }
            }
            return nil
        }
        await pause(1)
        let store = main.store, bindings = main.app.bindings
        let tab = store.createTab(url: "http://127.0.0.1:8765/index.html", title: "Keyboard integration")
        main.refresh()
        await until { main.currentBrowser?.hostWindow != nil && main.currentBrowser?.isLoading == false }
        let browser = main.currentBrowser
        check(browser != nil && store.selectedTabID == tab.id, "Fixture owns a live Chromium page")
        let pageScript = "window.__shortcutCount=0;window.__allShortcutEvents=[];window.__consumeShortcut=true;window.__shortcutListener=e=>{window.__allShortcutEvents.push({key:e.key,code:e.code,ctrl:e.ctrlKey,shift:e.shiftKey,meta:e.metaKey,focused:document.hasFocus(),consume:window.__consumeShortcut});if(e.code==='KeyX'||e.code==='KeyY'){window.__shortcutCount++;if(window.__consumeShortcut)e.preventDefault();}};document.addEventListener('keydown',window.__shortcutListener);document.body.tabIndex=0;document.body.focus();true"
        let focusScript = "JSON.stringify({focused:document.hasFocus(),activeElement:document.activeElement?.tagName,url:location.href})"
        _ = await evaluate(browser, pageScript)
        if ProcessInfo.processInfo.environment["CRACK_KEYBOARD_LAB_PLAIN_PROBE"] == "1" {
            send(Shortcut("x", []), keyCode: 7, window: browser?.hostWindow)
            await pause(0.35)
            let plainCount = await evaluate(browser, "window.__shortcutCount") as? NSNumber
            check(plainCount?.intValue == 1, "Unmodified key reaches the initial live renderer", details: ["pageCount": plainCount ?? -1])
        }
        let cases: [(Shortcut, UInt16, String)] = [
            (Shortcut("x", [.control, .shift]), 7, "Control"),
            (Shortcut("y", [.command, .shift]), 16, "Command")
        ]
        for (shortcut, keyCode, label) in cases {
            bindings.setShortcuts([shortcut], for: "toggleToolbar")
            bindings.setPriority(.overrideWebView, for: "toggleToolbar")
            await pause()
            let menu = menuItem("toggleToolbar")
            check(menu?.keyEquivalent == shortcut.key && menu?.keyEquivalentModifierMask == shortcut.flags,
                  "\(label) custom shortcut immediately updates the menu")
            _ = await evaluate(browser, "window.__shortcutCount=0;window.__consumeShortcut=true;document.body.focus();true")
            var before = store.settings.showToolbar
            send(shortcut, keyCode: keyCode, window: browser?.hostWindow)
            await pause(0.35)
            var count = await evaluate(browser, "window.__shortcutCount") as? NSNumber
            check(store.settings.showToolbar != before && count?.intValue == 0,
                  "Prefer Crack takes \(label) before the consuming webpage", details: ["pageCount": count ?? -1])

            bindings.setPriority(.low, for: "toggleToolbar")
            await pause()
            record("before-low-\(label)", actionID: await evaluate(browser, focusScript) as? String)
            check(menu === menuItem("toggleToolbar"), "\(label) priority edits preserve the native menu object identity")
            before = store.settings.showToolbar
            send(shortcut, keyCode: keyCode, window: browser?.hostWindow)
            await pause(0.35)
            count = await evaluate(browser, "window.__shortcutCount") as? NSNumber
            check(store.settings.showToolbar == before && count?.intValue == 1,
                  "Prefer Websites leaves consumed \(label) with the webpage", details: ["pageCount": count ?? -1,
                    "pageEvents": await evaluate(browser, "JSON.stringify(window.__allShortcutEvents)") as? String ?? "nil",
                    "toolbarBefore": before, "toolbarAfter": store.settings.showToolbar])
            _ = await evaluate(browser, "window.__consumeShortcut=false;true")
            send(shortcut, keyCode: keyCode, window: browser?.hostWindow)
            await pause(0.35)
            count = await evaluate(browser, "window.__shortcutCount") as? NSNumber
            check(store.settings.showToolbar != before && count?.intValue == 2,
                  "Prefer Websites runs \(label) once when the page leaves it unhandled", details: ["pageCount": count ?? -1])
        }

        let shortcut = cases[0].0
        bindings.setShortcuts([shortcut], for: "toggleToolbar")
        bindings.setShortcuts([shortcut], for: "toggleDeveloperMode")
        await pause()
        check(menuItem("toggleToolbar")?.keyEquivalent.isEmpty == true
              && menuItem("toggleDeveloperMode")?.keyEquivalent.isEmpty == true,
              "Conflicting command bindings are removed from both menu key equivalents")
        let beforeConflict = store.settings.showToolbar
        send(shortcut, keyCode: 7, window: browser?.hostWindow)
        await pause(0.3)
        check(store.settings.showToolbar == beforeConflict, "Conflicting bindings do not execute through the CEF fallback")
        bindings.resetShortcuts(for: "toggleDeveloperMode")
        await pause()
        check(menuItem("toggleToolbar")?.keyEquivalent == shortcut.key, "Resolving the conflict restores the remaining menu shortcut")

        // Verify Peek uses the same registry instead of taking every command in
        // its pre-renderer handler. The separate Escape policy has its own lab.
        let peek = main.browserManagerPeek(url: "http://127.0.0.1:8765/target.html", parentID: tab.id, popup: false)
        await until { main.peek?.session.phase == .presented && peek?.hostWindow != nil && peek?.isLoading == false }
        _ = await evaluate(peek, pageScript)
        record("before-peek", actionID: await evaluate(peek, focusScript) as? String)
        bindings.setPriority(.low, for: "toggleToolbar")
        let beforePeek = store.settings.showToolbar
        send(shortcut, keyCode: 7, window: peek?.hostWindow)
        await pause(0.3)
        let peekCount = await evaluate(peek, "window.__shortcutCount") as? NSNumber
        check(main.peek?.session.phase == .presented && store.settings.showToolbar == beforePeek && peekCount?.intValue == 1,
              "Peek preserves website priority for its own renderer", details: ["pageCount": peekCount ?? -1])
        bindings.setPriority(.overrideWebView, for: "toggleToolbar")
        send(shortcut, keyCode: 7, window: peek?.hostWindow)
        await pause(0.3)
        check(store.settings.showToolbar != beforePeek, "Peek honors a changed Prefer Crack priority immediately")
        main.peek?.requestDismiss()
        await until { main.peek == nil }
        bindings.resetOverrides()
        await pause()
        check(menuItem("toggleToolbar")?.keyEquivalent == bindings.defaultAction("toggleToolbar")?.primary?.key,
              "Reset restores the registered default menu shortcut")
        let syntheticHostChecks = await ConsumedShortcutHostLab.run(main: main)
        let result: [String: Any] = ["kind": "programmatic AppKit keyboard and live CEF integration",
            "physicalKeyboard": false, "consumedAcknowledgementAvailable": CrackCEFRuntime.hasKeyEventAcknowledgements(),
            "checks": checks, "syntheticHostChecks": syntheticHostChecks, "routingTrace": trace,
            "passed": (checks + syntheticHostChecks).allSatisfy { $0["passed"] as? Bool == true }]
        try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(fileURLWithPath: output))
        store.settings.warnBeforeQuitting = false
        NSApp.terminate(nil)
    }
}
#endif
