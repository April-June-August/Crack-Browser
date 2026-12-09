import AppKit

/// Drives the CGRect spring of one presentation. Shares the CV frame-pair /
/// coalescing transport with SpaceSwipe.
@MainActor
final class PictureInPicturePresentationDriver {
    private var spring: PictureInPictureRectSpring
    private var frameDriver: SpaceSwipeFrameDriver?
    private var onFrame: ((CGRect) -> Void)?
    private var onCompletion: (() -> Void)?
    private var deliveredFrames = 0

    init(plan: PictureInPicturePresentationPlan, initialVelocity: SIMD4<Double> = .zero,
         onFrame: @escaping (CGRect) -> Void,
         onCompletion: @escaping () -> Void) {
        spring = PictureInPictureRectSpring(plan: plan, initialVelocity: initialVelocity)
        self.onFrame = onFrame
        self.onCompletion = onCompletion
    }

    func start() {
        PictureInPictureDiagnostics.log("pip-driver-start response=\(spring.response) damping=\(spring.dampingRatio) initial=\(spring.frame) velocity=\(spring.velocity) target=\(spring.target)")
        guard spring.response > 0, !spring.isResolved else { finish(reason: "synchronous"); return }
        guard let driver = SpaceSwipeFrameDriver(onFrame: { [weak self] pair in
            if let self, self.deliveredFrames < 3 {
                PictureInPictureDiagnostics.log("pip-driver-pair timestamp=\(pair.timestamp) targetTimestamp=\(pair.targetTimestamp) dt=\(pair.targetTimestamp - pair.timestamp)")
            }
            self?.advance(by: pair.targetTimestamp - pair.timestamp)
        }) else { finish(reason: "driver-create-failed"); return } // Explicit OS driver failure fallback.
        frameDriver = driver
        if !driver.setPaused(false) { finish(reason: "driver-start-failed") }
    }

    /// Command-wheel changes the target of the already running spring. Seed
    /// the replacement analytic segment from the last delivered value/velocity;
    /// retain the native response/damping and existing CV transport.
    @discardableResult
    func retarget(to target: CGRect) -> Bool {
        guard frameDriver != nil, onFrame != nil,
              PictureInPicturePresentationPlan.finite(target), !target.isEmpty else { return false }
        let plan = PictureInPicturePresentationPlan(initialFrame: spring.frame,
            targetFrame: target, response: spring.response, dampingRatio: spring.dampingRatio)
        spring = PictureInPictureRectSpring(plan: plan, initialVelocity: spring.velocity)
        PictureInPictureDiagnostics.log("pip-driver-retarget initial=\(spring.frame) velocity=\(spring.velocity) target=\(target) response=\(spring.response) damping=\(spring.dampingRatio)")
        if spring.isResolved { finish(reason: "retarget-resolved") }
        return true
    }

    /// Cancellation retains the last delivered frame; it does not extrapolate
    /// to wall time or invoke the old completion after a source/window teardown.
    func invalidate() {
        PictureInPictureDiagnostics.log("pip-driver-invalidate frames=\(deliveredFrames) elapsed=\(spring.elapsed)")
        onFrame = nil
        onCompletion = nil
        frameDriver?.invalidate()
        frameDriver = nil
    }

    private func advance(by delta: Double) {
        deliveredFrames += 1
        spring.advance(by: delta)
        if deliveredFrames <= 3 {
            PictureInPictureDiagnostics.log("pip-driver-frame count=\(deliveredFrames) elapsed=\(spring.elapsed) frame=\(spring.frame) velocity=\(spring.velocity) resolved=\(spring.isResolved)")
        }
        if spring.isResolved { finish(reason: "resolved") }
        else { onFrame?(spring.frame) }
    }

    private func finish(reason: String) {
        PictureInPictureDiagnostics.log("pip-driver-finish reason=\(reason) frames=\(deliveredFrames) elapsed=\(spring.elapsed)")
        frameDriver?.invalidate()
        frameDriver = nil
        let frame = CGRect(x: spring.target.x, y: spring.target.y,
            width: spring.target.z, height: spring.target.w)
        let frameCallback = onFrame
        let completion = onCompletion
        onFrame = nil
        onCompletion = nil
        frameCallback?(frame)
        completion?()
    }
}
