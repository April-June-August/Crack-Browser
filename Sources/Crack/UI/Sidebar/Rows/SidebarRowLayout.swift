import Foundation

/// Horizontal geometry shared by the native host and its SwiftUI row content.
enum SidebarRowLayout {
    static let horizontalCellInset: CGFloat = 10
    // Arc's cell coordinates: icon container x=14, width=24; title x=44.
    // Crack's hosting cell already starts 10 points inside the list. Convert
    // coordinates once instead of adding Arc's inset to that existing margin.
    // Tab's native 4-point custom spacing + 2-point title inset flatten to 6.
    static let contentLeading: CGFloat = 14 - horizontalCellInset
    static let iconContainer: CGFloat = 24
    static let titleGap: CGFloat = 6
    /// RegionalTabCellBackground centers its boundary around the actual
    /// favicon: image.width + 2 * image.minX relative to the selection plate.
    static let pinnedIconRegionWidth = 2 * contentLeading + iconContainer
}
