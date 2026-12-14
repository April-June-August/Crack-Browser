import AppKit
import SwiftUI

/// Arc's App Icon settings: a bordered list with one row per icon, each a radio
/// button, the icon and its name. Crack lists its own icon and three icons
/// that are still to come; Arc's invite counter and unlock buttons have no
/// counterpart here.
struct AppIconPane: View {
    var body: some View {
        let store = AppIconStore.shared
        SettingsCardPane(spacing: 0) {
            List {
                VStack(spacing: 0) {
                    ForEach(Array(AppIconRow.all.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { AppIconRowSeparator() }
                        AppIconOptionView(row: row, isCurrent: row.icon == store.current) {
                            if let icon = row.icon { store.select(icon) }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(height: 515)
            .clipShape(Self.listShape)
            .overlay(Self.listShape.stroke(Color(nsColor: ShortcutRecorderPalette.gray7), lineWidth: 1))
            .frame(minWidth: 375, maxWidth: 375, alignment: .leading)
        }
    }

    private static let listShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
}

/// A row of the list: an icon, or a place kept for one that is not ready.
private enum AppIconRow: Identifiable {
    case icon(CrackAppIcon)
    case comingSoon(Int)

    static let all: [AppIconRow] = CrackAppIcon.allCases.map(AppIconRow.icon) + (1...3).map(AppIconRow.comingSoon)

    var id: String {
        switch self {
        case .icon(let icon): return icon.storedName
        case .comingSoon(let index): return "comingSoon.\(index)"
        }
    }

    var icon: CrackAppIcon? {
        if case .icon(let icon) = self { return icon }
        return nil
    }

    var title: String { icon?.displayName ?? "Coming Soon" }
}

/// Between two rows: 8 pt, a divider inset 24 pt on both sides, 8 pt.
private struct AppIconRowSeparator: View {
    var body: some View {
        Spacer().frame(minHeight: 8, maxHeight: 8)
        VStack { Divider() }.padding(.horizontal, 24)
        Spacer().frame(minHeight: 8, maxHeight: 8)
    }
}

private struct AppIconOptionView: View {
    let row: AppIconRow
    let isCurrent: Bool
    let select: () -> Void

    private static let titleFont = Font.system(size: 14, weight: .semibold)
    private static let subLabelFont = Font.system(size: 11, weight: .semibold)

    var body: some View {
        VStack {
            HStack(spacing: 8) {
                // A row that cannot be chosen has its radio button disabled,
                // as Arc's locked icons have.
                AppIconRadioButton(isOn: Binding(get: { isCurrent }, set: { _ in select() }))
                    .disabled(row.icon == nil)
                Spacer().frame(minWidth: 4, maxWidth: 4)
                preview
                Spacer().frame(minWidth: 4, maxWidth: 4)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(row.title).font(Self.titleFont)
                            .foregroundColor(row.icon == nil ? .secondary : nil)
                            .help(row.title)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if isCurrent {
                        Text("Current Icon".uppercased()).font(Self.subLabelFont)
                            .foregroundColor(.accentColor)
                            .help("Current Icon")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity)
        }
        .contentShape(Rectangle())
        .onTapGesture { if row.icon != nil { select() } }
    }

    /// The icon at 64 pt. Arc draws a locked icon as a disabled preview with a
    /// white lock symbol over it; a row without an icon gets a plain gray tile
    /// on the macOS icon grid and a question mark in the lock's place.
    @ViewBuilder private var preview: some View {
        // Reading the revision draws the icon again when the system icon style changes.
        let _ = AppIconStore.shared.styleRevision
        ZStack {
            if let image = row.icon?.previewImage(pointSize: 64) {
                Image(nsImage: image).interpolation(.high).antialiased(true).resizable()
                    .frame(width: 64, height: 64)
            } else {
                RoundedRectangle(cornerRadius: 11.5, style: .continuous)
                    .fill(Color(nsColor: .tertiaryLabelColor))
                    .frame(width: 51.5, height: 51.5)
                    .frame(width: 64, height: 64)
                Image(systemName: "questionmark")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(.white)
            }
        }
    }
}

/// Arc's radio group button in the form this list uses: only the circle, in
/// a row 67 pt high. A 1.5 pt ring over a white disc, and a 14 pt dot in the
/// button color when on.
private struct AppIconRadioButton: View {
    @Binding var isOn: Bool

    private static let selection = ManagedSpaceProfileControl.assetColor("PrimaryButtonFace", bundle: "ARCUI_ARCUI")

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack {
                Circle().inset(by: 0.75)
                    .stroke(isOn ? Self.selection : Color.black.opacity(0.25), lineWidth: 1.5)
                    .background(Circle().fill(Color.white))
                if isOn {
                    Circle().foregroundColor(Self.selection)
                        .frame(width: 14, height: 14)
                }
            }
            .frame(width: 22, height: 22)
            .frame(height: 67)
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}
