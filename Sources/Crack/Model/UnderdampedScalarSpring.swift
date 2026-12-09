import Foundation

/// A one-lane underdamped spring advanced by elapsed display-frame seconds.
/// Changing the target or velocity starts a new segment from the stored value.
struct UnderdampedScalarSpring {
    private(set) var value: Double = 0
    private(set) var velocity: Double = 0
    private(set) var target: Double = 0
    let response: Double
    let damping: Double
    let epsilon: Double
    private var initial: Double = 0
    private var initialVelocity: Double = 0
    private var elapsed: Double = 0

    init(response: Double, damping: Double, epsilon: Double) {
        self.response = response
        self.damping = damping
        self.epsilon = epsilon
    }

    var isResolved: Bool { abs(value - target) <= epsilon && abs(velocity) <= epsilon }

    mutating func retarget(_ target: Double) {
        guard target.isFinite, self.target != target else { return }
        initial = value
        initialVelocity = velocity
        elapsed = 0
        self.target = target
    }

    mutating func setVelocity(_ velocity: Double) {
        initial = value
        initialVelocity = velocity
        elapsed = 0
        self.velocity = velocity
    }

    mutating func advance(_ delta: Double) {
        guard delta.isFinite, delta >= 0 else { return }
        elapsed += delta
        let omega = 2 * Double.pi / response
        let decay = damping * omega
        let frequency = omega * sqrt(1 - damping * damping)
        let displacement = initial - target
        let coefficient = (initialVelocity + displacement * decay) / frequency
        let sine = sin(frequency * elapsed), cosine = cos(frequency * elapsed)
        let envelope = exp(-decay * elapsed)
        value = target + (displacement * cosine + coefficient * sine) * envelope
        velocity = ((coefficient * frequency * cosine - displacement * frequency * sine)
            - (displacement * cosine + coefficient * sine) * decay) * envelope
        if isResolved { value = target; velocity = 0 }
    }
}
