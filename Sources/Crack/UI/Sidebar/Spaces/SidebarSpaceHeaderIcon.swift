import AppKit
import CoreText
import SwiftUI

/// Space titles give the native image view the entire icon slot. AppKit centers
/// the image at its intrinsic size and scales it down only when necessary.
@MainActor
struct SidebarSpaceHeaderIcon: NSViewRepresentable {
    let icon: SidebarCustomIcon
    let tint: Color

    func makeNSView(context: Context) -> Surface {
        Surface()
    }

    func updateNSView(_ view: Surface, context: Context) {
        let image = Self.image(for: icon)
        if view.imageView.image !== image { view.imageView.image = image }
        let color = NSColor(tint)
        if view.imageView.contentTintColor != color { view.imageView.contentTintColor = color }
    }

    final class Surface: NSView {
        let imageView = NSImageView()

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            addSubview(imageView)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            // Arc gives the inner image view the slot's bounds. Bridging the
            // image view directly makes SwiftUI expand for its symbol insets.
            imageView.frame = bounds
        }
    }

    static func image(for icon: SidebarCustomIcon) -> NSImage? {
        let key: NSString
        let image: NSImage?
        switch icon {
        case .icon(let name):
            key = "icon:\(name)" as NSString
            if let cached = images.object(forKey: key) { return cached }
            image = CrackIconResources.image(named: name, size: 16).flatMap { original in
                if original.isTemplate { return original }
                guard let template = original.copy() as? NSImage else { return nil }
                template.isTemplate = true
                return template
            }
        case .symbol(let name):
            key = "symbol:\(name)" as NSString
            if let cached = images.object(forKey: key) { return cached }
            image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        case .emoji(let value):
            key = "emoji:\(value)" as NSString
            if let cached = images.object(forKey: key) { return cached }
            image = emojiImage(value)
        }
        if let image { images.setObject(image, forKey: key) }
        return image
    }

    private static let images = NSCache<NSString, NSImage>()
    private static let emojiFont: NSFont = {
        // Arc uses the bundled Icomoon face and lets AppKit supply emoji glyphs.
        let fontURL = CrackIconResources.root.appendingPathComponent("Fonts/icomoon.ttf")
        CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, nil)
        return NSFont(name: "icomoon", size: 14) ?? NSFont.systemFont(ofSize: 14)
    }()

    private static func emojiImage(_ value: String) -> NSImage? {
        let text = NSAttributedString(string: value, attributes: [.font: emojiFont])
        let size = text.size()
        let side = 2 * ceil(1.1 * max(size.width, size.height) / 2)
        guard side > 0 else { return nil }

        // Center the actual glyph ink in the image and draw at the original point size.
        let unlimited = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let ink = text.boundingRect(with: unlimited, options: .usesDeviceMetrics)
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            text.draw(at: NSPoint(x: rect.width / 2 - ink.midX, y: rect.height / 2 - ink.midY))
            return true
        }
    }
}
