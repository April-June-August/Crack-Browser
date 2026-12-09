import SwiftUI
import UniformTypeIdentifiers

/// The ordinary TopBar appears above single pages and split panes.
struct ContentToolbarView: View {
    let palette: SpacePalette
    var paneTabID: UUID? = nil
    @Environment(KeyBindingRegistry.self) private var bindings
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(\.sidebarActions) private var actions
    @Namespace private var toolbarCoordinates
    @State private var titleRight: CGFloat?
    @State private var extensionsRight: CGFloat?

    private var tab: SidebarItem? {
        if let paneTabID { return store.item(paneTabID) }
        return store.selectedTab
    }

    private var inSplit: Bool { paneTabID != nil && ui.splitPaneIDs.count > 1 }
    private var commands: BrowserContentCommandState {
        if let paneTabID { return ui.paneContentCommands[paneTabID] ?? .init() }
        return ui.contentCommands
    }
    private var hasContent: Bool {
        guard let tab, tab.tab != nil, !tab.isEmptyTab else { return false }
        return paneTabID == nil || paneTabID != ui.pendingEmptyPaneID
    }

    private var showsSidebarButton: Bool {
        ContentToolbarVisibility.showsSidebarButton(sidebarVisible: store.prefs.sidebarVisible,
                                                    paneID: paneTabID, splitPaneIDs: ui.splitPaneIDs)
    }

    private var nav: TabNavState {
        if let paneTabID { return ui.navState(for: paneTabID) }
        return TabNavState(canGoBack: ui.canGoBack, canGoForward: ui.canGoForward,
                           isLoading: ui.isLoading, themeColor: ui.pageThemeColor)
    }

    private var cardHex: String? {
        let theme = nav.themeColor
        return HexColor.components(theme) == nil ? nil : theme
    }

    private func navigate(_ action: String) {
        if let paneTabID { actions.paneNavigate(paneTabID, action); return }
        switch action {
        case "goBack": actions.goBack()
        case "goForward": actions.goForward()
        default: actions.reload()
        }
    }

    private func editURL() {
        if let paneTabID { actions.editPaneURL(paneTabID) }
        else { actions.openCommandBar(tab == nil ? .newTab : .editURL) }
    }

    var body: some View {
        if let url = tab?.tab?.url, store.settings.isDeveloperMode(url: url) {
            DeveloperContentToolbarView(url: url, paneTabID: paneTabID)
        } else {
            topBar
        }
    }

    private var topBar: some View {
        let dark = hasContent ? (cardHex.flatMap(HexColor.luminance) ?? 1) <= 0.6 : palette.isDark
        let extensions = ExtensionStore.forProfile(store.focusedProfile.id)
        let pinned = hasContent ? extensions.pinnedIDs.compactMap { id in
            extensions.entries.first { $0.extensionID == id }
        } : []
        let visiblePins: Int
        if let titleRight, let extensionsRight {
            visiblePins = ContentToolbarVisibility.fittingExtensionCount(titleRight: titleRight, extensionsRight: extensionsRight)
        } else {
            visiblePins = 0
        }
        return ZStack {
            WindowDragArea(onDoubleClick: actions.titleBarDoubleClick)
            HStack(spacing: 4) {
                HStack(spacing: 5) {
                    if showsSidebarButton {
                        toolbarButton(.symbol("sidebar.left", size: 15.5), label: "Show sidebar",
                                      shortcutID: "toggleSidebar") {
                            actions.toggleSidebar()
                        }
                    }
                    toolbarButton(.back, label: "Go back", enabled: commands.allows("goBack") == true,
                                  help: "Go back", shortcutID: "goBack") { navigate("goBack") }
                    toolbarButton(.forward, label: "Go forward", enabled: commands.allows("goForward") == true,
                                  help: "Go forward", shortcutID: "goForward") { navigate("goForward") }
                    toolbarButton(.reload(loading: nav.isLoading),
                                  label: nav.isLoading ? "Stop Loading" : "Reload this page",
                                  enabled: commands.canReload, help: "Reload this page", shortcutID: "reload") {
                        navigate("reload")
                    }
                }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    HStack(spacing: 2) {
                        ForEach(pinned.suffix(visiblePins), id: \.extensionID) { entry in
                            ToolbarImageButton(image: entry.icon,
                                               key: ToolbarActionKey(extensionID: entry.extensionID, page: tab?.id) { [actions, id = tab?.id] in
                                                   actions.pageBrowser(id)
                                               },
                                               help: entry.name, palette: palette) {
                                actions.paneToolbarAction(tab?.id, "extension:" + entry.extensionID)
                            }
                            .disabled(!commands.canOperatePage)
                        }
                    }
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(toolbarCoordinates)).maxX } action: {
                        extensionsRight = $0
                    }
                    if hasContent {
                        toolbarButton(.siteControl, label: "Site Control Center") {
                            actions.paneToolbarAction(tab?.id, "siteSettings")
                        }
                        .disabled(!commands.canOperatePage)
                    }
                    HStack(spacing: 0) {
                        if hasContent || inSplit {
                            toolbarButton(.symbol("square.split.2x1", size: 15.5),
                                          label: "Split View Menu", enabled: hasContent) {
                                actions.paneToolbarAction(tab?.id, "splitView")
                            }
                        }
                        if inSplit, let paneTabID {
                            toolbarButton(.symbol("xmark", size: 15), label: "Close Split View Pane") {
                                actions.closePane(paneTabID)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 5)

            HStack(spacing: 0) {
                if hasContent {
                    toolbarButton(.symbol("link", size: 14), label: "Copy Current URL",
                                  help: "Copy URL", shortcutID: "copyURL") {
                        actions.paneToolbarAction(tab?.id, "copyURL")
                    }
                }
                if hasContent, !inSplit {
                    urlTitle.onDrag(urlDragProvider)
                } else {
                    urlTitle
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(toolbarCoordinates)).maxX } action: {
                titleRight = $0
            }
            // Reserve equal room at both ends so the title remains centered.
            .padding(.horizontal, showsSidebarButton ? 148 : 111)
        }
        .frame(height: CrackMetrics.toolbarHeight)
        .coordinateSpace(name: toolbarCoordinates)
        .background(hasContent ? (cardHex.map { Color(hex: $0) } ?? .white) : .clear)
        .overlay(alignment: .bottom) {
            if hasContent {
                Rectangle().fill((dark ? Color.white : .black).opacity(0.08))
                    .frame(height: 1).allowsHitTesting(false)
            }
        }
        .overlay { contextMenuSurface }
        .environment(\.colorScheme, dark ? .dark : .light)
        .ignoresSafeArea()
    }

    private var urlTitle: some View {
        let raw = hasContent ? tab?.tab?.url : nil
        return SplitToolbarURLTitle(text: raw.map(displayTitle) ?? "Search or Enter URL…",
                                    suffix: raw.flatMap(fullTitleSuffix), action: editURL)
    }

    private func displayTitle(_ raw: String) -> String {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", var host = url.host else { return raw }
        // WebContent.displayTitle uses the URLComponents host and drops www.;
        // non-HTTP content retains its absolute URL.
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    private func fullTitleSuffix(_ raw: String) -> String? {
        guard store.settings.toolbarShowFullURLsEnabled,
              var url = URLComponents(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        // Redact embedded credentials before formatting the display-only title.
        url.user = nil
        url.password = nil
        guard var full = url.string?.lowercased(), full.hasPrefix(scheme + "://") else { return nil }
        full.removeFirst(scheme.count + 3)
        if full.hasPrefix("www.") { full.removeFirst(4) }
        if full.hasSuffix("?") { full.removeLast() }
        if full.hasSuffix("/") { full.removeLast() }
        let short = displayTitle(raw).lowercased()
        guard full.hasPrefix(short), full.count > short.count else { return nil }
        return String(full.dropFirst(short.count))
    }

    private func urlDragProvider() -> NSItemProvider {
        guard let id = tab?.id else { return NSItemProvider() }
        ui.draggingID = id
        let provider = NSItemProvider()
        if let data = try? JSONEncoder().encode(SidebarDragItem(id: id)) {
            provider.registerDataRepresentation(forTypeIdentifier: UTType.crackSidebarItem.identifier,
                                                visibility: .ownProcess) { completion in
                completion(data, nil)
                return nil
            }
        }
        return provider
    }

    @ViewBuilder private var contextMenuSurface: some View {
        if hasContent, let tab, let raw = tab.tab?.url, let url = URL(string: raw), url.scheme != nil {
            let id = tab.id
            SidebarURLContextMenu(
                url: url,
                placement: .contentToolbar(canHide: !inSplit, showsFullURL: store.settings.toolbarShowFullURLsEnabled),
                actions: SidebarURLMenuActions(
                    copyURL: { actions.paneToolbarAction(id, "copyURL") },
                    capture: { actions.paneToolbarAction(id, "capturePage") },
                    captureFullPage: { actions.paneToolbarAction(id, "captureFullPage") },
                    capturePortrait: { actions.paneToolbarAction(id, "capturePrettyScreenshot") },
                    hideToolbar: { actions.paneToolbarAction(nil, "hideToolbar") },
                    manageExtensions: { actions.paneToolbarAction(nil, "manageExtensions") },
                    showFullURL: { show in
                        actions.paneToolbarAction(nil, show ? "showFullToolbarURL" : "hideFullToolbarURL")
                    }, isEnabled: { actions.isCommandEnabled($0, id) }))
        }
    }

    private func toolbarButton(_ glyph: SplitToolbarGlyph, label: String, enabled: Bool = true,
                               help: String? = nil, shortcutID: String? = nil,
                               action: @escaping () -> Void) -> some View {
        SplitToolbarButton(glyph: glyph, label: label, action: action)
            .disabled(!enabled)
            .arcTooltip(help ?? label, palette: palette, shortcut: shortcutID.flatMap { bindings.validShortcut(for: $0) })
    }
}

/// A pinned extension in the toolbar: its manifest icon at 18 pt (Arc), puzzle piece without one.
/// A pinned extension: Arc's ToolbarActionImageView for the pane's page (the
/// engine's icon with its badge, else the extension's icon).
struct ToolbarImageButton: View {
    let image: NSImage?
    let key: ToolbarActionKey?
    var help: String = ""
    let palette: SpacePalette
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            ToolbarActionImageView(fallbackIcon: image, key: key)
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)
            .frame(width: 34, height: 26)
            .background(RoundedRectangle(cornerRadius: 7).fill(hover ? Color.white.opacity(0.1) : .clear))
        }.focusable(false)
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(help)
        .arcTooltip(help, palette: palette)
    }
}


// Arc's toolbar button style for ordinary single and split toolbars.
private enum SplitToolbarGlyph {
    case back, forward, reload(loading: Bool), siteControl
    case symbol(String, size: CGFloat)
}

private struct SplitToolbarPressedKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var splitToolbarPressed: Bool {
        get { self[SplitToolbarPressedKey.self] }
        set { self[SplitToolbarPressedKey.self] = newValue }
    }
}

private struct SplitToolbarButton: View {
    let glyph: SplitToolbarGlyph
    let label: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) { SplitToolbarGlyphView(glyph: glyph) }
            .buttonStyle(SplitToolbarButtonStyle(hovered: hovered))
            .focusable(false)
            .onHover { hovered = $0 }
            .accessibilityLabel(label)
    }
}

private struct SplitToolbarGlyphView: View {
    let glyph: SplitToolbarGlyph
    @Environment(\.splitToolbarPressed) private var pressed

    @ViewBuilder var body: some View {
        switch glyph {
        case .back:
            Image(systemName: "arrow.left").font(.system(size: 14, weight: .medium))
                .offset(x: pressed ? -3 : 0)
        case .forward:
            Image(systemName: "arrow.right").font(.system(size: 14, weight: .medium))
                .offset(x: pressed ? 3 : 0)
        case .reload(let loading):
            ZStack {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(pressed ? 90 : 0))
                    .offset(x: pressed ? 1 : 0, y: pressed ? 1 : 0)
                    .scaleEffect(loading ? 0.7 : 1).opacity(loading ? 0 : 1)
                Image(systemName: "xmark")
                    .scaleEffect(loading ? 1 : 0.7).opacity(loading ? 1 : 0)
            }
            .font(.system(size: 14, weight: .medium))
            .animation(.spring(response: 0.2, dampingFraction: 0.6, blendDuration: 0)
                .delay(loading ? 0.2 : 0.1), value: loading)
        case .siteControl:
            if let image = CrackIconResources.asset("icon-control-center", bundle: "ARC_SiteControlCenter") {
                Image(nsImage: image).renderingMode(.template)
            }
        case .symbol(let name, let size):
            Image(systemName: name).font(.system(size: size, weight: .medium))
        }
    }
}

private struct SplitToolbarButtonStyle: ButtonStyle {
    let hovered: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        let primary: Color = dark ? .white : .black
        let opacity = !enabled ? 0.25 : (dark ? 0.675 : 0.55)
        let background = !enabled ? 0 : configuration.isPressed ? (dark ? 0.13 : 0.09) : hovered ? (dark ? 0.09 : 0.05) : 0
        return configuration.label
            .foregroundStyle(primary.opacity(opacity))
            .frame(width: 32, height: 24)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(primary.opacity(background)))
            .environment(\.splitToolbarPressed, configuration.isPressed)
            .animation(.easeInOut(duration: 0.16), value: configuration.isPressed)
            .animation(.easeInOut(duration: 0.18), value: hovered)
    }
}

private struct SplitToolbarURLTitle: View {
    let text: String
    let suffix: String?
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                if let suffix {
                    HStack(spacing: 0) {
                        Text(text).fontWeight(.medium)
                        Text(suffix).opacity(0.65)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                Text(text).fontWeight(.medium)
            }
                .font(.system(size: 13))
                .lineLimit(1).truncationMode(.head)
                .padding(.vertical, 4).padding(.horizontal, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(SplitToolbarURLStyle(hovered: hovered))
        .focusable(false)
        .onHover { hovered = $0 }
        .accessibilityLabel(text + (suffix ?? ""))
    }
}

private struct SplitToolbarURLStyle: ButtonStyle {
    let hovered: Bool
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        let primary: Color = dark ? .white : .black
        let background = configuration.isPressed ? (dark ? 0.15 : 0.11) : hovered ? (dark ? 0.11 : 0.07) : 0
        return configuration.label.foregroundStyle(primary.opacity(dark ? 0.75 : 0.6))
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(primary.opacity(background)))
    }
}
