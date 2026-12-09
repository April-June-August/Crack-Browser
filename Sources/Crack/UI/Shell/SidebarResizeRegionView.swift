import AppKit

/// The strip on the sidebar's trailing edge that resizes it. It straddles the
/// edge of the anchored sidebar or of the floating one, shows the resize
/// cursor while the pointer is over it or dragging it, and resets the width
/// on a double click.
final class SidebarResizeRegionView: NSView {
    enum Metrics {
        static let width: CGFloat = 8
        /// How far the strip reaches into the sidebar.
        static let overlap: CGFloat = 4
        static let verticalInset: CGFloat = 11
    }

    /// The strip for a sidebar occupying `sidebar` in a container with `bounds`.
    static func frame(forSidebar sidebar: NSRect, in bounds: NSRect) -> NSRect {
        NSRect(x: sidebar.maxX - Metrics.overlap, y: bounds.minY + Metrics.verticalInset,
               width: Metrics.width, height: max(0, bounds.height - 2 * Metrics.verticalInset))
    }

    var onBegin: (() -> Void)?
    /// The horizontal travel since the drag began and the pointer's horizontal speed.
    var onChange: ((_ translation: CGFloat, _ velocity: CGFloat) -> Void)?
    var onEnd: ((_ translation: CGFloat, _ cancelled: Bool) -> Void)?
    var onDoubleClick: (() -> Void)?

    private(set) var isResizing = false
    private var tracking: NSTrackingArea?
    private var dragOrigin: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let pan = NSPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)
        let doubleClick = NSClickGestureRecognizer(target: self, action: #selector(handleDoubleClick(_:)))
        doubleClick.numberOfClicksRequired = 2
        addGestureRecognizer(doubleClick)
    }

    required init?(coder: NSCoder) { nil }

    /// The window is movable by its background; this strip owns its drags.
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        // The page and the floating sidebar are child windows of the browser
        // window, so the strip tracks while the app is active, not only in the
        // key window.
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .cursorUpdate, .inVisibleRect, .activeInActiveApp],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    /// The cursor follows where the pointer is now, not an entered or exited
    /// event that may arrive before or after this one.
    override func cursorUpdate(with event: NSEvent) {
        if isResizing || isUnderPointer { NSCursor.resizeLeftRight.set() } else { super.cursorUpdate(with: event) }
    }

    override func mouseEntered(with event: NSEvent) {
        if isUnderPointer { NSCursor.resizeLeftRight.set() }
    }

    /// Nothing else resets the cursor when the pointer leaves the strip for
    /// the floating sidebar, whose window is never the key window.
    override func mouseExited(with event: NSEvent) {
        if !isResizing, !isUnderPointer { NSCursor.arrow.set() }
    }

    private var isUnderPointer: Bool {
        guard let window, let content = window.contentView else { return false }
        let point = content.superview?.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            ?? window.mouseLocationOutsideOfEventStream
        guard let hit = content.hitTest(point) else { return false }
        return hit === self || hit.isDescendant(of: self)
    }

    @objc private func handlePan(_ recognizer: NSPanGestureRecognizer) {
        // Screen coordinates stay put while the floating sidebar's own window resizes.
        let x = NSEvent.mouseLocation.x
        switch recognizer.state {
        case .began:
            dragOrigin = x - recognizer.translation(in: nil).x
            isResizing = true
            window?.disableCursorRects()
            NSCursor.resizeLeftRight.set()
            onBegin?()
        case .changed:
            guard isResizing else { return }
            onChange?(x - dragOrigin, recognizer.velocity(in: nil).x)
            NSCursor.resizeLeftRight.set()
        case .ended, .cancelled, .failed:
            guard isResizing else { return }
            let hostWindow = window
            onEnd?(x - dragOrigin, recognizer.state != .ended)
            isResizing = false
            hostWindow?.enableCursorRects()
            // The strip may have moved away from the pointer with the new width.
            if isUnderPointer { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
        default:
            break
        }
    }

    @objc private func handleDoubleClick(_ recognizer: NSClickGestureRecognizer) {
        guard recognizer.state == .ended, !isResizing else { return }
        onDoubleClick?()
    }
}
