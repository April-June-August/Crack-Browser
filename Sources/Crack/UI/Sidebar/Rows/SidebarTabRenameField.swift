import AppKit
import SwiftUI

/// Owns the native field editor while an outline row is attached or replaced.
struct SidebarTabRenameField: NSViewRepresentable {
    let session: SidebarRenameSession
    let color: NSColor
    let isCurrent: () -> Bool
    let onCommit: (String) -> Void
    let onCancel: () -> Void
    var font: NSFont = .systemFont(ofSize: 14)
    var selectionBackground: NSColor?
    var usesTabTitleStyle = false

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(session: session, isCurrent: isCurrent, onCommit: onCommit, onCancel: onCancel)
        coordinator.updateSelectionBackground(selectionBackground)
        return coordinator
    }

    func makeNSView(context: Context) -> SidebarRenameTextField {
        let field = Self.makeField(session: session, color: color, font: font,
                                   clearsBackground: selectionBackground != nil, usesTabTitleStyle: usesTabTitleStyle)
        context.coordinator.attach(field)
        return field
    }

    /// The native field both the SwiftUI wrapper and AppKit cells install.
    static func makeField(session: SidebarRenameSession, color: NSColor, font: NSFont,
                          clearsBackground: Bool, usesTabTitleStyle: Bool) -> SidebarRenameTextField {
        let field = SidebarRenameTextField(frame: .zero)
        field.stringValue = session.draft
        if usesTabTitleStyle {
            field.placeholderString = session.initialTitle
            field.masksScrolledTitle = true
            field.wantsLayer = true
        }
        field.font = font
        field.textColor = color
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.isBezeled = false
        if clearsBackground { field.backgroundColor = .clear }
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityIdentifier("sidebarRenameTextField-\(session.itemID.uuidString)")
        return field
    }

    func updateNSView(_ field: SidebarRenameTextField, context: Context) {
        Self.update(field, coordinator: context.coordinator, color: color, isCurrent: isCurrent,
                    onCommit: onCommit, onCancel: onCancel, selectionBackground: selectionBackground)
    }

    static func update(_ field: SidebarRenameTextField, coordinator: Coordinator, color: NSColor,
                       isCurrent: @escaping () -> Bool, onCommit: @escaping (String) -> Void,
                       onCancel: @escaping () -> Void, selectionBackground: NSColor?) {
        coordinator.isCurrent = isCurrent
        coordinator.onCommit = onCommit
        coordinator.onCancel = onCancel
        coordinator.updateSelectionBackground(selectionBackground)
        if field.textColor != color {
            field.textColor = color
            field.currentEditor()?.textColor = color
        }
        // Do not copy page/model titles into the native editor, including
        // marked text. The session's initial seed is applied only at creation.
        coordinator.scheduleFocus()
    }

    static func dismantleNSView(_ field: SidebarRenameTextField, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        private struct EditorAppearance {
            let selectionAttributes: [NSAttributedString.Key: Any]
            let drawsBackground: Bool
            let backgroundColor: NSColor
            let writingToolsBehavior: Int?
        }

        let session: SidebarRenameSession
        var isCurrent: () -> Bool
        var onCommit: (String) -> Void
        var onCancel: () -> Void
        private weak var field: SidebarRenameTextField?
        private var active = true
        private var focusPending = false
        private var focusedThisField = false
        private var keyObserver: NSObjectProtocol?
        private var selectionObserver: NSObjectProtocol?
        private weak var attachedWindow: NSWindow?
        private var selectionBackground: NSColor?
        private weak var styledEditor: NSTextView?
        private var originalEditorAppearance: EditorAppearance?

        init(session: SidebarRenameSession, isCurrent: @escaping () -> Bool,
             onCommit: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
            self.session = session; self.isCurrent = isCurrent
            self.onCommit = onCommit; self.onCancel = onCancel
        }

        func attach(_ field: SidebarRenameTextField) {
            self.field = field
            field.delegate = self
            field.attachmentChanged = { [weak self] in self?.attachmentChanged() }
            field.layoutReady = { [weak self] in self?.scheduleFocus() }
            attachmentChanged()
        }

        private func attachmentChanged() {
            if attachedWindow !== field?.window {
                restoreEditorAppearance()
                attachedWindow = field?.window
                focusedThisField = false
                if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
                selectionObserver = nil
            }
            if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
            keyObserver = nil
            if let window = field?.window {
                keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
                    object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.scheduleFocus() }
                    }
            }
            scheduleFocus()
        }

        func scheduleFocus() {
            guard active, session.isActive, isCurrent(), !focusedThisField, !focusPending,
                  let field, let window = field.window, !field.isLeavingWindow else { return }
            focusPending = true
            // Run after the native click/outline attachment transaction, not
            // after an arbitrary timer. Revalidate the exact field and window.
            DispatchQueue.main.async { [weak self, weak field, weak window] in
                guard let self else { return }
                self.focusPending = false
                guard self.active, self.session.isActive, self.isCurrent(),
                      let field, self.field === field else { return }
                guard let window, field.window === window else {
                    self.scheduleFocus()
                    return
                }
                guard !field.isLeavingWindow, !field.isHiddenOrHasHiddenAncestor,
                      window.isKeyWindow, window.isVisible, window.attachedSheet == nil,
                      window.makeFirstResponder(field),
                      let editor = field.currentEditor() as? NSTextView,
                      window.firstResponder === editor else { return }
                self.focusedThisField = true
                self.applyEditorAppearance(to: editor)
                // The initial selection comes from AppKit. Only restore an
                // explicit selection when the same edit reattaches.
                if self.session.hasAcquiredFocus, let selection = self.session.selection {
                    let length = (self.session.draft as NSString).length
                    let location = min(selection.location, length)
                    editor.setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
                }
                self.session.acquiredFocus(selection: editor.selectedRange())
                self.selectionObserver = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification,
                    object: editor, queue: .main) { [weak self, weak editor] _ in
                        MainActor.assumeIsolated {
                            guard let self, let editor, self.active, self.session.isActive,
                                  self.isCurrent(), self.field?.currentEditor() === editor else { return }
                            self.session.update(text: editor.string, selection: editor.selectedRange())
                        }
                    }
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard active, session.isActive, isCurrent(), let field else { return }
            let editor = field.currentEditor() as? NSTextView
            session.update(text: editor?.string ?? field.stringValue, selection: editor?.selectedRange())
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            restoreEditorAppearance()
            guard active, session.isActive, isCurrent(), let field else { return }
            let editor = field.currentEditor() as? NSTextView
            session.update(text: editor?.string ?? field.stringValue, selection: editor?.selectedRange())
            let attachment = field.attachmentGeneration
            // AppKit can end field editing before viewWillMove announces an
            // outline-host detachment. Resolve that transaction first; an
            // actual focus loss commits, while detached/replaced hosts do not.
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, let field, self.field === field,
                      self.active, self.session.isActive, self.isCurrent(),
                      !field.isLeavingWindow, field.window != nil,
                      field.attachmentGeneration == attachment,
                      field.currentEditor() == nil else { return }
                self.commit()
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                guard active, session.isActive, isCurrent() else { return true }
                _ = session.finish()
                onCancel()
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if textView.hasMarkedText() { return false }
                commit()
                return true
            }
            return false
        }

        private func commit() {
            guard active, session.isActive, isCurrent(), let field else { return }
            let editor = field.currentEditor() as? NSTextView
            session.update(text: editor?.string ?? field.stringValue, selection: editor?.selectedRange())
            guard let text = session.finish() else { return }
            onCommit(text)
        }

        func updateSelectionBackground(_ color: NSColor?) {
            guard selectionBackground != color else { return }
            selectionBackground = color
            if let editor = field?.currentEditor() as? NSTextView { applyEditorAppearance(to: editor) }
        }

        private func applyEditorAppearance(to editor: NSTextView) {
            guard let selectionBackground else { return restoreEditorAppearance() }
            if styledEditor !== editor {
                restoreEditorAppearance()
                styledEditor = editor
                let writingToolsBehavior: Int?
                if #available(macOS 15.0, *), field?.masksScrolledTitle == true {
                    writingToolsBehavior = editor.writingToolsBehavior.rawValue
                    editor.writingToolsBehavior = .none
                } else {
                    writingToolsBehavior = nil
                }
                originalEditorAppearance = EditorAppearance(selectionAttributes: editor.selectedTextAttributes,
                    drawsBackground: editor.drawsBackground, backgroundColor: editor.backgroundColor,
                    writingToolsBehavior: writingToolsBehavior)
            }
            // The field editor can paint independently of the NSTextField.
            editor.backgroundColor = .clear
            editor.drawsBackground = false
            var attributes = field?.masksScrolledTitle == true ? [:] : editor.selectedTextAttributes
            attributes[.backgroundColor] = selectionBackground
            editor.selectedTextAttributes = attributes
        }

        private func restoreEditorAppearance() {
            if let editor = styledEditor, let appearance = originalEditorAppearance {
                editor.selectedTextAttributes = appearance.selectionAttributes
                editor.backgroundColor = appearance.backgroundColor
                if #available(macOS 15.0, *), let raw = appearance.writingToolsBehavior,
                   let behavior = NSWritingToolsBehavior(rawValue: raw) {
                    editor.writingToolsBehavior = behavior
                }
                editor.drawsBackground = appearance.drawsBackground
            }
            styledEditor = nil
            originalEditorAppearance = nil
        }

        func detach() {
            active = false
            restoreEditorAppearance()
            if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
            if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
            keyObserver = nil; selectionObserver = nil
            field?.attachmentChanged = nil
            field?.layoutReady = nil
            field?.delegate = nil
            field = nil
        }
    }
}

final class SidebarRenameTextField: NSTextField {
    var attachmentChanged: (() -> Void)?
    var layoutReady: (() -> Void)?
    private(set) var isLeavingWindow = false
    private(set) var attachmentGeneration: UInt64 = 0
    var masksScrolledTitle = false
    private lazy var scrolledTitleMask: CAGradientLayer = {
        let mask = CAGradientLayer()
        mask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        return mask
    }()

    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        guard masksScrolledTitle else { return }
        if isEditable, let editor = currentEditor(), !editor.string.isEmpty, editor.visibleRect.minX > 0 {
            updateScrolledTitleMaskGeometry()
            layer?.mask = scrolledTitleMask
        } else {
            layer?.mask = nil
        }
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        if masksScrolledTitle { layer?.mask = nil }
    }

    private func updateScrolledTitleMaskGeometry() {
        guard bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scrolledTitleMask.frame = bounds
        scrolledTitleMask.locations = [0, NSNumber(value: min(1, 16 / bounds.width))]
        CATransaction.commit()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        attachmentGeneration &+= 1
        isLeavingWindow = newWindow == nil
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachmentGeneration &+= 1
        isLeavingWindow = window == nil
        attachmentChanged?()
    }

    override func layout() {
        super.layout()
        if masksScrolledTitle, layer?.mask != nil { updateScrolledTitleMaskGeometry() }
        layoutReady?()
    }
    override func viewDidUnhide() { super.viewDidUnhide(); layoutReady?() }
}
