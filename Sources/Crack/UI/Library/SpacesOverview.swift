import SwiftUI

enum LibrarySection: Equatable, Hashable, CaseIterable {
    // Arc's rail: Media, Downloads, Easels, Spaces, Boosts, Archived Tabs.
    // Archived Spaces is Crack-specific (Arc has no Space archive).
    case downloads, spaces, archivedSpaces, boosts, archive

    var title: String {
        switch self {
        case .downloads: "Downloads"
        case .spaces: "Spaces"
        case .archivedSpaces: "Archived Spaces"
        case .boosts: "Boosts"
        case .archive: "Archived Tabs"
        }
    }

    var railGlyph: String {
        switch self {
        case .downloads: "downloads"
        case .spaces: "spaces"
        case .archivedSpaces: "archived-spaces"
        case .boosts: "boosts"
        case .archive: "archive"
        }
    }
}

struct LibraryBoostActions {
    var open: (Boost) -> Void = { _ in }
    var rename: (UUID) -> Void = { _ in }
    var delete: (UUID) -> Void = { _ in }
}

struct LibraryArchivedSpaceActions {
    var restore: (UUID) -> Void = { _ in }
    var delete: (UUID) -> Void = { _ in }
}

struct LibraryView: View {
    let initialSection: LibrarySection
    let nameEditing: ManagedSpaceNameEditing
    let downloads: DownloadCenter
    let onRestore: (UUID) -> Void
    let onOpen: (UUID, UUID?) -> Void
    let onEdit: (Space?) -> Void
    let boostActions: LibraryBoostActions
    let archivedSpaceActions: LibraryArchivedSpaceActions
    let onBack: () -> Void
    let onSectionChange: (LibrarySection) -> Void
    @Environment(SidebarStore.self) private var store
    @Environment(FaviconCache.self) private var favicons
    @State private var selectedSection: LibrarySection

    init(initialSection: LibrarySection = .spaces,
         nameEditing: ManagedSpaceNameEditing,
         downloads: DownloadCenter,
         onRestore: @escaping (UUID) -> Void,
         onOpen: @escaping (UUID, UUID?) -> Void,
         onEdit: @escaping (Space?) -> Void,
         boostActions: LibraryBoostActions = .init(),
         archivedSpaceActions: LibraryArchivedSpaceActions = .init(),
         onBack: @escaping () -> Void = {},
         onSectionChange: @escaping (LibrarySection) -> Void = { _ in }) {
        self.initialSection = initialSection
        self.nameEditing = nameEditing
        self.downloads = downloads
        self.onRestore = onRestore
        self.onOpen = onOpen
        self.onEdit = onEdit
        self.boostActions = boostActions
        self.archivedSpaceActions = archivedSpaceActions
        self.onBack = onBack
        self.onSectionChange = onSectionChange
        _selectedSection = State(initialValue: initialSection)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .center, spacing: 0) {
                Spacer()
                VStack(alignment: .center, spacing: 0) {
                    ForEach(LibrarySection.allCases, id: \.self) { page in
                        Spacer(minLength: 1)
                        ManagedLibraryRailItem(title: page.title, glyph: page.railGlyph,
                                               selected: selectedSection == page,
                                               palette: store.focusedSpace.theme.palette) {
                            selectedSection = page
                        }
                        .id(page)
                        Spacer(minLength: 1)
                    }
                }
                .frame(maxHeight: CGFloat(LibrarySection.allCases.count) * 100)
                Spacer()
                HStack {
                    Button(action: onBack) {
                        SidebarNavigationButtonLabel(kind: .back)
                            .frame(width: 32, height: 32)
                    }.focusable(false)
                    .buttonStyle(SidebarTranslucentButtonStyle(palette: store.focusedSpace.theme.palette))
                    .arcTooltip("Exit Library")
                    .accessibilityLabel("Exit Library")
                    Spacer()
                }
                .frame(maxWidth: 112)
            }
            // HomePageView's fixed rail is padded before its two width frames.
            // The main browser owns the native traffic-light overlay.
            .padding(EdgeInsets(top: 48, leading: 8, bottom: 8, trailing: 7))
            .frame(maxWidth: 112, maxHeight: .infinity, alignment: .leading)
            .frame(width: 112)
            if selectedSection == .spaces {
                SpaceReorderStrip(ids: store.spaceOrder, card: { id in
                    AnyView(ObservedSpaceOverviewCard(spaceID: id, nameEditing: nameEditing, onOpen: onOpen)
                        .environment(store).environment(favicons))
                }, addSpace: {
                    AnyView(Button { onEdit(nil) } label: {
                        Image(systemName: "plus.circle.fill").font(.system(size: 27))
                            .frame(width: 48, height: 48)
                    }.focusable(false).buttonStyle(.plain).accessibilityLabel("Create Space"))
                }, move: { id, index in store.moveSpace(id, to: index) })
            } else {
                Rectangle().fill(store.focusedSpace.theme.palette.separator).frame(width: 1)
                if selectedSection == .archive {
                    ArchiveView(onRestore: onRestore)
                } else if selectedSection == .archivedSpaces {
                    ArchivedSpacesView(onRestore: archivedSpaceActions.restore, onDelete: archivedSpaceActions.delete)
                } else if selectedSection == .boosts {
                    LibraryBoostsView(onOpen: boostActions.open, onRename: boostActions.rename, onDelete: boostActions.delete)
                } else {
                    LibraryDownloadsView(downloads: downloads)
                }
            }
        }
        // The Library page ignores the safe area on its complete HStack. Without it,
        // NSHostingView reserves the native titlebar above the card viewport.
        .edgesIgnoringSafeArea(.all)
        .onChange(of: initialSection) { _, section in selectedSection = section }
        .onChange(of: selectedSection) { _, section in onSectionChange(section) }
    }
}

private struct ManagedLibraryRailItem: View {
    let title: String
    let glyph: String
    let selected: Bool
    let palette: SpacePalette
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        GeometryReader { geometry in
            let full = geometry.size.height > 65
            Button(action: action) {
                VStack(spacing: 4) {
                    // SemanticColorPalette: maxContrast at0x70, cutout at0x130.
                    ManagedSpaceRailGlyph(name: glyph, selected: selected,
                                          primaryColor: palette.maxContrast, secondaryColor: palette.cutout)
                        .frame(width: 28, height: 28)
                    if full {
                        Text(title).font(.system(size: 11, weight: .bold))
                            .multilineTextAlignment(.center)
                    }
                }
                .foregroundStyle(Color.primary.opacity(selected ? 1 : 0.7))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .focusable(false)
            .buttonStyle(ManagedLibraryRailButtonStyle(selected: selected, hovered: hovered))
            .onHover { hovered = $0 }
            .arcTooltip(full ? "" : title)
            .accessibilityLabel(title)
            .animation(.spring(response: 0.18, dampingFraction: 0.8, blendDuration: 0), value: full)
        }
        .frame(maxHeight: 80)
    }
}

private struct ManagedLibraryRailButtonStyle: ButtonStyle {
    let selected: Bool
    let hovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(selected ? 0.1 : hovered ? 0.05 : 0))
                    .padding(configuration.isPressed ? 2 : 0)
            }
            .contentShape(Rectangle())
            .animation(.spring(response: 0.18, dampingFraction: 0.8, blendDuration: 0), value: configuration.isPressed)
    }
}

private struct ObservedSpaceOverviewCard: View {
    let spaceID: UUID
    let nameEditing: ManagedSpaceNameEditing
    let onOpen: (UUID, UUID?) -> Void
    @Environment(SidebarStore.self) private var store
    var body: some View {
        if let space = store.spaces[spaceID] {
            SpaceOverviewCard(space: space, nameEditing: nameEditing, onOpen: onOpen)
        }
    }
}

private struct SpaceOverviewCard: View {
    let space: Space
    let nameEditing: ManagedSpaceNameEditing
    let onOpen: (UUID, UUID?) -> Void
    @Environment(SidebarStore.self) private var store
    @Environment(FaviconCache.self) private var favicons
    @State private var hostWindow = HostWindowBox()
    @State private var renaming = false
    @State private var nameEditingToken: UUID?
    @State private var draftTitle = ""
    @StateObject private var headerHighlight = ManagedSpaceHeaderHighlightState()
    @FocusState private var titleFocused: Bool

    private var hasTopApps: Bool {
        guard let profile = store.profile(space.profileID) else { return false }
        // SidebarSpaceState.hasTopApps reads the card's own Profile Top Apps
        // container's direct children, independently from its home context.
        return !store.children(of: profile.favoritesContainerID).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    if space.displayIcon != nil || renaming {
                        SpaceActionsButton(spaceID: space.id, iconOnly: true)
                            .frame(width: 24, height: 24)
                            .overlay {
                                if headerHighlight.isHighlighted {
                                    // SidebarSectionHeaderView.IconView: 1 pt
                                    // border, dash [4,2], radius4, inset0.5.
                                    // Home context reads the same highlighted
                                    // subject as the header, including focus.
                                    RoundedRectangle(cornerRadius: 4)
                                        .inset(by: 0.5)
                                        .stroke(space.theme.palette.controlForegroundTertiary,
                                                style: StrokeStyle(lineWidth: 1, dash: [4, 2]))
                                        .allowsHitTesting(false)
                                }
                            }
                    }
                    if renaming {
                        TextField("", text: $draftTitle)
                            .textFieldStyle(.plain)
                            .font(SidebarTypography.space)
                            .background(ManagedSpaceNameSelection(assetBundle: Bundle(url:
                                CrackIconResources.root.appendingPathComponent("ARCClients_BaseAssets.bundle")),
                                isDark: space.theme.palette.isDark))
                            // SwiftUI's AppKitTextField extends2pt outside its
                            // allocation; keep the native editor frame/ink.
                            .padding(.horizontal, 2)
                            .focused($titleFocused)
                            .onSubmit { finishRename() }
                            .onExitCommand { cancelRename() }
                            .onChange(of: titleFocused) { _, focused in if !focused { finishRename() } }
                    } else {
                        ManagedSpaceNameLabel(title: space.title,
                                              color: NSColor(space.theme.palette.sidebarForegroundDarker),
                                              onActivate: beginRename)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel("Rename Space \(space.title)")
                    }
                    ManagedSpaceProfileControl(spaceID: space.id) {
                        // Two steps, this Space preselected.
                        ProfileCreationSheet.present(on: hostWindow.window, store: store, behavior: .createAndSelect,
                                                     selectedSpaces: [space.id]) { _, _ in }
                    }
                        .layoutPriority(1)
                    // Native keeps its invisible edit/More button in the
                    // stack at width0, including while editing in Manage.
                    // Reserve that layout slot so the profile and square
                    // accessory retain both4pt gaps.
                    Color.clear.frame(width: 0, height: 24)
                        .allowsHitTesting(false).accessibilityHidden(true)
                    // The image accessory installs width == height and its
                    // parent requires a height of 28. This square
                    // constraint, not padded intrinsic size, sets width.
                    SpaceActionsButton(spaceID: space.id, themeOnly: true).frame(width: 28, height: 28)
                }
                .padding(EdgeInsets(top: 6, leading: 14, bottom: 2, trailing: 12))
                .frame(minHeight: 36)
                .background {
                    // Only the title editor takes keyboard focus in this
                    // header; native highlight also includes descendant focus.
                    ManagedSpaceHeaderHighlight(isHighlighted: headerHighlight.isHighlighted)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .onHover { headerHighlight.hoverChanged($0) }
                .padding(.top, hasTopApps ? 0 : 8)
                ScrollView {
                    // Arc embeds SidebarSpaceViewController here; the profile's
                    // separate AppTray/Favorites controller is not part of a card.
                    VStack(alignment: .leading, spacing: CrackMetrics.rowSpacing) {
                        ForEach(store.children(of: space.pinnedContainerID)) { item in treeRow(item, section: .pinned) }
                        Divider().opacity(store.children(of: space.todayContainerID).isEmpty ? 0 : 1)
                            .padding(.vertical, 8)
                        ForEach(store.children(of: space.todayContainerID)) { item in treeRow(item, section: .today) }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 3)
                    .background(ManagedSpaceScrollDiagnostics(spaceID: space.id))
                }.scrollIndicators(.hidden)
            }
            // The sidebar controller is mounted inside the card's nonflipped
            // NSView container: y=34+10, h=H-34-15 means physical top5/bottom44.
            // Footer top is39 from the bottom, leaving this five-point gap.
            .padding(.top, 5)
            .padding(.bottom, 5)
            HStack {
                SpaceReorderHandle(image: CrackIconResources.glyph(0xe9a7, font: "icomoon", size: 16),
                                   hoverBackground: NSColor(ManagedSpaceProfileControl.assetColor("GrayA4", bundle: "ARCUI_ARCUI")))
                    .frame(width: 28, height: 28)
                Spacer()
                SpaceActionsButton(spaceID: space.id, menuContext: .manageSpaceFooter).frame(width: 28, height: 28)
            }.padding(.horizontal, 8).frame(height: 34).padding(.bottom, 5)
        }
        .frame(width: SpaceManagementReorderLayout.cardWidth).frame(maxHeight: .infinity)
        .foregroundStyle(space.theme.palette.textPrimary)
        .background {
            space.theme.managedSpaceBackground
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .background(ManagedSpaceCardBackground(dark: space.theme.palette.isDark))
        .environment(\.colorScheme, space.theme.palette.isDark ? .dark : .light)
        .onChange(of: titleFocused) { _, value in headerHighlight.focusChanged(value) }
        .onDisappear { endNameEditing() }
        .background(HostWindowReader(box: hostWindow))
    }

    private func row(_ tab: SidebarItem, depth: Int) -> some View {
        Button { onOpen(space.id, tab.id) } label: {
            HStack(spacing: SidebarRowLayout.titleGap) {
                FaviconView(key: tab.tab?.iconKey, palette: space.theme.palette, customIcon: tab.customIcon)
                    .frame(width: SidebarRowLayout.iconContainer)
                Text(tab.displayTitle).font(SidebarTypography.tab).lineLimit(1)
                Spacer(minLength: 0)
            }.padding(.horizontal, SidebarRowLayout.contentLeading)
                .padding(.leading, CGFloat(depth) * CrackMetrics.indent)
                .frame(height: CrackMetrics.rowHeight).contentShape(Rectangle())
        }.focusable(false).buttonStyle(.plain)
    }

    private func treeRow(_ item: SidebarItem, section: SidebarSection, depth: Int = 0) -> AnyView {
        let glyph = space.theme.palette.folderColors()
        if item.isSplit {
            return AnyView(SplitRow(item: item, depth: depth, palette: space.theme.palette, section: section,
                                   presentationContext: .home, onSelect: { onOpen(space.id, $0) }))
        }
        if item.isFolder {
            return AnyView(VStack(alignment: .leading, spacing: CrackMetrics.rowSpacing) {
                Button { store.setExpanded(item.id, !store.isExpanded(item.id)) } label: {
                    HStack(spacing: SidebarRowLayout.titleGap) {
                        CrackFolderIcon(icon: item.customIcon, expanded: store.isFullyExpanded(item.id), state: store.isPeeked(item.id) ? .peekedClosed : nil, tint: glyph.stroke, fill: glyph.front, backFill: glyph.back)
                            .frame(width: SidebarRowLayout.iconContainer)
                        Text(item.displayTitle).font(SidebarTypography.folder).lineLimit(1)
                        Spacer(minLength: 0)
                    }.padding(.leading, SidebarRowLayout.contentLeading)
                        // Native ListHeaderCellView has18pt trailing inset.
                        // Account once for the outer10pt cell inset and the
                        // existing6pt Text→Spacer gap in this SwiftUI transport.
                        .padding(.trailing, 18 - SidebarRowLayout.horizontalCellInset - SidebarRowLayout.titleGap)
                        .padding(.leading, CGFloat(depth) * CrackMetrics.indent)
                        .frame(height: CrackMetrics.rowHeight).contentShape(Rectangle())
                }.focusable(false).buttonStyle(.plain)
                if store.isExpanded(item.id) {
                    ForEach(store.listedFolderItems(item.id)) { child in treeRow(child, section: section, depth: depth + 1) }
                }
            })
        }
        return AnyView(row(item, depth: depth))
    }

    private func beginRename() {
        draftTitle = space.title
        renaming = true
        nameEditingToken = nameEditing.begin(owner: space.id, cancel: cancelRename)
        titleFocused = true
    }

    private func endNameEditing() {
        if let token = nameEditingToken { nameEditing.end(token) }
        nameEditingToken = nil
    }

    private func cancelRename() {
        guard renaming else { return }
        endNameEditing()
        draftTitle = space.title
        // End editing before clearing focus, so the blur callback cannot
        // commit the discarded draft after cancelOperation.
        renaming = false
        titleFocused = false
    }

    private func finishRename() {
        guard renaming else { return }
        endNameEditing()
        renaming = false
        titleFocused = false
        let title = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, var current = store.spaces[space.id], current.title != title else { return }
        current.title = title
        store.updateSpace(current)
    }
}
