import AppKit
import SwiftUI

/// NSTextField wrapper with Chrome/Arc-style inline completion: the
/// completed suffix is inserted selected, so typing replaces it and
/// Backspace removes it without re-completing.
struct CommandTextField: NSViewRepresentable {
    let controller: CommandBarController

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: controller.fieldText)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        applyStyle(to: field)
        field.setAccessibilityIdentifier("commandBarTextField")
        field.delegate = context.coordinator
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        context.coordinator.field = field
        controller.nativeTextInput = context.coordinator
        CommandInputTrace.record("field.make", field: field, controller: controller)
        context.coordinator.synchronizeFromController(focus: false)
        context.coordinator.scheduleFocus(version: controller.fieldTextVersion,
                                          text: controller.fieldText, selection: controller.fieldTextSelection)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        CommandInputTrace.record("field.update.begin", field: field, controller: controller,
                                 values: ["appliedVersion": context.coordinator.appliedVersion,
                                          "inputRevision": context.coordinator.inputRevision])
        applyStyle(to: field)
        let coord = context.coordinator
        field.delegate = coord
        controller.nativeTextInput = coord
        if coord.appliedVersion != controller.fieldTextVersion {
            coord.synchronizeFromController(focus: false)
            coord.scheduleFocus(version: controller.fieldTextVersion,
                                text: controller.fieldText, selection: controller.fieldTextSelection)
        }
        if coord.appliedPreview != controller.previewVersion, coord.showPreview(controller.previewText) {
            coord.appliedPreview = controller.previewVersion
        }
        if controller.previewText != nil {
            // Arrowed onto a row; the field shows that row, not a completion.
        } else if let c = controller.result.inlineCompletion, controller.allowCompletion, coord.pendingCompletion != c {
            coord.applyCompletion(c)
        } else if controller.result.inlineCompletion == nil {
            coord.pendingCompletion = nil
        }
        CommandInputTrace.record("field.update.end", field: field, controller: controller,
                                 values: ["appliedVersion": coord.appliedVersion,
                                          "inputRevision": coord.inputRevision])
    }

    private func applyStyle(to field: NSTextField) {
        field.font = NSFont.systemFont(ofSize: 18, weight: .medium)
        // The field inherits the panel's resolved appearance; Arc's
        // PopoverInputText asset (Display P3) follows it dynamically.
        field.appearance = nil
        field.textColor = CommandBarStyle.inputText
        field.placeholderString = controller.placeholder
        field.currentEditor()?.textColor = field.textColor
    }

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
        CommandInputTrace.record("field.dismantle", field: field, controller: coordinator.controller)
        if coordinator.controller.nativeTextInput === coordinator {
            coordinator.controller.nativeTextInput = nil
        }
        coordinator.field = nil
        field.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate, CommandBarTextInput {
        let controller: CommandBarController
        weak var field: NSTextField?
        var appliedVersion = 0
        var appliedPreview = 0
        var lastTyped = ""
        var suppressChange = false
        var pendingCompletion: String?
        var inputRevision = 0

        init(controller: CommandBarController) { self.controller = controller }

        @discardableResult
        func synchronizeFromController(focus: Bool) -> Bool {
            CommandInputTrace.record("field.sync.begin", field: field, controller: controller,
                                     values: ["focus": focus ? 1 : 0, "appliedVersion": appliedVersion,
                                              "inputRevision": inputRevision])
            guard let field else {
                CommandInputTrace.record("field.sync.noField", controller: controller)
                return false
            }
            if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() {
                CommandInputTrace.record("field.sync.markedSkip", field: field, controller: controller)
                return false
            }
            let text = controller.fieldText
            suppressChange = true
            defer { suppressChange = false }
            appliedVersion = controller.fieldTextVersion
            lastTyped = text
            pendingCompletion = nil
            field.stringValue = text
            if focus {
                guard controller.isOpen, let window = field.window, window.isKeyWindow else {
                    CommandInputTrace.record("field.sync.notKeyOrClosed", field: field, controller: controller)
                    return false
                }
                let accepted = window.makeFirstResponder(field)
                CommandInputTrace.record("field.sync.makeFirstResponder", window: window, field: field,
                                         controller: controller, values: ["accepted": accepted ? 1 : 0])
                guard accepted else { return false }
            }
            if let editor = field.currentEditor() as? NSTextView {
                // stringValue and the active Cocoa field editor can diverge
                // during a cross-window toolbar transfer. Update both in one event turn.
                editor.string = text
                let count = (text as NSString).length
                if let selection = controller.fieldTextSelection {
                    let start = min(max(0, selection.location), count)
                    editor.setSelectedRange(NSRange(location: start, length: min(selection.length, count - start)))
                } else {
                    editor.setSelectedRange(NSRange(location: 0, length: count))
                }
            }
            let ready = !focus || field.currentEditor() != nil
            CommandInputTrace.record("field.sync.end", field: field, controller: controller,
                                     values: ["ready": ready ? 1 : 0])
            return ready
        }

        func scheduleFocus(version: Int, text: String, selection: NSRange?) {
            let revision = inputRevision
            CommandInputTrace.record("field.schedule.queued", field: field, controller: controller,
                                     values: ["scheduledVersion": version, "scheduledRevision": revision])
            DispatchQueue.main.async { [weak self] in
                if let self {
                    CommandInputTrace.record("field.schedule.running", field: self.field, controller: self.controller,
                                             values: ["scheduledVersion": version, "scheduledRevision": revision,
                                                      "inputRevision": self.inputRevision])
                }
                guard let self, self.controller.isOpen, self.controller.fieldTextVersion == version,
                      self.inputRevision == revision,
                      self.controller.query == text, self.controller.previewText == nil,
                      let field = self.field, field.window?.isKeyWindow == true else { return }
                self.synchronizeFromController(focus: true)
            }
        }

        func applyCompletion(_ completion: String) {
            CommandInputTrace.record("field.completion", field: field, controller: controller,
                                     values: ["completionUTF16": (completion as NSString).length])
            guard let field, let editor = field.currentEditor() else { return }
            if let textView = editor as? NSTextView, textView.hasMarkedText() { return }
            let typed = lastTyped
            guard completion.lowercased().hasPrefix(typed.lowercased()), completion.count > typed.count else { return }
            let remainder = String(completion.dropFirst(typed.count))
            pendingCompletion = completion
            suppressChange = true
            field.stringValue = typed + remainder
            editor.string = typed + remainder
            editor.selectedRange = NSRange(location: (typed as NSString).length, length: (remainder as NSString).length)
            suppressChange = false
        }

        /// Show the arrowed-to row's text, or restore what was typed.
        @discardableResult
        func showPreview(_ text: String?) -> Bool {
            CommandInputTrace.record("field.preview", field: field, controller: controller,
                                     values: ["incomingUTF16": (text as NSString?)?.length ?? 0])
            guard let field else { return false }
            if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return false }
            let shown = text ?? controller.query
            suppressChange = true
            field.stringValue = shown
            field.currentEditor()?.string = shown
            lastTyped = shown
            pendingCompletion = nil
            field.currentEditor()?.selectedRange = NSRange(location: (shown as NSString).length, length: 0)
            suppressChange = false
            return true
        }

        func controlTextDidChange(_ obj: Notification) {
            CommandInputTrace.record("field.didChange", field: field, controller: controller,
                                     values: ["suppressed": suppressChange ? 1 : 0,
                                              "inputRevision": inputRevision])
            guard !suppressChange, let field else { return }
            inputRevision += 1
            if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
            let text = field.currentEditor()?.string ?? field.stringValue
            let deleting = text.count < lastTyped.count || (pendingCompletion != nil && text == lastTyped)
            lastTyped = text
            pendingCompletion = nil
            let selection = field.currentEditor()?.selectedRange ?? NSRange(location: (text as NSString).length, length: 0)
            controller.updateFromEditor(text, selection: selection, allowCompletion: !deleting)
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            CommandInputTrace.record("field.didBeginEditing", field: field, controller: controller)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            CommandInputTrace.record("field.didEndEditing", field: field, controller: controller)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            CommandInputTrace.record("field.command." + NSStringFromSelector(selector), field: field,
                                     controller: controller, values: ["inputRevision": inputRevision])
            inputRevision += 1
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)):
                controller.moveSelection(by: 1); return true
            case #selector(NSResponder.moveUp(_:)):
                controller.moveSelection(by: -1); return true
            case #selector(NSResponder.insertNewline(_:)):
                let cmd = NSApp.currentEvent?.modifierFlags.contains(.command) ?? false
                // If a completion suffix is selected, Enter means "go there".
                if pendingCompletion != nil, textView.selectedRange.length > 0 {
                    lastTyped = textView.string
                    controller.updateFromEditor(textView.string, selection: textView.selectedRange, allowCompletion: false)
                }
                controller.commit(forceNewTab: cmd)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                controller.close(); return true
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.moveRight(_:)), #selector(NSResponder.moveToEndOfLine(_:)):
                if pendingCompletion != nil, textView.selectedRange.length > 0 {
                    let text = textView.string
                    textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
                    lastTyped = text
                    pendingCompletion = nil
                    controller.updateFromEditor(text, selection: textView.selectedRange, allowCompletion: false)
                    return true
                }
                return selector == #selector(NSResponder.insertTab(_:))
            case #selector(NSResponder.deleteBackward(_:)):
                if pendingCompletion != nil, textView.selectedRange.length > 0 {
                    // Remove the suggestion, keep what was typed.
                    let typed = lastTyped
                    pendingCompletion = nil
                    suppressChange = true
                    field?.stringValue = typed
                    textView.string = typed
                    textView.setSelectedRange(NSRange(location: (typed as NSString).length, length: 0))
                    suppressChange = false
                    controller.updateFromEditor(typed, selection: textView.selectedRange, allowCompletion: false)
                    return true
                }
                return false
            default:
                return false
            }
        }
    }
}
