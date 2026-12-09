import Combine
import SwiftUI

// Arc's "Create a new Profile" model. The views are in CreateProfileDialog.swift.

/// ProfilesUI.CreateProfileDialogBehavior. The window feature passes 0 (createOnly)
/// only from Space creation; every other entry point passes 1 (createAndSelect),
/// which adds the "Which Spaces should use this Profile?" step.
enum CreateProfileDialogBehavior: Equatable {
    case createOnly
    case createAndSelect
}

/// ProfilesUI.CreateProfileDialogSpaceInfo {id, title, background}. Arc keeps the
/// theme's background configuration; Crack hands over the rendered theme view.
struct CreateProfileDialogSpaceInfo: Identifiable {
    let id: UUID
    let title: String
    let background: AnyView
}

/// ProfilesUI.ProfileNameInputState {limit, existingProfileNames, profileNameRawValue}.
struct ProfileNameInputState: Equatable {
    static let reservedNames = ["System Profile", "Guest Profile", "__ARC_SYSTEM_PROFILE"]

    let limit: Int
    var existingProfileNames: Set<String>
    /// A changed value has every newline scalar replaced by a space, then is cut
    /// to `limit` characters.
    var profileNameRawValue: String {
        didSet {
            guard profileNameRawValue != oldValue else { return }
            var scalars = String.UnicodeScalarView()
            for scalar in profileNameRawValue.unicodeScalars {
                if CharacterSet.newlines.contains(scalar) { scalars.append(" ") } else { scalars.append(scalar) }
            }
            var value = String(scalars)
            if value.count > limit { value = String(value.prefix(limit)) }
            if value != profileNameRawValue { profileNameRawValue = value }
        }
    }

    /// The context passes limit 500 and an empty name.
    init(limit: Int = 500, existingProfileNames: Set<String>, profileNameRawValue: String = "") {
        self.limit = limit
        self.existingProfileNames = existingProfileNames
        self.profileNameRawValue = profileNameRawValue
    }

    /// Only spaces and tabs are trimmed.
    var profileName: String { profileNameRawValue.trimmingCharacters(in: .whitespaces) }

    var isValid: Bool {
        let name = profileName
        guard !name.isEmpty, !Self.reservedNames.contains(name), !existingProfileNames.contains(name) else { return false }
        return !name.contains("\n")
    }

    /// The name box's error line; empty when there is nothing to say.
    var validationMessage: String {
        let name = profileName
        if existingProfileNames.contains(name) { return "A Profile with that name already exists." }
        if !Self.reservedNames.contains(name), !name.contains("\n") { return "" }
        return "Invalid Profile name."
    }
}

/// ProfilesUI.CreateProfileDialogContext.
@MainActor
final class CreateProfileDialogContext: ObservableObject {
    enum Step: Equatable {
        case createProfile
        case selectSpaces
    }

    enum DialogAction: Equatable {
        case complete(name: String, spaceIDs: [UUID])
        case dismiss
    }

    let spaces: [CreateProfileDialogSpaceInfo]
    @Published var selectedSpaces: [UUID]
    @Published var inputState: ProfileNameInputState
    @Published var currentStep: Step = .createProfile
    @Published var dialogAction: DialogAction?
    let behavior: CreateProfileDialogBehavior
    private(set) var isCreateProfileStepValid = false
    private(set) var isSelectSpacesStepValid = false
    private var subscriptions = Set<AnyCancellable>()

    init(spaces: [CreateProfileDialogSpaceInfo], existingProfileNames: Set<String>, selectedSpaces: [UUID],
         behavior: CreateProfileDialogBehavior) {
        self.spaces = spaces
        self.selectedSpaces = selectedSpaces
        self.behavior = behavior
        inputState = ProfileNameInputState(existingProfileNames: existingProfileNames)
        // Arc's name sink captures the selection the dialog opened with, not the
        // current one; both flags follow the edited name.
        $inputState.sink { [weak self, initialSelection = selectedSpaces] state in
            guard let self else { return }
            let valid = state.isValid
            self.isSelectSpacesStepValid = valid && !initialSelection.isEmpty
            self.isCreateProfileStepValid = valid
        }.store(in: &subscriptions)
        $selectedSpaces.sink { [weak self] selection in
            guard let self else { return }
            self.isSelectSpacesStepValid = self.inputState.isValid && !selection.isEmpty
        }.store(in: &subscriptions)
    }

    /// Two-step dialogs advance from the name; otherwise a valid step completes
    /// with the trimmed name and the current selection.
    func primaryAction() {
        if behavior == .createAndSelect, currentStep != .selectSpaces {
            guard isCreateProfileStepValid else { return }
            currentStep = .selectSpaces
        } else {
            guard currentStep == .selectSpaces ? isSelectSpacesStepValid : isCreateProfileStepValid else { return }
            dialogAction = .complete(name: inputState.profileName, spaceIDs: selectedSpaces)
        }
    }

    /// Back from the Spaces step, otherwise dismiss.
    func cancelOrBack() {
        if currentStep == .selectSpaces { currentStep = .createProfile } else { dialogAction = .dismiss }
    }

    /// The name box's Return: only a valid name reaches the primary action.
    func submitName() {
        if inputState.isValid { primaryAction() }
    }
}
