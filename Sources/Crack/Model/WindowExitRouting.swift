import Foundation

/// Escape and the Exit command in a browser window, as Arc decides them: what
/// an Escape the page consumed asks for, and what Exit then does to a Peek or
/// to fullscreen. Pure decisions; the window controller carries them out.
enum WindowExitRouting {
    /// How Exit was asked for. Escape says whether a Peek wants a second press.
    enum Via: Equatable {
        case escape(prefersConfirmation: Bool)
        case exit
    }

    /// The page's Escape status when its consumed Escape arrived.
    enum EscapeStatus: Equatable { case possiblyConsumed, unconsumed, consuming }

    /// An Escape the page consumed, after the page's Escape heuristics.
    struct ConsumedEscape: Equatable {
        var status: EscapeStatus
        var isTextFieldActive: Bool
        var isRepeated: Bool
    }

    /// The window's Exit binding. `nil` when the window has none.
    struct ExitBinding: Equatable {
        var isUnset: Bool
        var priority: KeyBindingPriority
    }

    enum EscapeDecision: Equatable {
        case none
        /// The window's current page is loading: stop it instead.
        case stopLoading
        /// Run Exit; first show the "again to exit fullscreen" prompt when asked.
        case exit(via: Via, escapeStatus: EscapeStatus?, showsFullscreenPrompt: Bool)
    }

    /// The prompt's text after the shortcut: "again to exit fullscreen".
    static let fullscreenPromptTitle = "exit fullscreen"

    /// A consumed Escape. A loading page stops first. Otherwise the Exit
    /// binding decides: unset leaves only a Peek to close, and it then wants
    /// a second press; Prefer Websites always wants one; Use Both keeps the
    /// page's own answer and, on a first press while the window is
    /// fullscreen, shows the prompt; Prefer Crack never wants one and drops
    /// the page's status.
    static func escapeKeyPressed(_ escape: ConsumedEscape, currentPageIsLoading: Bool,
                                 binding: ExitBinding?, hasModal: Bool,
                                 fullscreen: WindowFullscreenState?) -> EscapeDecision {
        if currentPageIsLoading { return .stopLoading }
        var prefersConfirmation = escape.status == .consuming || escape.isTextFieldActive
        var status: EscapeStatus? = escape.status
        var prompt = false
        if let binding {
            if binding.isUnset {
                guard hasModal else { return .none }
                prefersConfirmation = true
            } else {
                switch binding.priority {
                case .low:
                    prefersConfirmation = true
                case .promptAfterConsumedByWebView:
                    prompt = !escape.isRepeated && fullscreen?.phase == .expanded
                case .overrideWebView:
                    prefersConfirmation = false
                    status = nil
                }
            }
        }
        return .exit(via: .escape(prefersConfirmation: prefersConfirmation), escapeStatus: status,
                     showsFullscreenPrompt: prompt)
    }

    /// Where the window's Peek stands relative to the content Exit addresses.
    enum Modal: Equatable {
        case none
        /// The Peek is the addressed content.
        case addressed
        /// A Peek is up, but Exit addressed other content.
        case other
    }

    enum ExitResult: Equatable {
        case none
        /// Close the Peek the given way.
        case closeModal(Via)
        /// Leave fullscreen (see `WindowFullscreenMachine.exit`).
        case leaveFullscreen
    }

    /// Exit. A Peek closes first. An Escape that wants a second press, or
    /// whose page may still be consuming Escape, leaves fullscreen alone.
    /// Otherwise a fully fullscreen window leaves fullscreen.
    static func exit(via: Via, escapeStatus: EscapeStatus?, modal: Modal,
                     fullscreen: WindowFullscreenState?) -> ExitResult {
        switch modal {
        case .addressed: return .closeModal(via)
        case .other: return .none
        case .none: break
        }
        if case .escape(let prefersConfirmation) = via {
            if prefersConfirmation || escapeStatus == .possiblyConsumed { return .none }
        }
        return fullscreen?.phase == .expanded ? .leaveFullscreen : .none
    }
}
