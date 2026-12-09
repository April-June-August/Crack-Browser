import AppKit

/// Arc's window content placeholder. Standard windows that share one sidebar
/// keep a tab's live page in one window at a time; another window that shows
/// the same tab displays a snapshot of that page instead, under a veil. The
/// placeholder has no text or controls. A press on it only activates its
/// window, which then takes the live page over.
@MainActor
final class ContentPlaceholderView: NSView {
    /// The veil over the snapshot. Arc's placeholder composites as 60% page
    /// snapshot and 40% veil. Its colour follows the window appearance; the
    /// placeholder view tree itself draws no veil, so the source layer is not
    /// known. Crack uses white, or black in a dark window, for it.
    static let veilOpacity: Float = 0.4
    static let crossfadeDuration: CFTimeInterval = 0.2

    private let snapshotHost = CALayer()
    private let veil = CALayer()
    private var current: CALayer?
    private var currentImage: CGImage?
    private(set) var identity: UUID?

    var isDark = false { didSet { if oldValue != isDark { updateVeil() } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(snapshotHost)
        layer?.addSublayer(veil)
        veil.opacity = Self.veilOpacity
        updateVeil()
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Shows the placeholder for `identity`. A nil snapshot keeps whatever the
    /// pane still displays underneath (its retained last frame) until one
    /// arrives. The first snapshot appears at once; a later one fades in.
    func show(identity: UUID, snapshot: CGImage?) {
        isHidden = false
        if self.identity != identity {
            self.identity = identity
            removeSnapshots()
        }
        guard let snapshot, snapshot !== currentImage else { return }
        currentImage = snapshot
        let next = CALayer()
        next.contents = snapshot
        next.contentsGravity = .resize
        next.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        snapshotHost.addSublayer(next)
        CATransaction.commit()
        let previous = current
        current = next
        guard let previous else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = Self.crossfadeDuration
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        next.add(fade, forKey: "fade")
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.crossfadeDuration) { [weak previous] in
            previous?.removeFromSuperlayer()
        }
    }

    func hide() {
        guard !isHidden || identity != nil else { return }
        isHidden = true
        identity = nil
        removeSnapshots()
    }

    private func removeSnapshots() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        snapshotHost.sublayers?.forEach { $0.removeFromSuperlayer() }
        CATransaction.commit()
        current = nil
        currentImage = nil
    }

    private func updateVeil() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        veil.backgroundColor = (isDark ? NSColor.black : NSColor.white).cgColor
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        snapshotHost.frame = bounds
        veil.frame = bounds
        snapshotHost.sublayers?.forEach { $0.frame = bounds }
        CATransaction.commit()
    }

    // The placeholder takes presses so they never reach a page underneath.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        return frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}
