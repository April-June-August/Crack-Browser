import Foundation
import CoreGraphics

struct PictureInPictureScalarMotion {
    private(set) var engagement = UnderdampedScalarSpring(response: 0.9, damping: 0.9, epsilon: 0.005)
    private(set) var angle = UnderdampedScalarSpring(response: 0.5, damping: 0.95, epsilon: 0.001)
    private(set) var scrollAxis = CGPoint.zero
    private(set) var lastScrollTimestamp: Double?
    private(set) var isEngaged = false
    var isResolved: Bool { engagement.isResolved && angle.isResolved }

    mutating func setEngaged(_ value: Bool, reduceMotion: Bool) {
        guard isEngaged != value else { return }
        isEngaged = value
        guard !reduceMotion else { return }
        engagement.retarget(value ? 1 : 0)
    }

    mutating func receiveScrollDelta(_ delta: CGPoint, maximumRefreshInterval: Double,
                                    timestamp: Double, reduceMotion: Bool) {
        guard !reduceMotion, delta.x.isFinite, delta.y.isFinite, timestamp.isFinite,
              maximumRefreshInterval.isFinite, maximumRefreshInterval > 0 else { return }
        lastScrollTimestamp = timestamp
        let magnitude = sqrt(Double(delta.x * delta.x + delta.y * delta.y))
        guard magnitude.isFinite else { return }
        if magnitude > 2 {
            // Native rotates the normalized delta by pi/2 (including its
            // original cosine residue), rather than estimating pointer speed.
            let cosine = 6.123233995736766e-17
            let x = Double(delta.x) * cosine - Double(delta.y)
            let y = Double(delta.x) + Double(delta.y) * cosine
            let length = sqrt(x * x + y * y)
            scrollAxis = length > 0 ? CGPoint(x: x / length, y: y / length) : CGPoint(x: x, y: y)
        }
        angle.retarget(magnitude * 0.005 * ((1.0 / 120) / maximumRefreshInterval))
    }

    mutating func noteScrollTimestamp(_ timestamp: Double) {
        if timestamp.isFinite { lastScrollTimestamp = timestamp }
    }
    mutating func resetAngle(ifTimestampMatches timestamp: Double) {
        if lastScrollTimestamp == timestamp { angle.retarget(0) }
    }
    mutating func endScroll(reduceMotion: Bool) {
        setEngaged(false, reduceMotion: reduceMotion)
        if !reduceMotion { angle.retarget(0) }
    }
    mutating func advance(_ delta: Double) { engagement.advance(delta); angle.advance(delta) }
}
