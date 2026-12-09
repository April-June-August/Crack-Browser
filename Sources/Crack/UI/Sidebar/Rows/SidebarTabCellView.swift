import AppKit
import SwiftUI

/// An ordinary tab row as a reusable AppKit cell (Arc's TabCellView). It
/// draws through the same SidebarAppKitTabSurface, recognizer and commands as
/// TabRow, and reads its window state from its SidebarRowState. Drag images
/// still render TabRow(isDragImage:).
@MainActor
final class SidebarTabCellView: SidebarRowCellView {
    private let surface = SidebarAppKitTabSurface()
    private let leading = SidebarCellLeadingControl()
    private var closeButton: SidebarCellCloseButton?
    private var peekBadge: SidebarCellPeekBadge?
    private var developerRing: SidebarDeveloperRingView?
    private var renameField: SidebarCellRenameField?
    private let speakerHitTarget = SidebarSpeakerHitTarget()
    private let titleHitTarget = SidebarTabTitleHitTarget()

    private(set) var item: SidebarItem?
    private var section = SidebarSection.pinned
    private var state: SidebarRowState?
    private var context: SidebarRowCellContext?
    /// Pinned row whose page left its saved URL (TabRow.navigatedAway).
    private var navigatedAway = false
    private var customIconImage: NSImage?

    // TabRow's @State.
    private var hover = false { didSet { if hover != oldValue { setNeedsRender() } } }
    private var resetIconHovered = false { didSet { if resetIconHovered != oldValue { setNeedsRender() } } }
    private var resetIconPressed = false { didSet { if resetIconPressed != oldValue { setNeedsRender() } } }
    private var resetBodyHovered = false { didSet { if resetBodyHovered != oldValue { setNeedsRender() } } }
    private var resetIconModifiers: NSEvent.ModifierFlags = [] {
        didSet { if resetIconModifiers != oldValue { setNeedsRender() } }
    }

    // Geometry inputs from the last render.
    private var layoutAudible = false
    private var layoutShowsClose = false
    private var layoutShowsPeek = false
    private var layoutCaptureAdvance: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        content.addSubview(surface)
        content.addSubview(leading)
        installInteractionOnTop()
        interaction.hoverWhileDisabled = true
        interaction.tooltipIncludesLeading = true
        interaction.pressFeedback = true
        interaction.dragImageShape = SidebarDragImageShape(cornerRadius: SidebarRowVisuals.corner,
                                                           visibleHeight: SidebarRowVisuals.height)
        interaction.ignoredInlineControl = { [weak self] in
            guard let self, self.state?.isAudible == true else { return nil }
            return self.speakerHitTarget.view
        }
        interaction.initialDragImage = { [weak self] size in self?.dragImage(size: size) }
        interaction.onHover = { [weak self] in self?.hover = $0 }
    }

    required init?(coder: NSCoder) { nil }

    private var commands: SidebarTabCommands? {
        guard let item, let context else { return nil }
        return SidebarTabCommands(item: item, section: section, store: context.store, ui: context.ui,
                                  actions: context.actions, anchor: { [weak self] in self })
    }

    func configure(item: SidebarItem, depth: Int, section: SidebarSection, state: SidebarRowState,
                   context: SidebarRowCellContext, environment: EnvironmentValues, rebinding: Bool) {
        if rebinding || (self.item != nil && self.item?.id != item.id) { resetForReuse() }
        beginBinding(environment: environment)
        if self.item?.customIcon != item.customIcon || self.item == nil {
            customIconImage = CrackIconResources.nsImage(for: item.customIcon, size: CrackMetrics.favicon)
        }
        self.item = item
        self.depth = depth
        self.section = section
        self.state = state
        self.context = context
        navigatedAway = Self.navigatedAway(item: item, section: section, state: state)
        renderNow()
    }

    /// Same result as SidebarStore.canResetPinnedTab(item.id): list rows
    /// outside Today are pinned, and the row's item is the current record.
    /// Arc computes the navigated-away display from this window's own
    /// content; a window whose tab's live page is held by another window shows
    /// the saved page without the slash or Back to Pinned URL.
    static func navigatedAway(item: SidebarItem, section: SidebarSection, state: SidebarRowState) -> Bool {
        section != .today && item.tab?.canResetToSavedURL == true && !state.isLiveElsewhere
    }

    override func resetForWindowPool() {
        resetForReuse()
        item = nil
        state = nil
        context = nil
        super.resetForWindowPool()
    }

    /// Reuse re-evaluates hover tracking, clears the hover subtitle and the icon
    /// image, removes AI-rename views, resets the split preview and unhides the
    /// cell. Crack has no AI-rename views; its icon, drop target and selection
    /// state come from the next configure.
    private func resetForReuse() {
        hover = false
        resetIconHovered = false
        resetIconPressed = false
        resetBodyHovered = false
        resetIconModifiers = []
        surface.resetForReuse()
        renameField?.remove()
        renameField = nil
        closeButton?.isHidden = true
        peekBadge?.isHidden = true
        developerRing?.isHidden = true
        setRevealRing(false, color: .clear)
        clearDropPreview()
        interaction.cancelPress()
    }

    override func render() {
        guard let item, let tab = item.tab, let state, let context, let commands else { return }
        #if CRACK_SIDEBAR_LAB
        SidebarRowRenderProbe.record(item.id)
        #endif
        // Reading isLiveElsewhere re-renders this row when another window
        // takes or returns its live page.
        navigatedAway = Self.navigatedAway(item: item, section: section, state: state)
        let store = context.store
        let ui = context.ui
        let palette = context.palette
        let selected = state.isSelected
        let showsActiveFill = selected && context.commandBar?.isNewTabPlaceholderActive != true
        let editing = state.isRenaming
        let audible = state.isAudible
        let capture = state.mediaCapture
        let captureAdvance = capture.indicator == nil ? 0 : SidebarAppKitTabSurface.captureDotAdvance
        let resetHoverAction = navigatedAway && resetIconHovered
            ? SidebarPinnedResetAction(modifiers: resetIconModifiers) : nil
        // ui.group(for:) has one member unless this row is one of several picks.
        let draggingSingleSource = state.isDragging && !state.isInMultiGroup
        let showsCloseButton = resetHoverAction == nil && (hover || draggingSingleSource)
        let peekImage = state.peekBadgeImage
        let trailingButtonWidth: CGFloat = showsCloseButton ? (peekImage == nil ? 28 : 22) : 0
        let trailingButtonOffset: CGFloat = peekImage == nil ? 0 : 6 + SidebarPeekBadgeView.reservedWidth
        // Reading isLoaded re-renders this row alone when its page binding changes.
        _ = state.isLoaded
        let title = context.actions.rowTabDisplayTitle(item)
        let developerMode = ui.rowStates.shared.isDeveloperMode(url: tab.url)
        let displayedIconKey = resetHoverAction == .reset
            ? (tab.customIconKey ?? tab.pinnedFaviconKey ?? FaviconCache.key(for: tab.savedURL))
            : tab.iconKey
        let persistentSubtitle = Self.persistentSubtitle(tab: tab, developerMode: developerMode,
                                                         navigatedAway: navigatedAway)
        let rowFill: Color = {
            if showsActiveFill { return palette.tabCurrentFill }
            if state.isMultiSelected { return palette.tabMultiSelectionFill }
            // A resettable Arc cell has no whole-row hoveredBackgroundColor.
            // Its regional background paints only the icon or the body instead.
            if navigatedAway { return .clear }
            return hover ? palette.hoverFill : .clear
        }()
        let iconRegionJoinsPlate = selected || state.isMultiSelected || state.isDragging
            || state.isRevealHighlighted || state.isVisibleInPane
        let regionalBodyHovered = navigatedAway && resetBodyHovered && !iconRegionJoinsPlate

        surface.apply(SidebarAppKitTabSurface.Model(
            title: title, subtitle: editing ? nil : persistentSubtitle,
            iconKey: displayedIconKey, customIcon: item.customIcon, palette: palette,
            subtitleColor: NSColor(palette.controlForegroundSecondary),
            fill: NSColor(rowFill), selectedShadow: showsActiveFill && !palette.isDark,
            showsSlash: SidebarAppKitTabSurface.showsPinnedSlash(
                navigatedAway: navigatedAway, iconRegionHovered: resetHoverAction != nil,
                bodyRegionHovered: !editing && regionalBodyHovered),
            audible: audible, isMuted: tab.muted,
            speakerHitTarget: speakerHitTarget, speakerAction: commands.toggleMuted,
            showsCloseButton: showsCloseButton, showsPeekBadge: peekImage != nil,
            showsTitle: !editing, titleHitTarget: titleHitTarget,
            resetHoverAction: editing ? nil : resetHoverAction,
            resetIconPressed: !editing && navigatedAway && resetIconPressed,
            iconRegionJoinsPlate: iconRegionJoinsPlate,
            regionalBodyHovered: !editing && regionalBodyHovered,
            captureIndicator: capture.indicator), favicons: context.favicons)

        layoutAudible = audible
        layoutCaptureAdvance = captureAdvance
        layoutShowsClose = showsCloseButton
        layoutShowsPeek = peekImage != nil

        let resetShortcut = navigatedAway && selected ? context.bindings?.validShortcut(for: "resetTab") : nil
        leading.configure(label: navigatedAway ? "Back to Pinned URL" : "Select tab",
                          tooltip: resetShortcut.map { SidebarTooltipContent(title: "Reset Tab", palette: palette, shortcut: $0) })
        leading.onPress = { [navigatedAway] in commands.iconPressed(navigatedAway: navigatedAway) }

        if showsCloseButton {
            let button = closeButton ?? {
                let button = SidebarCellCloseButton()
                content.addSubview(button, positioned: .below, relativeTo: interaction)
                closeButton = button
                return button
            }()
            let closeAction = commands.closeAction
            let group = commands.closeGroup(isInMultiGroup: state.isInMultiGroup)
            let help = group.count > 1 ? "Close \(group.count) Tabs"
                : (closeAction == .closeAndKeepPinned ? "Close and Keep Pinned" : "Close this item")
            button.configure(isDark: palette.isDark, isDeselect: closeAction == .closeAndKeepPinned,
                             hoverFill: NSColor(palette.hoverFill), help: help,
                             tooltip: SidebarTooltipContent(title: help, palette: palette,
                                                            shortcut: context.bindings?.validShortcut(for: "archiveTab")))
            button.onPress = { [weak self] in self?.closePressed() }
            button.isHidden = false
        } else {
            closeButton?.isHidden = true
        }
        if let peekImage {
            let badge = peekBadge ?? {
                let badge = SidebarCellPeekBadge()
                content.addSubview(badge, positioned: .below, relativeTo: interaction)
                peekBadge = badge
                return badge
            }()
            badge.configure(image: peekImage)
            badge.isHidden = false
        } else {
            peekBadge?.isHidden = true
        }

        // Arc's CellSelectionStateView only shows developerTab's ring for the
        // current/content-visible item, independently of multiselection.
        if showsActiveFill && developerMode {
            let ring = developerRing ?? {
                let ring = SidebarDeveloperRingView()
                content.addSubview(ring, positioned: .below, relativeTo: interaction)
                developerRing = ring
                return ring
            }()
            ring.isHidden = false
            ring.needsDisplay = true
        } else {
            developerRing?.isHidden = true
        }
        setRevealRing(state.isRevealHighlighted, color: NSColor(palette.maxContrast))

        if editing, let session = ui.renameSession, session.itemID == item.id {
            let itemID = item.id
            let isCurrent: () -> Bool = { [weak ui, weak store] in
                guard let ui, let store else { return false }
                return ui.renamingID == itemID && ui.renameSession === session && store.item(itemID)?.isTab == true
            }
            let onCommit: (String) -> Void = { [weak self] text in self?.commitRename(text) }
            let onCancel: () -> Void = { [weak ui] in ui?.renamingID = nil }
            let selection = NSColor(showsActiveFill ? palette.textSecondary : palette.minContrast)
            if let field = renameField, field.session === session {
                field.update(color: .labelColor, selectionBackground: selection, isCurrent: isCurrent,
                             onCommit: onCommit, onCancel: onCancel)
            } else {
                renameField?.remove()
                // Below the recognizer, which is disabled while editing.
                renameField = SidebarCellRenameField(
                    session: session, color: .labelColor, font: SidebarTypography.nativeTab,
                    selectionBackground: selection, usesTabTitleStyle: true,
                    isCurrent: isCurrent, onCommit: onCommit, onCancel: onCancel,
                    in: content, below: interaction)
                layoutRenameField()
                renameField?.update(color: .labelColor, selectionBackground: selection, isCurrent: isCurrent,
                                    onCommit: onCommit, onCancel: onCancel)
            }
        } else if let field = renameField {
            field.remove()
            renameField = nil
        }

        configureInteraction(item: item, title: title, editing: editing, selected: selected, palette: palette,
                             capture: capture, captureAdvance: captureAdvance,
                             trailingButtonWidth: trailingButtonWidth, trailingButtonOffset: trailingButtonOffset,
                             commands: commands, ui: ui)
        applyDropPreview(state: state, isTab: true, item: item, context: context)
        setAccessibilityLabel(title)

        content.needsLayout = true
    }

    private func configureInteraction(item: SidebarItem, title: String, editing: Bool, selected: Bool,
                                      palette: SpacePalette, capture: MediaCaptureState,
                                      captureAdvance: CGFloat, trailingButtonWidth: CGFloat,
                                      trailingButtonOffset: CGFloat, commands: SidebarTabCommands,
                                      ui: SidebarUIState) {
        let view = interaction
        view.itemID = item.id
        view.title = title
        view.enabled = !editing
        view.preservesKeyWindowOnClick = selected
        // The icon region stays centered on the favicon, which a capture dot moves right.
        view.ignoredLeadingWidth = navigatedAway ? SidebarRowLayout.pinnedIconRegionWidth + 2 * captureAdvance : 0
        view.leadingVerticalInset = navigatedAway ? (CrackMetrics.rowHeight - SidebarRowVisuals.height) / 2 : 0
        view.tracksLeadingButton = navigatedAway
        view.onLeadingClick = navigatedAway ? { event in commands.resetIconClicked(modifiers: event.modifierFlags) } : nil
        view.allowsControlLeadingClick = navigatedAway
        view.onLeadingHover = navigatedAway ? { [weak self] in self?.resetIconHovered = $0 } : nil
        view.onBodyHover = navigatedAway ? { [weak self] in self?.resetBodyHovered = $0 } : nil
        view.onLeadingModifiersChanged = navigatedAway ? { [weak self] in self?.resetIconModifiers = $0 } : nil
        view.onLeadingPressed = navigatedAway ? { [weak self] in self?.resetIconPressed = $0 } : nil
        // The row's own tooltip explains a capture dot. Arc gives the dot a tooltip of its own.
        view.tooltip = editing ? nil : SidebarTooltipContent(
            title: title, subtitle: capture.explanation ?? (item.title == nil ? "Double-click to rename" : nil),
            palette: palette)
        view.ignoredTrailingWidth = trailingButtonWidth
        view.ignoredTrailingOffset = trailingButtonOffset
        view.icon = customIconImage
        view.titleClick = commands.titleClick(contains: titleHitTarget.contains)
        view.onMouseDown = commands.mouseDown
        view.onPrepareDrag = commands.prepareDrag
        view.makeContextMenu = commands.makeContextMenu
        view.onClick = commands.select
        view.onMiddleClick = commands.middleClicked
        view.onDragStart = commands.dragStarted
        view.onDragEnd = commands.dragEnded
        view.useHoverCoordinator(ui.rowHover)
    }

    /// TabRow.persistentSubtitle.
    static func persistentSubtitle(tab: TabData, developerMode: Bool, navigatedAway: Bool) -> String? {
        // Arc's developer-mode policy precedes the pinned-navigation subtitle.
        // The formatter supplies host[:port], rather than the full page URL.
        if developerMode { return AppSettings.developerModeSubtitle(for: tab.url) }
        guard navigatedAway, let host = URL(string: tab.url)?.host, let saved = URL(string: tab.savedURL)?.host,
              host.replacingOccurrences(of: "www.", with: "") != saved.replacingOccurrences(of: "www.", with: "")
        else { return nil }
        return host.replacingOccurrences(of: "www.", with: "")
    }

    override func layoutContent() {
        super.layoutContent()
        let bounds = content.bounds
        surface.frame = bounds
        leading.frame = CGRect(x: SidebarRowLayout.contentLeading + layoutCaptureAdvance, y: 0,
                               width: SidebarRowLayout.iconContainer, height: bounds.height)
        var trailing = bounds.maxX - 6
        if let peekBadge, !peekBadge.isHidden {
            let width = SidebarPeekBadgeView.width
            peekBadge.frame = CGRect(x: trailing - width, y: bounds.midY - width / 2, width: width, height: width)
            trailing -= width + SidebarPeekBadgeView.spacing
        }
        if let closeButton, !closeButton.isHidden {
            closeButton.frame = CGRect(x: trailing - 22, y: bounds.midY - 11, width: 22, height: 22)
        }
        developerRing?.frame = ringFrame(in: bounds)
        layoutRenameField()
    }

    private func layoutRenameField() {
        renameField?.field.frame = SidebarAppKitTabSurface.titleFrame(
            in: content.bounds, audible: layoutAudible, hasSubtitle: false,
            showsCloseButton: layoutShowsClose, showsPeekBadge: layoutShowsPeek,
            leadingAdvance: layoutCaptureAdvance)
    }

    private func closePressed() {
        guard let commands, let state else { return }
        commands.closeTabs(commands.closeGroup(isInMultiGroup: state.isInMultiGroup), fromHoverButton: true)
    }

    private func commitRename(_ text: String) {
        guard state?.isRenaming == true else { return }
        commands?.commitRename(text)
    }

    private func dragImage(size: CGSize) -> NSImage? {
        guard let item, let state, let context, let current = context.store.item(item.id), current.tab != nil
        else { return nil }
        return SidebarDragImageRenderer.render(
            TabRow(item: current, depth: 0, palette: context.palette, section: section, rowState: state,
                   isDragImage: true, dragImageHovered: hover)
                .environment(context.store).environment(context.ui)
                .environment(\.sidebarActions, context.actions),
            size: size, environment: environment)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        setNeedsRender()
    }

    // MARK: Accessibility (Arc's tab cell overrides only isAccessibilitySelected,
    // returning whether it is the current item).

    override func isAccessibilitySelected() -> Bool { state?.isSelected == true }

    override func accessibilityPerformPress() -> Bool {
        guard let commands, let state else { return false }
        commands.accessibilityPress(commitRename: state.isRenaming ? { [weak self] in
            guard let self, let text = self.context?.ui.renameSession?.finish() else { return }
            self.commitRename(text)
        } : nil)
        return true
    }

    #if CRACK_SIDEBAR_LAB
    /// Lab probes: the drawn surface and the state reuse must reset.
    var labSurface: SidebarAppKitTabSurface { surface }
    var labIsHovered: Bool { hover }
    var labCloseButtonVisible: Bool { closeButton.map { !$0.isHidden } ?? false }
    var labHasRenameField: Bool { renameField != nil }
    var labContext: SidebarRowCellContext? { context }
    var labHasRenameFieldOrNil: Bool { renameField != nil }
    #endif
}
