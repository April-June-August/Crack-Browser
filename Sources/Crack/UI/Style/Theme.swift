import AppKit
import SwiftUI

extension Color {
    init(hex: String) {
        let c = HexColor.components(hex) ?? (0.5, 0.5, 0.5)
        self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: 1)
    }
}

extension NSColor {
    convenience init(hex: String) {
        let c = HexColor.components(hex) ?? (0.5, 0.5, 0.5)
        self.init(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
    }
}

extension SidebarThemeColors.RGBA {
    var nsColor: NSColor {
        let space: NSColorSpace = colorSpace == "displayP3" ? .displayP3
            : (colorSpace == "linearSRGB"
                ? NSColorSpace(cgColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!) ?? .extendedSRGB
                : .extendedSRGB)
        return NSColor(colorSpace: space, components: [red, green, blue, alpha], count: 4)
    }
}

private extension ThemeAppearanceConfiguration {
    func resolve(in appearance: NSAppearance) -> ThemeContentAppearance? {
        switch self {
        case .single(let value): value
        case .appearanceBased(let light, let dark):
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }
}

private extension ThemeContentAppearance {
    var native: NSAppearance? { NSAppearance(named: self == .dark ? .darkAqua : .aqua) }
}

/// Colors derived from a space theme, the way Arc derives a
/// semanticColorPalette from the window theme.
struct SpacePalette {
    let isDark: Bool
    let gradientColors: [Color]
    let textPrimary: Color
    let textSecondary: Color
    let textTertiary: Color
    let tooltipBackground: Color
    let hoverFill: Color
    let selectedFill: Color
    let separator: Color
    let pillFill: Color
    let toolbarFill: Color
    /// Selected row in the command bar (Arc tints it with the space color).
    let commandHighlight: Color
    /// The tab switcher: dark hover, light focus at half opacity.
    let tabSwitcherFocus: Color
    let noise: Double
    let noiseStyle: String
    /// Opacity of the gradient over the blurred desktop at the top and bottom
    /// stops (1 when not vibrant). Arc's light themes get more opaque downwards.
    let gradientAlpha: Double
    let gradientAlphaBottom: Double
    let vibrant: Bool
    var translucencyStyle: String? = nil
    let spatialGradient: ThemeGradient?
    let foregroundPrimary: Color
    let foregroundSecondary: Color
    let foregroundTertiary: Color
    let maxContrast: Color
    let minContrast: Color
    let backgroundExtra: Color
    let cutout: Color
    var arcTooltipTheme: SidebarTooltipTheme? = nil

    var gradient: LinearGradient {
        LinearGradient(colors: gradientColors, startPoint: .top, endPoint: .bottom)
    }

    var transitionGradient: ThemeGradient {
        if let spatialGradient { return spatialGradient }
        let stops = SpaceBackground.stops(self)
        return ThemeGradient(base: stops.map { $0.color.themeRGBA.alpha(1) }, overlay: [], intensity: 1,
                             dark: isDark, opaque: false,
                             legacyAlphas: SIMD2(Double(stops.first?.color.alphaComponent ?? 1),Double(stops.last?.color.alphaComponent ?? 1)))
    }

    /// The folder icon's three semantic palette colors.
    func folderColors() -> (stroke: Color, back: Color, front: Color) {
        (maxContrast, foregroundSecondary, cutout)
    }

    // Arc's BaseAssets colors are appearance-dependent assets, distinct from
    // the window theme's tinted semantic palette. Their translucency makes the
    // changing Space background show through the sidebar controls. Current and
    // picked rows use distinct assets.
    var tabCurrentFill: Color {
        isDark ? Color(.displayP3, red: 0.980, green: 0.984, blue: 1, opacity: 0.20) : .white.opacity(0.85)
    }

    var tabMultiSelectionFill: Color {
        isDark ? Color(.displayP3, red: 0.980, green: 0.984, blue: 1, opacity: 0.10) : .black.opacity(0.10)
    }

    /// Arc's NewTabCellState supplies the SidebarItemBackground asset on hover.
    var newTabHoverFill: Color {
        isDark
            ? Color(.displayP3, red: 0.980, green: 0.984, blue: 1, opacity: 0.10)
            : Color(.displayP3, red: 0.055, green: 0.059, blue: 0.063, opacity: 0.05)
    }

    var sidebarForeground: Color { (isDark ? Color.white : .black).opacity(isDark ? 0.45 : 0.3) }
    var sidebarForegroundDarker: Color { (isDark ? Color.white : .black).opacity(0.45) }
    var controlForegroundSecondary: Color { (isDark ? Color.white : .black).opacity(0.5) }
    var controlForegroundTertiary: Color { (isDark ? Color.white : .black).opacity(0.3) }
    /// BaseAssets.TabCellChildBackground, used only by a selected split group.
    var splitChildBackground: Color { (isDark ? Color.white : .black).opacity(0.07) }
    /// BaseAssets.ForegroundPrimary, used by SplitViewCellChildItemView's
    /// title instead of the Space's tinted semantic text color.
    var splitChildForeground: Color {
        isDark ? Color.white.opacity(Double(Float(0.8)))
            : Color(.sRGB, red: 14 / 255, green: 15 / 255, blue: 16 / 255,
                    opacity: Double(Float(0.9)))
    }
    /// BaseAssets.SidebarSeparator, also used between unselected split children.
    var splitChildSeparator: Color { (isDark ? Color.white : .black).opacity(0.15) }
    /// Arc's CommandBarPlaceholderPlaceholderText asset. This is distinct from
    /// both the ordinary address text and the Space's semantic tab-title ink.
    var addressPlaceholderForeground: Color { (isDark ? Color.white : .black).opacity(Double(Float(0.3))) }
    /// Ordinary DisplayScheme.textColor is CommandBarPlaceholderText, not title.
    var addressForeground: Color { (isDark ? Color.white : .black).opacity(Double(Float(0.6))) }
    /// CommandBarPlaceholderView's ordinary DisplayScheme uses the two
    /// SidebarItemBackground assets, in Display P3.
    func addressBackground(hovered: Bool) -> Color {
        Color(nsColor: isDark
            ? NSColor(displayP3Red: 0.980, green: 0.984, blue: 1, alpha: hovered ? 0.15 : 0.10)
            : NSColor(displayP3Red: 0.055, green: 0.059, blue: 0.063, alpha: hovered ? 0.10 : 0.05))
    }
    /// CommandBarIconView's iconOnly, non-insecure icon appearance branch.
    var addressSearchForeground: Color { (isDark ? Color.white : .black).opacity(isDark ? 0.8 : 0.4) }
    var controlForegroundPrimary: Color {
        isDark ? Color.white.opacity(0.8) : Color(nsColor: NSColor(displayP3Red: 14 / 255, green: 15 / 255, blue: 16 / 255, alpha: 0.9))
    }
    /// The download cancel glyph: ForegroundPrimary with alpha replaced by 0.6.
    var downloadCancelForeground: Color {
        isDark ? Color.white.opacity(0.6) : Color(nsColor: NSColor(displayP3Red: 14 / 255, green: 15 / 255, blue: 16 / 255, alpha: 0.6))
    }
    /// BaseAssets.Shadow: black 0.2 in Aqua and fully clear in Dark Aqua.
    var baseAssetsShadow: Color { isDark ? .clear : Color.black.opacity(0.2) }

    /// The default GrayA11 / GrayA12 / GrayA8 foregrounds of Arc's translucent
    /// sidebar buttons.
    func sidebarButtonForeground(enabled: Bool, pressed: Bool) -> Color {
        let alpha = !enabled ? (isDark ? 0.249 : 0.22)
            : (pressed ? (isDark ? 0.923 : 0.91) : (isDark ? 0.592 : 0.565))
        return (isDark ? Color.white : .black).opacity(alpha)
    }
}

struct SidebarControlForegroundStyle: ButtonStyle {
    let palette: SpacePalette
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(palette.sidebarButtonForeground(enabled: enabled, pressed: configuration.isPressed))
    }
}

extension SpaceTheme {
    /// Arc's default window theme. A nil theme has two independent backgrounds
    /// rather than an editor primary colour.
    private var resolvedArcDefault: SpaceTheme {
        _ = ApplicationAppearanceInvalidation.shared.revision
        let dark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        var theme = SpaceTheme(colors: dark ? ["#01021E", "#17011E"] : ["#C8CAFE", "#FFE6E6"],
            intensity: dark ? 0.8 : 0.5, noise: 0, appearance: dark ? "dark" : "light")
        theme.translucencyStyle = dark ? "dark" : "light"
        theme.sidebarColors = Self.arcDefaultSemanticColors
        return theme
    }

    /// Arc BrowserWindow resolves WindowTheme.windowAppearance against NSApp
    /// before Home receives the effective parent-window appearance.
    func libraryWindowAppearance(in applicationAppearance: NSAppearance) -> NSAppearance {
        let choice = windowAppearance.flatMap { $0.resolve(in: applicationAppearance) }
        return choice?.native ?? applicationAppearance
    }

    /// Whether the browser window showing this theme is dark: the theme's own
    /// window appearance when it has one, otherwise the application's.
    /// Popovers, menus and the content toolbar follow this, while the sidebar
    /// follows `isDark`.
    @MainActor var windowIsDark: Bool {
        libraryWindowAppearance(in: NSApp.effectiveAppearance).bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// The window appearance as a color scheme, resolved against the color
    /// scheme the host view already has.
    func windowColorScheme(in host: ColorScheme) -> ColorScheme {
        guard let windowAppearance else { return host }
        let choice: ThemeContentAppearance?
        switch windowAppearance {
        case .single(let value): choice = value
        case .appearanceBased(let light, let dark): choice = host == .dark ? dark : light
        }
        return choice.map { $0 == .dark ? .dark : .light } ?? host
    }

    /// The Library applies the selected background variant's optional content
    /// appearance.
    func libraryContentAppearance(in windowAppearance: NSAppearance) -> NSAppearance? {
        if usesArcDefaultTheme {
            let configuration = ThemeAppearanceConfiguration.appearanceBased(light: .light, dark: .dark)
            return configuration.resolve(in: windowAppearance)?.native
        }
        if let backgroundContentAppearance {
            return backgroundContentAppearance.resolve(in: windowAppearance)?.native
        }
        return ThemeContentAppearance(rawValue: appearance)?.native
    }
    /// The command bar takes the background's content-over-background appearance,
    /// resolved against its window's appearance; nil inherits the window.
    func commandBarAppearance(in applicationAppearance: NSAppearance) -> NSAppearance {
        let window = libraryWindowAppearance(in: applicationAppearance)
        return libraryContentAppearance(in: window) ?? window
    }

    /// The palette's focus colour as an appearance-dynamic colour: Arc's selected
    /// command bar row colour.
    var nativeFocusColor: NSColor {
        if usesArcDefaultTheme { return resolvedArcDefault.nativeFocusColor }
        let primary = ThemeRGBA(hex: editor?.primaryColor ?? accent ?? colors.first ?? "#DDDDDD")
        func native(_ value: ThemeRGBA) -> NSColor {
            NSColor(srgbRed: value.r, green: value.g, blue: value.b, alpha: value.a)
        }
        let light = sidebarColors?.light.focus?.nsColor
            ?? native(ThemeSemanticPalette.make(primary, dark: false).focus)
        let dark = sidebarColors?.dark.focus?.nsColor
            ?? native(ThemeSemanticPalette.make(primary, dark: true).focus)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    /// The appearance-dependent semantic color used by the native outline drop
    /// highlight and the Space move menu glyphs.
    var nativeMaxContrastColor: NSColor {
        if usesArcDefaultTheme { return resolvedArcDefault.nativeMaxContrastColor }
        let primary = ThemeRGBA(hex: editor?.primaryColor ?? accent ?? colors.first ?? "#DDDDDD")
        func native(_ value: ThemeRGBA) -> NSColor {
            NSColor(srgbRed: value.r, green: value.g, blue: value.b, alpha: value.a)
        }
        let light = sidebarColors?.light.maxContrastColor?.nsColor
            ?? native(ThemeSemanticPalette.make(primary, dark: false).maxContrast)
        let dark = sidebarColors?.dark.maxContrastColor?.nsColor
            ?? native(ThemeSemanticPalette.make(primary, dark: true).maxContrast)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    /// StatusText receives Arc's complete appearance-based semantic palette.
    /// Resolve its background in the actual web-content host's appearance,
    /// independently of the sidebar's already-resolved SpacePalette.
    var linkStatusBackground: NSColor {
        if usesArcDefaultTheme { return resolvedArcDefault.linkStatusBackground }
        let primary = ThemeRGBA(hex: editor?.primaryColor ?? accent ?? colors.first ?? "#DDDDDD")
        func native(_ value: ThemeRGBA) -> NSColor {
            NSColor(srgbRed: value.r, green: value.g, blue: value.b, alpha: value.a)
        }
        let light = sidebarColors?.light.background.nsColor
            ?? native(ThemeSemanticPalette.make(primary, dark: false).background)
        let dark = sidebarColors?.dark.background.nsColor
            ?? native(ThemeSemanticPalette.make(primary, dark: true).background)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    static func blend(_ a: String, _ b: String, _ t: Double) -> Color {
        let x = HexColor.components(a) ?? (0.5, 0.5, 0.5), y = HexColor.components(b) ?? (0.5, 0.5, 0.5)
        let k = max(0, min(1, t))
        return Color(.sRGB, red: x.r + (y.r - x.r) * k, green: x.g + (y.g - x.g) * k, blue: x.b + (y.b - x.b) * k, opacity: 1)
    }

    private static func mix(_ hex: String, towardWhite: Bool, amount: Double) -> Color {
        let c = HexColor.components(hex) ?? (0.5, 0.5, 0.5)
        let target = towardWhite ? 1.0 : 0.0
        let a = max(0, min(1, amount))
        return Color(.sRGB, red: c.r + (target - c.r) * a, green: c.g + (target - c.g) * a, blue: c.b + (target - c.b) * a, opacity: 1)
    }

    static func hsb(_ r: Double, _ g: Double, _ b: Double) -> (h: Double, s: Double, v: Double) {
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        var h = 0.0
        if d > 0.00001 {
            if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == g { h = (b - r) / d + 2 }
            else { h = (r - g) / d + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        return (h, mx > 0 ? d / mx : 0, mx)
    }

    static func rgb(h: Double, s: Double, v: Double) -> (Double, Double, Double) {
        let i = floor(h * 6), f = h * 6 - i
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch Int(i) % 6 {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }

    /// The toolbar band: the first theme colour pushed to a dark, more
    /// saturated shade on light themes (46% brightness, saturation +0.10) and
    /// a muted, slightly darker one on dark themes (60% saturation, 80% brightness).
    static func toolbarColor(_ hex: String, dark: Bool) -> Color {
        let c = HexColor.components(hex) ?? (0.5, 0.5, 0.5)
        var (h, s, v) = hsb(c.r, c.g, c.b)
        if dark { s *= 0.6; v *= 0.8 } else { s = min(1, s + 0.10); v *= 0.46 }
        let o = rgb(h: h, s: s, v: v)
        return Color(.sRGB, red: o.0, green: o.1, blue: o.2, opacity: 1)
    }

    var palette: SpacePalette { palette(dark: nil) }

    /// The palette resolved for one appearance. `nil` uses the appearance of
    /// content over this theme's background.
    func palette(dark forced: Bool?) -> SpacePalette {
        if usesArcDefaultTheme { return resolvedArcDefault.palette(dark: forced) }
        let dark = forced ?? isDark
        let base = colors.isEmpty ? ["#DDDDDD"] : colors
        // Vibrant (Arc): raw colors at `intensity` opacity over the blur.
        // Opaque: intensity 1 = the raw colors; lower pulls toward white/black.
        let pull = vibrant ? 0 : (1 - intensity) * (dark ? 0.35 : 0.6)
        var stops = base.map { SpaceTheme.mix($0, towardWhite: !dark, amount: pull) }
        if stops.count == 1 { stops.append(SpaceTheme.mix(base[0], towardWhite: !dark, amount: pull + 0.15)) }
        // An opaque basic colour is one flat fill in its own colour space, as
        // in the legacy background view (ManagedSpaceLegacyStyleView). The
        // incognito window's sidebar pixels equal its Display P3 colour exactly.
        var spatial = renderingGradient
        if backgroundStyle == .basicColor, !vibrant, let fill = gradientSource?.base.first?.nsColor {
            stops = [Color(nsColor: fill), Color(nsColor: fill)]
            spatial = nil
        }

        let exact = sidebarColors.map { dark ? $0.dark : $0.light }
        let primary = ThemeRGBA(hex: editor?.primaryColor ?? self.accent ?? base[0])
        let semantic = ThemeSemanticPalette.make(primary, dark: dark)
        func color(_ exact: SidebarThemeColors.RGBA?, _ fallback: ThemeRGBA) -> Color {
            exact.map { Color(nsColor: $0.nsColor) } ?? fallback.color
        }
        let keyColors = sidebarColors?.light
        let keySemantic = ThemeSemanticPalette.make(primary, dark: false)
        // The five tooltip roles come from both appearance variants. For paired
        // themes the light key colors are used in both variants, independently of the
        // tooltip face.
        func tooltipColors(dark: Bool) -> SidebarTooltipTheme.Colors {
            let exact = sidebarColors.map { dark ? $0.dark : $0.light }
            let semantic = ThemeSemanticPalette.make(primary, dark: dark)
            return SidebarTooltipTheme.Colors(
                title: NSColor(color(exact?.title, semantic.title)),
                keyForeground: NSColor(color(keyColors?.hover, keySemantic.hover)),
                keyBackground: NSColor(color(keyColors?.focus, keySemantic.focus)),
                background: NSColor(color(exact?.background, semantic.background)),
                keyTitle: NSColor(color(keyColors?.maxContrastColor, keySemantic.maxContrast)))
        }
        return SpacePalette(
            isDark: dark,
            gradientColors: stops,
            textPrimary: color(exact?.title, semantic.title),
            textSecondary: color(exact?.subtitle, semantic.subtitle),
            textTertiary: color(exact?.subtitle, semantic.subtitle).opacity(0.7),
            tooltipBackground: color(exact?.background, semantic.background),
            // A hovered row darkens ~4.5% (220/210/171 → 210/200/163), it does not lighten.
            hoverFill: dark ? .white.opacity(0.07) : .black.opacity(0.045),
            selectedFill: dark ? .white.opacity(0.13) : .white.opacity(0.74),
            separator: dark ? .white.opacity(0.12) : .black.opacity(0.09),
            pillFill: dark ? .white.opacity(0.08) : .black.opacity(0.045),
            // Arc: the toolbar is the first theme color at ~46% (dark) / lightened a touch (dark themes).
            toolbarFill: SpaceTheme.toolbarColor(self.accent ?? base[0], dark: dark),
            commandHighlight: color(exact?.focus, semantic.focus),
            tabSwitcherFocus: dark ? color(exact?.hover, semantic.hover)
                : color(exact?.focus, semantic.focus).opacity(0.5),
            noise: noise,
            noiseStyle: noiseStyle,
            // Only the old gradient fallback uses these stops. The spatial
            // shader computes its own alpha, over WindowThemeBackdrop's material.
            gradientAlpha: vibrant ? (dark ? max(0.35, min(0.9, intensity * 2.2)) : min(0.95, intensity * 1.70)) : 1,
            gradientAlphaBottom: vibrant ? (dark ? max(0.35, min(0.9, intensity * 2.2)) : min(0.95, intensity * 2.35)) : 1,
            vibrant: vibrant,
            translucencyStyle: translucencyStyle,
            spatialGradient: spatial,
            foregroundPrimary: color(exact?.foregroundPrimary, semantic.foregroundPrimary),
            foregroundSecondary: color(exact?.foregroundSecondary, semantic.foregroundSecondary),
            foregroundTertiary: color(exact?.foregroundTertiary, semantic.foregroundTertiary),
            maxContrast: color(exact?.maxContrastColor, semantic.maxContrast),
            minContrast: color(exact?.minContrastColor, semantic.minContrast),
            backgroundExtra: color(exact?.backgroundExtra, semantic.backgroundExtra),
            cutout: color(exact?.cutoutColor, semantic.cutout),
            arcTooltipTheme: SidebarTooltipTheme(light: tooltipColors(dark: false), dark: tooltipColors(dark: true))
        )
    }

    var renderingGradient: ThemeGradient? {
        if usesArcDefaultTheme { return resolvedArcDefault.renderingGradient }
        let base: [ThemeRGBA], overlay: [ThemeRGBA]
        if let source = gradientSource {
            base = source.base.map { $0.nsColor.themeRGBA.oklab }
            overlay = source.overlay.map { $0.nsColor.themeRGBA.oklab }
        } else if let editor {
            let raw = ThemeColorWheel.colors(editor).map { ThemeRGBA(hex: $0).oklab }
            base = Array(raw.prefix(2))
            overlay = raw.count > 2 ? [.clear, raw[2]] : []
        } else {
            let raw = colors.map { ThemeRGBA(hex: $0).oklab }
            base = Array(raw.prefix(2))
            overlay = raw.count > 2 ? [.clear, raw[2]] : []
        }
        return ThemeGradient(base: base.isEmpty ? [ThemeRGBA(hex: isDark ? "#262626" : "#F2F2F2").oklab] : base,
                             overlay: overlay, intensity: intensity, dark: isDark, opaque: !vibrant)
    }

    /// The native Manage card explicitly constructs WindowBackgroundViewLegacy.
    /// Preserve its raw source colors and rendering case instead of sending the
    /// card through the browser window's Metal composition path.
    var managedSpaceBackground: some View {
        let theme = usesArcDefaultTheme ? resolvedArcDefault : self
        let base: [NSColor], overlay: [NSColor]
        let style: ThemeBackgroundStyle
        if let source = theme.gradientSource {
            base = source.base.map(\.nsColor)
            overlay = source.overlay.map(\.nsColor)
            style = theme.backgroundStyle
        } else {
            let values = (theme.editor.map(ThemeColorWheel.colors) ?? theme.colors).map { ThemeRGBA(hex: $0) }
            func native(_ value: ThemeRGBA) -> NSColor {
                NSColor(srgbRed: value.r, green: value.g, blue: value.b, alpha: value.a)
            }
            base = values.prefix(2).map(native)
            overlay = values.count > 2 ? [NSColor.clear, native(values[2])] : []
            style = theme.editor.map { $0.numberOfColors == 1 ? .blendedSingleColor : .blendedGradient }
                ?? theme.backgroundStyle
        }
        let configuration = ManagedSpaceThemeConfiguration(style: style, baseColors: base, overlayColors: overlay,
            intensity: theme.intensity, noise: theme.noise, noiseStyle: theme.noiseStyle,
            translucencyStyle: theme.translucencyStyle, dark: theme.isDark)
        return ManagedSpaceThemeBackground(configuration: configuration, noiseTexture: NoiseTexture.image(for: theme.noiseStyle))
    }
}

extension ThemeRGBA {
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
}
extension NSColor {
    var themeRGBA: ThemeRGBA {
        let c = usingColorSpace(.extendedSRGB) ?? self
        return ThemeRGBA(c.redComponent,c.greenComponent,c.blueComponent,c.alphaComponent)
    }
}

extension Color {
    /// Mix toward another color in sRGB (amount 0...1).
    func blendedToward(_ other: Color, _ amount: Double) -> Color {
        guard amount > 0 else { return self }
        let a = NSColor(self).usingColorSpace(.sRGB) ?? .gray
        let b = NSColor(other).usingColorSpace(.sRGB) ?? .gray
        let t = max(0, min(1, amount))
        return Color(.sRGB, red: Double(a.redComponent + (b.redComponent - a.redComponent) * t),
                     green: Double(a.greenComponent + (b.greenComponent - a.greenComponent) * t),
                     blue: Double(a.blueComponent + (b.blueComponent - a.blueComponent) * t), opacity: 1)
    }
}

/// A tiny tiled grain texture, like Arc's "grain" overlay modifier.
enum NoiseTexture {
    static let image: NSImage = {
        let size = 96
        let img = NSImage(size: NSSize(width: size, height: size))
        img.lockFocus()
        var rng = SystemRandomNumberGenerator()
        for y in 0..<size {
            for x in 0..<size {
                let v = Double.random(in: 0...1, using: &rng)
                NSColor(white: v, alpha: 1).setFill()
                NSRect(x: x, y: y, width: 1, height: 1).fill()
            }
        }
        img.unlockFocus()
        return img
    }()

    private static let styles: [String: NSImage] = Dictionary(uniqueKeysWithValues: ["sand", "denim", "tweed"].map { style in
        let size = 96
        let img = NSImage(size: NSSize(width: size, height: size))
        img.lockFocus()
        for y in 0..<size {
            for x in 0..<size {
                let hash = Double((x &* 73 &+ y &* 151 &+ x &* y &* 29) % 257) / 256
                let v: Double
                switch style {
                case "sand": v = floor(hash * 4) / 3
                case "denim": v = (x + y) % 5 == 0 ? 0.85 : 0.2 + hash * 0.7
                default: v = (x % 4 == 0 || y % 4 == 0) ? 0.8 : hash * 0.45
                }
                NSColor(white: max(0, min(1, v)), alpha: 1).setFill()
                NSRect(x: x, y: y, width: 1, height: 1).fill()
            }
        }
        img.unlockFocus()
        return (style, img)
    })

    private static let arcTextures: [String: NSImage] = Dictionary(uniqueKeysWithValues: ["grain", "sand", "denim", "tweed"].compactMap { style in
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("CrackAssets/Theme/\(style).png"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width:100,height:100)
        return (style,image)
    })
    static func image(for style: String) -> NSImage { arcTextures[style] ?? styles[style] ?? image }
}

struct NoiseOverlay: View {
    let amount: Double
    let isDark: Bool
    var style: String = "grain"
    @Environment(\.windowThemeActive) private var windowActive
    var body: some View {
        Image(nsImage: NoiseTexture.image(for: style))
            .resizable(resizingMode: .tile)
            .opacity(min(1,max(0,amount)) * ThemeControlFeedback.textureOpacity(style) * (windowActive ? 1 : 0.25))
            .blendMode(.multiply)
            .allowsHitTesting(false)
    }
}

/// The AIR overlayFragment mixes premultiplied texture samples and their own
/// opacity multipliers. Additive composition reproduces that mix before the
/// existing background blend; changing texture style never switches at 50%.
private struct PagedNoiseOverlay: View {
    let from: SpacePalette
    let to: SpacePalette
    let progress: Double
    @Environment(\.windowThemeActive) private var windowActive

    var body: some View {
        let active = windowActive ? 1.0 : 0.25
        let a = min(1, max(0, from.noise)) * ThemeControlFeedback.textureOpacity(from.noiseStyle)
        let b = min(1, max(0, to.noise)) * ThemeControlFeedback.textureOpacity(to.noiseStyle)
        ZStack {
            Image(nsImage: NoiseTexture.image(for: from.noiseStyle))
                .resizable(resizingMode: .tile)
                .opacity(a * (1 - progress) * active)
            Image(nsImage: NoiseTexture.image(for: to.noiseStyle))
                .resizable(resizingMode: .tile)
                .opacity(b * progress * active)
                .blendMode(.plusLighter)
        }
        .compositingGroup()
        .blendMode(.multiply)
        .allowsHitTesting(false)
    }
}

struct SpaceBackground: View {
    let palette: SpacePalette
    /// The main window passes the store so the tint follows a space swipe.
    var pager: SpacePager?
    @StateObject private var activity = WindowThemeActivity()

    var body: some View {
        Group {
            if let pager {
                let pages = pager.pages
                let index = pager.selectedIndex(in: pages)
                let sourceIndex = pager.ui.spaceThemeTransitionSourceID.flatMap { sourceID in
                    pages.firstIndex { $0.id == sourceID }
                }
                PagedSpaceBackground(palettes: pages.map(\.theme.palette),
                                     position: Double(pager.ui.spacePresentationPosition ?? (CGFloat(index) + pager.ui.spaceSwipe)),
                                     sourceIndex: sourceIndex, selectedIndex: index)
            } else {
                gradient
            }
        }
        .environment(\.windowThemeActive, activity.isActive)
        .background(WindowThemeActivityAttachment(activity: activity))
    }

    private var gradient: some View {
        let scale = palette.vibrant ? CrackTuning.shared.gradientAlphaScale : 1
        let n = palette.gradientColors.count
        let stops = palette.gradientColors.enumerated().map { i, c -> Gradient.Stop in
            let t = n > 1 ? Double(i) / Double(n - 1) : 0
            let top = palette.gradientAlpha * (palette.vibrant ? CrackTuning.shared.gradientAlphaTopScale : 1)
            let bottom = palette.gradientAlphaBottom * (palette.vibrant ? CrackTuning.shared.gradientAlphaBottomScale : 1)
            let a = (top + (bottom - top) * t) * scale
            return Gradient.Stop(color: c.opacity(min(1, a)), location: t)
        }
        return ZStack {
            if let gradient = palette.spatialGradient {
                ThemeGradientSurface(from: gradient)
            } else {
                LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            }
            NoiseOverlay(amount: palette.noise, isDark: palette.isDark, style: palette.noiseStyle)
        }
        .ignoresSafeArea()
    }

    /// Gradient stops as drawn: each colour carries the palette's top-to-bottom alpha.
    static func stops(_ palette: SpacePalette) -> [(color: NSColor, location: Double)] {
        let scale = palette.vibrant ? CrackTuning.shared.gradientAlphaScale : 1
        let n = palette.gradientColors.count
        return palette.gradientColors.enumerated().map { i, c in
            let t = n > 1 ? Double(i) / Double(n - 1) : 0
            let top = palette.gradientAlpha * (palette.vibrant ? CrackTuning.shared.gradientAlphaTopScale : 1)
            let bottom = palette.gradientAlphaBottom * (palette.vibrant ? CrackTuning.shared.gradientAlphaBottomScale : 1)
            let a = min(1, (top + (bottom - top) * t) * scale)
            let rgb = NSColor(c).usingColorSpace(.sRGB) ?? .gray
            return (rgb.withAlphaComponent(rgb.alphaComponent * a), t)
        }
    }
}

@MainActor struct SpacePager {
    let store: SidebarStore
    let ui: SidebarUIState

    struct Page {
        let id: UUID
        let theme: SpaceTheme
    }

    /// A creation draft is a genuine SidebarPage only while its session exists.
    /// Its theme comes from that session's editor, and its absolute insertion
    /// position is independent of the focused persisted Space.
    var pages: [Page] {
        var result = store.orderedSpaces.map { Page(id: $0.id, theme: $0.theme) }
        if let session = ui.spaceCreationSession {
            let index = min(result.count, max(0, session.insertionIndex))
            result.insert(Page(id: session.id, theme: session.theme), at: index)
        }
        return result
    }

    func selectedIndex(in pages: [Page]) -> Int {
        let selected = ui.spaceCreationSelected ? ui.spaceCreationSession?.id : store.focusedSpaceID
        return pages.firstIndex { $0.id == selected } ?? 0
    }

    var selectedPalette: SpacePalette {
        let pages = self.pages
        return pages.isEmpty ? store.focusedSpace.theme.palette : pages[selectedIndex(in: pages)].theme.palette
    }

    /// Keep the native material stack on the same presentation clock and pair
    /// as the gradient. Called by the window owner on every pager publication.
    func configureBackdrop(_ backdrop: WindowThemeBackdrop) {
        let pages = self.pages
        let selected = selectedIndex(in: pages)
        let source = ui.spaceThemeTransitionSourceID.flatMap { id in pages.firstIndex { $0.id == id } }
        let position = Double(ui.spacePresentationPosition ?? (CGFloat(selected) + ui.spaceSwipe))
        guard let transition = SpaceThemeTransition.resolve(position: position, pageCount: pages.count,
                                                            sourceIndex: source, selectedIndex: selected) else { return }
        let a = pages[transition.lowerIndex].theme.palette
        let b = pages[transition.upperIndex].theme.palette
        backdrop.configureTransition(from: .init(vibrant: a.vibrant, dark: a.isDark, style: a.translucencyStyle),
                                     to: .init(vibrant: b.vibrant, dark: b.isDark, style: b.translucencyStyle),
                                     progress: transition.progress)
    }
}

/// Arc mixes the two rendered gradient layers using the pager's actual
/// presentation position. Physical swipes use neighbouring pages; a programmatic
/// transition keeps its source and destination themes until that session ends.
struct PagedSpaceBackground: View, Animatable {
    let palettes: [SpacePalette]
    var position: Double
    var sourceIndex: Int? = nil
    var selectedIndex: Int? = nil

    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        if palettes.isEmpty { Color.clear } else { content }
    }

    private var content: some View {
        let transition = SpaceThemeTransition.resolve(position: position, pageCount: palettes.count,
                                                      sourceIndex: sourceIndex, selectedIndex: selectedIndex)
            ?? SpaceThemeTransition(lowerIndex: 0, upperIndex: 0, progress: 0)
        let f = transition.progress
        let a = palettes[transition.lowerIndex], b = palettes[transition.upperIndex]
        // Exact piecewise-linear fallback: retain every source/destination stop.
        let locations = Set(SpaceBackground.stops(a).map(\.location) + SpaceBackground.stops(b).map(\.location)).sorted()
        let stops = locations.map { t -> Gradient.Stop in
            return Gradient.Stop(color: Color(nsColor: Self.mix(Self.color(a, at: t), Self.color(b, at: t), f)), location: t)
        }
        return ZStack {
            if a.spatialGradient != nil || b.spatialGradient != nil {
                ThemeGradientSurface(from:a.transitionGradient,to:b.transitionGradient,progress:f)
            } else {
                LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            }
            PagedNoiseOverlay(from: a, to: b, progress: f)
        }
        .ignoresSafeArea()
    }

    private static func color(_ palette: SpacePalette, at t: Double) -> NSColor {
        let stops = SpaceBackground.stops(palette)
        guard let first = stops.first else { return .clear }
        guard stops.count > 1 else { return first.color }
        for (s, e) in zip(stops, stops.dropFirst()) where t <= e.location {
            return mix(s.color, e.color, (t - s.location) / max(0.0001, e.location - s.location))
        }
        return stops[stops.count - 1].color
    }

    private static func mix(_ x: NSColor, _ y: NSColor, _ f: Double) -> NSColor {
        let x = x.usingColorSpace(.sRGB) ?? x, y = y.usingColorSpace(.sRGB) ?? y
        let g = CGFloat(f)
        return NSColor(srgbRed: x.redComponent + (y.redComponent - x.redComponent) * g,
                       green: x.greenComponent + (y.greenComponent - x.greenComponent) * g,
                       blue: x.blueComponent + (y.blueComponent - x.blueComponent) * g,
                       alpha: x.alphaComponent + (y.alphaComponent - x.alphaComponent) * g)
    }
}

/// Layout constants measured from Arc at 2x.
enum CrackMetrics {
    static let sidebarDefaultWidth: CGFloat = 328
    static let rowHeight: CGFloat = 40
    static let rowSpacing: CGFloat = 1
    static let rowCorner: CGFloat = 10
    static let favicon: CGFloat = 16
    // Arc's list indents 16 points per level. Crack's full-width SwiftUI host
    // applies that same per-level displacement in row content, previews and hit
    // geometry.
    static let indent: CGFloat = 16
    static let contentInset: CGFloat = 10
    static let contentCornerRadius: CGFloat = 6
    static let toolbarHeight: CGFloat = 32
    /// Traffic lights, sidebar toggle and nav buttons share this centre line.
    static let titleRowCenter: CGFloat = 24
    static let titleAreaHeight: CGFloat = 44
    static let commandBarWidth: CGFloat = 766
    /// Arc's find bar: height 32; width 300 at priority 250.
    static let findBarSize = NSSize(width: 300, height: 32)
    /// Top, trailing and minimum leading gap in the content container.
    static let findBarInset: CGFloat = 10
}
