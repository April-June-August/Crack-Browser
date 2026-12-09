import Foundation
import Observation

/// One open Boost editor: the session's rules, saved to the store on every change so the page
/// follows the controls, and kept in step when the Boost changes elsewhere.
@MainActor
@Observable
final class BoostEditorModel {
    private(set) var session: BoostEditorSession
    var showingAdvanced = false
    /// Arc's selectorPickerMode `.zap`: the page takes clicks for zapping while this is on.
    var zapping = false {
        didSet { if zapping != oldValue { onZappingChanged(zapping) } }
    }
    @ObservationIgnored var onZappingChanged: (Bool) -> Void = { _ in }
    @ObservationIgnored private let store: BoostStore
    @ObservationIgnored private var token: UUID?
    /// Whether the Boost has reached the saved list (a new one joins on its first edit).
    @ObservationIgnored private var stored: Bool
    /// The editor has nothing left to edit: its Boost was disabled or deleted.
    @ObservationIgnored var onFinished: () -> Void = {}

    init(boost: Boost, store: BoostStore = .shared) {
        session = BoostEditorSession(boost: boost)
        self.store = store
        stored = store.library.boost(boost.id) != nil
        token = store.observe { [weak self] in self?.storeChanged($0) }
    }

    func invalidate() {
        if let token { store.removeObserver(token) }
        token = nil
    }

    var boost: Boost { session.boost }
    var isStored: Bool { stored }

    // MARK: Edits

    func edit(interactive: Bool = false, _ change: (inout BoostContent) -> Void) {
        guard session.update(interactive: interactive, change) else { return }
        save()
    }

    func endDrag() { session.endInteractive() }

    func editScheme(interactive: Bool = false, _ change: (BoostColorWheelScheme) -> BoostColorWheelScheme) {
        let next = change(session.wheelSchemeOrResting)
        edit(interactive: interactive) { $0.colorScheme = .colorWheelDriven(next) }
    }

    func appendZap(_ selector: String) { if session.appendZap(selector) { save() } }
    func removeZap(_ selector: String) { if session.removeZap(selector) { save() } }

    func undo() { if session.undo() { save() } }
    func resetAll() { if session.resetAll() { showingAdvanced = false; save() } }
    func shuffle() { if session.shuffle() { save() } }

    /// "Reset to original colors" (Arc's resetColorMapping): the popover closes and the colour goes.
    func resetColors() {
        showingAdvanced = false
        edit { $0.colorScheme = nil }
    }

    private func save() {
        store.save(session.boost)
        stored = store.library.boost(session.boost.id) != nil
    }

    // MARK: Following the store

    /// Arc: enabling another Boost of the host moves the editor to it; disabling the edited one closes it.
    private func storeChanged(_ library: BoostLibrary) {
        let id = session.boost.id
        if let current = library.boost(id) {
            stored = true
            if current.isActive {
                session.adopt(title: current.title, isActive: true)
                return
            }
        } else if !stored {
            // A new Boost that has not been edited yet has nothing to follow.
            guard let other = library.activeBoost(forHost: session.boost.hostPattern) else { return }
            session = BoostEditorSession(boost: other)
            stored = true
            return
        }
        if let other = library.activeBoost(forHost: session.boost.hostPattern), other.id != id {
            showingAdvanced = false
            zapping = false
            session = BoostEditorSession(boost: other)
            stored = true
        } else {
            onFinished()
        }
    }
}
