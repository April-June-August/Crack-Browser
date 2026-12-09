import Foundation
import CoreGraphics

/// The scrubber's state/value transitions. The engine transport receives
/// whole seconds, matching Arc's seek boundary.
struct PictureInPictureScrubState {
    struct Drag {
        var startTime: Double
        var referenceLocation: CGPoint
        var relativeTranslation: CGPoint
        var totalTranslation: CGSize
        var wasPlaying: Bool
    }
    struct Update {
        var began: Bool
        var time: Double
        var multiplier: Int
    }
    private(set) var drag: Drag?
    private(set) var multiplier: Int?

    static func precision(totalTranslationY: CGFloat) -> Int {
        guard totalTranslationY.isFinite else { return 1 }
        let exponent = (Double(totalTranslationY) / -60).rounded(.toNearestOrAwayFromZero)
        if exponent <= 0 { return 1 }
        if exponent >= 4 { return 16 }
        return max(1, min(16, Int(exp2(exponent))))
    }

    static func locationTime(x: CGFloat, width: CGFloat, duration: Double) -> Double? {
        guard width > 4, duration > 0, width.isFinite, duration.isFinite, x.isFinite else { return nil }
        return Double(max(0, x - 4) / (width - 4)) * duration
    }

    static func fillWidth(width: CGFloat, duration: Double, time: Double) -> CGFloat? {
        guard width > 0, duration > 0, width.isFinite, duration.isFinite, time.isFinite else { return nil }
        return 4 + (width - 4) * CGFloat(min(time / duration, 1))
    }

    static func transportTime(_ time: Double) -> Double? {
        guard time.isFinite, time >= 0, time < Double(Int64.max) else { return nil }
        return Double(Int64(time))
    }

    mutating func update(location: CGPoint, translation: CGSize, width: CGFloat,
                         duration: Double, isPlaying: Bool) -> Update? {
        guard width > 4, duration > 0, width.isFinite, duration.isFinite,
              location.x.isFinite, location.y.isFinite,
              translation.width.isFinite, translation.height.isFinite else { return nil }
        let nextMultiplier = Self.precision(totalTranslationY: translation.height)
        let began = drag == nil
        if drag == nil {
            guard let time = Self.locationTime(x: location.x, width: width, duration: duration) else { return nil }
            drag = Drag(startTime: time, referenceLocation: location, relativeTranslation: .zero,
                        totalTranslation: translation, wasPlaying: isPlaying)
        } else if var current = drag {
            if multiplier != nextMultiplier, let time = currentTime(width: width, duration: duration) {
                current.startTime = time
                current.referenceLocation = location
                current.relativeTranslation = .zero
            } else {
                current.relativeTranslation = CGPoint(x: location.x - current.referenceLocation.x,
                                                      y: location.y - current.referenceLocation.y)
            }
            current.totalTranslation = translation
            drag = current
        }
        multiplier = nextMultiplier
        guard let time = currentTime(width: width, duration: duration) else { return nil }
        return Update(began: began, time: time, multiplier: nextMultiplier)
    }

    func currentTime(width: CGFloat, duration: Double) -> Double? {
        guard let drag, width > 0, duration > 0 else { return nil }
        let precision = Self.precision(totalTranslationY: drag.totalTranslation.height)
        let time = drag.startTime + Double(drag.relativeTranslation.x / width) * duration / Double(precision)
        return max(0, min(duration, time))
    }

    @discardableResult mutating func finish() -> Bool {
        let resume = drag?.wasPlaying == true
        drag = nil
        multiplier = nil
        return resume
    }
}
