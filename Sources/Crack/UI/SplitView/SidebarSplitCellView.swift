import AppKit
import SwiftUI

/// A split row as a reusable AppKit cell, as in Arc. It draws what SplitRow
/// draws in the list and runs the same SidebarSplitCommands; SplitRow itself
/// remains for drag images and Manage Spaces previews.
///
/// The cell holds a children container (one flipped view per pane, separator
/// layers between them) or a custom-info view, chosen by its layout style.
/// Panes have no hover tracking of their own; hover is the whole row's. Reuse
/// and a nil store both remove and release the container and the custom-info
/// view.
@MainActor
final class SidebarSplitCellView: SidebarRowCellView {
    private let plate = CALayer()
    private let groupHoverView = SidebarSplitGroupHoverView()
    private var panes: [UUID: SidebarSplitPaneView] = [:]
    private var paneOrder: [UUID] = []
    private var separators: [CALayer] = []
    private var customInfo: SidebarSplitCustomInfoView?
    /// Renaming keeps SplitCustomInfoRow's SwiftUI field (Arc's custom-info
    /// view has a native editable field; converting it is a separate change).
    private var renameHost: NSHostingView<AnyView>?
    private var outerClose: SidebarCellCloseButton?
    private let menuView = SidebarSplitContextMenuView()
    private let menuController = SidebarSplitMenuController()

    private(set) var item: SidebarItem?
    private var section = SidebarSection.today
    private var state: SidebarRowState?
    private var context: SidebarRowCellContext?
    /// The panes' own row states: their titles follow their page binding.
    private var paneStates: [SidebarRowState] = []

    // SplitRow's @State.
    private var groupHovered = false { didSet { if groupHovered != oldValue { setNeedsRender() } } }
    private var hoveredChildID: UUID? { didSet { if hoveredChildID != oldValue { setNeedsRender() } } }
    private var hover: Bool { groupHovered || hoveredChildID != nil }

    // Geometry inputs from the last render.
    private var layoutCustom = false
    private var layoutOuterClose = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // SplitRow's selection background sits below everything it draws.
        content.layer?.addSublayer(plate)
        plate.cornerRadius = SidebarRowVisuals.corner
        plate.cornerCurve = .continuous
        plate.shadowColor = NSColor.black.cgColor
        plate.shadowRadius = 3
        plate.shadowOffset = CGSize(width: 0, height: -1)
        groupHoverView.onHover = { [weak self] in self?.groupHovered = $0 }
        content.addSubview(groupHoverView)
        // The secondary-click bridge spans the row above its panes and buttons.
        menuView.controller = menuController
        content.addSubview(menuView)
        menuController.stateProvider = { [weak self] in
            guard let self, let commands = self.commands, let state = self.state else { return nil }
            return commands.menuState(selectedChildID: state.selectedChildID)
        }
        menuController.performAction = { [weak self] action in self?.commands?.performMenuAction(action) }
    }

    required init?(coder: NSCoder) { nil }

    private var commands: SidebarSplitCommands? {
        guard let item, let context else { return nil }
        return SidebarSplitCommands(item: item, section: section, store: context.store, ui: context.ui,
                                    actions: context.actions, favicons: context.favicons,
                                    bindings: context.bindings, anchor: { [weak self] in self?.content })
    }

    func configure(item: SidebarItem, depth: Int, section: SidebarSection, state: SidebarRowState,
                   context: SidebarRowCellContext, environment: EnvironmentValues, rebinding: Bool) {
        if rebinding || (self.item != nil && self.item?.id != item.id) { resetForReuse() }
        beginBinding(environment: environment)
        self.item = item
        self.depth = depth
        self.section = section
        self.state = state
        self.context = context
        renderNow()
    }

    override func resetForWindowPool() {
        resetForReuse()
        item = nil
        state = nil
        context = nil
        paneStates = []
        super.resetForWindowPool()
    }

    /// Arc removes and releases the children container and the custom-info
    /// view on reuse; the next configure builds them for the new split.
    private func resetForReuse() {
        groupHovered = false
        hoveredChildID = nil
        removePanes()
        removeCustomInfo()
        outerClose?.isHidden = true
        setRevealRing(false, color: .clear)
        clearDropPreview()
    }

    private func removePanes() {
        for pane in panes.values { pane.detach() }
        panes = [:]
        paneOrder = []
        for separator in separators { separator.removeFromSuperlayer() }
        separators = []
    }

    private func removeCustomInfo() {
        customInfo?.detach()
        customInfo = nil
        renameHost?.removeFromSuperview()
        renameHost = nil
    }

    override func render() {
        guard let item, let state, let context, let commands else { return }
        #if CRACK_SIDEBAR_LAB
        SidebarRowRenderProbe.record(item.id)
        #endif
        let ui = context.ui
        let palette = context.palette
        let children = commands.children
        let selectedChildID = state.selectedChildID
        let selected = selectedChildID != nil
        let renaming = state.isRenaming
        let custom = item.title?.isEmpty == false || item.customIcon != nil || renaming
        let childCloseControls = SidebarSplitCellLayout.usesChildCloseButtons(
            current: selected, today: section == .today, custom: custom)
        let showsOuterClose = hover && !childCloseControls
        let closeAction = commands.closeAction

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let fill = selected ? palette.selectedFill
            : (state.isMultiSelected ? palette.tabMultiSelectionFill : (hover ? palette.hoverFill : .clear))
        plate.backgroundColor = NSColor(fill).cgColor
        plate.shadowOpacity = selected && !palette.isDark ? 0.06 : 0
        CATransaction.commit()
        setRevealRing(state.isRevealHighlighted, color: NSColor(palette.maxContrast))

        if custom {
            removePanes()
            paneStates = []
            renderCustomInfo(item: item, children: children, selected: selected, editing: renaming,
                             commands: commands, context: context)
        } else {
            removeCustomInfo()
            let center = ui.rowStates!
            paneStates = children.map { center.state(for: $0.id) }
            // Reading isLoaded re-renders this row when a pane's page binding
            // changes its title (SidebarTabCellView does the same).
            for paneState in paneStates { _ = paneState.isLoaded }
            renderPanes(children, selectedChildID: selectedChildID, showsClose: hover && childCloseControls,
                        closeAction: closeAction, commands: commands, context: context)
        }

        if showsOuterClose {
            let button = outerClose ?? {
                let button = SidebarCellCloseButton()
                content.addSubview(button, positioned: .below, relativeTo: menuView)
                outerClose = button
                return button
            }()
            let help = closeAction == .closeAndKeepPinned ? "Close and Keep Pinned" : "Archive this split view"
            button.configure(isDark: palette.isDark, isDeselect: closeAction == .closeAndKeepPinned,
                             hoverFill: NSColor(palette.hoverFill), help: help,
                             tooltip: SidebarTooltipContent(title: help, palette: palette))
            button.onPress = { [weak self] in self?.commands?.closeGroup() }
            button.isHidden = false
        } else {
            outerClose?.isHidden = true
        }

        layoutCustom = custom
        layoutOuterClose = showsOuterClose
        applyDropPreview(state: state, isTab: false, item: item, context: context)
        setAccessibilityLabel(item.displayTitle)
        content.needsLayout = true
    }

    private func renderPanes(_ children: [SidebarItem], selectedChildID: UUID?, showsClose: Bool,
                             closeAction: SidebarTabCloseAction, commands: SidebarSplitCommands,
                             context: SidebarRowCellContext) {
        let ids = children.map(\.id)
        for (id, pane) in panes where !ids.contains(id) {
            pane.detach()
            panes[id] = nil
        }
        let selected = selectedChildID != nil
        for child in children {
            let pane = panes[child.id] ?? {
                let pane = SidebarSplitPaneView()
                content.addSubview(pane, positioned: .below, relativeTo: groupHoverView)
                panes[child.id] = pane
                return pane
            }()
            let id = child.id
            // Reading the window's capture map re-renders split rows when any tab's device use changes.
            pane.configure(item: child, title: context.actions.rowTabDisplayTitle(child), palette: context.palette,
                           favicons: context.favicons, groupSelected: selected,
                           capture: context.ui.mediaCaptureByTabID[child.id] ?? MediaCaptureState(),
                           showsCloseButton: showsClose,
                           closeAction: closeAction, hoverCoordinator: context.ui.rowHover,
                           onClick: { event in commands.paneClicked(id, event: event) },
                           onHover: { [weak self] active in
                               guard let self else { return }
                               if active { self.hoveredChildID = id }
                               else if self.hoveredChildID == id { self.hoveredChildID = nil }
                           },
                           onClose: { commands.closePane(id) },
                           onSelect: { commands.selectPane(id) },
                           onDragStart: { commands.paneDragStarted(id) },
                           onDragEnd: { commands.dragEnded() })
        }
        paneOrder = ids
        // A separator between each pair of panes of an unselected split.
        let count = selected ? 0 : max(0, children.count - 1)
        while separators.count > count { separators.removeLast().removeFromSuperlayer() }
        while separators.count < count {
            let layer = CALayer()
            content.layer?.addSublayer(layer)
            separators.append(layer)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for separator in separators { separator.backgroundColor = NSColor(context.palette.splitChildSeparator).cgColor }
        CATransaction.commit()
    }

    private func renderCustomInfo(item: SidebarItem, children: [SidebarItem], selected: Bool, editing: Bool,
                                  commands: SidebarSplitCommands, context: SidebarRowCellContext) {
        let firstChild = children.first?.id
        let onHoverChanged: (Bool) -> Void = { [weak self] active in self?.hoveredChildID = active ? firstChild : nil }
        if editing {
            customInfo?.detach()
            customInfo = nil
            let root = AnyView(SplitCustomInfoRow(item: item, palette: context.palette, section: section,
                                                  children: children, selected: selected, commands: commands,
                                                  onHoverChanged: onHoverChanged)
                .environment(\.self, environment)
                .environment(context.store).environment(context.ui)
                .environment(\.sidebarActions, context.actions))
            if let renameHost {
                renameHost.rootView = root
            } else {
                let host = NSHostingView(rootView: root)
                host.sizingOptions = []
                content.addSubview(host, positioned: .below, relativeTo: groupHoverView)
                renameHost = host
                #if CRACK_SIDEBAR_LAB
                labRenameHostsCreated += 1
                #endif
            }
            return
        }
        renameHost?.removeFromSuperview()
        renameHost = nil
        let view = customInfo ?? {
            let view = SidebarSplitCustomInfoView()
            content.addSubview(view, positioned: .below, relativeTo: groupHoverView)
            customInfo = view
            return view
        }()
        view.configure(item: item, childCount: children.count, palette: context.palette,
                       hoverCoordinator: context.ui.rowHover,
                       onClick: { event in commands.customInfoClicked(event: event) },
                       onHover: onHoverChanged,
                       onDragStart: { commands.customInfoDragStarted() },
                       onDragEnd: { commands.dragEnded() })
    }

    override func ringFrame(in bounds: CGRect) -> CGRect {
        // SplitRow's selection wrapper and reveal ring extend two points past
        // the hosting cell (Arc's eight-point wrapper inset minus Crack's ten).
        super.ringFrame(in: bounds).insetBy(dx: SplitRow.Metrics.selectionHorizontalInset, dy: 0)
    }

    override func layoutContent() {
        super.layoutContent()
        let bounds = content.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plate.frame = ringFrame(in: bounds)
        groupHoverView.frame = bounds
        menuView.frame = bounds
        let closeWidth = SidebarSplitCellLayout.closeSize + SidebarSplitCellLayout.closeTrailingInset
        if layoutCustom {
            let frame = CGRect(x: 0, y: 0, width: max(0, bounds.width - (layoutOuterClose ? closeWidth : 0)),
                               height: bounds.height)
            customInfo?.frame = frame
            renameHost?.frame = frame
        } else {
            let scale = window?.backingScaleFactor ?? max(1, environment.displayScale)
            // SwiftUI places each offset pane on the pixel grid (both edges to
            // the nearest pixel); fractional three-pane widths would otherwise
            // blur the favicons.
            func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
            let layoutFrames = SidebarSplitCellLayout.childFrames(width: bounds.width, count: paneOrder.count,
                                                                  hostInset: SidebarRowLayout.horizontalCellInset,
                                                                  outerCloseVisible: layoutOuterClose)
            let frames = layoutFrames.map {
                CGRect(x: snap($0.minX), y: $0.minY, width: snap($0.maxX) - snap($0.minX), height: $0.height)
            }
            let height = SplitRow.Metrics.childHeight
            for (index, id) in paneOrder.enumerated() {
                let frame = frames[index]
                panes[id]?.frame = CGRect(x: frame.minX, y: (bounds.height - height) / 2, width: frame.width, height: height)
            }
            for (index, separator) in separators.enumerated() where index + 1 < layoutFrames.count {
                // SplitRow: a 1 px rule, 16 pt tall, centred in the 4 pt gap.
                // SwiftUI rounds the rule's own position, computed from the
                // pane's unrounded frame; a layer at the half-pixel would
                // split it across two columns.
                let x = snap(layoutFrames[index].maxX + 2 - 0.5 / scale)
                separator.frame = CGRect(x: x, y: bounds.midY - 8, width: 1 / scale, height: 16)
            }
        }
        let size = SidebarSplitCellLayout.closeSize
        outerClose?.frame = CGRect(x: bounds.maxX - (SidebarSplitCellLayout.closeTrailingInset - SidebarRowLayout.horizontalCellInset) - size,
                                   y: bounds.midY - size / 2, width: size, height: size)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        setNeedsRender()
    }

    #if CRACK_SIDEBAR_LAB
    var labPaneIDs: [UUID] { paneOrder }
    var labPanes: [SidebarSplitPaneView] { paneOrder.compactMap { panes[$0] } }
    var labIsHovered: Bool { hover }
    var labOuterCloseVisible: Bool { outerClose.map { !$0.isHidden } ?? false }
    var labHasCustomInfo: Bool { customInfo != nil }
    var labHasRenameHost: Bool { renameHost != nil }
    /// The hosted field ends the rename when it cannot keep focus (the lab
    /// window is never key), so the check counts creations instead.
    private(set) var labRenameHostsCreated = 0
    var labSeparatorCount: Int { separators.count }
    func labSetGroupHovered(_ value: Bool) { groupHovered = value }
    #endif
}

/// SwiftUI's `.onHover` on the whole split row: a tracking area that never
/// takes input.
final class SidebarSplitGroupHoverView: NSView {
    var onHover: (Bool) -> Void = { _ in }
    private var tracking: NSTrackingArea?
    private var hovered = false {
        didSet { if hovered != oldValue { onHover(hovered) } }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if tracking == nil {
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { hovered = false }
    }
}

/// One pane (Arc's SplitViewCellChildItemView; SplitChildCell): favicon,
/// title, the group-selected background and, while the row is hovered in a
/// selected Today split, its own close button.
@MainActor
final class SidebarSplitPaneView: NSView {
    private let background = CALayer()
    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let tooltipView = SidebarTooltipTrackingView()
    let interaction = SidebarRowInteractionView()
    private var closeButton: SidebarCellCloseButton?
    private var showsCloseButton = false
    private var sourceImage: NSImage?
    private var onSelect: () -> Void = {}
    private var captureDot: MediaCaptureDotView?
    private var captureIndicator: MediaCaptureIndicator?

    /// The native label draws its text two points inside its frame.
    private static let labelInset: CGFloat = 2

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(background)
        background.cornerCurve = .circular
        icon.wantsLayer = true
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.layer?.cornerCurve = .continuous
        icon.layer?.masksToBounds = true
        addSubview(icon)
        titleLabel.font = SidebarTypography.nativeTab
        titleLabel.maximumNumberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        (titleLabel.cell as? NSTextFieldCell)?.usesSingleLineMode = true
        titleLabel.setAccessibilityElement(false)
        addSubview(titleLabel)
        tooltipView.setAccessibilityElement(false)
        addSubview(tooltipView)
        interaction.dragImageShape = SidebarDragImageShape(cornerRadius: 8, visibleHeight: SplitRow.Metrics.childHeight)
        addSubview(interaction)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { nil }

    func configure(item: SidebarItem, title: String, palette: SpacePalette, favicons: FaviconCache,
                   groupSelected: Bool, capture: MediaCaptureState = MediaCaptureState(),
                   showsCloseButton: Bool, closeAction: SidebarTabCloseAction,
                   hoverCoordinator: SidebarHoverCoordinator, onClick: @escaping (NSEvent) -> Void,
                   onHover: @escaping (Bool) -> Void, onClose: @escaping () -> Void,
                   onSelect: @escaping () -> Void, onDragStart: @escaping () -> Void,
                   onDragEnd: @escaping () -> Void) {
        applyIcon(item: item, palette: palette, favicons: favicons)
        if titleLabel.stringValue != title { titleLabel.stringValue = title }
        titleLabel.textColor = NSColor(palette.splitChildForeground)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        background.backgroundColor = groupSelected ? NSColor(palette.splitChildBackground).cgColor : nil
        CATransaction.commit()
        tooltipView.content = (item.tab?.url).flatMap {
            $0.isEmpty ? nil : SidebarTooltipContent(title: $0, subtitle: capture.explanation, palette: palette)
        }
        if let indicator = capture.indicator {
            let dot = captureDot ?? {
                let dot = MediaCaptureDotView(metrics: .sidebarRow)
                addSubview(dot, positioned: .below, relativeTo: interaction)
                captureDot = dot
                return dot
            }()
            dot.indicator = indicator
        }
        if captureIndicator != capture.indicator {
            captureIndicator = capture.indicator
            needsLayout = true
        }

        if showsCloseButton {
            let button = closeButton ?? {
                let button = SidebarCellCloseButton()
                addSubview(button, positioned: .below, relativeTo: interaction)
                closeButton = button
                return button
            }()
            button.configure(isDark: palette.isDark, isDeselect: closeAction == .closeAndKeepPinned,
                             hoverFill: NSColor(palette.hoverFill), help: "Close pane",
                             tooltip: SidebarTooltipContent(title: "Close pane", palette: palette))
            button.onPress = onClose
            button.isHidden = false
        } else {
            closeButton?.isHidden = true
        }
        if self.showsCloseButton != showsCloseButton {
            self.showsCloseButton = showsCloseButton
            needsLayout = true
        }

        let view = interaction
        view.itemID = item.id
        view.title = title
        view.ignoredTrailingWidth = showsCloseButton ? 26 : 0
        view.onClick = onClick
        view.onHover = onHover
        view.onDragStart = onDragStart
        view.onDragEnd = onDragEnd
        view.useHoverCoordinator(hoverCoordinator)
        self.onSelect = onSelect
        setAccessibilityLabel(title)
    }

    /// FaviconView: a custom icon first, then the page favicon (one-colour
    /// glyphs flip with the sidebar), else the empty favicon.
    private func applyIcon(item: SidebarItem, palette: SpacePalette, favicons: FaviconCache) {
        let size = CrackMetrics.favicon
        let key = item.tab?.iconKey
        var image = CrackIconResources.nsImage(for: item.customIcon, size: size)
        var tint: NSColor?
        var rounds = false
        if image == nil, let favicon = favicons.image(forKey: key) {
            image = favicon
            rounds = true
            if favicons.glyphIsDark(forKey: key) == palette.isDark {
                tint = palette.isDark ? NSColor.white.withAlphaComponent(0.92) : NSColor.black.withAlphaComponent(0.85)
            }
        } else if image == nil {
            image = CrackIconResources.image(named: "EmptyFavicon", size: size)
            tint = NSColor(palette.textTertiary)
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
        icon.layer?.cornerRadius = rounds ? size * 0.22 : 0
        CATransaction.commit()
    }

    /// Leaves the hover coordinator and any pending press, as SwiftUI's
    /// dismantle of SidebarRowInteraction does.
    func detach() {
        interaction.useHoverCoordinator(nil)
        interaction.cancelPress()
        removeFromSuperview()
    }

    override func layout() {
        super.layout()
        let bounds = self.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        background.frame = bounds
        // Native child CALayer keeps its default circular curve.
        background.cornerRadius = min(bounds.width / 2, 8)
        CATransaction.commit()
        // SplitChildCell: HStack(spacing: 6) padded by 2: a 24 pt favicon box,
        // the title (2 pt text inset), then a spacer and the 24 pt close button.
        // The capture dot leads the pane and moves the icon and title right. A
        // pane too narrow to hold it beside the icon box does not show it.
        let dotSide = MediaCaptureDotMetrics.sidebarRow.side
        let showsDot = captureIndicator != nil && bounds.width >= 2 + 2 + 24 + dotSide
        captureDot?.isHidden = !showsDot
        captureDot?.frame = CGRect(x: 2, y: (bounds.height - dotSide) / 2, width: dotSide, height: dotSide)
        let advance: CGFloat = showsDot ? dotSide : 0
        let iconSize = CrackMetrics.favicon
        icon.frame = CGRect(x: 2 + advance + (24 - iconSize) / 2, y: (bounds.height - iconSize) / 2,
                            width: iconSize, height: iconSize)
        let titleX: CGFloat = 2 + advance + 24 + 6
        let trailing: CGFloat = showsCloseButton ? 2 + 24 + 6 + 2 + 6 : 2
        let lineHeight = ceil(SidebarTypography.nativeTab.ascender - SidebarTypography.nativeTab.descender
                              + SidebarTypography.nativeTab.leading)
        titleLabel.frame = CGRect(x: titleX, y: (bounds.height - lineHeight) / 2,
                                  width: max(0, bounds.width - titleX - trailing), height: lineHeight)
        closeButton?.frame = CGRect(x: bounds.maxX - 2 - 24, y: (bounds.height - 24) / 2, width: 24, height: 24)
        tooltipView.frame = bounds
        interaction.frame = bounds
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect()
        return true
    }

    #if CRACK_SIDEBAR_LAB
    var labCloseButtonVisible: Bool { closeButton.map { !$0.isHidden } ?? false }
    var labHasBackground: Bool { background.backgroundColor != nil }
    var labCaptureDot: MediaCaptureDotView? { captureDot }
    var labIconFrame: CGRect { icon.frame }
    #endif
}

/// SplitCustomInfoRow outside editing (Arc's SplitViewCellCustomInfoView):
/// the custom icon or the pane-count badge, then the title.
@MainActor
final class SidebarSplitCustomInfoView: NSView {
    private let iconView = NSImageView()
    private let badge = CALayer()
    private let badgeLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    let interaction = SidebarRowInteractionView()
    private var showsBadge = false

    private static let badgeFont = NSFont.systemFont(ofSize: 10, weight: .bold)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(badge)
        badge.cornerRadius = 4
        badge.cornerCurve = .continuous
        iconView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(iconView)
        badgeLabel.font = Self.badgeFont
        badgeLabel.alignment = .center
        badgeLabel.setAccessibilityElement(false)
        addSubview(badgeLabel)
        titleLabel.font = SidebarTypography.nativeTab
        titleLabel.maximumNumberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        (titleLabel.cell as? NSTextFieldCell)?.usesSingleLineMode = true
        addSubview(titleLabel)
        addSubview(interaction)
    }

    required init?(coder: NSCoder) { nil }

    func configure(item: SidebarItem, childCount: Int, palette: SpacePalette, hoverCoordinator: SidebarHoverCoordinator,
                   onClick: @escaping (NSEvent) -> Void, onHover: @escaping (Bool) -> Void,
                   onDragStart: @escaping () -> Void, onDragEnd: @escaping () -> Void) {
        let image = item.customIcon.flatMap { CrackIconResources.nsImage(for: $0, size: 16) }
        showsBadge = image == nil
        iconView.isHidden = showsBadge
        badgeLabel.isHidden = !showsBadge
        if !showsBadge {
            if iconView.image !== image { iconView.image = image }
            // SidebarCustomIconView takes the row's primary foreground.
            iconView.contentTintColor = NSColor(palette.textPrimary)
        } else {
            let count = "\(childCount)"
            if badgeLabel.stringValue != count { badgeLabel.stringValue = count }
            badgeLabel.textColor = NSColor(palette.controlForegroundSecondary)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let cutout = NSColor(palette.cutout)
        badge.backgroundColor = showsBadge ? cutout.withAlphaComponent(cutout.alphaComponent * 0.8).cgColor : nil
        CATransaction.commit()
        let title = item.title ?? "\(childCount) Tabs"
        if titleLabel.stringValue != title { titleLabel.stringValue = title }
        titleLabel.textColor = NSColor(palette.textPrimary)

        let view = interaction
        view.itemID = item.id
        view.title = item.displayTitle
        view.enabled = true
        view.onClick = onClick
        view.onHover = onHover
        view.onDragStart = onDragStart
        view.onDragEnd = onDragEnd
        view.useHoverCoordinator(hoverCoordinator)
        needsLayout = true
    }

    func detach() {
        interaction.useHoverCoordinator(nil)
        interaction.cancelPress()
        removeFromSuperview()
    }

    override func layout() {
        super.layout()
        let bounds = self.bounds
        // SplitCustomInfoRow: HStack(spacing: 6) with 4 pt leading and 8 pt
        // trailing padding: a 24 pt icon box, the title, a spacer.
        let box = CGRect(x: 14 - SidebarRowLayout.horizontalCellInset, y: 0, width: 24, height: bounds.height)
        let glyph = CGRect(x: box.midX - 8, y: box.midY - 8, width: 16, height: 16)
        iconView.frame = glyph
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        badge.frame = showsBadge ? glyph : .zero
        CATransaction.commit()
        let badgeHeight = ceil(Self.badgeFont.ascender - Self.badgeFont.descender + Self.badgeFont.leading)
        badgeLabel.frame = CGRect(x: glyph.minX - 2, y: glyph.midY - badgeHeight / 2, width: glyph.width + 4, height: badgeHeight)
        let titleX = box.maxX + 6
        let trailing = 18 - SidebarRowLayout.horizontalCellInset + 6
        let font = SidebarTypography.nativeTab
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        titleLabel.frame = CGRect(x: titleX - 2, y: (bounds.height - lineHeight) / 2,
                                  width: max(0, bounds.width - titleX - trailing + 4), height: lineHeight)
        interaction.frame = bounds
    }
}
