import Foundation

/// Arc's window activity clock sleeps with a full-interval tolerance.
/// Foundation's repeating Timer caps that tolerance, so this transport keeps
/// Arc's deadline calculation and cancellation on a ContinuousClock.
@MainActor
final class WindowRecencyClock {
    let timeInterval: TimeInterval
    let tolerance: TimeInterval
    private(set) var isValid = true
    private let action: @MainActor () -> Void
    private var task: Task<Void, Never>?

    init(timeInterval: TimeInterval = 60, tolerance: TimeInterval = 60,
         action: @escaping @MainActor () -> Void) {
        precondition(timeInterval.isFinite && timeInterval > 0)
        precondition(tolerance.isFinite && tolerance >= 0)
        self.timeInterval = timeInterval
        self.tolerance = tolerance
        self.action = action
        let interval = Duration.seconds(timeInterval)
        let leeway = Duration.seconds(tolerance)
        let clock = ContinuousClock()
        task = Task { [weak self] in
            var previous: ContinuousClock.Instant?
            while !Task.isCancelled {
                let deadline = Self.nextDeadline(previous: previous, now: clock.now, interval: interval)
                do { try await clock.sleep(until: deadline, tolerance: leeway) }
                catch { return }
                guard !Task.isCancelled, let self, self.isValid else { return }
                // Arc's iterator records the calculated deadline, while its yielded value
                // independently reads Clock.now.
                previous = deadline
                self.action()
            }
        }
    }

    /// Diagnostic/manual delivery does not change the periodic deadline.
    func fire() {
        guard isValid else { return }
        action()
    }

    func invalidate() {
        guard isValid else { return }
        isValid = false
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }

    /// The overdue branch advances `base`, rather than `candidate`, by the
    /// rounded-up interval count. Keep that receiver choice: the resulting
    /// deadline may already have passed.
    nonisolated static func nextDeadline(previous: ContinuousClock.Instant?, now: ContinuousClock.Instant,
                                         interval: Duration) -> ContinuousClock.Instant {
        precondition(interval > .zero)
        let base = previous ?? now
        let candidate = base.advanced(by: interval)
        guard candidate < now else { return candidate }
        let count = Int((candidate.duration(to: now) / interval).rounded(.up))
        return base.advanced(by: interval * count)
    }
}
