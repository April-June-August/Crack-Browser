import AppKit
import Combine
import SwiftUI

@MainActor
final class BrowserDialogToken: ObservableObject {
    let id = UUID()
    let configuration: BrowserDialogConfiguration
    @Published var isValid: Bool
    /// The line being edited, for `.textInput` content. Edits go through
    /// `updateText`, which keeps `isValid` in step the way Arc's text view does.
    private(set) var text = ""
    private(set) var response: BrowserDialogResponse?
    /// CEF ownership metadata, separate from Arc's UI response role2.
    private(set) var ownerDismissed = false
    fileprivate var resolveHandler: ((BrowserDialogResponse) -> Void)?

    init(configuration: BrowserDialogConfiguration) {
        self.configuration = configuration
        isValid = configuration.isValid
        if case .textInput(let initial, _, _) = configuration.content { updateText(initial) }
    }

    /// `isValid = isValidWhenEmpty || !text.isEmpty`.
    func updateText(_ value: String) {
        text = value
        guard case .textInput(_, _, let isValidWhenEmpty) = configuration.content else { return }
        let valid = configuration.isValid && (isValidWhenEmpty || !value.isEmpty)
        if isValid != valid { isValid = valid }
    }

    func cancel() { resolve(.cancel) }

    func dismiss() {
        guard response == nil else { return }
        ownerDismissed = true
        resolve(.cancel)
    }

    @discardableResult
    func resolve(_ proposed: BrowserDialogResponse) -> Bool {
        guard response == nil, (proposed != .primary && proposed != .alwaysConfirm) || isValid else { return false }
        guard proposed != .auxiliary || configuration.auxiliaryTitle != nil else { return false }
        guard proposed != .alwaysConfirm || configuration.suppressionTitle != nil else { return false }
        response = proposed
        let handler = resolveHandler
        resolveHandler = nil
        handler?(proposed)
        return true
    }
}

/// CEF lifetime adaptation around the native sheet. Completion is consumed
/// once before running external code. Parent/request destruction retains
/// dismissal provenance rather than becoming a user choice.
@MainActor
final class BrowserDialogPresenter {
    static let shared = BrowserDialogPresenter()
    private var sessions: [UUID: BrowserDialogSession] = [:]
    private var order: [UUID] = []
    private var suspendedParents: Set<ObjectIdentifier> = []
    private let closedParents = NSHashTable<NSWindow>.weakObjects()
    private var closeObservation: NSObjectProtocol?
    private var reopenObservation: NSObjectProtocol?

    init() {
        // Keep observing when a parent temporarily has no native requests.
        // Neither the notification closure nor the closed-parent registry
        // retains a window after its native owner releases it.
        closeObservation = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self, let parent = notification.object as? NSWindow else { return }
                    // A cancellation callback may synchronously request a new
                    // sheet. Close the parent gate before invoking any of them.
                    self.closedParents.add(parent)
                    self.cancelAll(for: parent)
                }
            }
        // Settings keeps its closed window and shows it again later.
        reopenObservation = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self, let parent = notification.object as? NSWindow else { return }
                    self.closedParents.remove(parent)
                }
            }
    }

    deinit {
        if let closeObservation { NotificationCenter.default.removeObserver(closeObservation) }
        if let reopenObservation { NotificationCenter.default.removeObserver(reopenObservation) }
    }

    @discardableResult
    func present(_ configuration: BrowserDialogConfiguration, for parent: NSWindow?,
                 completion: @escaping (BrowserDialogResponse) -> Void) -> BrowserDialogToken {
        presentWithOutcome(configuration, for: parent) { response, _ in completion(response) }
    }

    @discardableResult
    func presentWithOutcome(_ configuration: BrowserDialogConfiguration, for parent: NSWindow?,
                            completion: @escaping (BrowserDialogResponse, Bool) -> Void) -> BrowserDialogToken {
        let token = BrowserDialogToken(configuration: configuration)
        guard let parent, !closedParents.contains(parent) else {
            token.resolveHandler = { [weak token] response in completion(response, token?.ownerDismissed ?? true) }
            token.dismiss()
            return token
        }
        let session = BrowserDialogSession(token: token, parent: parent, whenAvailable: { [weak self, weak parent] in
            guard let parent else { return }
            self?.beginNext(for: parent)
        }) { [weak self, weak parent] response in
            self?.sessions[token.id] = nil
            self?.order.removeAll { $0 == token.id }
            completion(response, token.ownerDismissed)
            if let parent {
                DispatchQueue.main.async { [weak self, weak parent] in
                    guard let parent else { return }
                    self?.beginNext(for: parent)
                }
            }
        }
        sessions[token.id] = session
        order.append(token.id)
        token.resolveHandler = { [weak session] response in session?.finish(response) }
        beginNext(for: parent)
        return token
    }

    /// Crack adaptation for a caller that must decide inside the current call
    /// (Foundation's redo routing): the same sheet, run in a modal session.
    /// A parent that already shows a sheet, or no parent, answers cancel.
    func runModal(_ configuration: BrowserDialogConfiguration, for parent: NSWindow?) -> BrowserDialogResponse {
        guard let parent, parent.attachedSheet == nil, !closedParents.contains(parent) else { return .cancel }
        var result: BrowserDialogResponse?
        var modal = false
        let token = present(configuration, for: parent) { response in
            result = response
            if modal { NSApp.stopModal() }
        }
        if result == nil, let sheet = sessions[token.id]?.sheet, sheet.sheetParent === parent {
            modal = true
            NSApp.runModal(for: sheet)
            modal = false
        }
        if result == nil { token.dismiss() }
        return result ?? .cancel
    }

    func cancelAll(for parent: NSWindow) {
        let key = ObjectIdentifier(parent)
        suspendedParents.insert(key)
        for session in Array(sessions.values) where session.parent === parent { session.token.dismiss() }
        suspendedParents.remove(key)
        beginNext(for: parent)
    }

    private func beginNext(for parent: NSWindow) {
        guard !closedParents.contains(parent),
              !suspendedParents.contains(ObjectIdentifier(parent)), parent.attachedSheet == nil else { return }
        // Explicit transport queue: AppKit must never retain a cancelled sheet
        // in its own pending-sheet queue after the originating request expires.
        order.compactMap { sessions[$0] }.first { $0.parent === parent }?.begin()
    }

    var testingActiveCount: Int { sessions.count }
    func testingSheet(for token: BrowserDialogToken) -> BrowserDialogSheetWindow? { sessions[token.id]?.sheet }
}

@MainActor
private final class BrowserDialogSession: NSObject, NSWindowDelegate {
    let token: BrowserDialogToken
    weak var parent: NSWindow?
    let sheet: BrowserDialogSheetWindow
    private var completion: ((BrowserDialogResponse) -> Void)?
    private var observations: [NSObjectProtocol] = []
    private var began = false

    init(token: BrowserDialogToken, parent: NSWindow, whenAvailable: @escaping @MainActor @Sendable () -> Void,
         completion: @escaping (BrowserDialogResponse) -> Void) {
        self.token = token
        self.parent = parent
        self.completion = completion
        sheet = BrowserDialogSheetWindow(token: token)
        super.init()
        sheet.delegate = self
        observations.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didEndSheetNotification, object: parent, queue: .main) { _ in
                DispatchQueue.main.async { whenAvailable() }
            })
    }

    func begin() {
        guard !began, token.response == nil else { return }
        guard let parent else { token.dismiss(); return }
        guard parent.attachedSheet == nil else { return }
        began = true
        parent.beginSheet(sheet) { [weak token] _ in
            // AppKit can terminate the sheet independently of a button action.
            // An already-consumed response is ignored by the token.
            MainActor.assumeIsolated { token?.dismiss() }
        }
        // A text dialog's field takes the keyboard itself once it is in the window.
        if case .textInput = token.configuration.content { return }
        sheet.makeFirstResponder(sheet)
    }

    func finish(_ response: BrowserDialogResponse) {
        guard let completion else { return }
        self.completion = nil
        observations.forEach(NotificationCenter.default.removeObserver)
        observations.removeAll()
        if let parent = sheet.sheetParent {
            parent.endSheet(sheet, returnCode: NSApplication.ModalResponse(rawValue: response.rawValue))
        }
        sheet.orderOut(nil)
        sheet.delegate = nil
        completion(response)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        token.cancel()
        return false
    }

    deinit { observations.forEach(NotificationCenter.default.removeObserver) }
}

@MainActor
final class BrowserDialogSheetWindow: NSWindow {
    let token: BrowserDialogToken

    init(token: BrowserDialogToken) {
        self.token = token
        // Arc's default sheet ctor uses styleMask 0x8001: titled and a full-size
        // content view, without the standard close/minimize/zoom buttons.
        super.init(contentRect: NSRect(x: 0, y: 0, width: BrowserDialogMetrics.width, height: 0),
                   styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = token.configuration.title
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = false
        contentViewController = NSHostingController(rootView: BrowserDialogView(token: token))
        if let size = contentView?.fittingSize, size.width > 0, size.height > 0 { setContentSize(size) }
        setAccessibilityIdentifier("crack-browser-dialog")
    }

    override var canBecomeKey: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func insertNewline(_ sender: Any?) { token.resolve(.primary) }
    override func cancelOperation(_ sender: Any?) { token.cancel() }
}
