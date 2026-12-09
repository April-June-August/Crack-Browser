import Foundation
import CoreGraphics

/// Arc's split cell children container, expressed in Crack's hosting-cell
/// coordinates.
enum SidebarSplitCellLayout {
    static let childInset: CGFloat = 12
    static let spacing: CGFloat = 4
    static let closeSize: CGFloat = 24
    static let closeTrailingInset: CGFloat = 18
    static let narrowChildWidth: CGFloat = 60

    static func usesChildCloseButtons(current: Bool, today: Bool, custom: Bool) -> Bool {
        current && today && !custom
    }

    static func childFrames(width: CGFloat, count: Int, hostInset: CGFloat,
                            outerCloseVisible: Bool) -> [CGRect] {
        guard count > 0 else { return [] }
        let ownerWidth = width + 2 * hostInset
        let defaultWidth = (ownerWidth - 2 * childInset - CGFloat(count - 1) * spacing) / CGFloat(count)
        // Native parent layout extends the trailing inset to W-closeX+4.
        let extendedTrailing = closeSize + closeTrailingInset + spacing
        let narrow = outerCloseVisible && defaultWidth <= narrowChildWidth
        let childWidth = narrow
            ? (ownerWidth - childInset - extendedTrailing - CGFloat(count - 1) * spacing) / CGFloat(count)
            : defaultWidth
        return (0..<count).map { index in
            let x = childInset - hostInset + CGFloat(index) * (childWidth + spacing)
            let trailingAdjustment = outerCloseVisible && !narrow && index == count - 1
                ? extendedTrailing - childInset : 0
            // SwiftUI rejects negative frames for a degenerate host; normal native widths
            // keep Arc's formula without clamping.
            return CGRect(x: x, y: 0, width: max(0, childWidth - trailingAdjustment), height: 28)
        }
    }
}
