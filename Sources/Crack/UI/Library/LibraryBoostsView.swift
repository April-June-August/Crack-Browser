import SwiftUI

/// The Library's Boosts page: a 56 pt row with a 44 pt site tile, title over
/// host, and a 36×24 switch that shows on hover. Tile, slash and switch
/// colours are matched to captures.
struct LibraryBoostsView: View {
    /// An enabled row was clicked: Arc opens "https://<host>/" in a Peek, with the Boost's editor.
    let onOpen: (Boost) -> Void
    let onRename: (UUID) -> Void
    let onDelete: (UUID) -> Void
    @Environment(SidebarStore.self) private var store
    @State private var query = ""
    private let boosts = BoostStore.shared

    var body: some View {
        let all = boosts.library.sortedForLibrary
        VStack(spacing: 0) {
            LibrarySearchHeader(prompt: "Search Boosts…", identifier: "crack-boosts-search", query: $query)
                .padding(.horizontal, 7)
                .padding(.top, 10)
            let rows = BoostEntry.filter(all, query: query)
            if all.isEmpty {
                emptyState
            } else if rows.isEmpty {
                Spacer()
                Text("No matches.").foregroundStyle(Color.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { boost in
                            LibraryBoostRow(boost: boost, palette: store.focusedSpace.theme.palette,
                                            setActive: { boosts.setActive(boost.id, $0) })
                                // An enabled Boost opens its site; a disabled one is enabled.
                                .onTapGesture { boost.isActive ? onOpen(boost) : boosts.setActive(boost.id, true) }
                                .contextMenu {
                                    Button("Rename") { onRename(boost.id) }
                                    Button("Delete") { onDelete(boost.id) }
                                }
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.top, 10)
                    .padding(.bottom, 10)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("crack-library-boosts")
    }

    /// Arc's second line points at its URL-bar paintbrush and the Gallery; Crack has neither.
    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            if let image = CrackIconResources.asset("BoostLarge", bundle: "Boosts") {
                Image(nsImage: image).renderingMode(.template)
                    .foregroundStyle(Color.primary.opacity(0.35))
                    .accessibilityHidden(true)
            }
            Text("Nothing Boosted Yet!")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

private struct LibraryBoostRow: View {
    let boost: Boost
    let palette: SpacePalette
    let setActive: (Bool) -> Void
    @Environment(FaviconCache.self) private var favicons
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            tile
            LibraryItemLabel(title: boost.title, subtitle: boost.hostPattern, highlighted: hovered, dimmed: !boost.isActive)
            LibraryBoostSwitch(isOn: boost.isActive, palette: palette) { setActive(!boost.isActive) }
                .opacity(hovered ? 1 : 0)
                .allowsHitTesting(hovered)
                .accessibilityHidden(!hovered)
        }
        .padding(.leading, 6)
        .padding(.trailing, 10)
        .frame(height: 56)
        .background(hovered ? palette.hoverFill : .clear, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(boost.title), \(boost.hostPattern), \(boost.isActive ? "Enabled" : "Disabled")")
    }

    /// The site's icon on a light tile; a disabled Boost dims it and strikes it through.
    private var tile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white)
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(white: 0.92)).padding(3)
            if let image = favicons.image(forKey: boost.hostPattern.lowercased()) {
                Image(nsImage: image).resizable().interpolation(.high).frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
        }
        .frame(width: 44, height: 44)
        .opacity(boost.isActive ? 1 : 0.45)
        .overlay {
            if !boost.isActive {
                LibraryBoostSlash().stroke(palette.isDark ? Color(white: 0.12) : Color(white: 0.3),
                                           style: StrokeStyle(lineWidth: 4, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct LibraryBoostSlash: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 3, y: rect.minY + 3))
        path.addLine(to: CGPoint(x: rect.maxX - 3, y: rect.maxY - 3))
        return path
    }
}

/// Arc's 36×24 switch: a light track with the accent knob at the right when on.
private struct LibraryBoostSwitch: View {
    let isOn: Bool
    let palette: SpacePalette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Capsule()
                .fill(isOn ? (palette.isDark ? Color(white: 0.93) : Color(white: 0.2)) : Color.primary.opacity(0.18))
                .frame(width: 36, height: 24)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(Color.accentColor).frame(width: 16, height: 16).padding(.horizontal, 4)
                }
                .animation(.easeOut(duration: 0.15), value: isOn)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(isOn ? "Disable" : "Enable")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
