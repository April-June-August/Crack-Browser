import AppKit
import CrackCEF

/// Source-bound ownership of Arc-style dialog requests. The private transport
/// and its response names are a CEF adaptation; presentation and button
/// behavior follow Arc's native dialog component.
@MainActor
final class NativeBrowserDialogRouter {
    static let shared = NativeBrowserDialogRouter()

    private struct Key: Hashable {
        let browser: ObjectIdentifier
        let source: String
        let request: String
    }

    private final class Entry {
        let request: CrackNativeDialogRequest
        var token: BrowserDialogToken?
        init(_ request: CrackNativeDialogRequest) { self.request = request }
    }

    private var entries: [Key: Entry] = [:]

    /// No user decision was collected when the source has no native host.
    static func dismissUnpresented(_ request: CrackNativeDialogRequest) {
        guard !request.isFinished else { return }
        request.respond(dismissalResponse(for: request))
    }

    func present(_ request: CrackNativeDialogRequest, for browser: CrackBrowser, in parent: NSWindow?) {
        guard !request.isFinished else { return }
        guard !browser.isClosed, let parent else { Self.dismissUnpresented(request); return }
        let key = Key(browser: ObjectIdentifier(browser), source: request.sourceIdentifier,
                      request: request.requestIdentifier)
        guard entries[key] == nil else { return }
        let entry = Entry(request)
        entries[key] = entry
        let token = BrowserDialogPresenter.shared.presentWithOutcome(configuration(for: request), for: parent) {
            [weak self, weak browser, weak entry] response, ownerDismissed in
            guard let self, let entry, self.entries[key] === entry else { return }
            self.entries[key] = nil
            let result: String
            switch response {
            // Engine requests carry no suppression checkbox, so alwaysConfirm cannot occur.
            case .primary, .alwaysConfirm: result = "confirm"
            case .cancel: result = ownerDismissed ? Self.dismissalResponse(for: request) : "cancel"
            case .auxiliary: result = "never"
            }
            // Losing the source cannot turn a queued affirmative action into
            // consent for another tab, browser or new request.
            request.respond(browser?.isClosed == false ? result : Self.dismissalResponse(for: request))
        }
        if entries[key] === entry { entry.token = token }
        else { token.dismiss() }
    }

    func cancel(_ request: CrackNativeDialogRequest, for browser: CrackBrowser) {
        let key = Key(browser: ObjectIdentifier(browser), source: request.sourceIdentifier,
                      request: request.requestIdentifier)
        guard let entry = entries[key], entry.request === request else { return }
        entries[key] = nil
        // The engine has already consumed its callback. Token cancellation only
        // dismisses the native sheet; the stale request cannot send a reply.
        entry.token?.dismiss()
    }

    /// A live browser can move from Peek/Little to a different native parent.
    /// Resolve requests owned by the old parent before changing its delegate;
    /// this is CEF transport cleanup, not an Arc presentation policy.
    func cancelAll(for browser: CrackBrowser) {
        let identity = ObjectIdentifier(browser)
        let pending = entries.filter { $0.key.browser == identity }
        // Remove the entire snapshot before cancelling a token or replying:
        // either action can synchronously re-enter application/engine code.
        for (key, entry) in pending where entries[key] === entry { entries[key] = nil }
        for (_, entry) in pending {
            entry.token?.dismiss()
            if !entry.request.isFinished { entry.request.respond(Self.dismissalResponse(for: entry.request)) }
        }
    }

    private static func dismissalResponse(for request: CrackNativeDialogRequest) -> String {
        // The engine advertises this only for save models. Older/Boolean
        // extension requests keep their established cancellation contract.
        let isSave = ["password-save", "credit-card-save", "address-save"].contains(request.kind)
        return isSave && request.allowedResponses.contains("dismiss") ? "dismiss" : "cancel"
    }

    private func configuration(for request: CrackNativeDialogRequest) -> BrowserDialogConfiguration {
        switch request.kind {
        case "extension-install":
            if let name = request.extensionName {
                return .extensionInstallation(name: name, permissions: request.permissions, icon: request.icon)
            }
        case "extension-uninstall":
            if let name = request.extensionName { return .extensionUninstallation(name: name, icon: request.icon) }
        case "extension-permissions":
            if let name = request.extensionName {
                return .extensionPermissions(name: name, permissions: request.permissions, icon: request.icon)
            }
        case "password-save":
            var configuration = BrowserDialogConfiguration.savePassword(title: request.title, icon: request.icon)
            if !request.allowedResponses.contains("never") { configuration.auxiliaryTitle = nil }
            return configuration
        case "credit-card-save": return .saveCreditCard(icon: request.icon)
        case "address-save": return .saveAddress(icon: request.icon)
        case "devtools-confirmation": return .devTools(title: request.title, message: request.message ?? "")
        default: break
        }
        // The typed parser restricts kinds; incomplete optional presentation
        // fields retain the actual request's labels instead of inferring data.
        return BrowserDialogConfiguration(title: request.title, message: request.message,
            icon: request.icon, primaryTitle: request.primaryLabel, cancelTitle: request.cancelLabel)
    }
}
