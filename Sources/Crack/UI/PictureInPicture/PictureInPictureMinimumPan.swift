import AppKit

/// A one-point pan recognition gate. AppKit owns translation, velocity and
/// event recognition; no raw-mouse velocity estimate.
@MainActor
class PictureInPictureMinimumPan: NSPanGestureRecognizer {
    private var initialMouseLocationInWindow: CGPoint?

    override func mouseDown(with event: NSEvent) {
        initialMouseLocationInWindow = event.locationInWindow
        super.mouseDown(with: event)
    }

    override var state: NSGestureRecognizer.State {
        get { super.state }
        set {
            switch newValue {
            case .ended, .cancelled, .failed:
                initialMouseLocationInWindow = nil
            case .began:
                guard let initialMouseLocationInWindow,
                      PictureInPicturePanPolicy.shouldBegin(
                        initialMouseLocationInWindow: initialMouseLocationInWindow,
                        currentMouseLocationInWindow: location(in: nil)) else { return }
            default: break
            }
            super.state = newValue
        }
    }
}
