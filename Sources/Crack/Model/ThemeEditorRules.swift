import AppKit

/// The Space style editor's rules, apart from its views.
enum ThemeEditorRules {
    /// The color pad's side. Knob centers travel to 20 pt inside its edge.
    static let padSize: CGFloat = 340
    static var knobTravel: CGFloat { padSize / 2 - 20 }

    /// A knob's center for its wheel position (each axis -1...1).
    static func knobCenter(_ point: CGPoint) -> CGPoint {
        CGPoint(x: padSize / 2 + point.x * knobTravel, y: padSize / 2 + point.y * knobTravel)
    }

    /// Dragging the primary color: the angle around the pad's center is the
    /// hue, the distance from it the lightness within the editor's range. A pad
    /// without colors gets one.
    static func dragging(_ editor: ThemeColorEditorState, to location: CGPoint) -> ThemeColorEditorState {
        var editor = editor
        let radius = knobTravel
        let x = (location.x - padSize / 2) / radius
        let y = (location.y - padSize / 2) / radius
        let hue = (atan2(y, x) / (.pi * 2) + 1).truncatingRemainder(dividingBy: 1)
        let distance = min(1, hypot(x, y) / 0.99)
        let lightness = editor.lightnessLower + distance * (editor.lightnessUpper - editor.lightnessLower)
        editor.primaryColor = ThemeColorWheel.hex(h: hue, s: editor.saturation, l: lightness)
        editor.numberOfColors = max(1, editor.numberOfColors)
        return editor
    }

    /// Picking a preset: the second page gives three analogous colors, the
    /// others one complementary color. Lightness may range 0.25 either side of
    /// the preset's, within 0.01...0.97.
    static func preset(_ hex: String, page: Int) -> ThemeColorEditorState {
        let hsl = ThemeColorWheel.hsl(hex)
        var editor = ThemeColorEditorState(primaryColor: hex,
            numberOfColors: page == 1 ? 3 : 1, wheel: page == 1 ? "analogous" : "complimentary",
            lightnessLower: max(0.01, hsl.l - 0.25), lightnessUpper: min(0.97, hsl.l + 0.25), saturation: hsl.s)
        editor.primaryColor = ThemeColorWheel.hex(h: hsl.h, s: hsl.s,
            l: min(editor.lightnessUpper, max(editor.lightnessLower, hsl.l)))
        return editor
    }

    /// The pad holds no color up to three.
    static func colorCount(_ count: Int, changedBy delta: Int) -> Int { min(3, max(0, count + delta)) }

    static func presetPage(_ page: Int, changedBy delta: Int) -> Int {
        min(ThemeColorWheel.presets.count - 1, max(0, page + delta))
    }

    /// The editor's colors replace the theme's colors and every imported color
    /// source. With no color the theme is Arc's default, in a neutral gray.
    static func apply(_ editor: ThemeColorEditorState, to theme: inout SpaceTheme) {
        theme.usesArcDefaultTheme = editor.numberOfColors == 0
        theme.sidebarColors = nil
        theme.gradientSource = nil
        theme.backgroundContentAppearance = nil
        theme.windowAppearance = nil
        theme.translucencyStyle = nil
        theme.editor = editor
        theme.appearance = "auto"
        let raw = ThemeColorWheel.colors(editor)
        theme.accent = editor.numberOfColors > 0 ? editor.primaryColor : nil
        theme.colors = raw.isEmpty ? (theme.isDark ? ["#262626"] : ["#F2F2F2"]) : raw
    }

    /// Automatic is selected while the application has no appearance of its
    /// own, once the editor has appeared; otherwise Light or Dark by that
    /// appearance's best match.
    static func isSelected(_ command: ApplicationAppearanceCommand, applicationAppearance: String?,
                           hasAppeared: Bool) -> Bool {
        guard let appearance = applicationAppearance.flatMap({ NSAppearance(named: NSAppearance.Name($0)) }) else {
            return command == .automaticMode && hasAppeared
        }
        switch command {
        case .automaticMode: return false
        case .lightMode: return appearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        case .darkMode: return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }
    }

    /// Intensity and noise stay within 0...1.
    static func unit(_ proposed: Double) -> Double { min(1, max(0, proposed)) }

    /// Clicking the noise dial's center picks the next texture.
    static let noiseStyles = ["grain", "sand", "denim", "tweed"]
    static func noiseStyle(after style: String) -> String {
        noiseStyles[((noiseStyles.firstIndex(of: style) ?? 0) + 1) % noiseStyles.count]
    }

    /// A point's angle on the 80 pt noise dial, in degrees clockwise from the top.
    static func dialAngle(_ location: CGPoint) -> Double {
        atan2(location.x - 40, 40 - location.y) * 180 / .pi
    }

    /// The noise change for turning the dial between two angles: the full range
    /// is 300°, and a turn across the bottom takes the short way round.
    static func dialStep(from previous: Double, to angle: Double) -> Double {
        var delta = angle - previous
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        return delta / 300
    }
}

/// One undo step per gesture: the theme from before the gesture began.
struct ThemeEditorGesture {
    private(set) var start: SpaceTheme?
    var isActive: Bool { start != nil }

    /// The first sample of a gesture records the theme it started from.
    mutating func begin(_ theme: SpaceTheme) {
        if start == nil { start = theme }
    }

    /// The theme to register for undo when the gesture changed it.
    mutating func end(_ theme: SpaceTheme) -> SpaceTheme? {
        defer { start = nil }
        guard let start, start != theme else { return nil }
        return start
    }
}
