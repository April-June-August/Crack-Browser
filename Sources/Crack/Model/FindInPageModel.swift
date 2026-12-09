import Foundation

// Arc's find-in-page model. Foundation only, so the focused test compiles it
// on its own.

/// Find state, held per content. Dismiss sets the whole state to nil, so the
/// query does not survive.
struct FindInPageState: Equatable {
    var text = ""
    var numMatches: Int?
    var activeMatchOrdinal: Int?
    /// The last back/forward list sizes the navigation watcher saw.
    var history: FindInPageHistoryCounts?

    var result: FindInPageResultType {
        .init(text: text, numMatches: numMatches, activeMatchOrdinal: activeMatchOrdinal)
    }

    /// A CEF OnFindResult update; a negative value carries no new value.
    mutating func apply(numMatches count: Int, activeMatchOrdinal active: Int) {
        if count >= 0 { numMatches = count }
        if active >= 0 { activeMatchOrdinal = active }
    }
}

/// The result label: both values present and text non-empty, otherwise empty.
enum FindInPageResultType: Equatable {
    case empty
    case results(numMatches: Int, activeMatchOrdinal: Int)
    case noResults

    init(text: String, numMatches: Int?, activeMatchOrdinal: Int?) {
        guard let count = numMatches, let active = activeMatchOrdinal, !text.isEmpty else { self = .empty; return }
        self = count == 0 ? .noResults : .results(numMatches: count, activeMatchOrdinal: active)
    }
}

struct FindInPageHistoryCounts: Equatable {
    var back: Int
    var forward: Int
}

/// How a navigation affects an open find bar.
enum FindInPageNavigation {
    enum Mutation: Equatable {
        /// 0: back count fell and forward count rose by the same total.
        case back
        /// 1: the reverse, with the old forward item's URL equal to the new current item's.
        case forward
        /// 2: any other change of either count.
        case other
        /// 3: both counts unchanged.
        case unchanged
        /// 4: a list is nil or the new list has no current item.
        case unavailable

        /// 0, 1 and 2 send delegate(.onDidRequestDismiss); 3 and 4 keep watching.
        var dismissesFindInPage: Bool {
            switch self {
            case .back, .forward, .other: true
            case .unchanged, .unavailable: false
            }
        }
    }

    /// `forwardURLMatchesCurrent` is the old list's forwardItem URL compared with
    /// the new list's currentItem URL; it only separates `.forward` from `.other`.
    static func classify(old: FindInPageHistoryCounts?, new: FindInPageHistoryCounts?,
                         forwardURLMatchesCurrent: Bool = false) -> Mutation {
        guard let old, let new else { return .unavailable }
        let changed = old.back != new.back || old.forward != new.forward
        guard changed else { return .unchanged }
        guard old.back + old.forward == new.back + new.forward else { return .other }
        if new.back < old.back, old.forward < new.forward { return .back }
        if forwardURLMatchesCurrent, old.back < new.back, new.forward < old.forward { return .forward }
        return .other
    }
}
