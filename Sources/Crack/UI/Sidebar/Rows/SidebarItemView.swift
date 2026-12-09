import SwiftUI

enum SidebarSection: Equatable { case favorites, pinned, today }

struct TabRow: View {
    let item: SidebarItem
    let depth: Int
    let palette: SpacePalette
    let section: SidebarSection
    /// This item's projection of the window's global sidebar state. Reading
    /// it instead of the global collections keeps a selection, drop or load
    /// change from re-rendering every mounted row (SidebarRowStateCenter).
    let rowState: SidebarRowState
    var isDragImage = false
    /// Source snapshots retain the actual hovered row's trailing controls.
    /// Destination renderers leave this nil and keep their existing state.
    var dragImageHovered: Bool? = nil
    /// Pinned row whose page left its saved URL in this window.
    /// See SidebarTabCellView.navigatedAway(item:section:state:).
    private var navigatedAway: Bool {
        SidebarTabCellView.navigatedAway(item: item, section: section, state: rowState)
    }
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(KeyBindingRegistry.self) private var bindings: KeyBindingRegistry?
    @Environment(CommandBarController.self) private var commandBar: CommandBarController?
    @Environment(\.sidebarActions) private var actions
    @Environment(\.self) private var environment
    @State private var hover = false
    @State private var closeAnimationAnchor: NSView?
    @State private var speakerHitTarget = SidebarSpeakerHitTarget()
    @State private var titleHitTarget = SidebarTabTitleHitTarget()
    @State private var resetIconHovered = false
    @State private var resetIconPressed = false
    @State private var resetBodyHovered = false
    @State private var resetIconModifiers: NSEvent.ModifierFlags = []

    init(item: SidebarItem, depth: Int, palette: SpacePalette, section: SidebarSection, rowState: SidebarRowState,
         isDragImage: Bool = false, dragImageHovered: Bool? = nil) {
        self.item = item
        self.depth = depth
        self.palette = palette
        self.section = section
        self.rowState = rowState
        self.isDragImage = isDragImage
        self.dragImageHovered = dragImageHovered
    }

    private var tab: TabData { item.tab! }
    private var selected: Bool { rowState.isSelected }
    private var showsActiveFill: Bool { selected && commandBar?.isNewTabPlaceholderActive != true }
    private var commands: SidebarTabCommands {
        SidebarTabCommands(item: item, section: section, store: store, ui: ui, actions: actions,
                           anchor: { [closeAnimationAnchor] in closeAnimationAnchor })
    }
    /// Close acts on every picked tab when this row is one of them.
    private var closeGroup: [UUID] { commands.closeGroup(isInMultiGroup: rowState.isInMultiGroup) }
    private var editing: Bool { !isDragImage && rowState.isRenaming }
    private var audible: Bool { rowState.isAudible }
    private var captureAdvance: CGFloat {
        rowState.mediaCapture.indicator == nil ? 0 : SidebarAppKitTabSurface.captureDotAdvance
    }
    private var showsCloseButton: Bool {
        guard resetHoverAction == nil else { return false }
        // ui.group(for:) has one member unless this row is one of several picks.
        let draggingSingleSource = rowState.isDragging && !rowState.isInMultiGroup
        return dragImageHovered ?? (hover || draggingSingleSource)
    }
    private var peekBadgeImage: NSImage? { rowState.peekBadgeImage }
    private var trailingButtonWidth: CGFloat { showsCloseButton ? (peekBadgeImage == nil ? 28 : 22) : 0 }
    private var trailingButtonOffset: CGFloat {
        peekBadgeImage == nil ? 0 : 6 + SidebarPeekBadgeView.reservedWidth
    }
    private var pinned: Bool { section != .today }
    /// The row's title, live from its bound page when it has one. Reading
    /// isLoaded re-renders this row alone when its page binding changes.
    private var title: String {
        _ = rowState.isLoaded
        return actions.rowTabDisplayTitle(item)
    }
    private var developerMode: Bool { ui.rowStates.shared.isDeveloperMode(url: tab.url) }
    private var resetHoverAction: SidebarPinnedResetAction? {
        navigatedAway && resetIconHovered ? SidebarPinnedResetAction(modifiers: resetIconModifiers) : nil
    }
    private var displayedIconKey: String? {
        resetHoverAction == .reset
            ? (tab.customIconKey ?? tab.pinnedFaviconKey ?? FaviconCache.key(for: tab.savedURL))
            : tab.iconKey
    }
    private var closeAction: SidebarTabCloseAction { commands.closeAction }
    /// Arc shows the host under a pinned tab only when it has left the pinned
    /// site (navigating within the same host shows nothing).
    private var persistentSubtitle: String? {
        // Arc's developer-mode policy precedes the pinned-navigation subtitle.
        // The formatter supplies host[:port], rather than the full page URL.
        if developerMode {
            return AppSettings.developerModeSubtitle(for: tab.url)
        }
        guard navigatedAway, let host = URL(string: tab.url)?.host, let saved = URL(string: tab.savedURL)?.host,
              host.replacingOccurrences(of: "www.", with: "") != saved.replacingOccurrences(of: "www.", with: "") else { return nil }
        return host.replacingOccurrences(of: "www.", with: "")
    }
    private var subtitle: String? { resetHoverAction?.label ?? persistentSubtitle }
    private var hoverSubtitleColor: Color { Color(nsColor: NSColor(palette.textPrimary).withAlphaComponent(0.5)) }

    private var rowFill: Color {
        if showsActiveFill { return palette.tabCurrentFill }
        if rowState.isMultiSelected { return palette.tabMultiSelectionFill }
        // A resettable Arc cell has no whole-row hoveredBackgroundColor.
        // Its regional background paints only the icon or the body instead.
        if navigatedAway { return .clear }
        return hover ? palette.hoverFill : .clear
    }
    private var iconRegionJoinsPlate: Bool {
        selected || rowState.isMultiSelected || rowState.isDragging
            || rowState.isRevealHighlighted || rowState.isVisibleInPane
    }
    private var regionalBodyHovered: Bool {
        navigatedAway && resetBodyHovered && !iconRegionJoinsPlate
    }
    private var showsPinnedSlash: Bool {
        SidebarAppKitTabSurface.showsPinnedSlash(navigatedAway: navigatedAway,
            iconRegionHovered: resetHoverAction != nil, bodyRegionHovered: !editing && regionalBodyHovered)
    }

    var body: some View {
        #if CRACK_SIDEBAR_LAB
        let _ = SidebarRowRenderProbe.record(item.id)
        #endif
        Group {
            if !isDragImage {
                appKitContent
            } else {
                swiftUIContent
            }
        }
        .frame(height: CrackMetrics.rowHeight)
        .overlay {
            // Arc's CellSelectionStateView only shows developerTab's ring for
            // the current/content-visible item, independently of multiselection.
            if showsActiveFill && developerMode {
                SidebarDeveloperRing().frame(height: SidebarRowVisuals.height)
                    .allowsHitTesting(false)
            }
        }
        .background(SidebarPopoverAnchor { closeAnimationAnchor = $0 })
        .overlay {
            if rowState.isRevealHighlighted {
                SidebarRevealRing(color: palette.maxContrast).frame(height: SidebarRowVisuals.height)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .overlay {
            SidebarRowInteraction(itemID: item.id, title: title, hoverCoordinator: ui.rowHover,
                                  enabled: !editing,
                                  hoverWhileDisabled: true,
                                  preservesKeyWindowOnClick: selected,
                                  ignoredLeadingWidth: navigatedAway ? SidebarRowLayout.pinnedIconRegionWidth : 0,
                                  leadingVerticalInset: navigatedAway ? (CrackMetrics.rowHeight - SidebarRowVisuals.height) / 2 : 0,
                                  tracksLeadingButton: navigatedAway,
                                  onLeadingClick: navigatedAway ? { [commands] event in
                                      commands.resetIconClicked(modifiers: event.modifierFlags)
                                  } : nil,
                                  allowsControlLeadingClick: navigatedAway,
                                  onLeadingHover: navigatedAway ? { resetIconHovered = $0 } : nil,
                                  onBodyHover: navigatedAway ? { resetBodyHovered = $0 } : nil,
                                  onLeadingModifiersChanged: navigatedAway ? { resetIconModifiers = $0 } : nil,
                                  onLeadingPressed: navigatedAway ? { resetIconPressed = $0 } : nil,
                                  ignoredInlineControl: { audible ? speakerHitTarget.view : nil },
                                  tooltip: editing ? nil : SidebarTooltipContent(title: title,
                                                                                 subtitle: item.title == nil ? "Double-click to rename" : nil,
                                                                                 palette: palette),
                                  tooltipIncludesLeading: true,
                                  ignoredTrailingWidth: trailingButtonWidth,
                                  ignoredTrailingOffset: trailingButtonOffset,
                                  icon: CrackIconResources.nsImage(for: item.customIcon, size: CrackMetrics.favicon),
                                  dragImageShape: SidebarDragImageShape(cornerRadius: SidebarRowVisuals.corner,
                                                                      visibleHeight: SidebarRowVisuals.height),
                                  initialDragImage: initialDragImage,
                                  pressFeedback: true,
                                  titleClick: commands.titleClick(contains: titleHitTarget.contains),
                                  onMouseDown: commands.mouseDown,
                                  onPrepareDrag: commands.prepareDrag,
                                  makeContextMenu: commands.makeContextMenu,
                                  onClick: commands.select,
                                  onHover: { hover = $0 },
                                  onDragStart: commands.dragStarted,
                                  onDragEnd: commands.dragEnded)
        }
        .accessibilityAction {
            if editing { commitRename() }
            ui.clearPicks(anchor: item.id)
            store.selectTab(item.id)
        }
        .padding(.leading, CGFloat(depth) * CrackMetrics.indent)
        .modifier(SidebarDropPreview(id: item.id, palette: palette, depth: depth, isEnabled: !isDragImage,
                                     state: rowState, kind: .tab))
    }

    private var swiftUIContent: some View {
        HStack(spacing: 0) {
            HStack(spacing: SidebarRowLayout.titleGap) {
                iconButton {
                    FaviconView(key: displayedIconKey, palette: palette, customIcon: item.customIcon)
                        .overlay(alignment: .trailing) {
                            if showsPinnedSlash { SidebarPinnedSlash(isDark: palette.isDark).offset(x: 8).allowsHitTesting(false) }
                        }
                }
                HStack(spacing: 0) {
                    // Native bodyStack sorts speaker key 1 before title key 2;
                    // the favicon is in the separate preceding icon container.
                    speakerButton
                    .frame(width: audible ? 24 : 0, height: 24)
                    .clipped()
                    .allowsHitTesting(audible)
                    .accessibilityHidden(!audible)
                    .padding(.trailing, audible ? 2 : 0)
                    .animation(.easeInOut(duration: 0.18), value: audible)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(SidebarTypography.tab)
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let subtitle {
                            // The persistent subtitle uses ForegroundSecondary, independent of selection
                            // and window activity.
                            Text(subtitle).font(SidebarTypography.subtitle)
                                .foregroundStyle(resetHoverAction == nil || persistentSubtitle != nil ? palette.controlForegroundSecondary : hoverSubtitleColor)
                                .lineLimit(1)
                                .transition(.opacity.combined(with: .offset(y: 7)))
                        }
                    }
                    // Arc's hover subtitle uses paired opacity/translation
                    // CABasicAnimations: 0.1 s, easeInEaseOut, 7-point offset.
                    .animation(.easeInOut(duration: 0.1), value: resetHoverAction != nil)
                }
            }
            .padding(.trailing, 11)
            Spacer(minLength: 4)
            trailingControls
                .padding(.leading, showsCloseButton ? 11 : (peekBadgeImage == nil ? 0 : SidebarPeekBadgeView.spacing))
        }
        .padding(.leading, SidebarRowLayout.contentLeading)
        .padding(.trailing, 6)
        .frame(height: CrackMetrics.rowHeight)
        .background(SidebarRowVisuals.background(fill: rowFill, selectedShadow: showsActiveFill && !palette.isDark))
    }

    private var appKitContent: some View {
        SidebarAppKitTabRendering(
            title: title, subtitle: editing ? nil : persistentSubtitle,
            iconKey: displayedIconKey, customIcon: item.customIcon, palette: palette,
            subtitleColor: palette.controlForegroundSecondary,
            fill: rowFill, selectedShadow: showsActiveFill && !palette.isDark,
            showsSlash: showsPinnedSlash, audible: audible, isMuted: tab.muted,
            speakerHitTarget: speakerHitTarget, speakerAction: toggleMuted,
            showsCloseButton: showsCloseButton,
            showsPeekBadge: peekBadgeImage != nil, showsTitle: !editing, titleHitTarget: titleHitTarget,
            resetHoverAction: editing ? nil : resetHoverAction,
            resetIconPressed: !editing && navigatedAway && resetIconPressed,
            iconRegionJoinsPlate: iconRegionJoinsPlate,
            regionalBodyHovered: !editing && regionalBodyHovered,
            captureIndicator: rowState.mediaCapture.indicator
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if editing, let session = ui.renameSession, session.itemID == item.id {
                GeometryReader { geometry in
                    let frame = SidebarAppKitTabSurface.titleFrame(in: CGRect(origin: .zero, size: geometry.size),
                        audible: audible, hasSubtitle: false,
                        showsCloseButton: showsCloseButton, showsPeekBadge: peekBadgeImage != nil,
                        leadingAdvance: captureAdvance)
                    SidebarTabRenameField(session: session, color: .labelColor,
                        isCurrent: { ui.renamingID == item.id && ui.renameSession === session && store.item(item.id)?.isTab == true },
                        onCommit: { commitRename($0) }, onCancel: { ui.renamingID = nil },
                        font: SidebarTypography.nativeTab,
                        selectionBackground: NSColor(showsActiveFill ? palette.textSecondary : palette.minContrast),
                        usesTabTitleStyle: true)
                        .id(session.id)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: geometry.size.height - frame.midY)
                }
            }
        }
        .overlay(alignment: .leading) {
            iconButton {
                Color.clear.contentShape(Rectangle())
                    .accessibilityLabel(navigatedAway ? "Back to Pinned URL" : "Select tab")
            }
            .padding(.leading, SidebarRowLayout.contentLeading + captureAdvance)
        }
        .overlay(alignment: .trailing) {
            trailingControls.padding(.trailing, 6)
        }
    }

    private var trailingControls: some View {
        HStack(spacing: SidebarPeekBadgeView.spacing) {
            if showsCloseButton { closeButton }
            if let peekBadgeImage { SidebarPeekBadgeView(image: peekBadgeImage) }
        }
    }

    private func iconButton<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Button { [commands, navigatedAway] in
            commands.iconPressed(navigatedAway: navigatedAway)
        } label: {
            label().frame(width: SidebarRowLayout.iconContainer, height: CrackMetrics.rowHeight)
        }
        .buttonStyle(.plain).focusable(false)
        .arcTooltip(navigatedAway && selected && bindings?.validShortcut(for: "resetTab") != nil ? "Reset Tab" : "",
                    palette: palette, shortcut: bindings?.validShortcut(for: "resetTab"))
    }

    private var speakerButton: some View {
        SidebarSpeakerButton(isMuted: tab.muted, palette: palette, hitTarget: speakerHitTarget, action: toggleMuted)
    }

    private func toggleMuted() { commands.toggleMuted() }

    private var closeButton: some View {
        SidebarIconButton(symbol: closeAction == .closeAndKeepPinned ? "minus" : "xmark", palette: palette,
                          help: closeGroup.count > 1 ? "Close \(closeGroup.count) Tabs" : (closeAction == .closeAndKeepPinned ? "Close and Keep Pinned" : "Close this item"),
                          shortcut: bindings?.validShortcut(for: "archiveTab"),
                          size: 22, tabCloseGlyph: true) {
            commands.closeTabs(closeGroup, fromHoverButton: true)
        }
    }

    private func initialDragImage(_ size: CGSize) -> NSImage? {
        guard let current = store.item(item.id), current.tab != nil else { return nil }
        return SidebarDragImageRenderer.render(
            TabRow(item: current, depth: 0, palette: palette, section: section, rowState: rowState,
                   isDragImage: true, dragImageHovered: hover)
                .environment(store).environment(ui),
            size: size, environment: environment)
    }

    private func commitRename() {
        guard editing, let text = ui.renameSession?.finish() else { return }
        commitRename(text)
    }

    private func commitRename(_ text: String) {
        guard editing else { return }
        commands.commitRename(text)
    }
}

struct FolderRow: View {
    let item: SidebarItem
    let depth: Int
    let palette: SpacePalette
    /// See TabRow.rowState.
    let rowState: SidebarRowState
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(\.sidebarActions) private var actions
    @State private var hover = false
    @State private var leadingHover = false
    @State private var iconPopoverShowing = false
    @State private var iconAnchor: NSView?

    // store.isExpanded / isFullyExpanded / isPeeked, projected per row.
    private var expanded: Bool { rowState.expansion != .collapsed }
    private var editing: Bool { rowState.isRenaming }
    private var iconState: SidebarFolderIconState {
        if rowState.expansion == .expanded || rowState.drop.isDropInto { return .expanded }
        if rowState.expansion != .peeked || iconPopoverShowing { return .collapsed }
        return leadingHover ? .peekedOpen : .peekedClosed
    }

    var body: some View {
        #if CRACK_SIDEBAR_LAB
        let _ = SidebarRowRenderProbe.record(item.id)
        #endif
        let glyph = palette.folderColors()
        HStack(spacing: SidebarRowLayout.titleGap) {
            CrackFolderIcon(icon: item.customIcon, expanded: expanded, state: iconState, tint: glyph.stroke, fill: glyph.front, backFill: glyph.back)
                .frame(width: SidebarRowLayout.iconContainer, height: SidebarRowLayout.iconContainer)
                .background(SidebarPopoverAnchor { iconAnchor = $0 })
            if editing, let session = ui.renameSession, session.itemID == item.id {
                SidebarTabRenameField(session: session, color: NSColor(palette.textPrimary),
                    isCurrent: { ui.renamingID == item.id && ui.renameSession === session && store.item(item.id)?.isFolder == true },
                    onCommit: { commitRename($0) }, onCancel: { ui.renamingID = nil },
                    // ListHeaderCellView projects minContrastColor for an ordinary folder.
                    font: .systemFont(ofSize: 14, weight: .semibold), selectionBackground: NSColor(palette.minContrast))
                    .id(session.id)
            } else {
                Text(item.displayTitle)
                    .font(SidebarTypography.folder)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.leading, SidebarRowLayout.contentLeading)
        .frame(height: CrackMetrics.rowHeight)
        .background(RoundedRectangle(cornerRadius: SidebarRowVisuals.corner, style: .continuous).fill(hover ? palette.hoverFill : .clear).frame(height: SidebarRowVisuals.height))
        .overlay {
            if rowState.isRevealHighlighted {
                SidebarRevealRing(color: palette.maxContrast).frame(height: SidebarRowVisuals.height)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .overlay {
            SidebarRowInteraction(itemID: item.id, title: item.displayTitle, hoverCoordinator: ui.rowHover, enabled: !editing,
                                  ignoredLeadingWidth: 28, onLeadingClick: { _ in showIconPicker() },
                                  onLeadingHover: { leadingHover = $0 },
                                  leadingHoverReferenceView: iconAnchor,
                                  tooltip: hover && !editing ? SidebarTooltipContent(
                                    title: "\(item.displayTitle) (\(store.tabs(under: item.id).count))",
                                    palette: palette) : nil,
                                  tooltipIncludesLeading: true,
                                  makeContextMenu: makeContextMenu,
                                  onClick: { event in
                commands.click(event, expanded: expanded)
            }, onHover: { hover = $0 },
                                  onDragStart: { ui.dragSourceSpaceID = store.focusedSpaceID; ui.draggingID = item.id },
                                  onDragEnd: { ui.draggingID = nil; ui.listDrop = nil })
        }
        .accessibilityAction {
            store.setExpanded(item.id, !expanded)
        }
        .padding(.leading, CGFloat(depth) * CrackMetrics.indent)
        .modifier(SidebarDropPreview(id: item.id, palette: palette, state: rowState, kind: .folder))
    }

    private var commands: SidebarFolderCommands {
        SidebarFolderCommands(item: item, store: store, ui: ui, actions: actions,
                              iconAnchor: { [iconAnchor] in iconAnchor }, showIconPicker: showIconPicker)
    }

    private func makeContextMenu() -> NSMenu? { commands.makeContextMenu() }

    private func showIconPicker() {
        SidebarFolderCommands(item: item, store: store, ui: ui, actions: actions,
                              iconAnchor: { [iconAnchor] in iconAnchor }, showIconPicker: {})
            .presentIconPicker(onShow: { iconPopoverShowing = true }, onClose: { iconPopoverShowing = false })
    }

    private func commitRename(_ text: String) {
        guard editing else { return }
        commands.commitRename(text)
    }
}
