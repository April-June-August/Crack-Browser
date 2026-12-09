import CoreGraphics
import Foundation

// The Boost editor's state and rules, free of UI, following Arc's Boosts
// editor and its color picker.

/// Arc's ColorPicker geometry: a puck's centre for a hue and a saturation, and back.
enum BoostColorWheelGeometry {
    /// The primary puck's radius. The usable radius is half the picker's shorter side minus this.
    static let puckRadius: CGFloat = 18
    /// A puck never sits closer to the centre than a tenth of the usable radius.
    static let innerFraction: CGFloat = 0.1

    static func usableRadius(in rect: CGRect) -> CGFloat { min(rect.width, rect.height) * 0.5 - puckRadius }

    /// 0° points right and angles grow clockwise on screen (y down), as the editor draws them.
    static func point(hueDegrees: Double, saturation: Double, in rect: CGRect) -> CGPoint {
        let fraction = saturation >= 1 ? 1 : max(saturation, 0) * (1 - innerFraction) + innerFraction
        let radius = fraction * usableRadius(in: rect), angle = hueDegrees * .pi / 180
        return CGPoint(x: rect.midX + radius * cos(angle), y: rect.midY + radius * sin(angle))
    }

    static func hueDegrees(at point: CGPoint, in rect: CGRect) -> Double {
        let degrees = atan2(point.y - rect.midY, point.x - rect.midX) * 180 / .pi
        return degrees >= 0 ? degrees : degrees + 360
    }

    static func saturation(at point: CGPoint, in rect: CGRect) -> Double {
        let distance = hypot(point.x - rect.midX, point.y - rect.midY)
        let value = (distance / usableRadius(in: rect) - innerFraction) / (1 - innerFraction)
        return value >= 1 ? 1 : max(value, 0)
    }
}

extension BoostColorWheelScheme {
    /// Where the pucks rest before any colour is set: 0°, 40.5 pt out on the 147 pt picker, 45° apart.
    static let defaultSaturation = 0.7
    static let defaultSecondaryHueOffset = 45.0
    /// The advanced sliders' resting values (the matrix's own defaults).
    static let defaultAdvanced = AdvancedSettings(preservedSaturation: 0.5, preservedLightness: 0.5, lightnessShift: 0)

    /// What the pucks show when the Boost has no colour: the last wheel scheme's offset is remembered.
    static func resting(after last: BoostColorWheelScheme?) -> BoostColorWheelScheme {
        BoostColorWheelScheme(primaryHueDegrees: 0, primarySaturation: defaultSaturation,
                              secondaryHueOffset: last?.secondaryHueOffset ?? defaultSecondaryHueOffset,
                              invertLightness: false, baseAppearance: nil, advancedSettings: nil)
    }

    /// The wheel and the invert button store a light base appearance. When Arc stores dark is not established.
    private func fromWheel() -> BoostColorWheelScheme {
        var next = self
        next.baseAppearance = .light
        return next
    }

    func draggingPrimary(to point: CGPoint, in rect: CGRect) -> BoostColorWheelScheme {
        var next = fromWheel()
        next.primaryHueDegrees = BoostColorWheelGeometry.hueDegrees(at: point, in: rect)
        next.primarySaturation = BoostColorWheelGeometry.saturation(at: point, in: rect)
        return next
    }

    /// The secondary puck only sets its angle from the primary one; it keeps the primary's distance.
    func draggingSecondary(to point: CGPoint, in rect: CGRect) -> BoostColorWheelScheme {
        var next = fromWheel()
        let offset = BoostColorWheelGeometry.hueDegrees(at: point, in: rect) - primaryHueDegrees
        next.secondaryHueOffset = offset >= 0 ? offset : offset + 360
        return next
    }

    func togglingInvert() -> BoostColorWheelScheme {
        var next = fromWheel()
        next.invertLightness.toggle()
        return next
    }

    /// The advanced sliders write all three values and no base appearance.
    func settingAdvanced(_ change: (inout AdvancedSettings) -> Void) -> BoostColorWheelScheme {
        var next = self
        var advanced = advancedSettings ?? Self.defaultAdvanced
        advanced.preservedSaturation = advanced.preservedSaturation ?? Self.defaultAdvanced.preservedSaturation
        advanced.preservedLightness = advanced.preservedLightness ?? Self.defaultAdvanced.preservedLightness
        advanced.lightnessShift = advanced.lightnessShift ?? Self.defaultAdvanced.lightnessShift
        change(&advanced)
        next.advancedSettings = advanced
        next.baseAppearance = nil
        return next
    }
}

extension BoostTextZoomOption {
    /// The Size button: none, 110%, 125%, 150%, 90%, none.
    static let cycle: [BoostTextZoomOption] = [.normal, .medium, .large, .larger, .small]

    init(level: Int?) { self = Self.allCases.first { $0.level == level } ?? .normal }

    var next: BoostTextZoomOption {
        let i = Self.cycle.firstIndex(of: self) ?? 0
        return Self.cycle[(i + 1) % Self.cycle.count]
    }
}

extension BoostTextTransform {
    /// The Case button: none, AA, aa, Aa, none.
    static let cycle: [BoostTextTransform?] = [nil, .uppercase, .lowercase, .capitalize]

    static func next(after current: BoostTextTransform?) -> BoostTextTransform? {
        let i = cycle.firstIndex(of: current) ?? 0
        return cycle[(i + 1) % cycle.count]
    }
}

/// One open editor: the Boost being edited and what Undo can take back.
/// Arc's ChangeStack is `changes: [Change(before, after)]` and a cursor; its editor offers Undo only.
struct BoostEditorSession: Equatable {
    private(set) var boost: Boost
    /// Contents to return to, oldest first. Covers this editor session only.
    private(set) var undoStack: [BoostContent] = []
    /// The content before a drag began; the whole drag is one Undo step.
    private(set) var beforeInteractive: BoostContent?
    /// The last colour the wheel produced, kept through "Reset all Edits".
    private(set) var lastWheelScheme: BoostColorWheelScheme?

    init(boost: Boost) {
        self.boost = boost
        if case .colorWheelDriven(let scheme) = boost.data.colorScheme { lastWheelScheme = scheme }
    }

    var canUndo: Bool { !undoStack.isEmpty || beforeInteractive != nil }

    var wheelScheme: BoostColorWheelScheme? {
        if case .colorWheelDriven(let scheme) = boost.data.colorScheme { return scheme }
        return nil
    }

    /// What the wheel draws and edits from: the Boost's scheme, or the resting pucks.
    var wheelSchemeOrResting: BoostColorWheelScheme { wheelScheme ?? .resting(after: lastWheelScheme) }

    /// Applies an edit. A drag passes `interactive` for every step and ends with `endInteractive`.
    /// Returns false when nothing changed.
    @discardableResult
    mutating func update(interactive: Bool = false, _ edit: (inout BoostContent) -> Void) -> Bool {
        var next = boost.data
        edit(&next)
        guard next != boost.data else { return false }
        if interactive {
            if beforeInteractive == nil { beforeInteractive = boost.data }
        } else {
            undoStack.append(beforeInteractive ?? boost.data)
            beforeInteractive = nil
        }
        set(next)
        return true
    }

    /// The end of a drag: its starting content becomes one Undo step.
    mutating func endInteractive() {
        guard let before = beforeInteractive else { return }
        beforeInteractive = nil
        if before != boost.data { undoStack.append(before) }
    }

    @discardableResult
    mutating func undo() -> Bool {
        endInteractive()
        guard let previous = undoStack.popLast() else { return false }
        set(previous)
        return true
    }

    /// "Reset all Edits": no confirmation, and one Undo step.
    @discardableResult
    mutating func resetAll() -> Bool { update { $0 = BoostContent() } }

    @discardableResult
    mutating func shuffle(unit: () -> Double = { Double.random(in: 0...1) },
                          index: (Int) -> Int = { Int.random(in: 0..<$0) }) -> Bool {
        update { $0 = BoostShuffle.shuffled($0, unit: unit, index: index) }
    }

    /// A zap joins the list once (Arc's appendZap merges it); each zap or unzap is one Undo step.
    @discardableResult
    mutating func appendZap(_ selector: String) -> Bool {
        update { if !$0.zaps.contains(selector) { $0.zaps.append(selector) } }
    }

    @discardableResult
    mutating func removeZap(_ selector: String) -> Bool {
        update { $0.zaps.removeAll { $0 == selector } }
    }

    /// The store's copy changed outside this editor (renamed, toggled). Edits stay as they are.
    mutating func adopt(title: String, isActive: Bool) {
        boost.title = title
        boost.isActive = isActive
    }

    private mutating func set(_ content: BoostContent) {
        boost.data = content
        if case .colorWheelDriven(let scheme) = content.colorScheme { lastWheelScheme = scheme }
    }
}
