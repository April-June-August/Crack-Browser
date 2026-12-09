import AppKit
import QuartzCore

// Arc-style menu: a borderless child window holding a tooltip-card face with
// AppKit rows.

/// ArcMenu.ArcMenu: presentation, focus, selection and dismissal.
@MainActor
final class CrackArcMenu: NSObject {
    enum Lifecycle: Equatable { case idle, selectingItem, dismissing }

    /// CAMediaTimingFunction(0.215, 0.61, 0.355, 1).
    static var timing: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.215, 0.61, 0.355, 1) }
    static let openTransformDuration: CFTimeInterval = 0.1
    static let openOpacityDuration: CFTimeInterval = 0.05
    static let dismissDuration: CFTimeInterval = 0.07
    /// Tracking loop thresholds and the selection flash.
    static let quickReleaseInterval: TimeInterval = 0.35
    static let heldBeforeOpenInterval: TimeInterval = 0.1
    static let flashInterval: TimeInterval = 0.08

    let items: [CrackArcMenuItem]
    let configuration: CrackArcMenuConfiguration
    let colors: CrackArcMenuColors
    var onDismiss: (() -> Void)?
    private(set) var lifecycle: Lifecycle = .idle
    private(set) var focusedIndex: Int?
    private(set) var isClosed = false

    private var panel: CrackArcMenuPanel?
    private var card: CrackArcMenuCardView?
    private var rows: [Int: CrackArcMenuRowView] = [:]
    private weak var parent: NSWindow?
    private weak var anchor: NSView?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var disclosure: CGFloat = 0

    init(items: [CrackArcMenuItem], configuration: CrackArcMenuConfiguration, colors: CrackArcMenuColors) {
        self.items = items
        self.configuration = configuration
        self.colors = colors
        super.init()
    }

    var window: NSWindow? { panel }
    var pointsDown: Bool { configuration.location == .above }

    /// Window, position, observers, open animation, then the press tracking loop
    /// or the initial selection.
    func show(relativeTo anchor: NSView, event: NSEvent?) {
        guard panel == nil, !isClosed, let parent = anchor.window else { return }
        self.parent = parent
        self.anchor = anchor
        let contentHeight = CrackArcMenuGeometry.contentHeight(items.map(\.kind), configuration)
        let size = CrackArcMenuGeometry.windowSize(width: configuration.width, contentHeight: contentHeight)
        let panel = CrackArcMenuPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                                      backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.appearance = colors.appearance
        panel.arcMenu = self
        let root = CrackArcMenuRootView(frame: NSRect(origin: .zero, size: size))
        root.arcMenu = self
        let cardSize = NSSize(width: configuration.width, height: contentHeight + CrackArcMenuGeometry.disclosurePoint)
        let card = CrackArcMenuCardView(frame: NSRect(origin: NSPoint(x: CrackArcMenuGeometry.windowMargin,
                                                                       y: CrackArcMenuGeometry.windowMargin), size: cardSize))
        card.background = colors.background
        card.pointsDown = pointsDown
        root.addSubview(card)
        panel.contentView = root
        self.panel = panel
        self.card = card
        layoutRows(in: card, contentHeight: contentHeight)
        position()
        parent.addChildWindow(panel, ordered: .above)
        // The menu becomes key before the observers exist.
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(root)
        installObservers()
        animateIn()
        let tracked = event.map { trackPress(from: $0) } ?? false
        if !tracked { applyInitialSelection() }
    }

    /// The `.dismiss(animated:)` action only applies while idle or selecting.
    func dismiss(animated: Bool) {
        guard lifecycle != .dismissing, !isClosed else { return }
        lifecycle = .dismissing
        guard animated, let layer = card?.layer else { close(); return }
        let presentation = layer.presentation()
        let collapsed = CrackArcMenuGeometry.collapsedTransform(size: card?.bounds.size ?? .zero, disclosure: disclosure,
                                                                pointsDown: pointsDown)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { self?.close() } }
        let transform = CABasicAnimation(keyPath: "transform")
        transform.fromValue = NSValue(caTransform3D: presentation?.transform ?? CATransform3DIdentity)
        transform.toValue = NSValue(caTransform3D: collapsed)
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = presentation?.opacity ?? 1
        opacity.toValue = 0
        for animation in [transform, opacity] {
            animation.duration = Self.dismissDuration
            animation.isRemovedOnCompletion = false
            animation.fillMode = .forwards
            animation.timingFunction = Self.timing
        }
        layer.add(transform, forKey: "transform_animation")
        layer.add(opacity, forKey: "opacity_animation")
        CATransaction.commit()
    }

    // MARK: Focus and selection

    /// An enabled item takes the focus while idle; a disabled item, a separator
    /// or a non-idle menu clears it.
    func focus(_ index: Int?) {
        var index = index
        if let candidate = index, lifecycle != .idle || !(items.indices.contains(candidate) && items[candidate].isSelectable) {
            index = nil
        }
        guard focusedIndex != index else { return }
        let old = focusedIndex
        focusedIndex = index
        if let old { rows[old]?.isFocused = false }
        if let index { rows[index]?.isFocused = true }
    }

    func unfocus(_ index: Int) {
        if focusedIndex == index { focus(nil) }
    }

    func select(_ index: Int, flags: NSEvent.ModifierFlags) {
        guard lifecycle != .dismissing, items.indices.contains(index), items[index].isSelectable else { return }
        if lifecycle == .idle { focus(index) }
        lifecycle = .idle
        let action = items[index].action
        dismiss(animated: true)
        DispatchQueue.main.async { action?(flags) }
    }

    /// Arrow keys move through the enabled items; without a focus or past the
    /// end, Up takes the last item and Down the first.
    func moveFocus(by offset: Int) {
        guard lifecycle == .idle else { return }
        let selectable = items.indices.filter { items[$0].isSelectable }
        guard !selectable.isEmpty else { return }
        if let current = focusedIndex, let position = selectable.firstIndex(of: current),
           selectable.indices.contains(position + offset) {
            focus(selectable[position + offset])
        } else {
            focus(offset < 0 ? selectable.last : selectable.first)
        }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard lifecycle == .idle else { return false }
        switch event.keyCode {
        case 126: moveFocus(by: -1)
        case 125: moveFocus(by: 1)
        case 53: dismiss(animated: true)
        case 36, 76:
            if let focusedIndex { select(focusedIndex, flags: event.modifierFlags) }
        default: return false
        }
        return true
    }

    /// The initial selection is the first enabled item.
    private func applyInitialSelection() {
        focus(items.indices.first { items[$0].isSelectable })
    }

    // MARK: Press tracking

    /// Runs while the button that opened the menu is still held. Returns
    /// false when no button is down, so the caller applies the initial selection.
    private func trackPress(from event: NSEvent) -> Bool {
        let opened = ProcessInfo.processInfo.systemUptime
        let heldBeforeOpen = opened - event.timestamp > Self.heldBeforeOpenInterval
        let buttons = NSEvent.pressedMouseButtons
        var mask: NSEvent.EventTypeMask = []
        if buttons & 1 != 0 { mask.formUnion([.leftMouseUp, .leftMouseDragged]) }
        if buttons & 2 != 0 { mask.formUnion([.rightMouseUp, .rightMouseDragged]) }
        guard !mask.isEmpty else { return false }
        while lifecycle == .idle,
              let next = NSApp.nextEvent(matching: mask, until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            let row = rowView(at: next)
            switch next.type {
            case .leftMouseDragged, .rightMouseDragged:
                if let row { focus(row.index) } else if let focusedIndex { unfocus(focusedIndex) }
            case .leftMouseUp, .rightMouseUp:
                let elapsed = next.timestamp - opened
                if let row {
                    if elapsed <= Self.quickReleaseInterval || !items[row.index].isSelectable {
                        select(row.index, flags: next.modifierFlags)
                    } else {
                        flashThenSelect(row.index, flags: next.modifierFlags)
                    }
                } else if elapsed <= Self.quickReleaseInterval || heldBeforeOpen {
                    applyInitialSelection()
                }
                // A late release outside the items leaves the menu open; what Arc does here
                // is not known.
                return true
            default:
                return true
            }
        }
        return true
    }

    /// willSelectItem: the row's highlight goes off, back on after 0.08 s,
    /// and the item is selected 0.08 s later.
    private func flashThenSelect(_ index: Int, flags: NSEvent.ModifierFlags) {
        guard items[index].isSelectable else { return }
        focus(index)
        lifecycle = .selectingItem
        rows[index]?.forcedFocus = false
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flashInterval) { [weak self] in
            self?.rows[index]?.forcedFocus = true
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.flashInterval) { [weak self] in
                self?.rows[index]?.forcedFocus = nil
                self?.select(index, flags: flags)
            }
        }
    }

    private func rowView(at event: NSEvent) -> CrackArcMenuRowView? {
        guard let panel, let root = panel.contentView else { return nil }
        let screen = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation
        var view = root.hitTest(root.convert(panel.convertPoint(fromScreen: screen), from: nil))
        while let current = view, !(current is CrackArcMenuRowView) { view = current.superview }
        return view as? CrackArcMenuRowView
    }

    // MARK: Window

    private func layoutRows(in card: CrackArcMenuCardView, contentHeight: CGFloat) {
        let insets = configuration.edgeInsets
        let faceTop = pointsDown ? card.bounds.height : contentHeight
        var top = faceTop - insets.top
        let width = configuration.width - insets.left - insets.right
        for (index, item) in items.enumerated() {
            switch item.kind {
            case .separator:
                let s = configuration.separatorInsets
                let height = configuration.separatorThickness + s.top + s.bottom
                let separator = CrackArcMenuSeparatorView(frame: NSRect(x: insets.left, y: top - height, width: width, height: height))
                separator.color = colors.hover
                separator.insets = s
                separator.thickness = configuration.separatorThickness
                card.addSubview(separator)
                top -= height
            case .item:
                let row = CrackArcMenuRowView(index: index, item: item, configuration: configuration, colors: colors,
                                              frame: NSRect(x: insets.left, y: top - configuration.itemHeight,
                                                            width: width, height: configuration.itemHeight))
                row.arcMenu = self
                card.addSubview(row)
                rows[index] = row
                top -= configuration.itemHeight
            }
        }
    }

    private func position() {
        guard let panel, let parent, let anchor, anchor.window === parent, let card else { return }
        let rect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let origin = CrackArcMenuGeometry.windowOrigin(anchor: rect, size: panel.frame.size,
                                                       parent: CrackArcMenuGeometry.boundingFrame(of: parent),
                                                       location: configuration.location,
                                                       alignment: configuration.disclosureAlignment)
        panel.setFrameOrigin(origin)
        disclosure = CrackArcMenuGeometry.disclosureLocation(anchorMidX: rect.midX, windowMinX: origin.x,
                                                             cardWidth: card.bounds.width)
        card.disclosure = disclosure
    }

    private func animateIn() {
        guard let card, let layer = card.layer else { return }
        let transform = CABasicAnimation(keyPath: "transform")
        transform.fromValue = NSValue(caTransform3D: CrackArcMenuGeometry.collapsedTransform(
            size: card.bounds.size, disclosure: disclosure, pointsDown: pointsDown))
        transform.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        transform.duration = Self.openTransformDuration
        transform.timingFunction = Self.timing
        layer.add(transform, forKey: "transform_animation")
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0
        opacity.toValue = 1
        opacity.duration = Self.openOpacityDuration
        opacity.timingFunction = Self.timing
        layer.add(opacity, forKey: "opacity_animation")
    }

    /// Losing key dismisses without animation, a mouse down outside the menu
    /// dismisses with it, and a parent resize repositions.
    private func installObservers() {
        guard let panel, let parent else { return }
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil,
                                                                queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, self.configuration.attemptCloseUponLosingFocus,
                      let window = note.object as? NSWindow, window === self.panel || window === self.parent else { return }
                self.dismiss(animated: false)
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: parent,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.position() }
        })
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self, weak panel] event in
            if let self, event.window !== panel { self.dismiss(animated: true) }
            return event
        }
    }

    private func close() {
        guard !isClosed else { return }
        isClosed = true
        lifecycle = .dismissing
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if let panel {
            // Crack adaptation: hand key back to the browser window when the
            // menu still holds it (the action may already have moved key).
            if panel.isKeyWindow, NSApp.isActive, let parent, parent.isVisible { parent.makeKey() }
            parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.arcMenu = nil
        }
        onDismiss?()
        onDismiss = nil
    }
}

/// The menu window: borderless, transparent, can become key.
final class CrackArcMenuPanel: NSPanel {
    weak var arcMenu: CrackArcMenu?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class CrackArcMenuRootView: NSView {
    weak var arcMenu: CrackArcMenu?
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func keyDown(with event: NSEvent) {
        if MainActor.assumeIsolated({ arcMenu?.handleKey(event) }) != true { super.keyDown(with: event) }
    }
}

/// The menu card: backgroundExtra fill with the disclosure, shadow black 0.2,
/// radius 3, offset (0, −1).
final class CrackArcMenuCardView: NSView {
    var background: NSColor = .windowBackgroundColor { didSet { needsDisplay = true } }
    var disclosure: CGFloat = 0 { didSet { needsDisplay = true; updateShadow() } }
    var pointsDown = true { didSet { needsDisplay = true; updateShadow() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.2
        layer?.shadowRadius = 3
        layer?.shadowOffset = CGSize(width: 0, height: -1)
        updateShadow()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    private var path: CGPath {
        CrackArcMenuGeometry.cardPath(size: bounds.size, disclosure: disclosure, pointsDown: pointsDown)
    }

    private func updateShadow() { layer?.shadowPath = path }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateShadow()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.addPath(path)
        context.setFillColor(background.cgColor)
        context.fillPath()
    }
}

/// ArcMenuSeparator: a thickness-high line inset 8/4/8/4, in the hover colour,
/// with half-height corners.
final class CrackArcMenuSeparatorView: NSView {
    var color: NSColor = .separatorColor
    var insets = NSEdgeInsets(top: 8, left: 4, bottom: 8, right: 4)
    var thickness: CGFloat = 1

    override func draw(_ dirtyRect: NSRect) {
        let line = NSRect(x: insets.left, y: insets.bottom, width: bounds.width - insets.left - insets.right, height: thickness)
        color.setFill()
        NSBezierPath(roundedRect: line, xRadius: thickness / 2, yRadius: thickness / 2).fill()
    }

    override func isAccessibilityElement() -> Bool { false }
}

/// A menu row: horizontal stack (spacing 8, insets 0/8/0/8) of the 24 pt image,
/// title and subtitle; focused rows fill with the palette hover in an 8 pt
/// continuous rounded rectangle.
final class CrackArcMenuRowView: NSView {
    let index: Int
    let item: CrackArcMenuItem
    private let colors: CrackArcMenuColors
    weak var arcMenu: CrackArcMenu?
    var isFocused = false { didSet { needsDisplay = true } }
    /// The selection flash overrides the focus (forcedFocusState).
    var forcedFocus: Bool? { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    @MainActor
    init(index: Int, item: CrackArcMenuItem, configuration: CrackArcMenuConfiguration, colors: CrackArcMenuColors, frame: NSRect) {
        self.index = index
        self.item = item
        self.colors = colors
        super.init(frame: frame)
        wantsLayer = true
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = configuration.horizontalSpacing
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        // The stack hugs at 1000, so the 250 title stretches and the 1000 subtitle
        // sits at the trailing edge.
        stack.setHuggingPriority(.required, for: .horizontal)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        let foreground = item.isEnabled ? colors.text : colors.disabledText
        if let image = item.image {
            let imageView = NSImageView(image: image)
            imageView.imageScaling = .scaleProportionallyDown
            imageView.contentTintColor = foreground
            imageView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                imageView.widthAnchor.constraint(equalToConstant: configuration.imageDimension),
                imageView.heightAnchor.constraint(equalToConstant: configuration.imageDimension)
            ])
            stack.addArrangedSubview(imageView)
        }
        let title = Self.textField()
        title.stringValue = item.title
        title.font = configuration.itemFont
        title.textColor = foreground
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(title)
        if let subtitle = item.subtitle {
            let text = NSMutableAttributedString(attributedString: subtitle)
            let range = NSRange(location: 0, length: text.length)
            text.addAttribute(.font, value: configuration.subtitleFont, range: range)
            text.addAttribute(.foregroundColor, value: colors.subtitle, range: range)
            let label = Self.textField()
            label.attributedStringValue = text
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            stack.addArrangedSubview(label)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(item.title)
        setAccessibilityEnabled(item.isEnabled)
        if let identifier = item.accessibilityIdentifier { setAccessibilityIdentifier(identifier) }
    }

    required init?(coder: NSCoder) { nil }

    /// The title and subtitle fields as Arc builds them: a plain NSTextField, one
    /// truncating line, clear background, not editable or bordered. Unlike a label,
    /// this keeps the 2 pt text inset on both sides that Arc's rows show.
    private static func textField() -> NSTextField {
        let field = NSTextField()
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.backgroundColor = .clear
        field.isEditable = false
        field.isBordered = false
        // Crack: the row, not the field, takes the click.
        field.isSelectable = false
        return field
    }

    override var wantsUpdateLayer: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// `point` is in the superview's coordinates.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    override func updateLayer() {
        guard let layer else { return }
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.backgroundColor = (forcedFocus ?? isFocused) ? colors.hover.cgColor : NSColor.clear.cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        MainActor.assumeIsolated { arcMenu?.focus(index) }
    }
    override func mouseExited(with event: NSEvent) {
        MainActor.assumeIsolated { arcMenu?.unfocus(index) }
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        MainActor.assumeIsolated { arcMenu?.select(index, flags: event.modifierFlags) }
    }
    override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated { arcMenu?.select(index, flags: []) }
        return item.isSelectable
    }
}
