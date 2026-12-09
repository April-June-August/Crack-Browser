import Foundation

/// Position-domain Space paging, as in Arc.
/// Origins and velocities are points / points per second, never page fractions.
struct SpaceSwipeState {
    struct Settlement: Equatable {
        var targetIndex: Int
        var targetPosition: Double
        var initialPosition: Double
        var velocity: Double
    }

    private struct Sample {
        var time: Double
        var position: Double
    }

    private(set) var pageWidths: [Double]
    private(set) var pageOrigins: [Double]
    private(set) var selectedIndex: Int
    private(set) var rawPosition: Double
    private(set) var beginIndex: Int?
    private(set) var isTracking = false
    private(set) var interruptedSession = false
    /// Only custom presentation-session adoption supplies this override in Arc.
    var presentationAdoptionRange: ClosedRange<Double>?
    private var samples: [Sample] = []

    init(pageWidths: [Double], selectedIndex: Int) {
        precondition(pageWidths.allSatisfy { $0.isFinite && $0 > 0 })
        self.pageWidths = pageWidths
        self.pageOrigins = Self.origins(for: pageWidths)
        self.selectedIndex = Self.validIndex(selectedIndex, count: pageWidths.count)
        self.rawPosition = pageOrigins.isEmpty ? 0 : pageOrigins[self.selectedIndex]
    }

    static func origins(for widths: [Double]) -> [Double] {
        var origin = 0.0
        return widths.map { width in defer { origin += width }; return origin }
    }

    private static func validIndex(_ index: Int, count: Int) -> Int {
        max(0, min(index, count - 1))
    }

    var globalRange: ClosedRange<Double> { 0...(pageOrigins.last ?? 0) }

    /// Tracking is restricted to origins adjacent to the begin page.
    var presentationRange: ClosedRange<Double> {
        if let presentationAdoptionRange { return presentationAdoptionRange }
        guard let beginIndex, !pageOrigins.isEmpty else { return globalRange }
        let lower = max(0, beginIndex - 1)
        let upper = min(pageOrigins.count - 1, beginIndex + 1)
        return pageOrigins[lower]...pageOrigins[upper]
    }

    var presentationPosition: Double {
        Self.rubberBand(rawPosition, in: presentationRange)
    }

    /// 255 and 0.15 operate on point coordinates.
    static func rubberBand(_ position: Double, in range: ClosedRange<Double>) -> Double {
        let clamped = min(max(position, range.lowerBound), range.upperBound)
        let excess = position - clamped
        let distance = 255 * (1 - 1 / (abs(excess) * 0.15 / 255 + 1))
        return clamped + (excess < 0 ? -distance : distance)
    }

    /// Inverts the presentation transform on adoption.
    static func rawPosition(forPresentation position: Double,
                            in range: ClosedRange<Double>) -> Double {
        let clamped = min(max(position, range.lowerBound), range.upperBound)
        let excess = position - clamped
        precondition(abs(excess) < 255)
        let distance = abs(excess) * 255 / ((255 - abs(excess)) * 0.15)
        return clamped + (excess < 0 ? -distance : distance)
    }

    static func acceptsHorizontal(deltaX: Double, deltaY: Double) -> Bool {
        abs(deltaX) >= abs(deltaY)
    }

    /// The AppKit transport owns event phases. Arc does not add the initial began
    /// event's delta; only subsequent changed events call track(deltaX:at:).
    mutating func begin(at time: Double, rawPosition: Double? = nil,
                        interruptedSession: Bool = false) {
        if let rawPosition { self.rawPosition = rawPosition }
        beginIndex = pageOrigins.isEmpty ? nil : selectedIndex
        presentationAdoptionRange = nil
        self.interruptedSession = interruptedSession
        isTracking = true
        samples.removeAll(keepingCapacity: true)
    }

    mutating func track(deltaX: Double, at time: Double) {
        guard isTracking else { return }
        rawPosition += deltaX * -0.5
        samples.append(Sample(time: time, position: rawPosition))
        pruneSamples(at: time)
    }

    mutating func adopt(rawPosition: Double) { self.rawPosition = rawPosition }

    /// Event timestamps are monotonic seconds. Arc retains values aged exactly
    /// 100 ms, but its velocity getter rejects a first-to-last span >= 100 ms.
    mutating func velocity(at time: Double) -> Double {
        pruneSamples(at: time)
        guard samples.count > 1, let first = samples.first, let last = samples.last else { return 0 }
        let span = last.time - first.time
        guard span > 0, span < 0.1 else { return 0 }
        return (last.position - first.position) / span
    }

    private mutating func pruneSamples(at time: Double) {
        samples.removeAll { time - $0.time > 0.1 }
    }

    /// Nearest origin below 5 pt/s; otherwise the directional enclosing origin,
    /// constrained to the begin page's two neighbours.
    func targetIndex(position: Double, velocity: Double) -> Int {
        guard !pageOrigins.isEmpty else { return 0 }
        let begin = beginIndex ?? selectedIndex
        guard let floor = pageOrigins.lastIndex(where: { $0 <= position }) else { return 0 }
        var target: Int
        if abs(velocity) < 5 {
            target = pageOrigins.indices.min {
                abs(pageOrigins[$0] - position) < abs(pageOrigins[$1] - position)
            } ?? 0
        } else if interruptedSession {
            target = begin + (velocity > 0 ? 1 : -1)
        } else {
            target = floor + (velocity > 0 ? 1 : 0)
        }
        return max(0, max(begin - 1, min(target, min(begin + 1, pageOrigins.count - 1))))
    }

    /// Explicit transport cancellation returns to the selected page. Arc's
    /// custom-session cancelled branch does this; applying it to AppKit teardown
    /// is Crack's cleanup adaptation. A reversed gesture ends through nearest-page
    /// selection, without this cancellation override.
    mutating func release(at time: Double, cancelled: Bool = false) -> Settlement {
        let presented = presentationPosition
        var releaseVelocity = cancelled ? 0 : velocity(at: time)
        let target = cancelled ? selectedIndex : targetIndex(position: presented, velocity: releaseVelocity)
        let targetPosition = pageOrigins.isEmpty ? 0 : pageOrigins[target]
        if (releaseVelocity >= 0) == (presented > targetPosition) { releaseVelocity = 0 }
        // Clear the tracking range, adopting presentation only inside the full
        // range. True endpoint overscroll remains raw and bands continuously
        // throughout the return spring.
        beginIndex = nil
        presentationAdoptionRange = nil
        if globalRange.contains(presented) { rawPosition = presented }
        isTracking = false
        interruptedSession = false
        samples.removeAll(keepingCapacity: true)
        selectedIndex = target
        return Settlement(targetIndex: target, targetPosition: targetPosition,
                          initialPosition: rawPosition, velocity: releaseVelocity)
    }

    mutating func select(index: Int, rawPosition: Double? = nil, velocity: Double = 0) -> Settlement {
        self.rawPosition = rawPosition ?? self.rawPosition
        selectedIndex = Self.validIndex(index, count: pageOrigins.count)
        beginIndex = nil
        presentationAdoptionRange = nil
        isTracking = false
        interruptedSession = false
        samples.removeAll(keepingCapacity: true)
        return Settlement(targetIndex: selectedIndex,
                          targetPosition: pageOrigins.isEmpty ? 0 : pageOrigins[selectedIndex],
                          initialPosition: self.rawPosition, velocity: velocity)
    }

    /// The owner resolves stable page IDs before supplying indices. Preserve the
    /// presentation offset relative to that page across width/model changes.
    mutating func reconfigure(pageWidths: [Double], selectedIndex: Int,
                              preservePresentationOffset: Bool = true) {
        precondition(pageWidths.allSatisfy { $0.isFinite && $0 > 0 })
        let oldOrigin = pageOrigins.isEmpty ? 0 : pageOrigins[self.selectedIndex]
        let offset = presentationPosition - oldOrigin
        let wasTracking = isTracking
        self.pageWidths = pageWidths
        self.pageOrigins = Self.origins(for: pageWidths)
        self.selectedIndex = Self.validIndex(selectedIndex, count: pageWidths.count)
        beginIndex = wasTracking && !pageOrigins.isEmpty ? self.selectedIndex : nil
        isTracking = wasTracking && !pageOrigins.isEmpty
        if !isTracking { interruptedSession = false }
        presentationAdoptionRange = nil
        let newOrigin = pageOrigins.isEmpty ? 0 : pageOrigins[self.selectedIndex]
        rawPosition = preservePresentationOffset
            ? Self.rawPosition(forPresentation: newOrigin + offset, in: presentationRange)
            : newOrigin
        samples.removeAll(keepingCapacity: true)
    }
}

/// Closed-form unit-mass, critically damped spring. Arc's default Space swipe
/// response is 0.4 and damping ratio 1. The elapsed-time evaluator makes
/// pointer re-entry independent of frame cadence; it is a Crack adaptation of
/// Arc's spring parameters, not Arc's animation integrator.
struct SpaceSwipeSpring {
    struct Sample: Equatable {
        var position: Double
        var velocity: Double
    }

    var initialPosition: Double
    var targetPosition: Double
    var initialVelocity: Double
    var response: Double = 0.4

    init(initialPosition: Double, targetPosition: Double, initialVelocity: Double,
         response: Double = 0.4) {
        precondition(response > 0 && response.isFinite)
        self.initialPosition = initialPosition
        self.targetPosition = targetPosition
        self.initialVelocity = initialVelocity
        self.response = response
    }

    init(_ settlement: SpaceSwipeState.Settlement, response: Double = 0.4) {
        self.init(initialPosition: settlement.initialPosition,
                  targetPosition: settlement.targetPosition,
                  initialVelocity: settlement.velocity, response: response)
    }

    func sample(elapsed: Double) -> Sample {
        let t = max(0, elapsed)
        let omega = 2 * Double.pi / response
        let displacement = initialPosition - targetPosition
        let coefficient = initialVelocity + omega * displacement
        let decay = exp(-omega * t)
        return Sample(position: targetPosition + (displacement + coefficient * t) * decay,
                      velocity: (initialVelocity - omega * coefficient * t) * decay)
    }

    /// The resolving epsilon is 0.01, and both value and velocity must resolve
    /// (no early crossing resolution).
    func isResolved(_ sample: Sample) -> Bool {
        abs(sample.position - targetPosition) <= 0.01 && abs(sample.velocity) <= 0.01
    }

    func isResolved(elapsed: Double) -> Bool { isResolved(sample(elapsed: elapsed)) }
}
