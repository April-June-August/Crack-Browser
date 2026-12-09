import AppKit

/// Arc's content grabber admits a gesture at mouse-down only, while the cursor
/// is an arrow. Rejected text/hand-cursor gestures stay with the web page even
/// if the pointer subsequently leaves the element that supplied that cursor.
@MainActor
final class WebContentWindowDrag {
    private let targetForEvent: (NSEvent) -> NSWindow?
    private let hasArrowCursor: () -> Bool
    private weak var source: NSWindow?
    private weak var target: NSWindow?
    private var monitor: Any?
    private var deactivationObserver: NSObjectProtocol?

    init(targetForEvent: @escaping (NSEvent) -> NSWindow?,
         hasArrowCursor: @escaping () -> Bool = { NSCursor.current.isEqual(NSCursor.arrow) }) {
        self.targetForEvent = targetForEvent
        self.hasArrowCursor = hasArrowCursor
    }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        deactivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reset() }
        }
    }

    func uninstall() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let deactivationObserver { NotificationCenter.default.removeObserver(deactivationObserver) }
        deactivationObserver = nil
        reset()
    }

    /// Coordinates are AppKit screen points. Keep the grabber within the top
    /// 60pt of the content card, below its optional toolbar, and off the scrollbar.
    static func containsStart(_ point: NSPoint, pageFrame: NSRect, toolbarHeight: CGFloat) -> Bool {
        let height = min(pageFrame.height, max(0, 60 - toolbarHeight))
        return NSRect(x: pageFrame.minX, y: pageFrame.maxY - height,
                      width: max(0, pageFrame.width - 14), height: height).contains(point)
    }

    func handle(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .leftMouseDown:
            reset()
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard modifiers.isEmpty || modifiers == .option,
                  let page = event.window, let owner = targetForEvent(event),
                  hasArrowCursor() else { return event }
            source = page
            target = owner
            // A press alone is still a normal page click.
            return event
        case .leftMouseDragged:
            guard let source, let target else { return event }
            guard event.window === source, targetForEvent(event) === target,
                  hasArrowCursor() else {
                reset()
                return event
            }
            // Reset before entering AppKit's nested tracking loop. Forward the
            // original event, preserving the physical device's drag context.
            reset()
            target.performDrag(with: event)
            return nil
        case .leftMouseUp:
            reset()
            return event
        default:
            return event
        }
    }

    private func reset() {
        source = nil
        target = nil
    }
}
