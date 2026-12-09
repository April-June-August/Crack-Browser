import AppKit
import SwiftUI

/// Values consumed by Arc's Legacy StyleView, not the main window's Metal
/// RenderModel. Raw NSColors retain the imported color space and alpha.
struct ManagedSpaceThemeConfiguration {
    var style: ThemeBackgroundStyle
    var baseColors: [NSColor]
    var overlayColors: [NSColor]
    var intensity: Double
    var noise: Double
    var noiseStyle: String
    var translucencyStyle: String?
    var dark: Bool

    var colorOpacity: Double { 0.2 + 0.55 * intensity }
    var underlayOpacity: Double { min(colorOpacity, 0.5) * (dark ? 0.35 : 1) }
    var material: NSVisualEffectView.Material? {
        switch translucencyStyle {
        case "light": NSVisualEffectView.Material(rawValue: 1)
        case "dark": NSVisualEffectView.Material(rawValue: 2)
        case "auto": NSVisualEffectView.Material(rawValue: 12)
        default: nil
        }
    }
}

/// Manage uses WindowBackgroundViewLegacy even when the browser's outer
/// background uses the Metal renderer. Its local material samples the window
/// backdrop independently from the gradient behind the Home page.
struct ManagedSpaceThemeBackground: View {
    let configuration: ManagedSpaceThemeConfiguration
    let noiseTexture: NSImage
    @StateObject private var activity = WindowThemeActivity()

    var body: some View {
        ManagedSpaceLegacySurface(configuration: configuration, noiseTexture: noiseTexture, active: activity.isActive)
            .background(WindowThemeActivityAttachment(activity: activity))
            .allowsHitTesting(false)
    }
}

private struct ManagedSpaceLegacySurface: NSViewRepresentable {
    let configuration: ManagedSpaceThemeConfiguration
    let noiseTexture: NSImage
    let active: Bool
    func makeNSView(context: Context) -> ManagedSpaceLegacySurfaceView { ManagedSpaceLegacySurfaceView() }
    func updateNSView(_ view: ManagedSpaceLegacySurfaceView, context: Context) {
        view.configure(configuration: configuration, noiseTexture: noiseTexture, active: active)
    }
}

/// Explicit native ownership lets the drag transport capture these same
/// SwiftUI values rather than trying to cache a GPU drawingGroup indirectly.
final class ManagedSpaceLegacySurfaceView: NSView {
    let backdrop = NSVisualEffectView()
    private var host: NSHostingView<ManagedSpaceLegacyStyleView>?
    private var configuration: ManagedSpaceThemeConfiguration?
    private var noiseTexture: NSImage?
    private var active = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        backdrop.blendingMode = .behindWindow
        backdrop.state = .followsWindowActiveState
        backdrop.isEmphasized = true
        backdrop.autoresizingMask = [.width, .height]
        addSubview(backdrop)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(configuration: ManagedSpaceThemeConfiguration, noiseTexture: NSImage, active: Bool) {
        self.configuration = configuration
        self.noiseTexture = noiseTexture
        self.active = active
        backdrop.isHidden = configuration.material == nil
        if let material = configuration.material { backdrop.material = material }
        backdrop.appearance = nil
        let content = ManagedSpaceLegacyStyleView(configuration: configuration, noiseTexture: noiseTexture, active: active)
        if let host { host.rootView = content }
        else {
            let host = NSHostingView(rootView: content)
            host.sizingOptions = []
            // The colors fill the same bounds as the backdrop. A nested hosting
            // view otherwise takes the window's titlebar safe area and starts
            // the colors below it, leaving a material-only strip at the top of
            // the Little window (the outer .ignoresSafeArea() does not reach here).
            host.safeAreaRegions = []
            host.autoresizingMask = [.width, .height]
            addSubview(host)
            self.host = host
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        backdrop.frame = bounds
        host?.frame = bounds
    }

    /// The style image is rendered from the same view graph, including its
    /// opacity-before-drawingGroup boundary. Native material
    /// caching remains AppKit's responsibility; no substitute fill is added.
    func nativeSnapshotImage() -> CGImage? {
        guard let configuration, let noiseTexture, !bounds.isEmpty else { return nil }
        layoutSubtreeIfNeeded()
        let scale = window?.backingScaleFactor ?? 1
        guard let colors = ManagedSpaceLegacyStyleView.image(configuration: configuration, noiseTexture: noiseTexture,
                                                             active: active, size: bounds.size, scale: scale) else { return nil }
        guard !backdrop.isHidden else { return colors }
        guard let bitmap = backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds),
              let sRGB = bitmap.retagging(with: .sRGB) else { return nil }
        sRGB.size = bitmap.size
        backdrop.cacheDisplay(in: backdrop.bounds, to: sRGB)
        guard let material = sRGB.cgImage,
              let context = CGContext(data: nil, width: colors.width, height: colors.height, bitsPerComponent: 8,
                                      bytesPerRow: colors.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: colors.width, height: colors.height)
        context.draw(material, in: rect)
        context.draw(colors, in: rect)
        return context.makeImage()
    }
}

struct ManagedSpaceLegacyStyleView: View {
    let configuration: ManagedSpaceThemeConfiguration
    let noiseTexture: NSImage
    let active: Bool

    var body: some View {
        Group {
            switch configuration.style {
            case .basicColor:
                color(configuration.baseColors.first).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .blendedSingleColor:
                ZStack {
                    underlay
                    color(configuration.baseColors.first).opacity(configuration.colorOpacity)
                    texture
                }
            case .blendedGradient:
                ZStack {
                    underlay
                    ZStack {
                        if configuration.baseColors.count >= 2 {
                            let stops = configuration.baseColors.enumerated().map { index, color in
                                Gradient.Stop(color: Color(nsColor: color),
                                              location: CGFloat(index) * 0.75 / CGFloat(configuration.baseColors.count - 1))
                            }
                            LinearGradient(stops: stops, startPoint: .topLeading, endPoint: .bottomTrailing)
                        }
                        if configuration.overlayColors.count >= 2 {
                            LinearGradient(colors: configuration.overlayColors.map { Color(nsColor: $0) }, startPoint: .top, endPoint: .bottom)
                        }
                    }
                    // The opacity effect sits inside the extended-linear drawingGroup.
                    .opacity(configuration.colorOpacity)
                    .drawingGroup(opaque: false, colorMode: .extendedLinear)
                    texture
                }
            }
        }
        .environment(\.colorScheme, configuration.dark ? .dark : .light)
        .allowsHitTesting(false)
    }

    private var underlay: some View {
        (configuration.dark ? Color.black : .white).opacity(configuration.underlayOpacity)
    }
    private func color(_ value: NSColor?) -> Color { value.map { Color(nsColor: $0) } ?? .clear }
    private var texture: some View {
        let opacity = configuration.noise * ThemeControlFeedback.textureOpacity(configuration.noiseStyle)
        return Image(nsImage: noiseTexture).resizable(resizingMode: .tile)
            .opacity(opacity)
            .blendMode(opacity > 0 ? .multiply : .normal)
            .opacity(active ? 1 : 0.25)
    }

    @MainActor static func image(configuration: ManagedSpaceThemeConfiguration, noiseTexture: NSImage,
                                 active: Bool, size: CGSize, scale: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(content: Self(configuration: configuration, noiseTexture: noiseTexture, active: active)
            .frame(width: size.width, height: size.height))
        renderer.proposedSize = ProposedViewSize(size)
        renderer.scale = scale
        renderer.isOpaque = false
        return renderer.cgImage
    }
}
