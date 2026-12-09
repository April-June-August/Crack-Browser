import AppKit
import SwiftUI

/// Arc's sidebar typography.
enum SidebarTypography {
    static let nativeTab = NSFont.systemFont(ofSize: 14, weight: .regular)
    static let tab = Font.system(size: 14, weight: .regular)
    static let folder = Font.system(size: 14, weight: .semibold)
    static let space = Font.system(size: 13, weight: .semibold)
    static let nativeSubtitle = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let subtitle = Font.system(size: 11, weight: .regular)
    static let address = Font.system(size: 13, weight: .regular)
    // CommandBar's placeholderFont -> BaseModels' weight-7 font dependency.
    // Use the same native family conversion instead of assuming an SF weight.
    static let addressPlaceholder = Font(weightedSystemFont(size: 13, weight: 7))
    private static func weightedSystemFont(size: CGFloat, weight: Int) -> NSFont {
        let base = NSFont.systemFont(ofSize: size)
        return base.familyName.flatMap {
            NSFontManager.shared.font(withFamily: $0, traits: [], weight: weight, size: base.pointSize)
        } ?? base
    }
    // CrackTooltipLabel: base system font -> NSFontManager weight 7 -> 12 pt.
    static let tooltip: NSFont = {
        let base = NSFont.systemFont(ofSize: 13)
        let weighted = base.familyName.flatMap {
            NSFontManager.shared.font(withFamily: $0, traits: [], weight: 7, size: base.pointSize)
        } ?? base
        return NSFontManager.shared.convert(weighted, toSize: 12)
    }()
    static let tooltipSubtitle = nativeSubtitle
    static let tooltipKeyCap: NSFont = {
        let manager = NSFontManager.shared
        let bold = manager.convert(NSFont.systemFont(ofSize: 13), toHaveTrait: .boldFontMask)
        return manager.convert(bold, toSize: 10)
    }()

    static func secondary(_ dark: Bool) -> Color { (dark ? Color.white : .black).opacity(0.5) }
    static func tertiary(_ dark: Bool) -> Color { (dark ? Color.white : .black).opacity(0.3) }
    static func sidebarForeground(_ dark: Bool) -> Color { (dark ? Color.white : .black).opacity(dark ? 0.45 : 0.3) }
}
