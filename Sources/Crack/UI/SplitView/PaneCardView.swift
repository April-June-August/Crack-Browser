import AppKit
import SwiftUI

/// One content pane: Arc's rounded card with its toolbar strip on top and the
/// page below. A pane without a page (Arc's "Search or Enter URL…" pane) is a
/// translucent tinted card with nothing but the toolbar.
final class PaneCardView: NSView {
    private(set) var tabID: UUID
    let toolbarHost: NSHostingView<AnyView>
    /// Where the Chromium view lives (or where the page window is positioned).
    let webArea = NSView()
    /// The card shadow extends into the scrim while the toolbar and page stay clipped.
    let clippedContent = NSView()
    /// Shown over the page area while another window holds this tab's live page.
    let contentPlaceholder = ContentPlaceholderView()
    private let shadowLayer = CALayer()
    private let shadowMask = CAShapeLayer()
    private var shadowGeometry: (bounds: NSRect, cornerRadius: CGFloat, extent: CGFloat)?
    /// Hairline under the toolbar when the pane has no page (Arc draws it on the tinted card).
    private let hairline = NSView()
    /// The card behind the toolbar, in the toolbar's colour. A card with a page paints nothing else:
    /// under the page window's anti-aliased corners any fill of the card's shape shows as a light rim.
    private let toolbarBackground = NSView()
    var showToolbar = true { didSet { needsLayout = true } }
    var toolbarHeight: CGFloat = CrackMetrics.toolbarHeight { didSet { needsLayout = true } }
    var cornerRadius: CGFloat = CrackMetrics.contentCornerRadius {
        didSet {
            guard oldValue != cornerRadius else { return }
            clippedContent.layer?.cornerRadius = cornerRadius
            needsLayout = true
        }
    }
    var showsEdgeShadow = true { didSet { if oldValue != showsEdgeShadow { needsLayout = true } } }
    var emphasizesEdgeShadow = false { didSet { if oldValue != emphasizesEdgeShadow { needsLayout = true } } }
    /// White page card, or Arc's tinted translucent empty pane.
    var hasPage = true { didSet { refreshBackground() } }
    var isDark = false { didSet { refreshBackground(); needsLayout = true } }
    /// The page's own background ("#RRGGBB"; white until it reports one), painted
    /// beneath the pane compositor output until the page's first frame.
    var pageColor: String? { didSet { refreshBackground() } }
    /// The toolbar's colour (the page's theme-color, white until it reports one). A white backing
    /// under a dark bar shows through the bar's anti-aliased left edge as a 1px light line.
    var toolbarColor: String? { didSet { refreshBackground() } }
    /// The no-tab stand-in: toolbar on the gradient, no card at all.
    var transparent = false { didSet { refreshBackground() } }
    /// While a pane is being dragged open/closed its page keeps its last size.
    var frozenWebBounds: NSRect?
    /// The live Chromium layer supplies the faded page during Peek. Its resize
    /// stand-in must not paint a second copy underneath that translucent layer.
    var peekPresentationActive = false { didSet { refreshBackground() } }

    init(tabID: UUID, toolbar: AnyView) {
        self.tabID = tabID
        toolbarHost = NSHostingView(rootView: AnyView(toolbar.focusEffectDisabled()))
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        layer?.masksToBounds = false
        layer?.addSublayer(shadowLayer)
        shadowMask.fillRule = .evenOdd
        shadowMask.fillColor = NSColor.black.cgColor
        shadowLayer.mask = shadowMask
        shadowLayer.shouldRasterize = true
        clippedContent.wantsLayer = true
        clippedContent.layer?.cornerRadius = cornerRadius
        clippedContent.layer?.cornerCurve = .continuous
        clippedContent.layer?.masksToBounds = true
        addSubview(clippedContent)
        toolbarHost.sizingOptions = []
        // Arc hosts its page bars below the title bar, so their SwiftUI tree
        // has no title-bar safe area. Divider's overlay(_:ignoresSafeAreaEdges:)
        // otherwise grows into the full-size window's inset to the bar's top.
        toolbarHost.safeAreaRegions = []
        webArea.wantsLayer = true
        // The page and its background fill take their rounded contour only from
        // clippedContent, the same contour as the edge shadow. A corner radius on
        // webArea's own layer would make AppKit clip the page to a second, rounder
        // contour inside the shadow and expose the window behind it at the corners.
        // Its rectangular clip still bounds a page held at its frozen size.
        webArea.clipsToBounds = true
        webArea.autoresizesSubviews = false
        toolbarBackground.wantsLayer = true
        hairline.wantsLayer = true
        hairline.isHidden = true
        clippedContent.addSubview(webArea)
        contentPlaceholder.isHidden = true
        clippedContent.addSubview(contentPlaceholder)
        clippedContent.addSubview(toolbarBackground)
        clippedContent.addSubview(hairline)
        clippedContent.addSubview(toolbarHost)
        refreshBackground()
    }

    /// The visible pane owns its native host across ordinary content swaps.
    /// Change the represented tab without replacing webArea or its compositor.
    func replaceContent(tabID: UUID, toolbar: AnyView) {
        self.tabID = tabID
        toolbarHost.rootView = AnyView(toolbar.focusEffectDisabled())
        frozenWebBounds = nil
        webAreaOverride = nil
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The window content placeholder for this pane's tab, or nil when the
    /// tab's live page is here (or the pane has no page).
    func setContentPlaceholder(identity: UUID?, snapshot: CGImage?) {
        contentPlaceholder.isDark = isDark
        if let identity, hasPage, !transparent {
            contentPlaceholder.show(identity: identity, snapshot: snapshot)
        } else {
            contentPlaceholder.hide()
        }
    }

    /// Pane-hosted DevTools: the page occupies the placeholder the docked
    /// frontend reported (card coordinates) instead of the whole body.
    var webAreaOverride: NSRect? { didSet { if oldValue != webAreaOverride { needsLayout = true } } }

    private func refreshBackground() {
        // The empty pane is the gradient plus about +9/+11/+12 per channel, i.e. a
        // white veil at ~0.2.
        clippedContent.layer?.backgroundColor = transparent || hasPage ? NSColor.clear.cgColor : NSColor(white: 1, alpha: isDark ? 0.08 : 0.2).cgColor
        let bar = toolbarColor.map { NSColor(Color(hex: $0)) } ?? .white
        toolbarBackground.layer?.backgroundColor = (hasPage && !transparent ? bar : NSColor.clear).cgColor
        // The pane compositor is transparent (as Arc's) and a page's gutter is
        // transparent until its first frame, so the page card supplies the page's
        // background until then. Crack stand-in: what Arc paints beneath its pane
        // host before first paint is not known.
        let page = pageColor.map { NSColor(Color(hex: $0)) } ?? .white
        webArea.layer?.backgroundColor = (hasPage && !transparent && !peekPresentationActive ? page : NSColor.clear).cgColor
        // A pane without a page hides its web host instead of discarding the pane
        // compositor's output. Arc's pane host has no clear entry point: an ordinary
        // detach keeps the pane's output layers and visibility follows
        // !isHiddenOrHasHiddenAncestor. Returning to the same page then shows its
        // last frame instead of the page background.
        webArea.isHidden = !hasPage || transparent
        hairline.isHidden = hasPage || transparent || !showToolbar
        hairline.layer?.backgroundColor = NSColor(white: isDark ? 1 : 0, alpha: 0.08).cgColor
    }

    override func layout() {
        super.layout()
        let b = bounds
        clippedContent.frame = b
        layoutEdgeShadow()
        let th: CGFloat = showToolbar ? toolbarHeight : 0
        toolbarHost.isHidden = th == 0
        toolbarHost.frame = NSRect(x: 0, y: b.height - th, width: b.width, height: th)
        toolbarBackground.frame = toolbarHost.frame
        hairline.frame = NSRect(x: 0, y: b.height - th - 1, width: b.width, height: 1)
        hairline.isHidden = hasPage || transparent || th == 0
        webArea.frame = webAreaOverride ?? NSRect(x: 0, y: 0, width: b.width, height: max(0, b.height - th))
        contentPlaceholder.frame = NSRect(x: 0, y: 0, width: b.width, height: max(0, b.height - th))
        let wb = frozenWebBounds ?? webArea.bounds
        for sub in webArea.subviews where sub.frame != wb { sub.frame = wb }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    private func layoutEdgeShadow() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        shadowLayer.isHidden = !showsEdgeShadow || bounds.isEmpty
        guard !shadowLayer.isHidden else { return }

        // The shadow uses the pane contour and subtracts it from the shadow mask so
        // translucent content never composites over its own shadow.
        let lightRim = emphasizesEdgeShadow && isDark
        let radius: CGFloat = emphasizesEdgeShadow ? 8 : 3
        let offset: CGFloat = lightRim ? 0 : -1 // Arc's shadow view is flipped.
        shadowLayer.shadowColor = (lightRim ? NSColor.white : NSColor.black).cgColor
        shadowLayer.shadowOpacity = emphasizesEdgeShadow ? 0.35 : 0.25
        shadowLayer.shadowRadius = radius
        shadowLayer.shadowOffset = CGSize(width: 0, height: offset)
        shadowLayer.rasterizationScale = window?.backingScaleFactor ?? 1

        let extent = radius * 3.75 + abs(offset)
        if let shadowGeometry, shadowGeometry.bounds == bounds,
           shadowGeometry.cornerRadius == cornerRadius, shadowGeometry.extent == extent { return }
        shadowGeometry = (bounds, cornerRadius, extent)
        let contour = Path(roundedRect: bounds, cornerRadius: cornerRadius, style: .continuous).cgPath
        let exterior = Path(roundedRect: bounds.insetBy(dx: -extent, dy: -extent),
                            cornerRadius: cornerRadius, style: .continuous).cgPath
        let mask = CGMutablePath()
        mask.addPath(exterior)
        mask.addPath(contour)
        shadowLayer.shadowPath = contour
        shadowMask.path = mask
    }
}
