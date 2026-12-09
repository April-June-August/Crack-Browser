import Foundation
import CoreGraphics

/// Ordinary Arc PiP's enabled pan path (MovableWindow options 0xEF).
/// All positions/sizes are AppKit screen points; velocities are points/second.
/// Stashing, swipe dismissal, scroll and pinch are deliberately separate paths.
enum PictureInPicturePanPolicy {
    struct Gesture: Equatable {
        let frameAtBegin: CGRect
        let grabAnchorInContent: CGPoint

        init?(frameAtBegin: CGRect, grabAnchorInContent: CGPoint) {
            guard valid(frameAtBegin), finite(grabAnchorInContent) else { return nil }
            self.frameAtBegin = frameAtBegin
            self.grabAnchorInContent = grabAnchorInContent
        }

        var fractionalAnchor: CGPoint {
            guard frameAtBegin.width * frameAtBegin.height > 0 else {
                return CGPoint(x: 0.5, y: 0.5)
            }
            return CGPoint(x: grabAnchorInContent.x / frameAtBegin.width,
                           y: grabAnchorInContent.y / frameAtBegin.height)
        }
    }

    struct ReleasePlan: Equatable {
        let initialFrame: CGRect
        let targetFrame: CGRect
        let corner: PictureInPictureWindowPosition.Corner?
        let usesFastProjection: Bool
        /// CGRect spring lanes: x/y points per second, width/height zero.
        let initialVelocity: SIMD4<Double>
        /// Spring response and damping ratio, not animation duration.
        let response: Double = 0.9
        let dampingRatio: Double = 0.9

        /// The ordinary nil-source request finishes immediately when its target
        /// already equals the edge-rounded current frame.
        var requiresAnimation: Bool {
            targetFrame != PictureInPictureWindowGeometry.roundedFrame(initialFrame)
        }
    }

    /// MinimumPanGestureRecognizer compares these two window-coordinate points.
    static func shouldBegin(initialMouseLocationInWindow initial: CGPoint,
                            currentMouseLocationInWindow current: CGPoint) -> Bool {
        guard finite(initial), finite(current) else { return false }
        let dx = current.x - initial.x, dy = current.y - initial.y
        return (dx * dx + dy * dy).squareRoot() >= 1
    }

    /// Preserve the original size and fractional grab anchor. The nil-stash-side
    /// tracking branch corrects against the CGRect union of every screen's inset
    /// visibleFrame, without rounding each move.
    static func trackingFrame(gesture: Gesture, mouseLocationInScreen mouse: CGPoint,
                              screens: [PictureInPicturePresentationScreen]) -> CGRect? {
        guard finite(mouse), valid(screens) else { return nil }
        let anchor = gesture.fractionalAnchor
        let size = gesture.frameAtBegin.size
        let proposed = CGRect(x: mouse.x - size.width * anchor.x,
                              y: mouse.y - size.height * anchor.y,
                              width: size.width, height: size.height)
        let bounds = screens.reduce(CGRect.null) {
            $0.union($1.visibleFrame.insetBy(dx: 10, dy: 10))
        }
        let corrected = correctedOrigin(proposed, bounds: bounds)
        return valid(corrected) ? corrected : nil
    }

    /// Pass the actual NSPanGestureRecognizer.velocity(in: nil) value here. Both
    /// lanes are negated before target projection and spring seeding. A raw mouse
    /// pointer-velocity sample is a different transport input and must be
    /// converted/validated by its adapter before using this API.
    /// Ended and Cancelled use this same release policy.
    static func release(gesture: Gesture, currentFrame: CGRect,
                        nativePanVelocity: CGPoint, reduceMotion: Bool,
                        aspect: CGFloat, screens: [PictureInPicturePresentationScreen],
                        currentScreenIndex: Int) -> ReleasePlan? {
        guard finite(nativePanVelocity) else { return nil }
        let vx = nativePanVelocity.x, vy = nativePanVelocity.y
        let fast = !reduceMotion && (vx * vx + vy * vy).squareRoot() > 350
        let velocity = CGPoint(x: -nativePanVelocity.x, y: -nativePanVelocity.y)
        return resolvedRelease(gesture: gesture, currentFrame: currentFrame,
            numericProjectionVelocity: velocity, usesFastProjection: fast,
            initialVelocity: fast ? SIMD4(Double(velocity.x), Double(velocity.y), 0, 0) : .zero,
            aspect: aspect, screens: screens, currentScreenIndex: currentScreenIndex)
    }

    /// Shared target geometry. The caller supplies its already resolved numeric
    /// vector/fast predicate; scroll must not inherit pan's 350-points/s, Reduce
    /// Motion or negation policy.
    static func resolvedRelease(gesture: Gesture, currentFrame: CGRect,
                                numericProjectionVelocity velocity: CGPoint,
                                usesFastProjection fast: Bool,
                                initialVelocity: SIMD4<Double>, aspect: CGFloat,
                                screens: [PictureInPicturePresentationScreen],
                                currentScreenIndex: Int) -> ReleasePlan? {
        guard valid(currentFrame), finite(velocity),
              (0..<4).allSatisfy({ initialVelocity[$0].isFinite }),
              aspect.isFinite, aspect > 0, valid(screens),
              screens.indices.contains(currentScreenIndex) else { return nil }
        let screen = screens[currentScreenIndex]
        let corner: PictureInPictureWindowPosition.Corner?
        if fast {
            let fraction = gesture.fractionalAnchor
            let anchor = CGPoint(x: currentFrame.minX + currentFrame.width * fraction.x,
                                 y: currentFrame.minY + currentFrame.height * fraction.y)
            corner = projectedCorner(anchor: anchor, velocity: velocity, screenFrame: screen.frame)
        } else {
            corner = nil
        }

        // Native checks size area and substitutes the actual min/max pair.
        // It otherwise preserves current size, including prior pixel rounding.
        let size = boundedSize(currentFrame.size, aspect: aspect, screen: screen)
        let target: CGRect
        if let corner {
            target = PictureInPictureWindowGeometry.roundedFrame(
                PictureInPictureWindowGeometry.frame(corner: corner, size: size,
                                                     visibleFrame: screen.visibleFrame))
        } else {
            let resized = CGRect(x: currentFrame.midX - size.width / 2,
                                 y: currentFrame.midY - size.height / 2,
                                 width: size.width, height: size.height)
            target = PictureInPictureWindowGeometry.roundedFrame(
                correctedOrigin(resized, bounds: screen.visibleFrame.insetBy(dx: 10, dy: 10)))
        }
        guard valid(target) else { return nil }
        return ReleasePlan(initialFrame: currentFrame, targetFrame: target, corner: corner,
            usesFastProjection: fast,
            initialVelocity: initialVelocity)
    }

    /// Directions are compared to the full screen frame, with strict best-angle
    /// and strict < pi/4 acceptance. Ties keep the first original corner order:
    /// TL, TR, BL, BR.
    private static func projectedCorner(anchor: CGPoint, velocity: CGPoint,
                                        screenFrame: CGRect) -> PictureInPictureWindowPosition.Corner? {
        let direction = atan2(Double(velocity.y), Double(velocity.x))
        var closest = Double.greatestFiniteMagnitude
        var selected: PictureInPictureWindowPosition.Corner?
        for corner in PictureInPictureWindowPosition.Corner.allCases {
            let left = corner == .topLeft || corner == .bottomLeft
            let top = corner == .topLeft || corner == .topRight
            let x = left ? screenFrame.minX : screenFrame.maxX
            let y = top ? screenFrame.maxY : screenFrame.minY
            let candidate = atan2(Double(y - anchor.y), Double(x - anchor.x))
            var difference = abs(candidate - direction)
            difference -= (difference / (2 * .pi)).rounded(.down) * (2 * .pi)
            if difference >= .pi { difference = 2 * .pi - difference }
            if difference < closest && difference < .pi / 4 {
                closest = difference
                selected = corner
            }
        }
        return selected
    }

    static func boundedSize(_ proposed: CGSize, aspect: CGFloat,
                                    screen: PictureInPicturePresentationScreen) -> CGSize {
        let minimum = PictureInPictureWindowGeometry.minimumSize(aspect: aspect)
        let maximum = PictureInPictureWindowGeometry.maximumSize(aspect: aspect,
            screenFrame: screen.frame, visibleFrame: screen.visibleFrame)
        let area = proposed.width * proposed.height
        var size = area < minimum.width * minimum.height ? minimum : proposed
        if area > maximum.width * maximum.height { size = maximum }
        return size
    }

    static func correctedOrigin(_ frame: CGRect, bounds: CGRect) -> CGRect {
        let dx = max(0, bounds.minX - frame.minX) - max(0, frame.maxX - bounds.maxX)
        let dy = max(0, bounds.minY - frame.minY) - max(0, frame.maxY - bounds.maxY)
        return frame.offsetBy(dx: dx, dy: dy)
    }

    private static func finite(_ point: CGPoint) -> Bool {
        point.x.isFinite && point.y.isFinite
    }

    private static func valid(_ rect: CGRect) -> Bool {
        finite(rect.origin) && rect.width.isFinite && rect.height.isFinite
            && rect.width > 0 && rect.height > 0
    }

    private static func valid(_ screens: [PictureInPicturePresentationScreen]) -> Bool {
        !screens.isEmpty && screens.allSatisfy {
            valid($0.frame) && valid($0.visibleFrame.insetBy(dx: 10, dy: 10))
        }
    }
}
