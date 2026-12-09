import Foundation

/// What "New Boost" / "Edit Boost" mean for one page. Arc shows one of the
/// two, by whether the page's host has an enabled Boost; a disabled one does
/// not count.
enum BoostEntryTarget: Equatable {
    case new(host: String)
    case edit(Boost)
}

enum BoostEntry {
    /// The host a Boost for this page is stored under: `URL.host` as it is,
    /// without the port. Only web pages have one; Crack's internal pages take
    /// no Boost (Crack rule: no command without an effect).
    static func host(forPageURL url: String?) -> String? {
        guard let url, let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = parsed.host, !host.isEmpty else { return nil }
        return host
    }

    static func target(forHost host: String, in library: BoostLibrary) -> BoostEntryTarget {
        library.activeBoost(forHost: host).map(BoostEntryTarget.edit) ?? .new(host: host)
    }

    /// Where the Library opens an enabled Boost: "https://" + host + "/", as in Arc.
    static func homeURL(forHost host: String) -> String { "https://" + host + "/" }

    /// The Library's search field. Which fields Arc matches is not established;
    /// title and host are the two a row shows.
    static func filter(_ boosts: [Boost], query: String) -> [Boost] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return boosts }
        return boosts.filter { $0.title.lowercased().contains(q) || $0.hostPattern.lowercased().contains(q) }
    }
}
