import Foundation
import Observation

/// A sidebar creation page is ephemeral until Arc's creation animation has
/// completed. Keeping it separate from Space prevents a cancelled draft from
/// acquiring containers, a profile directory, or a persistent sidebar entry.
@MainActor @Observable
final class SpaceCreationSession: Identifiable {
    enum Phase: Equatable { case editing, animating, complete }

    let id: UUID
    let previousSpaceID: UUID
    let previousSelectedItemID: UUID?
    let insertionIndex: Int
    var title: String?
    var icon: SidebarCustomIcon?
    var theme: SpaceTheme
    var profileID: UUID?
    private(set) var phase: Phase = .editing
    private(set) var isCancelled = false
    private var deliveredCreation = false

    var canSubmit: Bool {
        !isCancelled && phase == .editing && SpaceCreationKeyRouting.canSubmit(title)
    }

    init(id: UUID = UUID(), theme: SpaceTheme, profileID: UUID?,
         previousSpaceID: UUID, previousSelectedItemID: UUID?,
         insertionIndex: Int = .max, title: String? = nil, icon: SidebarCustomIcon? = nil) {
        self.id = id
        self.theme = theme
        self.profileID = profileID
        self.previousSpaceID = previousSpaceID
        self.previousSelectedItemID = previousSelectedItemID
        self.insertionIndex = insertionIndex
        self.title = title
        self.icon = icon
    }

    /// The view's nonempty-name gate is independently observed in Arc. The
    /// reducer's lack of an additional check does not remove that input gate.
    @discardableResult
    func beginCreation(reduceMotion: Bool) -> Bool {
        guard canSubmit else { return false }
        phase = reduceMotion ? .complete : .animating
        return true
    }

    /// Returns true exactly once, when the parent may commit the new Space.
    @discardableResult
    func completeCreation() -> Bool {
        guard !isCancelled, !deliveredCreation, phase != .editing else { return false }
        phase = .complete
        deliveredCreation = true
        return true
    }

    func cancel() { isCancelled = true }
}

/// The Space creation submit button stays anchored while either position is
/// unknown or the inline buttons end above `anchoredMinY + 36 + 20 + 26`;
/// otherwise the inline copy scrolls with content.
enum SpaceCreationSubmitPlacement: Equatable {
    case inlineWithScrollView
    case anchoredToBottom

    static func resolve(inlineMaxY: CGFloat?, anchoredMinY: CGFloat?) -> SpaceCreationSubmitPlacement {
        guard let inlineMaxY, let anchoredMinY else { return .anchoredToBottom }
        return inlineMaxY < anchoredMinY + 36 + 20 + 26 ? .anchoredToBottom : .inlineWithScrollView
    }
}

/// Key routing of Arc's Space creation view. Only Return (36) and Escape (53)
/// are inspected, with no modifier test, while the hosting window has no
/// attached sheet and a first responder:
/// - the first responder is the browser window itself, or a non-text view in a
///   browser window: Return creates the Space when the trimmed title is
///   nonempty, Escape cancels; both are consumed.
/// - otherwise a text-view first responder is resigned
///   (`window.makeFirstResponder(nil)`) and Escape with a non-nil title whose
///   trimmed value is empty cancels; the event is consumed only when the first
///   responder was a text view.
enum SpaceCreationKeyRouting {
    enum Action: Equatable { case create, cancel }
    enum Outcome: Equatable { case passThrough, consumed }

    static let returnKeyCode: UInt16 = 36
    static let escapeKeyCode: UInt16 = 53

    /// `responderWindowIsBrowserWindow` is nil when the first responder is not
    /// a view or has no window.
    static func route(keyCode: UInt16, responderIsTextView: Bool, responderIsBrowserWindow: Bool,
                      responderWindowIsBrowserWindow: Bool?, title: String?,
                      resign: () -> Void, send: (Action) -> Void) -> Outcome {
        guard keyCode == returnKeyCode || keyCode == escapeKeyCode else { return .passThrough }
        let browserContext: Bool
        if let responderWindowIsBrowserWindow {
            browserContext = responderIsBrowserWindow || (responderWindowIsBrowserWindow && !responderIsTextView)
        } else {
            browserContext = responderIsBrowserWindow
        }
        if browserContext {
            if keyCode == returnKeyCode {
                if canSubmit(title) { send(.create) }
            } else {
                send(.cancel)
            }
            return .consumed
        }
        if responderIsTextView { resign() }
        if keyCode == escapeKeyCode, let title, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            send(.cancel)
        }
        return responderIsTextView ? .consumed : .passThrough
    }

    /// A non-nil title that is nonempty after trimming whitespace and newlines.
    static func canSubmit(_ title: String?) -> Bool {
        guard let title else { return false }
        return !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
