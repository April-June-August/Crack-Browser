import AppKit

/// Arc's toast colors. Components are the stored RGBA values; the native
/// calculation first converts them to Display P3, then writes the adjusted,
/// bounded components back.
enum CrackToastColors {
    static func saturationAdjustment(_ saturation: Double) -> Double {
        if saturation < 0.1 { return 0 }
        if saturation < 0.3 { return 0.4 }
        if saturation < 0.7 { return 0.2 }
        return 0
    }

    static func lightnessAdjustment(_ lightness: Double, saturation: Double) -> Double {
        if lightness < 0.1 { return saturation < 0.2 ? 0.3 : 0.15 }
        if lightness < 0.45 || lightness > 0.95 { return -0.05 }
        return lightness < 0.8 ? 0.1 : -0.25
    }

    static func mapped(_ components: SIMD4<Double>) -> SIMD4<Double> {
        let source = displayP3(components)
        let hsl = hsl(componentsOf: source)
        let saturation = clamp(hsl.s + saturationAdjustment(hsl.s))
        let lightness = clamp(hsl.l + lightnessAdjustment(hsl.l, saturation: hsl.s))
        let adjusted = rgb(hue: hsl.h, saturation: saturation, lightness: lightness)
        let components: [CGFloat] = [adjusted.x, adjusted.y, adjusted.z, hsl.a]
        // Arc constructs a native color before reading the bounded components
        // back. Keep that step, including AppKit's component precision.
        let color = components.withUnsafeBufferPointer {
            NSColor(colorSpace: source.colorSpace, components: $0.baseAddress!, count: 4)
        }
        return SIMD4(clamp(color.redComponent), clamp(color.greenComponent),
                     clamp(color.blueComponent), clamp(color.alphaComponent))
    }

    static func average(_ colors: [SIMD4<Double>]) -> SIMD4<Double> {
        guard !colors.isEmpty else { return SIMD4(0.5, 0.5, 0.5, 1) }
        return colors.reduce(.zero, +) / Double(colors.count)
    }

    static func isDark(_ components: SIMD4<Double>) -> Bool {
        hsl(componentsOf: displayP3(components)).l < 0.45
    }

    /// ShinyToastView's blend helper returns raw native components, which the
    /// caller turns into another platform color before choosing foreground.
    static func usesWhiteForeground(_ components: SIMD4<Double>) -> Bool {
        let source = displayP3(components)
        let target: NSColor = isDark(components) ? .black : .white
        guard let blend = source.blended(withFraction: 0.3, of: target) else { return isDark(components) }
        return isDark(SIMD4(blend.redComponent, blend.greenComponent, blend.blueComponent, blend.alphaComponent))
    }

    private static func displayP3(_ components: SIMD4<Double>) -> NSColor {
        let source = NSColor(red: components.x, green: components.y, blue: components.z, alpha: components.w)
        return source.usingColorSpace(.displayP3) ?? source
    }

    private static func clamp(_ value: Double) -> Double { min(1, max(0, value)) }

    private static func hsl(componentsOf source: NSColor) -> (h: Double, s: Double, l: Double, a: Double) {
        // Rewrap the CGColor first, then accept RGB colors only.
        let color = NSColor(cgColor: source.cgColor) ?? source
        guard color.colorSpace.colorSpaceModel == .rgb else { return (0, 0, 0, 0) }
        let r = color.redComponent, g = color.greenComponent, b = color.blueComponent
        let high = max(r, g, b), low = min(r, g, b), sum = high + low, lightness = sum * 0.5
        guard high != low else { return (0, 0, lightness, color.alphaComponent) }
        let delta = high - low
        let saturation = delta / (lightness <= 0.5 ? sum : 2 - sum)
        let first: Double, second: Double
        if high == r { first = (high - b) / delta; second = g }
        else if high == g { first = (high - r) / delta + 2; second = b }
        else { first = (high - g) / delta + 4; second = r }
        let hue = ((first - (high - second) / delta) / 6).truncatingRemainder(dividingBy: 1)
        return (hue, saturation, lightness, color.alphaComponent)
    }

    private static func rgb(hue: Double, saturation: Double, lightness: Double) -> SIMD3<Double> {
        // Three hue offsets are evaluated with the same piecewise helper.
        let high = lightness <= 0.5
            ? lightness * (saturation + 1)
            : (saturation + lightness) - saturation * lightness
        let low = lightness + lightness - high
        func component(_ offset: Double) -> Double {
            let fraction = offset.truncatingRemainder(dividingBy: 1)
            let wrapped = (fraction + 1).truncatingRemainder(dividingBy: 1)
            if wrapped < 1 / 6 { return low + wrapped * (high - low) * 6 }
            if wrapped < 0.5 { return high }
            if wrapped < 2 / 3 { return low + (2 / 3 - wrapped) * (high - low) * 6 }
            return low
        }
        return SIMD3(component(hue + 1 / 3), component(hue), component(hue - 1 / 3))
    }
}
