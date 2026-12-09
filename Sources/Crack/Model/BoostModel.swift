import Foundation

// Boost data model. Field names and JSON shapes follow Arc's Boost format,
// so the `data` string of an Arc Boost decodes as `BoostContent` unchanged.
// Arc's cloud-only fields (author, signature, type, forkedFrom*, creatorID,
// featuresUsed) are left out: Crack's Boosts are local only.

struct BoostFont: Codable, Equatable {
    var family: String
}

enum BoostTextTransform: String, Codable, Equatable, CaseIterable {
    case capitalize, uppercase, lowercase
}

struct BoostTextZoom: Codable, Equatable {
    var level: Int
}

/// The five steps of the editor's Size button. `normal` stores no `textZoom`.
enum BoostTextZoomOption: Int, CaseIterable {
    case small, normal, medium, large, larger

    var level: Int? {
        switch self {
        case .small: 90
        case .normal: nil
        case .medium: 110
        case .large: 125
        case .larger: 150
        }
    }
}

struct BoostColorWheelScheme: Codable, Equatable {
    /// Synthesized coding gives Arc's `{"light":{}}` / `{"dark":{}}`.
    enum Appearance: Codable, Equatable {
        case light, dark
    }

    struct AdvancedSettings: Codable, Equatable {
        var preservedSaturation: Double?
        var preservedLightness: Double?
        var lightnessShift: Double?
        // Present in Arc's model with no reader found in the apply path and
        // no control in the editor. Kept so imported data round-trips.
        var secondarySaturation: Double?
        var primaryLightness: Double?
        var secondaryLightness: Double?
        var primaryColorModel: Int?
        var secondaryColorModel: Int?
    }

    var primaryHueDegrees: Double
    var primarySaturation: Double
    var secondaryHueOffset: Double
    var invertLightness: Bool
    var baseAppearance: Appearance?
    var advancedSettings: AdvancedSettings?
}

/// Synthesized coding gives Arc's `{"colorWheelDriven":{"_0":{…}}}` and
/// `{"themeDriven":{}}`.
enum BoostColorScheme: Codable, Equatable {
    case colorWheelDriven(BoostColorWheelScheme)
    case themeDriven
}

/// Arc's `BoostData.InternalData`.
struct BoostContent: Codable, Equatable {
    var css: String?
    var js: String?
    var font: BoostFont?
    var textTransform: BoostTextTransform?
    var textZoom: BoostTextZoom?
    var zaps: [String] = []
    var colorScheme: BoostColorScheme?

    init(css: String? = nil, js: String? = nil, font: BoostFont? = nil, textTransform: BoostTextTransform? = nil,
         textZoom: BoostTextZoom? = nil, zaps: [String] = [], colorScheme: BoostColorScheme? = nil) {
        self.css = css; self.js = js; self.font = font; self.textTransform = textTransform
        self.textZoom = textZoom; self.zaps = zaps; self.colorScheme = colorScheme
    }

    private enum CodingKeys: String, CodingKey {
        case css, js, font, textTransform, textZoom, zaps, colorScheme
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        css = try c.decodeIfPresent(String.self, forKey: .css)
        js = try c.decodeIfPresent(String.self, forKey: .js)
        font = try c.decodeIfPresent(BoostFont.self, forKey: .font)
        textTransform = try c.decodeIfPresent(BoostTextTransform.self, forKey: .textTransform)
        textZoom = try c.decodeIfPresent(BoostTextZoom.self, forKey: .textZoom)
        zaps = try c.decodeIfPresent([String].self, forKey: .zaps) ?? []
        colorScheme = try c.decodeIfPresent(BoostColorScheme.self, forKey: .colorScheme)
    }

    /// Nothing to apply: what "Reset all Edits" leaves, and a new Boost before its first edit.
    var isEmpty: Bool { self == BoostContent() }
}

struct Boost: Codable, Equatable, Identifiable {
    static let defaultTitle = "My Boost"

    /// Whole seconds, which is what the saved file keeps (and what Arc stores).
    static func timestamp() -> Date { Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)) }

    var id: UUID
    var title: String
    /// Compared with `URL.host` for string equality: no port, no wildcard.
    var hostPattern: String
    var isActive: Bool
    var lastModified: Date
    var data: BoostContent

    init(id: UUID = UUID(), title: String = Boost.defaultTitle, hostPattern: String, isActive: Bool = true,
         lastModified: Date = Boost.timestamp(), data: BoostContent = BoostContent()) {
        self.id = id; self.title = title; self.hostPattern = hostPattern
        self.isActive = isActive; self.lastModified = lastModified; self.data = data
    }
}

/// The saved document: every Boost, plus the rules that hold across them.
/// A value type so the rules can be tested without files or UI.
struct BoostLibrary: Codable, Equatable {
    static let currentVersion = 1

    var version = BoostLibrary.currentVersion
    private(set) var boosts: [Boost] = []

    init(boosts: [Boost] = []) {
        self.boosts = boosts
        normalize()
    }

    private enum CodingKeys: String, CodingKey { case version, boosts }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? BoostLibrary.currentVersion
        boosts = try c.decodeIfPresent([Boost].self, forKey: .boosts) ?? []
        normalize()
    }

    /// A hand-edited or imported file may enable several Boosts on one host.
    /// Keep the most recently modified one, as enabling it last would have.
    private mutating func normalize() {
        var winner: [String: Int] = [:]
        for (i, boost) in boosts.enumerated() where boost.isActive {
            if let j = winner[boost.hostPattern], boosts[j].lastModified >= boost.lastModified { continue }
            winner[boost.hostPattern] = i
        }
        for i in boosts.indices where boosts[i].isActive && winner[boosts[i].hostPattern] != i {
            boosts[i].isActive = false
        }
    }

    // MARK: Queries

    func boost(_ id: UUID) -> Boost? { boosts.first { $0.id == id } }

    /// Creation order, as the Site Control Center lists them.
    func boosts(forHost host: String) -> [Boost] { boosts.filter { $0.hostPattern == host } }

    /// At most one Boost per host is enabled. "Edit Boost" opens this one;
    /// without it the entry points read "New Boost".
    func activeBoost(forHost host: String) -> Boost? { boosts.first { $0.isActive && $0.hostPattern == host } }

    /// The Library list: by host. Arc's order within one host is not established; creation order is kept.
    var sortedForLibrary: [Boost] {
        boosts.enumerated().sorted {
            let order = $0.element.hostPattern.compare($1.element.hostPattern)
            return order == .orderedSame ? $0.offset < $1.offset : order == .orderedAscending
        }.map(\.element)
    }

    // MARK: Changes

    /// Adds or replaces a Boost. An enabled one takes over its host.
    mutating func upsert(_ boost: Boost) {
        if let i = boosts.firstIndex(where: { $0.id == boost.id }) { boosts[i] = boost } else { boosts.append(boost) }
        if boost.isActive { deactivateOthers(than: boost.id, onHost: boost.hostPattern) }
    }

    /// Enabling a Boost disables every other Boost on the same host.
    /// Whether Arc touches `lastModified` on a toggle is not established; it is left alone.
    @discardableResult
    mutating func setActive(_ id: UUID, _ active: Bool) -> Bool {
        guard let i = boosts.firstIndex(where: { $0.id == id }), boosts[i].isActive != active else { return false }
        boosts[i].isActive = active
        if active { deactivateOthers(than: id, onHost: boosts[i].hostPattern) }
        return true
    }

    /// Starting a new Boost disables the enabled one on that host at once,
    /// before the new one has any content or a place in the saved list.
    @discardableResult
    mutating func deactivate(host: String) -> Bool {
        var changed = false
        for i in boosts.indices where boosts[i].isActive && boosts[i].hostPattern == host {
            boosts[i].isActive = false
            changed = true
        }
        return changed
    }

    @discardableResult
    mutating func rename(_ id: UUID, to title: String, now: Date = Boost.timestamp()) -> Bool {
        guard let i = boosts.firstIndex(where: { $0.id == id }), boosts[i].title != title else { return false }
        boosts[i].title = title
        boosts[i].lastModified = now
        return true
    }

    @discardableResult
    mutating func remove(_ id: UUID) -> Boost? {
        guard let i = boosts.firstIndex(where: { $0.id == id }) else { return nil }
        return boosts.remove(at: i)
    }

    private mutating func deactivateOthers(than id: UUID, onHost host: String) {
        for i in boosts.indices where boosts[i].id != id && boosts[i].isActive && boosts[i].hostPattern == host {
            boosts[i].isActive = false
        }
    }
}
