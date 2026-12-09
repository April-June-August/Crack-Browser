import AppKit
import CrackCEF

/// Crack's own About window. Arc uses AppKit's standard About panel; Crack
/// replaces it with a resizable window so the bundled license texts have room.
@MainActor
final class AboutWindowController: NSWindowController {
    private static let defaultSize = NSSize(width: 600, height: 720)
    private static let minimumSize = NSSize(width: 440, height: 420)

    init() {
        let window = AboutWindow(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                                 styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: true)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.title = "About Crack"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.fullScreenNone]
        window.contentMinSize = Self.minimumSize
        window.contentView = Self.makeContent()
        window.center()
        window.setFrameAutosaveName("CrackAboutWindow")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private static func makeContent() -> NSView {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown

        let name = NSTextField(labelWithString: "Crack")
        name.font = .boldSystemFont(ofSize: 15)
        name.alignment = .center

        let details = NSTextField(labelWithString:
            "Version \(version) (\(build) · Chromium \(CrackCEFRuntime.chromiumVersion()))")
        details.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        details.textColor = .secondaryLabelColor
        details.alignment = .center
        details.isSelectable = true

        let scroll = NSTextView.scrollableTextView()
        scroll.borderType = .lineBorder
        scroll.autohidesScrollers = true
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isSelectable = true
            text.drawsBackground = true
            text.backgroundColor = .textBackgroundColor
            text.textContainerInset = NSSize(width: 10, height: 10)
            text.isAutomaticLinkDetectionEnabled = false
            if let credits = AboutCredits.make() { text.textStorage?.setAttributedString(credits) }
        }

        let header = NSStackView(views: [icon, name, details])
        header.orientation = .vertical
        header.alignment = .centerX
        header.spacing = 4
        header.setCustomSpacing(10, after: icon)

        let root = NSView()
        for view in [header, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 64),
            icon.heightAnchor.constraint(equalToConstant: 64),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 36),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 16),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
        ])
        return root
    }
}

/// Escape closes About, as it does AppKit's standard About panel.
private final class AboutWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}
