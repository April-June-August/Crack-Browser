import Foundation
import CoreGraphics

/// How a session is presented. Raw Chromium source pixels are deliberately not
/// accepted here: the Retina/source-root conversion is not yet runtime checked.
struct PictureInPicturePresentationInput {
    /// Already validated AppKit screen points (for example the native mini-card
    /// convertToScreen result). Never pass the unconverted CEF pixel rectangle.
    var sourceRectInScreen: CGRect? = nil
    /// nil animates unless a presentation is being replaced.
    var animated: Bool? = nil
}

struct PictureInPicturePresentationScreen: Equatable {
    var frame: CGRect
    var visibleFrame: CGRect
}

/// Native Host.window.screen admission, answered for the newly created panel
/// right after it is ordered in.
enum PictureInPicturePresentationAdmission {
    static func needsSourceLayout(plan: PictureInPicturePresentationPlan,
                                  sourceRectInScreen: CGRect?) -> Bool {
        guard plan.response > 0, let sourceRectInScreen,
              PictureInPicturePresentationPlan.finite(sourceRectInScreen),
              !sourceRectInScreen.isEmpty else { return false }
        return plan.initialFrame != plan.targetFrame
    }

    static func startsSpring(plan: PictureInPicturePresentationPlan,
                             presenterHasScreen: Bool, sourceRectInScreen: CGRect? = nil) -> Bool {
        guard presenterHasScreen, plan.response > 0 else { return false }
        if let sourceRectInScreen, PictureInPicturePresentationPlan.finite(sourceRectInScreen),
           !sourceRectInScreen.isEmpty {
            return plan.initialFrame != plan.targetFrame
        }
        return PictureInPictureWindowGeometry.roundedFrame(plan.initialFrame) != plan.targetFrame
    }
}

/// The PiP window's ordinary entry (last request flag == 0).
struct PictureInPicturePresentationPlan: Equatable {
    var initialFrame: CGRect
    var targetFrame: CGRect
    var response: Double
    var dampingRatio: Double = 0.9

    static func make(position: PictureInPictureWindowPosition?, aspect: CGFloat,
                     screens: [PictureInPicturePresentationScreen], currentScreenIndex: Int,
                     animated: Bool, sourceRectInScreen: CGRect? = nil) -> Self? {
        guard aspect.isFinite, aspect > 0, screens.indices.contains(currentScreenIndex) else { return nil }
        func index(_ requested: Int?) -> Int {
            requested.flatMap { screens.indices.contains($0) ? $0 : nil } ?? currentScreenIndex
        }
        func fitted(_ requested: CGSize?, on screen: Int) -> CGSize {
            let proposed = requested.flatMap { PictureInPictureWindowGeometry.aspect($0) == nil ? nil : $0 }
                ?? PictureInPictureWindowGeometry.defaultSize(aspect: aspect)
            return PictureInPictureWindowGeometry.fittedSize(proposed, aspect: aspect,
                screenFrame: screens[screen].frame, visibleFrame: screens[screen].visibleFrame)
        }
        let position = position ?? .screen(.bottomRight, nil, nil)
        let initial: CGRect
        let target: CGRect
        let response: Double
        switch position {
        case let .screen(corner, requestedSize, requestedScreen):
            let selected = index(requestedScreen)
            let size = fitted(requestedSize, on: selected)
            target = PictureInPictureWindowGeometry.roundedFrame(
                PictureInPictureWindowGeometry.frame(corner: corner, size: size,
                    visibleFrame: screens[selected].visibleFrame))
            initial = offscreen(corner: corner, size: size, selected: selected, screens: screens)
            response = 0.85
        case let .offscreen(corner, requestedSize, requestedScreen):
            let selected = index(requestedScreen)
            target = offscreen(corner: corner, size: fitted(requestedSize, on: selected),
                selected: selected, screens: screens)
            // Native constructs this fixed nil-size/nil-screen initial value,
            // rather than reversing the requested offscreen position.
            initial = offscreen(corner: .bottomRight, size: fitted(nil, on: currentScreenIndex),
                selected: currentScreenIndex, screens: screens)
            response = 0.85
        case let .absolute(previous):
            guard finite(previous), !previous.isEmpty else { return nil }
            let size = fitted(previous.size, on: currentScreenIndex)
            let canonical = CGRect(x: previous.midX - size.width / 2,
                y: previous.midY - size.height / 2, width: size.width, height: size.height)
            let bounds = screens.map { $0.visibleFrame.insetBy(dx: 10, dy: 10) }
                .reduce(CGRect.null) { $0.union($1) }
            target = correctedAbsolute(canonical, bounds: bounds)
            let initialSize = CGSize(width: size.width * 0.85, height: size.height * 0.85)
            let initialValue = CGRect(x: previous.midX - initialSize.width / 2,
                y: previous.midY - initialSize.height / 2,
                width: initialSize.width, height: initialSize.height)
            // enforceSize:false still applies origin correction and edge
            // rounding, over the union of all inset visible screens.
            initial = correctedAbsolute(initialValue, bounds: bounds)
            response = 0.65
        }
        let source = sourceRectInScreen.flatMap { finite($0) && !$0.isEmpty ? $0 : nil }
        let start = source ?? initial
        guard finite(start), finite(target), !start.isEmpty, !target.isEmpty else { return nil }
        return Self(initialFrame: animated ? start : target, targetFrame: target,
            response: animated ? response : 0)
    }

    static func offscreen(corner: PictureInPictureWindowPosition.Corner, size: CGSize,
                          selected: Int, screens: [PictureInPicturePresentationScreen]) -> CGRect {
        let screen = screens[selected]
        let onScreen = PictureInPictureWindowGeometry.roundedFrame(
            PictureInPictureWindowGeometry.frame(corner: corner, size: size, visibleFrame: screen.visibleFrame))
        let left = corner == .topLeft || corner == .bottomLeft
        let horizontal = onScreen.offsetBy(dx: (left ? -1 : 1) * (onScreen.width + 10), dy: 0)
        guard screens.contains(where: { $0.frame.minX < horizontal.midX && horizontal.midX < $0.frame.maxX }) else {
            return horizontal
        }
        let top = corner == .topLeft || corner == .topRight
        return CGRect(x: onScreen.minX,
            y: top ? screen.frame.maxY : screen.frame.minY - onScreen.height,
            width: onScreen.width, height: onScreen.height)
    }

    static func finite(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.width.isFinite && rect.height.isFinite
    }

    private static func correctedAbsolute(_ rect: CGRect, bounds: CGRect) -> CGRect {
        let dx = max(0, bounds.minX - rect.minX) - max(0, rect.maxX - bounds.maxX)
        let dy = max(0, bounds.minY - rect.minY) - max(0, rect.maxY - bounds.maxY)
        return PictureInPictureWindowGeometry.roundedFrame(rect.offsetBy(dx: dx, dy: dy))
    }
}

/// The CGRect is animated as SIMD4<Double>. The ordinary entry has zero
/// initial velocity; pan release seeds actual recognizer-derived velocity.
/// All four lanes use the same analytic underdamped solution, ratio .9 (not a
/// duration).
struct PictureInPictureRectSpring {
    let initial: SIMD4<Double>
    let initialVelocity: SIMD4<Double>
    let target: SIMD4<Double>
    let response: Double
    let dampingRatio: Double
    private(set) var elapsed = 0.0
    private(set) var value: SIMD4<Double>
    private(set) var velocity = SIMD4<Double>.zero

    init(plan: PictureInPicturePresentationPlan, initialVelocity: SIMD4<Double> = .zero) {
        initial = Self.vector(plan.initialFrame)
        self.initialVelocity = initialVelocity
        target = Self.vector(plan.targetFrame)
        response = plan.response
        dampingRatio = plan.dampingRatio
        value = initial
        velocity = initialVelocity
    }

    var frame: CGRect { CGRect(x: value.x, y: value.y, width: value.z, height: value.w) }
    var isResolved: Bool {
        // Concrete CGRect spring's resolvingEpsilon is .2. Each lane's value
        // AND velocity must resolve; resolvesUponReachingToValue defaults false.
        (0..<4).allSatisfy { abs(value[$0] - target[$0]) <= 0.2 && abs(velocity[$0]) <= 0.2 }
    }

    mutating func advance(by delta: Double) {
        guard delta.isFinite, delta >= 0 else { return }
        guard response > 0 else { value = target; velocity = .zero; return }
        elapsed += delta
        let omega = 2 * Double.pi / response
        let decayRate = dampingRatio * omega
        let dampedOmega = omega * sqrt(1 - dampingRatio * dampingRatio)
        let sine = sin(dampedOmega * elapsed)
        let cosine = cos(dampedOmega * elapsed)
        let decay = exp(-decayRate * elapsed)
        let displacement = initial - target
        let coefficient = (initialVelocity + displacement * decayRate) / dampedOmega
        let offset = (displacement * cosine + coefficient * sine) * decay
        value = target + offset
        velocity = ((coefficient * dampedOmega * cosine - displacement * dampedOmega * sine)
            - (displacement * cosine + coefficient * sine) * decayRate) * decay
    }

    private static func vector(_ rect: CGRect) -> SIMD4<Double> {
        SIMD4(Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height))
    }
}
