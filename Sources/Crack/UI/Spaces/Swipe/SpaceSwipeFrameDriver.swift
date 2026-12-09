import AppKit
import CoreVideo

/// Thread-safe CV callback bridge. Pausing the native link does not erase an
/// already queued frame: current Motion.CoreVideoDriver has the same behavior.
private final class SpaceSwipeFrameRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var coalescer = SpaceSwipeFrameCoalescer()
    private var invalidated = false
    private let onFrame: @MainActor @Sendable (SpaceSwipeAnimationFrame) -> Void

    init(onFrame: @escaping @MainActor @Sendable (SpaceSwipeAnimationFrame) -> Void) {
        self.onFrame = onFrame
    }

    func offer(_ frame: SpaceSwipeAnimationFrame) {
        lock.lock()
        let enqueue = !invalidated && coalescer.offer(frame)
        lock.unlock()
        guard enqueue else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let frame = self.coalescer.drain()
            let valid = !self.invalidated
            self.lock.unlock()
            if valid, let frame { self.onFrame(frame) }
        }
    }

    func invalidate() {
        lock.lock()
        invalidated = true
        _ = coalescer.drain()
        lock.unlock()
    }
}

/// Crack AppKit adapter for Arc's CVDisplayLink animation clock. The
/// animation/controller registry remains Crack's window-local transport; frame
/// timestamps, main-queue coalescing and pause behavior follow Arc.
@MainActor
final class SpaceSwipeFrameDriver {
    private let relay: SpaceSwipeFrameRelay
    private let displayLink: CVDisplayLink

    init?(displayID: CGDirectDisplayID? = nil, onFrame: @escaping @MainActor @Sendable (SpaceSwipeAnimationFrame) -> Void) {
        relay = SpaceSwipeFrameRelay(onFrame: onFrame)
        var link: CVDisplayLink?
        let status = if let displayID { CVDisplayLinkCreateWithCGDisplay(displayID, &link) }
            else { CVDisplayLinkCreateWithActiveCGDisplays(&link) }
        guard status == kCVReturnSuccess, let link else { return nil }
        displayLink = link
        let context = Unmanaged.passUnretained(relay).toOpaque()
        guard CVDisplayLinkSetOutputCallback(link, { _, current, output, _, _, context in
            guard let context else { return kCVReturnSuccess }
            let relay = Unmanaged<SpaceSwipeFrameRelay>.fromOpaque(context).takeUnretainedValue()
            relay.offer(.init(timestamp: Double(current.pointee.videoTime) / Double(current.pointee.videoTimeScale),
                              targetTimestamp: Double(output.pointee.videoTime) / Double(output.pointee.videoTimeScale)))
            return kCVReturnSuccess
        }, context) == kCVReturnSuccess,
              // Arc's display-link driver explicitly selects the main CG display after
              // registering its callback.
              CVDisplayLinkSetCurrentCGDisplay(link, CGMainDisplayID()) == kCVReturnSuccess else { return nil }
    }

    @discardableResult
    func setPaused(_ paused: Bool) -> Bool {
        let running = CVDisplayLinkIsRunning(displayLink)
        if paused { return !running || CVDisplayLinkStop(displayLink) == kCVReturnSuccess }
        return running || CVDisplayLinkStart(displayLink) == kCVReturnSuccess
    }

    func invalidate() {
        _ = setPaused(true)
        // Terminal window teardown may discard queued work. Ordinary animation
        // stop/resume never calls this and therefore preserves pending pairs.
        relay.invalidate()
    }

    deinit {
        CVDisplayLinkStop(displayLink)
        relay.invalidate()
    }
}
