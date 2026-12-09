import Foundation
import Observation

/// Every Boost, saved in `Boosts.json`. One store for the whole app: Arc keeps
/// one set per account and registers it into every browser context.
@MainActor
@Observable
final class BoostStore {
    static let shared = BoostStore()

    private(set) var library: BoostLibrary
    @ObservationIgnored private let file: JSONStore<BoostLibrary>
    @ObservationIgnored private var observers: [UUID: (BoostLibrary) -> Void] = [:]

    init(persistent: Bool = true) {
        file = JSONStore("Boosts.json", persistent: persistent)
        library = file.load { BoostLibrary() }
    }

    func boosts(forHost host: String) -> [Boost] { library.boosts(forHost: host) }
    func activeBoost(forHost host: String) -> Boost? { library.activeBoost(forHost: host) }

    /// A Boost for `host` that is not in the list yet. It joins on its first
    /// `save`; until then only the previously enabled Boost has been turned off.
    func beginNewBoost(forHost host: String) -> Boost {
        change { $0.deactivate(host: host) }
        return Boost(hostPattern: host)
    }

    /// Saves an edit. An untouched new Boost is not stored.
    func save(_ boost: Boost) {
        guard library.boost(boost.id) != nil || !boost.data.isEmpty else { return }
        var boost = boost
        boost.lastModified = Boost.timestamp()
        change { $0.upsert(boost); return true }
    }

    func setActive(_ id: UUID, _ active: Bool) { change { $0.setActive(id, active) } }
    func rename(_ id: UUID, to title: String) { change { $0.rename(id, to: title) } }
    func remove(_ id: UUID) { change { $0.remove(id) != nil } }

    /// Called after every change, with the new document. Returns a token for `removeObserver`.
    @discardableResult
    func observe(_ handler: @escaping (BoostLibrary) -> Void) -> UUID {
        let token = UUID()
        observers[token] = handler
        return token
    }

    func removeObserver(_ token: UUID) { observers[token] = nil }

    func flush() { file.saveNow(library) }

    /// Replaces the document with what is on disk now, and tells the observers.
    func reloadFromDisk() {
        let next = file.load { BoostLibrary() }
        guard next != library else { return }
        library = next
        for handler in observers.values { handler(next) }
    }

    /// Test aid, off unless CRACK_BOOSTS_RELOAD_ON_SIGUSR1=1: SIGUSR1 re-reads Boosts.json, so a
    /// change of the enabled Boosts can reach open pages before there is an editor to make it.
    static func installReloadSignalIfRequested() {
        guard ProcessInfo.processInfo.environment["CRACK_BOOSTS_RELOAD_ON_SIGUSR1"] == "1", reloadSignal == nil else { return }
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { BoostStore.shared.reloadFromDisk() } }
        source.resume()
        reloadSignal = source
    }
    private static var reloadSignal: DispatchSourceSignal?

    private func change(_ body: (inout BoostLibrary) -> Bool) {
        var next = library
        guard body(&next), next != library else { return }
        library = next
        file.save(next)
        for handler in observers.values { handler(next) }
    }
}
