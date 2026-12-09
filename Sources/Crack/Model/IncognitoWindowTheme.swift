import AppKit

extension SpaceTheme {
    /// The semantic palette of Arc's default window theme, shared by the
    /// incognito theme.
    static let arcDefaultSemanticColors: SidebarThemeColors = {
        // BrandBlue in extended sRGB, then the four luminance bands and the palette
        // builder.
        let brand = NSColor(displayP3Red: 49 / 255, green: 57 / 255, blue: 251 / 255, alpha: 1)
        let converted = brand.usingColorSpace(.extendedSRGB) ?? brand
        let primary = ThemeRGBA(converted.redComponent, converted.greenComponent, converted.blueComponent,
                                converted.alphaComponent)
        func appearance(_ dark: Bool) -> SidebarThemeColors.Appearance {
            let palette = ThemeSemanticPalette.make(primary, dark: dark)
            func raw(_ c: ThemeRGBA) -> SidebarThemeColors.RGBA {
                .init(red: c.r, green: c.g, blue: c.b, alpha: c.a, colorSpace: "srgb")
            }
            return .init(title: raw(palette.title), background: raw(palette.background), subtitle: raw(palette.subtitle),
                foregroundPrimary: raw(palette.foregroundPrimary), foregroundSecondary: raw(palette.foregroundSecondary),
                foregroundTertiary: raw(palette.foregroundTertiary), maxContrastColor: raw(palette.maxContrast),
                minContrastColor: raw(palette.minContrast), backgroundExtra: raw(palette.backgroundExtra),
                focus: raw(palette.focus), hover: raw(palette.hover), cutoutColor: raw(palette.cutout))
        }
        return .init(light: appearance(false), dark: appearance(true))
    }()

    /// Arc's fixed incognito window theme, used regardless of any Space's own
    /// theme: an opaque basic-colour background of Display P3
    /// (0.054, 0.06, 0.075), a dark window appearance and the same standard
    /// primary and semantic palettes as the default theme (shown dark).
    static let incognito: SpaceTheme = {
        let background = SidebarThemeColors.RGBA(red: 0.054, green: 0.06, blue: 0.075, alpha: 1, colorSpace: "displayP3")
        let p3 = NSColor(displayP3Red: background.red, green: background.green, blue: background.blue, alpha: 1)
        let srgb = p3.usingColorSpace(.sRGB) ?? p3
        let hex = String(format: "#%02X%02X%02X", Int((srgb.redComponent * 255).rounded()),
                         Int((srgb.greenComponent * 255).rounded()), Int((srgb.blueComponent * 255).rounded()))
        var theme = SpaceTheme(colors: [hex], intensity: 1, noise: 0, appearance: "dark", accent: hex)
        theme.backgroundStyle = .basicColor
        theme.gradientSource = ThemeGradientSource(base: [background], overlay: [])
        theme.windowAppearance = .single(.dark)
        theme.translucencyStyle = "dark"
        theme.sidebarColors = arcDefaultSemanticColors
        return theme
    }()
}
