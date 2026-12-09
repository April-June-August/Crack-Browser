import AppKit
import SwiftUI

/// A folder row as a reusable AppKit cell (Arc's ListHeaderCellView). It
/// mirrors FolderRow: the native folder icon, its semibold title or rename
/// field, the 36 pt hover plate, the reveal ring and the drop preview.
@MainActor
final class SidebarFolderCellView: SidebarRowCellView {
    private let hoverPlate = CALayer()
    /// The folder icon's 24 pt container: popover anchor and the leading
    /// hover region's reference (FolderRow.iconAnchor).
    private let iconContainer = SidebarCellIconContainer()
    private let icon = SidebarFolderIconView()
    private let titleLabel = NSTextField(labelWithString: "")
    private var renameField: SidebarCellRenameField?

    private(set) var item: SidebarItem?
    private var state: SidebarRowState?
    private var context: SidebarRowCellContext?
    /// The icon animates only state changes of the bound item, never the
    /// previous item's state into a newly bound one.
    private var iconAnimates = false

    // FolderRow's @State.
    private var hover = false { didSet { if hover != oldValue { setNeedsRender() } } }
    private var leadingHover = false { didSet { if leadingHover != oldValue { setNeedsRender() } } }
    private var iconPopoverShowing = false { didSet { if iconPopoverShowing != oldValue { setNeedsRender() } } }

    private static let titleFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
    /// The native label draws its text two points inside its frame.
    private static let labelInset: CGFloat = 2

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        content.layer?.addSublayer(hoverPlate)
        hoverPlate.cornerRadius = SidebarRowVisuals.corner
        hoverPlate.cornerCurve = .continuous
        iconContainer.addSubview(icon)
        content.addSubview(iconContainer)
        titleLabel.font = Self.titleFont
        titleLabel.textColor = .labelColor
        titleLabel.maximumNumberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        (titleLabel.cell as? NSTextFieldCell)?.usesSingleLineMode = true
        content.addSubview(titleLabel)
        installInteractionOnTop()
        interaction.tooltipIncludesLeading = true
        interaction.ignoredLeadingWidth = 28
        interaction.leadingHoverReferenceView = iconContainer
        interaction.onLeadingHover = { [weak self] in self?.leadingHover = $0 }
        interaction.onHover = { [weak self] in self?.hover = $0 }
        interaction.onLeadingClick = { [weak self] _ in self?.showIconPicker() }
    }

    required init?(coder: NSCoder) { nil }

    private var commands: SidebarFolderCommands? {
        guard let item, let context else { return nil }
        return SidebarFolderCommands(item: item, store: context.store, ui: context.ui, actions: context.actions,
                                     iconAnchor: { [weak self] in self?.iconContainer },
                                     showIconPicker: { [weak self] in self?.showIconPicker() })
    }

    func configure(item: SidebarItem, depth: Int, state: SidebarRowState, context: SidebarRowCellContext,
                   environment: EnvironmentValues, rebinding: Bool) {
        let newItem = rebinding || self.item?.id != item.id
        if newItem, self.item != nil { resetForReuse() }
        beginBinding(environment: environment)
        self.item = item
        self.depth = depth
        self.state = state
        self.context = context
        iconAnimates = !newItem
        renderNow()
        iconAnimates = true
    }

    override func resetForWindowPool() {
        resetForReuse()
        item = nil
        state = nil
        context = nil
        super.resetForWindowPool()
    }

    /// Reuse cancels the cell's subscriptions, removes the leading-region hover
    /// tracker with its hover state false, and removes the chevron's layer
    /// animations. Crack has no chevron; the folder icon's state is applied
    /// without animation on the next configure (a Crack adaptation).
    private func resetForReuse() {
        hover = false
        leadingHover = false
        iconPopoverShowing = false
        renameField?.remove()
        renameField = nil
        setRevealRing(false, color: .clear)
        clearDropPreview()
        interaction.cancelPress()
        // An implicit transition still running toward the previous folder's
        // state would otherwise continue into the new item's model values.
        func removeAnimations(_ layer: CALayer?) {
            guard let layer else { return }
            layer.removeAllAnimations()
            layer.sublayers?.forEach(removeAnimations)
        }
        removeAnimations(icon.layer)
    }

    override func render() {
        guard let item, let state, let context, let commands else { return }
        #if CRACK_SIDEBAR_LAB
        SidebarRowRenderProbe.record(item.id)
        #endif
        let store = context.store
        let ui = context.ui
        let palette = context.palette
        // store.isExpanded / isFullyExpanded / isPeeked, projected per row.
        let expanded = state.expansion != .collapsed
        let editing = state.isRenaming
        let iconState: SidebarFolderIconState = {
            if state.expansion == .expanded || state.drop.isDropInto { return .expanded }
            if state.expansion != .peeked || iconPopoverShowing { return .collapsed }
            return leadingHover ? .peekedOpen : .peekedClosed
        }()
        let glyph = palette.folderColors()
        icon.configure(state: iconState,
                       image: CrackIconResources.nsImage(for: item.customIcon, size: 17),
                       stroke: NSColor(glyph.stroke), backFill: NSColor(glyph.back), frontFill: NSColor(glyph.front),
                       animated: iconAnimates)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // A picked folder row shows the same multi-selection plate as a tab row: Arc's
        // folder cell has the shared selection state view like the other sidebar cells.
        let plate = state.isMultiSelected && state.isInMultiGroup ? palette.tabMultiSelectionFill
            : hover ? palette.hoverFill : .clear
        hoverPlate.backgroundColor = NSColor(plate).cgColor
        CATransaction.commit()

        if editing, let session = ui.renameSession, session.itemID == item.id {
            titleLabel.isHidden = true
            let itemID = item.id
            let isCurrent: () -> Bool = { [weak ui, weak store] in
                guard let ui, let store else { return false }
                return ui.renamingID == itemID && ui.renameSession === session && store.item(itemID)?.isFolder == true
            }
            let onCommit: (String) -> Void = { [weak self] text in self?.commitRename(text) }
            let onCancel: () -> Void = { [weak ui] in ui?.renamingID = nil }
            // ListHeaderCellView projects minContrastColor for an ordinary folder.
            let selection = NSColor(palette.minContrast)
            if let field = renameField, field.session === session {
                field.update(color: NSColor(palette.textPrimary), selectionBackground: selection,
                             isCurrent: isCurrent, onCommit: onCommit, onCancel: onCancel)
            } else {
                renameField?.remove()
                renameField = SidebarCellRenameField(
                    session: session, color: NSColor(palette.textPrimary), font: Self.titleFont,
                    selectionBackground: selection, usesTabTitleStyle: false,
                    isCurrent: isCurrent, onCommit: onCommit, onCancel: onCancel,
                    in: content, below: interaction)
                layoutTitle()
                renameField?.update(color: NSColor(palette.textPrimary), selectionBackground: selection,
                                    isCurrent: isCurrent, onCommit: onCommit, onCancel: onCancel)
            }
        } else {
            renameField?.remove()
            renameField = nil
            titleLabel.isHidden = false
            if titleLabel.stringValue != item.displayTitle { titleLabel.stringValue = item.displayTitle }
            // FolderRow's Text inherits SpaceSectionView's foreground style.
            titleLabel.textColor = NSColor(palette.textPrimary)
        }
        setRevealRing(state.isRevealHighlighted, color: NSColor(palette.maxContrast))

        let view = interaction
        view.itemID = item.id
        view.title = item.displayTitle
        view.enabled = !editing
        view.tooltip = hover && !editing ? SidebarTooltipContent(title: commands.tooltipTitle(), palette: palette) : nil
        view.makeContextMenu = commands.makeContextMenu
        view.onClick = { event in commands.click(event, expanded: expanded) }
        view.onDragStart = commands.dragStarted
        view.onDragEnd = commands.dragEnded
        view.useHoverCoordinator(ui.rowHover)

        applyDropPreview(state: state, isTab: false, item: item, context: context)
        setAccessibilityLabel(item.displayTitle)
        content.needsLayout = true
    }

    override func layoutContent() {
        super.layoutContent()
        let bounds = content.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverPlate.frame = ringFrame(in: bounds)
        CATransaction.commit()
        let side = SidebarRowLayout.iconContainer
        iconContainer.frame = CGRect(x: SidebarRowLayout.contentLeading, y: bounds.midY - side / 2, width: side, height: side)
        icon.frame = CGRect(x: (side - 17) / 2, y: (side - 17) / 2, width: 17, height: 17)
        layoutTitle()
    }

    /// FolderRow's HStack(spacing: 6): icon container, title, Spacer (8 pt
    /// minimum on macOS).
    private func layoutTitle() {
        let bounds = content.bounds
        let x = SidebarRowLayout.contentLeading + SidebarRowLayout.iconContainer + SidebarRowLayout.titleGap
        let available = max(0, bounds.width - x - SidebarRowLayout.titleGap - 8)
        if let field = renameField?.field {
            let height = field.intrinsicContentSize.height
            field.frame = CGRect(x: x, y: (bounds.height - height) / 2, width: available, height: height)
        }
        // The label spans the Text's maximum width; its left-aligned text
        // truncates at the same edge. (A truncating label's intrinsic width
        // is not its full text width.)
        let height = titleLabel.intrinsicContentSize.height
        titleLabel.frame = CGRect(x: x - Self.labelInset, y: (bounds.height - height) / 2,
                                  width: available + 2 * Self.labelInset, height: height)
    }

    private func showIconPicker() {
        commands?.presentIconPicker(onShow: { [weak self] in self?.iconPopoverShowing = true },
                                    onClose: { [weak self] in self?.iconPopoverShowing = false })
    }

    private func commitRename(_ text: String) {
        guard state?.isRenaming == true else { return }
        commands?.commitRename(text)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        setNeedsRender()
    }

    override func accessibilityPerformPress() -> Bool {
        guard let commands, let state else { return false }
        commands.toggleExpanded(expanded: state.expansion != .collapsed)
        return true
    }

    #if CRACK_SIDEBAR_LAB
    var labIconState: SidebarFolderIconState { icon.state }
    var labIsHovered: Bool { hover }
    var labContext: SidebarRowCellContext? { context }
    var labHasRenameFieldOrNil: Bool { renameField != nil }
    var labIconLastStateAnimated: Bool? { icon.labLastStateAnimated }
    var labIconHasAnimations: Bool {
        func animating(_ layer: CALayer?) -> Bool {
            guard let layer else { return false }
            return !(layer.animationKeys() ?? []).isEmpty || (layer.sublayers ?? []).contains(where: animating)
        }
        return animating(icon.layer)
    }
    #endif
}

/// The folder icon's container. Input belongs to the row recognizer above it.
final class SidebarCellIconContainer: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
