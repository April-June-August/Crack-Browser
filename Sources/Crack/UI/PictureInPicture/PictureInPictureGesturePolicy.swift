import Foundation
import CoreGraphics

/// Current ordinary Arc PiP's enabled precision-scroll, Command-scroll and
/// magnification paths (MovableWindow options 0xEF). All frames and anchors use
/// unflipped AppKit points. Event phases/deltas are supplied by the native event
/// adapter; this type neither installs monitors nor estimates mouse velocity.
enum PictureInPictureGesturePolicy {
    typealias Gesture = PictureInPicturePanPolicy.Gesture
    typealias ReleasePlan = PictureInPicturePanPolicy.ReleasePlan
    typealias Corner = PictureInPictureWindowPosition.Corner

    enum ScrollPhase: Equatable {
        case began, changed, ended, cancelled, other

        /// Native tests exact phase values, rather than contains(.changed).
        init(rawValue: UInt) {
            switch rawValue {
            case 1: self = .began
            case 4: self = .changed
            case 8: self = .ended
            case 16: self = .cancelled
            default: self = .other
            }
        }
    }

    struct ScrollInput: Equatable {
        let phase: ScrollPhase
        let momentumPhase: UInt
        let hasPreciseDeltas: Bool
        let commandDown: Bool
        let insideContent: Bool
        let matchesContentWindow: Bool
    }

    enum ScrollDispatch: Equatable {
        case passThrough
        case commandResize
        /// Call the native begin activation hook when begins is true. Clear the
        /// adapter's active flag only after delivering an ended/cancelled event.
        case dragScroll(begins: Bool, clearsActiveAfterDelivery: Bool)
    }

    /// Mirrors ContentView's local monitor; the adapter still returns the
    /// original scroll NSEvent. Momentum and mismatched-window events do not
    /// mutate the existing drag-scroll session. Command is evaluated first.
    static func dispatch(_ input: ScrollInput, hasActiveDragScroll: Bool,
                         contentAllowsDragScroll: Bool = true) -> ScrollDispatch {
        guard input.matchesContentWindow, input.momentumPhase == 0 else { return .passThrough }
        if input.commandDown { return input.insideContent ? .commandResize : .passThrough }
        let begins = input.phase == .began && input.hasPreciseDeltas
            && input.insideContent && contentAllowsDragScroll
        guard begins || hasActiveDragScroll else { return .passThrough }
        return .dragScroll(begins: begins,
            clearsActiveAfterDelivery: input.phase == .ended || input.phase == .cancelled)
    }

    static func convertedScrollDelta(raw: CGPoint, directionInverted: Bool) -> CGPoint? {
        guard finite(raw) else { return nil }
        return directionInverted ? CGPoint(x: raw.x, y: -raw.y) : CGPoint(x: -raw.x, y: raw.y)
    }

    struct ScrollState: Equatable {
        let gesture: Gesture
        let mouseAtBegin: CGPoint
        /// NSDate.timeIntervalSinceReferenceDate, in seconds. This is not the
        /// CACurrentMediaTime clock used by Command-scroll throttling.
        let beginTime: Double
        private(set) var amount: CGPoint = .zero
        private(set) var previousEventDelta: CGPoint = .zero
        private(set) var lastEventTime: Double

        init?(frameAtBegin: CGRect, anchorInContent: CGPoint,
              mouseAtBegin: CGPoint, beginTime: Double) {
            guard let gesture = Gesture(frameAtBegin: frameAtBegin, grabAnchorInContent: anchorInContent),
                  finite(mouseAtBegin), beginTime.isFinite else { return nil }
            self.gesture = gesture
            self.mouseAtBegin = mouseAtBegin
            self.beginTime = beginTime
            self.lastEventTime = beginTime
        }

        /// Supply each delivered event once, including Began. A new native
        /// Began must first replace this state with fresh frame/anchor snapshots.
        /// The current ended delta is stored only after its predecessor has
        /// been returned for release. Cancelled never becomes Ended.
        mutating func receive(phase: ScrollPhase, convertedDelta: CGPoint,
                              referenceTime: Double) -> ScrollEffect? {
            guard finite(convertedDelta), referenceTime.isFinite else { return nil }
            let accumulated = CGPoint(x: amount.x + convertedDelta.x, y: amount.y + convertedDelta.y)
            guard finite(accumulated) else { return nil }
            let previous = previousEventDelta
            amount = accumulated
            lastEventTime = referenceTime
            previousEventDelta = convertedDelta
            switch phase {
            case .began:
                // The native callback adds the delta, then begin zeros amount.
                amount = .zero
                return .began
            case .changed:
                return .tracking(proposedFrame: gesture.frameAtBegin.offsetBy(dx: amount.x, dy: amount.y),
                    virtualMouse: CGPoint(x: mouseAtBegin.x + amount.x, y: mouseAtBegin.y + amount.y))
            case .ended: return .release(previousEventDelta: previous)
            case .cancelled: return .cancelWithoutRelease
            case .other: return .noMovement
            }
        }
    }

    enum ScrollEffect: Equatable {
        case began
        case tracking(proposedFrame: CGRect, virtualMouse: CGPoint)
        case release(previousEventDelta: CGPoint)
        case cancelWithoutRelease
        case noMovement
    }

    /// Ordinary nil-stash-side scroll tracking corrects against the union of
    /// all screens' visible frames inset by 10, without rounding tracking frames.
    static func scrollTrackingFrame(_ proposed: CGRect,
                                    screens: [PictureInPicturePresentationScreen]) -> CGRect? {
        guard valid(proposed), valid(screens) else { return nil }
        let bounds = screens.reduce(CGRect.null) {
            $0.union($1.visibleFrame.insetBy(dx: 10, dy: 10))
        }
        let frame = PictureInPicturePanPolicy.correctedOrigin(proposed, bounds: bounds)
        return valid(frame) ? frame : nil
    }

    /// previousEventDelta is converted native scroll points per event, not an
    /// NSPan points/second velocity. Native fast is strict magnitude > 6, with
    /// no pan350 threshold, sign negation, or added Reduce Motion gate here.
    static func scrollRelease(gesture: Gesture, currentFrame: CGRect,
                              previousEventDelta delta: CGPoint, aspect: CGFloat,
                              screens: [PictureInPicturePresentationScreen],
                              currentScreenIndex: Int) -> ReleasePlan? {
        guard finite(delta) else { return nil }
        let fast = (delta.x * delta.x + delta.y * delta.y).squareRoot() > 6
        let velocity = fast ? SIMD4(Double(delta.x * 90), Double(delta.y * 90), 0, 0) : .zero
        return PictureInPicturePanPolicy.resolvedRelease(gesture: gesture, currentFrame: currentFrame,
            numericProjectionVelocity: delta, usesFastProjection: fast, initialVelocity: velocity,
            aspect: aspect, screens: screens, currentScreenIndex: currentScreenIndex)
    }

    /// The Ended branch stores this result in isWarpingCursor. Clock arguments
    /// are NSDate reference seconds. Equality includes both mouse coordinates.
    static func shouldWarpAfterScroll(mouseNow: CGPoint, mouseAtBegin: CGPoint,
                                      fast: Bool, referenceTime: Double, beginTime: Double,
                                      isWarpingCursor: Bool) -> Bool {
        guard finite(mouseNow), finite(mouseAtBegin), referenceTime.isFinite, beginTime.isFinite,
              mouseNow == mouseAtBegin else { return false }
        return !fast || referenceTime - beginTime >= 0.15 || isWarpingCursor
    }

    static func scrollWarpTarget(targetFrame: CGRect, gesture: Gesture) -> CGPoint? {
        guard valid(targetFrame) else { return nil }
        let point = CGPoint(x: targetFrame.minX + gesture.grabAnchorInContent.x,
                            y: targetFrame.minY + gesture.grabAnchorInContent.y)
        return finite(point) ? point : nil
    }

    static func pinchWarpTarget(targetFrame: CGRect, gesture: Gesture) -> CGPoint? {
        guard valid(targetFrame) else { return nil }
        let fraction = gesture.fractionalAnchor
        let point = CGPoint(x: targetFrame.minX + targetFrame.width * fraction.x,
                            y: targetFrame.minY + targetFrame.height * fraction.y)
        return finite(point) ? point : nil
    }

    /// CGWarpMouseCursorPosition uses the *first* NSScreen's frame height;
    /// do not substitute the PiP's current display or the screen's maxY.
    static func coreGraphicsWarpPoint(appKitPoint: CGPoint,
                                      screens: [PictureInPicturePresentationScreen]) -> CGPoint? {
        guard finite(appKitPoint), let first = screens.first, valid(first.frame) else { return nil }
        return CGPoint(x: appKitPoint.x, y: first.frame.height - appKitPoint.y)
    }

    /// Raw native resize anchor storage. Unlike an actual begun Gesture, the
    /// constructor's initial frame/anchor are both zero while entry animation
    /// may already be running. Command-scroll must preserve that state.
    struct ResizeAnchor: Equatable {
        let frameAtBegin: CGRect
        let grabAnchorInContent: CGPoint

        init?(frameAtBegin: CGRect, grabAnchorInContent: CGPoint) {
            guard finite(frameAtBegin.origin), frameAtBegin.width.isFinite,
                  frameAtBegin.height.isFinite, frameAtBegin.width >= 0,
                  frameAtBegin.height >= 0, finite(grabAnchorInContent) else { return nil }
            self.frameAtBegin = frameAtBegin
            self.grabAnchorInContent = grabAnchorInContent
        }

        init(gesture: Gesture) {
            frameAtBegin = gesture.frameAtBegin
            grabAnchorInContent = gesture.grabAnchorInContent
        }

        static let nativeInitial = ResizeAnchor(frameAtBegin: .zero, grabAnchorInContent: .zero)!

        var fractionalAnchor: CGPoint {
            guard frameAtBegin.width * frameAtBegin.height > 0 else {
                return CGPoint(x: 0.5, y: 0.5)
            }
            return CGPoint(x: grabAnchorInContent.x / frameAtBegin.width,
                           y: grabAnchorInContent.y / frameAtBegin.height)
        }

        var absoluteAnchor: CGPoint {
            CGPoint(x: frameAtBegin.minX + grabAnchorInContent.x,
                    y: frameAtBegin.minY + grabAnchorInContent.y)
        }
    }

    struct CommandResizePlan: Equatable {
        let targetFrame: CGRect
        let factor: CGFloat
        /// The adapter updates its timestamp only after accepting this plan.
        let acceptedMediaTime: Double
        // Retarget the existing CGRect spring; retain its response/damping and
        // original anchor while it remains active. This is not a new duration.
    }

    /// Use CACurrentMediaTime seconds. The adapter captures a fresh Gesture only
    /// when its frame spring was inactive; while active it reuses that Gesture.
    /// Do not require a precise delta or Began phase on the Command route.
    static func commandResize(gesture: Gesture, currentFrame: CGRect,
                              rawVerticalDelta: CGFloat, directionInverted: Bool,
                              mediaTime: Double, lastAcceptedMediaTime: Double,
                              panIsBeganOrChanged: Bool, pinchIsBeganOrChanged: Bool,
                              aspect: CGFloat, screen: PictureInPicturePresentationScreen) -> CommandResizePlan? {
        commandResize(anchor: ResizeAnchor(gesture: gesture), currentFrame: currentFrame,
            rawVerticalDelta: rawVerticalDelta, directionInverted: directionInverted,
            mediaTime: mediaTime, lastAcceptedMediaTime: lastAcceptedMediaTime,
            panIsBeganOrChanged: panIsBeganOrChanged, pinchIsBeganOrChanged: pinchIsBeganOrChanged,
            aspect: aspect, screen: screen)
    }

    /// Use .nativeInitial when the entry spring is already active before any
    /// gesture. Native leaves its zero begin rect/anchor untouched: fractional
    /// anchor falls back to(.5,.5), absolute anchor remains(0,0), then fit runs.
    static func commandResize(anchor: ResizeAnchor, currentFrame: CGRect,
                              rawVerticalDelta: CGFloat, directionInverted: Bool,
                              mediaTime: Double, lastAcceptedMediaTime: Double,
                              panIsBeganOrChanged: Bool, pinchIsBeganOrChanged: Bool,
                              aspect: CGFloat, screen: PictureInPicturePresentationScreen) -> CommandResizePlan? {
        guard !panIsBeganOrChanged, !pinchIsBeganOrChanged,
              rawVerticalDelta.isFinite, mediaTime.isFinite, lastAcceptedMediaTime.isFinite,
              mediaTime - lastAcceptedMediaTime >= 0.05,
              valid(currentFrame), valid(aspect: aspect, screen: screen) else { return nil }
        let vertical = directionInverted ? -rawVerticalDelta : rawVerticalDelta
        let factor: CGFloat = vertical > 0 ? 1.1 : 0.9
        let fraction = anchor.fractionalAnchor
        let absolute = anchor.absoluteAnchor
        let scaled = anchoredFrame(size: CGSize(width: currentFrame.width * factor,
            height: currentFrame.height * factor), anchor: absolute, fraction: fraction)
        let size = PictureInPicturePanPolicy.boundedSize(scaled.size, aspect: aspect, screen: screen)
        let fitted = anchoredFrame(size: size, anchor: fractionalPoint(in: scaled, fraction: fraction),
                                   fraction: fraction)
        let target = PictureInPictureWindowGeometry.roundedFrame(
            PictureInPicturePanPolicy.correctedOrigin(fitted,
                bounds: screen.visibleFrame.insetBy(dx: 10, dy: 10)))
        guard valid(target) else { return nil }
        return CommandResizePlan(targetFrame: target, factor: factor, acceptedMediaTime: mediaTime)
    }

    struct PinchTrackingPlan: Equatable {
        let frame: CGRect
        let rawScale: CGFloat
        let resistedScale: CGFloat
        let minimumScale: CGFloat
        let maximumScale: CGFloat
        /// NSHapticFeedbackManager.defaultPerformer, pattern .alignment and
        /// performanceTime .default. The adapter must not call it every frame.
        let requestsAlignmentHaptic: Bool
    }

    static func pinchChanged(gesture: Gesture, currentFrame: CGRect, magnification: CGFloat,
                             aspect: CGFloat, screen: PictureInPicturePresentationScreen) -> PinchTrackingPlan? {
        guard magnification.isFinite, valid(currentFrame),
              valid(aspect: aspect, screen: screen) else { return nil }
        let begin = gesture.frameAtBegin
        let minimum = PictureInPictureWindowGeometry.minimumSize(aspect: aspect)
        let maximum = PictureInPictureWindowGeometry.maximumSize(aspect: aspect,
            screenFrame: screen.frame, visibleFrame: screen.visibleFrame)
        let minimumScale = max(minimum.width / begin.width, minimum.height / begin.height)
        let maximumScale = min(maximum.width / begin.width, maximum.height / begin.height)
        let rawScale = 1 + magnification
        var scale = rawScale
        if rawScale < minimumScale { scale = minimumScale + (rawScale - minimumScale) * 0.1 }
        if rawScale > maximumScale { scale = maximumScale + (rawScale - maximumScale) * 0.1 }
        let scaled = anchoredFrame(size: CGSize(width: begin.width * scale, height: begin.height * scale),
            anchor: absoluteAnchor(gesture), fraction: gesture.fractionalAnchor)
        let corrected = PictureInPicturePanPolicy.correctedOrigin(scaled,
            bounds: screen.visibleFrame.insetBy(dx: 10, dy: 10))
        // Native leaves 40% of overflow during tracking; finish fits fully.
        let frame = scaled.offsetBy(dx: (corrected.minX - scaled.minX) * 0.6,
                                    dy: (corrected.minY - scaled.minY) * 0.6)
        let previousScale = currentFrame.width / begin.width
        let haptic = (scale < minimumScale && previousScale >= minimumScale)
            || (scale > maximumScale && previousScale <= maximumScale)
        guard valid(frame), minimumScale.isFinite, maximumScale.isFinite else { return nil }
        return PinchTrackingPlan(frame: frame, rawScale: rawScale, resistedScale: scale,
            minimumScale: minimumScale, maximumScale: maximumScale, requestsAlignmentHaptic: haptic)
    }

    /// Both NSMagnificationGestureRecognizer Ended3 and Cancelled4 use this.
    /// Nil corner preserves the original fractional anchor; an existing corner
    /// is mapped directly, rather than choosing a new nearest corner.
    static func pinchRelease(gesture: Gesture, currentFrame: CGRect, currentCorner: Corner?,
                             aspect: CGFloat, screen: PictureInPicturePresentationScreen) -> ReleasePlan? {
        guard valid(currentFrame), valid(aspect: aspect, screen: screen) else { return nil }
        let size = PictureInPicturePanPolicy.boundedSize(currentFrame.size, aspect: aspect, screen: screen)
        let target: CGRect
        if let currentCorner {
            target = PictureInPictureWindowGeometry.roundedFrame(
                PictureInPictureWindowGeometry.frame(corner: currentCorner, size: size,
                                                     visibleFrame: screen.visibleFrame))
        } else {
            let fraction = gesture.fractionalAnchor
            let fitted = anchoredFrame(size: size, anchor: fractionalPoint(in: currentFrame, fraction: fraction),
                                       fraction: fraction)
            target = PictureInPictureWindowGeometry.roundedFrame(
                PictureInPicturePanPolicy.correctedOrigin(fitted,
                    bounds: screen.visibleFrame.insetBy(dx: 10, dy: 10)))
        }
        guard valid(target) else { return nil }
        return ReleasePlan(initialFrame: currentFrame, targetFrame: target, corner: currentCorner,
                           usesFastProjection: false, initialVelocity: .zero)
    }

    private static func absoluteAnchor(_ gesture: Gesture) -> CGPoint {
        CGPoint(x: gesture.frameAtBegin.minX + gesture.grabAnchorInContent.x,
                y: gesture.frameAtBegin.minY + gesture.grabAnchorInContent.y)
    }

    private static func fractionalPoint(in frame: CGRect, fraction: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + frame.width * fraction.x, y: frame.minY + frame.height * fraction.y)
    }

    private static func anchoredFrame(size: CGSize, anchor: CGPoint, fraction: CGPoint) -> CGRect {
        // CGRect construction mirrors the native min/max standardization even
        // when an extreme magnification produces a negative scale.
        let x1 = anchor.x - size.width * fraction.x
        let x2 = anchor.x + size.width * (1 - fraction.x)
        let y1 = anchor.y - size.height * fraction.y
        let y2 = anchor.y + size.height * (1 - fraction.y)
        return CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1))
    }

    private static func finite(_ point: CGPoint) -> Bool { point.x.isFinite && point.y.isFinite }
    private static func valid(_ rect: CGRect) -> Bool {
        finite(rect.origin) && rect.width.isFinite && rect.height.isFinite && rect.width > 0 && rect.height > 0
    }
    private static func valid(_ screens: [PictureInPicturePresentationScreen]) -> Bool {
        !screens.isEmpty && screens.allSatisfy { valid($0.frame) && valid($0.visibleFrame.insetBy(dx: 10, dy: 10)) }
    }
    private static func valid(aspect: CGFloat, screen: PictureInPicturePresentationScreen) -> Bool {
        aspect.isFinite && aspect > 0 && valid([screen])
    }
}
