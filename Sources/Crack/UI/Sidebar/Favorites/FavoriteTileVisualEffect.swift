import AppKit
import Combine
import SwiftUI

enum FavoriteVisualEffectMode { case live, snapshot }

struct FavoriteTileVisualEffect: NSViewRepresentable {
    let itemID: UUID
    let image: NSImage?
    let sourceKey: String?
    let selected: Bool
    let hovered: Bool
    var mode: FavoriteVisualEffectMode = .live

    func makeNSView(context: Context) -> FavoriteTileVisualEffectView { FavoriteTileVisualEffectView() }
    func updateNSView(_ view: FavoriteTileVisualEffectView, context: Context) {
        view.configure(itemID: itemID, image: image, sourceKey: sourceKey,
            selected: selected, hovered: hovered, mode: mode)
    }
    static func dismantleNSView(_ view: FavoriteTileVisualEffectView, coordinator: ()) { view.invalidate() }
}

/// One ordinary tile's background, child plate, and centered icon. Native gating and layout
/// throttle are preserved. The completion generation check is a Crack safety
/// adaptation; Arc's async callback only checks weak provider life.
final class FavoriteTileVisualEffectView: NSView {
    private struct RequestKey: Equatable {
        let sourceKey: String?
        let imageID: ObjectIdentifier?
        let imageSize: CGSize
        let canvas: CGSize
    }
    private struct Request {
        let generation: UInt64
        let key: RequestKey
        let icon: FavoritePreparedIcon
    }
    let backgroundImageView = NSImageView()
    let selectionOutline = FavoriteSelectionOutlineView()
    let childView = FavoriteTileChildView()
    private let renderer = FavoriteVisualEffectRenderer()
    private let layouts = PassthroughSubject<CGSize, Never>()
    private var layoutSubscription: AnyCancellable?
    private var ownerID: UUID?
    private var sourceImage: NSImage?
    private var sourceKey: String?
    private var selected = false
    private var hovered = false
    private var mode = FavoriteVisualEffectMode.live
    private var lastSentLayout: CGSize?
    private var acceptedLayout: CGSize?
    private var lastRequestKey: RequestKey?
    private var pendingRequest: Request?
    private var generation: UInt64 = 0
    private var invalidated = false

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        backgroundImageView.imageScaling = .scaleAxesIndependently
        backgroundImageView.setAccessibilityElement(false)
        addSubview(backgroundImageView)
        addSubview(childView)
        addSubview(selectionOutline)
        installLayoutSubscription()
    }
    required init?(coder: NSCoder) { nil }

    private func installLayoutSubscription() {
        layoutSubscription = Publishers.Merge(layouts.first(),
            layouts.dropFirst().throttle(for: .seconds(0.25), scheduler: DispatchQueue.main, latest: true))
            .sink { [weak self] size in self?.acceptLayout(size) }
    }

    func configure(itemID: UUID, image: NSImage?, sourceKey: String?, selected: Bool,
                   hovered: Bool, mode: FavoriteVisualEffectMode) {
        guard !invalidated else { return }
        let sameOwner = ownerID == itemID
        let hoverChanged = sameOwner && self.hovered != hovered
        let selectionChanged = self.selected != selected
        if !sameOwner {
            generation &+= 1
            ownerID = itemID
            lastRequestKey = nil
            pendingRequest = nil
            acceptedLayout = nil
            lastSentLayout = nil
            backgroundImageView.image = nil
            selectionOutline.configure(image: nil)
            installLayoutSubscription()
        }
        let requireSynchronousSnapshot = self.mode != .snapshot && mode == .snapshot
        self.sourceImage = image
        self.sourceKey = sourceKey
        self.selected = selected
        self.hovered = hovered
        self.mode = mode
        childView.configure(image: image, selected: selected, hovered: hovered,
            animateHover: mode == .live && hoverChanged && !selectionChanged && !selected)
        // A caller explicitly switching an existing provider to a snapshot
        // cannot wait for an earlier live request, even if its input is equal.
        if requireSynchronousSnapshot { lastRequestKey = nil }
        updateStyle(animateBlur: mode == .live && hoverChanged && !selectionChanged && selected)
        if mode == .snapshot { acceptLayout(bounds.size) }
        else { requestIfChanged() }
        if selected || hovered, let pending = pendingRequest {
            pendingRequest = nil
            process(pending)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundImageView.frame = bounds
        childView.frame = bounds
        selectionOutline.frame = bounds
        selectionOutline.layoutSubtreeIfNeeded()
        CATransaction.commit()
        guard !invalidated, bounds.width > 0, bounds.height > 0, lastSentLayout != bounds.size else { return }
        lastSentLayout = bounds.size
        if mode == .snapshot { acceptLayout(bounds.size) }
        else { layouts.send(bounds.size) }
    }

    private func acceptLayout(_ size: CGSize) {
        guard !invalidated, size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        acceptedLayout = size
        requestIfChanged()
    }

    private func requestIfChanged() {
        guard let canvas = acceptedLayout, ownerID != nil else { return }
        let key = RequestKey(sourceKey: sourceKey, imageID: sourceImage.map(ObjectIdentifier.init),
            imageSize: sourceImage?.size ?? .zero, canvas: canvas)
        guard key != lastRequestKey else { return }
        lastRequestKey = key
        generation &+= 1
        let request = Request(generation: generation, key: key,
            icon: FavoritePreparedIcon(image: sourceImage, renderSize: sourceImage == nil ? .zero : CGSize(width: 16, height: 16)))
        if selected || hovered { pendingRequest = nil; process(request) }
        else { pendingRequest = request }
    }

    private func process(_ request: Request) {
        if mode == .snapshot {
            apply(renderer.composite(canvasSize: request.key.canvas, icons: [request.icon],
                childRects: [CGRect(origin: .zero, size: request.key.canvas)]), request: request)
        } else {
            let renderer = renderer
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                let image = renderer.composite(canvasSize: request.key.canvas, icons: [request.icon],
                    childRects: [CGRect(origin: .zero, size: request.key.canvas)])
                DispatchQueue.main.async { [weak self] in self?.apply(image, request: request) }
            }
        }
    }

    private func apply(_ image: NSImage?, request: Request) {
        guard !invalidated, request.generation == generation, request.key == lastRequestKey else { return }
        backgroundImageView.image = image
        selectionOutline.configure(image: image)
    }

    private func updateStyle(animateBlur: Bool = false) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let blurAlpha: CGFloat = dark ? (hovered ? 0.3 : 0.2) : (hovered ? 0.1 : 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = selected ? NSColor.white.withAlphaComponent(dark ? 0.45 : 0.8).cgColor : nil
        // AppTray's selection subscriber hides the entire background view.
        // Hover can prepare the effect ahead of selection.
        backgroundImageView.isHidden = !selected
        selectionOutline.isHidden = !selected
        CATransaction.commit()
        guard backgroundImageView.alphaValue != blurAlpha else { return }
        if animateBlur {
            // Arc uses the AppKit animation context's defaults for this layer
            // on selected hover; the unselected plate has its own animation.
            NSAnimationContext.runAnimationGroup { _ in
                backgroundImageView.animator().alphaValue = blurAlpha
            }
        } else {
            backgroundImageView.alphaValue = blurAlpha
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

    func invalidate() {
        invalidated = true
        generation &+= 1
        pendingRequest = nil
        sourceImage = nil
        layoutSubscription?.cancel()
        layoutSubscription = nil
    }
}

/// Arc's child layer owns the idle/hover plate independently of IconInfo and
/// the outer tile's favicon-derived underlay. A selected child is clear.
final class FavoriteTileChildView: NSView {
    private static let assets = Bundle(url: CrackIconResources.root
        .appendingPathComponent("ARCClients_BaseAssets.bundle"))
    private static let idleColor = assets.flatMap { NSColor(named: "SidebarItemBackground", bundle: $0) }
    private static let hoverColor = assets.flatMap { NSColor(named: "SidebarItemHoveredBackground", bundle: $0) }

    let iconView = NSImageView()
    static let iconSize = CGSize(width: 16, height: 16)
    private var selected = false
    private var hovered = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = FavoritesLayoutMetrics.cornerRadius
        layer?.cornerCurve = .continuous
        setAccessibilityElement(false)
        iconView.setAccessibilityElement(false)
        addSubview(iconView)
    }
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(image: NSImage?, selected: Bool, hovered: Bool, animateHover: Bool) {
        self.selected = selected
        self.hovered = hovered
        if iconView.image !== image {
            // NSImageView handles template glyphs in the effective appearance
            // while site images keep their original pixels. The effect still
            // takes the same raw image, not this view's rendered output.
            iconView.image = image
            needsLayout = true
        }
        updatePlate(animated: animateHover)
    }

    override func layout() {
        super.layout()
        let size = iconView.image == nil ? .zero : Self.iconSize
        iconView.frame = backingAlignedRect(
            CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                width: size.width, height: size.height), options: .alignAllEdgesNearest)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePlate(animated: false)
    }

    private func updatePlate(animated: Bool) {
        guard let layer else { return }
        let color = selected ? .clear : (hovered ? Self.hoverColor : Self.idleColor)
        var target: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance { target = color?.cgColor }
        let previous = layer.backgroundColor
        guard previous != target else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if animated, let previous, let target {
            let animation = CABasicAnimation(keyPath: "backgroundColor")
            animation.fromValue = previous
            animation.toValue = target
            animation.duration = 0.12
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(animation, forKey: "backgroundColor")
        } else {
            layer.removeAnimation(forKey: "backgroundColor")
        }
        layer.backgroundColor = target
        CATransaction.commit()
    }
}
