import AppKit
import SwiftUI

/// Crack transport of Arc's Space creation text field.
///
/// - makeNSView: a plain `NSTextField()` with `drawsBackground = false`,
///   `focusRingType = .none`, `isBordered`, `isBezeled` and `bezelStyle` from
///   `isRounded` (false here), `textColor` (nil here), `lineBreakMode`
///   (.byTruncatingTail), the placeholder, font and `maximumNumberOfLines` (1);
///   the coordinator keeps the field weakly and observes its `window`.
/// - updateNSView: writes the bound text only when it differs and the field is
///   not composing marked text while first responder, then refreshes
///   placeholder, line count and font, then hands the focus token to the
///   coordinator.
/// - Coordinator focus token: a new non-nil token that differs from the
///   previous one calls `becomeFirstResponder()` on the field unless it is
///   already first responder.
/// - Window observation: once the field has a window and a token is set,
///   `window.makeFirstResponder(field)` unless already first responder.
/// - `control(_:textView:doCommandBy:)` maps editing commands to `Command` and
///   reports them handled; Return/Enter variants are classified from
///   `NSApp.currentEvent` (key codes 36/76).
struct SpaceCreationTextField: NSViewRepresentable {
    /// Editing commands, in Arc's order.
    enum Command: Equatable {
        case down, up, `return`, escape, tab, backTab, optionReturn, commandReturn, shiftReturn, commandShiftReturn
    }

    /// Bound to `title ?? ""`; every edit is sent as a title change.
    @Binding var text: String?
    let placeholder: String?
    let font: NSFont
    let focusToken: String?
    var lineBreakMode: NSLineBreakMode = .byTruncatingTail
    var isRounded = false
    var maximumNumberOfLines = 1
    var textColor: NSColor?
    /// The command handler is empty for the Space name field.
    var onCommand: (Command) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(onTextChange: { text = $0 }, onCommand: onCommand)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.drawsBackground = false
        field.focusRingType = .none
        field.isBordered = isRounded
        field.textColor = textColor
        field.isBezeled = isRounded
        field.lineBreakMode = lineBreakMode
        field.bezelStyle = isRounded ? .roundedBezel : .squareBezel
        field.placeholderString = placeholder
        field.font = font
        field.maximumNumberOfLines = maximumNumberOfLines
        field.delegate = context.coordinator
        context.coordinator.attach(field)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let value = text ?? ""
        if field.stringValue != value {
            let composing = Self.isFirstResponder(field)
                && (NSTextInputContext.current?.client.hasMarkedText() ?? false)
            if !composing { field.stringValue = value }
        }
        field.placeholderString = placeholder
        field.maximumNumberOfLines = maximumNumberOfLines
        field.font = font
        context.coordinator.onTextChange = { text = $0 }
        context.coordinator.onCommand = onCommand
        context.coordinator.focusToken = focusToken
    }

    /// The window's first responder is a view that is the field itself or a
    /// descendant of it (the active field editor).
    static func isFirstResponder(_ view: NSView) -> Bool {
        guard let responder = view.window?.firstResponder as? NSView else { return false }
        return responder == view || responder.isDescendant(of: view)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var onTextChange: (String) -> Void
        var onCommand: (Command) -> Void
        private weak var textField: NSTextField?
        private var windowObservation: NSKeyValueObservation?

        var focusToken: String? {
            didSet {
                guard let focusToken, focusToken != oldValue, let field = textField else { return }
                if !SpaceCreationTextField.isFirstResponder(field) { field.becomeFirstResponder() }
            }
        }

        init(onTextChange: @escaping (String) -> Void, onCommand: @escaping (Command) -> Void) {
            self.onTextChange = onTextChange
            self.onCommand = onCommand
        }

        /// Keep the field weakly, become its delegate and observe its window.
        func attach(_ field: NSTextField) {
            textField = field
            field.delegate = self
            windowObservation = field.observe(\.window, options: [.initial, .new]) { [weak self] field, _ in
                MainActor.assumeIsolated { self?.windowDidChange(for: field) }
            }
        }

        private func windowDidChange(for field: NSTextField) {
            guard let window = field.window, !SpaceCreationTextField.isFirstResponder(field),
                  focusToken != nil else { return }
            window.makeFirstResponder(field)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            onTextChange(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): onCommand(.up)
            case #selector(NSResponder.moveDown(_:)): onCommand(.down)
            case #selector(NSResponder.insertTab(_:)): onCommand(.tab)
            case #selector(NSResponder.insertBacktab(_:)): onCommand(.backTab)
            case #selector(NSResponder.insertNewline(_:)):
                let event = NSApp.currentEvent
                if let event, Self.isReturnKey(event), Self.modifiers(event) == .shift {
                    onCommand(.shiftReturn)
                } else {
                    onCommand(.return)
                }
            case #selector(NSResponder.cancelOperation(_:)): onCommand(.escape)
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): onCommand(.optionReturn)
            default:
                guard let event = NSApp.currentEvent, Self.isReturnKey(event) else { return false }
                switch Self.modifiers(event) {
                case .command: onCommand(.commandReturn)
                case [.command, .shift]: onCommand(.commandShiftReturn)
                default: return false
                }
            }
            return true
        }

        private static func isReturnKey(_ event: NSEvent) -> Bool { event.keyCode == 36 || event.keyCode == 76 }
        private static func modifiers(_ event: NSEvent) -> NSEvent.ModifierFlags {
            event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        }
    }
}

/// Arc's Space creation key monitor. Crack ties its lifetime to the creation
/// page's AppKit anchor view; the routing table is `SpaceCreationKeyRouting`.
/// Arc's browser window corresponds to `CrackWindow`.
@MainActor
final class SpaceCreationKeyMonitor {
    typealias Action = SpaceCreationKeyRouting.Action

    private weak var view: NSView?
    private var monitor: Any?
    var title: () -> String? = { nil }
    var send: (Action) -> Void = { _ in }

    init(view: NSView) {
        self.view = view
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) ?? event
        }
    }

    func invalidate() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard event.type == .keyDown, let window = view?.window, window.attachedSheet == nil,
              let responder = window.firstResponder else { return event }
        let responderWindowIsBrowserWindow: Bool? = (responder as? NSView)?.window.map { $0 is CrackWindow }
        let outcome = SpaceCreationKeyRouting.route(
            keyCode: event.keyCode, responderIsTextView: responder is NSTextView,
            responderIsBrowserWindow: responder is CrackWindow,
            responderWindowIsBrowserWindow: responderWindowIsBrowserWindow, title: title(),
            resign: { [weak self] in _ = self?.view?.window?.makeFirstResponder(nil) }, send: send)
        return outcome == .consumed ? nil : event
    }
}

/// Owns a `SpaceCreationKeyMonitor` for as long as the creation page's view is
/// in the hierarchy (Arc: the hosting controller's lifetime).
struct SpaceCreationKeyMonitorAnchor: NSViewRepresentable {
    let title: () -> String?
    let send: (SpaceCreationKeyMonitor.Action) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let monitor = SpaceCreationKeyMonitor(view: view)
        monitor.title = title
        monitor.send = send
        context.coordinator.monitor = monitor
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.monitor?.title = title
        context.coordinator.monitor?.send = send
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.monitor?.invalidate()
        coordinator.monitor = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator { var monitor: SpaceCreationKeyMonitor? }
}
