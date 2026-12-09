import AppKit
import CoreText
import CoreImage
import SwiftUI

/// Resources from Arc. Original bundle, asset and enum names are retained;
/// rendering never depends on an installed copy of Arc.
@MainActor
enum CrackIconResources {
    struct Glyph: Decodable { var font: String?; var glyphName: String?; var codepoint: UInt16?; var asset: String? }
    struct Catalog: Decodable { var space: [String]; var folder: [String]; var icons: [String: Glyph] }
    struct Emoji: Decodable, Identifiable {
        var emoji: String
        var description: String
        var category: String
        var aliases: [String]
        var tags: [String]
        var skin_tones: Bool?
        var id: String { emoji }
        var keywords: String { ([description] + aliases + tags).joined(separator: " ") }
    }
    static let root: URL = {
        if let override = ProcessInfo.processInfo.environment["CRACK_ASSETS"] { return URL(fileURLWithPath: override) }
        return Bundle.main.resourceURL!.appendingPathComponent("CrackAssets")
    }()
    static let catalog: Catalog = read("sidebar-icon-catalog.json") ?? Catalog(space: [], folder: [], icons: [:])
    static let emojis: [Emoji] = read("emojis.json") ?? []
    private static var images: [String: NSImage] = [:]
    private static let fonts: [String: CTFont] = {
        var result: [String: CTFont] = [:]
        for name in ["ionicons", "icomoon"] {
            let url = root.appendingPathComponent("Fonts/\(name).ttf")
            if let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor], let descriptor = descriptors.first {
                result[name] = CTFontCreateWithFontDescriptor(descriptor, 100, nil)
            }
        }
        return result
    }()
    private static func read<T: Decodable>(_ file: String) -> T? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(file)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func image(named name: String, size: CGFloat = 16) -> NSImage? {
        if let spec = catalog.icons[name], let code = spec.codepoint, let font = spec.font {
            return glyph(code, font: font, size: size)
        }
        return asset(name)
    }

    static func nsImage(for icon: SidebarCustomIcon?, size: CGFloat) -> NSImage? {
        switch icon {
        case .icon(let name): return image(named: name, size: size)
        case .symbol(let name): return NSImage(systemSymbolName: name, accessibilityDescription: nil)
        case .emoji(let value):
            let text = NSAttributedString(string: value, attributes: [.font: NSFont.systemFont(ofSize: size)])
            let textSize = text.size()
            guard textSize.width > 0, textSize.height > 0 else { return nil }
            return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                // Font point size is not the emoji's layout width/height. Fit the
                // complete shaped string, including flags and ZWJ sequences.
                let scale = min(rect.width / textSize.width, rect.height / textSize.height)
                context.saveGState()
                context.translateBy(x: (rect.width - textSize.width * scale) / 2,
                                    y: (rect.height - textSize.height * scale) / 2)
                context.scaleBy(x: scale, y: scale)
                text.draw(at: .zero)
                context.restoreGState()
                return true
            }
        case nil: return nil
        }
    }

    private static let monochromeContext = CIContext(options: [.useSoftwareRenderer: false])

    /// The Space dock passes 12 pt to the emoji font, not a 12-by-12 destination;
    /// the even square is floor(max(text.size) * 1.1 / 2) * 2.
    /// Keep this separate from the explicit fit requested by other icon hosts.
    static func dockImage(for icon: SidebarCustomIcon?, inactive: Bool = false, isDark: Bool = false) -> NSImage? {
        guard case .emoji(let value) = icon else { return nsImage(for: icon, size: 14) }
        let key = "dockEmoji:\(value):\(inactive):\(isDark)"
        if let cached = images[key] { return cached }
        let font = fonts["icomoon"].map { CTFontCreateCopyWithAttributes($0, 12, nil, nil) as NSFont }
            ?? NSFont.systemFont(ofSize: 12)
        let text = NSAttributedString(string: value, attributes: [.font: font])
        let measured = text.size()
        let side = floor(max(measured.width, measured.height) * 1.1 / 2) * 2
        guard side > 0 else { return nil }
        let ink = text.boundingRect(with: NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                 height: CGFloat.greatestFiniteMagnitude), options: [])
        let original = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            text.draw(at: NSPoint(x: rect.midX - ink.midX, y: rect.midY - ink.midY))
            return true
        }
        let result = inactive ? monochrome(original, isDark: isDark) ?? original : original
        images[key] = result
        return result
    }

    private static func monochrome(_ original: NSImage, isDark: Bool) -> NSImage? {
        guard let data = original.tiffRepresentation, let source = CIImage(data: data),
              let filter = CIFilter(name: "CIColorMonochrome") else { return nil }
        let gray = isDark ? 0.8 : 0.5
        filter.setValue(source, forKey: kCIInputImageKey)
        filter.setValue(CIColor(red: gray, green: gray, blue: gray), forKey: kCIInputColorKey)
        filter.setValue(1.0, forKey: kCIInputIntensityKey)
        guard let output = filter.outputImage, let cg = monochromeContext.createCGImage(output, from: source.extent) else { return nil }
        return NSImage(cgImage: cg, size: original.size)
    }
    /// Idle emoji use CIColorMonochrome, inputIntensity=1, with neutral 0.5
    /// (light appearance) / 0.8 (dark appearance).
    static func inactiveEmoji(_ value: String, size: CGFloat, isDark: Bool) -> NSImage? {
        let key = "idleEmoji:\(value):\(size):\(isDark)"
        if let cached = images[key] { return cached }
        guard let original = nsImage(for: .emoji(value), size: size),
              let result = monochrome(original, isDark: isDark) else { return nil }
        images[key] = result
        return result
    }

    static func glyph(_ code: UInt16, font name: String = "ionicons", size: CGFloat) -> NSImage? {
        let key = "\(name):\(code):\(size)"
        if let image = images[key] { return image }
        guard let original = fonts[name] else { return nil }
        let font = CTFontCreateCopyWithAttributes(original, size, nil, nil)
        var character = code, glyph = CGGlyph()
        guard CTFontGetGlyphsForCharacters(font, &character, &glyph, 1), glyph != 0 else { return nil }
        let bounds = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, nil, 1)
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            var position = CGPoint(x: (rect.width - bounds.width) / 2 - bounds.minX,
                                   y: (rect.height - bounds.height) / 2 - bounds.minY)
            var glyph = glyph
            CTFontDrawGlyphs(font, &glyph, &position, 1, context)
            return true
        }
        image.isTemplate = true
        images[key] = image
        return image
    }

    static func asset(_ name: String, bundle: String? = nil) -> NSImage? {
        let key = "asset:\(bundle ?? ""):\(name)"
        if let image = images[key] { return image }
        for bundle in bundle.map({ [$0] }) ?? ["ARCClients_BaseAssets", "ARCUI_ARCUI", "ARC_SpaceStyleEditor"] {
            if let original = Bundle(url: root.appendingPathComponent(bundle + ".bundle")),
               let image = original.image(forResource: name) {
                images[key] = image
                return image
            }
            let folder = root.appendingPathComponent(bundle)
            let url = folder.appendingPathComponent(name + ".png")
            guard let image = NSImage(contentsOf: url) else { continue }
            let size = image.size
            for scale in [2, 3] {
                if let data = try? Data(contentsOf: folder.appendingPathComponent("\(name)@\(scale)x.png")),
                   let rep = NSBitmapImageRep(data: data) {
                    rep.size = size; image.addRepresentation(rep)
                }
            }
            images[key] = image
            return image
        }
        return nil
    }
}

struct CrackIcon: View {
    let name: String
    var size: CGFloat = 16
    var body: some View {
        if let image = CrackIconResources.image(named: name, size: size) {
            Image(nsImage: image).resizable().renderingMode(.template).aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "circle.fill").font(.system(size: size * 0.5)).frame(width: size, height: size)
        }
    }
}

struct SidebarCustomIconView: View {
    let icon: SidebarCustomIcon?
    var size: CGFloat = 16
    var body: some View {
        Group {
            switch icon {
            case .icon(let name): CrackIcon(name: name, size: size)
            case .emoji(let text):
                if let image = CrackIconResources.nsImage(for: .emoji(text), size: size) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .accessibilityLabel(text)
                }
            case .symbol(let name): Image(systemName: name).font(.system(size: size))
            case nil: Circle().frame(width: size * 0.5, height: size * 0.5)
            }
        }.frame(width: size, height: size)
    }
}

/// Arc's native folder layer geometry and four-state presentation.
struct CrackFolderIcon: View {
    var icon: SidebarCustomIcon?
    var expanded = false
    var state: SidebarFolderIconState?
    let tint: Color
    let fill: Color
    var backFill: Color?
    var size: CGFloat = 17

    var body: some View {
        SidebarFolderIcon(state: state ?? (expanded ? .expanded : .collapsed),
                          image: CrackIconResources.nsImage(for: icon, size: size),
                          stroke: NSColor(tint), backFill: NSColor(backFill ?? fill), frontFill: NSColor(fill))
            .frame(width: size, height: size)
    }
}
