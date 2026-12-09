#if CRACK_SIDEBAR_LAB
import AppKit
import CrackCEF

/// Real AppKit/SwiftUI host tests above a live CEF window. The queue is fed
/// synthetic state inputs directly; these tests do not demonstrate engine ACK
/// delivery, physical keyboard behavior, or live Arc equivalence.
@MainActor enum ConsumedShortcutHostLab {
    static func run(main: MainWindowController) async -> [[String: Any]] {
        var checks: [[String: Any]] = []
        func check(_ passed: Bool, _ name: String, _ details: [String: Any] = [:]) {
            checks.append(["name": name, "passed": passed,
                           "method": "synthetic consumed-state input; real native toast host",
                           "details": details])
        }
        func pause(_ seconds: Double) async {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
        }
        guard let owner = main.window, let browser = main.currentBrowser,
              let webWindow = browser.hostWindow else {
            check(false, "Synthetic toast host fixture has a live webpage window")
            return checks
        }
        let anchor = browser.containerView
        guard let anchorWindow = anchor.window else {
            check(false, "Synthetic toast host fixture has an attached browser view")
            return checks
        }
        let theme = main.store.focusedSpace.theme
        let a = NSMenuItem(title: "Toggle Toolbar", action: nil, keyEquivalent: "x")
        a.keyEquivalentModifierMask = [.control, .shift]
        a.representedObject = "lab-toast-a"
        let b = NSMenuItem(title: "Open Settings", action: nil, keyEquivalent: "y")
        b.keyEquivalentModifierMask = [.control, .shift]
        b.representedObject = "lab-toast-b"
        func payload(_ item: NSMenuItem) -> ConsumedShortcutToastPayload {
            ConsumedShortcutToastPayload(actionID: item.representedObject as? String,
                shortcut: Shortcut(item.keyEquivalent, item.keyEquivalentModifierMask), actionTitle: item.title)
        }
        var dispatched: [ObjectIdentifier] = []
        let coordinator = CrackToastCoordinator(ownerWindow: owner, contentAnchor: anchor,
            theme: theme, currentPayload: { payload($0) },
            performAction: { dispatched.append(ObjectIdentifier($0)) }, editShortcut: { _ in })
        defer { coordinator.invalidate() }
        func acknowledge(_ item: NSMenuItem) -> CrackToastCoordinator.Result {
            coordinator.acknowledgedConsumed(menuItem: item, payload: payload(item),
                priority: .promptAfterConsumedByWebView, isRawKeyDown: true,
                hasModifiers: true, enabled: true)
        }

        NSApp.activate(ignoringOtherApps: true)
        owner.makeKeyAndOrderFront(nil)
        browser.setFocused(true)
        webWindow.makeKey()
        await pause(0.2)
        let keyBefore = NSApp.keyWindow
        let mainBefore = NSApp.mainWindow
        let contentRect = anchorWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let plannedFrame = CrackToastCoordinator.hostFrame(contentScreenRect: contentRect)
        let blankPoint = NSPoint(x: plannedFrame.minX + min(24, plannedFrame.width * 0.1),
                                y: plannedFrame.midY)
        let blankBefore = NSWindow.windowNumber(at: blankPoint, belowWindowWithWindowNumber: 0)
        let first = acknowledge(a)
        await pause(0.65)
        guard let firstWindow = coordinator.testingHostWindows.first else {
            check(false, "First synthetic consumed input creates a native toast host")
            return checks
        }
        check(first == .showPrompt(ObjectIdentifier(a)) && coordinator.testingQueuedMenuItem === a,
              "First synthetic consumed input queues the actual NSMenuItem object")
        check(keyBefore != nil && mainBefore != nil && !firstWindow.canBecomeKey && !firstWindow.canBecomeMain
              && NSApp.keyWindow === keyBefore && NSApp.mainWindow === mainBefore,
              "Visible toast preserves the live page's key/main window", [
                "keyBefore": keyBefore?.windowNumber ?? -1, "keyAfter": NSApp.keyWindow?.windowNumber ?? -1,
                "mainBefore": mainBefore?.windowNumber ?? -1, "mainAfter": NSApp.mainWindow?.windowNumber ?? -1])
        check(firstWindow.frame == plannedFrame, "Content host uses Arc's upper-half geometry", [
            "contentFrame": NSStringFromRect(contentRect), "hostFrame": NSStringFromRect(firstWindow.frame)])

        // WindowServer's own would-hit query checks inter-window routing, not
        // merely NSHostingView.hitTest. No mouse event is synthesized here.
        let cardPoint = NSPoint(x: firstWindow.frame.maxX - 70, y: firstWindow.frame.maxY - 28)
        let blankAfter = NSWindow.windowNumber(at: blankPoint, belowWindowWithWindowNumber: 0)
        let cardHit = NSWindow.windowNumber(at: cardPoint, belowWindowWithWindowNumber: 0)
        check(blankBefore != 0 && blankAfter == blankBefore && blankAfter != firstWindow.windowNumber,
              "Transparent toast-host area preserves the underlying webpage's WindowServer hit target", [
                "point": NSStringFromPoint(blankPoint), "before": blankBefore, "after": blankAfter,
                "toastWindow": firstWindow.windowNumber, "webWindow": webWindow.windowNumber])
        check(cardHit == firstWindow.windowNumber, "Rendered toast card receives WindowServer mouse hits", [
            "point": NSStringFromPoint(cardPoint), "hit": cardHit, "toastWindow": firstWindow.windowNumber])

        let second = acknowledge(a)
        await pause(0.1)
        check(second == .performAction(ObjectIdentifier(a)) && dispatched == [ObjectIdentifier(a)]
              && coordinator.testingQueuedMenuItem == nil,
              "Second synthetic consumed input dispatches the same menu object exactly once")
        check(firstWindow.isVisible && coordinator.testingActiveToastCount == 1
              && coordinator.testingHostWindows.contains { $0 === firstWindow },
              "Second synthetic consumed input does not itself dismiss the prompt")

        coordinator.removeAllToasts()
        await pause(1.15)
        check(coordinator.testingHostWindows.isEmpty && !firstWindow.isVisible,
              "Explicit removeAll finishes native toast-window removal")

        _ = acknowledge(a)
        await pause(0.05)
        let oldA = coordinator.testingHostWindows.first
        let replace = acknowledge(b)
        await pause(0.1)
        let replacement = coordinator.testingHostWindows.first { $0 !== oldA }
        check(replace == .showPrompt(ObjectIdentifier(b)) && coordinator.testingQueuedMenuItem === b
              && coordinator.testingActiveToastCount == 1 && oldA?.isVisible == true,
              "A-to-B replacement removes A's business state while its exit animation remains")
        await pause(1.15)
        check(oldA?.isVisible == false && coordinator.testingHostWindows.count == 1
              && replacement?.isVisible == true && coordinator.testingQueuedMenuItem === b,
              "A's delayed window cleanup preserves B's distinct queued payload")
        coordinator.removeAllToasts()
        check(coordinator.testingQueuedMenuItem == nil && coordinator.testingActiveToastCount == 0,
              "Explicit removal clears the matching queue before visual cleanup")
        await pause(1.15)
        check(coordinator.testingHostWindows.isEmpty && replacement?.isVisible == false,
              "All removed hosts leave the live browser window family")

        let copiedURL = URL(string: "https://example.com/copied-snapshot?test=toast")!
        coordinator.show(.copiedURLs([copiedURL]))
        await pause(0.65)
        let copyHost = coordinator.testingHostWindows.first
        check(coordinator.testingActiveContents == [.copiedURLs([copiedURL])]
              && copyHost?.frame == plannedFrame && coordinator.testingQueuedMenuItem == nil,
              "URL copy uses the same content-relative host with the captured URL and no shortcut queue")
        check(copyHost?.canBecomeKey == false && NSApp.keyWindow === keyBefore,
              "A copy confirmation preserves the live page's key window")
        coordinator.show(.maximumPanes)
        await pause(0.1)
        check(coordinator.testingActiveContents == [.maximumPanes]
              && coordinator.testingHostWindows.count == 2 && copyHost?.isVisible == true,
              "A different toast replaces copy state immediately while its old host exits")
        _ = acknowledge(a)
        await pause(1.2)
        check(coordinator.testingQueuedMenuItem === a && coordinator.testingHostWindows.count == 1,
              "Delayed cleanup of ordinary toasts preserves a newly queued consumed shortcut")
        coordinator.show(.copiedURLs([copiedURL]))
        check(coordinator.testingQueuedMenuItem == nil && coordinator.testingActiveToastCount == 1,
              "A copy toast removes the replaced shortcut's queued business state immediately")
        coordinator.show(.copiedURLs([copiedURL]))
        await pause(1.2)
        check(coordinator.testingActiveContents == [.copiedURLs([copiedURL])]
              && coordinator.testingHostWindows.count == 1,
              "Repeated copy restarts a new toast without accumulating active native hosts")
        coordinator.removeAllToasts()
        await pause(1.15)
        check(coordinator.testingHostWindows.isEmpty, "The shared removal action cleans up ordinary copy hosts")

        // A separate owned window verifies willClose teardown without closing
        // the live browser that the surrounding keyboard lab still needs.
        let fixture = NSWindow(contentRect: NSRect(x: owner.frame.minX + 50, y: owner.frame.minY + 50,
                                                  width: 400, height: 240),
                               styleMask: .borderless, backing: .buffered, defer: false)
        fixture.isReleasedWhenClosed = false
        let fixtureRoot = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 240))
        let fixtureAnchor = NSView(frame: NSRect(x: 0, y: 0, width: 180, height: 240))
        let otherAnchor = NSView(frame: NSRect(x: 200, y: 0, width: 200, height: 240))
        fixtureRoot.addSubview(fixtureAnchor)
        fixtureRoot.addSubview(otherAnchor)
        fixture.contentView = fixtureRoot
        fixture.orderFront(nil)
        let fixtureCoordinator = CrackToastCoordinator(ownerWindow: fixture,
            contentAnchor: fixtureAnchor, theme: theme,
            currentPayload: { payload($0) }, performAction: { _ in }, editShortcut: { _ in })
        _ = fixtureCoordinator.acknowledgedConsumed(menuItem: a, payload: payload(a),
            priority: .promptAfterConsumedByWebView, isRawKeyDown: true, hasModifiers: true, enabled: true)
        await pause(0.1)
        let originalHost = fixtureCoordinator.testingHostWindows.first
        let originalFrame = originalHost?.frame
        fixtureCoordinator.update(contentAnchor: otherAnchor, theme: theme)
        let crossPaneSecond = fixtureCoordinator.acknowledgedConsumed(menuItem: a, payload: payload(a),
            priority: .promptAfterConsumedByWebView, isRawKeyDown: true, hasModifiers: true, enabled: true)
        await pause(0.1)
        check(crossPaneSecond == .performAction(ObjectIdentifier(a))
              && originalHost?.frame == originalFrame && fixtureCoordinator.testingHostWindows.count == 1,
              "A second ACK from another pane preserves the existing toast's source location")
        // A host is placed once, when it is shown; moving its source view
        // afterwards does not move it.
        fixtureAnchor.setFrameOrigin(NSPoint(x: 12, y: 0))
        await pause(0.05)
        check(originalHost?.frame == originalFrame,
              "An existing toast stays where it was shown when its source view moves")
        _ = fixtureCoordinator.acknowledgedConsumed(menuItem: b, payload: payload(b),
            priority: .promptAfterConsumedByWebView, isRawKeyDown: true, hasModifiers: true, enabled: true)
        await pause(0.1)
        let otherHost = fixtureCoordinator.testingHostWindows.first { $0 !== originalHost }
        let otherFrame = CrackToastCoordinator.hostFrame(contentScreenRect:
            fixture.convertToScreen(otherAnchor.convert(otherAnchor.bounds, to: nil)))
        check(otherHost?.frame == otherFrame && originalHost?.frame == originalFrame,
              "A new pane's replacement prompt uses that pane while the old prompt exits at its original source")
        let fixtureChildren = fixtureCoordinator.testingHostWindows
        fixture.close()
        await pause(0.1)
        check(!fixtureChildren.isEmpty && fixtureChildren.allSatisfy { !$0.isVisible && $0.parent == nil }
              && fixtureCoordinator.testingHostWindows.isEmpty && fixtureCoordinator.testingQueuedMenuItem == nil,
              "Owner closure removes toast children and queued native menu ownership immediately")
        fixtureCoordinator.invalidate()
        return checks
    }
}
#endif
