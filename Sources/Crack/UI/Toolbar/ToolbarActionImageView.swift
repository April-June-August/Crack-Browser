import AppKit
import Combine
import CrackCEF
import SwiftUI

/// An extension's action on one browser. Arc's browser is a window whose
/// engine reports the action for its active tab; a Crack page is its own
/// browser, so the key names the tab the bar currently shows and changes with
/// it. The tab's browser can appear after the bar is drawn, so it is looked up
/// when the resolver subscribes.
struct ToolbarActionKey: Equatable {
    let extensionID: String
    /// The tab whose page the action is read for.
    let page: UUID?
    let browser: () -> CrackBrowser?

    init(extensionID: String, page: UUID?, browser: @escaping () -> CrackBrowser?) {
        self.extensionID = extensionID
        self.page = page
        self.browser = browser
    }

    /// A key bound to one known page (the Site Control Center's).
    init(extensionID: String, page: UUID?, fixed browser: CrackBrowser?) {
        self.init(extensionID: extensionID, page: page) { [weak browser] in browser }
    }

    static func == (a: Self, b: Self) -> Bool { a.extensionID == b.extensionID && a.page == b.page }
}

/// Publishes the engine's toolbar action details for a key. Crack's engine
/// reports a change and the resolver reads the details again.
@MainActor
final class ToolbarActionDetailsResolver: ObservableObject {
    @Published private(set) var details: CrackExtensionActionDetails?
    private var key: ToolbarActionKey?
    private var observation: Any?
    private weak var browser: CrackBrowser?
    private var retry: Task<Void, Never>?

    func observe(_ key: ToolbarActionKey?) {
        guard key != self.key || observation == nil else { return }
        self.key = key
        retry?.cancel()
        retry = nil
        attach(attempt: 0)
    }

    /// Crack creates a tab's page, then its Chrome browser and the page's action
    /// models, after the bar showing the tab: until then there is nothing to
    /// observe. Arc's publisher simply emits once its browser reports the action;
    /// here the subscription is retried briefly (every 0.25 s, up to 5 s).
    private func attach(attempt: Int) {
        observation = nil
        browser = nil
        guard let key else { details = nil; return }
        if let page = key.browser() {
            browser = page
            observation = page.observeExtensionAction(key.extensionID) { [weak self] in self?.refresh() }
        }
        refresh()
        guard observation == nil, attempt < 20 else { return }
        retry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.attach(attempt: attempt + 1)
        }
    }

    private func refresh() {
        guard let key, let browser else { details = nil; return }
        details = browser.extensionActionDetails(key.extensionID)
    }
}

/// The engine's icon for the key's page (Chrome's action icon with the badge
/// drawn in), else the extension's own icon, else `questionmark.app` at 14 pt;
/// resizable, framed to `dimension`.
struct ToolbarActionImageView: View {
    let fallbackIcon: NSImage?
    let key: ToolbarActionKey?
    var dimension: CGFloat? = nil
    @StateObject private var resolver = ToolbarActionDetailsResolver()

    var body: some View {
        Group {
            if let icon = resolver.details?.icon {
                Image(nsImage: icon).resizable()
            } else if let fallbackIcon {
                Image(nsImage: fallbackIcon).resizable()
            } else {
                Image(systemName: "questionmark.app").font(.system(size: 14, weight: .regular))
            }
        }
        .frame(width: dimension, height: dimension)
        .onAppear { resolver.observe(key) }
        .onChange(of: key) { _, key in resolver.observe(key) }
    }
}
