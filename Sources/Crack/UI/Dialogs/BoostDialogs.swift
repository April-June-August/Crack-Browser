import AppKit

/// Arc's two Boost sheets. Both act on the shared store: every window lists
/// the same Boosts.
@MainActor
enum BoostDialogs {
    /// "Delete this Boost?" with the main bundle's "BoostIcon" at the dialog's 62 pt picture size.
    static var deleteConfiguration: BrowserDialogConfiguration {
        // A one-colour outline: drawn as a template in the title colour.
        let icon = CrackIconResources.asset("BoostIcon", bundle: "Boosts")?.copy() as? NSImage
        icon?.isTemplate = true
        return BrowserDialogConfiguration(title: "Delete this Boost?", message: "This can’t be undone.", icon: icon,
                                          symbolName: "paintbrush", symbolStyle: .graphic,
                                          primaryTitle: "Delete", isDestructive: true)
    }

    /// "Rename Boost?". The symbol is matched to a capture of Arc's dialog.
    static func renameConfiguration(title: String) -> BrowserDialogConfiguration {
        BrowserDialogConfiguration(title: "Rename Boost?", symbolName: "text.bubble.fill",
                                   content: .textInput(initial: title, isValidWhenEmpty: true), primaryTitle: "Done")
    }

    static func confirmDelete(_ id: UUID, in window: NSWindow?, store: BoostStore = .shared) {
        guard store.library.boost(id) != nil else { return }
        BrowserDialogPresenter.shared.present(deleteConfiguration, for: window) { response in
            if response == .primary { store.remove(id) }
        }
    }

    static func rename(_ id: UUID, in window: NSWindow?, store: BoostStore = .shared) {
        guard let boost = store.library.boost(id) else { return }
        var token: BrowserDialogToken?
        token = BrowserDialogPresenter.shared.present(renameConfiguration(title: boost.title), for: window) { response in
            defer { token = nil }
            // An empty name is not a name; Arc's handling of one is not established.
            guard response == .primary, let title = token?.text.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { return }
            store.rename(id, to: title)
        }
    }
}
