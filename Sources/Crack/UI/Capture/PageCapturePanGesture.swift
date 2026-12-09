import AppKit

/// Native capture geometry is driven by a recognized pan, rather than a
/// mouse-down or an application-defined recognition distance. Arc stores the
/// began location and commits the last Changed rectangle on Ended.
struct PageCaptureExternalPan {
    let beganLocationInWindow: NSPoint
    private(set) var rectangle: NSRect?
    private(set) var surpassedThreshold = false
    private(set) var ended = false

    mutating func change(to locationInWindow: NSPoint, bounds: NSRect,
                         convert: (NSPoint) -> NSPoint) {
        guard !ended else { return }
        let start = convert(beganLocationInWindow), point = convert(locationInWindow)
        let rect = NSRect(x: min(start.x, point.x), y: min(start.y, point.y),
                          width: abs(point.x - start.x), height: abs(point.y - start.y)).intersection(bounds)
        rectangle = rect.isNull ? nil : rect
        if Self.isValid(rectangle) { surpassedThreshold = true }
    }

    mutating func end() { ended = true }

    static func isValid(_ rectangle: NSRect?) -> Bool {
        guard let rectangle, !rectangle.isEmpty else { return false }
        // Test the smaller dimension of the focus rectangle, which is the clipped
        // crop expanded by four points on each side.
        return min(rectangle.width, rectangle.height) + 8 > 30
    }
}

/// One recognizer belongs to one actual page-host view. AppKit owns recognition
/// and primary-button event deferral; failed plain clicks return to that view.
/// No application-wide mouse monitor or simultaneous-recognition override is
/// used by this transport.
@MainActor
final class PageCapturePanGestureBinding: NSObject, NSGestureRecognizerDelegate {
    let sourceIdentity: ObjectIdentifier
    let recognizer: NSPanGestureRecognizer
    private(set) weak var view: NSView?
    private var accepts: ((NSEvent) -> Bool)?
    private var receive: ((NSPanGestureRecognizer) -> Void)?

    init(sourceIdentity: ObjectIdentifier, view: NSView,
         accepts: @escaping (NSEvent) -> Bool,
         receive: @escaping (NSPanGestureRecognizer) -> Void) {
        self.sourceIdentity = sourceIdentity
        self.view = view
        self.accepts = accepts
        self.receive = receive
        recognizer = NSPanGestureRecognizer()
        super.init()
        recognizer.target = self
        recognizer.action = #selector(didPan(_:))
        recognizer.delegate = self
        view.addGestureRecognizer(recognizer)
    }

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer,
                           shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        gestureRecognizer === recognizer && accepts?(event) == true
    }

    @objc private func didPan(_ recognizer: NSPanGestureRecognizer) {
        receive?(recognizer)
    }

    func invalidate() {
        accepts = nil
        receive = nil
        recognizer.target = nil
        recognizer.delegate = nil
        view?.removeGestureRecognizer(recognizer)
        view = nil
    }

    deinit {
        MainActor.assumeIsolated { invalidate() }
    }
}
