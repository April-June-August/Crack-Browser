import AppKit
import CrackCEF

/// Asks before a page opens another application, the way Arc does: a plain
/// NSAlert run as a sheet on the window that shows the page, reading
/// "“<site>” wants to open “<app>”." with the application's icon and the
/// buttons Open “<app>”, Always open “<app>” and Cancel.
///
/// Chromium still decides when to ask (gesture rules, blocked schemes and
/// origins the user already allowed); the engine hands the question over
/// instead of showing its own tab-modal dialog, and the answer goes back
/// through Chromium's accept and cancel paths. Arc shows the same alert for
/// launches it intercepts in its own navigation policy and keeps its own list
/// of always-allowed schemes for those; Crack has only the Chromium path, so
/// "Always open" stores Chromium's per-origin decision.
@MainActor
final class ExternalProtocolPrompts {
    static let shared = ExternalProtocolPrompts()

    /// Button tags. The second is AppKit's suppression-button return value,
    /// which Arc gives its "Always open" button.
    static let openTag = 1
    static let alwaysOpenTag = 99_999
    static let cancelTag = 0

    private final class Entry {
        let request: CrackExternalProtocolRequest
        let alert: NSAlert
        weak var window: NSWindow?
        var dismissed = false
        init(request: CrackExternalProtocolRequest, alert: NSAlert, window: NSWindow) {
            self.request = request
            self.alert = alert
            self.window = window
        }
    }

    /// One prompt per window, as Arc keeps one in each window's state.
    private var entries: [ObjectIdentifier: Entry] = [:]

    /// Presents `request` on `window`, or on the key or main window when the
    /// page's window is unknown; without any window the request is cancelled.
    func present(_ request: CrackExternalProtocolRequest, in window: NSWindow?) {
        guard !request.isFinished else { return }
        guard let parent = window ?? NSApp.keyWindow ?? NSApp.mainWindow else {
            _ = request.respond(.cancel)
            return
        }
        let key = ObjectIdentifier(parent)
        if let previous = entries.removeValue(forKey: key) {
            _ = previous.request.respond(.cancel)
            dismiss(previous)
        }
        let content = Self.content(for: request)
        let alert = Self.alert(for: content)
        let entry = Entry(request: request, alert: alert, window: parent)
        entries[key] = entry
        alert.beginSheetModal(for: parent) { [weak self, weak entry] response in
            guard let entry, !entry.dismissed else { return }
            if let self, self.entries[key] === entry { self.entries[key] = nil }
            _ = entry.request.respond(Self.response(for: response))
        }
    }

    /// The engine withdrew `request`; it takes no answer.
    func withdraw(_ request: CrackExternalProtocolRequest) {
        guard let (key, entry) = entries.first(where: { $0.value.request === request }) else { return }
        entries[key] = nil
        dismiss(entry)
    }

    private func dismiss(_ entry: Entry) {
        entry.dismissed = true
        let sheet = entry.alert.window
        sheet.sheetParent?.endSheet(sheet, returnCode: .cancel)
        sheet.orderOut(nil)
    }

    // MARK: - Content

    struct Content: Equatable {
        var message: String
        var openTitle: String
        var alwaysOpenTitle: String?
        var cancelTitle: String
        var icon: NSImage?
    }

    static func content(for request: CrackExternalProtocolRequest) -> Content {
        let application = URL(string: request.urlString).flatMap(Self.application(toOpen:))
        return content(source: sourceTitle(origin: request.origin),
                       destination: application?.name ?? request.programName,
                       icon: application?.icon,
                       mayRemember: request.mayRemember)
    }

    /// Arc's strings. Its "Always open" button is always offered; Crack offers
    /// it only when Chromium can store the decision for this origin, so the
    /// button never does less than it says.
    static func content(source: String, destination: String, icon: NSImage?, mayRemember: Bool) -> Content {
        Content(
            message: String(format: NSLocalizedString("“%@” wants to open “%@”.",
                comment: "Prompt to show user before opening up an external website / file"), source, destination),
            openTitle: String(format: NSLocalizedString("Open “%@”",
                comment: "Button title on a prompt asking the user to open up an external website / file."), destination),
            alwaysOpenTitle: mayRemember ? String(format: NSLocalizedString("Always open “%@”",
                comment: "Button title on a prompt asking the user to open up an external website / file\nand bypass any future attempts to open the external website / file."), destination) : nil,
            cancelTitle: NSLocalizedString("Cancel", comment: "Cancel"),
            icon: icon)
    }

    /// The origin's host, or the whole string when it has none.
    static func sourceTitle(origin: String) -> String {
        URL(string: origin)?.host ?? origin
    }

    /// Message, icon and an empty informative text; Open (default), Always
    /// open, then Cancel with Escape.
    static func alert(for content: Content) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = content.message
        if let icon = content.icon { alert.icon = icon }
        alert.informativeText = ""
        alert.addButton(withTitle: content.openTitle).tag = openTag
        if let title = content.alwaysOpenTitle {
            alert.addButton(withTitle: title).tag = alwaysOpenTag
        }
        let cancel = alert.addButton(withTitle: content.cancelTitle)
        cancel.tag = cancelTag
        cancel.keyEquivalent = "\u{1b}"
        return alert
    }

    static func response(for modalResponse: NSApplication.ModalResponse) -> CrackExternalProtocolResponse {
        switch modalResponse.rawValue {
        case openTag: .open
        case alwaysOpenTag: .alwaysOpen
        default: .cancel
        }
    }

    // MARK: - Application

    /// The application macOS opens `url` with, named as Arc names it: the
    /// bundle's display name, then its bundle name, then its file name.
    static func application(toOpen url: URL) -> (name: String, icon: NSImage)? {
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        return (displayName(ofApplicationAt: appURL), NSWorkspace.shared.icon(forFile: appURL.path))
    }

    static func displayName(ofApplicationAt appURL: URL) -> String {
        guard let bundle = Bundle(url: appURL) else { return appURL.lastPathComponent }
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let name = bundle.object(forInfoDictionaryKey: key) as? String { return name }
        }
        return bundle.bundleURL.deletingPathExtension().lastPathComponent
    }
}
