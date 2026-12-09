import AppKit
import Combine
import SwiftUI

@MainActor
final class PortraitCaptureModel: ObservableObject {
    enum Background: Int { case custom, webContent, wallpaper }
    @Published var percentage: Double {
        didSet { defaults.set(percentage, forKey: "portraitCaptureColorPercentage") }
    }
    @Published var showWatermark: Bool {
        didSet { defaults.set(!showWatermark, forKey: "portraitCaptureHidesWatermark") }
    }
    @Published var background: Background {
        didSet { defaults.set(background.rawValue, forKey: "portraitCaptureBackground"); updateColor() }
    }
    @Published private(set) var color: NSColor = .white
    let snapshot: NSImage
    let tint: NSColor?
    let wallpaper: NSImage?
    private let defaults: UserDefaults
    private var subscription: AnyCancellable?

    static var colors: [NSColor] {
        let bundle = Bundle(url: CrackIconResources.root.appendingPathComponent("ARCClients_BaseAssets.bundle"))
        return (1...9).compactMap { NSColor(named: "ColorPickerBrand\($0)", bundle: bundle) }
    }

    init(snapshot: NSImage, tint: NSColor?, defaults: UserDefaults = .standard) {
        self.snapshot = snapshot; self.tint = tint; self.defaults = defaults
        // Arc registers 0.95 during startup. Registration provides an absent-value
        // fallback without replacing a user's saved selection, including an
        // explicitly saved zero.
        defaults.register(defaults: ["portraitCaptureColorPercentage": 0.95])
        percentage = defaults.double(forKey: "portraitCaptureColorPercentage")
        showWatermark = !defaults.bool(forKey: "portraitCaptureHidesWatermark")
        background = Background(rawValue: defaults.integer(forKey: "portraitCaptureBackground")) ?? .custom
        wallpaper = NSScreen.main.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }.flatMap(NSImage.init(contentsOf:))
        updateColor()
        // Drop the initial Published value and throttle on main with latest=true at
        // 0.05 seconds.
        subscription = $percentage.dropFirst().throttle(for: .milliseconds(50), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.updateColor() }
    }

    private func updateColor() {
        switch background {
        case .custom: color = Self.interpolated(percentage)
        case .webContent: color = tint ?? Self.interpolated(0.95)
        case .wallpaper: color = .black
        }
    }

    static func interpolated(_ position: Double) -> NSColor {
        let colors = colors
        guard !colors.isEmpty else { return .clear }
        let value = min(1, max(0, position)) * Double(colors.count - 1)
        let low = Int(value), high = min(low + 1, colors.count - 1)
        return colors[low].blended(withFraction: value - Double(low), of: colors[high]) ?? colors[low]
    }

    func render() -> NSImage? {
        PortraitCaptureRenderer.render(image: snapshot, color: color,
                                       wallpaper: background == .wallpaper ? wallpaper : nil,
                                       watermark: showWatermark)
    }
}

struct PortraitCaptureView: View {
    @ObservedObject var model: PortraitCaptureModel
    let onCapture: (NSImage) -> Void
    @State private var watermarkHovered = false

    var body: some View {
        VStack(spacing: 8) {
            Button {
                if let image = model.render() { onCapture(image) }
            } label: {
                Text("Capture in Portrait Mode").frame(maxWidth: .infinity, minHeight: 32)
            }
            .keyboardShortcut(.return, modifiers: [])
            .buttonStyle(PortraitCapturePrimaryStyle())
            ZStack(alignment: .bottomLeading) {
                PortraitCaptureBackdrop(color: model.color, wallpaper: model.background == .wallpaper ? model.wallpaper : nil)
                    .frame(height: 128)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        Image(nsImage: model.snapshot).resizable().aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 140, maxHeight: 96)
                            .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
                            .padding(2.5)
                            .background(.white.opacity(0.4), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .shadow(color: .black.opacity(0.15), radius: 4)
                    }
                Button { model.showWatermark.toggle() } label: {
                    if let icon = CrackIconResources.asset(model.showWatermark ? "window-screenshot-watermark-on" : "window-screenshot-watermark-off", bundle: "ARC_ContentPanel") {
                        Image(nsImage: icon).renderingMode(.template)
                    }
                }
                .buttonStyle(.plain)
                .frame(width: 32, height: 32)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .opacity(watermarkHovered ? 1 : 0.7)
                .onHover { watermarkHovered = $0 }
                .arcTooltip(model.showWatermark ? "Hide Watermark" : "Show Watermark")
                .padding(4)
            }
            HStack(spacing: 12) {
                backgroundButton(.webContent, help: "Use Page Color") {
                    Circle().fill(Color(nsColor: model.tint ?? .clear))
                }
                PortraitCaptureSlider(model: model)
                backgroundButton(.wallpaper, help: "Use Desktop Wallpaper") {
                    if let image = model.wallpaper { Image(nsImage: image).resizable().scaledToFill() }
                    else { Circle().fill(.tertiary) }
                }
            }
        }
        .padding(10)
        .frame(width: 264)
    }

    private func backgroundButton<Content: View>(_ value: PortraitCaptureModel.Background, help: String,
                                                 @ViewBuilder content: () -> Content) -> some View {
        Button { model.background = value } label: {
            content().frame(width: 17, height: 17).clipShape(Circle())
                .overlay(Circle().strokeBorder(.primary.opacity(model.background == value ? 1 : 0.2), lineWidth: 1))
        }.buttonStyle(.plain).arcTooltip(help)
    }
}

private struct PortraitCaptureSlider: View {
    @ObservedObject var model: PortraitCaptureModel
    @State private var pressed = false
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                LinearGradient(colors: PortraitCaptureModel.colors.map(Color.init(nsColor:)), startPoint: .leading, endPoint: .trailing)
                    .frame(height: 12)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(.black.opacity(0.2), lineWidth: 1).frame(height: 12))
                Circle().fill(.white).frame(width: 24, height: 24)
                    .shadow(color: .black.opacity(0.1), radius: 2)
                    .offset(x: (geometry.size.width - 24) * min(1, max(0, model.percentage)))
            }
            .frame(height: 24)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                pressed = true
                model.background = .custom
                model.percentage = min(1, max(0, value.location.x / geometry.size.width))
            }.onEnded { _ in pressed = false })
        }.frame(width: 176, height: 24)
    }
}

private struct PortraitCapturePrimaryStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let dark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let bundle = Bundle(url: CrackIconResources.root.appendingPathComponent("ARCUI_ARCUI.bundle"))
        let base = dark ? Color(nsColor: NSColor(named: "Gray1", bundle: bundle) ?? .clear)
            : Color(.sRGB, white: configuration.isPressed ? 0.88 : 1, opacity: 1)
        // The primary skeuomorphic button's label inherits typography from the host;
        // it does not set a font.
        configuration.label
            .foregroundStyle((dark ? Color.white : .black).opacity(isEnabled ? 0.8 : 0.3))
            .background {
                shape.fill(base.opacity(dark && configuration.isPressed ? 0.88 : 1))
                    .overlay {
                        LinearGradient(colors: [.white, .black.opacity(0.22)], startPoint: .top, endPoint: .bottom)
                            .opacity(dark ? 0.08 : 0.13)
                            .clipShape(shape)
                    }
            }
            .overlay {
                shape.inset(by: -0.5).stroke(.white.opacity(dark ? 0.22 : 0.08), lineWidth: 1)
            }
            .overlay {
                if isEnabled {
                    shape.inset(by: -0.25).stroke(.black.opacity(dark ? 0.87 : 0.5), lineWidth: 0.25)
                }
            }
    }
}

private struct PortraitCaptureBackdrop: View {
    let color: NSColor
    let wallpaper: NSImage?
    var body: some View {
        if let wallpaper { Image(nsImage: wallpaper).resizable() }
        else {
            ZStack {
                Color(nsColor: color)
                LinearGradient(colors: [Color(nsColor: PortraitCaptureRenderer.rotated(color, -30)).opacity(0.95), .clear],
                               startPoint: .bottomLeading, endPoint: .topTrailing).blendMode(.hardLight)
                LinearGradient(colors: [Color(nsColor: PortraitCaptureRenderer.rotated(color, 30)).opacity(0.95), .clear],
                               startPoint: .topTrailing, endPoint: .bottomLeading).blendMode(.softLight)
                LinearGradient(colors: [.white.opacity(0.95), .clear], startPoint: .top, endPoint: .bottom).blendMode(.softLight)
            }
        }
    }
}

@MainActor
enum PortraitCaptureRenderer {
    static func rotated(_ color: NSColor, _ degrees: Double) -> NSColor {
        let source = color.usingColorSpace(.extendedSRGB) ?? color
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        source.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let hue = (h + degrees / 360).truncatingRemainder(dividingBy: 1)
        return NSColor(hue: hue < 0 ? hue + 1 : hue, saturation: s, brightness: b, alpha: a)
    }

    /// Never enlarge source pixels; fit its longest dimension to 2160, ceil both
    /// dimensions, then add 384 in each dimension.
    static func render(image: NSImage, color: NSColor, wallpaper: NSImage?, watermark: Bool) -> NSImage? {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = CGFloat(source.width), h = CGFloat(source.height)
        let fit = min(1, 2160 / w, 2160 / h)
        let pageSize = NSSize(width: ceil(w * fit), height: ceil(h * fit))
        let size = NSSize(width: pageSize.width + 384, height: pageSize.height + 384)
        let scale = NSScreen.main?.backingScaleFactor ?? 1
        // Arc's native NSImage drawing context produces Display P3 output on
        // this platform. Keep a tagged P3 bitmap rather than device-RGB pixels.
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
              let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = graphics
        context.scaleBy(x: scale, y: scale)
        let canvas = NSRect(origin: .zero, size: size)
        if let wallpaper { wallpaper.draw(in: canvas) }
        else {
            context.setFillColor(color.cgColor); context.fill(canvas)
            let rgb = color.usingColorSpace(.sRGB) ?? .white
            let bright = rgb.redComponent >= 0.8 && rgb.greenComponent >= 0.8 && rgb.blueComponent >= 0.8
            let alpha: CGFloat = bright ? 0.07 : 0.95
            gradient(context, color: bright ? .black : rotated(color, -30), alpha: alpha, start: .zero,
                     end: NSPoint(x: size.width, y: size.height), mode: .hardLight)
            gradient(context, color: bright ? .black : rotated(color, 30), alpha: alpha, start: NSPoint(x: size.width, y: size.height), end: .zero, mode: .softLight)
            gradient(context, color: bright ? .black : .white, alpha: alpha, start: NSPoint(x: 0, y: size.height), end: .zero, mode: bright ? .normal : .softLight)
        }
        context.setBlendMode(.normal)
        let page = NSRect(x: 192, y: 192, width: pageSize.width, height: pageSize.height)
        NSColor.white.withAlphaComponent(0.6).setStroke()
        let outerStroke = NSBezierPath(roundedRect: NSRect(x: 184, y: 184, width: size.width - 384 + 16, height: size.height - 384 + 16), xRadius: 10, yRadius: 10)
        outerStroke.lineWidth = 1; outerStroke.stroke()
        if watermark, let bundle = Bundle(url: CrackIconResources.root.appendingPathComponent("ARC_CaptureSource.bundle")),
           let mark = bundle.image(forResource: "ArcCaptureWatermark") {
            let sourceColor = color.usingColorSpace(.sRGB) ?? .white
            let target = NSRect(x: (size.width - mark.size.width) * 0.5, y: 96 - mark.size.height * 0.5,
                                width: mark.size.width, height: mark.size.height)
            let luminance = wallpaper == nil
                ? sourceColor.redComponent * 0.299 + sourceColor.greenComponent * 0.587 + sourceColor.blueComponent * 0.114
                : context.makeImage().map { sampledLuminance(NSBitmapImageRep(cgImage: $0), rect: target, scale: scale) } ?? 0
            let darkInk = luminance >= 0.75
            let tinted = NSImage(size: mark.size, flipped: false) { rect in
                mark.draw(in: rect)
                (darkInk ? NSColor.black : .white).setFill(); rect.fill(using: .sourceIn)
                return true
            }
            tinted.draw(in: target, from: .zero, operation: .sourceOver, fraction: darkInk ? 0.45 : 0.75)
        }
        NSGraphicsContext.saveGraphicsState()
        context.setShadow(offset: CGSize(width: 0, height: -4), blur: 16, color: NSColor.black.cgColor)
        NSColor.white.withAlphaComponent(0.5).setFill()
        NSBezierPath(roundedRect: page.insetBy(dx: -8, dy: -8), xRadius: 10, yRadius: 10).fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: page, xRadius: 6, yRadius: 6).addClip()
        NSImage(cgImage: source, size: NSSize(width: w, height: h)).draw(in: page)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.restoreGraphicsState()
        guard let rendered = context.makeImage() else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: rendered)
        bitmap.size = size
        let result = NSImage(size: size); result.addRepresentation(bitmap)
        return result
    }

    private static func sampledLuminance(_ bitmap: NSBitmapImageRep, rect: CGRect, scale: CGFloat) -> CGFloat {
        let minX = max(0, Int(rect.minX * scale)), maxX = min(bitmap.pixelsWide, Int(rect.maxX * scale))
        let minY = max(0, bitmap.pixelsHigh - Int(rect.maxY * scale))
        let maxY = min(bitmap.pixelsHigh, bitmap.pixelsHigh - Int(rect.minY * scale))
        var sum: CGFloat = 0
        var count = 0
        for y in minY..<maxY { for x in minX..<maxX {
            if let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                sum += c.redComponent * 0.299 + c.greenComponent * 0.587 + c.blueComponent * 0.114
                count += 1
            }
        } }
        return count == 0 ? 0 : sum / CGFloat(count)
    }

    private static func gradient(_ context: CGContext, color: NSColor, alpha: CGFloat, start: CGPoint, end: CGPoint, mode: CGBlendMode) {
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.displayP3),
                                        colors: [color.withAlphaComponent(alpha).cgColor, color.withAlphaComponent(0).cgColor] as CFArray,
                                        locations: [0, 1]) else { return }
        context.setBlendMode(mode); context.drawLinearGradient(gradient, start: start, end: end, options: [])
    }
}
