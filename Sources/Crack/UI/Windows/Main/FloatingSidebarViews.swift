import AppKit

/// Arc's soft card shadow: a stretchable image whose 10 pt band lies outside the
/// sidebar and whose centre is empty.
final class FloatingSidebarShadowView: NSImageView {
    private static let shadow: NSImage? = {
        guard let directory = Bundle.main.resourceURL?.appendingPathComponent("CrackAssets/Sidebar") else { return nil }
        let size = NSSize(width: 40, height: 40)
        let image = NSImage(size: size)
        for name in ["CellDropShadow.png", "CellDropShadow@2x.png"] {
            guard let rep = NSImageRep(contentsOf: directory.appendingPathComponent(name)) else { continue }
            rep.size = size
            image.addRepresentation(rep)
        }
        guard !image.representations.isEmpty else { return nil }
        image.capInsets = NSEdgeInsets(top: 19, left: 19, bottom: 20, right: 20)
        image.resizingMode = .stretch
        return image
    }()

    init() {
        super.init(frame: .zero)
        image = Self.shadow
        imageScaling = .scaleAxesIndependently
        imageFrameStyle = .none
        isEditable = false
    }

    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class FloatingSidebarPanel: NSPanel {
    var forwardedSpaceSwipeScroll: ((NSEvent) -> Bool)?
    private var keyPreservingSidebarPress: NSEvent?

    override func wantsForwardedScrollEvents(for axis: NSEvent.GestureAxis) -> Bool {
        axis == .horizontal
    }

    override func scrollWheel(with event: NSEvent) {
        if forwardedSpaceSwipeScroll?(event) == true { return }
        super.scrollWheel(with: event)
    }

    override var canBecomeKey: Bool { !ignoresMouseEvents && keyPreservingSidebarPress == nil }
    override var canBecomeMain: Bool { false }

    func preserveChildKey(forSidebarPress event: NSEvent) {
        keyPreservingSidebarPress = event
        DispatchQueue.main.async { [weak self] in
            if self?.keyPreservingSidebarPress === event { self?.keyPreservingSidebarPress = nil }
        }
    }

    override func sendEvent(_ event: NSEvent) {
        defer {
            if keyPreservingSidebarPress === event { keyPreservingSidebarPress = nil }
        }
        super.sendEvent(event)
    }
    /// The floating sidebar looks as active as the browser window it floats
    /// over: while that window, this panel or a menu opened from it is key.
    /// The standard window buttons in the panel draw in colour only when their
    /// window has key appearance; the per-button hook the browser window uses
    /// has no effect on buttons outside a title bar. Arc's floating sidebar
    /// shows grey traffic lights; Crack keeps them in colour.
    @objc(hasKeyAppearance)
    func sharesKeyAppearance() -> Bool {
        isKeyWindow || Self.sharesKeyAppearance(of: self, appIsActive: NSApp.isActive, keyWindow: NSApp.keyWindow)
    }

    /// True when the key window of the active application hangs from the same
    /// top-level window as `panel`.
    static func sharesKeyAppearance(of panel: NSWindow, appIsActive: Bool, keyWindow: NSWindow?) -> Bool {
        guard appIsActive, let keyWindow else { return false }
        return root(of: keyWindow) === root(of: panel)
    }

    private static func root(of window: NSWindow) -> NSWindow {
        var root = window
        while let parent = root.parent { root = parent }
        return root
    }
}

/// Real standard window buttons for the floating sidebar, acting on the browser
/// window rather than on the panel they sit in. AppKit draws the ×/−/+ glyphs
/// only while the buttons' superview answers `_mouseInGroup:` with true.
final class FloatingTrafficLights: NSView {
    unowned let browserWindow: NSWindow
    /// Runs before a button acts (the sidebar gets out of the way first).
    var willAct: () -> Void = {}
    private var mouseInside = false {
        didSet { for b in subviews { b.needsDisplay = true } }
    }
    private var tracking: NSTrackingArea?

    init(browserWindow: NSWindow) {
        self.browserWindow = browserWindow
        super.init(frame: .zero)
        let actions = [#selector(closeWindow), #selector(minimizeWindow), #selector(zoomWindow)]
        var height: CGFloat = 0
        for (i, type) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let b = NSWindow.standardWindowButton(type, for: browserWindow.styleMask) else { continue }
            b.setFrameOrigin(NSPoint(x: CGFloat(i) * 24, y: 0))
            b.target = self
            b.action = actions[i]
            addSubview(b)
            height = max(height, b.frame.height)
            setFrameSize(NSSize(width: b.frame.maxX, height: height))
        }
        autoresizingMask = [.maxXMargin, .minYMargin]
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc(_mouseInGroup:)
    func mouseInGroup(_ button: NSButton) -> Bool { mouseInside }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { mouseInside = true }
    override func mouseExited(with event: NSEvent) { mouseInside = false }
    override func viewDidMoveToWindow() { mouseInside = false }

    /// The buttons redraw on their own only when their panel's key state
    /// changes, not when the browser window's does.
    func refreshKeyAppearance() {
        for b in subviews { b.needsDisplay = true }
    }

    @objc private func closeWindow() { willAct(); browserWindow.performClose(nil) }
    @objc private func minimizeWindow() { willAct(); browserWindow.performMiniaturize(nil) }
    /// The green button's click: full screen, or zoom with ⌥ held.
    @objc private func zoomWindow() {
        willAct()
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true { browserWindow.zoom(nil) } else { browserWindow.toggleFullScreen(nil) }
    }
}
