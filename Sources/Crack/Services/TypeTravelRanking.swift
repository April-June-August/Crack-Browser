import Foundation

/// The parts of Arc's suggestion engine that rank Space and folder actions
/// and commands.
///
/// Every candidate gets feature values; each is turned into a z-score over
/// the candidates that carry that feature, and the score is a weighted mean of
/// the category scores plus the boosts that apply. A Space or folder
/// candidate carries two features: its archetype value and a candidate bump.
enum TypeTravelRanking {
    // MARK: Configuration defaults

    /// ArchetypeConfiguration values for the kinds Crack's command bar lists.
    enum Archetype {
        static let typeTravel = 104.0
        static let tab = 101.0
        static let chromiumHistory = 100.0
        static let topDomains = 96.1
        static let navigateWhatYouTyped = 1.0
        static let searchWhatYouTyped = 1.0
    }
    /// ConfigurationSection weights: archetype 35, importance 10. Within
    /// importance, typeTravelCandidateBump is the only feature a TypeTravel
    /// candidate has, so its item weight (1) cancels out of the category mean.
    static let archetypeWeight = 35.0
    static let importanceWeight = 10.0

    /// Boost defaults: weight and score.
    static let recentlyUsedBoost = (weight: 15.0, score: 3.0)
    static let prefixForLongQueryBoost = (weight: 40.0, score: 3.0)

    // MARK: Candidate bump

    enum Bump {
        static let focusSpace = 1.4
        static let moveToSpace = 1.2
        static let moveToFolder = 1.0
        static let openFolder = 1.0
        /// A menu item without its own bump. Arc's per-item values are unresolved.
        static let command = 1.0
    }

    // MARK: Usage (CommandBarAdditionalRankingDataStoreClient)

    /// The usage key for the action.
    static func usageKey(for kind: SuggestionKind) -> String? {
        switch kind {
        case .switchSpace(let id): return "focusSpace:\(id.uuidString)"
        case .moveToSpace(let id): return "moveToSpace:\(id.uuidString)"
        case .moveToFolder(let id): return "moveToFolder:\(id.uuidString)"
        case .openFolder(let id): return "openFolder\(id.uuidString)"
        default: return nil
        }
    }

    /// executedTypeTravelAction for a committed command bar result.
    @MainActor
    static func recordExecution(_ kind: SuggestionKind, in store: SidebarStore, profileID: UUID? = nil) {
        guard let key = usageKey(for: kind) else { return }
        store.recordTypeTravelExecution(key: key, profileID: profileID)
    }

    static func bump(for kind: SuggestionKind) -> Double? {
        switch kind {
        case .switchSpace: return Bump.focusSpace
        case .moveToSpace: return Bump.moveToSpace
        case .moveToFolder: return Bump.moveToFolder
        case .openFolder: return Bump.openFolder
        case .command: return Bump.command
        default: return nil
        }
    }

    /// Crack's result kinds as Arc archetypes. An archived tab is listed with the
    /// tab value; Arc's archetype for it is not known.
    static func archetype(for kind: SuggestionKind) -> Double {
        switch kind {
        case .switchToTab, .archived: return Archetype.tab
        case .history: return Archetype.chromiumHistory
        case .topDomain: return Archetype.topDomains
        case .navigate: return Archetype.navigateWhatYouTyped
        case .search: return Archetype.searchWhatYouTyped
        case .command, .switchSpace, .moveToSpace, .openFolder, .moveToFolder: return Archetype.typeTravel
        }
    }

    // MARK: Normalizer

    struct Statistics: Equatable {
        var mean = 0.0
        var standardDeviation = 0.0

        /// Mean and population standard deviation of one feature's values.
        init(_ values: [Double]) {
            guard !values.isEmpty else { return }
            let count = Double(values.count)
            mean = values.reduce(0, +) / count
            standardDeviation = (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / count).squareRoot()
        }

        /// A zero deviation normalizes to 0. Both features used here count
        /// upward (bits 0 and 17 of the 0xab6db mask), so the sign is kept.
        func normalized(_ value: Double) -> Double {
            standardDeviation == 0 ? 0 : (value - mean) / standardDeviation
        }
    }

    // MARK: Boost conditions

    /// recentlyUseTypeTravel: more than one execution left after pruning.
    static func isRecentlyUsed(_ usage: TypeTravelUsage?, now: Date) -> Bool {
        guard let usage else { return false }
        return usage.pruned(now: now).executed.count > 1
    }

    /// typeTravelPrefixForLongQuery: a query longer than two characters that
    /// one of the candidate's searchable phrases starts with.
    static func isPrefixForLongQuery(_ query: String, phrases: [String]) -> Bool {
        let query = query.lowercased()
        guard query.count > 2 else { return false }
        return phrases.contains { $0.lowercased().hasPrefix(query) }
    }

    // MARK: Score

    /// The weighted mean of the archetype and importance category scores and
    /// the boosts that apply.
    static func score(archetype: Double, bump: Double, recentlyUsed: Bool, prefixForLongQuery: Bool,
                      archetypes: Statistics, bumps: Statistics) -> Double {
        var terms = [(score: archetypes.normalized(archetype), weight: archetypeWeight),
                     (score: bumps.normalized(bump), weight: importanceWeight)]
        if recentlyUsed { terms.append((recentlyUsedBoost.score, recentlyUsedBoost.weight)) }
        if prefixForLongQuery { terms.append((prefixForLongQueryBoost.score, prefixForLongQueryBoost.weight)) }
        let total = terms.reduce(0) { $0 + $1.weight }
        return terms.reduce(0) { $0 + $1.score * $1.weight } / total
    }
}
