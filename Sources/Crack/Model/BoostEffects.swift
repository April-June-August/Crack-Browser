import Foundation

/// What one Boost puts on its host's pages, as the engine is to be told.
/// Mirrors the arguments of Arc's ten `ArcBrowserContextEffects` calls.
struct BoostEffectPlan: Equatable {
    struct Stylesheet: Equatable {
        var identifier: String
        var css: String
    }

    struct Script: Equatable {
        var identifier: String
        var source: String
    }

    var hostPattern: String
    /// In Arc's order: user CSS, font, text transform, zaps. User-origin, main frame only.
    var stylesheets: [Stylesheet] = []
    /// Runs in an isolated world at document start, on page load only.
    var script: Script?
    /// Four rows of five (H, S, L, A), applied to HSLA paint colours.
    var colorMatrix: [Float]?
    /// The page's preferred colour scheme, forced while the Boost is on. Nil leaves it to the system.
    var prefersDarkColorScheme: Bool?
    /// Whole-page zoom for the host. Nil returns the host to the default zoom.
    var zoomFactor: Float?

    /// Nothing to apply, as for an enabled Boost whose edits were all reset.
    var isEmpty: Bool { self == BoostEffectPlan(hostPattern: hostPattern) }

    /// The plan as the engine's `cef_crack_effects_set_v1` takes it; keys are omitted when unset.
    var engineJSON: String {
        var plan: [String: Any] = [:]
        if !stylesheets.isEmpty {
            plan["stylesheets"] = stylesheets.map { ["identifier": $0.identifier, "css": $0.css] }
        }
        if let script { plan["script"] = ["identifier": script.identifier, "source": script.source] }
        if let colorMatrix { plan["colorMatrix"] = colorMatrix.map(Double.init) }
        if let prefersDarkColorScheme { plan["prefersDark"] = prefersDarkColorScheme }
        if let zoomFactor { plan["zoomFactor"] = Double(zoomFactor) }
        let data = try! JSONSerialization.data(withJSONObject: plan, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}

enum BoostEffects {
    static let stylesheetSelector = "*:not(i, .material-symbols-outlined, .material-icons)"

    static func identifier(_ boostID: UUID, _ component: String) -> String { "\(boostID.uuidString):\(component)" }

    // The three templates are Arc's strings, byte for byte. Values go in unescaped, as in Arc.
    static func fontCSS(family: String) -> String {
        stylesheetSelector + " { font-family: \"" + family + "\" !important; }"
    }

    static func textTransformCSS(_ transform: BoostTextTransform) -> String {
        stylesheetSelector + " { text-transform: " + transform.rawValue + " !important; }"
    }

    static func zapsCSS(_ selectors: [String]) -> String {
        selectors.joined(separator: ",") + " { display: none !important; }"
    }

    static func zoomFactor(level: Int) -> Float { Float(level) / 100 }

    /// Arc's colour-wheel matrix. Hue runs from the secondary hue at L = 0 to
    /// the primary hue at L = 1; saturation is pulled towards the primary
    /// saturation; lightness is compressed, and mirrored when inverted.
    static func colorMatrix(_ scheme: BoostColorWheelScheme) -> [Float] {
        let primary = scheme.primaryHueDegrees / 360
        let secondary = (scheme.primaryHueDegrees + scheme.secondaryHueOffset) / 360
        let keepSaturation = scheme.advancedSettings?.preservedSaturation ?? 0.5
        let keepLightness = scheme.advancedSettings?.preservedLightness ?? 0.5
        let shift = scheme.advancedSettings?.lightnessShift.map { ($0 + 1) * 0.5 } ?? 0.5
        let a = Float((1 - keepLightness) * 0.2 * min(max(scheme.primarySaturation, 0), 1))
        let scale: Float = scheme.invertLightness ? 3 * a - 1 : 1 - 3 * a
        let base: Float = scheme.invertLightness ? 1 - a : 2 * a
        let shiftTerm = shift >= 1 ? 0.2 : max(shift, 0) * 0.4 - 0.2
        return [
            0, 0, Float(primary - secondary), 0, Float(secondary),
            0, Float(keepSaturation), 0, 0, Float((1 - keepSaturation) * scheme.primarySaturation),
            0, 0, scale, 0, base + Float(shiftTerm),
            0, 0, 0, 1, 0,
        ]
    }

    static func plan(for boost: Boost) -> BoostEffectPlan {
        var plan = BoostEffectPlan(hostPattern: boost.hostPattern)
        let data = boost.data
        if let css = data.css { plan.stylesheets.append(.init(identifier: identifier(boost.id, "user"), css: css)) }
        if let font = data.font {
            plan.stylesheets.append(.init(identifier: identifier(boost.id, "font"), css: fontCSS(family: font.family)))
        }
        if let transform = data.textTransform {
            plan.stylesheets.append(.init(identifier: identifier(boost.id, "textTransform"), css: textTransformCSS(transform)))
        }
        if !data.zaps.isEmpty {
            plan.stylesheets.append(.init(identifier: identifier(boost.id, "zaps"), css: zapsCSS(data.zaps)))
        }
        if let js = data.js { plan.script = .init(identifier: identifier(boost.id, "user"), source: js) }
        if let zoom = data.textZoom { plan.zoomFactor = zoomFactor(level: zoom.level) }
        // `themeDriven` behaves as no colour scheme at all.
        if case .colorWheelDriven(let scheme)? = data.colorScheme {
            plan.colorMatrix = colorMatrix(scheme)
            plan.prefersDarkColorScheme = scheme.baseAppearance.map { $0 == .dark }
        }
        return plan
    }

    /// One plan per host: only enabled Boosts apply, and a host has at most one.
    static func plans(for library: BoostLibrary) -> [String: BoostEffectPlan] {
        var result: [String: BoostEffectPlan] = [:]
        for boost in library.boosts where boost.isActive { result[boost.hostPattern] = plan(for: boost) }
        return result
    }
}

// MARK: - Shuffle

enum BoostShuffle {
    /// The editor's font grid, in order. `nil` is the system font, stored as "system-ui".
    static let fontFamilies: [String?] = [
        nil, "Helvetica Neue", "Avenir", "Futura", "DIN Alternate", "Arial Rounded MT Bold", "PT Mono", "Courier",
        "Times New Roman", "Charter", "Baskerville", "Hoefler Text", "Palatino", "Chalkboard", "SignPainter",
        "Snell Roundhand", "Papyrus", "Apple Chancery", "Luminari", "Wingdings",
    ]
    static let systemFontFamily = "system-ui"
    static let secondaryHueOffsets: [Double] = [45, 90]

    static func font(forOption index: Int) -> BoostFont { BoostFont(family: fontFamilies[index] ?? systemFontFamily) }

    /// Arc's Shuffle: custom CSS, JS and zaps stay; colour, font, case and size are redrawn.
    /// `unit` returns a number in 0...1 and `index` a number below its argument.
    static func shuffled(_ content: BoostContent, unit: () -> Double, index: (Int) -> Int) -> BoostContent {
        var result = content
        result.colorScheme = .colorWheelDriven(BoostColorWheelScheme(
            primaryHueDegrees: unit() * 360,
            primarySaturation: unit(),
            secondaryHueOffset: secondaryHueOffsets[index(secondaryHueOffsets.count)],
            invertLightness: index(2) == 1,
            baseAppearance: nil,
            advancedSettings: .init(preservedSaturation: unit(), preservedLightness: unit(), lightnessShift: 2 * unit() - 1)))
        // Twenty fonts and "no font", equally likely; likewise the three cases and "none".
        let fontChoice = index(fontFamilies.count + 1)
        result.font = fontChoice < fontFamilies.count ? font(forOption: fontChoice) : nil
        let transforms = BoostTextTransform.allCases
        let transformChoice = index(transforms.count + 1)
        result.textTransform = transformChoice < transforms.count ? transforms[transformChoice] : nil
        let zoom = BoostTextZoomOption.allCases[index(BoostTextZoomOption.allCases.count)]
        result.textZoom = zoom.level.map(BoostTextZoom.init(level:))
        return result
    }

    static func shuffled(_ content: BoostContent) -> BoostContent {
        shuffled(content, unit: { Double.random(in: 0...1) }, index: { Int.random(in: 0..<$0) })
    }
}
