import Foundation

/// Pure colour state, independently exercisable without presenting a window.
enum ThemeColorWheel {
    // Asset components converted from their recorded sRGB / linear-sRGB / P3
    // spaces to sRGB using NSColor; see theme/asset-colors-srgb.tsv.
    static let standard = ["#F2EAE4", "#F29BBB", "#A6729D", "#F25E6B", "#FF8558", "#F8D558", "#34E895", "#6CBAD9", "#666789"]
    static let presets: [[String]] = [standard, standard,
        ["#FEFBFA", "#FFE9F3", "#F1D1EC", "#FFCBD1", "#FFE0D3", "#FFF9E5", "#DEFDEB", "#DCF3FC", "#C5C6E5"],
        ["#4E3A5A", "#693558", "#8F4042", "#B16D40", "#D7B35D", "#CDCCA4", "#7AA982", "#226149", "#26456B"],
        ["#FFFFFF", "#E6E6E6", "#CCCCCC", "#B2B2B2", "#808080", "#666666", "#333333", "#1A1A1A", "#000000"]]

    static func editor(for theme: SpaceTheme) -> ThemeColorEditorState {
        if var editor = theme.editor {
            editor.numberOfColors = min(3, max(0, editor.numberOfColors))
            return editor
        }
        if theme.usesArcDefaultTheme {
            // The String field carries an empty sentinel for Arc's nil primary
            // colour. With count zero it is never rendered or generated.
            return ThemeColorEditorState(primaryColor: "", numberOfColors: 0,
                lightnessLower: 0.01, lightnessUpper: 0.97, saturation: 1)
        }
        let primary = theme.accent ?? theme.colors.first ?? "#6A83DF"
        let color = hsl(primary)
        let count = theme.colors.count > 1 && theme.colors[0] != theme.colors[1] ? 2 : 1
        return ThemeColorEditorState(primaryColor: primary, numberOfColors: count,
            lightnessLower: max(0.01, color.l - 0.25), lightnessUpper: min(0.97, color.l + 0.25), saturation: color.s)
    }
    static func colors(_ editor: ThemeColorEditorState) -> [String] {
        let source = hsl(editor.primaryColor)
        let count = min(3, max(0, editor.numberOfColors))
        return (0..<count).map { index in
            let offset: Double
            // Analogous is +40/-40 degrees; three-color complementary uses a split
            // complement (+150/+210), not thirds.
            if editor.wheel == "analogous" { offset = [0.0, 40.0 / 360, -40.0 / 360][index] }
            else if count == 3 { offset = [0.0, 150.0 / 360, 210.0 / 360][index] }
            else { offset = Double(index) / Double(max(1, count)) }
            return hex(h: source.h + offset, s: source.s, l: source.l)
        }
    }
    static func position(_ color: String, editor: ThemeColorEditorState) -> CGPoint {
        let source = hsl(color)
        let range = editor.lightnessUpper - editor.lightnessLower
        let radius = range > 0 ? min(1, max(0, (source.l - editor.lightnessLower) / range)) * 0.99 : 0
        return CGPoint(x: cos(source.h * .pi * 2) * radius, y: sin(source.h * .pi * 2) * radius)
    }
    static func hsl(_ hex: String) -> (h: Double, s: Double, l: Double) {
        let c = HexColor.components(hex) ?? (0.5, 0.5, 0.5)
        let maxValue = max(c.r, c.g, c.b), minValue = min(c.r, c.g, c.b)
        let d = maxValue - minValue, l = (maxValue + minValue) / 2
        guard d > 0.000001 else { return (0, 0, l) }
        var h: Double
        if maxValue == c.r { h = ((c.g - c.b) / d).truncatingRemainder(dividingBy: 6) }
        else if maxValue == c.g { h = (c.b - c.r) / d + 2 }
        else { h = (c.r - c.g) / d + 4 }
        h = (h / 6 + 1).truncatingRemainder(dividingBy: 1)
        return (h, d / (1 - abs(2 * l - 1)), l)
    }
    static func hex(h: Double, s: Double, l: Double) -> String {
        let h = (h.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1)
        let s = min(1, max(0, s)), l = min(1, max(0, l))
        let c = (1 - abs(2 * l - 1)) * s
        let x = c * (1 - abs((h * 6).truncatingRemainder(dividingBy: 2) - 1)), m = l - c / 2
        let rgb: (Double, Double, Double)
        switch Int(h * 6) {
        case 0: rgb = (c, x, 0)
        case 1: rgb = (x, c, 0)
        case 2: rgb = (0, c, x)
        case 3: rgb = (0, x, c)
        case 4: rgb = (x, 0, c)
        default: rgb = (c, 0, x)
        }
        return String(format: "#%02X%02X%02X", Int(((rgb.0 + m) * 255).rounded()),
                      Int(((rgb.1 + m) * 255).rounded()), Int(((rgb.2 + m) * 255).rounded()))
    }
}

