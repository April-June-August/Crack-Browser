import AppKit
import SwiftUI

// Library list controls following Arc's Library pages. Archived Tabs (Arc's
// archive page) and Crack's Archived Spaces page share them.

/// ARCUI asset colors the HomeButton views read (`Asset.Colors.*`). They are
/// dynamic NSColors and resolve through the view's color scheme, as in Arc.
enum LibraryArcColor {
    static let grayA6 = asset("GrayA6")
    static let grayA7 = asset("GrayA7")
    static let grayA11 = asset("GrayA11")
    static let grayA12 = asset("GrayA12")
    static let gray7 = asset("Gray7")
    /// Selected filter item text (`NSColor.textBackgroundColor`).
    static let selectedText = Color(nsColor: .textBackgroundColor)

    private static func asset(_ name: String) -> Color {
        ManagedSpaceProfileControl.assetColor(name, bundle: "ARCUI_ARCUI")
    }
}

/// The filter animation.
enum LibraryArcMotion {
    static let filter = Animation.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.3)
}

/// Rounded background shared by the header controls and filter items: a
/// continuous rounded rectangle, radius 12.
private struct LibraryArcFill: ViewModifier {
    let color: Color

    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(color))
    }
}

/// The page header without filters open: a search field and an optional
/// Filter button in `HStack(spacing: 3)`, then the active filters in a
/// `FlowLayout` with item spacing 6, all in `VStack(spacing: 6)` padded
/// horizontally 8 and vertically 10.
struct LibraryPageSearchHeader<Selected: View>: View {
    let prompt: String
    let identifier: String
    @Binding var query: String
    var onFilter: (() -> Void)?
    @ViewBuilder var selected: Selected

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 3) {
                LibraryArcSearchField(prompt: prompt, identifier: identifier, query: $query)
                if let onFilter { LibraryArcFilterButton(action: onFilter) }
            }
            selected
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
    }
}

extension LibraryPageSearchHeader where Selected == EmptyView {
    init(prompt: String, identifier: String, query: Binding<String>, onFilter: (() -> Void)? = nil) {
        self.init(prompt: prompt, identifier: identifier, query: query, onFilter: onFilter) { EmptyView() }
    }
}

/// Search field: magnifying glass and text field in `HStack(spacing: 10)`,
/// padded horizontally 10, 36 high, on a radius-12 fill whose state starts at
/// primary 10% and follows hover as 10% / 5%.
private struct LibraryArcSearchField: View {
    let prompt: String
    let identifier: String
    @Binding var query: String
    @State private var background = Color.primary.opacity(0.1)
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            // Resizable symbol, primary 40%, 15 × 15, 4.5 each side.
            Image(systemName: "magnifyingglass")
                .resizable()
                .foregroundStyle(Color.primary.opacity(0.4))
                .frame(width: 15, height: 15)
                .padding(.horizontal, 4.5)
            TextField(prompt, text: $query)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(LibraryArcColor.grayA11)
                .textFieldStyle(.plain)
                .focused($focused)
                .accessibilityIdentifier(identifier)
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .modifier(LibraryArcFill(color: background))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onHover { background = Color.primary.opacity($0 ? 0.1 : 0.05) }
    }
}

/// Filter button.
private struct LibraryArcFilterButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .resizable()
                    .frame(width: 15, height: 15)
                Text("Filter").font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(LibraryArcColor.grayA11)
            .padding(.horizontal, 10)
            .frame(height: 36)
            .modifier(LibraryArcFill(color: Color.primary.opacity(hovered ? 0.1 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// An active filter under the search field. Clicking it removes the filter.
struct LibrarySelectedFilter: View {
    let title: String
    let remove: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: remove) {
            HStack(spacing: 4) {
                Image(systemName: "xmark.circle.fill")
                    .resizable()
                    .frame(width: 14, height: 14)
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(LibraryArcColor.grayA11)
            .padding(8)
            .modifier(LibraryArcFill(color: Color.primary.opacity(hovered ? 0.1 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .arcTooltip("Remove \(title) Filter")
        .accessibilityLabel("Remove \(title) Filter")
    }
}

/// The filter panel: a title row with Done, then each section's title and its
/// items in a `FlowLayout` with item spacing 6.
struct LibraryFilterPanel<Sections: View>: View {
    let title: String
    let onDone: () -> Void
    @ViewBuilder var sections: Sections
    @State private var doneHovered = false

    var body: some View {
        VStack {
            // Title 14 bold, Done 14 medium, both GrayA11 and 36 high.
            HStack {
                Text(title)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(LibraryArcColor.grayA11)
                    .lineLimit(1)
                    .frame(height: 36)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onDone) {
                    Text("Done")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(LibraryArcColor.grayA11)
                        .frame(height: 36)
                        .padding(.horizontal, 12)
                        .modifier(LibraryArcFill(color: Color.primary.opacity(doneHovered ? 0.1 : 0.05)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { doneHovered = $0 }
            }
            .padding(.horizontal, 12)
            sections
        }
        .padding(.bottom, 6)
        .padding(.vertical, 10)
    }
}

/// One filter section: title 12 semibold GrayA11, padded 12 horizontally and
/// 8 on top, over the items padded 8 horizontally.
struct LibraryFilterSection<Items: View>: View {
    let title: String
    @ViewBuilder var items: Items

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(LibraryArcColor.grayA11)
                .padding(.horizontal, 12)
                .padding(.top, 8)
            LibraryFilterFlow { items }
                .padding(.horizontal, 8)
        }
    }
}

/// A filter item button.
struct LibraryFilterItem: View {
    let title: String
    let selected: Bool
    var icon: SidebarCustomIcon?
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { SidebarCustomIconView(icon: icon, size: 14) }
                Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .foregroundStyle(selected ? LibraryArcColor.selectedText : LibraryArcColor.grayA11)
            .modifier(LibraryArcFill(color: selected
                ? LibraryArcColor.grayA11.opacity(hovered ? 0.8 : 1)
                : Color.primary.opacity(hovered ? 0.1 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Day heading in the item list: 12 semibold GrayA11, padded 12
/// horizontally, 8 on top and 4 below.
struct LibraryListHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
            .padding(.top, 8)
            .foregroundStyle(LibraryArcColor.grayA11)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A content cell rendered as a list row. The trailing accessory is built
/// from the hover state, so the title only gives up width while the row is
/// hovered.
struct LibraryContentRow<Icon: View, Accessory: View>: View {
    let title: String
    let subtitle: String
    var selected = false
    var titleTooltip: String?
    @ViewBuilder var icon: Icon
    @ViewBuilder var accessory: (_ hovered: Bool) -> Accessory
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 24, height: 24)
            LibraryItemLabel(title: title, subtitle: subtitle, highlighted: hovered)
                .arcTooltip(titleTooltip ?? "")
            Spacer(minLength: 0)
            accessory(hovered)
        }
        // Leading and trailing 12.
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .frame(height: 56)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(selected ? LibraryArcColor.gray7 : Color.primary.opacity(hovered ? 0.1 : 0)))
        .contentShape(Rectangle())
        .padding(.horizontal, 8)
        .onHover { hovered = $0 }
    }
}

/// A row's right accessory: two accessory buttons in `HStack(spacing: 2)`,
/// 66 × 32 and opaque while hovered, 0 wide and transparent otherwise.
struct LibraryRowActions<Content: View>: View {
    let hovered: Bool
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 2) { content }
            .frame(width: hovered ? 66 : 0, height: 32)
            .opacity(hovered ? 1 : 0)
            // Crack adaptation: keep the hidden, overflowing buttons from
            // taking clicks meant for the row.
            .allowsHitTesting(hovered)
            .accessibilityHidden(!hovered)
    }
}

/// An accessory button: a 14 pt medium symbol, GrayA11 or GrayA12 while
/// hovered, on a continuous rounded fill that is GrayA6 while hovered and
/// GrayA7 while pressed. Rows pass radius 8.
struct LibraryAccessoryButton: View {
    let title: String
    let systemImage: String
    var cornerRadius: CGFloat = 8
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) { EmptyView() }
            .buttonStyle(Style(systemImage: systemImage, cornerRadius: cornerRadius, hovered: hovered))
            .focusable(false)
            .onHover { hovered = $0 }
            .arcTooltip(title)
            .accessibilityLabel(title)
    }

    private struct Style: ButtonStyle {
        let systemImage: String
        let cornerRadius: CGFloat
        let hovered: Bool

        func makeBody(configuration: Configuration) -> some View {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(configuration.isPressed ? LibraryArcColor.grayA7
                          : hovered ? LibraryArcColor.grayA6 : Color.clear))
                .foregroundStyle(hovered ? LibraryArcColor.grayA12 : LibraryArcColor.grayA11)
                .contentShape(Rectangle())
        }
    }
}

/// An empty state: hero symbol 48 high at primary 30%, an optional 17 pt
/// semibold title and a 14 pt GrayA11 subtitle at most 270 wide, in
/// `VStack(spacing: 8)`.
struct LibraryEmptyState: View {
    var title: String?
    let subtitle: String
    var systemImage = "archivebox"

    /// Arc's copy is “No results found for “…””. Without a search term (only
    /// filters applied) Crack drops the empty quotes; Arc's choice there is
    /// not traced.
    static func noResults(for query: String) -> String {
        let term = query.trimmingCharacters(in: .whitespaces)
        return term.isEmpty ? "No results found" : "No results found for “\(term)”"
    }

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .resizable()
                .scaledToFit()
                .frame(height: 48)
                .foregroundStyle(Color.primary.opacity(0.3))
            if let title {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.primary)
            }
            Text(subtitle)
                .font(.system(size: 14))
                .foregroundStyle(LibraryArcColor.grayA11)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 270)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
