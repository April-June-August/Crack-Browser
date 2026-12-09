import Foundation

/// Space dock cells cap at 34 pt, compact starts below 22 pt, inactive cells
/// bottom out at 8 pt. The focused cell keeps 22 pt. Beyond that minimum the
/// row scrolls.
struct SpaceDockLayout {
    let widths: [CGFloat]
    let compact: Bool
    let contentWidth: CGFloat
    let leading: CGFloat
    init(count: Int, selected: Int?, available: CGFloat) {
        let available = max(0, available)
        guard count > 0 else { widths = []; compact = false; contentWidth = available; leading = 0; return }
        let regular = max(8, min(34, available / CGFloat(count)))
        let isCompact = regular < 22
        compact = isCompact
        let hasFocus = selected.map { (0..<count).contains($0) } ?? false
        let other = isCompact && hasFocus && count > 1 ? max(8, (available - 22) / CGFloat(count - 1)) : regular
        widths = (0..<count).map { isCompact && $0 == selected ? 22 : other }
        let total = widths.reduce(0, +)
        contentWidth = max(available, total)
        leading = max(0, (available - total) / 2)
    }
}

/// The compact dock represents the destination, not the moving sidebar page.
/// Hover replaces selection only in compact mode.
struct SpaceDockItemState: Equatable {
    var selectionFactor: Double
    var highlighted: Bool

    static func resolve(index: Int, selected: Int?, hovered: Int?, position: Double,
                        compact: Bool) -> Self {
        let factor = compact
            ? ((hovered ?? selected) == index ? 1.0 : 0.0)
            : max(0, 1 - abs(Double(index) - position))
        return Self(selectionFactor: factor, highlighted: hovered == index)
    }
}

