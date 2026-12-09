import Combine
import Foundation

// Arc's "Change Profile" sheet model. The views are in ChangeProfileDialog.swift.
// Crack uses this sheet for its own flow only: choosing a Profile for an archived
// Space whose Profile no longer exists. Arc's own entry (changing a Space's
// Profile) is not wired to it.

/// One row of the sheet's Profile menu: Arc's `Profile` and its `userVisibleName`.
struct ChangeProfileDialogOption: Identifiable, Equatable {
    let id: UUID
    let name: String
}

/// The sheet's caller-dependent text. Arc builds the title from three runs
/// and has one message and one primary title.
struct ChangeProfileDialogText: Equatable {
    /// Regular weight.
    var titleLead: String
    /// Bold.
    var titleSubject: String
    /// Regular weight.
    var titleTail: String
    var message: String
    var primaryTitle: String
    /// The bold run of the picker row; " Profile" follows it.
    var pickerSubject: String

    static let arcMessage = "Each Profile has different browser data, so you might get logged out of some websites, see different Favorites up top, or need to re-install extensions."

    /// Arc's own text: "Change <Space>’s Profile", primary "Change Profile".
    static func change(spaceName: String) -> Self {
        Self(titleLead: "Change ", titleSubject: "\(spaceName)’s", titleTail: " Profile",
             message: arcMessage, primaryTitle: "Change Profile", pickerSubject: "\(spaceName)’s")
    }

    /// Crack-specific: restoring an archived Space whose Profile is gone.
    /// `missingProfileName` is the name recorded when the Space was archived.
    static func restoreArchivedSpace(named spaceName: String, missingProfileName: String) -> Self {
        let gone = missingProfileName.isEmpty ? "The Profile this Space used no longer exists."
            : "The “\(missingProfileName)” Profile this Space used no longer exists."
        return Self(titleLead: "Choose a Profile for ", titleSubject: spaceName, titleTail: "",
                    message: "\(gone) Choose another Profile to restore it with.\n\n\(arcMessage)",
                    primaryTitle: "Restore Space", pickerSubject: "\(spaceName)’s")
    }
}

/// The dialog context: the Profiles, the published selection, and the two
/// outcomes.
@MainActor
final class ChangeProfileDialogContext: ObservableObject {
    enum DialogAction: Equatable {
        case dismiss
        case complete(UUID)
    }

    let profiles: [ChangeProfileDialogOption]
    let text: ChangeProfileDialogText
    /// Arc's `inputState`: the chosen Profile and the name the picker shows.
    @Published var selection: ChangeProfileDialogOption
    @Published private(set) var dialogAction: DialogAction?

    /// nil when there is no Profile to choose. Arc opens on the current Profile;
    /// a caller without one in the list gets the first Profile.
    init?(profiles: [ChangeProfileDialogOption], selected: UUID?, text: ChangeProfileDialogText) {
        guard let initial = profiles.first(where: { $0.id == selected }) ?? profiles.first else { return nil }
        self.profiles = profiles
        self.text = text
        selection = initial
    }

    /// Menu row action.
    func select(_ option: ChangeProfileDialogOption) {
        guard profiles.contains(option) else { return }
        selection = option
    }

    /// Primary button: complete with the selected Profile. Arc's button is
    /// always enabled.
    func primaryAction() {
        guard dialogAction == nil else { return }
        dialogAction = .complete(selection.id)
    }

    /// Cancel button and cancelOperation:.
    func cancel() {
        guard dialogAction == nil else { return }
        dialogAction = .dismiss
    }
}
