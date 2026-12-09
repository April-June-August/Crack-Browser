import AppKit
import SwiftUI

/// Arc's native card snapshot retains its theme and content together. Crack's
/// Metal surfaces need a readable render; Legacy SwiftUI surfaces use AppKit's
/// actual native cache and color conversion. Both sit underneath the separately
/// cached foreground, so a background overlay cannot cover its rows/glyphs.
enum ManagedSpaceDragSnapshot {
    static func image(for view: NSView) -> NSImage? {
        cachedImageIncludingMetal(for: view)
    }

    static func cachedImageIncludingMetal(for view: NSView) -> NSImage? {
        view.layoutSubtreeIfNeeded()
        guard !view.bounds.isEmpty else { return nil }
        func descendants(in root: NSView) -> [NSView] {
            [root] + root.subviews.flatMap { descendants(in: $0) }
        }
        let subtree = descendants(in: view)
        let surfaces = subtree.compactMap { $0 as? ThemeMetalView }
        let legacySurfaces = subtree.compactMap { $0 as? ManagedSpaceLegacySurfaceView }
        let backings = subtree.compactMap { $0 as? ManagedSpaceCardShadowView }
        var themes: [(CGRect, CGImage)] = []
        guard let storage = view.bitmapImageRepForCachingDisplay(in: view.bounds),
              let foreground = storage.retagging(with: .sRGB) else { return nil }
        foreground.size = storage.size
        // Cache only rows/glyphs/noise. The existing native backing is painted
        // once below the theme in the final image, using its current path/fill.
        let previousHidden = backings.map { $0.backgroundLayer.isHidden }
        let foregroundImage: CGImage? = {
            let sourceAlpha = view.alphaValue
            let sourceHidden = view.isHidden
            let sourceLayerOpacity = view.layer?.opacity
            let legacyHidden = legacySurfaces.map(\.isHidden)
            let legacyLayerHidden = legacySurfaces.map { $0.layer?.isHidden }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer {
                for (surface, hidden) in zip(legacySurfaces, legacyHidden) { surface.isHidden = hidden }
                for (surface, hidden) in zip(legacySurfaces, legacyLayerHidden) {
                    if let hidden { surface.layer?.isHidden = hidden }
                }
                for (backing, hidden) in zip(backings, previousHidden) { backing.backgroundLayer.isHidden = hidden }
                view.alphaValue = sourceAlpha
                view.isHidden = sourceHidden
                if let sourceLayerOpacity { view.layer?.opacity = sourceLayerOpacity }
                CATransaction.commit()
            }
            // AppKit may already have hidden the collection layout's source.
            // Restore visibility before native material caching as well as
            // foreground caching; the snapshot represents the whole card.
            view.alphaValue = 1
            view.isHidden = false
            view.layer?.opacity = 1
            for surface in surfaces {
                guard let image = surface.nativeSnapshotImage() else { return nil }
                themes.append((view.convert(surface.bounds, from: surface), image))
            }
            for (surface, hidden) in zip(legacySurfaces, legacyHidden) where !hidden {
                guard let image = cachedLegacyImage(for: surface) else { return nil }
                themes.append((view.convert(surface.bounds, from: surface), image))
                // The complete Legacy surface includes material, gradient and
                // texture. Cache just the card content, then compose that
                // surface exactly once underneath the content.
                surface.isHidden = true
                surface.layer?.isHidden = true
            }
            for backing in backings { backing.backgroundLayer.isHidden = true }

            view.cacheDisplay(in: view.bounds, to: foreground)
            return foreground.cgImage
        }()
        guard let foregroundImage,
              let context = CGContext(data: nil, width: foreground.pixelsWide, height: foreground.pixelsHigh,
                                      bitsPerComponent: 8, bytesPerRow: foreground.pixelsWide * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: CGFloat(foreground.pixelsWide) / view.bounds.width,
                        y: CGFloat(foreground.pixelsHigh) / view.bounds.height)
        context.translateBy(x: -view.bounds.minX, y: -view.bounds.minY)
        for (backing, hidden) in zip(backings, previousHidden) where !hidden {
            guard !backing.bounds.isEmpty, let path = backing.backgroundLayer.path,
                  let fill = backing.backgroundLayer.fillColor else { continue }
            let rect = view.convert(backing.bounds, from: backing)
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / backing.bounds.width, y: rect.height / backing.bounds.height)
            context.translateBy(x: -backing.bounds.minX, y: -backing.bounds.minY)
            context.addPath(path)
            context.setFillColor(fill)
            context.fillPath()
            context.restoreGState()
        }
        for (rect, theme) in themes { context.draw(theme, in: rect) }
        // Drawing last is essential: a successful background readback is not
        // proof that the complete card snapshot retained its foreground.
        context.draw(foregroundImage, in: view.bounds)
        guard let image = context.makeImage() else { return nil }
        return clipped(image, pointSize: view.bounds.size)
    }

    /// Arc's default collection-item image uses native cacheDisplay. Legacy's
    /// NSHostingView drawingGroup is included by that path, unlike CAMetalLayer.
    /// Preserve AppKit's allocated bitmap profile: ImageRenderer's extended
    /// colors converted directly into sRGB differ from native caching for real
    /// imported negative/greater-than-one source components.
    static func cachedLegacyImage(for surface: ManagedSpaceLegacySurfaceView) -> CGImage? {
        surface.layoutSubtreeIfNeeded()
        guard !surface.bounds.isEmpty,
              let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) else { return nil }
        surface.cacheDisplay(in: surface.bounds, to: bitmap)
        return bitmap.cgImage
    }

    static func clipped(_ source: CGImage, pointSize: CGSize) -> NSImage? {
        guard pointSize.width > 0, pointSize.height > 0,
              let context = CGContext(data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
                                      bytesPerRow: source.width * 4,
                                      space: source.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: CGFloat(source.width) / pointSize.width, y: CGFloat(source.height) / pointSize.height)
        context.addPath(Path(roundedRect: CGRect(origin: .zero, size: pointSize), cornerRadius: 12, style: .continuous).cgPath)
        context.clip()
        context.draw(source, in: CGRect(origin: .zero, size: pointSize))
        guard let image = context.makeImage() else { return nil }
        return NSImage(cgImage: image, size: pointSize)
    }
}
