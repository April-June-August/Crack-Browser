import Foundation

/// Window-local edit state, separate from the retained and live page titles.
/// It survives row-host updates without reseeding an in-progress editor.
@MainActor final class SidebarRenameSession {
    let id = UUID()
    let itemID: UUID
    let initialTitle: String
    private(set) var draft: String
    private(set) var isActive = true
    private(set) var hasAcquiredFocus = false
    private(set) var selection: NSRange?

    init(itemID: UUID, title: String) {
        self.itemID = itemID
        initialTitle = title
        draft = title
    }

    func update(text: String, selection: NSRange? = nil) {
        guard isActive else { return }
        draft = text
        if let selection { self.selection = selection }
    }

    func acquiredFocus(selection: NSRange) {
        hasAcquiredFocus = true
        self.selection = selection
    }

    func finish() -> String? {
        guard isActive else { return nil }
        isActive = false
        return draft
    }

    func invalidate() { isActive = false }
}

/// The first physical click may create a WebContent before the second click.
/// Double-click editing starts from the label the user originally pressed.
struct SidebarRenameMouseDownSeed {
    let itemID: UUID
    let title: String

    func title(for id: UUID) -> String? { itemID == id ? title : nil }
}
