import AppKit
import QuartzCore

/// Source/window-scoped native event bridge. Logical frames remain independent
/// of the separately owned physical-host projection. The monitor preserves
/// every NSEvent; it never synthesizes trackpad phases or mouse velocity.
@MainActor
final class PictureInPictureAuxiliaryGestures: NSObject {
    private weak var contentView: NSView?
    private let targetProvider: () -> NSWindow?
    private let panIsActive: () -> Bool
    private var monitor: Any?
    private var scrollState: PictureInPictureGesturePolicy.ScrollState?
    private var pinchGesture: PictureInPicturePanPolicy.Gesture?
    private var resizeAnchor = PictureInPictureGesturePolicy.ResizeAnchor.nativeInitial
    private var lastAcceptedWheelTime = CACurrentMediaTime()
    private var isWarpingCursor = false
    private var ownsHiddenUntilMouseMoves = false
    private lazy var pinch: NSMagnificationGestureRecognizer = {
        let recognizer = NSMagnificationGestureRecognizer(target: self, action: #selector(didMagnify(_:)))
        return recognizer
    }()

    init(contentView: NSView, targetProvider: @escaping () -> NSWindow?,
         panIsActive: @escaping () -> Bool) {
        self.contentView = contentView
        self.targetProvider = targetProvider
        self.panIsActive = panIsActive
        super.init()
    }

    func install() {
        guard monitor == nil, let contentView, contentView.window != nil else { return }
        if !contentView.gestureRecognizers.contains(where: { $0 === pinch }) {
            contentView.addGestureRecognizer(pinch)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .mouseMoved, .leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.receive(event) }
            return event
        }
    }

    /// Source teardown disposes transport ownership. Native scroll Cancelled
    /// remains distinct and does not call this cleanup or synthesize Ended.
    func invalidate() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let contentView { contentView.removeGestureRecognizer(pinch) }
        scrollState = nil
        pinchGesture = nil
        resizeAnchor = .nativeInitial
        isWarpingCursor = false
        if ownsHiddenUntilMouseMoves { NSCursor.setHiddenUntilMouseMoves(false) }
        ownsHiddenUntilMouseMoves = false
    }

    /// Shared native begin storage, used by pan, scroll and pinch as well as
    /// Command's inactive-spring capture. Constructor state remains truly zero.
    func rememberGesture(_ gesture: PictureInPicturePanPolicy.Gesture) {
        resizeAnchor = PictureInPictureGesturePolicy.ResizeAnchor(gesture: gesture)
        if let window = targetProvider() {
            PictureInPictureChrome.shared.rememberVisualAnchor(gesture.grabAnchorInContent, in: window)
        }
    }

    private func receive(_ event: NSEvent) {
        guard let contentView, let window = targetProvider(),
              PictureInPictureChrome.shared.ownsPresentationWindow(window),
              event.window === contentView.window else { return }
        if event.type == .mouseMoved {
            isWarpingCursor = false
            ownsHiddenUntilMouseMoves = false
            return
        }
        guard event.type == .scrollWheel || event.type == .leftMouseDown else { return }
        guard let local = contentPoint(event.locationInWindow),
              let currentFrame = PictureInPictureChrome.shared.logicalFrame(in: window) else { return }
        let contentBounds = (contentView as? PictureInPicturePanelContentView)?.physicalPlan?.contentBounds
            ?? contentView.bounds
        if event.type == .leftMouseDown {
            if contentBounds.contains(local) { PictureInPictureChrome.shared.activateInputOwner(in: window) }
            return
        }
        let phase = PictureInPictureGesturePolicy.ScrollPhase(rawValue: event.phase.rawValue)
        let input = PictureInPictureGesturePolicy.ScrollInput(phase: phase,
            momentumPhase: event.momentumPhase.rawValue,
            hasPreciseDeltas: event.hasPreciseScrollingDeltas,
            commandDown: event.modifierFlags.contains(.command),
            insideContent: contentBounds.contains(local), matchesContentWindow: true)
        switch PictureInPictureGesturePolicy.dispatch(input, hasActiveDragScroll: scrollState != nil) {
        case .passThrough: return
        case .commandResize:
            commandScroll(event, local: local, window: window)
        case let .dragScroll(begins, clearsActiveAfterDelivery):
            if begins {
                guard let state = PictureInPictureGesturePolicy.ScrollState(frameAtBegin: currentFrame,
                        anchorInContent: local, mouseAtBegin: NSEvent.mouseLocation,
                        beginTime: Date.timeIntervalSinceReferenceDate),
                      PictureInPictureChrome.shared.beginPan(in: window) else { return }
                PictureInPictureChrome.shared.activateInputOwner(in: window)
                PictureInPictureDiagnostics.log("pip-scroll-begin frame=\(currentFrame) anchor=\(local) main=\(window.isMainWindow) canMain=\(window.canBecomeMain) proxyActivation=exact")
                scrollState = state
                rememberGesture(state.gesture)
                PictureInPictureChrome.shared.beginVisualScroll(anchor: local, in: window)
                NSCursor.setHiddenUntilMouseMoves(true)
                ownsHiddenUntilMouseMoves = true
            }
            defer { if clearsActiveAfterDelivery { scrollState = nil } }
            guard var state = scrollState,
                  let delta = PictureInPictureGesturePolicy.convertedScrollDelta(
                    raw: CGPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY),
                    directionInverted: event.isDirectionInvertedFromDevice),
                  let effect = state.receive(phase: phase, convertedDelta: delta,
                    referenceTime: Date.timeIntervalSinceReferenceDate) else { return }
            scrollState = state
            PictureInPictureChrome.shared.noteVisualScrollTimestamp(state.lastEventTime, in: window)
            let screens = Self.screens
            switch effect {
            case .began, .noMovement: break
            case let .tracking(proposedFrame, _):
                guard let frame = PictureInPictureGesturePolicy.scrollTrackingFrame(proposedFrame,
                    screens: screens) else { return }
                PictureInPictureChrome.shared.updateVisualScroll(delta: delta, timestamp: state.lastEventTime, in: window)
                PictureInPictureChrome.shared.applyLogicalFrame(frame, in: window)
            case let .release(previousDelta):
                guard let index = Self.selectedScreenIndex(for: window), let aspect = Self.aspect(for: window),
                      let release = PictureInPictureGesturePolicy.scrollRelease(gesture: state.gesture,
                        currentFrame: currentFrame, previousEventDelta: previousDelta,
                        aspect: aspect, screens: screens, currentScreenIndex: index) else { return }
                isWarpingCursor = PictureInPictureGesturePolicy.shouldWarpAfterScroll(
                    mouseNow: NSEvent.mouseLocation, mouseAtBegin: state.mouseAtBegin,
                    fast: release.usesFastProjection, referenceTime: Date.timeIntervalSinceReferenceDate,
                    beginTime: state.beginTime, isWarpingCursor: isWarpingCursor)
                if isWarpingCursor {
                    warp(PictureInPictureGesturePolicy.scrollWarpTarget(targetFrame: release.targetFrame,
                        gesture: state.gesture), screens: screens)
                } else {
                    NSCursor.setHiddenUntilMouseMoves(false)
                    NSCursor.unhide()
                    ownsHiddenUntilMouseMoves = false
                }
                PictureInPictureDiagnostics.log("pip-scroll-release delta=\(previousDelta) target=\(release.targetFrame) fast=\(release.usesFastProjection) warp=\(isWarpingCursor)")
                PictureInPictureChrome.shared.endVisualScroll(in: window)
                PictureInPictureChrome.shared.finishPan(release, in: window)
            case .cancelWithoutRelease:
                PictureInPictureDiagnostics.log("pip-scroll-cancel noRelease=true")
            }
        }
    }

    private func commandScroll(_ event: NSEvent, local: CGPoint, window: NSWindow) {
        let chrome = PictureInPictureChrome.shared
        guard let frame = chrome.logicalFrame(in: window) else { return }
        PictureInPictureDiagnostics.log("pip-command-event timestamp=\(event.timestamp) number=\(event.eventNumber) rawY=\(event.scrollingDeltaY) inverted=\(event.isDirectionInvertedFromDevice) phase=\(event.phase.rawValue) momentum=\(event.momentumPhase.rawValue)")
        let active = chrome.hasActiveFrameSpring(in: window)
        let anchor = active ? resizeAnchor : PictureInPictureGesturePolicy.ResizeAnchor(
            frameAtBegin: frame, grabAnchorInContent: local)
        guard let anchor,
              let aspect = Self.aspect(for: window),
              let index = Self.selectedScreenIndex(for: window), Self.screens.indices.contains(index),
              let plan = PictureInPictureGesturePolicy.commandResize(anchor: anchor,
                currentFrame: frame, rawVerticalDelta: event.scrollingDeltaY,
                directionInverted: event.isDirectionInvertedFromDevice,
                mediaTime: CACurrentMediaTime(), lastAcceptedMediaTime: lastAcceptedWheelTime,
                panIsBeganOrChanged: panIsActive(),
                pinchIsBeganOrChanged: pinch.state == .began || pinch.state == .changed,
                aspect: aspect, screen: Self.screens[index]) else { return }
        resizeAnchor = anchor
        chrome.rememberVisualAnchor(anchor.grabAnchorInContent, in: window)
        lastAcceptedWheelTime = plan.acceptedMediaTime
        PictureInPictureDiagnostics.log("pip-command-resize factor=\(plan.factor) target=\(plan.targetFrame) retainedSpring=\(active)")
        chrome.retargetFrameSpring(to: plan.targetFrame, in: window)
    }

    @objc private func didMagnify(_ recognizer: NSMagnificationGestureRecognizer) {
        guard contentView != nil, let window = targetProvider(),
              PictureInPictureChrome.shared.ownsPresentationWindow(window) else { pinchGesture = nil; return }
        switch recognizer.state {
        case .began:
            guard let frame = PictureInPictureChrome.shared.logicalFrame(in: window),
                  let anchor = contentPoint(recognizer.location(in: nil)),
                  let gesture = PictureInPicturePanPolicy.Gesture(frameAtBegin: frame,
                    grabAnchorInContent: anchor),
                  PictureInPictureChrome.shared.beginPan(in: window) else { return }
            pinchGesture = gesture
            rememberGesture(gesture)
            PictureInPictureDiagnostics.log("pip-pinch-begin frame=\(frame) anchor=\(gesture.grabAnchorInContent)")
        case .changed:
            guard let pinchGesture, let aspect = Self.aspect(for: window),
                  let index = Self.selectedScreenIndex(for: window), Self.screens.indices.contains(index),
                  let plan = PictureInPictureGesturePolicy.pinchChanged(gesture: pinchGesture,
                    currentFrame: PictureInPictureChrome.shared.logicalFrame(in: window) ?? pinchGesture.frameAtBegin,
                    magnification: recognizer.magnification,
                    aspect: aspect, screen: Self.screens[index]) else { return }
            if plan.requestsAlignmentHaptic {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            }
            PictureInPictureChrome.shared.applyLogicalFrame(plan.frame, in: window)
        case .ended, .cancelled:
            guard let gesture = pinchGesture else { return }
            pinchGesture = nil
            let screens = Self.screens
            guard let index = Self.selectedScreenIndex(for: window), screens.indices.contains(index),
                  let aspect = Self.aspect(for: window),
                  let release = PictureInPictureGesturePolicy.pinchRelease(gesture: gesture,
                    currentFrame: PictureInPictureChrome.shared.logicalFrame(in: window) ?? gesture.frameAtBegin,
                    currentCorner: PictureInPictureChrome.shared.retainedCorner(in: window),
                    aspect: aspect, screen: screens[index]) else { return }
            if isWarpingCursor {
                warp(PictureInPictureGesturePolicy.pinchWarpTarget(targetFrame: release.targetFrame,
                    gesture: gesture), screens: screens)
            }
            PictureInPictureDiagnostics.log("pip-pinch-release state=\(recognizer.state.rawValue) target=\(release.targetFrame)")
            PictureInPictureChrome.shared.finishPan(release, in: window)
        default: break
        }
    }

    private func warp(_ point: CGPoint?, screens: [PictureInPicturePresentationScreen]) {
        guard let point, let cgPoint = PictureInPictureGesturePolicy.coreGraphicsWarpPoint(
                appKitPoint: point, screens: screens) else { return }
        let result = CGWarpMouseCursorPosition(cgPoint)
        PictureInPictureDiagnostics.log("pip-cursor-warp point=\(cgPoint) result=\(result.rawValue)")
        NSCursor.setHiddenUntilMouseMoves(true)
        ownsHiddenUntilMouseMoves = true
    }

    private func contentPoint(_ windowPoint: CGPoint) -> CGPoint? {
        guard let contentView else { return nil }
        if let root = contentView as? PictureInPicturePanelContentView {
            return root.contentPoint(forWindowPoint: windowPoint)
        }
        return contentView.convert(windowPoint, from: nil)
    }

    private static var screens: [PictureInPicturePresentationScreen] {
        NSScreen.screens.map { .init(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }
    private static func selectedScreenIndex(for window: NSWindow) -> Int? {
        NSScreen.screens.firstIndex { $0 === window.screen }
    }
    private static func aspect(for window: NSWindow) -> CGFloat? {
        PictureInPictureWindowGeometry.aspect(window.contentAspectRatio)
            ?? PictureInPictureWindowGeometry.aspect(PictureInPictureChrome.shared.logicalFrame(in: window)?.size ?? window.frame.size)
    }
}
