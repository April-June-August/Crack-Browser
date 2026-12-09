import AppKit
import Observation
import QuartzCore

/// Arc's developer toolbar spring: a published vertical offset driven frame
/// by frame by a spring animation.
@MainActor @Observable
final class DeveloperToolbarSpringManager {
    private(set) var offset: CGFloat = 0
    @ObservationIgnored private let spring = DeveloperToolbarSpringAnimation()

    init() {
        // init: configure(response: 0.2, dampingRatio: 0.6).
        spring.configure(response: 0.2, dampingRatio: 0.6)
    }

    /// A refresh request lifts the URL text 5 pt, then springs it back.
    func bounce() {
        spring.completion = nil
        spring.configure(response: 0.3, dampingRatio: 0.4)
        spring.onValueChanged = { [weak self] value in self?.offset = value }
        spring.updateValue(to: 0)
        spring.toValue = -5
        spring.start()
        // Native schedules an uncancelled main-queue block 0.1 s later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
            spring.stop(resolveImmediately: false, postValueChanged: false)
            spring.velocity = 0
            spring.toValue = 0
            spring.completion = { [weak self] in self?.offset = 0 }
            spring.start()
        }
    }
}

/// The subset of Motion's `SpringAnimation<CGFloat>` used by the ContentPanel.
/// Motion configures stiffness `(2π / max(1e-4, response))²` and damping
/// `4π · dampingRatio / response` for unit mass, resolves when value and
/// velocity are both within `resolvingEpsilon` 0.01, and is ticked by the
/// display link. Each tick advances the exact damped-spring solution.
@MainActor
final class DeveloperToolbarSpringAnimation: NSObject {
    var value: CGFloat = 0
    var toValue: CGFloat = 0
    var velocity: CGFloat = 0
    let resolvingEpsilon: CGFloat = 0.01
    var onValueChanged: ((CGFloat) -> Void)?
    var completion: (() -> Void)?
    private var stiffness: Double = 0
    private var damping: Double = 0
    private var link: CADisplayLink?
    /// Arc's Motion.CoreVideoDriver coalesces display-link callbacks while the
    /// main queue is busy: the pending AnimationFrame keeps its first
    /// `timestamp` and only advances `targetTimestamp`, and tick(frame:) uses
    /// `targetTimestamp − timestamp`. A late main-thread tick therefore covers
    /// the whole stall. CADisplayLink drops those callbacks instead, so the
    /// frame start is carried over from the previous tick's target.
    private var frameStart: CFTimeInterval?

    private(set) var enabled = false {
        didSet {
            guard enabled != oldValue else { return }
            if enabled { startDisplayLink() } else { stopDisplayLink() }
        }
    }

    func configure(response: Double, dampingRatio: Double) {
        let response = max(0.0001, response)
        stiffness = pow(2 * .pi / response, 2)
        damping = 4 * .pi * dampingRatio / response
    }

    func updateValue(to newValue: CGFloat, postValueChanged: Bool = false) {
        value = newValue
        if postValueChanged { onValueChanged?(value) }
    }

    func hasResolved() -> Bool {
        abs(value - toValue) <= resolvingEpsilon && abs(velocity) <= resolvingEpsilon
    }

    /// Arc's call sites start the animation only while it is unresolved.
    func start() {
        guard !hasResolved() else { return }
        enabled = true
    }

    func stop(resolveImmediately: Bool, postValueChanged: Bool) {
        enabled = false
        if resolveImmediately {
            value = toValue
            if postValueChanged { onValueChanged?(value) }
        }
        completion?()
    }

    private func startDisplayLink() {
        guard link == nil else { return }
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let link = screen?.displayLink(target: self, selector: #selector(tick(_:))) else { return }
        link.add(to: .main, forMode: .common)
        self.link = link
        frameStart = nil
    }

    private func stopDisplayLink() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let dt = link.targetTimestamp - (frameStart ?? link.timestamp)
        frameStart = link.targetTimestamp
        guard enabled, dt > 0 else { return }
        let (x, v) = Self.solve(dt: dt, x0: Double(value - toValue), v0: Double(velocity),
                                stiffness: stiffness, damping: damping)
        value = toValue + CGFloat(x)
        velocity = CGFloat(v)
        if hasResolved() {
            stop(resolveImmediately: true, postValueChanged: true)
        } else {
            onValueChanged?(value)
        }
    }

    /// Closed-form unit-mass damped spring, displacement measured from target.
    static func solve(dt: Double, x0: Double, v0: Double, stiffness: Double, damping: Double) -> (Double, Double) {
        let w0 = sqrt(stiffness)
        let zeta = damping / (2 * w0)
        if zeta < 1 {
            let wd = w0 * sqrt(1 - zeta * zeta)
            let envelope = exp(-zeta * w0 * dt)
            let b = (v0 + zeta * w0 * x0) / wd
            let c = cos(wd * dt), s = sin(wd * dt)
            let x = envelope * (x0 * c + b * s)
            let v = envelope * ((b * wd - zeta * w0 * x0) * c - (x0 * wd + zeta * w0 * b) * s)
            return (x, v)
        }
        if zeta == 1 {
            let envelope = exp(-w0 * dt)
            let b = v0 + w0 * x0
            return (envelope * (x0 + b * dt), envelope * (b - w0 * (x0 + b * dt)))
        }
        let root = w0 * sqrt(zeta * zeta - 1)
        let r1 = -zeta * w0 + root, r2 = -zeta * w0 - root
        let c2 = (v0 - r1 * x0) / (r2 - r1), c1 = x0 - c2
        let e1 = exp(r1 * dt), e2 = exp(r2 * dt)
        return (c1 * e1 + c2 * e2, c1 * r1 * e1 + c2 * r2 * e2)
    }
}
