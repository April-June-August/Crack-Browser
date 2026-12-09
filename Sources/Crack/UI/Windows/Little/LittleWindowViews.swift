import AppKit
import SwiftUI

// The Little window's AppKit views and constants.

enum LittleHover { case none, pill, puzzle, link, open, chevron }

/// Arc's Little window constants.
enum LittleMetrics {
    static let barHeight: CGFloat = 47
    static let controlHeight: CGFloat = 31
    static let pillLeft: CGFloat = 83
    static let pillGap: CGFloat = 10
    static let rightMargin: CGFloat = 7
    static let chevronWidth: CGFloat = 29
    static let cornerRadius: CGFloat = 10
    static let popupWidth: CGFloat = 244
    static let popupRowHeight: CGFloat = 46
    static let popupHeaderHeight: CGFloat = 46
}

extension LittleHover {
    /// The control under a point of the strip, mirroring LittleToolbar's layout
    /// (pill from x 83, 10 pt gap, button, 7 pt margin). `y` is measured from
    /// the strip's top edge.
    static func target(x: CGFloat, y: CGFloat, width w: CGFloat, openButtonWidth: CGFloat) -> LittleHover {
        guard y >= 8, y <= 8 + LittleMetrics.controlHeight else { return .none }
        let buttonLeft = w - LittleMetrics.rightMargin - openButtonWidth
        let pillRight = buttonLeft - LittleMetrics.pillGap
        if x >= LittleMetrics.pillLeft, x < pillRight {
            if abs(x - (pillRight - 46)) <= 13 { return .puzzle }
            if abs(x - (pillRight - 15)) <= 13 { return .link }
            return .pill
        }
        if x >= buttonLeft, x < w - LittleMetrics.rightMargin {
            return x >= w - LittleMetrics.rightMargin - LittleMetrics.chevronWidth ? .chevron : .open
        }
        return .none
    }
}

/// Full window content; no native titlebar safe-area gap.
final class LittleShellView: NSView {
    let backgroundHost = NSHostingView(rootView: AnyView(EmptyView()))
    let toolbarHost = FirstMouseHostingView(rootView: AnyView(EmptyView()))
    let page = NSView()
    /// Reports the page area (window coordinates) so a Chrome-style page window can follow it.
    var onPageFrame: ((NSRect) -> Void)?
    var onHover: ((LittleHover) -> Void)?
    var openButtonWidth: () -> CGFloat = { 160 }
    var compact = false {
        didSet {
            toolbarHost.isHidden = compact
            page.isHidden = compact
            backgroundHost.isHidden = compact
            needsLayout = true
        }
    }
    var editor: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let editor { addSubview(editor); editor.frame = bounds }
            needsLayout = true
        }
    }
    private var trackingArea: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        backgroundHost.sizingOptions = []
        addSubview(backgroundHost)
        toolbarHost.sizingOptions = []
        toolbarHost.isOverControl = { [weak self] p in
            guard let self else { return false }
            // p is in the strip's own coordinates (flipped SwiftUI space: y from the top).
            return self.hoverTarget(x: p.x, y: self.toolbarHost.isFlipped ? p.y : LittleMetrics.barHeight - p.y) != .none
        }
        addSubview(toolbarHost)
        page.wantsLayer = true
        page.layer?.cornerRadius = LittleMetrics.cornerRadius
        page.layer?.cornerCurve = .continuous
        page.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        page.layer?.masksToBounds = true
        page.layer?.backgroundColor = NSColor(white: 34 / 255, alpha: 1).cgColor
        page.autoresizesSubviews = true
        addSubview(page)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        // activeAlways: the strip must react while the page window (a child) is key.
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let p = convert(event.locationInWindow, from: nil)
        let inBar = p.y > bounds.height - LittleMetrics.barHeight
        onHover?(inBar ? hoverTarget(x: p.x, y: bounds.height - p.y) : .none)
    }

    private func hoverTarget(x: CGFloat, y: CGFloat) -> LittleHover {
        LittleHover.target(x: x, y: y, width: bounds.width, openButtonWidth: openButtonWidth())
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(.none)
    }

    override func layout() {
        super.layout()
        let b = bounds
        backgroundHost.frame = b
        editor?.frame = b
        let fullscreen = window?.styleMask.contains(.fullScreen) ?? false
        let barH = LittleMetrics.barHeight
        toolbarHost.frame = NSRect(x: 0, y: b.maxY - barH, width: b.width, height: barH)
        page.frame = NSRect(x: 0, y: b.minY, width: b.width, height: max(0, b.height - barH))
        page.layer?.cornerRadius = fullscreen ? 0 : LittleMetrics.cornerRadius
        for sub in page.subviews where sub.frame != page.bounds { sub.frame = page.bounds }
        onPageFrame?(convert(page.frame, to: nil))
    }
}

/// Arc's native owner is a panel that can become key and main.
final class LittleWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    var compact = false { didSet { positionTrafficLights() } }

    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        positionTrafficLights()
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        super.makeKeyAndOrderFront(sender)
        positionTrafficLights()
    }

    private func positionTrafficLights() {
        guard !styleMask.contains(.fullScreen) else { return }
        for (i, type) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let b = standardWindowButton(type), let sv = b.superview else { continue }
            b.isHidden = compact
            let target = NSPoint(x: 17 + CGFloat(i) * 23 - b.frame.width / 2, y: sv.bounds.height - LittleMetrics.barHeight / 2 - b.frame.height / 2)
            if abs(b.frame.origin.x - target.x) > 0.5 || abs(b.frame.origin.y - target.y) > 0.5 { b.setFrameOrigin(target) }
        }
    }
}

/// The strip's buttons work on the first click even when the page window holds key
/// status, and only the empty parts of the strip drag the window (a press on the
/// pill or the button must not start a window-move session).
final class FirstMouseHostingView: NSHostingView<AnyView> {
    var isOverControl: ((NSPoint) -> Bool)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool {
        guard let window, let isOverControl else { return true }
        return !isOverControl(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }
}

/// Borderless child panel for the spaces menu; takes the keyboard for filtering.
final class LittlePopupPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: LittleMetrics.popupWidth, height: 150),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        animationBehavior = .utilityWindow
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
    }
}
