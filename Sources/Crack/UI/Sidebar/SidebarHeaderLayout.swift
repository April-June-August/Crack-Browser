import CoreGraphics

/// How much room the sidebar header has, decided from the sidebar's width as
/// in Arc. Below 212 pt the header is narrow. Below the width of a row of four
/// Space dock items (insets 8 + 8, four 47 pt items, three 8 pt gaps) it is
/// compact. Otherwise it is regular.
enum SidebarHeaderWidthLayout: Equatable {
    case regular, compact, narrow

    static let narrowBelow: CGFloat = 212
    static let compactBelow: CGFloat = 8 + 8 + 4 * 47 + 3 * 8

    init(width: CGFloat) {
        if width < Self.narrowBelow { self = .narrow }
        else if width < Self.compactBelow { self = .compact }
        else { self = .regular }
    }

    /// The URL pill's placeholder. Only this text changes in a compact header.
    var addressPlaceholder: String {
        self == .regular ? "Search or Enter URL…" : "Search…"
    }
}

/// Which header buttons show and how large they are. A narrow header with the
/// navigation buttons drops the sidebar toggle and every reload control and
/// adds a More button; its buttons are 28 pt with 14 pt glyphs and no gaps.
/// Compact keeps the regular buttons.
struct SidebarHeaderButtonLayout: Equatable {
    var showsSidebarToggle: Bool
    var showsReload: Bool
    var showsMore: Bool
    var buttonSize: CGFloat
    var glyphSize: CGFloat
    var spacing: CGFloat

    /// `showsNavigation` is Arc's windowContent button type: the header carries
    /// back, forward and reload.
    init(widthLayout: SidebarHeaderWidthLayout, showsNavigation: Bool) {
        let narrow = widthLayout == .narrow
        showsSidebarToggle = !(narrow && showsNavigation)
        showsReload = !narrow
        showsMore = narrow && showsNavigation
        buttonSize = narrow ? 28 : 32
        glyphSize = narrow ? 14 : 16
        spacing = narrow ? 0 : 2
    }
}
