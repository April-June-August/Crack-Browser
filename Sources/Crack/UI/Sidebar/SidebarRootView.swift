import SwiftUI

/// The whole left column, laid out like Arc: traffic lights + sidebar toggle,
/// nav buttons at the right of the top row, favorites, muted space header,
/// pinned, divider, New Tab and Today items, and the dock at the bottom.
struct SidebarRootView: View {
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(DownloadCenter.self) private var downloads: DownloadCenter?
    @Environment(\.sidebarActions) private var actions
    @State private var sidebarHovered = false
    @State private var homeHover = SidebarHomeHoverState()
    @State private var homeTracking = SidebarHomeHoverTracking()
    @State private var libraryButtonOffset = 0.0
    @State private var sidebarSize = CGSize.zero
    @State private var downloadShelfMask = SidebarDownloadShelfMask()

    var body: some View {
        let pager = SpacePager(store: store, ui: ui)
        let palette = pager.selectedPalette
        let recentDownloads = downloads.map { SidebarDownloadBadges.recentEntries($0, spaces: store.orderedSpaces) } ?? []
        VStack(spacing: 0) {
            SidebarTopBar(palette: palette, hideAddress: ui.spaceCreationSelected, initialLoading: ui.isLoading,
                          sidebarHovered: sidebarHovered)
                .modifier(SidebarMeasureHeaderHeight())
            SidebarSpacePages(position: ui.spacePresentationPosition
                ?? (CGFloat(pager.selectedIndex(in: pager.pages)) + ui.spaceSwipe),
                downloadShelfMask: downloadShelfMask)
            .frame(maxHeight: .infinity, alignment: .top)
            .clipped()
            // Native sidebar stack: pages, media controls, dock.
            // Media container leading/trailing anchors are inset 8pt.
            SidebarMediaControlsView(palette: palette)
                .padding(.horizontal, 8)
            // Arc's list viewport ends 50pt above the window bottom; the dock sits centred in that band.
            SpaceDock(palette: palette, libraryButtonOffset: libraryButtonOffset, homeTracking: homeTracking,
                      containerWidth: sidebarSize.width) { homeHover.apply($0) }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 6)
        }
        // Arc's Home regions are rects in the sidebar container: the dock and
        // flyout regions end at its trailing edge.
        .coordinateSpace(.named(SidebarHomeHoverAnchor.containerSpace))
        .modifier(SidebarHeaderDropBackground {
            // An incognito Space has no Favorites to drop into.
            Group { if !store.isIncognitoWindow { SidebarHeaderFavoritesDropSurface(store: store, ui: ui) } }
        })
        .onGeometryChange(for: CGSize.self) { $0.size } action: { sidebarSize = $0 }
        .overlay(alignment: .bottomLeading) {
            if let downloads, !ui.spaceCreationSelected {
                SidebarDownloadBadges(items: recentDownloads, center: downloads, palette: palette,
                                      sidebarSize: sidebarSize, homeHover: homeHover,
                                      lastLibraryCloseDate: ui.lastLibraryCloseDate,
                                      buttonYOffset: $libraryButtonOffset,
                                      showDownloads: actions.showDownloads,
                                      maskChanged: { downloadShelfMask = $0 },
                                      trackingChanged: { homeTracking = $0 })
            }
        }
        .foregroundStyle(palette.textPrimary)
        .ignoresSafeArea()
        .onHover { sidebarHovered = $0 }
        .onChange(of: store.focusedSpaceID) { _, _ in ui.clearPicks() }
    }

}

/// Row 1 keeps the sidebar toggle beside the traffic lights in both toolbar
/// placements. When the page toolbar is hidden, the navigation buttons move
/// here and the URL pill occupies a second row.
///
/// Toolbar hidden, as in Arc: toggle and ← → ↻ are 32 pt buttons centred 1 pt
/// above the traffic lights, the nav buttons 2 pt apart and 6 pt from the
/// sidebar edge. Developer Mode substitutes a thin reload and an options
/// control. The URL pill spans the sidebar 8 pt in from each side, 36 pt tall,
/// 2 pt under the title area, radius 10, the bare host in 13 pt at 12 pt in.
/// Its accessories (pinned extensions, copy link, site controls) are absent
/// from the AX tree while the sidebar isn't hovered.
///
/// A narrower sidebar changes the header at once, without animation (see
/// SidebarHeaderWidthLayout and SidebarHeaderButtonLayout).
struct SidebarTopBar: View {
    @Environment(KeyBindingRegistry.self) private var bindings
    let palette: SpacePalette
    var hideAddress = false
    let sidebarHovered: Bool
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(\.sidebarActions) private var actions
    @State private var hoverPill = false
    @State private var wideReloadIsLoading: Bool
    @State private var thinReloadIsLoading: Bool
    @State private var widthLayout = SidebarHeaderWidthLayout.regular

    init(palette: SpacePalette, hideAddress: Bool = false, initialLoading: Bool = false,
         sidebarHovered: Bool = false) {
        self.palette = palette
        self.hideAddress = hideAddress
        self.sidebarHovered = sidebarHovered
        _wideReloadIsLoading = State(initialValue: initialLoading)
        _thinReloadIsLoading = State(initialValue: initialLoading)
    }

    var body: some View {
        let toolbarInSidebar = !store.settings.showToolbar
        let loading = ui.isLoading
        let showsNavigation = toolbarInSidebar || developerMode
        let buttons = SidebarHeaderButtonLayout(widthLayout: widthLayout, showsNavigation: showsNavigation)
        VStack(spacing: 0) {
            // The header's width class follows the width the sidebar offers,
            // not the width its buttons need.
            Color.clear
                .frame(height: 0)
                .onGeometryChange(for: SidebarHeaderWidthLayout.self) {
                    SidebarHeaderWidthLayout(width: $0.size.width)
                } action: { layout in
                    // Arc swaps the buttons in layout(), with no transition.
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { widthLayout = layout }
                }
            HStack(spacing: 0) {
                // The traffic lights' room: after the outer 6 pt inset the
                // first button starts at x=77. When the buttons need more width
                // than the sidebar has, this room gives way first, so the
                // buttons keep their 6 pt trailing inset and reach over the
                // traffic lights, as Arc's header does whenever it is short of
                // room. Arc clips its own traffic-light view there; the system
                // traffic lights here stay whole.
                Spacer(minLength: 0)
                    .frame(minWidth: 0, idealWidth: 71, maxWidth: 71)
                    .layoutPriority(1)
                if buttons.showsSidebarToggle {
                    sidebarToggle(buttons)
                        .padding(.trailing, buttons.spacing)
                }
                WindowDragArea(onDoubleClick: actions.titleBarDoubleClick)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if showsNavigation {
                    navButtons(buttons)
                }
            }
            .frame(height: 32)
            .padding(.top, CrackMetrics.titleRowCenter - 17)
            .padding(.bottom, CrackMetrics.titleAreaHeight - CrackMetrics.titleRowCenter - 15)
            .padding(.horizontal, 6)
            if toolbarInSidebar && !hideAddress {
                urlPill
                    .padding(.horizontal, 8)
                    .padding(.top, 2)
            }
        }
        // Native debounces only the wide reload label. The thin label keeps
        // the loading snapshot read when its native control was constructed.
        .task(id: loading) {
            do { try await Task.sleep(for: .milliseconds(300)) }
            catch { return }
            guard !Task.isCancelled else { return }
            wideReloadIsLoading = loading
        }
    }

    private func sidebarToggle(_ buttons: SidebarHeaderButtonLayout) -> some View {
        let title = store.prefs.sidebarVisible ? "Hide sidebar" : "Show sidebar"
        return Button(action: actions.toggleSidebar) {
            Image(systemName: "sidebar.left")
                .font(.system(size: buttons.glyphSize, weight: .medium))
                .frame(width: buttons.buttonSize, height: buttons.buttonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarTranslucentButtonStyle(palette: palette))
        .focusable(false)
        .accessibilityLabel(title)
        .arcTooltip(title, palette: palette, shortcut: bindings.validShortcut(for: "toggleSidebar"))
    }

    private var developerMode: Bool {
        store.headerDeveloperMode(spaceCreationSelected: ui.spaceCreationSelected)
    }

    /// Native getter: developer mode AND devModeReloadState == forceReload.
    private var developerForceReload: Bool {
        developerMode && store.settings.devModeReloadState == .forceReload
    }

    private var reloadGlyph: SidebarNavigationGlyph.Kind {
        if developerForceReload { return .forceReload }
        if ordinaryReloadIsLoading { return .stop }
        return .reload
    }

    private var ordinaryReloadIsLoading: Bool {
        developerMode ? thinReloadIsLoading : wideReloadIsLoading
    }

    /// BrowserNavigationButtons uses the same native _32 labels in the header.
    /// Developer Mode replaces the wide reload target with _32thin plus its
    /// separate 14 pt options control, even while the page toolbar is hidden.
    /// A narrow header has 28 pt back and forward buttons and the More button.
    private func navButtons(_ buttons: SidebarHeaderButtonLayout) -> some View {
        HStack(spacing: 0) {
            navigationButton(.back, help: "Go back", shortcutID: "goBack",
                             enabled: !ui.spaceCreationSelected && ui.canGoBack, buttons: buttons,
                             action: actions.goBack)
                .padding(.trailing, buttons.spacing)
            navigationButton(.forward, help: "Go forward", shortcutID: "goForward",
                             enabled: !ui.spaceCreationSelected && ui.canGoForward, buttons: buttons,
                             action: actions.goForward)
                .padding(.trailing, buttons.spacing)
            if buttons.showsReload {
                // Force reload gets 32 pt width/height constraints and 2 pt custom spacing
                // after it whenever it is visible; the thin reload keeps its 19 pt layout
                // width and the stack's zero spacing before the options arrow.
                navigationButton(reloadGlyph,
                                 help: "Reload this page", shortcutID: "reload",
                                 enabled: !ui.spaceCreationSelected && ui.contentCommands.canReload,
                                 buttons: buttons, width: developerMode && !developerForceReload ? 19 : 32,
                                 action: actions.reload)
                    .padding(.trailing, developerForceReload ? 2 : 0)
                if developerMode {
                    SidebarReloadMenu(mode: store.settings.devModeReloadState, palette: palette,
                                      enabled: !ui.spaceCreationSelected && ui.contentCommands.canReload,
                                      performAction: actions.performAction)
                        .frame(width: 14, height: 32)
                }
            }
            if buttons.showsMore {
                SidebarHeaderMoreButton(palette: palette)
            }
        }
    }

    private func navigationButton(_ kind: SidebarNavigationGlyph.Kind, help: String, shortcutID: String,
                                  enabled: Bool, buttons: SidebarHeaderButtonLayout, width: CGFloat? = nil,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SidebarNavigationButtonLabel(kind: kind, isLoading: ui.isLoading,
                                         ordinaryIsLoading: ordinaryReloadIsLoading, fontSize: buttons.glyphSize)
                .frame(width: width ?? buttons.buttonSize, height: buttons.buttonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarTranslucentButtonStyle(palette: palette))
        .focusable(false)
        .disabled(!enabled)
        .accessibilityLabel(kind == .stop ? "Stop Loading" : help)
        .arcTooltip(help, palette: palette, shortcut: bindings.validShortcut(for: shortcutID))
    }

    private var urlPill: some View {
        // A temporary empty content pane owns the address presentation while
        // the original sidebar item remains selected and keeps its ring.
        let tab = ui.pendingEmptyPaneID == nil ? store.selectedTab : nil
        let url = tab?.tab?.url ?? ""
        let address = URL(string: url)
        let host = address?.host ?? ""
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return HStack(spacing: 0) {
            Button {
                actions.openCommandBar(tab == nil ? .newTab : .editURL)
            } label: {
                HStack(spacing: 5) {
                    if tab == nil, let image = CrackIconResources.glyph(0xe9cc, font: "icomoon", size: 14) {
                        // CommandBarIconView.searchOutline: Feather/icomoon
                        // U+E9CC at 14pt inside the native 22pt iconOnly slot.
                        Image(nsImage: image).renderingMode(.template)
                            .foregroundStyle(palette.addressSearchForeground)
                            .frame(width: 22, height: 22)
                            .accessibilityHidden(true)
                    }
                    Text(tab == nil ? widthLayout.addressPlaceholder : (host.isEmpty ? SuggestionEngine.humanURL(url) : host.replacingOccurrences(of: "www.", with: "")))
                        .font(tab == nil ? SidebarTypography.addressPlaceholder : SidebarTypography.address)
                        .foregroundStyle(tab == nil ? palette.addressPlaceholderForeground : palette.addressForeground)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .transition(.opacity)
                .padding(.leading, tab == nil ? 7 : 12)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false)
            .arcTooltip(url, palette: palette)
            if sidebarHovered && tab != nil {
                pillAccessories(showsSiteControls: address?.scheme != nil)
                    .padding(.trailing, 5)
                    .transition(.opacity)
            }
        }
        .frame(height: 36)
        .background {
            shape.fill(palette.addressBackground(hovered: hoverPill))
                .animation(.easeOut(duration: 0.12), value: hoverPill)
        }
        .contentShape(shape)
        .overlay {
            if tab != nil, let address, !address.absoluteString.isEmpty {
                SidebarURLContextMenu(url: address, actions: SidebarURLMenuActions(
                    copyURL: { actions.performAction("copyURL") },
                    capture: { actions.performAction("capturePage") },
                    captureFullPage: actions.captureFullPage,
                    capturePortrait: { actions.performAction("capturePrettyScreenshot") },
                    showToolbar: ui.splitPaneIDs.isEmpty ? actions.showToolbar : nil,
                    isEnabled: { actions.isCommandEnabled($0, nil) }))
            }
        }
        .onHover { hoverPill = $0 }
        .animation(.easeOut(duration: 0.15), value: sidebarHovered)
    }

    /// Arc's URL-bar accessories: pinned extensions, Copy Link, then Site Control Center.
    private func pillAccessories(showsSiteControls: Bool) -> some View {
        let extensions = ExtensionStore.forProfile(store.focusedProfile.id)
        return HStack(spacing: 1) {
            ForEach(extensions.pinnedIDs, id: \.self) { id in
                if let e = extensions.entries.first(where: { $0.extensionID == id }) {
                    PillImageButton(image: e.icon, key: ToolbarActionKey(extensionID: id, page: store.selectedTabID) { [actions] in
                                        actions.pageBrowser(nil)
                                    },
                                    palette: palette, help: e.name) { actions.runExtension(id) }
                        .disabled(!ui.contentCommands.canOperatePage)
                }
            }
            SidebarIconButton(symbol: "link", palette: palette, size: 28, height: 28,
                              iconSize: 14, weight: .regular) { actions.performAction("copyURL") }
                .accessibilityLabel("Copy URL")
                .disabled(!ui.contentCommands.canCopyURL)
                .arcTooltip("Copy URL", palette: palette, shortcut: bindings.validShortcut(for: "copyURL"))
            if showsSiteControls {
                SidebarIconButton(symbol: "slider.horizontal.2.square", palette: palette,
                                  help: "Site Control Center", size: 28, height: 28,
                                  iconSize: 15, weight: .regular,
                                  templateImage: CrackIconResources.asset("icon-control-center", bundle: "ARC_SiteControlCenter")) {
                    actions.showExtensionsMenu()
                }
                .accessibilityLabel("Site Control Center")
                .disabled(!ui.contentCommands.canOperatePage)
            }
        }
    }
}

extension SidebarStore {
    /// Developer Mode as the sidebar header and its More menu see it: the
    /// selected tab's site has it, and no Space is being created.
    func headerDeveloperMode(spaceCreationSelected: Bool) -> Bool {
        guard let tab = selectedTab?.tab, !spaceCreationSelected else { return false }
        return settings.isDeveloperMode(url: tab.url)
    }
}

/// A pinned extension in the sidebar's URL pill: Arc's toolbar action image
/// at dimension 16 for the window's current page.
private struct PillImageButton: View {
    let image: NSImage?
    let key: ToolbarActionKey?
    let palette: SpacePalette
    var help: String = ""
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            ToolbarActionImageView(fallbackIcon: image, key: key, dimension: 16)
                .frame(width: 28, height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover ? palette.hoverFill : .clear))
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hover = $0 }
        .arcTooltip(help, palette: palette)
    }
}

struct SidebarIconButton: View {
    let symbol: String
    let palette: SpacePalette
    var help: String = ""
    var shortcut: Shortcut? = nil
    var enabled: Bool = true
    var size: CGFloat = 28
    var height: CGFloat? = nil
    var iconSize: CGFloat = 13
    var weight: Font.Weight = .medium
    var tabCloseGlyph: Bool = false
    var templateImage: NSImage? = nil
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Group {
                if tabCloseGlyph {
                    SidebarTabCloseGlyph(isDark: palette.isDark, isDeselect: symbol == "minus")
                } else if let templateImage {
                    Image(nsImage: templateImage).renderingMode(.template)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: iconSize, weight: weight))
                }
            }
                .frame(width: size, height: height ?? min(size, 28))
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hover && enabled ? palette.hoverFill : .clear))
        }
        .buttonStyle(SidebarControlForegroundStyle(palette: palette)).focusable(false)
        .disabled(!enabled)
        .onHover { hover = $0 }
        .arcTooltip(help, palette: palette, shortcut: shortcut)
    }
}

/// Space header, pinned (folders allowed), divider, today, new-tab row.
struct SpaceSectionView: View {
    let space: Space
    let palette: SpacePalette

    /// One picked row of a multi-row drag, in its drag-image form (no drop
    /// dimming), clipped to the row's rounded plate like the pressed row.
    static func groupDragImage(row: SidebarListLayout.Row, size: CGSize, environment: EnvironmentValues,
                               store: SidebarStore, ui: SidebarUIState, actions: SidebarActions,
                               favicons: FaviconCache, bindings: KeyBindingRegistry?,
                               palette: SpacePalette) -> NSImage? {
        guard let item = store.item(row.id) else { return nil }
        let state = ui.rowStates.state(for: item.id)
        let image: NSImage?
        if item.isSplit, let bindings {
            image = SidebarDragImageRenderer.render(
                SplitRow(item: item, depth: 0, palette: palette, section: row.section, rowState: state, isDragImage: true)
                    .environment(store).environment(ui).environment(favicons).environment(bindings)
                    .environment(\.sidebarActions, actions),
                size: size, environment: environment)
        } else if item.isTab {
            image = SidebarDragImageRenderer.render(
                TabRow(item: item, depth: 0, palette: palette, section: row.section, rowState: state,
                       isDragImage: true, dragImageHovered: false)
                    .environment(store).environment(ui).environment(favicons).environment(\.sidebarActions, actions),
                size: size, environment: environment)
        } else if item.isFolder {
            // A picked folder row drags with the group like any outline row.
            image = SidebarDragImageRenderer.render(
                FolderRow(item: item, depth: 0, palette: palette, rowState: state)
                    .environment(store).environment(ui).environment(\.sidebarActions, actions),
                size: size, environment: environment)
        } else {
            image = nil
        }
        return image.map { SidebarDragImageShape(cornerRadius: SidebarRowVisuals.corner,
                                                 visibleHeight: SidebarRowVisuals.height).mask($0) }
    }
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(\.sidebarActions) private var actions
    @Environment(FaviconCache.self) private var favicons
    @Environment(KeyBindingRegistry.self) private var bindings: KeyBindingRegistry?
    @Environment(CommandBarController.self) private var commandBar: CommandBarController?
    @State private var scrolledUnderTop = false
    @State private var rowsBelowBottom = false
    @State private var autoscroller = DragAutoscroller()

    var body: some View {
        let layout = SidebarListLayout.cached(space: space, store: store, draggedItemIDs: ui.sidebarDraggedItemIDs(in: store))
        VStack(alignment: .leading, spacing: 0) {
            if store.isIncognitoWindow {
                // Arc's incognito outline starts right under the address field
                // with its 3 pt top row, then the 37 pt header row (36 + 1 pt
                // intercell spacing), then New Tab. This list's own 3 pt top
                // row follows the header, so the header overlaps it by 2 pt.
                IncognitoSectionHeader(palette: palette)
                    .padding(.horizontal, 10)
                    .padding(.top, 3)
                    .padding(.bottom, -2)
            } else {
                SpaceHeader(space: space, palette: palette)
                    .padding(.horizontal, 10)
                    // SidebarSpaceViewController.requiresTopPadding = !hasTopApps;
                    // its native top constraint is 8pt, or zero with favourites.
                    .padding(.top, store.children(of: space.favoritesContainerID).isEmpty ? 8 : 0)
            }
            SidebarNativeList(layout: layout,
                delegate: SidebarListDropDelegate(space: space, store: store, ui: ui, autoscroller: autoscroller),
                actions: actions,
                reveal: store.sidebarScrollToItemRequest, draggingID: ui.draggingID,
                renamingID: ui.renamingID,
                attention: store.sidebarItemAttentionRequest,
                dropHighlightColor: space.theme.nativeMaxContrastColor,
                overflowIndicator: activeTabOverflow,
                contentKey: String(describing: palette),
                cells: SidebarRowCellProvider(context: SidebarRowCellContext(
                    store: store, ui: ui, actions: actions, favicons: favicons,
                    bindings: bindings, commandBar: commandBar, palette: palette)),
                groupDrag: SidebarNativeGroupDragSource(
                    group: { [store, ui] id in
                        let members = ui.group(for: id, in: store)
                        return members.count > 1 ? (ui.selectionRowID(for: id, in: store), members) : nil
                    },
                    // The same content rect as a dropped row's landing frame
                    // (SidebarListDropView.performDragOperation).
                    contentRect: { row, rect in
                        let indent = CGFloat(row.depth) * CrackMetrics.indent
                        return NSRect(x: rect.minX + SidebarRowLayout.horizontalCellInset + indent, y: rect.minY,
                                      width: max(1, rect.width - 2 * SidebarRowLayout.horizontalCellInset - indent),
                                      height: CrackMetrics.rowHeight)
                    },
                    image: { [store, ui, actions, favicons, bindings, palette] row, size, environment in
                        Self.groupDragImage(row: row, size: size, environment: environment, store: store, ui: ui,
                                            actions: actions, favicons: favicons, bindings: bindings, palette: palette)
                    }),
                content: { entry in
                    AnyView(nativeRow(entry)
                        .environment(store).environment(ui).environment(\.sidebarActions, actions))
                }, decoration: { _ in AnyView(EmptyView()) },
                onViewport: { _, top, bottom in
                    if scrolledUnderTop != top { scrolledUnderTop = top }
                    if rowsBelowBottom != bottom { rowsBelowBottom = bottom }
                })
                .overlay(alignment: .top) { edgeHairline.opacity(scrolledUnderTop ? 1 : 0) }
                .overlay(alignment: .bottom) { edgeHairline.opacity(rowsBelowBottom ? 1 : 0) }
                .animation(.easeInOut(duration: 0.25), value: scrolledUnderTop)
                .animation(.easeInOut(duration: 0.25), value: rowsBelowBottom)
        }
        .onDisappear { autoscroller.stop() }
    }

    private var activeTabOverflow: SidebarNativeList.OverflowIndicator? {
        guard space.id == store.focusedSpaceID, ui.pendingEmptyPaneID == nil,
              let selected = store.selectedTab else { return nil }
        let rowID = store.splitContaining(selected.id)?.id ?? selected.id
        let title = actions.tabDisplayTitle(selected)
        return SidebarNativeList.OverflowIndicator(selectedID: selected.id, rowID: rowID) { direction, interaction in
            AnyView(SidebarOverflowIndicatorView(direction: direction, title: title, palette: palette, interaction: interaction))
        }
    }

    /// The SwiftUI-hosted rows: the Today separator and the New Tab row. Tab,
    /// folder and split rows are AppKit cells (SidebarRowCellProvider).
    @ViewBuilder private func nativeRow(_ entry: SidebarNativeListEntry) -> some View {
        switch entry.id {
        case .separator:
            // The native cell is the 16 pt divider; the outline adds the
            // 1 pt intercell spacing after it.
            Rectangle().fill(palette.separator).frame(height: 1)
                .opacity(store.children(of: space.todayContainerID).isEmpty ? 0 : 1)
                .padding(.horizontal, 10)
                .frame(height: 16)
                .allowsHitTesting(false)
        case .newTab:
            NewTabRow(palette: palette, isFocusedSpace: space.id == store.focusedSpaceID)
                .frame(maxHeight: .infinity, alignment: .top)
        default: Color.clear.allowsHitTesting(false)
        }
    }

    private var edgeHairline: some View {
        Rectangle()
            .fill(palette.isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.05))
            .frame(height: 1)
            .allowsHitTesting(false)
    }

}

/// The header row of an incognito window's sidebar. Arc shows no Space header
/// there; the row is the unpinned section's header. With more than one profile
/// in use it holds the Incognito profile indicator and no title; otherwise its
/// title is "Incognito Tabs". It has no disclosure, menu or drop target, since
/// the Space has no Pinned section and cannot be edited.
struct IncognitoSectionHeader: View {
    let palette: SpacePalette
    @Environment(SidebarStore.self) private var store

    var body: some View {
        HStack(spacing: 0) {
            if store.incognitoShowsProfileIndicator {
                SidebarIncognitoProfileIndicator()
                    .arcTooltip("Incognito tabs", palette: palette)
            } else {
                Text("Incognito Tabs")
                    .font(SidebarTypography.space)
                    .foregroundStyle(palette.sidebarForegroundDarker)
                    .lineLimit(1)
                    .padding(.leading, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 4).padding(.trailing, 2)
        .frame(height: 36)
    }
}

struct SpaceHeader: View {
    let space: Space
    let palette: SpacePalette
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover = false
    @State private var isDragTarget = false
    @State private var hoverMenu = false
    @State private var disclosureInkVisible = false

    private var canCollapse: Bool { store.items[space.pinnedContainerID]?.children.isEmpty == false }
    private var collapsed: Bool { canCollapse && store.isPinnedCollapsed(space.id) }

    private func toggle() {
        // SidebarNativeList applies the native 0.12 s snapshot animation.
        store.togglePinnedCollapsed(space.id)
    }

    var body: some View {
        let icon = space.displayIcon
        let hasIcon = icon != nil
        let showsDisclosure = canCollapse && (hover || collapsed)
        let hasLeadingSlot = hasIcon || showsDisclosure
        let animateDisclosure = !hasIcon && !collapsed && !reduceMotion
        HStack(spacing: 0) {
            ZStack {
                if let icon {
                    SidebarSpaceHeaderIcon(icon: icon, tint: store.focusedSpaceID == space.id
                        ? palette.maxContrast : palette.sidebarForeground)
                        .frame(width: 24, height: 24)
                        .opacity(showsDisclosure ? 0 : 1)
                        .animation(nil, value: showsDisclosure)
                }
                SpaceHeaderChevron(collapsed: collapsed, palette: palette)
                    .opacity((hasIcon ? showsDisclosure : canCollapse && (collapsed || disclosureInkVisible)) ? 1 : 0)
                    .animation(animateDisclosure ? .easeOut(duration: 0.07) : nil, value: disclosureInkVisible)
                    .animation(nil, value: hasIcon && showsDisclosure)
            }
            // Only an iconless title changes its leading reservation. With a
            // custom icon, the icon and disclosure use the same fixed slot.
            .frame(width: 24, height: 24)
            .frame(width: hasLeadingSlot ? 28 : 0, alignment: .leading)
            .accessibilityHidden(true)
            Text(space.title)
                .font(SidebarTypography.space)
                .foregroundStyle(palette.sidebarForegroundDarker)
                .lineLimit(1)
                // Arc's native text field contributes a 2 pt leading inset.
                .padding(.leading, 2)
            Spacer(minLength: 0)
            Image(nsImage: Self.moreImage)
                .renderingMode(.template)
                .foregroundStyle(hoverMenu ? palette.controlForegroundPrimary : palette.controlForegroundTertiary)
                .frame(width: 24, height: 24)
                .opacity(hover ? 1 : 0)
                .frame(width: hover ? 24 : 0, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .padding(.leading, 4).padding(.trailing, 2)
        .frame(height: 36)
        .animation(animateDisclosure ? .easeOut(duration: 0.10) : nil, value: hasLeadingSlot)
        .animation(animateDisclosure ? .easeOut(duration: 0.10) : nil, value: hover)
        .background(RoundedRectangle(cornerRadius: 8).fill(hover ? palette.hoverFill : .clear))
        .background {
            // Arc's section header drag target background: a hidden layer-backed view
            // pinned to the header's edges (zero insets), shown while it is the drag
            // target in sidebar context. Its background is maxContrastColor with alpha
            // 0.5, with no corner radius. Arc insets the hover background 8 pt inside
            // that view; this SwiftUI frame is the hover background, so the drag fill
            // extends 8 pt.
            if isDragTarget {
                Rectangle()
                    .fill(Color(nsColor: SidebarDropFeedbackColor.replacingAlpha(of: NSColor(palette.maxContrast), with: 0.5)))
                    .padding(.horizontal, -8)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            SpaceHeaderInteraction(spaceID: space.id,
                onClick: canCollapse ? toggle : nil,
                onHover: { hover = $0 }, onMenuHover: { hoverMenu = $0 },
                drop: headerDrop)
        }
        .onChange(of: collapsed) { _, collapsed in
            // A collapse can arrive before an iconless hover's timer fires.
            // Reopening under the pointer must keep the already visible ink.
            if collapsed && !hasIcon { disclosureInkVisible = true }
        }
        .task(id: !hasIcon && showsDisclosure) {
            let visible = !hasIcon && showsDisclosure
            if visible && !collapsed && !reduceMotion {
                do { try await Task.sleep(for: .milliseconds(30)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            disclosureInkVisible = visible
        }
    }

    /// Dropping sidebar items on the Space title pins them through the same
    /// commit path as a list drop (Arc WindowAction.acceptTabListDrop).
    private var headerDrop: SpaceHeaderControl.DropHandler {
        SpaceHeaderControl.DropHandler(
            canAccept: { [ui, store] in ui.draggingID.flatMap { store.item($0) } != nil },
            setTarget: { target in if isDragTarget != target { isDragTarget = target } },
            perform: { [ui, store, space] in
                guard let id = ui.draggingID, store.item(id) != nil else { return false }
                // The header drop moves the items: to the top of pinned, or, only while the
                // section is collapsed, to its end.
                let pinned = space.pinnedContainerID
                let index = store.pinnedSectionExpansionState(in: space) == .collapsed
                    ? store.children(of: pinned).count : 0
                let group = ui.group(for: id, in: store)
                var committed: [UUID] = []
                withAnimation(SidebarListDropDelegate.animation) {
                    ui.listDrop = nil
                    committed = store.performSidebarDrag(group, to: pinned, index: index, operation: .move)
                    store.revealDroppedSidebarItems(committed)
                }
                ui.draggingID = nil
                return !committed.isEmpty
            })
    }

    private static let moreImage = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)!
        .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))!
}

/// ChevronView uses two 8×2 round bars with mirrored end pivots.
private struct SpaceHeaderChevron: View {
    let collapsed: Bool
    let palette: SpacePalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The native spring derives stiffness and damping from a 0.30 s
    /// response, 0.60 damping ratio, and the layer's unit mass.
    private static let angularFrequency = 2 * Double.pi / 0.30

    var body: some View {
        ZStack {
            Capsule().frame(width: 8, height: 2)
                .rotationEffect(.degrees(45), anchor: UnitPoint(x: 0.125, y: 0.5))
                .offset(x: -1.5, y: -2)
            Capsule().frame(width: 8, height: 2)
                .rotationEffect(.degrees(-45), anchor: UnitPoint(x: 0.875, y: 0.5))
                .offset(x: 1.5, y: -2)
        }
        .frame(width: 24, height: 24)
        .foregroundStyle(palette.sidebarButtonForeground(enabled: true, pressed: false))
        .rotationEffect(.degrees(collapsed ? -90 : 0))
        .animation(reduceMotion ? nil : .interpolatingSpring(
            stiffness: Self.angularFrequency * Self.angularFrequency,
            damping: 2 * 0.60 * Self.angularFrequency), value: collapsed)
    }
}

struct NewTabRow: View {
    private static let plusImage = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)!
        .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))!

    let palette: SpacePalette
    var isFocusedSpace = true
    @Environment(\.sidebarActions) private var actions
    @Environment(SidebarUIState.self) private var ui
    @Environment(CommandBarController.self) private var commandBar: CommandBarController?
    @State private var hover = false
    var body: some View {
        let commandPlaceholderActive = isFocusedSpace && commandBar?.isNewTabPlaceholderActive == true
        let selected = ui.pendingEmptyPaneID != nil || commandPlaceholderActive
        Button { actions.openCommandBar(.newTab) } label: {
            HStack(spacing: 0) {
                Image(nsImage: Self.plusImage)
                    .renderingMode(.template)
                    .foregroundStyle(selected ? palette.textPrimary : palette.controlForegroundSecondary)
                    .frame(width: SidebarRowLayout.iconContainer)
                Text("New Tab")
                    .font(SidebarTypography.tab)
                    .foregroundStyle(selected ? palette.textPrimary : palette.sidebarForeground)
                    .padding(.leading, SidebarRowLayout.titleGap)
                Spacer(minLength: 0)
            }
            .padding(.leading, SidebarRowLayout.contentLeading)
            .padding(.trailing, 18 - SidebarRowLayout.horizontalCellInset)
            .frame(height: CrackMetrics.rowHeight)
            .background {
                SidebarRowVisuals.background(
                    fill: selected ? palette.tabCurrentFill : hover ? palette.newTabHoverFill : .clear,
                    selectedShadow: selected && !palette.isDark
                )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hover = $0 }
    }
}
