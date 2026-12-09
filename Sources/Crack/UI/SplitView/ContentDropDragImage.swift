import AppKit

/// Arc's content destination replaces the row image with a separate card.
/// The caller supplies the prospective pane size, not the sidebar row size.
@MainActor
enum ContentDropDragImage {
    static func size(for paneSize: NSSize) -> NSSize? {
        guard paneSize.width.isFinite, paneSize.height.isFinite,
              paneSize.width > 0, paneSize.height > 0 else { return nil }
        let longest: CGFloat = 250
        if paneSize.width > paneSize.height {
            return NSSize(width: longest, height: longest / (paneSize.width / paneSize.height))
        }
        return NSSize(width: longest / (paneSize.height / paneSize.width), height: longest)
    }

    static func image(title: String, icon: NSImage, paneSize: NSSize,
                      appearance: NSAppearance? = nil) -> NSImage? {
        guard let size = size(for: paneSize) else { return nil }
        let card = ContentDragPlaceholderView(title: title, icon: icon, appearance: appearance)
        card.frame = NSRect(origin: .zero, size: size)
        card.layoutSubtreeIfNeeded()
        card.updateLayer()
        guard let bitmap = card.bitmapImageRepForCachingDisplay(in: card.bounds) else { return nil }
        card.cacheDisplay(in: card.bounds, to: bitmap)
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }
}
