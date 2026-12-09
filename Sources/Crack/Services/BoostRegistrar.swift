import Foundation

/// Keeps the engine's per-host plans equal to the enabled Boosts.
@MainActor
final class BoostRegistrar {
    static let shared = BoostRegistrar()

    /// How a plan reaches the engine (nil removes the host's plan). Returns false when the engine did not take it.
    /// Set before `start`; this file stays free of the engine module so the logic can be tested alone.
    var send: (_ host: String, _ planJSON: String?) -> Bool = { _, _ in false }
    /// The "Enable Boosts on websites you visit" setting. Off withdraws every plan and keeps the store as it is.
    var isEnabled = true {
        didSet { if isEnabled != oldValue, let store { sync(store.library) } }
    }
    private var applied: [String: BoostEffectPlan] = [:]
    /// Zaps shown again for a moment while the editor's shelf previews them (Arc's zapToPreview).
    private var previewedZaps: [UUID: String] = [:]
    private var token: UUID?
    private weak var store: BoostStore?

    /// Call once Chromium is running. Later changes to the store follow by themselves.
    func start(store: BoostStore? = nil) {
        guard token == nil else { return }
        let store = store ?? .shared
        self.store = store
        sync(store.library)
        token = store.observe { [weak self] in self?.sync($0) }
    }

    func stop() {
        if let token { store?.removeObserver(token) }
        token = nil
        sync(BoostLibrary())
    }

    /// Lets the page show one zapped selector again without changing the Boost; nil ends the preview.
    func setPreviewedZap(_ selector: String?, for id: UUID) {
        guard previewedZaps[id] != selector else { return }
        previewedZaps[id] = selector
        if let store { sync(store.library) }
    }

    /// Sends only what differs from the last plans the engine accepted.
    func sync(_ library: BoostLibrary) {
        var library = library
        if !previewedZaps.isEmpty {
            library = BoostLibrary(boosts: library.boosts.map { boost in
                guard let selector = previewedZaps[boost.id] else { return boost }
                var boost = boost
                boost.data.zaps.removeAll { $0 == selector }
                return boost
            })
        }
        // An enabled Boost with nothing in it has no plan, like a disabled one.
        let next = isEnabled ? BoostEffects.plans(for: library).filter { !$0.value.isEmpty } : [:]
        for (host, plan) in next where applied[host] != plan {
            if send(host, plan.engineJSON) { applied[host] = plan }
        }
        for host in Array(applied.keys) where next[host] == nil {
            if send(host, nil) { applied[host] = nil }
        }
    }
}
