import Foundation

/// Animation frames use CoreVideo video-clock seconds, not uptime since the
/// animation request.
struct SpaceSwipeAnimationFrame: Equatable, Sendable {
    let timestamp: Double
    var targetTimestamp: Double
    var duration: Double { targetTimestamp - timestamp }
}

/// The caller supplies synchronization. Arc's pending frame preserves its
/// first timestamp and updates only its target until the main queue drains it.
struct SpaceSwipeFrameCoalescer: Sendable {
    private(set) var pending: SpaceSwipeAnimationFrame?

    /// True means the nil→pending transition must enqueue one delivery.
    mutating func offer(_ frame: SpaceSwipeAnimationFrame) -> Bool {
        if pending != nil {
            pending?.targetTimestamp = frame.targetTimestamp
            return false
        }
        pending = frame
        return true
    }

    mutating func drain() -> SpaceSwipeAnimationFrame? {
        let result = pending
        pending = nil
        return result
    }
}

/// Crack's analytic solver is advanced only by delivered source-frame durations.
/// Reads between frames expose the stored value and velocity without advancing
/// to a wall-clock time. No first-frame zero or frame-duration cap is added.
struct SpaceSwipeSpringPlayback {
    let spring: SpaceSwipeSpring
    private(set) var elapsed: Double = 0
    private(set) var sample: SpaceSwipeSpring.Sample

    init(_ settlement: SpaceSwipeState.Settlement) {
        spring = SpaceSwipeSpring(settlement)
        sample = .init(position: settlement.initialPosition, velocity: settlement.velocity)
    }

    var targetPosition: Double { spring.targetPosition }
    var isResolved: Bool { spring.isResolved(sample) }

    @discardableResult
    mutating func advance(_ frame: SpaceSwipeAnimationFrame) -> SpaceSwipeSpring.Sample {
        elapsed += frame.duration
        sample = spring.sample(elapsed: elapsed)
        return sample
    }
}
