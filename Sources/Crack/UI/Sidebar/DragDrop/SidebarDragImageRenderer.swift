import AppKit
import SwiftUI

/// CEF/SwiftUI transport adaptation for Arc's independent stateful NSView
/// snapshot. The destination owns caching by session/size; this does not
/// create a window, start a drag, or change the application appearance.
@MainActor
enum SidebarDragImageRenderer {
    static func render<Content: View>(_ content: Content, size: CGSize,
                                     environment: EnvironmentValues) -> NSImage? {
        let scale = environment.displayScale
        let pixelWidth = (size.width * scale).rounded(.up)
        let pixelHeight = (size.height * scale).rounded(.up)
        guard size.width.isFinite, size.height.isFinite, scale.isFinite,
              size.width > 0, size.height > 0, scale > 0,
              pixelWidth.isFinite, pixelHeight.isFinite,
              pixelWidth < CGFloat(Int.max), pixelHeight < CGFloat(Int.max) else { return nil }
        let host = TransparentHostingView(rootView: content
            .environment(\.self, environment)
            .frame(width: size.width, height: size.height)
            .transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        host.appearance = NSAppearance(named: environment.colorScheme == .dark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        // A detached NSView has no backing window and otherwise allocates one
        // pixel per point. Keep logical bounds unchanged and give cacheDisplay
        // an explicit Retina bitmap with the same point-size metadata.
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: Int(pixelWidth), pixelsHigh: Int(pixelHeight), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }

    private final class TransparentHostingView<Content: View>: NSHostingView<Content> {
        override var isOpaque: Bool { false }
    }
}
