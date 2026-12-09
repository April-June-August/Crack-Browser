import AppKit

extension CrackArcMenuColors {
    @MainActor
    init(theme: SpaceTheme) {
        let base = ArcMenuThemeColors(theme: theme)
        let menu = Bundle(url: CrackIconResources.root.appendingPathComponent("ARC_ArcMenu.bundle"))
        self.init(appearance: base.appearance, background: base.background, hover: base.hover, text: base.basePrimary,
                  disabledText: base.resolved(NSColor(named: "MenuDisabledText", bundle: menu) ?? .disabledControlTextColor),
                  subtitle: base.resolved(NSColor(named: "MenuSubtitle", bundle: menu) ?? .secondaryLabelColor))
    }
}

/// Theme appearance and semantic colours shared by Crack's ArcMenu surfaces.
@MainActor
struct ArcMenuThemeColors {
    let appearance: NSAppearance
    let background: NSColor
    let hover: NSColor
    let basePrimary: NSColor

    /// A menu takes the browser window's appearance: the theme's own window
    /// appearance when it has one, otherwise the application's. It is the
    /// same for every Space.
    init(theme: SpaceTheme) {
        let dark = theme.windowIsDark
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        background = NSColor(theme.palette(dark: dark).backgroundExtra)
        let exact = theme.sidebarColors.map { dark ? $0.dark : $0.light }
        let fallback = ThemeSemanticPalette.make(ThemeRGBA(hex: theme.editor?.primaryColor ?? theme.accent ?? theme.colors.first ?? "#DDDDDD"), dark: dark)
        hover = exact?.hover?.nsColor ?? NSColor(fallback.hover.color)
        let base = Bundle(url: CrackIconResources.root.appendingPathComponent("ARCClients_BaseAssets.bundle"))
        let primary = NSColor(named: "BasePrimary", bundle: base) ?? .labelColor
        var value = primary
        appearance.performAsCurrentDrawingAppearance { value = primary.usingColorSpace(.extendedSRGB) ?? primary }
        basePrimary = value
    }

    func resolved(_ color: NSColor) -> NSColor {
        var value = color
        appearance.performAsCurrentDrawingAppearance { value = color.usingColorSpace(.extendedSRGB) ?? color }
        return value
    }
}

