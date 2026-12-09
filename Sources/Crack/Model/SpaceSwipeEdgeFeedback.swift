import CoreGraphics
import Foundation

/// Arc's trailing edge feedback state while swiping Spaces. Positions here are
/// the swipe controller's presented coordinates, in points.
struct SpaceSwipeEdgeFeedback: Equatable, Sendable {
    private(set) var isEligible = false
    private(set) var isTracking = false
    private(set) var presentationAmount: Double = 0
    private(set) var progress: Double = 0
    private(set) var activationTime: TimeInterval?

    var isActivated: Bool { activationTime != nil }

    mutating func begin(canCreateNewSpace: Bool, lastPageIsVisible: Bool) {
        isEligible = canCreateNewSpace && lastPageIsVisible
        isTracking = true
        presentationAmount = 0
        progress = 0
        activationTime = nil
    }

    /// Returns true whenever the activation threshold is crossed in either
    /// direction, matching Arc's alignment haptic at that boundary.
    @discardableResult
    mutating func update(presentationPosition: Double, lastPageOrigin: Double,
                         time: TimeInterval) -> Bool {
        guard isEligible else { return false }
        let excess = presentationPosition - lastPageOrigin
        presentationAmount = Self.clamp(excess / 15)
        progress = Self.clamp(excess / 22.5)
        let wasActivated = isActivated
        if progress >= 1 {
            if activationTime == nil { activationTime = time }
        } else {
            activationTime = nil
        }
        return wasActivated != isActivated
    }

    /// Arc requires a continuous hold strictly longer than 0.1 seconds after
    /// reaching full progress. Cancellation is a Crack/AppKit transport boundary:
    /// an explicitly cancelled input never requests a new Space.
    mutating func end(at time: TimeInterval, cancelled: Bool = false) -> Bool {
        let create = isTracking && isEligible && !cancelled
            && activationTime.map { time - $0 > 0.1 } == true
        isTracking = false
        return create
    }

    mutating func reset() { self = Self() }

    private static func clamp(_ value: Double) -> Double {
        min(1, max(0, value))
    }
}

/// Direct EdgeFeedbackView layout formulas; no page-width normalization.
enum SpaceSwipeEdgeFeedbackGeometry {
    /// The feedback is an 85 pt strip on the sidebar's trailing edge, not a
    /// web-content overlay.
    static let hostWidth: Double = 85

    /// The host strip in the sidebar's own coordinate space.
    static func hostFrame(sidebarWidth: Double, sidebarHeight: Double) -> CGRect {
        CGRect(x: sidebarWidth - hostWidth, y: 0, width: hostWidth, height: max(0, sidebarHeight))
    }

    /// An activated progress layer is `bounds.width - progressLineWidth` wide;
    /// otherwise the configured 2.5.
    static func progressLineWidth(activated: Bool, iconSide: Double = 30, lineWidth: Double = 2.5) -> Double {
        activated ? iconSide - lineWidth : lineWidth
    }

    static func iconX(width: Double, amount: Double) -> Double {
        width + 5 - 47 * min(1, max(0, amount))
    }

    static func gradientX(width: Double, amount: Double) -> Double {
        (width - 10) * (1 - min(1, max(0, amount)))
    }

    static func iconOpacity(amount: Double) -> Double {
        min(1, max(0, amount / 0.2))
    }

    static func gradientOpacity(amount: Double) -> Double {
        min(1, max(0, amount * 2))
    }
}
