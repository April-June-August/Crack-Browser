import AppKit
import SwiftUI

/// Arc's command bar: a wide translucent panel, input row with the top
/// match's favicon, single-line rows "Title — url", the selected row tinted
/// with the space color, "Switch to Tab" + arrow for open tabs.
struct CommandBarView: View {
    let controller: CommandBarController
    @Environment(FaviconCache.self) private var favicons
    @Environment(\.displayScale) private var displayScale

    static let rowHeight: CGFloat = 50
    static let fieldHeight: CGFloat = 64
    fileprivate static let cornerRadius: CGFloat = 12
    static func height(forRows n: Int) -> CGFloat { fieldHeight + (n == 0 ? 0 : CGFloat(n) * rowHeight + CGFloat(n - 1) * 2 + 21) }

    private var palette: SpacePalette { controller.store.focusedSpace.theme.palette }
    @State private var shown = false

    /// Arc pops the bar in with a short fade and a hint of scale; driven by the
    /// controller's open state so it replays on every open.
    var body: some View {
        chrome
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown ? 1 : 0.985, anchor: .top)
            .onChange(of: controller.isOpen, initial: true) { _, open in
                // Arc's bar appears and disappears within a single frame.
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { shown = open }
            }
    }

    /// The floating bar sits inside a transparent margin of its panel, where
    /// Arc's layer shadow is drawn (CommandBarStyle.shadowOutsets).
    @ViewBuilder private var chrome: some View {
        if controller.usesFloatingChrome {
            let o = controller.shadowOutsets
            content
                .padding(EdgeInsets(top: o.top, leading: o.left, bottom: o.bottom, trailing: o.right))
                .background(CommandBarShadow(outsets: o, cornerRadius: Self.cornerRadius))
        } else {
            content
        }
    }

    private var content: some View {
        let items = controller.result.items
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                leadingIcon.frame(width: 16, height: 16)
                CommandTextField(controller: controller)
                    .frame(height: 30)
                if controller.isLittleWindow {
                    Button { controller.close() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color(nsColor: CommandBarStyle.accessoryForeground))
                            .frame(width: 24, height: 24)
                            .background(Color(nsColor: CommandBarStyle.accessoryBackground),
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain).focusable(false)
                    .accessibilityLabel("Close")
                }
            }
            .padding(.horizontal, 24)
            .frame(height: Self.fieldHeight)

            if !items.isEmpty || controller.isLittleWindow {
                // CommandBarView hairline: CommandBarHairlineDividerColor, one device pixel.
                Rectangle().fill(Color(nsColor: CommandBarStyle.hairlineDivider))
                    .frame(height: 1 / max(displayScale, 1)).padding(.horizontal, 16)
                if controller.isLittleWindow {
                    ScrollViewReader { proxy in
                        ScrollView {
                            suggestionRows(items)
                        }
                        .scrollIndicators(.hidden)
                        .frame(height: CGFloat(min(5, max(1, items.count))) * 50 + 14)
                        .onChange(of: controller.selectedIndex) { _, index in
                            if items.indices.contains(index) { proxy.scrollTo(items[index].id) }
                        }
                    }
                } else {
                    suggestionRows(items)
                }
            }
        }
        .frame(width: controller.panelWidth)
        .background {
            // PopoverBackgroundView: material plus the appearance-resolved wash.
            Color(nsColor: CommandBarStyle.wash).background(CommandBarMaterial())
        }
        .clipShape(panelShape)
        .overlay { border }
    }

    private func suggestionRows(_ items: [Suggestion]) -> some View {
        VStack(spacing: controller.isLittleWindow ? 0 : 2) {
            ForEach(Array(items.enumerated()), id: \.element.id) { idx, suggestion in
                SuggestionRow(suggestion: suggestion, trailingText: controller.trailingText(for: suggestion),
                              selected: idx == controller.selectedIndex, highlight: controller.highlight,
                              focusedSpaceID: controller.focusedSpaceID, spaceName: controller.spaceName,
                              rowHeight: controller.isLittleWindow ? 46 : Self.rowHeight)
                    .padding(.vertical, controller.isLittleWindow ? 2 : 0)
                    .id(suggestion.id)
                    .onHover { if $0 { controller.selectedIndex = idx } }
                    .onTapGesture { controller.commit(suggestion) }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, controller.isLittleWindow ? 4 : 10)
        .padding(.bottom, 10)
    }

    /// PopoverBackgroundView.BorderStyle.decorative(outer: nil, inner: nil):
    /// an outer one-pixel line and a 1 pt inner line inset by that pixel.
    /// The keyboard-highlight (emphasized) border is not used by Crack.
    @ViewBuilder private var border: some View {
        if controller.usesFloatingChrome {
            let hairline = 1 / max(displayScale, 1)
            ZStack {
                panelShape.strokeBorder(Color(nsColor: CommandBarStyle.outerBorder), lineWidth: hairline)
                panelShape.inset(by: hairline)
                    .strokeBorder(Color(nsColor: CommandBarStyle.innerBorder), lineWidth: 1)
            }
            .allowsHitTesting(false)
        }
    }

    private var panelShape: UnevenRoundedRectangle {
        let r = Self.cornerRadius
        return UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: r,
                                      bottomTrailingRadius: r, topTrailingRadius: r)
    }

    @ViewBuilder private var leadingIcon: some View {
        // Follows the row the arrows moved to; otherwise the completing top match.
        let previewing = controller.previewText != nil && controller.result.items.indices.contains(controller.selectedIndex)
        let row = previewing ? controller.result.items[controller.selectedIndex] : controller.result.items.first
        if let s = row, let key = s.faviconKey, let img = favicons.image(forKey: key),
           previewing || controller.result.inlineCompletion != nil || controller.mode == .editURL {
            Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(width: 16, height: 16).clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        } else if let row, row.kind.folderActionTitle != nil, let symbol = row.symbol {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(palette.textSecondary)
        } else if let image = CrackIconResources.glyph(0xe9cc, font: "icomoon", size: 14) {
            Image(nsImage: image).renderingMode(.template)
                .foregroundStyle(Color(nsColor: CommandBarStyle.basePrimary))
                .accessibilityHidden(true)
        } else {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color(nsColor: CommandBarStyle.basePrimary))
                .accessibilityHidden(true)
        }
    }
}

/// The material inherits the panel's resolved appearance like Arc's
/// translucency view inherits CommandBarContainer's.
private struct CommandBarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = CommandBarStyle.material
        // Crack's field lives in a child panel above the CEF window.
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        view.isEmphasized = false
        view.wantsLayer = true
        view.layer?.cornerRadius = CommandBarView.cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Arc's suggestion row colour palettes. `highlight` is the row theme's
/// selectedColor, the space's appearance-resolved focus colour.
struct SuggestionRow: View {
    let suggestion: Suggestion
    let trailingText: String?
    let selected: Bool
    let highlight: Color
    let focusedSpaceID: UUID?
    let spaceName: (UUID) -> String
    var rowHeight: CGFloat = CommandBarView.rowHeight
    @Environment(FaviconCache.self) private var favicons

    private static let textPrimary = Color(nsColor: CommandBarStyle.textPrimary)
    private static let textSecondary = Color(nsColor: CommandBarStyle.textSecondary)
    private static let accessoryForeground = Color(nsColor: CommandBarStyle.accessoryForeground)
    private static let accessoryBackground = Color(nsColor: CommandBarStyle.accessoryBackground)
    private static let white = Color(nsColor: CommandBarStyle.selectedForeground)
    private static let whiteSecondary = Color(nsColor: CommandBarStyle.selectedSecondary)
    private static let pillSelected = Color(nsColor: CommandBarStyle.selectedPillBackground)

    private var isTab: Bool { suggestion.tabID != nil }
    private var otherSpace: String? {
        guard isTab, let sid = suggestion.spaceID, sid != focusedSpaceID else { return nil }
        return spaceName(sid)
    }

    var body: some View {
        Group {
            if let action = suggestion.kind.folderActionTitle {
                folderRow(action)
            } else {
                standardRow
            }
        }
        .padding(.horizontal, 14)
        .frame(height: rowHeight)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? highlight : .clear))
        .contentShape(Rectangle())
    }

    private var standardRow: some View {
        HStack(spacing: 14) {
            icon.frame(width: 26, height: 26)
            (Text(suggestion.title).font(.system(size: 15, weight: .semibold))
                .foregroundStyle(selected ? Self.white : Self.textPrimary)
             + Text(detailText).font(.system(size: 15))
                .foregroundStyle(selected ? Self.whiteSecondary : Self.textSecondary))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if isTab {
                // SuggestionArrowAndLabelView.
                Text(otherSpace ?? "Switch to Tab")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(selected ? Self.white : Self.textSecondary)
                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(selected ? highlight : Self.accessoryForeground)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(selected ? Self.white : Self.accessoryBackground))
            } else if let t = trailingText {
                Text(t).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected ? Self.white : Self.textSecondary)
            }
        }
    }

    /// A 24 pt icon tile, the action title and the capsule sit 8 pt apart.
    /// The capsule holds two labels 4 pt apart: the path prefix
    /// ("Space / Parent /") and the folder name. Arc gives the prefix the
    /// lowest compression resistance (248, truncating at its head), then the
    /// folder name (249, tail), then the action title (251); layout priorities
    /// reproduce that order.
    private func folderRow(_ action: String) -> some View {
        HStack(spacing: CommandBarStyle.typeTravelSpacing) {
            Image(systemName: suggestion.symbol ?? "folder")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selected ? highlight : Self.accessoryForeground)
                .frame(width: CommandBarStyle.typeTravelIconSide, height: CommandBarStyle.typeTravelIconSide)
                .background(selected ? Self.white : Self.accessoryBackground,
                            in: RoundedRectangle(cornerRadius: CommandBarStyle.typeTravelCornerRadius, style: .continuous))
            Text(action)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(2)
                .foregroundStyle(selected ? Self.white : Self.textPrimary)
            HStack(spacing: CommandBarStyle.pillPrefixSpacing) {
                if let prefix = suggestion.folderPathPrefix, !prefix.isEmpty {
                    Text(prefix)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Text(suggestion.subtitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
            }
            .foregroundStyle(selected ? Self.white : Self.accessoryForeground)
            .padding(.horizontal, CommandBarStyle.pillHorizontalInset)
            .frame(height: CommandBarStyle.pillHeight)
            .background(selected ? Self.pillSelected : Self.accessoryBackground,
                        in: RoundedRectangle(cornerRadius: CommandBarStyle.typeTravelCornerRadius, style: .continuous))
            Spacer(minLength: 0)
        }
        .font(CommandBarStyle.typeTravelFont)
        .accessibilityElement(children: .combine)
    }

    private var detailText: String {
        switch suggestion.kind {
        case .switchToTab, .search, .command, .switchSpace, .moveToSpace, .openFolder, .moveToFolder: return ""
        case .archived: return suggestion.subtitle.isEmpty ? "" : " — \(suggestion.subtitle)"
        default:
            guard let url = suggestion.url else { return "" }
            let human = SuggestionEngine.humanURL(url)
            return human.lowercased() == suggestion.title.lowercased() ? "" : " — \(human)"
        }
    }

    @ViewBuilder private var icon: some View {
        if let key = suggestion.faviconKey, let img = favicons.image(forKey: key) {
            Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)
                .padding(4)
                // DefaultSuggestionIconContainerView: selected single icon on
                // whiteColor; the hovered colour is clear and the palette has
                // no deselected background.
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? Self.white : .clear))
        } else if case .switchSpace = suggestion.kind, let t = suggestion.trailing {
            Text(t).font(.system(size: 16))
        } else {
            // Unresolved in Arc: the tint of non-favicon glyphs. Crack uses
            // the command bar's neutral secondary colour, not the Space palette.
            Image(systemName: suggestion.symbol ?? "globe")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(selected ? Self.white : Self.textSecondary)
        }
    }
}
