import AppKit

/// The keyboard side of Reveal Current Tab while the toolbar is hidden. The
/// sidebar takes the browser window's keyboard focus without a text field:
/// this view is the window's first responder while the navigation lasts and
/// turns keys into navigation commands. Up and Down move the highlighted row,
/// Return opens it and Escape ends the navigation; other keys do nothing.
/// This is Crack's own behavior. Arc attaches an empty command bar to the
/// sidebar's URL field instead and passes the same keys on from it, so typing
/// there starts a search.
@MainActor
final class SidebarKeyboardNavigationView: NSView {
    enum Command: Equatable {
        case move(Int)
        case open
        case end
    }

    /// Keys are read through AppKit's key bindings, as a text field reads
    /// them, so Control-P and Control-N move as well.
    var onCommand: (Command) -> Void = { _ in }
    /// Another responder took the keyboard.
    var onResignFocus: () -> Void = {}

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onResignFocus()
        return true
    }

    override func keyDown(with event: NSEvent) {
        interpretKeyEvents([event])
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): onCommand(.move(-1))
        case #selector(NSResponder.moveDown(_:)): onCommand(.move(1))
        case #selector(NSResponder.insertNewline(_:)): onCommand(.open)
        case #selector(NSResponder.cancelOperation(_:)): onCommand(.end)
        default: break
        }
    }

    /// Typed text has nowhere to go.
    override func insertText(_ insertString: Any) {}

    /// Escape ends the navigation before the window's Exit key equivalent,
    /// which would leave fullscreen, can take it.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.type == .keyDown, event.keyCode == 53,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        onCommand(.end)
        return true
    }
}
