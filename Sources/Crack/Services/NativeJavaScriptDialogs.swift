import AppKit
import CrackCEF

@MainActor
protocol JavaScriptDialogPresentation {
    func beginSheet(_ alert: NSAlert, for parent: NSWindow,
                    completion: @escaping (NSApplication.ModalResponse) -> Void)
    func cancel(_ alert: NSAlert)
}

@MainActor
struct AppKitJavaScriptDialogPresentation: JavaScriptDialogPresentation {
    func beginSheet(_ alert: NSAlert, for parent: NSWindow,
                    completion: @escaping (NSApplication.ModalResponse) -> Void) {
        alert.beginSheetModal(for: parent, completionHandler: completion)
    }
    func cancel(_ alert: NSAlert) {
        alert.window.sheetParent?.endSheet(alert.window, returnCode: NSApplication.ModalResponse(rawValue: 0))
        alert.window.orderOut(nil)
    }
}

/// Arc's JavaScript path uses NSAlert, separately from its sheet dialogs.
/// Arc's engine supplies a finished title. Public CEF supplies only
/// originURL, so the callers pass that string unchanged as a transport
/// adaptation until the engine can provide the original title.
@MainActor
final class NativeJavaScriptDialogs {
    static let shared = NativeJavaScriptDialogs()

    /// Arc's normal beforeunload branch uses the same NSAlert helper as JS
    /// confirm. Title/body remain caller-supplied; close-state policy belongs to
    /// the existing transport.
    static func confirmationAlert(title: String, message: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: NSLocalizedString("OK", comment: "Confirm button")).tag = 1
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Cancel button")).tag = 0
        return alert
    }

    @MainActor private final class Entry {
        let identity: ObjectIdentifier
        weak var browser: CrackBrowser?
        let kind: CrackJavaScriptDialogKind
        let title: String
        let message: String
        let defaultText: String
        let showsBlockingCheckbox: Bool
        var completion: ((Bool, String?) -> Void)?
        var alert: NSAlert?
        var input: NSTextField?
        var blockingCheckbox: NSButton?

        init(browser: CrackBrowser, kind: CrackJavaScriptDialogKind, title: String,
             message: String, defaultText: String, completion: @escaping (Bool, String?) -> Void) {
            identity = ObjectIdentifier(browser)
            self.browser = browser
            self.kind = kind
            self.title = title
            self.message = message
            self.defaultText = defaultText
            // Arc samples this after the engine increments, at delegate
            // delivery rather than when a shared parent queue later advances.
            showsBlockingCheckbox = browser.javascriptPopupsDisplayedCount > 5
            self.completion = completion
        }
    }

    @MainActor private final class WindowQueue {
        let identity: ObjectIdentifier
        weak var window: NSWindow?
        var entries: [Entry] = []
        var active: Entry?
        var closing = false
        var closeObserver: NSObjectProtocol?
        var sheetObserver: NSObjectProtocol?
        init(window: NSWindow) { identity = ObjectIdentifier(window); self.window = window }
    }

    private let presentation: JavaScriptDialogPresentation
    init(presentation: JavaScriptDialogPresentation? = nil) {
        self.presentation = presentation ?? AppKitJavaScriptDialogPresentation()
    }
    private var entries: [ObjectIdentifier: (Entry, WindowQueue)] = [:]
    private var windows: [ObjectIdentifier: WindowQueue] = [:]
    // A queue can be removed before its completion re-enters present(). Keep
    // closed parent identity separately, without retaining the NSWindow.
    private let closedWindows = NSHashTable<NSWindow>.weakObjects()

    func present(kind: CrackJavaScriptDialogKind, title: String, message: String,
                 defaultText: String, for browser: CrackBrowser, in parent: NSWindow?,
                 completion: @escaping (Bool, String?) -> Void) {
        reset(for: browser)
        // Cancelling the previous request invokes application/CEF code. It
        // may synchronously present a newer request for this same source.
        // Keep that newer entry rather than overwrite its once-only owner.
        guard entries[ObjectIdentifier(browser)] == nil else { completion(false, nil); return }
        guard !browser.isClosed, let parent, !closedWindows.contains(parent) else { completion(false, nil); return }
        let windowID = ObjectIdentifier(parent)
        let queue: WindowQueue
        if let existing = windows[windowID], existing.window != nil {
            guard !existing.closing else { completion(false, nil); return }
            queue = existing
        } else {
            queue = WindowQueue(window: parent)
            windows[windowID] = queue
            queue.closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: parent, queue: .main
            ) { [weak self, weak queue] _ in
                MainActor.assumeIsolated {
                    guard let self, let queue else { return }
                    queue.closing = true
                    if let window = queue.window { self.closedWindows.add(window) }
                    for entry in queue.entries { self.cancel(entry, in: queue) }
                }
            }
            queue.sheetObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didEndSheetNotification, object: parent, queue: .main
            ) { [weak self, weak queue] _ in
                MainActor.assumeIsolated {
                    guard let self, let queue else { return }
                    self.advanceLater(queue)
                }
            }
        }
        let entry = Entry(browser: browser, kind: kind, title: title, message: message,
                          defaultText: defaultText, completion: completion)
        entries[entry.identity] = (entry, queue)
        queue.entries.append(entry)
        advance(queue)
    }

    /// CEF resets before source teardown/navigation. Remove ownership before
    /// ending the sheet: a delayed AppKit completion cannot answer twice.
    func reset(for browser: CrackBrowser) {
        guard let (entry, queue) = entries[ObjectIdentifier(browser)] else { return }
        cancel(entry, in: queue)
    }

    private func advance(_ queue: WindowQueue) {
        guard !queue.closing, queue.active == nil, let parent = queue.window,
              parent.attachedSheet == nil, let entry = queue.entries.first else { return }
        guard entry.browser?.isClosed == false else {
            finish(entry, in: queue, confirmed: false, text: nil)
            return
        }
        let alert = NSAlert()
        alert.messageText = entry.title
        alert.informativeText = entry.message
        alert.addButton(withTitle: NSLocalizedString("OK", comment: "Confirm button")).tag = 1
        if entry.kind != .alert {
            alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Cancel button")).tag = 0
        }
        var accessoryControls: [NSView] = []
        if entry.kind == .prompt {
            let input = NSTextField()
            input.stringValue = entry.defaultText
            accessoryControls.append(input)
            alert.window.initialFirstResponder = input
            entry.input = input
        }
        if entry.showsBlockingCheckbox {
            let checkbox = NSButton()
            checkbox.setButtonType(.switch)
            checkbox.title = NSLocalizedString("Don't show this again", comment:
                "Label for the checkbox that allows to block the consecutive instances of popup for a specific page.")
            accessoryControls.append(checkbox)
            entry.blockingCheckbox = checkbox
        }
        if !accessoryControls.isEmpty {
            // Width 280, height accessoryCount × 24, vertical, top gravity.
            let accessory = NSStackView(frame: NSRect(x: 0, y: 0, width: 280,
                                                     height: CGFloat(accessoryControls.count * 24)))
            accessory.orientation = .vertical
            for control in accessoryControls { accessory.addView(control, in: .top) }
            alert.accessoryView = accessory
        }
        // Arc sets button tags and leaves AppKit's Return/Esc routing intact;
        // it does not assign custom key equivalents on this NSAlert path.
        entry.alert = alert
        queue.active = entry
        presentation.beginSheet(alert, for: parent) { [weak self, weak entry, weak queue] response in
            guard let self, let entry, let queue else { return }
            let confirmed = response.rawValue == 1 && entry.browser?.isClosed == false
            self.finish(entry, in: queue, confirmed: confirmed,
                        text: confirmed ? entry.input?.stringValue : nil,
                        blocking: entry.blockingCheckbox?.state == .on)
        }
    }

    private func cancel(_ entry: Entry, in queue: WindowQueue) {
        let alert = queue.active === entry ? entry.alert : nil
        finish(entry, in: queue, confirmed: false, text: nil)
        if let alert { presentation.cancel(alert) }
    }

    private func finish(_ entry: Entry, in queue: WindowQueue, confirmed: Bool, text: String?,
                        blocking: Bool? = nil) {
        guard entries[entry.identity]?.0 === entry else { return }
        // The checkbox is independent of primary/Cancel. Programmatic source
        // reset and late sheet replies do not change source policy.
        if let blocking, let browser = entry.browser, !browser.isClosed {
            browser.isBlockingJavascriptPopups = blocking
        }
        entries[entry.identity] = nil
        queue.entries.removeAll { $0 === entry }
        if queue.active === entry { queue.active = nil }
        let completion = entry.completion
        entry.completion = nil
        if queue.entries.isEmpty {
            if let observer = queue.closeObserver { NotificationCenter.default.removeObserver(observer) }
            if let observer = queue.sheetObserver { NotificationCenter.default.removeObserver(observer) }
            if windows[queue.identity] === queue { windows[queue.identity] = nil }
        } else {
            advanceLater(queue)
        }
        completion?(confirmed, confirmed ? text : nil)
    }

    private func advanceLater(_ queue: WindowQueue) {
        DispatchQueue.main.async { [weak self, weak queue] in
            guard let self, let queue else { return }
            self.advance(queue)
        }
    }
}
