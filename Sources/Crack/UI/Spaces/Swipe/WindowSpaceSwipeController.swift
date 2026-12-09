import AppKit
import SwiftUI

/// AppKit/CEF transport for Arc's position-domain Space swipe controller.
/// One clock publishes sidebar, theme and Home geometry, including a reversal
/// before a previous settlement has finished. Arc's animation integrator is
/// replaced by the exact critical-spring solution, with Arc's epsilon.
@MainActor
final class WindowSpaceSwipeController {
    private enum Page: Equatable {
        case home
        case space(UUID)
        case creation(UUID)
    }
    private unowned let owner: MainWindowController
    private var pages: [Page] = []
    private var selected: Page
    private var state = SpaceSwipeState(pageWidths: [], selectedIndex: 0)
    private var spring: SpaceSwipeSpringPlayback?
    private var frameDriver: SpaceSwipeFrameDriver?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var inputWindow: NSWindow?
    private var consumesMomentum = false
    private var awaitingAxis = false
    private var edge = SpaceSwipeEdgeFeedback()
    private var discreteDelta = 0.0
    private var lastDiscreteEvent = -Double.infinity
    private var lastDiscreteCommit = -Double.infinity
    private var committing = false
    private var leadingSpaceID: UUID?
    private var configuredLeadingIndex = 0
    private var configuredSidebarPages: [Page] = []
    private var pendingMayBeginWindow: NSWindow?
    private weak var monitoredPassThroughEvent: NSEvent?
    private let tracingEnabled = (ProcessInfo.processInfo.environment["CRACK_SPACE_SWIPE_TRACE"] == "1"
        || Bundle.main.object(forInfoDictionaryKey: "CRACKEnableSpaceSwipeTrace") as? Bool == true)
        && (ProcessInfo.processInfo.environment["CRACK_DATA_DIR"] != nil
            || Bundle.main.object(forInfoDictionaryKey: "CRACKIsolatedDataSubdirectory") != nil)
    private var publicationTiming: [String: Double] = [:]

    init(owner: MainWindowController) {
        self.owner = owner
        selected = .space(owner.store.focusedSpaceID)
        synchronize(animated: false)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            var result: NSEvent? = event
            MainActor.assumeIsolated {
                guard let self else { return }
                result = self.receiveMonitoredScroll(event)
            }
            return result
        }
        for name in [NSApplication.didResignActiveNotification, NSWindow.didBecomeKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if note.name == NSApplication.didResignActiveNotification
                        || !self.belongsToOwner(note.object as? NSWindow) {
                        self.pendingMayBeginWindow = nil
                        self.cancelTracking()
                    }
                }
            })
        }
    }

    func invalidate() {
        spring = nil
        frameDriver?.invalidate(); frameDriver = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil; inputWindow = nil; pendingMayBeginWindow = nil
        monitoredPassThroughEvent = nil
        observers.forEach(NotificationCenter.default.removeObserver); observers.removeAll()
        edge.reset()
        owner.resetSpaceSwipeFeedback()
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var desiredSidebarWidth: Double { max(1, Double(owner.shell.sidebarWidth)) }
    private var sidebarWidth: Double { state.pageWidths.dropFirst().first ?? desiredSidebarWidth }
    private var homeWidth: Double { Double(owner.spaceSwipeHomeWidth) }
    private var configuredHomeWidth: Double { state.pageWidths.first ?? homeWidth }
    private var sidebarPages: [Page] {
        SpacePager(store: owner.store, ui: owner.sidebarUI).pages.map { page in
            page.id == owner.sidebarUI.spaceCreationSession?.id ? .creation(page.id) : .space(page.id)
        }
    }
    private var leadingIndex: Int {
        leadingSpaceID.flatMap { sidebarPages.firstIndex(of: .space($0)) } ?? 0
    }
    private var focusedPage: Page {
        if owner.isSpaceLibrarySelected { return .home }
        if let draft = owner.sidebarUI.spaceCreationSession, owner.isSpaceCreationSelected { return .creation(draft.id) }
        return .space(owner.store.focusedSpaceID)
    }

    /// Store observations arrive after their writes. Stable IDs distinguish a
    /// new programmatic destination from a gesture's already committed target.
    func synchronize(animated: Bool = true) {
        guard !committing else { return }
        let oldHomeWidth = configuredHomeWidth
        let oldSidebarWidth = sidebarWidth
        let oldFullPosition = Double(configuredLeadingIndex)
            + max(0, (state.presentationPosition - oldHomeWidth) / oldSidebarWidth)
        let destination = focusedPage
        if destination != selected, !state.isTracking, spring == nil,
           destination == .home || selected == .home {
            // Idle Home selection anchors its immediate neighbour to the first
            // visible real Space. Tracking/animation keeps its existing page set.
            leadingSpaceID = owner.shell.sidebarVisible ? (visibleSpaceID ?? owner.store.focusedSpaceID)
                : owner.store.focusedSpaceID
        }
        var next: [Page] = [.home] + sidebarPages.dropFirst(leadingIndex)
        if !next.contains(destination), destination != .home {
            leadingSpaceID = nil
            next = [.home] + sidebarPages
        }
        let widths = [homeWidth] + Array(repeating: desiredSidebarWidth, count: max(0, next.count - 1))
        let index = next.firstIndex(of: destination) ?? 1
        if pages != next || state.pageWidths != widths
            || configuredLeadingIndex != leadingIndex || configuredSidebarPages != sidebarPages {
            // Model removal and resize invalidate stale sample/page indices.
            // Keep the current page's presentation offset across layout changes.
            stopAnimation()
            let previousPosition = state.presentationPosition
            let previousOrigin = state.pageOrigins.indices.contains(state.selectedIndex)
                ? state.pageOrigins[state.selectedIndex] : previousPosition
            let previousSelected = selected
            let wasTracking = state.isTracking
            let pagesChanged = pages != next
            if pages != next, state.isTracking {
                _ = state.release(at: now, cancelled: true)
                edge.reset(); owner.resetSpaceSwipeFeedback()
            }
            pages = next
            configuredLeadingIndex = leadingIndex
            configuredSidebarPages = sidebarPages
            let newOrigins = SpaceSwipeState.origins(for: widths)
            let proposed = newOrigins[index] + previousPosition - previousOrigin
            let excess = proposed - min(max(proposed, 0), newOrigins.last ?? 0)
            let canPreserve = !state.pageOrigins.isEmpty && previousSelected == destination && abs(excess) < 255
            state.reconfigure(pageWidths: widths, selectedIndex: index,
                              preservePresentationOffset: canPreserve)
            selected = destination
            if previousSelected != destination, animated {
                // Appending a creation page starts at the outgoing page, rather
                // than the newly appended page's resting origin.
                let outgoingOrigin = pages.firstIndex(of: previousSelected).map { state.pageOrigins[$0] }
                // Replacing a draft changes its identity and Home's width (N
                // regular Spaces increased). Preserve the full sidebar-page
                // coordinate across that origin change, rather than reuse an
                // old absolute point measured from a shorter Home page.
                let unmapped = previousPosition >= oldHomeWidth
                    ? widths[0] + (oldFullPosition - Double(configuredLeadingIndex)) * desiredSidebarWidth
                    : previousPosition
                state.adopt(rawPosition: outgoingOrigin.map { $0 + previousPosition - previousOrigin } ?? unmapped)
                start(state.select(index: index))
            } else if wasTracking, !pagesChanged {
                publish()
            } else if animated, abs(state.rawPosition - state.pageOrigins[index]) > 0.01 {
                start(state.select(index: index))
            } else {
                publish()
            }
            return
        }
        guard selected != destination else { publish(); return }
        let source = visibleSpaceID
        selected = destination
        owner.sidebarUI.spaceThemeTransitionSourceID = source
        let settlement = state.select(index: index)
        if animated { start(settlement) }
        else { state.adopt(rawPosition: settlement.targetPosition); publish() }
    }

    func selectionChanged() { synchronize() }

    var isTrackingOrAnimatingSidebarPages: Bool { state.isTracking || spring != nil }

    private var visibleSpaceID: UUID? {
        guard state.presentationPosition + sidebarWidth > configuredHomeWidth else { return nil }
        let position = Double(configuredLeadingIndex) + max(0, (state.presentationPosition - configuredHomeWidth) / sidebarWidth)
        let index = min(configuredSidebarPages.count - 1, Int(position.rounded(.down)))
        guard configuredSidebarPages.indices.contains(index), case .space(let id) = configuredSidebarPages[index] else { return nil }
        return id
    }

    private func canBegin(_ event: NSEvent) -> Bool {
        guard belongsToOwner(event.window) else { return false }
        if owner.isSpaceLibrarySelected || owner.shell.libraryProgress > 0 { return true }
        let host = owner.shell.sidebarHost
        guard host.window === event.window, !host.isHidden,
              owner.shell.sidebarVisible || owner.shell.floatingSidebar else { return false }
        return host.bounds.contains(host.convert(event.locationInWindow, from: nil))
    }

    private func belongsToOwner(_ window: NSWindow?) -> Bool {
        var candidate = window
        while let current = candidate {
            if current === owner.window { return true }
            candidate = current.parent
        }
        return false
    }

    private func cancelTracking() {
        pendingMayBeginWindow = nil
        guard state.isTracking else { return }
        awaitingAxis = false; consumesMomentum = false; inputWindow = nil
        _ = edge.end(at: now, cancelled: true)
        start(state.release(at: now, cancelled: true))
        trace("input-owner-cancel")
    }

    private func dockOwns(_ event: NSEvent) -> Bool {
        guard let content = event.window?.contentView else { return false }
        var hit = content.hitTest(content.convert(event.locationInWindow, from: nil))
        while let view = hit {
            if let dock = view as? SpaceDockView,
               let document = dock.scroll.documentView,
               document.bounds.width > dock.scroll.contentView.bounds.width { return true }
            hit = view.superview
        }
        return false
    }

    /// Initial ownership is decided by descendant NSScrollViews before the
    /// event reaches this responder hop. The local monitor never substitutes
    /// for that native boundary decision and never reposts an event.
    func receiveForwardedScroll(_ event: NSEvent) -> Bool {
        if monitoredPassThroughEvent === event { return false }
        if tracingEnabled {
            trace("native-forwarded-scroll", details: ["phase": event.phase.rawValue,
                "momentumPhase": event.momentumPhase.rawValue,
                "deltaX": event.scrollingDeltaX, "deltaY": event.scrollingDeltaY,
                "windowNumber": event.windowNumber])
        }
        let result = receive(event)
        if result == nil { return true }
        // These events reached the pager through the native chain. A pending
        // mayBegin/zero began is acknowledged here, while its first qualifying
        // changed must still arrive through the same native forwarding path.
        if event.phase.contains(.mayBegin), let pending = pendingMayBeginWindow,
           pending === event.window { return true }
        return event.phase.contains(.began) && state.isTracking && awaitingAxis
    }

    private func receiveMonitoredScroll(_ event: NSEvent) -> NSEvent? {
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            // A fresh gesture has its own native owner, even when the previous
            // accepted gesture left an unreceived momentum tail.
            if state.isTracking { cancelTracking() }
            pendingMayBeginWindow = nil
            consumesMomentum = false
            inputWindow = nil
            return event
        }
        if !event.momentumPhase.isEmpty {
            guard consumesMomentum else { return event }
            let result = receive(event)
            if result != nil { monitoredPassThroughEvent = event }
            return result
        }
        // Discrete input and an unclaimed first changed always stay in the
        // responder chain. Merely seeing mayBegin in a monitor confers no owner.
        guard event.hasPreciseScrollingDeltas, !event.phase.isEmpty,
              state.isTracking, !awaitingAxis else {
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                pendingMayBeginWindow = nil
                if state.isTracking && awaitingAxis { cancelTracking() }
                traceNativeEnd(event)
                monitoredPassThroughEvent = event
            }
            return event
        }
        let result = receive(event)
        if result != nil { monitoredPassThroughEvent = event }
        return result
    }

    private func traceNativeEnd(_ event: NSEvent) {
        guard tracingEnabled, belongsToOwner(event.window) else { return }
        trace("pass-native-ended", details: ["phase": event.phase.rawValue,
            "deltaX": event.scrollingDeltaX, "deltaY": event.scrollingDeltaY,
            "windowNumber": event.windowNumber,
            "nativeScrollSnapshot": "before-native-ended",
            "nativeScrollViews": mountedOutlineScrollDiagnostics(event: event)])
    }

    private func receive(_ event: NSEvent) -> NSEvent? {
        handleScroll(event)
    }

    private func handleScroll(_ event: NSEvent) -> NSEvent? {
        if state.isTracking, !belongsToOwner(event.window) {
            cancelTracking()
            return event
        }
        if !event.momentumPhase.isEmpty {
            let consume = consumesMomentum && (event.window === inputWindow || event.window === owner.window)
            if event.momentumPhase.contains(.ended) { consumesMomentum = false; inputWindow = nil }
            return consume ? nil : event
        }
        if !event.hasPreciseScrollingDeltas || event.phase.isEmpty {
            // This initial path is reached from native responder forwarding.
            guard event.scrollingDeltaX != 0,
                  abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY),
                  canBegin(event), !dockOwns(event) else { return event }
            let time = now
            guard time - lastDiscreteCommit > 0.25 else { return nil }
            if time - lastDiscreteEvent > 0.05 { discreteDelta = 0 }
            discreteDelta += Double(event.scrollingDeltaX)
            lastDiscreteEvent = time
            if abs(discreteDelta) > 1 {
                let step = discreteDelta > 0 ? -1 : 1
                let index = max(0, min(pages.count - 1, state.selectedIndex + step))
                stopAnimation()
                commit(index)
                start(state.select(index: index))
                discreteDelta = 0; lastDiscreteCommit = time
            }
            return nil
        }
        if event.phase.contains(.mayBegin) {
            pendingMayBeginWindow = canBegin(event) && !dockOwns(event) ? event.window : nil
            return event
        }
        if event.phase.contains(.began) {
            pendingMayBeginWindow = nil
            consumesMomentum = false
            guard canBegin(event), !dockOwns(event),
                  SpaceSwipeState.acceptsHorizontal(deltaX: Double(event.scrollingDeltaX),
                                                     deltaY: Double(event.scrollingDeltaY)) else { return event }
            beginTracking(event)
            return awaitingAxis ? event : nil
        }
        if !state.isTracking, event.phase.contains(.changed), pendingMayBeginWindow != nil {
            guard event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return event }
            let pendingWindow = pendingMayBeginWindow
            pendingMayBeginWindow = nil
            guard event.window === pendingWindow, canBegin(event), !dockOwns(event),
                  SpaceSwipeState.acceptsHorizontal(deltaX: Double(event.scrollingDeltaX),
                                                     deltaY: Double(event.scrollingDeltaY)) else { return event }
            // Arc also enters from mayBegin and accepts the first changed
            // event without requiring an intervening began event.
            beginTracking(event)
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) { pendingMayBeginWindow = nil }
        guard state.isTracking else {
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) { traceNativeEnd(event) }
            return event
        }
        if event.phase.contains(.changed) {
            if awaitingAxis {
                guard event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return event }
                awaitingAxis = false
                if !SpaceSwipeState.acceptsHorizontal(deltaX: Double(event.scrollingDeltaX),
                                                      deltaY: Double(event.scrollingDeltaY)) {
                    let settlement = state.release(at: event.timestamp, cancelled: true)
                    edge.reset(); consumesMomentum = false
                    owner.resetSpaceSwipeFeedback()
                    start(settlement)
                    return event
                }
            }
            state.track(deltaX: Double(event.scrollingDeltaX), at: event.timestamp)
            publish(); trace("changed")
            return nil
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            let hadNoAxis = awaitingAxis
            awaitingAxis = false
            let cancelled = event.phase.contains(.cancelled) || hadNoAxis
            let create = edge.end(at: now, cancelled: cancelled)
            let settlement = state.release(at: event.timestamp, cancelled: cancelled)
            trace("release", details: ["velocity": settlement.velocity, "target": settlement.targetPosition])
            commit(settlement.targetIndex)
            if create {
                owner.finishSpaceSwipeFeedback()
                edge.reset()
                owner.beginSpaceCreationFromSwipe()
            } else if pages != [.home] + sidebarPages.dropFirst(leadingIndex) {
                synchronize()
            } else { start(settlement) }
            trace(cancelled ? "cancelled" : "ended")
            return hadNoAxis ? event : nil
        }
        return nil
    }

    private func beginTracking(_ event: NSEvent) {
        let started = tracingEnabled ? now : 0
        synchronize()
        stopAnimation()
        owner.sidebarUI.spaceThemeTransitionSourceID = nil
        state.begin(at: event.timestamp)
        awaitingAxis = event.scrollingDeltaX == 0 && event.scrollingDeltaY == 0
        inputWindow = event.window
        consumesMomentum = true
        edge.begin(canCreateNewSpace: owner.sidebarUI.spaceCreationSession == nil,
                   lastPageIsVisible: state.presentationPosition + sidebarWidth > (state.pageOrigins.last ?? 0))
        publish(); trace("begin", details: tracingEnabled ? ["beginSeconds": now - started] : [:])
    }

    private func commit(_ index: Int) {
        guard pages.indices.contains(index) else { return }
        committing = true
        selected = pages[index]
        switch selected {
        case .home: owner.setSpaceSwipeLibrarySelected(true)
        case .space(let id):
            owner.setSpaceSwipeLibrarySelected(false)
            owner.setSpaceCreationSelected(false)
            owner.store.focusSpace(id)
        case .creation:
            owner.setSpaceSwipeLibrarySelected(false)
            owner.setSpaceCreationSelected(true)
        }
        committing = false
    }

    private func start(_ settlement: SpaceSwipeState.Settlement) {
        stopAnimation()
        let playback = SpaceSwipeSpringPlayback(settlement)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              !playback.isResolved else {
            state.adopt(rawPosition: settlement.targetPosition); publish(); finish(); return
        }
        spring = playback
        publish()
        if frameDriver == nil {
            frameDriver = SpaceSwipeFrameDriver { [weak self] frame in self?.tick(frame) }
        }
        guard frameDriver?.setPaused(false) == true else {
            trace("frame-driver-unavailable")
            state.adopt(rawPosition: settlement.targetPosition)
            stopAnimation(); publish(); finish(); return
        }
    }

    private func tick(_ frame: SpaceSwipeAnimationFrame) {
        guard var spring else { return }
        let sample = spring.advance(frame)
        self.spring = spring
        state.adopt(rawPosition: sample.position)
        publish()
        trace("frame", details: ["frameTimestamp": frame.timestamp,
            "frameTargetTimestamp": frame.targetTimestamp, "frameDelta": frame.duration,
            "springElapsed": spring.elapsed, "springVelocity": sample.velocity])
        if spring.isResolved {
            state.adopt(rawPosition: spring.targetPosition)
            stopAnimation(); publish(); finish()
        }
    }

    private func stopAnimation() {
        // Motion reads/stops its last frame-updated value. Do not extrapolate
        // to request/gesture uptime before a driver callback has run.
        frameDriver?.setPaused(true)
        spring = nil
    }

    private func publish() {
        let started = tracingEnabled ? now : 0
        let position = state.presentationPosition
        if edge.isEligible {
            if edge.update(presentationPosition: position, lastPageOrigin: state.pageOrigins.last ?? 0, time: now) {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            owner.updateSpaceSwipeFeedback(edge)
        }
        let sidebarPosition = Double(configuredLeadingIndex) + max(0, (position - configuredHomeWidth) / sidebarWidth)
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) {
            owner.sidebarUI.spacePresentationPosition = CGFloat(sidebarPosition)
            let selectedIndex = sidebarPages.firstIndex(of: .space(owner.store.focusedSpaceID)) ?? 0
            owner.sidebarUI.spaceSwipe = CGFloat(sidebarPosition) - CGFloat(selectedIndex)
        }
        let themeStart = tracingEnabled ? now : 0
        owner.updateSpaceSwipeThemeSurfaces()
        let homeStart = tracingEnabled ? now : 0
        let progress = min(1, max(0, 1 - position / configuredHomeWidth))
        owner.presentSpaceSwipeLibrary(progress: CGFloat(progress))
        if tracingEnabled {
            publicationTiming = ["publicationTime": now, "publishSeconds": now - started,
                "themeSurfacesSeconds": homeStart - themeStart,
                "homeSeconds": now - homeStart]
        }
    }

    private func finish() {
        if edge.isEligible { edge.reset(); owner.resetSpaceSwipeFeedback() }
        if selected != .home, leadingSpaceID != nil {
            // Clear the leading Space and rebuild the full strip after Home's
            // tracking/settlement ends.
            leadingSpaceID = nil
            configuredLeadingIndex = 0
            configuredSidebarPages = sidebarPages
            pages = [.home] + sidebarPages
            let index = pages.firstIndex(of: selected) ?? 1
            state.reconfigure(pageWidths: [homeWidth] + Array(repeating: desiredSidebarWidth, count: pages.count - 1),
                              selectedIndex: index)
            publish()
        }
        owner.sidebarUI.spaceThemeTransitionSourceID = nil
        owner.spaceSwipeSettlementFinished()
        trace("settled")
    }

    func recordRefreshDuration(_ duration: TimeInterval) {
        trace("refresh", details: ["refreshSeconds": duration])
    }

    /// Called only by the isolated pass-native-ended trace. Cached, detached
    /// page hosts are outside this hierarchy; this records mounted outlines
    /// before returning the event to AppKit, without changing scroll state.
    private func mountedOutlineScrollDiagnostics(event: NSEvent) -> [[String: Any]] {
        func rect(_ value: NSRect) -> [Double] {
            [Double(value.minX), Double(value.minY), Double(value.width), Double(value.height)]
        }
        let sidebar = owner.shell.sidebarHost
        let spaceIDs = owner.store.spaceOrder
        var result: [[String: Any]] = []
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView, let outline = scroll.documentView as? NSOutlineView {
                var ancestor = scroll.superview
                var spaceID: UUID?
                while let candidate = ancestor {
                    if let pager = candidate as? SidebarNativePagerView {
                        spaceID = spaceIDs.first { id in
                            pager.hostingView(for: id).map { scroll.isDescendant(of: $0) } == true
                        }
                        break
                    }
                    ancestor = candidate.superview
                }
                let point = scroll.convert(event.locationInWindow, from: nil)
                result.append(["spaceID": spaceID?.uuidString ?? "",
                    "windowNumber": scroll.window?.windowNumber ?? -1,
                    "rows": outline.numberOfRows,
                    "clipBounds": rect(scroll.contentView.bounds),
                    "documentFrame": rect(outline.frame),
                    "visibleRect": rect(outline.visibleRect),
                    "documentVisibleRect": rect(scroll.documentVisibleRect),
                    "frameInSidebar": rect(scroll.convert(scroll.bounds, to: sidebar)),
                    "hidden": scroll.isHiddenOrHasHiddenAncestor,
                    "eventInside": scroll.window === event.window && scroll.bounds.contains(point)])
                return
            }
            for child in view.subviews { visit(child) }
        }
        visit(sidebar)
        return result
    }

    private func trace(_ event: String, details: [String: Any] = [:]) {
        guard tracingEnabled else { return }
        var record: [String: Any] = ["event": event, "time": now, "raw": state.rawPosition,
            "presentation": state.presentationPosition, "selectedIndex": state.selectedIndex,
            "tracking": state.isTracking, "homeWidth": configuredHomeWidth, "sidebarWidth": sidebarWidth,
            "homeProgress": owner.shell.libraryProgress,
            "sidebarPosition": Double(owner.sidebarUI.spacePresentationPosition ?? 0),
            "leadingIndex": configuredLeadingIndex,
            "themeSource": owner.sidebarUI.spaceThemeTransitionSourceID?.uuidString ?? "",
            "creation": owner.sidebarUI.spaceCreationSession != nil,
            "focusedScrollOffset": owner.sidebarUI.spaceScrollOffsets[owner.store.focusedSpaceID] ?? 0]
        record.merge(details) { _, value in value }
        record.merge(publicationTiming) { value, _ in value }
        guard var bytes = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) else { return }
        bytes.append(10)
        let path = AppPaths.file("space-swipe.jsonl")
        if !FileManager.default.fileExists(atPath: path.path) { FileManager.default.createFile(atPath: path.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: path) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd(); try? handle.write(contentsOf: bytes)
    }
}
