import AppKit
import CrackCEF
import SwiftUI

/// An engine prompt can be reissued after switching back to the tab. Removing
/// the visible card does not answer it; only the buttons and explicit dismissal
/// send a decision. Ownership follows the exact WebContents and prompt ID.
@MainActor
final class SitePermissionPresenter: NSObject, NSPopoverDelegate {
    static let shared = SitePermissionPresenter()

    struct Anchor {
        let view: NSView
        let rect: NSRect
        let dark: Bool
        let pageTitle: String
        var compact = false
    }

    private final class Pending {
        weak var browser: CrackBrowser?
        let request: CrackSitePermissionRequest
        let anchor: () -> Anchor?
        var popover: NSPopover?
        var arming: Task<Void, Never>?
        weak var anchorView: NSView?
        init(browser: CrackBrowser, request: CrackSitePermissionRequest, anchor: @escaping () -> Anchor?) {
            self.browser = browser
            self.request = request
            self.anchor = anchor
        }
    }

    private var entries: [ObjectIdentifier: Pending] = [:]
    private var scheduled = false

    private override init() {
        super.init()
        for event in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                      NSWindow.willCloseNotification, NSApplication.didBecomeActiveNotification,
                      NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(focusChanged(_:)), name: event, object: nil)
        }
    }

    func enqueue(_ request: CrackSitePermissionRequest, for browser: CrackBrowser, anchor: @escaping () -> Anchor?) {
        guard !request.isFinished else { return }
        let key = ObjectIdentifier(browser)
        if let previous = entries[key] {
            guard previous.request !== request else { return }
            entries[key] = nil
            hide(previous)
        }
        entries[key] = Pending(browser: browser, request: request, anchor: anchor)
        refreshSoon()
    }

    func engineClosed(_ request: CrackSitePermissionRequest, for browser: CrackBrowser) {
        let key = ObjectIdentifier(browser)
        guard let current = entries[key], current.request === request else { return }
        entries[key] = nil
        hide(current)
    }

    /// Promotion replaces the native owner. Invalidate the old surface and
    /// close the outstanding inquiry without making a decision for the site.
    func detach(_ browser: CrackBrowser) {
        guard let current = entries.removeValue(forKey: ObjectIdentifier(browser)) else { return }
        hide(current)
        current.request.respond(.dismiss)
    }

    @objc private func focusChanged(_ notification: Notification) { refreshSoon() }

    func refreshSoon() {
        guard !entries.isEmpty, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.refresh()
        }
    }

    private func refresh() {
        for (key, entry) in Array(entries) {
            guard let browser = entry.browser, !browser.isClosed, !entry.request.isFinished else {
                entries[key] = nil
                hide(entry)
                continue
            }
            guard let anchor = entry.anchor(), let window = anchor.view.window,
                  window.isVisible, !anchor.view.isHiddenOrHasHiddenAncestor,
                  NSApp.isActive, entry.popover?.isShown == true || hasKeyWindow(in: window) else {
                hide(entry)
                continue
            }
            if entry.anchorView === anchor.view, entry.popover?.isShown == true { continue }
            hide(entry)
            show(entry, key: key, anchor: anchor)
        }
    }

    private func hasKeyWindow(in owner: NSWindow) -> Bool {
        var window = NSApp.keyWindow
        while let current = window {
            if current === owner { return true }
            window = current.parent
        }
        return false
    }

    private func hide(_ entry: Pending) {
        entry.arming?.cancel()
        entry.arming = nil
        let popover = entry.popover
        entry.popover = nil
        entry.anchorView = nil
        popover?.delegate = nil
        popover?.close()
    }

    private func answer(_ response: CrackSitePermissionResponse, key: ObjectIdentifier, entry: Pending) {
        guard entries[key] === entry, !entry.request.isFinished,
              let view = entry.anchor()?.view, view === entry.anchorView, entry.popover?.isShown == true else { return }
        entries[key] = nil
        hide(entry)
        let request = entry.request
        let allows = response == .allow || response == .allowOnce
        switch SitePermissionSystemStep.before(types: request.items.map(\.type), allows: allows) {
        case .none:
            request.respond(response)
        case .location:
            // macOS is asked first. Whatever it decides, the user's answer for
            // the site is passed on unchanged; a request the engine withdrew
            // in the meantime ignores it.
            SystemLocationAuthorizer.shared.requestAuthorization(alertWindow: view.window) { _ in
                request.respond(response)
            }
        }
    }

    private func show(_ entry: Pending, key: ObjectIdentifier, anchor: Anchor) {
        let request = entry.request
        let copy = SitePermissionPromptContent(items: request.items.map {
            SitePermissionDescriptor(type: $0.type, origin: $0.origin, protocolScheme: $0.protocolScheme)
        }, origin: request.origin, embeddingOrigin: request.embeddingOrigin, pageTitle: anchor.pageTitle)
        let p = NSPopover()
        p.behavior = .applicationDefined
        p.appearance = NSAppearance(named: anchor.dark ? .darkAqua : .aqua)
        p.delegate = self
        let response: (CrackSitePermissionResponse) -> Void = { [weak self, weak entry] result in
            guard let self, let entry else { return }
            self.answer(result, key: key, entry: entry)
        }
        // The Arc component protects its primary action from a double click.
        // AppKit's interval is the host adaptation until Arc timing is measured.
        if anchor.compact {
            let controller = CompactPermissionCard(copy: copy, response: response)
            p.contentViewController = controller
            entry.arming = Task { @MainActor [weak controller] in
                try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
                if !Task.isCancelled { controller?.allow.isEnabled = true }
            }
        } else {
            let host = NSHostingController(rootView: SitePermissionCard(copy: copy, response: response))
            host.sizingOptions = [.preferredContentSize]
            p.contentViewController = host
        }
        entry.anchorView = anchor.view
        entry.popover = p
        p.show(relativeTo: anchor.rect, of: anchor.view, preferredEdge: anchor.view.isFlipped ? .maxY : .minY)
    }

    func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover,
              let (key, entry) = entries.first(where: { $0.value.popover === popover }) else { return }
        if entry.anchor() != nil {
            entries[key] = nil
            entry.request.respond(.dismiss)
        }
        hide(entry)
    }
}

private struct SitePermissionCard: View {
    let copy: SitePermissionPromptContent
    let response: (CrackSitePermissionResponse) -> Void
    @State private var armed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: copy.symbol).accessibilityHidden(true)
                Text(copy.title).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Not Now") { response(.deny) }
                Spacer()
                Button("Allow") { if armed { response(.allow) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!armed)
            }
        }
        .padding(12)
        .frame(width: SiteControlCenterMetrics.width)
        .onExitCommand { response(.dismiss) }
        .task {
            try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
            if !Task.isCancelled { armed = true }
        }
    }
}

/// Little Arc uses an AppKit tooltip view rather than the SwiftUI popover body.
private final class CompactPermissionCard: NSViewController {
    private let copy: SitePermissionPromptContent
    private let response: (CrackSitePermissionResponse) -> Void
    let allow = NSButton(title: "Allow", target: nil, action: nil)

    init(copy: SitePermissionPromptContent, response: @escaping (CrackSitePermissionResponse) -> Void) {
        self.copy = copy
        self.response = response
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let title = NSTextField(wrappingLabelWithString: copy.title)
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let icon = NSImageView(image: NSImage(systemSymbolName: copy.symbol, accessibilityDescription: nil) ?? NSImage())
        icon.setAccessibilityElement(false)
        let header = NSStackView(views: [icon, title])
        header.alignment = .top
        let deny = NSButton(title: "Not Now", target: self, action: #selector(denyAction))
        allow.target = self
        allow.action = #selector(allowAction)
        allow.isEnabled = false
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [deny, spacer, allow])
        buttons.distribution = .fill
        let stack = NSStackView(views: [header, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: SiteControlCenterMetrics.width),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        view = container
        preferredContentSize = container.fittingSize
    }

    @objc private func denyAction() { response(.deny) }
    @objc private func allowAction() { if allow.isEnabled { response(.allow) } }
    override func cancelOperation(_ sender: Any?) { response(.dismiss) }
}
