import Foundation

/// Arc's TextFieldContainer consumes cancelOperation for its current editor
/// before Home's page dismissal. Crack's early window key router needs the same
/// ownership boundary while the field itself is hosted by SwiftUI.
@MainActor final class ManagedSpaceNameEditing {
    private struct Session {
        let token: UUID
        let owner: UUID
        let cancel: () -> Void
    }
    private var session: Session?

    var activeOwner: UUID? { session?.owner }

    @discardableResult
    func begin(owner: UUID, cancel: @escaping () -> Void) -> UUID {
        let token = UUID()
        session = Session(token: token, owner: owner, cancel: cancel)
        return token
    }

    func end(_ token: UUID) {
        guard session?.token == token else { return }
        session = nil
    }

    /// Remove ownership before the focus change can emit a second end event.
    /// A later Escape has no editor to consume it and can dismiss Home normally.
    @discardableResult
    func cancelCurrent() -> Bool {
        guard let current = session else { return false }
        session = nil
        current.cancel()
        return true
    }

    func clear() { session = nil }
}
