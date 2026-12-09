import SwiftUI
import UniformTypeIdentifiers

/// Arc's profile-shared AppTray items section. The layout owns the native
/// collection insets; callers pass its full width without another 8pt inset.
struct FavoritesGrid: View {
    let space: Space
    let palette: SpacePalette
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(\.self) private var environment

    var body: some View {
        let favorites = store.children(of: space.favoritesContainerID)
        let preview = matchingPreview(ui.favoriteDrop)
        let nearHeader = ui.headerFavoritesNear?.matches(spaceID: space.id, containerID: space.favoritesContainerID) == true
        let guideDismissed = store.isFavoritesGuideDismissed(for: space.profileID)
        let sources = sourceIndices(favorites, preview: preview)
        let hidden = preview?.operation == .move ? sources : []
        let indices = Dictionary(uniqueKeysWithValues: favorites.enumerated().map { ($0.element.id, $0.offset) })
        ZStack(alignment: .top) {
            if favorites.isEmpty, !guideDismissed || preview != nil || nearHeader {
                FavoritesEmptyStateView(maxContrast: palette.maxContrast, minContrast: palette.minContrast,
                    backgroundExtra: palette.backgroundExtra, textPrimary: palette.textPrimary,
                    innerUsesBackgroundExtra: !palette.isDark, isDraggingOver: preview != nil,
                    onDismiss: guideDismissed ? nil : { store.dismissFavoritesGuide(for: space.profileID) })
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                FavoritesCollectionLayout(itemCount: favorites.count, proposedDropIndex: preview?.dropIndex,
                    sourceIndices: sources, operationIsCopy: preview?.operation == .copy) {
                    ForEach(favorites) { item in
                        FavoriteCell(item: item, space: space, palette: palette,
                            hiddenForDrag: indices[item.id].map { hidden.contains($0) } ?? false)
                            .layoutValue(key: FavoriteOriginalIndex.self, value: indices[item.id] ?? -1)
                    }
                }
            }
        }
        .overlay {
            SidebarFavoritesDropSurface(space: space, store: store, ui: ui,
                geometry: dropGeometry, image: favoriteDragImage)
        }
    }

    private func matchingPreview(_ preview: SidebarFavoritesDropState?) -> SidebarFavoritesDropState? {
        guard let preview, preview.spaceID == space.id,
              preview.containerID == space.favoritesContainerID else { return nil }
        return preview
    }

    private func sourceIndices(_ items: [SidebarItem], preview: SidebarFavoritesDropState?) -> Set<Int> {
        guard let preview, preview.sourceIsFavorites else { return [] }
        let ids = Set(preview.sourceIDs)
        return Set(items.enumerated().compactMap { ids.contains($0.element.id) ? $0.offset : nil })
    }

    /// Re-read after commit as well as during hover; the native landing callback
    /// may run before SwiftUI has rebuilt this view's captured item array.
    private func dropGeometry(_ size: CGSize, _ value: SidebarFavoritesDropState?) -> SidebarFavoritesDropGeometry {
        guard let currentSpace = store.space(space.id) else { return SidebarFavoritesDropGeometry() }
        let items = store.children(of: currentSpace.favoritesContainerID)
        let preview = matchingPreview(value)
        guard let plan = FavoritesLayoutPlan(collectionWidth: size.width, itemCount: items.count,
            proposedDropIndex: preview?.dropIndex, sourceIndices: sourceIndices(items, preview: preview),
            operationIsCopy: preview?.operation == .copy) else {
            return SidebarFavoritesDropGeometry(endInsertionIndex: items.count)
        }
        var result = SidebarFavoritesDropGeometry(dropTargets: plan.dropTargets,
            dropGapFrame: plan.dropGapFrame, endInsertionIndex: items.count)
        for (index, item) in items.enumerated() { result.itemFrames[item.id] = plan.itemFrames[index] }
        return result
    }

    private func favoriteDragImage(_ id: UUID, _ size: CGSize) -> NSImage? {
        guard let item = store.item(id) else { return nil }
        return SidebarDragImageRenderer.render(FavoriteTileContent(item: item, palette: palette,
            selected: store.selectedTabID(in: space.id) == id,
            developerMode: item.isTab && item.tab.map { store.settings.isDeveloperMode(url: $0.url) } == true,
            revealHighlighted: ui.revealHighlightedItemID == id, visualMode: .snapshot), size: size, environment: environment)
    }
}

private struct FavoriteRevealOutline: Shape {
    func path(in rect: CGRect) -> Path {
        Path(roundedRect: rect.insetBy(dx: 1, dy: 1),
             cornerSize: CGSize(width: 11, height: 11), style: .continuous)
    }
}

/// Shared visible tile content, reused for the destination's independent
/// snapshot. Interaction and drag/landing opacity are deliberately outside it.
private struct FavoriteTileContent: View {
    let item: SidebarItem
    let palette: SpacePalette
    let selected: Bool
    var highlighted = false
    var developerMode = false
    var revealHighlighted = false
    var visualMode = FavoriteVisualEffectMode.live
    var captureIndicator: MediaCaptureIndicator? = nil
    @Environment(FaviconCache.self) private var favicons
    private var tileColor: String? { item.tab?.tileColor }
    private var tileIsDark: Bool { tileColor.flatMap(HexColor.luminance).map { $0 < 0.5 } ?? palette.isDark }

    var body: some View {
        let icon = item.isTab ? FavoriteIconSourceResolver.resolve(item: item, favicons: favicons) : nil
        ZStack {
            if item.isTab {
                // Explicit picked colors remain a Crack-specific base.
                if let tileColor {
                    RoundedRectangle(cornerRadius: FavoritesLayoutMetrics.cornerRadius, style: .continuous)
                        .fill(Color(hex: tileColor))
                }
                FavoriteTileVisualEffect(itemID: item.id, image: icon?.image, sourceKey: icon?.sourceKey,
                    selected: selected, hovered: highlighted, mode: visualMode)
            } else if let tileColor {
                // A picked color keeps its hue in every state; highlighted and selection shade it.
                RoundedRectangle(cornerRadius: FavoritesLayoutMetrics.cornerRadius, style: .continuous).fill(Color(hex: tileColor))
                if selected || highlighted {
                    RoundedRectangle(cornerRadius: FavoritesLayoutMetrics.cornerRadius, style: .continuous).fill(tileIsDark ? Color.white.opacity(0.12) : Color.black.opacity(0.07))
                }
            } else {
                RoundedRectangle(cornerRadius: FavoritesLayoutMetrics.cornerRadius, style: .continuous)
                    .fill(selected ? (palette.isDark ? Color.white.opacity(0.13) : Color.white.opacity(0.38))
                          : (highlighted ? (palette.isDark ? Color.white.opacity(0.15) : Color.black.opacity(0.09)) : palette.pillFill))
            }
            if selected && !item.isTab {
                RoundedRectangle(cornerRadius: FavoritesLayoutMetrics.cornerRadius, style: .continuous)
                    .strokeBorder(tileIsDark ? Color.white.opacity(0.14) : Color.black.opacity(0.17), lineWidth: 2)
            }
            if revealHighlighted {
                // AppTray uses a 2 pt stroke on an inset-1, radius-11 path.
                FavoriteRevealOutline().stroke(palette.maxContrast, lineWidth: 2).allowsHitTesting(false)
            } else if FavoriteDeveloperRingPredicate.shouldShow(isSelected: selected,
                isDeveloperTab: developerMode, isRevealHighlighted: revealHighlighted) {
                FavoriteDeveloperRing().allowsHitTesting(false)
            }
            if !item.isTab {
                // Multi-child/group icon and selection semantics are outside the ordinary-tab
                // visual-effect path.
                FaviconView(key: item.tab?.iconKey, palette: palette, size: 20, onDark: tileIsDark, customIcon: item.customIcon)
            }
        }
        .frame(height: FavoritesLayoutMetrics.tileHeight)
        // The dot sits in a corner of the tile, 6 points inside it.
        .overlay(alignment: .topTrailing) {
            if let captureIndicator {
                MediaCaptureDot(indicator: captureIndicator, metrics: .favorite).padding(6)
            }
        }
        .background { FavoriteTileShadow().allowsHitTesting(false) }
    }
}

struct FavoriteCell: View {
    let item: SidebarItem
    let space: Space
    let palette: SpacePalette
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(FaviconCache.self) private var favicons
    @Environment(\.sidebarActions) private var actions
    @State private var hover = false
    @Environment(\.self) private var environment
    var hiddenForDrag = false

    private var selected: Bool { store.selectedTabID(in: space.id) == item.id }
    private var tileColor: String? { item.tab?.tileColor }
    var body: some View {
        // Arc's favorite also lights up while its tab is being captured; Crack has no such state.
        let capture = ui.mediaCaptureByTabID[item.id]
        let hidden = hiddenForDrag || ui.dragLandingIDs.contains(item.id)
        let tooltipTitle = actions.tabDisplayTitle(item)
        FavoriteTileContent(item: item, palette: palette, selected: selected,
            highlighted: hover,
            developerMode: item.isTab && item.tab.map { store.settings.isDeveloperMode(url: $0.url) } == true,
            revealHighlighted: ui.revealHighlightedItemID == item.id,
            captureIndicator: capture?.indicator)
        .contentShape(RoundedRectangle(cornerRadius: FavoritesLayoutMetrics.cornerRadius, style: .continuous))
        .overlay {
            SidebarRowInteraction(itemID: item.id, title: actions.tabDisplayTitle(item), hoverCoordinator: ui.rowHover,
                                  icon: CrackIconResources.nsImage(for: item.customIcon, size: CrackMetrics.favicon),
                                  dragImageShape: SidebarDragImageShape(cornerRadius: FavoritesLayoutMetrics.cornerRadius,
                                      visibleHeight: FavoritesLayoutMetrics.tileHeight),
                                  initialDragImage: initialDragImage,
                                  listDragImage: listDragImage,
                                  onMouseDown: { actions.favoriteMouseDown(item.id, $0) },
                                  onPrepareDrag: {
                                      let group = ui.group(for: item.id, in: store)
                                      if item.isTab && group.count == 1 { store.selectTab(item.id) }
                                  },
                                  onClick: { _ in store.selectTab(item.id) },
                                  onHover: { hover = $0 },
                                  onDragStart: {
                                      let group = ui.group(for: item.id, in: store)
                                      ui.favoriteDraggingIDs = Set(group)
                                      ui.favoriteDraggingContainerID = space.favoritesContainerID
                                      ui.dragSourceSpaceID = store.focusedSpaceID
                                      ui.draggingID = item.id
                                  },
                                  onDragEnd: {
                                      if ui.favoriteDraggingContainerID == space.favoritesContainerID,
                                         ui.favoriteDraggingIDs.contains(item.id) {
                                          ui.favoriteDraggingIDs.removeAll()
                                          ui.favoriteDraggingContainerID = nil
                                      }
                                      if ui.draggingID == item.id { ui.draggingID = nil; ui.listDrop = nil }
                                  })
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(actions.tabDisplayTitle(item))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { store.selectTab(item.id) }
        .arcTooltip(hidden || tooltipTitle.isEmpty ? nil
                    : SidebarTooltipContent(title: tooltipTitle, subtitle: capture?.explanation, palette: palette))
        .opacity(hidden ? 0 : 1)
        .contextMenu {
            Button("Remove from Favorites") { store.removeFromFavorites(item.id) }
            Button("Rename…") { actions.renameFavorite(item.id) }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.tab?.url ?? "", forType: .string)
            }
            if store.canResetPinnedTab(item.id) { Button("Back to Pinned Page") { actions.resetPinnedTab(item.id) } }
            Menu("Edit Pinned Page") {
                Button("Replace Pinned URL with Current") { actions.replacePinnedTab(item.id) }
                    .disabled(!actions.canReplacePinnedTab(item.id))
                Button("Edit…") { actions.editPinnedPage(item.id) }
            }
            Divider()
            Button("Change Icon…") { pickIcon() }
            if item.tab?.customIconKey != nil || item.customIcon != nil {
                Button("Use Site Icon") {
                    store.setCustomIcon(nil, for: item.id)
                    if let key = item.tab?.customIconKey { favicons.removeCustomIcon(key) }
                }
            }
            tileColorMenu
            Divider()
            Button("Close") { actions.closeTab(item.id) }
            Button("Archive") { store.archiveTab(item.id, reason: .manual) }
        }
    }

    private func initialDragImage(_ size: CGSize) -> NSImage? {
        SidebarDragImageRenderer.render(FavoriteTileContent(item: item, palette: palette,
            selected: store.selectedTabID(in: space.id) == item.id,
            highlighted: hover,
            developerMode: item.isTab && item.tab.map { store.settings.isDeveloperMode(url: $0.url) } == true,
            revealHighlighted: ui.revealHighlightedItemID == item.id, visualMode: .snapshot), size: size, environment: environment)
    }

    private func listDragImage(_ size: CGSize) -> NSImage? {
        let content: AnyView
        if item.isSplit {
            content = AnyView(SplitRow(item: item, depth: 0, palette: palette, section: .pinned,
                                       rowState: ui.rowStates.state(for: item.id), isDragImage: true))
        } else if item.tab != nil {
            content = AnyView(TabRow(item: item, depth: 0, palette: palette, section: .pinned,
                                     rowState: ui.rowStates.state(for: item.id), isDragImage: true))
        } else {
            return nil
        }
        guard let image = SidebarDragImageRenderer.render(content, size: size, environment: environment) else { return nil }
        return SidebarDragImageShape(cornerRadius: SidebarRowVisuals.corner,
            visibleHeight: SidebarRowVisuals.height).mask(image)
    }

    private var tileColorMenu: some View {
        Menu("Tile Color") {
            colorToggle("Default", hex: nil)
            ForEach(TileColor.presets, id: \.hex) { colorToggle($0.name, hex: $0.hex) }
            if let tileColor, !TileColor.presets.contains(where: { $0.hex == tileColor }) {
                colorToggle("Custom", hex: tileColor)
            }
            Button("Other Color…") {
                let id = item.id
                TileColorPanel.shared.show(tileColor) { [store] hex in store.setTileColor(hex, for: [id]) }
            }
            Divider()
            Button("Use This Color for All Favorites") {
                store.setTileColor(tileColor, for: store.tabs(under: space.favoritesContainerID).map(\.id))
            }
        }
    }

    private func colorToggle(_ name: String, hex: String?) -> some View {
        Toggle(isOn: Binding(get: { tileColor == hex }, set: { _ in store.setTileColor(hex, for: [item.id]) })) {
            Label { Text(name) } icon: { Image(nsImage: TileColor.swatch(hex)) }
        }
    }

    private func pickIcon() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Icon"
        panel.message = "Choose an image for \(item.displayTitle)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let key = favicons.importCustomIcon(from: url) else { NSSound.beep(); return }
        let old = item.tab?.customIconKey
        store.setCustomIcon(key, for: item.id)
        if let old { favicons.removeCustomIcon(old) }
    }
}

/// Tile backgrounds offered in a favorite's "Tile Color" menu.
enum TileColor {
    static let presets: [(name: String, hex: String)] = [
        ("White", "#FFFFFF"), ("Light Gray", "#D9D9DE"), ("Graphite", "#48484A"), ("Black", "#000000"),
        ("Red", "#FF453A"), ("Orange", "#FF9F0A"), ("Yellow", "#FFD60A"), ("Green", "#30D158"),
        ("Teal", "#40C8E0"), ("Blue", "#0A84FF"), ("Purple", "#BF5AF2"), ("Pink", "#FF375F"),
    ]

    /// A 12pt dot for the menu; Default is drawn hollow.
    static func swatch(_ hex: String?) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            let path = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            if let hex { NSColor(hex: hex).setFill(); path.fill() }
            NSColor.secondaryLabelColor.setStroke()
            path.lineWidth = 1
            path.stroke()
            return true
        }
    }
}

/// Routes the shared color panel to whichever favorite asked for it last.
@MainActor
final class TileColorPanel: NSObject {
    static let shared = TileColorPanel()
    private var onChange: ((String) -> Void)?

    func show(_ hex: String?, onChange: @escaping (String) -> Void) {
        let panel = NSColorPanel.shared
        // Detach first so seeding the color doesn't recolor the previous tile.
        panel.setTarget(nil)
        panel.setAction(nil)
        panel.showsAlpha = false
        panel.isContinuous = true
        if let hex { panel.color = NSColor(hex: hex) }
        self.onChange = onChange
        panel.setTarget(self)
        panel.setAction(#selector(changed(_:)))
        panel.orderFront(nil)
    }

    @objc private func changed(_ panel: NSColorPanel) {
        guard let c = panel.color.usingColorSpace(.sRGB) else { return }
        onChange?(String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                         Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded())))
    }
}
