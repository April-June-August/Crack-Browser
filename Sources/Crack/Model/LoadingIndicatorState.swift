import Foundation

/// Arc's scrim loader: a Bool-driven animation, not network progress. Crack's
/// scheduling policy deliberately differs.
final class LoadingIndicatorState {
    enum Phase: Int { case hidden, grabber, opacityPulse, progressCarousel }
    struct Sample {
        let phase: Phase
        let pulse: Double
        let strokeStart: Double
        let strokeEnd: Double
        let needsFrames: Bool
        var width: Double { [48, 64, 48, 128][phase.rawValue] }
        var height: Double { phase == .grabber ? 2 : 4 }
        var scale: Double { 0.88 + 0.12 * pulse }
        func fillOpacity(brightness: Double, hovered: Bool = false) -> Double {
            switch phase {
            case .grabber: return hovered ? 0.8 : 0.5
            case .progressCarousel: return (brightness < 0.3 ? 0.276 : 0.46) * pulse
            default: return 0.92 * pulse
            }
        }
    }

    private(set) var phase: Phase
    private(set) var isLoading = false
    let restingPhase: Phase
    private var started: TimeInterval?
    private var deadline: TimeInterval?
    private var lastTime: TimeInterval?
    private var spring = Spring(value: 0)

    init(restingPhase: Phase = .hidden) {
        precondition(restingPhase == .hidden || restingPhase == .grabber)
        self.restingPhase = restingPhase
        phase = restingPhase
        spring = Spring(value: restingPhase == .grabber ? 1 : 0)
    }

    func setLoading(_ loading: Bool, at now: TimeInterval) {
        advance(to: now)
        // A progress/title update must not restart either the pulse or timeout.
        guard loading != isLoading else { return }
        isLoading = loading
        if loading {
            started = now
            phase = .opacityPulse
            deadline = now + 30
            spring.retarget(0.5, response: 3.2, damping: 0, at: now)
        } else { finish(at: now) }
        lastTime = now
    }

    private func finish(at time: TimeInterval) {
        phase = restingPhase
        deadline = nil
        spring.retarget(restingPhase == .hidden ? 0 : 1, response: 0.8, damping: 0.92, at: time)
    }

    private func advance(to now: TimeInterval) {
        guard let previous = lastTime, now >= previous else { lastTime = now; return }
        let end = min(now, deadline ?? now)
        if phase == .opacityPulse, let started {
            // Catch up an unmounted tab without keeping a background timer.
            // Arc samples this guard on a display link. Crack uses a bounded 60 Hz
            // sampling grid, so the transition can differ by one display frame.
            var time = max(previous, started + 3.2)
            while time < end {
                time = min(end, time + 1 / 60)
                if time - started > 3.2, spring.sample(at: time).value <= 0.05 {
                    phase = .progressCarousel
                    spring.retarget(1, response: 0.8, damping: 0.92, at: time)
                    break
                }
            }
        }
        if let deadline, now >= deadline { finish(at: deadline) }
        lastTime = now
    }

    func sample(at now: TimeInterval) -> Sample {
        advance(to: now)
        let value = spring.sample(at: now)
        let elapsed = max(0, now - (started ?? now))
        let t = max(0, elapsed - 3.2).truncatingRemainder(dividingBy: 1.125)
        let start = t >= 0.375 && t <= 0.75 ? (t - 0.375) / 0.375 : 0
        let end = t < 0.375 ? t / 0.375 : (t <= 0.75 ? 1 : 0)
        let active = phase == .opacityPulse || phase == .progressCarousel
        return Sample(phase: phase, pulse: value.value, strokeStart: start, strokeEnd: end,
                      needsFrames: active || !spring.isSettled(at: now))
    }

    /// Analytic mass-one spring. Retargeting preserves position and velocity.
    /// response is the natural period, not an animation duration.
    private struct Spring {
        var origin: TimeInterval = 0
        var value: Double
        var velocity: Double = 0
        var target: Double
        var response: Double = 0.8
        var damping: Double = 0.92
        init(value: Double) { self.value = value; target = value }
        func sample(at time: TimeInterval) -> (value: Double, velocity: Double) {
            let t = max(0, time - origin)
            let w = 2 * Double.pi / response, a = damping * w
            let d = w * sqrt(1 - damping * damping)
            let x = value - target, b = (velocity + a * x) / d
            let c = cos(d * t), s = sin(d * t), e = exp(-a * t)
            return (target + e * (x * c + b * s), e * ((b * d - a * x) * c - (x * d + a * b) * s))
        }
        func isSettled(at time: TimeInterval) -> Bool {
            // Stop only after the decaying envelope settles, not at a zero crossing.
            guard damping > 0 else { return value == target && velocity == 0 }
            let w = 2 * Double.pi / response, a = damping * w, d = w * sqrt(1 - damping * damping)
            let amplitude = abs(value - target) + abs((velocity + a * (value - target)) / d)
            return amplitude * (1 + w) * exp(-a * max(0, time - origin)) < 0.0001
        }
        mutating func retarget(_ target: Double, response: Double, damping: Double, at time: TimeInterval) {
            let current = sample(at: time)
            value = current.value; velocity = current.velocity; origin = time
            self.target = target; self.response = response; self.damping = damping
        }
    }
}
