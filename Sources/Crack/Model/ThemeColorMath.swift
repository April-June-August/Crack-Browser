import Foundation

/// Arc's theme color math. All values here are unpremultiplied.
struct ThemeRGBA: Equatable, Hashable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double = 1

    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }
    init(hex: String) {
        let c = HexColor.components(hex) ?? (0.5, 0.5, 0.5)
        self.init(c.r, c.g, c.b)
    }
    static let white = Self(1, 1, 1)
    static let black = Self(0, 0, 0)
    static let clear = Self(0, 0, 0, 0)
    func alpha(_ value: Double) -> Self { Self(r, g, b, value) }
    func mix(_ other: Self, _ t: Double) -> Self {
        Self(r + (other.r-r)*t, g + (other.g-g)*t, b + (other.b-b)*t, a + (other.a-a)*t)
    }
    /// Source-over in extended sRGB, like NSColor blend(with:).
    func over(_ background: Self) -> Self {
        let alpha = a + background.a * (1-a)
        guard alpha > .ulpOfOne else { return .clear }
        return Self((r*a + background.r*background.a*(1-a))/alpha,
                    (g*a + background.g*background.a*(1-a))/alpha,
                    (b*a + background.b*background.a*(1-a))/alpha, alpha)
    }
    var luminance: Double {
        // Arc uses the historical 0.03928 breakpoint, not uncorrected RGB.
        func linear(_ v: Double) -> Double { v <= 0.03928 ? v/12.92 : pow((v+0.055)/1.055, 2.4) }
        return 0.2126*linear(r) + 0.7152*linear(g) + 0.0722*linear(b)
    }
    func contrast(_ other: Self) -> Double {
        let x = luminance + 0.05, y = other.luminance + 0.05
        return max(x,y) / max(0.000001, min(x,y))
    }
    var hsl: (h: Double, s: Double, l: Double) {
        let hi = max(r,g,b), lo = min(r,g,b), d = hi-lo, l = (hi+lo)/2
        guard d > 0.0000001 else { return (0,0,l) }
        var h: Double
        if hi == r { h = ((g-b)/d).truncatingRemainder(dividingBy: 6) }
        else if hi == g { h = (b-r)/d+2 }
        else { h = (r-g)/d+4 }
        return ((h/6+1).truncatingRemainder(dividingBy: 1), d/(1-abs(2*l-1)), l)
    }
    static func hsl(_ h: Double, _ s: Double, _ l: Double) -> Self {
        let h = (h.truncatingRemainder(dividingBy: 1)+1).truncatingRemainder(dividingBy: 1)
        let c = (1-abs(2*l-1))*s, x = c*(1-abs((h*6).truncatingRemainder(dividingBy: 2)-1)), m = l-c/2
        switch Int(h*6) {
        case 0: return Self(c+m,x+m,m)
        case 1: return Self(x+m,c+m,m)
        case 2: return Self(m,c+m,x+m)
        case 3: return Self(m,x+m,c+m)
        case 4: return Self(x+m,m,c+m)
        default: return Self(c+m,m,x+m)
        }
    }
    /// Adjust HSL lightness in 0.01 increments until the relative-luminance bound
    /// is reached.
    func boundedLuminance(_ lower: Double, _ upper: Double) -> Self {
        let hsl = hsl
        let direction = luminance < lower ? 1.0 : (luminance > upper ? -1.0 : 0)
        guard direction != 0 else { return self }
        var color = self, lightness = hsl.l
        for _ in 0..<102 {
            lightness = min(1, max(0, lightness + direction*0.01))
            color = Self.hsl(hsl.h,hsl.s,lightness)
            if direction > 0 ? color.luminance >= lower : color.luminance <= upper { break }
            if lightness == 0 || lightness == 1 { break }
        }
        return color
    }
    var linear: Self {
        func f(_ x: Double) -> Double { abs(x) <= 0.04045 ? x/12.92 : (x < 0 ? -1 : 1)*pow((abs(x)+0.055)/1.055,2.4) }
        return Self(f(r),f(g),f(b),a)
    }
    var srgb: Self {
        func f(_ x: Double) -> Double { abs(x) <= 0.0031308 ? 12.92*x : (x < 0 ? -1 : 1)*(1.055*pow(abs(x),1/2.4)-0.055) }
        return Self(f(r),f(g),f(b),a)
    }
    var oklab: Self {
        let c = linear
        let l = cbrt(0.4122214708*c.r+0.5363325363*c.g+0.0514459929*c.b)
        let m = cbrt(0.2119034982*c.r+0.6806995451*c.g+0.1073969566*c.b)
        let s = cbrt(0.0883024619*c.r+0.2817188376*c.g+0.6299787005*c.b)
        return Self(0.2104542553*l+0.793617785*m-0.0040720468*s,
                    1.9779984951*l-2.428592205*m+0.4505937099*s,
                    0.0259040371*l+0.7827717662*m-0.808675766*s,a)
    }
    var oklabToLinear: Self {
        let l = pow(r+0.3963377774*g+0.2158037573*b,3)
        let m = pow(r-0.1055613458*g-0.0638541728*b,3)
        let s = pow(r-0.0894841775*g-1.291485548*b,3)
        return Self(4.0767416621*l-3.3077115913*m+0.2309699292*s,
                    -1.2684380046*l+2.6097574011*m-0.3413193965*s,
                    -0.0041960863*l-0.7034186147*m+1.707614701*s,a)
    }
}

struct ThemeSemanticPalette {
    private final class Cached: NSObject {
        let palette: ThemeSemanticPalette
        init(_ palette: ThemeSemanticPalette) { self.palette = palette }
    }
    private static let cache: NSCache<NSString, Cached> = {
        let cache = NSCache<NSString, Cached>(); cache.countLimit = 256; return cache
    }()
    var foregroundPrimary: ThemeRGBA
    var foregroundSecondary: ThemeRGBA
    var foregroundTertiary: ThemeRGBA
    var maxContrast: ThemeRGBA
    var minContrast: ThemeRGBA
    var backgroundExtra: ThemeRGBA
    var background: ThemeRGBA
    var focus: ThemeRGBA
    var hover: ThemeRGBA
    var cutout: ThemeRGBA
    var title: ThemeRGBA
    var subtitle: ThemeRGBA

    /// Preserve the actual tinted ink and alpha blends, not white/black substitutes.
    static func make(_ primary: ThemeRGBA, dark: Bool) -> Self {
        let key = "\(primary.r),\(primary.g),\(primary.b),\(primary.a),\(dark)" as NSString
        if let hit = cache.object(forKey: key) { return hit.palette }
        let light = primary.boundedLuminance(0.85,0.95)
        let mid = primary.boundedLuminance(0.3,0.5)
        let shade = primary.boundedLuminance(0,0.5)
        let deep = primary.boundedLuminance(0,0.1)
        let result = make(light: light, mid: mid, shade: shade, deep: deep, dark: dark)
        cache.setObject(Cached(result), forKey: key)
        return result
    }
    static func make(light: ThemeRGBA, mid: ThemeRGBA, shade: ThemeRGBA, deep: ThemeRGBA, dark: Bool) -> Self {
        if dark {
            return Self(foregroundPrimary: light, foregroundSecondary: mid, foregroundTertiary: shade,
                maxContrast: light, minContrast: deep,
                backgroundExtra: deep.alpha(0.15).over(.black), background: deep.alpha(0.30).over(.black),
                focus: deep.alpha(0.65).over(ThemeRGBA.white.alpha(0.45)), hover: deep.alpha(0.35).over(ThemeRGBA.white.alpha(0.20)),
                cutout: deep, title: deep.alpha(0.15).over(.white), subtitle: light.alpha(0.5).over(.black))
        }
        return Self(foregroundPrimary: shade, foregroundSecondary: mid, foregroundTertiary: light,
            maxContrast: deep, minContrast: light,
            backgroundExtra: deep.alpha(0.01).over(.white), background: deep.alpha(0.10).over(.white),
            focus: deep.alpha(0.50).over(.white), hover: deep.alpha(0.20).over(.white),
            cutout: light, title: deep.alpha(0.30).over(.black), subtitle: deep.alpha(0.40).over(.white))
    }
    /// Compare title contrast on the source colour.
    /// The forced-appearance implementation supplies +/-21 (the maximum ratio).
    static func prefersDark(_ primary: ThemeRGBA, bias: Double = 0) -> Bool {
        let light = make(primary,dark: false).title.contrast(primary)
        let dark = make(primary,dark: true).title.contrast(primary)
        return dark + bias >= light
    }
}

/// Prepared once per palette update; also used by the GPU renderer's reference tests.
struct ThemeGradient: Equatable {
    var base: [ThemeRGBA]
    var overlay: [ThemeRGBA]
    var intensity: Double
    var dark: Bool
    var opaque: Bool
    var legacyAlphas: SIMD2<Double>? = nil
    var alpha: Double { 0.2 + 0.55 * min(1,max(0,intensity)) }
    var underlay: ThemeRGBA { (dark ? ThemeRGBA.black : .white).alpha(min(alpha,0.5)*(dark ? 0.35 : 1)) }

    /// Physical aspect compensation for the diagonal base; the third-colour
    /// overlay runs top-to-bottom. Positions are NOT three independent radial
    /// blobs: the pad derives hue/lightness and colour order.
    static func baseProgress(x: Double, y: Double, aspect: Double) -> Double {
        let ratio = max(0.001,aspect)
        let start = ratio <= 1 ? (0.5-ratio*0.5,0.0) : (0.0,0.5-0.5/ratio)
        let end = ratio <= 1 ? (0.5+ratio*0.5,1.0) : (1.0,0.5+0.5/ratio)
        let dx = end.0-start.0, dy = end.1-start.1, norm = dx*dx+dy*dy
        func at(_ x: Double,_ y: Double) -> Double { min(1,max(0,((x-start.0)*dx+(y-start.1)*dy)/norm)) }
        // Arc clamps at each vertex, then interpolates the vertex outputs.
        return at(0,0)*(1-x)*(1-y)+at(1,0)*x*(1-y)+at(0,1)*(1-x)*y+at(1,1)*x*y
    }
    func sample(x: Double, y: Double, aspect: Double) -> ThemeRGBA {
        if let alphas = legacyAlphas, let first = base.first {
            let p = min(1,max(0,y))*Double(max(1,base.count-1))
            let lo = min(base.count-1,Int(p)), hi = min(base.count-1,lo+1)
            return (base.count == 1 ? first : base[lo].mix(base[hi],p-Double(lo))).alpha(alphas.x+(alphas.y-alphas.x)*y)
        }
        func gradient(_ colors: [ThemeRGBA], _ t: Double) -> ThemeRGBA {
            guard let first = colors.first else { return .clear }
            return (colors.count == 1 ? first : first.mix(colors[1], t)).oklabToLinear.alpha(
                (colors.count == 1 ? first.a : first.a+(colors[1].a-first.a)*t)*alpha)
        }
        let t = min(1,Self.baseProgress(x:x,y:y,aspect:aspect)*4/3)
        let bottom = gradient(base,t)
        let rgb = overlay.isEmpty ? bottom : gradient(overlay,y).over(bottom)
        let result = rgb.srgb.over(underlay)
        return opaque ? result.over(dark ? ThemeRGBA(0.12,0.12,0.14) : ThemeRGBA(0.92,0.92,0.92)) : result
    }
}

enum ThemeControlFeedback {
    // Opacity per overlay: grain, sand, denim, tweed.
    static func textureOpacity(_ style: String) -> Double {
        switch style { case "sand": return 0.15; case "denim": return 0.6; case "tweed": return 0.4; default: return 0.8 }
    }
    static func crossed(_ old: Double, _ new: Double, step: Double) -> Bool {
        guard old != new, step > 0, old.isFinite, new.isFinite else { return false }
        let low = min(old,new), high = max(old,new)
        return (0...Int((1/step).rounded())).contains { let tick = Double($0)*step; return tick >= low && tick <= high }
    }
    static func amplitude(_ value: Double) -> Double { 15 * min(1,max(0,value)) }
}
