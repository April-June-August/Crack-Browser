import AppKit
import CrackCEF

/// Arc's login view is a separate AppKit sheet.
@MainActor
struct HTTPAuthenticationPalette {
    let foreground: NSColor
    let secondary: NSColor
    let sidebarBackground: NSColor
    let focusedBackground: NSColor
    let vibrantText: NSColor

    static func load() -> Self? {
        let root = ProcessInfo.processInfo.environment["CRACK_ASSETS"].map(URL.init(fileURLWithPath:))
            ?? Bundle.main.resourceURL?.appendingPathComponent("CrackAssets")
        guard let root, let bundle = Bundle(url: root.appendingPathComponent("ARCClients_BaseAssets.bundle")),
              let foreground = NSColor(named: "ForegroundPrimary", bundle: bundle),
              let secondary = NSColor(named: "ForegroundSecondary", bundle: bundle),
              let sidebar = NSColor(named: "SidebarItemBackground", bundle: bundle),
              let focused = NSColor(named: "FullOpacityBackgroundPrimary", bundle: bundle),
              let vibrant = NSColor(named: "VibrantText", bundle: bundle) else { return nil }
        return Self(foreground: foreground, secondary: secondary, sidebarBackground: sidebar,
                    focusedBackground: focused, vibrantText: vibrant)
    }
}

@MainActor
struct HTTPAuthenticationContext {
    let authorityHost: String
    let isPotentiallyTrustworthy: Bool

    init?(_ request: CrackHTTPAuthenticationRequest) {
        // Proxy challenges need their own engine authority/security provenance.
        // The public CEF origin and challenger must describe the same ordinary
        // HTTP(S) server; no URL-scheme inference replaces the native trust bit.
        guard !request.proxyChallenge, let bit = request.potentiallyTrustworthy,
              let origin = URLComponents(string: request.originURL),
              let scheme = origin.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let originHost = origin.url?.host, !originHost.isEmpty,
              (origin.port ?? (scheme == "https" ? 443 : 80)) == request.port else { return nil }
        // URLComponents.host decodes IDNs while CEF's SchemeHostPort keeps
        // canonical ASCII. URL.host preserves that ASCII representation. The
        // only delimiter difference normalized here is an IPv6 host's brackets.
        let challengeHost: String
        if originHost.contains(":"), request.host.hasPrefix("["), request.host.hasSuffix("]") {
            challengeHost = String(request.host.dropFirst().dropLast())
        } else { challengeHost = request.host }
        guard originHost.caseInsensitiveCompare(challengeHost) == .orderedSame else { return nil }
        authorityHost = originHost
        isPotentiallyTrustworthy = bit.boolValue
    }
}

@MainActor
final class HTTPAuthenticationField: NSView {
    let input: NSTextField
    let palette: HTTPAuthenticationPalette
    override var wantsUpdateLayer: Bool { true }

    init(secure: Bool, palette: HTTPAuthenticationPalette) {
        input = secure ? NSSecureTextField() : NSTextField()
        self.palette = palette
        super.init(frame: .zero)
        wantsLayer = true
        input.font = NSFont.systemFont(ofSize: 13)
        input.textColor = palette.foreground
        input.drawsBackground = false
        input.usesSingleLineMode = true
        input.cell?.wraps = false
        input.cell?.isScrollable = true
        input.focusRingType = .none
        input.isBezeled = false
        addSubview(input)
        input.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            input.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            input.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            input.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            input.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateLayer() {
        super.updateLayer()
        let responder = window?.firstResponder as? NSView
        let focused = responder.map { $0 === self || $0.isDescendant(of: self) } ?? false
        layer?.cornerRadius = 5
        layer?.borderWidth = 2
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = (focused ? palette.vibrantText : .clear).cgColor
            layer?.backgroundColor = (focused ? palette.focusedBackground : palette.sidebarBackground).cgColor
        }
    }
}

@MainActor
final class HTTPAuthenticationButton: NSView {
    let button = NSButton()
    let background: NSColor
    override var wantsUpdateLayer: Bool { true }

    init(title: String, background: NSColor, whiteText: Bool) {
        self.background = background
        super.init(frame: .zero)
        wantsLayer = true
        button.wantsLayer = true
        button.isBordered = false
        button.alignment = .center
        button.title = title
        (button.cell as? NSButtonCell)?.backgroundColor = .clear
        if whiteText {
            button.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.white])
        }
        // The NSButton font and Cancel title color stay at AppKit defaults; there is
        // no custom hover/pressed policy.
        addSubview(button)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func updateLayer() {
        super.updateLayer()
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = background.cgColor }
    }
}

@MainActor
final class HTTPAuthenticationLoginView: NSView, NSTextFieldDelegate {
    let titleLabel: NSTextField
    let subtitleLabel: NSTextField
    let usernameLabel: NSTextField
    let passwordLabel: NSTextField
    let usernameField: HTTPAuthenticationField
    let passwordField: HTTPAuthenticationField
    let cancelButton: HTTPAuthenticationButton
    let submitButton: HTTPAuthenticationButton
    let usernameRow = NSStackView()
    let passwordRow = NSStackView()
    let buttonRow = NSStackView()
    var onSubmit: ((String, String) -> Void)?
    var onCancel: (() -> Void)?
    override var wantsUpdateLayer: Bool { true }

    private static func label(_ text: String, palette: HTTPAuthenticationPalette) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 13)
        label.textColor = palette.secondary
        label.drawsBackground = false
        label.focusRingType = .none
        label.isBezeled = false
        return label
    }

    init(context: HTTPAuthenticationContext, palette: HTTPAuthenticationPalette) {
        titleLabel = Self.label(NSLocalizedString("Sign in to ", comment: "HTTP authentication title") + context.authorityHost, palette: palette)
        subtitleLabel = Self.label(context.isPotentiallyTrustworthy
            ? NSLocalizedString("Your connection to this site is private.", comment: "HTTP authentication trust")
            : NSLocalizedString("Your connection to this site is not private.", comment: "HTTP authentication trust"), palette: palette)
        usernameLabel = Self.label(NSLocalizedString("Username", comment: "HTTP authentication field"), palette: palette)
        passwordLabel = Self.label(NSLocalizedString("Password", comment: "HTTP authentication field"), palette: palette)
        usernameField = HTTPAuthenticationField(secure: false, palette: palette)
        passwordField = HTTPAuthenticationField(secure: true, palette: palette)
        cancelButton = HTTPAuthenticationButton(title: NSLocalizedString("Cancel", comment: "HTTP authentication button"),
            background: palette.sidebarBackground, whiteText: false)
        submitButton = HTTPAuthenticationButton(title: NSLocalizedString("Sign in", comment: "HTTP authentication button"),
            background: palette.vibrantText, whiteText: true)
        super.init(frame: .zero)
        wantsLayer = true
        let labelFont = NSFont.systemFont(ofSize: 13)
        let weighted = labelFont.familyName.flatMap {
            NSFontManager.shared.font(withFamily: $0, traits: [], weight: 7, size: labelFont.pointSize)
        } ?? labelFont
        titleLabel.font = weighted.withSize(18)
        usernameLabel.alignment = .center
        passwordLabel.alignment = .center
        usernameField.input.placeholderString = NSLocalizedString("Username", comment: "HTTP authentication placeholder")
        passwordField.input.placeholderString = NSLocalizedString("Password", comment: "HTTP authentication placeholder")
        usernameField.input.delegate = self
        passwordField.input.delegate = self
        cancelButton.button.target = self
        cancelButton.button.action = #selector(cancel(_:))
        submitButton.button.target = self
        submitButton.button.action = #selector(submit(_:))
        // Arc adds arranged views without changing NSStackView's defaults.
        usernameRow.addArrangedSubview(usernameLabel)
        usernameRow.addArrangedSubview(usernameField)
        passwordRow.addArrangedSubview(passwordLabel)
        passwordRow.addArrangedSubview(passwordField)
        buttonRow.addArrangedSubview(cancelButton)
        buttonRow.addArrangedSubview(submitButton)
        for view in [titleLabel, subtitleLabel, usernameRow, passwordRow, buttonRow] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 20),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: titleLabel.trailingAnchor),
            usernameField.widthAnchor.constraint(equalToConstant: 300),
            passwordField.widthAnchor.constraint(equalToConstant: 300),
            usernameLabel.widthAnchor.constraint(equalToConstant: 65),
            passwordLabel.widthAnchor.constraint(equalToConstant: 65),
            usernameRow.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 15),
            usernameRow.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            usernameRow.trailingAnchor.constraint(lessThanOrEqualTo: titleLabel.trailingAnchor),
            usernameRow.heightAnchor.constraint(equalToConstant: 40),
            passwordRow.topAnchor.constraint(equalTo: usernameRow.bottomAnchor, constant: 15),
            passwordRow.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            passwordRow.trailingAnchor.constraint(lessThanOrEqualTo: titleLabel.trailingAnchor),
            passwordRow.heightAnchor.constraint(equalToConstant: 40),
            cancelButton.widthAnchor.constraint(equalToConstant: 75),
            submitButton.widthAnchor.constraint(equalToConstant: 75),
            buttonRow.topAnchor.constraint(equalTo: passwordRow.bottomAnchor, constant: 15),
            buttonRow.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            buttonRow.heightAnchor.constraint(equalToConstant: 40),
            buttonRow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -15),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func updateLayer() {
        super.updateLayer()
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
    }
    @objc func submit(_ sender: Any?) { onSubmit?(usernameField.input.stringValue, passwordField.input.stringValue) }
    @objc func cancel(_ sender: Any?) { onCancel?() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { cancel(control); return true }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { submit(control); return true }
        return false
    }
    func controlTextDidBeginEditing(_ notification: Notification) { updateFieldFocus() }
    func controlTextDidEndEditing(_ notification: Notification) { updateFieldFocus() }
    private func updateFieldFocus() {
        usernameField.needsDisplay = true
        passwordField.needsDisplay = true
    }
}

@MainActor
protocol HTTPAuthenticationWindowOperations {
    func beginSheet(_ sheet: NSWindow, for parent: NSWindow,
                    completion: @escaping (NSApplication.ModalResponse) -> Void)
    func endSheet(_ sheet: NSWindow)
}

@MainActor
struct AppKitHTTPAuthenticationWindows: HTTPAuthenticationWindowOperations {
    func beginSheet(_ sheet: NSWindow, for parent: NSWindow,
                    completion: @escaping (NSApplication.ModalResponse) -> Void) {
        parent.beginSheet(sheet, completionHandler: completion)
    }
    func endSheet(_ sheet: NSWindow) {
        sheet.sheetParent?.endSheet(sheet)
        sheet.orderOut(nil)
    }
}

/// The per-window queue, source checks and parent cleanup are CEF ownership
/// adaptations. The component construction and parent.beginSheet follow Arc.
@MainActor
final class NativeHTTPAuthenticationDialogs {
    static let shared = NativeHTTPAuthenticationDialogs()
    @MainActor private final class Entry {
        let identity: ObjectIdentifier
        weak var browser: CrackBrowser?
        let request: CrackHTTPAuthenticationRequest
        let context: HTTPAuthenticationContext
        var controller: NSWindowController?
        init(browser: CrackBrowser, request: CrackHTTPAuthenticationRequest, context: HTTPAuthenticationContext) {
            identity = ObjectIdentifier(browser)
            self.browser = browser
            self.request = request
            self.context = context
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
    private let windowOperations: HTTPAuthenticationWindowOperations
    init(windowOperations: HTTPAuthenticationWindowOperations? = nil) {
        self.windowOperations = windowOperations ?? AppKitHTTPAuthenticationWindows()
    }
    private var entries: [ObjectIdentifier: (Entry, WindowQueue)] = [:]
    private var windows: [ObjectIdentifier: WindowQueue] = [:]
    private let closedWindows = NSHashTable<NSWindow>.weakObjects()

    func present(_ request: CrackHTTPAuthenticationRequest, for browser: CrackBrowser, in parent: NSWindow?) {
        reset(for: browser)
        guard !request.isFinished, !browser.isClosed, let parent, !closedWindows.contains(parent),
              let context = HTTPAuthenticationContext(request) else { request.cancel(); return }
        let windowID = ObjectIdentifier(parent)
        let queue: WindowQueue
        if let existing = windows[windowID], existing.window != nil {
            guard !existing.closing else { request.cancel(); return }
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
                    for entry in queue.entries { self.finish(entry, in: queue, username: nil, password: nil) }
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
        let entry = Entry(browser: browser, request: request, context: context)
        entries[entry.identity] = (entry, queue)
        queue.entries.append(entry)
        advance(queue)
    }

    func reset(for browser: CrackBrowser) {
        guard let (entry, queue) = entries[ObjectIdentifier(browser)] else { return }
        finish(entry, in: queue, username: nil, password: nil)
    }

    private func advance(_ queue: WindowQueue) {
        guard !queue.closing, queue.active == nil, let parent = queue.window,
              parent.attachedSheet == nil, let entry = queue.entries.first else { return }
        guard entry.browser?.isClosed == false, !entry.request.isFinished,
              let palette = HTTPAuthenticationPalette.load() else {
            finish(entry, in: queue, username: nil, password: nil)
            return
        }
        let content = HTTPAuthenticationLoginView(context: entry.context, palette: palette)
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isOpaque = false
        window.titlebarAppearsTransparent = true
        window.collectionBehavior = [.fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrame(NSRect(x: 0, y: 0, width: 400, height: 400), display: false)
        let controller = NSWindowController(window: window)
        window.contentView = content
        window.center()
        // No manual fitting size, first responder, button key equivalent or
        // validation policy is added to Arc's constructor/layout.
        content.onSubmit = { [weak self, weak entry, weak queue] username, password in
            guard let self, let entry, let queue else { return }
            self.finish(entry, in: queue, username: username, password: password)
        }
        content.onCancel = { [weak self, weak entry, weak queue] in
            guard let self, let entry, let queue else { return }
            self.finish(entry, in: queue, username: nil, password: nil)
        }
        entry.controller = controller
        queue.active = entry
        windowOperations.beginSheet(window, for: parent) { [weak self, weak entry, weak queue] _ in
            guard let self, let entry, let queue else { return }
            // An external sheet close never becomes credential submission.
            self.finish(entry, in: queue, username: nil, password: nil)
        }
    }

    private func finish(_ entry: Entry, in queue: WindowQueue, username: String?, password: String?) {
        guard entries[entry.identity]?.0 === entry else { return }
        entries[entry.identity] = nil
        queue.entries.removeAll { $0 === entry }
        if queue.active === entry { queue.active = nil }
        let controller = entry.controller
        entry.controller = nil
        if queue.entries.isEmpty {
            if let observer = queue.closeObserver { NotificationCenter.default.removeObserver(observer) }
            if let observer = queue.sheetObserver { NotificationCenter.default.removeObserver(observer) }
            if windows[queue.identity] === queue { windows[queue.identity] = nil }
        } else { advanceLater(queue) }
        if !entry.request.isFinished {
            if !queue.closing, entry.browser?.isClosed == false, let username, let password {
                entry.request.submit(username: username, password: password)
            } else { entry.request.cancel() }
        }
        if let window = controller?.window {
            windowOperations.endSheet(window)
        }
    }
    private func advanceLater(_ queue: WindowQueue) {
        DispatchQueue.main.async { [weak self, weak queue] in
            guard let self, let queue else { return }
            self.advance(queue)
        }
    }
}
