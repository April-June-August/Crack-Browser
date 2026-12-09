import SwiftUI

/// Arc's sidebar cell for a split (SplitViewCellView): one row holding the
/// panes side by side, with group or child close controls from the cell state,
/// hairlines between them; the whole row highlights when the split is shown.
struct SplitRow: View {
    enum PresentationContext {
        case sidebar, home
    }

    let item: SidebarItem
    let depth: Int
    let palette: SpacePalette
    let section: SidebarSection
    /// The split's projected sidebar state (see TabRow.rowState). Manage
    /// Spaces previews pass nil and read the window-global state.
    var rowState: SidebarRowState? = nil
    var isDragImage = false
    // Manage Spaces embeds the same cell under SidebarSpaceState.home. That
    // state has no current/presented item; its navigation leaves Home first.
    var presentationContext: PresentationContext = .sidebar
    var onSelect: ((UUID) -> Void)? = nil
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(FaviconCache.self) private var favicons
    @Environment(KeyBindingRegistry.self) private var bindings
    @Environment(\.displayScale) private var displayScale
    @Environment(\.sidebarActions) private var actions
    @State private var menuAnchor: NSView?
    @State private var hoveredChildID: UUID?
    @State private var groupHovered = false
    private var hover: Bool { groupHovered || hoveredChildID != nil }

    private var children: [SidebarItem] { store.children(of: item.id).filter { $0.isTab } }
    private var customLayout: Bool {
        item.title?.isEmpty == false || item.customIcon != nil || (!isDragImage && renaming)
    }
    private var childCloseControls: Bool {
        SidebarSplitCellLayout.usesChildCloseButtons(current: selected, today: section == .today, custom: customLayout)
    }
    private var showsOuterClose: Bool { hover && !childCloseControls }
    private var closeAction: SidebarTabCloseAction { store.sidebarCloseAction(for: item.id) }
    private var renaming: Bool { rowState?.isRenaming ?? (ui.renamingID == item.id) }
    private var revealHighlighted: Bool { rowState?.isRevealHighlighted ?? (ui.revealHighlightedItemID == item.id) }
    /// The window's selected tab when it is one of this split's panes.
    private var selectedChildID: UUID? {
        guard presentationContext == .sidebar else { return nil }
        if let rowState { return rowState.selectedChildID }
        return store.selectedTabID.flatMap { id in children.contains { $0.id == id } ? id : nil }
    }
    private var selected: Bool { selectedChildID != nil }
    /// Arc's SplitViewCellState.isMultiSelected feeds the same shared
    /// CellSelectionStateView as tab cells, so a picked split row takes the
    /// tab multi-selection fill (the current row keeps its own fill).
    private var multiSelected: Bool {
        presentationContext == .sidebar && (rowState?.isMultiSelected ?? ui.multiSelection.contains(item.id))
    }

    private var commands: SidebarSplitCommands {
        SidebarSplitCommands(item: item, section: section, store: store, ui: ui, actions: actions,
                             favicons: favicons, bindings: bindings, anchor: { [menuAnchor] in menuAnchor },
                             onSelect: onSelect)
    }

    enum Metrics {
        static let childHeight: CGFloat = 28
        // Arc's shared selection wrapper insets the full owner by eight. The
        // Crack hosting cell already starts at ten, so expand only its backdrop.
        static let selectionHorizontalInset: CGFloat = 8 - SidebarRowLayout.horizontalCellInset
    }

    var body: some View {
        #if CRACK_SIDEBAR_LAB
        let _ = SidebarRowRenderProbe.record(item.id)
        #endif
        Group {
            if customLayout {
                SplitCustomInfoRow(isDragImage: isDragImage, item: item, palette: palette, section: section, children: children, selected: selected, commands: commands, onHoverChanged: { active in
                    hoveredChildID = active ? children.first?.id : nil
                })
                // Native custom-info frame ends at closeButton.minX.
                .padding(.trailing, showsOuterClose ? SidebarSplitCellLayout.closeSize + SidebarSplitCellLayout.closeTrailingInset : 0)
            } else {
                GeometryReader { geometry in
                    let frames = SidebarSplitCellLayout.childFrames(width: geometry.size.width, count: children.count,
                        hostInset: SidebarRowLayout.horizontalCellInset, outerCloseVisible: showsOuterClose)
                    ZStack(alignment: .topLeading) {
                        ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
                        SplitChildCell(item: child, palette: palette, groupSelected: selected,
                                       focused: selectedChildID == child.id,
                                       showsCloseButton: hover && childCloseControls,
                                       closeAction: closeAction, commands: commands, onHoverChanged: { active in
                            if active { hoveredChildID = child.id }
                            else if hoveredChildID == child.id { hoveredChildID = nil }
                        })
                        .overlay(alignment: .trailing) {
                            if !selected && index + 1 < children.count {
                                Rectangle().fill(palette.splitChildSeparator)
                                    .frame(width: 1 / displayScale, height: 16)
                                    .offset(x: 2 + 0.5 / displayScale)
                                    .allowsHitTesting(false)
                            }
                        }
                        .frame(width: frames[index].width, height: Metrics.childHeight)
                        .offset(x: frames[index].minX, y: (geometry.size.height - Metrics.childHeight) / 2)
                        }
                    }
                }
            }
        }
        .overlay(alignment: .trailing) {
            if showsOuterClose {
                SidebarIconButton(symbol: closeAction == .closeAndKeepPinned ? "minus" : "xmark", palette: palette,
                    help: closeAction == .closeAndKeepPinned ? "Close and Keep Pinned" : "Archive this split view",
                    size: SidebarSplitCellLayout.closeSize, tabCloseGlyph: true) {
                        commands.closeGroup()
                    }
                    .padding(.trailing, SidebarSplitCellLayout.closeTrailingInset - SidebarRowLayout.horizontalCellInset)
            }
        }
        .frame(height: CrackMetrics.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: SidebarRowVisuals.corner, style: .continuous)
                .fill(selected ? palette.selectedFill
                      : (multiSelected ? palette.tabMultiSelectionFill : (hover ? palette.hoverFill : .clear)))
                .frame(height: SidebarRowVisuals.height)
                .shadow(color: selected && !palette.isDark ? .black.opacity(0.06) : .clear, radius: 3, y: 1)
                .padding(.horizontal, Metrics.selectionHorizontalInset)
        )
        .overlay {
            if revealHighlighted {
                SidebarRevealRing(color: palette.maxContrast).frame(height: SidebarRowVisuals.height)
                    .padding(.horizontal, Metrics.selectionHorizontalInset)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onHover { groupHovered = $0 }
        .background(SidebarPopoverAnchor { menuAnchor = $0 })
        .overlay {
            SidebarSplitContextMenu(state: commands.menuState(selectedChildID: selectedChildID),
                                    performAction: commands.performMenuAction)
        }
        .padding(.leading, CGFloat(depth) * CrackMetrics.indent)
        .modifier(SidebarDropPreview(id: item.id, palette: palette, depth: depth, isEnabled: !isDragImage,
                                     state: rowState, kind: .split))
    }
}

/// One pane inside the split row (Arc: SplitViewCellChildItemView).
struct SplitChildCell: View {
    let item: SidebarItem
    let palette: SpacePalette
    let groupSelected: Bool
    let focused: Bool
    let showsCloseButton: Bool
    let closeAction: SidebarTabCloseAction
    let commands: SidebarSplitCommands
    let onHoverChanged: (Bool) -> Void
    @Environment(SidebarUIState.self) private var ui
    @Environment(\.sidebarActions) private var actions
    @State private var hover = false

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                if let indicator = ui.mediaCaptureByTabID[item.id]?.indicator {
                    MediaCaptureDot(indicator: indicator)
                }
                FaviconView(key: item.tab?.iconKey, palette: palette, customIcon: item.customIcon)
                    .frame(width: 24)
            }
            Text(actions.tabDisplayTitle(item))
                .font(SidebarTypography.tab)
                .foregroundStyle(palette.splitChildForeground)
                .lineLimit(1)
                .truncationMode(.tail)
                // Arc uses an NSTextField label here. Its native text cell
                // adds two points inside the frame, after the six-point gap.
                .padding(.horizontal, 2)
                // The idle native field fills the remaining child width.
                // A trailing HStack gap plus spacer would discard eight points.
                .frame(maxWidth: showsCloseButton ? nil : .infinity, alignment: .leading)
            if showsCloseButton { Spacer(minLength: 2) }
            if showsCloseButton {
                SidebarIconButton(symbol: closeAction == .closeAndKeepPinned ? "minus" : "xmark", palette: palette, help: "Close pane", size: 24, tabCloseGlyph: true) {
                    commands.closePane(item.id)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity)
        .frame(height: SplitRow.Metrics.childHeight)
        .background {
            GeometryReader { geometry in
                // Native child CALayer retains its default circular curve;
                // only the surrounding selection uses continuous corners.
                RoundedRectangle(cornerRadius: min(geometry.size.width / 2, 8), style: .circular)
                    .fill(groupSelected ? palette.splitChildBackground : .clear)
            }
        }
        .contentShape(Rectangle())
        .overlay {
            SidebarRowInteraction(itemID: item.id, title: actions.tabDisplayTitle(item), hoverCoordinator: ui.rowHover,
                                  ignoredTrailingWidth: showsCloseButton ? 26 : 0,
                                  dragImageShape: SidebarDragImageShape(cornerRadius: 8,
                                                                      visibleHeight: SplitRow.Metrics.childHeight),
                                  onClick: { event in commands.paneClicked(item.id, event: event) },
                                  onHover: { hover = $0; onHoverChanged($0) },
                                  onDragStart: { commands.paneDragStarted(item.id) },
                                  onDragEnd: { commands.dragEnded() })
        }
        .accessibilityAction { commands.selectPane(item.id) }
        .arcTooltip(item.tab?.url ?? "", palette: palette)
    }
}
