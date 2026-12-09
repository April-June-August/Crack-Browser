import SwiftUI

/// AppKit drawing for ordinary tab rows. The enclosing TabRow owns input,
/// editing, menus and drag previews.
struct SidebarAppKitTabRendering: NSViewRepresentable {
    let title: String
    let subtitle: String?
    let iconKey: String?
    let customIcon: SidebarCustomIcon?
    let palette: SpacePalette
    let subtitleColor: Color
    let fill: Color
    let selectedShadow: Bool
    let showsSlash: Bool
    let audible: Bool
    var isMuted = false
    var speakerHitTarget: SidebarSpeakerHitTarget? = nil
    var speakerAction: () -> Void = {}
    let showsCloseButton: Bool
    let showsPeekBadge: Bool
    var showsTitle = true
    var titleHitTarget: SidebarTabTitleHitTarget?
    var resetHoverAction: SidebarPinnedResetAction? = nil
    var resetIconPressed = false
    var iconRegionJoinsPlate = false
    var regionalBodyHovered = false
    var captureIndicator: MediaCaptureIndicator? = nil

    @Environment(FaviconCache.self) private var favicons

    func makeNSView(context: Context) -> SidebarAppKitTabSurface {
        SidebarAppKitTabSurface()
    }

    func updateNSView(_ view: SidebarAppKitTabSurface, context: Context) {
        view.apply(SidebarAppKitTabSurface.Model(
            title: title, subtitle: subtitle, iconKey: iconKey, customIcon: customIcon, palette: palette,
            subtitleColor: NSColor(subtitleColor), fill: NSColor(fill), selectedShadow: selectedShadow,
            showsSlash: showsSlash, audible: audible, isMuted: isMuted, speakerHitTarget: speakerHitTarget,
            speakerAction: speakerAction, showsCloseButton: showsCloseButton, showsPeekBadge: showsPeekBadge,
            showsTitle: showsTitle, titleHitTarget: titleHitTarget, resetHoverAction: resetHoverAction,
            resetIconPressed: resetIconPressed, iconRegionJoinsPlate: iconRegionJoinsPlate,
            regionalBodyHovered: regionalBodyHovered, captureIndicator: captureIndicator), favicons: favicons)
    }
}

extension SidebarAppKitTabSurface {
    /// Everything an ordinary tab row draws. The SwiftUI representable and
    /// SidebarTabCellView both apply it through `apply(_:favicons:)`.
    struct Model {
        var title: String
        var subtitle: String?
        var iconKey: String?
        var customIcon: SidebarCustomIcon?
        var palette: SpacePalette
        var subtitleColor: NSColor
        var fill: NSColor
        var selectedShadow: Bool
        var showsSlash: Bool
        var audible: Bool
        var isMuted = false
        var speakerHitTarget: SidebarSpeakerHitTarget? = nil
        var speakerAction: () -> Void = {}
        var showsCloseButton: Bool
        var showsPeekBadge: Bool
        var showsTitle = true
        var titleHitTarget: SidebarTabTitleHitTarget?
        var resetHoverAction: SidebarPinnedResetAction? = nil
        var resetIconPressed = false
        var iconRegionJoinsPlate = false
        var regionalBodyHovered = false
        var captureIndicator: MediaCaptureIndicator? = nil
    }

    private static let baseAssets = Bundle(url: CrackIconResources.root.appendingPathComponent("ARCClients_BaseAssets.bundle"))

    func apply(_ model: Model, favicons: FaviconCache) {
        let palette = model.palette
        model.titleHitTarget?.surface = self
        updateCaptureIndicator(model.captureIndicator)
        let size = CrackMetrics.favicon
        var image = CrackIconResources.nsImage(for: model.customIcon, size: size)
        var tint: NSColor?
        var roundsFavicon = false
        if image == nil, let favicon = favicons.image(forKey: model.iconKey) {
            image = favicon
            roundsFavicon = true
            if favicons.glyphIsDark(forKey: model.iconKey) == palette.isDark {
                tint = palette.isDark ? NSColor.white.withAlphaComponent(0.92) : NSColor.black.withAlphaComponent(0.85)
            }
        } else if image == nil {
            image = CrackIconResources.image(named: "EmptyFavicon", size: size)
            tint = NSColor(palette.textTertiary)
        }

        update(title: model.title, subtitle: model.subtitle, titleColor: NSColor(palette.textPrimary),
               subtitleColor: model.subtitleColor, image: image, tint: tint,
               roundsFavicon: roundsFavicon, fill: model.fill, selectedShadow: model.selectedShadow,
               slashColor: model.showsSlash ? (palette.isDark ? NSColor.white : .black).withAlphaComponent(0.3) : .clear,
               audible: model.audible, showsCloseButton: model.showsCloseButton, showsPeekBadge: model.showsPeekBadge)
        setTitleVisible(model.showsTitle)
        updateSpeaker(audible: model.audible, isMuted: model.isMuted, palette: palette,
                      hitTarget: model.speakerHitTarget, action: model.speakerAction)
        updatePinnedHover(model.resetHoverAction,
                          color: NSColor(palette.textPrimary).withAlphaComponent(0.5))
        let assets = Self.baseAssets
        var iconFill = NSColor.clear
        var bodyFill = NSColor.clear
        NSAppearance(named: palette.isDark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            if model.resetIconPressed || model.resetHoverAction != nil {
                iconFill = NSColor(named: model.resetIconPressed ? "TabCellBackgroundPressed" : "SidebarItemBackground",
                                   bundle: assets)?.usingColorSpace(.extendedSRGB) ?? .clear
            }
            if model.regionalBodyHovered {
                bodyFill = NSColor(named: "SidebarItemBackground", bundle: assets)?.usingColorSpace(.extendedSRGB) ?? .clear
            }
        }
        setPinnedIconFill(iconFill, joinsPlate: model.iconRegionJoinsPlate)
        setPinnedBodyFill(bodyFill)
    }

    /// Reuse clears the hover subtitle state. Rebinding clears it without
    /// animating the previous item's hover subtitle into the new one.
    func resetForReuse() {
        clearPinnedHoverAnimations()
        lastHoverAction = nil
        lastHoverUsedPersistentSubtitle = false
        // The audibility sink of a new store applies its first value immediately;
        // only a bound item's change animates.
        audibilityKnown = false
    }
}

@MainActor final class SidebarTabTitleHitTarget {
    weak var surface: SidebarAppKitTabSurface?

    func contains(_ windowPoint: NSPoint) -> Bool {
        surface?.containsTitle(at: windowPoint) == true
    }
}

final class SidebarAppKitTabSurface: NSView {
    // SidebarRowLayout already includes Arc's two-point title-cell inset.
    // AppKit labels add it when drawing; the active field editor does not.
    private static let labelInset: CGFloat = 2
    private let titleField = NSTextField(labelWithString: "")
    private let subtitleField = NSTextField(labelWithString: "")
    private let titleStack = NSView()
    private let hoverSubtitleField = NSTextField(labelWithString: "")
    private var persistentSubtitle: String?
    private var lastHoverAction: SidebarPinnedResetAction?
    private var lastHoverUsedPersistentSubtitle = false
    private let icon = NSImageView()
    private let fillLayer = CALayer()
    private let iconRegionLayer = CALayer()
    private let bodyRegionLayer = CALayer()
    private let slash = CAShapeLayer()
    /// An expandable wrapper on the right: layer-backed, masksToBounds, content
    /// pinned to its leading edge; collapsed width is a 0 constant.
    /// Created when the tab first becomes audible: Arc creates the audibility
    /// button lazily, and the button hosts a SwiftUI glyph.
    private var speakerWrapper: NSView?
    private var speakerButton: SidebarSpeakerNativeButton?
    private var speakerCollapsed = true
    /// The audibility sink applies the first emission immediately.
    private var audibilityKnown = false
    private var audible = false
    private var showsCloseButton = false
    private var showsPeekBadge = false
    private var sourceImage: NSImage?
    private var captureDot: MediaCaptureDotView?
    /// What the capture dot adds ahead of the icon; zero while it is hidden.
    private(set) var captureAdvance: CGFloat = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(fillLayer)
        layer?.addSublayer(iconRegionLayer)
        layer?.addSublayer(bodyRegionLayer)
        layer?.addSublayer(slash)
        fillLayer.cornerRadius = SidebarRowVisuals.corner
        fillLayer.cornerCurve = .continuous
        fillLayer.shadowColor = NSColor.black.cgColor
        fillLayer.shadowRadius = SidebarRowVisuals.selectedShadowRadius
        fillLayer.shadowOffset = CGSize(width: 0, height: -SidebarRowVisuals.selectedShadowOffset)
        iconRegionLayer.cornerRadius = SidebarRowVisuals.corner
        bodyRegionLayer.cornerRadius = SidebarRowVisuals.corner
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 1, y: 1))
        path.addLine(to: CGPoint(x: 3, y: 14))
        slash.path = path
        slash.lineWidth = 2
        slash.lineCap = .round

        icon.wantsLayer = true
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.layer?.cornerCurve = .continuous
        icon.layer?.masksToBounds = true
        addSubview(icon)
        titleField.font = SidebarTypography.nativeTab
        subtitleField.font = SidebarTypography.nativeSubtitle
        hoverSubtitleField.font = SidebarTypography.nativeSubtitle
        titleStack.wantsLayer = true
        addSubview(titleStack)
        for field in [titleField, subtitleField, hoverSubtitleField] {
            field.wantsLayer = true
            field.maximumNumberOfLines = 1
            field.lineBreakMode = .byTruncatingTail
            (field.cell as? NSTextFieldCell)?.usesSingleLineMode = true
            titleStack.addSubview(field)
        }
        hoverSubtitleField.alphaValue = 0
    }

    required init?(coder: NSCoder) { nil }

    /// Only the inline speaker accepts input; the enclosing TabRow owns the rest.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !speakerCollapsed, !isHidden, let superview, let speakerWrapper, let speakerButton else { return nil }
        let inWrapper = speakerWrapper.convert(point, from: superview)
        guard speakerWrapper.bounds.contains(inWrapper) else { return nil }
        let inButton = speakerButton.convert(point, from: superview)
        return speakerButton.bounds.contains(inButton) ? speakerButton : nil
    }

    /// Expansion width (24) plus the custom spacing after the wrapper (2).
    static let speakerExpandedAdvance: CGFloat = 24 + 2

    private func resolveSpeaker() -> SidebarSpeakerNativeButton {
        if let speakerButton { return speakerButton }
        let wrapper = NSView()
        wrapper.wantsLayer = true
        wrapper.layer?.masksToBounds = true
        let button = SidebarSpeakerNativeButton()
        wrapper.addSubview(button)
        // Same stacking as the eager wrapper had: below the icon and labels.
        addSubview(wrapper, positioned: .below, relativeTo: icon)
        wrapper.frame = CGRect(x: speakerX, y: bounds.midY - 12, width: 0, height: 24)
        button.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        speakerWrapper = wrapper
        speakerButton = button
        return button
    }

    private var speakerX: CGFloat {
        captureAdvance + SidebarRowLayout.contentLeading + SidebarRowLayout.iconContainer + SidebarRowLayout.titleGap
    }

    /// The width a visible capture dot takes at the start of the row.
    static let captureDotAdvance = MediaCaptureDotMetrics.sidebarRow.side

    /// The dot is the first item of the row: the icon, the speaker and the
    /// title move right by its width. It is created on first use, hidden
    /// rather than removed afterwards, and the change is not animated.
    func updateCaptureIndicator(_ indicator: MediaCaptureIndicator?) {
        if let indicator {
            let dot = captureDot ?? {
                let dot = MediaCaptureDotView(metrics: .sidebarRow)
                addSubview(dot)
                captureDot = dot
                return dot
            }()
            dot.indicator = indicator
            dot.isHidden = false
        } else {
            captureDot?.isHidden = true
        }
        let advance = indicator == nil ? 0 : Self.captureDotAdvance
        if advance != captureAdvance {
            captureAdvance = advance
            needsLayout = true
        }
    }

    func updateSpeaker(audible: Bool, isMuted: Bool, palette: SpacePalette,
                       hitTarget: SidebarSpeakerHitTarget?, action: @escaping () -> Void) {
        if audible || speakerButton != nil {
            resolveSpeaker().configure(isMuted: isMuted, palette: palette, hitTarget: hitTarget, action: action)
        }
        guard audibilityKnown else {
            audibilityKnown = true
            speakerCollapsed = !audible
            needsLayout = true
            return
        }
        guard speakerCollapsed == audible else { return }
        // Arc resolves the lazy wrapper and lays it out collapsed before animating it
        // open.
        if audible { layoutSubtreeIfNeeded() }
        // allowsImplicitAnimation = true, duration 0.18, apply isCollapsed and custom
        // spacing, then layoutSubtreeIfNeeded.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.allowsImplicitAnimation = true
            speakerCollapsed = !audible
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }

    func setTitleVisible(_ visible: Bool) { titleField.isHidden = !visible }

    func setPinnedIconFill(_ color: NSColor, joinsPlate: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        iconRegionLayer.backgroundColor = color.cgColor
        iconRegionLayer.maskedCorners = joinsPlate ? [.layerMinXMinYCorner, .layerMinXMaxYCorner]
            : [.layerMinXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        CATransaction.commit()
    }

    func setPinnedBodyFill(_ color: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bodyRegionLayer.backgroundColor = color.cgColor
        CATransaction.commit()
    }

    /// The temporary label is a non-arranged child below the title stack. Its
    /// opacity and the stack's translation animate together; a persistent subtitle
    /// instead changes text in place.
    func updatePinnedHover(_ action: SidebarPinnedResetAction?, color: NSColor) {
        let usesPersistent = persistentSubtitle != nil
        hoverSubtitleField.textColor = color
        if let action {
            if usesPersistent {
                subtitleField.stringValue = action.label
            } else {
                hoverSubtitleField.stringValue = action.label
            }
        }
        guard action != lastHoverAction || usesPersistent != lastHoverUsedPersistentSubtitle else { return }
        lastHoverAction = action
        lastHoverUsedPersistentSubtitle = usesPersistent
        if usesPersistent {
            clearPinnedHoverAnimations()
            return
        }
        layoutSubtreeIfNeeded()
        guard let titleLayer = titleStack.layer, let hoverLayer = hoverSubtitleField.layer else { return }
        let shown = action != nil
        // Keep the model at rest, retain the showing animation's final value, and
        // reverse from presentation.
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = hoverLayer.presentation()?.opacity ?? 0
        opacity.toValue = shown ? 1.0 : 0.0
        let translation = CABasicAnimation(keyPath: "transform")
        translation.fromValue = NSValue(caTransform3D: titleLayer.presentation()?.transform ?? CATransform3DIdentity)
        translation.toValue = NSValue(caTransform3D: shown ? CATransform3DMakeTranslation(0, 7, 0) : CATransform3DIdentity)
        for animation in [opacity, translation] {
            animation.duration = 0.1
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = !shown
        }
        hoverLayer.add(opacity, forKey: "pinnedHoverOpacity")
        titleLayer.add(translation, forKey: "pinnedHoverTranslation")
    }

    private func clearPinnedHoverAnimations() {
        hoverSubtitleField.layer?.removeAnimation(forKey: "pinnedHoverOpacity")
        titleStack.layer?.removeAnimation(forKey: "pinnedHoverTranslation")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverSubtitleField.alphaValue = 0
        titleStack.layer?.transform = CATransform3DIdentity
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            clearPinnedHoverAnimations()
            lastHoverAction = nil
        }
    }

    func containsTitle(at windowPoint: NSPoint) -> Bool {
        guard window != nil, !titleField.isHiddenOrHasHiddenAncestor else { return false }
        layoutSubtreeIfNeeded()
        // Arc tests the label's intrinsic rectangle, not its flexible stack slot.
        let title = CGRect(origin: titleField.bounds.origin, size: titleField.intrinsicContentSize)
        return titleField.convert(title, to: nil).contains(windowPoint)
    }

    /// Arc sets the slash's alpha to 1 only while the tab can reset and no region
    /// (icon or body) is hovered; it keeps its layout slot. The change is not
    /// animated.
    static func showsPinnedSlash(navigatedAway: Bool, iconRegionHovered: Bool,
                                 bodyRegionHovered: Bool) -> Bool {
        navigatedAway && !iconRegionHovered && !bodyRegionHovered
    }

    static func titleFrame(in bounds: CGRect, audible: Bool, hasSubtitle: Bool,
                           showsCloseButton: Bool, showsPeekBadge: Bool,
                           leadingAdvance: CGFloat = 0) -> CGRect {
        let textX = leadingAdvance + SidebarRowLayout.contentLeading + SidebarRowLayout.iconContainer
            + SidebarRowLayout.titleGap + (audible ? speakerExpandedAdvance : 0)
        let trailing: CGFloat = 11 + 4 + 6 + (showsCloseButton ? 11 + 22 : 0)
            + (showsPeekBadge ? SidebarPeekBadgeView.reservedWidth : 0)
        let titleHeight = lineHeight(SidebarTypography.nativeTab)
        let secondary = hasSubtitle ? lineHeight(SidebarTypography.nativeSubtitle) + 1 : 0
        return CGRect(x: textX, y: (bounds.height - titleHeight + secondary) / 2,
                      width: max(0, bounds.width - textX - trailing), height: titleHeight)
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    func update(title: String, subtitle: String?, titleColor: NSColor, subtitleColor: NSColor,
                image: NSImage?, tint: NSColor?, roundsFavicon: Bool, fill: NSColor,
                selectedShadow: Bool, slashColor: NSColor, audible: Bool, showsCloseButton: Bool,
                showsPeekBadge: Bool) {
        let hasSubtitle = subtitle != nil
        persistentSubtitle = subtitle
        if titleField.stringValue != title { titleField.stringValue = title }
        if subtitleField.stringValue != (subtitle ?? "") { subtitleField.stringValue = subtitle ?? "" }
        titleField.textColor = titleColor
        subtitleField.textColor = subtitleColor
        if subtitleField.isHidden == hasSubtitle || self.audible != audible
            || self.showsCloseButton != showsCloseButton || self.showsPeekBadge != showsPeekBadge {
            subtitleField.isHidden = !hasSubtitle
            self.audible = audible
            // The collapse state is animated separately by updateSpeaker.
            self.showsCloseButton = showsCloseButton
            self.showsPeekBadge = showsPeekBadge
            needsLayout = true
        }

        if sourceImage !== image || icon.image?.isTemplate != (tint != nil && image != nil) {
            sourceImage = image
            if let image, image.isTemplate != (tint != nil), let copy = image.copy() as? NSImage {
                copy.isTemplate = tint != nil
                icon.image = copy
            } else {
                icon.image = image
            }
        }
        icon.contentTintColor = tint
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        icon.layer?.cornerRadius = roundsFavicon ? CrackMetrics.favicon * 0.22 : 0
        fillLayer.backgroundColor = fill.cgColor
        fillLayer.shadowOpacity = selectedShadow ? Float(SidebarRowVisuals.selectedShadowOpacity) : 0
        slash.strokeColor = slashColor.cgColor
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        let dotSide = Self.captureDotAdvance
        captureDot?.frame = CGRect(x: SidebarRowLayout.contentLeading, y: bounds.midY - dotSide / 2,
                                   width: dotSide, height: dotSide)
        let leading = SidebarRowLayout.contentLeading + captureAdvance
        let iconContainer = SidebarRowLayout.iconContainer
        let iconSize = CrackMetrics.favicon
        let title = Self.titleFrame(in: bounds, audible: !speakerCollapsed, hasSubtitle: !subtitleField.isHidden,
                                    showsCloseButton: showsCloseButton, showsPeekBadge: showsPeekBadge,
                                    leadingAdvance: captureAdvance)
        speakerWrapper?.frame = CGRect(x: speakerX, y: bounds.midY - 12, width: speakerCollapsed ? 0 : 24, height: 24)
        speakerButton?.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        let subtitleHeight = subtitleField.isHidden ? 0 : Self.lineHeight(SidebarTypography.nativeSubtitle)
        // Both labels derive from the computed slot: while an implicit frame
        // animation is in flight a sibling's frame getter is not the target.
        let secondaryAdvance = subtitleField.isHidden ? 0 : subtitleHeight + 1
        titleStack.frame = CGRect(x: title.minX - Self.labelInset, y: title.minY - secondaryAdvance,
                                  width: title.width + Self.labelInset, height: title.height + secondaryAdvance)
        titleField.frame = CGRect(x: 0, y: secondaryAdvance, width: titleStack.bounds.width, height: title.height)
        subtitleField.frame = CGRect(x: 0, y: 0, width: titleStack.bounds.width, height: subtitleHeight)
        let hoverHeight = Self.lineHeight(SidebarTypography.nativeSubtitle)
        hoverSubtitleField.frame = CGRect(x: 0, y: -hoverHeight, width: titleStack.bounds.width, height: hoverHeight)
        icon.frame = CGRect(x: leading + (iconContainer - iconSize) / 2, y: bounds.midY - iconSize / 2, width: iconSize, height: iconSize)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.frame = CGRect(x: 0, y: bounds.midY - SidebarRowVisuals.height / 2,
                                 width: bounds.width, height: SidebarRowVisuals.height)
        iconRegionLayer.frame = CGRect(x: fillLayer.frame.minX, y: fillLayer.frame.minY,
                                       width: icon.frame.width + 2 * (icon.frame.minX - fillLayer.frame.minX),
                                       height: fillLayer.frame.height)
        slash.frame = CGRect(x: leading + iconContainer / 2 + iconSize / 2 + 4, y: bounds.midY - 7.5,
                             width: 4, height: 15)
        // Arc's body region starts at the slash view's minX, not at the icon
        // region's maxX, so the slash sits inside the body highlight.
        bodyRegionLayer.frame = CGRect(x: slash.frame.minX, y: fillLayer.frame.minY,
                                       width: max(0, fillLayer.frame.maxX - slash.frame.minX),
                                       height: fillLayer.frame.height)
        CATransaction.commit()
    }

    #if CRACK_SIDEBAR_LAB
    /// Lab probes: the capture dot and what it moves.
    var labCaptureDot: MediaCaptureDotView? { captureDot }
    var labIconFrame: CGRect { icon.frame }
    var labTitleMinX: CGFloat { titleStack.frame.minX }
    #endif
}
