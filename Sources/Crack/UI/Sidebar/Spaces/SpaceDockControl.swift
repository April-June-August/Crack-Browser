import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Arc's Space dock item: an NSControl with two image views, a constrained dot
/// and a background layer. Selection belongs to the native collection; a
/// control's local hover never owns the row's selection.
final class SpaceDockControl: NSControl {
    var spaceID = UUID()
    var icon: SidebarCustomIcon? { didSet { if oldValue != icon { refreshImages() } } }
    private(set) var selectionFactor = 0.0
    private(set) var compact = false
    private(set) var pointerHighlighted = false
    var selected = false
    var tooltipContent: SidebarTooltipContent? {
        get { tooltipTracking.content }
        set { tooltipTracking.content = newValue }
    }
    var palette: SpacePalette? { didSet { refreshImages(); updateColors() } }
    var onSelect: (() -> Void)?
    var onDrop: ((UUID) -> Void)?
    var onDragHover: ((Bool) -> Void)?
    var controller: SpaceActionsButton.Coordinator?
    private let activeIcon = DockImageView()
    private let inactiveIcon = DockImageView()
    private let dot = DockDotView()
    private let background = CALayer()
    private var dotWidth: NSLayoutConstraint!
    private var dotHeight: NSLayoutConstraint!
    private let tooltipTracking = SidebarTooltipTrackingView()
    private var dragTimer: Timer?
    private var dragLocation: NSPoint?
    private var dropping = false
    private var imageKey: String?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(background)
        background.cornerRadius = 6
        background.cornerCurve = .continuous
        background.opacity = 0
        for image in [activeIcon, inactiveIcon] {
            image.imageScaling = .scaleNone
            image.imageAlignment = .alignCenter
            image.frame = bounds
            image.autoresizingMask = [.width, .height]
            image.setAccessibilityElement(false)
            addSubview(image)
        }
        dot.wantsLayer = true
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.setAccessibilityElement(false)
        addSubview(dot)
        dotWidth = dot.widthAnchor.constraint(equalToConstant: 4)
        dotHeight = dot.heightAnchor.constraint(equalToConstant: 4)
        NSLayoutConstraint.activate([dotWidth, dotHeight, dot.centerXAnchor.constraint(equalTo: centerXAnchor),
                                     dot.centerYAnchor.constraint(equalTo: centerYAnchor)])
        tooltipTracking.attachment = .top
        tooltipTracking.frame = bounds
        tooltipTracking.autoresizingMask = [.width, .height]
        addSubview(tooltipTracking)
        registerForDraggedTypes([NSPasteboard.PasteboardType(UTType.crackSidebarItem.identifier)])
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        background.frame = bounds
        dot.layer?.cornerRadius = dot.bounds.width / 2
        CATransaction.commit()
    }

    func setState(_ state: SpaceDockItemState, compact: Bool, animated: Bool) {
        guard selectionFactor != state.selectionFactor || pointerHighlighted != state.highlighted || self.compact != compact else { return }
        selectionFactor = state.selectionFactor
        pointerHighlighted = state.highlighted
        self.compact = compact
        updateTraits(animated: animated)
    }

    private func refreshImages() {
        guard let palette else { return }
        let key = "\(String(describing: icon)):\(palette.isDark)"
        guard key != imageKey else { return }
        imageKey = key
        activeIcon.image = CrackIconResources.dockImage(for: icon)
        inactiveIcon.image = CrackIconResources.dockImage(for: icon, inactive: true, isDark: palette.isDark)
        updateTraits(animated: false)
    }

    private func updateColors() {
        guard let palette else { return }
        let tint = NSColor(palette.controlForegroundSecondary)
        activeIcon.contentTintColor = tint
        inactiveIcon.contentTintColor = tint
        CATransaction.begin(); CATransaction.setDisableActions(true)
        background.backgroundColor = NSColor(palette.hoverFill).cgColor
        dot.layer?.backgroundColor = tint.cgColor
        CATransaction.commit()
    }

    private func updateTraits(animated: Bool) {
        guard let palette else { return }
        let smallDot = compact && selectionFactor <= 0 && !pointerHighlighted
        let showsImage = !smallDot && activeIcon.image != nil
        let base = palette.isDark ? 0.5 : 0.35
        let hoverAlpha = pointerHighlighted ? 0.7 : 0.0
        let activeAlpha = showsImage ? hoverAlpha + selectionFactor * (1 - hoverAlpha) : 0
        let inactiveAlpha = showsImage && !pointerHighlighted ? base * (1 - selectionFactor) : 0
        let dotBase = pointerHighlighted ? 0.7 : base
        let dotAlpha = showsImage ? 0 : smallDot ? base : dotBase + selectionFactor * (1 - dotBase)
        let apply = {
            self.activeIcon.alphaValue = activeAlpha
            self.inactiveIcon.alphaValue = inactiveAlpha
            self.dot.alphaValue = dotAlpha
            self.dotWidth.constant = smallDot ? 4 : 8
            self.dotHeight.constant = smallDot ? 4 : 8
            self.layoutSubtreeIfNeeded()
        }
        // Arc's hover updates opt into AppKit's default animation context;
        // page-progress updates apply immediately, without a second animation.
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.allowsImplicitAnimation = true
                apply()
            }
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                apply()
            }
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        background.opacity = !compact && pointerHighlighted ? 1 : 0
        CATransaction.commit()
    }

    private func animatePress(_ scale: CGFloat) {
        guard let layer else { return }
        var transform = CATransform3DMakeTranslation(bounds.midX, bounds.midY, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -bounds.midX, -bounds.midY, 0)
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = layer.presentation()?.transform ?? CATransform3DIdentity
        animation.toValue = transform
        animation.duration = 0.13
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.215, 0.61, 0.355, 1)
        animation.isRemovedOnCompletion = false
        animation.fillMode = .forwards
        layer.add(animation, forKey: "transform_animation")
    }

    override func mouseDown(with event: NSEvent) {
        tooltipTracking.dismiss()
        super.mouseDown(with: event)
        animatePress(0.95)
    }
    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        animatePress(1)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        tooltipTracking.dismiss()
        return controller?.makeMenu(from: self)
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityRoleDescription() -> String? { "Space" }
    override func accessibilityValue() -> Any? { selected ? "Selected" : "" }
    override func accessibilityPerformPress() -> Bool { tooltipTracking.dismiss(); onSelect?(); return true }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { resetInteraction() }
        super.viewWillMove(toWindow: newWindow)
    }
    override func viewDidHide() { super.viewDidHide(); resetInteraction() }
    func resetInteraction() {
        tooltipTracking.dismiss()
        cancelDragHover()
        layer?.removeAnimation(forKey: "transform_animation")
    }

    private func draggedID(_ sender: NSDraggingInfo) -> UUID? {
        guard onDrop != nil,
              let data = sender.draggingPasteboard.data(forType: NSPasteboard.PasteboardType(UTType.crackSidebarItem.identifier)) else { return nil }
        return (try? JSONDecoder().decode(SidebarDragItem.self, from: data))?.id
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard draggedID(sender) != nil else { return [] }
        tooltipTracking.dismiss()
        dropping = true
        onDragHover?(true)
        scheduleDragHover(at: sender.draggingLocation)
        return .move
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard draggedID(sender) != nil else { cancelDragHover(); return [] }
        let point = sender.draggingLocation
        if let last = dragLocation, hypot(point.x - last.x, point.y - last.y) > 2 {
            scheduleDragHover(at: point)
        }
        return .move
    }
    private func scheduleDragHover(at point: NSPoint) {
        dragLocation = point
        dragTimer?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if self?.dropping == true { self?.onSelect?() } }
        }
        dragTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { cancelDragHover() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let id = draggedID(sender)
        cancelDragHover()
        guard let id else { return false }
        onDrop?(id)
        return true
    }
    private func cancelDragHover() {
        dragTimer?.invalidate(); dragTimer = nil; dragLocation = nil
        if dropping { dropping = false; onDragHover?(false) }
    }
}

private final class DockImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
private final class DockDotView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
