import AppKit

struct FavoriteResolvedIcon {
    let image: NSImage
    let sourceKey: String
}

/// The ordinary tab's central icon and spatial effect share the same raw
/// image, before SwiftUI template tinting or the old one-color flip heuristic.
@MainActor
enum FavoriteIconSourceResolver {
    private final class CustomKey: NSObject {
        let icon: SidebarCustomIcon
        init(_ icon: SidebarCustomIcon) { self.icon = icon }
        override var hash: Int { icon.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? CustomKey)?.icon == icon }
    }
    private static let customImages = NSCache<CustomKey, NSImage>()

    static func resolve(item: SidebarItem, favicons: FaviconCache) -> FavoriteResolvedIcon? {
        guard let tab = item.tab else { return nil }
        if let custom = item.customIcon {
            let key = CustomKey(custom)
            let image = customImages.object(forKey: key) ?? CrackIconResources.nsImage(for: custom, size: 16)
            if let image {
                customImages.setObject(image, forKey: key)
                return FavoriteResolvedIcon(image: image, sourceKey: "glyph:\(String(reflecting: custom))")
            }
        }
        var seen = Set<String>()
        for key in [tab.customIconKey, tab.faviconKey, tab.pinnedFaviconKey].compactMap({ $0 }) where seen.insert(key).inserted {
            if let image = favicons.image(forKey: key) {
                return FavoriteResolvedIcon(image: image, sourceKey: "image:\(key)")
            }
        }
        return nil
    }
}
