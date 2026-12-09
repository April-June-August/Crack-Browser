import AppKit
import SwiftUI

struct DeveloperExtensionsAnchor: NSViewRepresentable {
    let paneTabID: UUID?
    func makeNSView(context: Context) -> Marker { let view = Marker(); view.paneTabID = paneTabID; return view }
    func updateNSView(_ view: Marker, context: Context) { view.paneTabID = paneTabID }
    final class Marker: NSView {
        var paneTabID: UUID?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The developer toolbar uses an Arc-style menu, independently from the
/// menu-bar NSMenu.
@MainActor
final class DeveloperExtensionsPopover: NSObject, NSWindowDelegate {
    private static var active: DeveloperExtensionsPopover?
    private weak var owner: MainWindowController?
    private weak var parent: NSWindow?
    private let extensions: ExtensionStore
    private let panel: DeveloperExtensionsPanel
    private let surface: DeveloperExtensionsSurface
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var rows: [DeveloperExtensionRow] = []
    private var selected = -1
    private var didClose = false

    static func show(owner: MainWindowController, anchor: NSRect) {
        active?.close()
        let popup = DeveloperExtensionsPopover(owner: owner)
        active = popup
        popup.present(anchor: anchor)
    }

    private init(owner: MainWindowController) {
        self.owner = owner
        self.parent = owner.window
        extensions = ExtensionStore.forProfile(owner.store.focusedProfile.id)
        extensions.reload()
        let colors = DeveloperExtensionsColors(theme: owner.store.focusedSpace.theme)
        surface = DeveloperExtensionsSurface(colors: colors)
        panel = DeveloperExtensionsPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        super.init()
        panel.delegate = self
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.appearance = colors.appearance
        panel.contentView = surface
        surface.onKey = { [weak self] event in self?.key(event) }
        buildRows(colors: colors, profile: owner.store.focusedProfile.name)
    }

    private func buildRows(colors: DeveloperExtensionsColors, profile: String) {
        let content = NSView()
        content.setAccessibilityRole(.list)
        let header = DeveloperExtensionsProfile(name: profile, colors: colors)
        content.addSubview(header)
        header.frame = NSRect(x: 8, y: 0, width: header.intrinsicContentSize.width, height: 22)
        var top: CGFloat = 28
        for entry in extensions.entries.sorted(by: { $0.name < $1.name }) {
            let row = DeveloperExtensionRow(title: entry.name, icon: entry.icon, colors: colors)
            row.configurePin(isPinned: extensions.isPinned(entry.extensionID)) { [weak self, weak row] in
                guard let self else { return }
                self.extensions.setPinned(entry.extensionID, !self.extensions.isPinned(entry.extensionID))
                row?.updatePin(isPinned: self.extensions.isPinned(entry.extensionID))
            }
            row.onActivate = { [weak self] in
                guard let self, let owner = self.owner else { return }
                self.close()
                owner.runExtensionAction(entry.extensionID)
            }
            add(row, to: content, top: top)
            top += 40
        }
        if !extensions.entries.isEmpty {
            let separator = NSView(frame: NSRect(x: 4, y: top + 8, width: 226, height: 1))
            separator.wantsLayer = true
            separator.layer?.backgroundColor = colors.hover.cgColor
            separator.layer?.cornerRadius = 0.5
            content.addSubview(separator)
            top += 17
        }
        for (title, url) in [
            ("Add Extension…", "https://chromewebstore.google.com/category/extensions"),
            ("Manage Extensions…", "chrome://extensions")
        ] {
            let row = DeveloperExtensionRow(title: title, icon: nil, colors: colors)
            row.onActivate = { [weak self] in
                guard let self, let owner = self.owner else { return }
                self.close()
                owner.store.createTab(url: url, select: true)
            }
            add(row, to: content, top: top)
            top += 40
        }
        content.frame = NSRect(x: 0, y: 0, width: 234, height: top)
        surface.setDocument(content, height: top)
    }

    private func add(_ row: DeveloperExtensionRow, to view: NSView, top: CGFloat) {
        let index = rows.count
        row.frame = NSRect(x: 0, y: top, width: 234, height: 40)
        row.onHover = { [weak self] in self?.select(index) }
        view.addSubview(row)
        rows.append(row)
    }

    private func present(anchor: NSRect) {
        guard let parent else { close(); return }
        let screen = parent.screen ?? NSScreen.main
        let available = screen?.visibleFrame ?? parent.frame
        let height = min(min(surface.documentHeight, 300) + 34, available.height)
        let x = min(max(anchor.midX - 131, available.minX), available.maxX - 262)
        // The 6pt shadow margin starts 2pt above the toolbar's bottom;
        // its arrow tip is consequently 4pt below the toolbar.
        let y = max(available.minY, anchor.minY - height + 2)
        panel.setFrame(NSRect(x: x, y: y, width: 262, height: height), display: false)
        surface.arrowX = min(max(anchor.midX - x, 21), 241)
        panel.level = NSWindow.Level(rawValue: parent.level.rawValue + 1)
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(surface)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.window !== self.panel { self.close() }
            return event
        }
        for name in [NSWindow.didResizeNotification, NSWindow.willCloseNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        })
    }

    private func select(_ index: Int) {
        selected = index
        for (i, row) in rows.enumerated() { row.highlighted = i == index }
    }

    private func key(_ event: NSEvent) {
        switch event.keyCode {
        case 53: close()
        case 125: if !rows.isEmpty { select(min(rows.count - 1, selected + 1)); surface.scroll(rows[selected].frame) }
        case 126: if !rows.isEmpty { select(max(0, selected < 0 ? rows.count - 1 : selected - 1)); surface.scroll(rows[selected].frame) }
        case 36, 76: if rows.indices.contains(selected) { rows[selected].onActivate?() }
        default: break
        }
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    private func close() {
        guard !didClose else { return }
        didClose = true
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        panel.delegate = nil
        if Self.active === self { Self.active = nil }
    }
}

@MainActor
private struct DeveloperExtensionsColors {
    let appearance: NSAppearance
    let background: NSColor
    let hover: NSColor
    let text: NSColor
    let secondary: NSColor
    let profileFill: NSColor
    let profileText: NSColor
    init(theme original: SpaceTheme) {
        let menu = ArcMenuThemeColors(theme: original)
        appearance = menu.appearance
        background = menu.background
        hover = menu.hover
        text = menu.basePrimary
        secondary = NSColor(original.palette(dark: menu.appearance.name == .darkAqua).textSecondary)
        let ui = Bundle(url: CrackIconResources.root.appendingPathComponent("ARCUI_ARCUI.bundle"))
        profileFill = menu.resolved(NSColor(named: "Gray3", bundle: ui) ?? .clear)
        profileText = text
    }
}

private final class DeveloperExtensionsPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class DeveloperExtensionsDocument: NSView {
    override var isFlipped: Bool { true }
}

private final class DeveloperExtensionsSurface: NSView {
    let colors: DeveloperExtensionsColors
    var onKey: ((NSEvent) -> Void)?
    var arrowX: CGFloat = 131 { didSet { needsDisplay = true } }
    private(set) var documentHeight: CGFloat = 0
    private let scroller = NSScrollView()
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    init(colors: DeveloperExtensionsColors) {
        self.colors = colors
        super.init(frame: .zero)
        scroller.drawsBackground = false
        scroller.hasVerticalScroller = false
        scroller.hasHorizontalScroller = false
        scroller.autohidesScrollers = true
        scroller.contentView.drawsBackground = false
        addSubview(scroller)
    }
    required init?(coder: NSCoder) { fatalError() }
    func setDocument(_ content: NSView, height: CGFloat) {
        documentHeight = height
        let document = DeveloperExtensionsDocument(frame: content.frame)
        for child in content.subviews { document.addSubview(child) }
        scroller.documentView = document
    }
    func scroll(_ rect: NSRect) { scroller.documentView?.scrollToVisible(rect) }
    override func layout() {
        super.layout()
        scroller.frame = NSRect(x: 14, y: 20, width: 234, height: max(0, bounds.height - 34))
    }
    override func draw(_ dirtyRect: NSRect) {
        let card = NSRect(x: 6, y: 12, width: 250, height: bounds.height - 18)
        let path = NSBezierPath(roundedRect: card, xRadius: 10, yRadius: 10)
        path.move(to: NSPoint(x: arrowX - 5, y: 12))
        path.line(to: NSPoint(x: arrowX, y: 6))
        path.line(to: NSPoint(x: arrowX + 5, y: 12))
        path.close()
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.2)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        colors.background.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    override func keyDown(with event: NSEvent) { onKey?(event) }
}

private final class DeveloperExtensionsProfile: NSView {
    private let name: String
    private let colors: DeveloperExtensionsColors
    private let font = NSFont.systemFont(ofSize: 11, weight: .medium)
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }
    init(name: String, colors: DeveloperExtensionsColors) {
        self.name = name
        self.colors = colors
        super.init(frame: .zero)
        icon.image = CrackIconResources.asset("archie", bundle: "ARC_ProfilesUI")
        icon.contentTintColor = colors.profileText
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.stringValue = name
        label.font = font
        label.textColor = colors.profileText
        addSubview(icon)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil((name as NSString).size(withAttributes: [.font: font]).width) + 29, height: 22) }
    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 6, y: 4, width: 14, height: 14)
        label.frame = NSRect(x: 23, y: 4, width: bounds.width - 29, height: 14)
    }
    override func draw(_ dirtyRect: NSRect) {
        colors.profileFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill()
    }
}

private final class DeveloperExtensionRow: NSView {
    var onActivate: (() -> Void)?
    var onHover: (() -> Void)?
    var highlighted = false { didSet { needsDisplay = true } }
    private let colors: DeveloperExtensionsColors
    private let title: NSTextField
    private let icon: NSImageView
    private var pin: NSButton?
    private var pinAction: (() -> Void)?
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
    init(title text: String, icon image: NSImage?, colors: DeveloperExtensionsColors) {
        self.colors = colors
        title = NSTextField(labelWithString: text)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.textColor = colors.text
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        icon = NSImageView(image: image ?? NSImage())
        icon.isHidden = image == nil
        icon.imageScaling = .scaleProportionallyDown
        icon.contentTintColor = colors.text
        super.init(frame: .zero)
        setAccessibilityRole(.button)
        setAccessibilityLabel(text)
        addSubview(icon)
        addSubview(title)
    }
    required init?(coder: NSCoder) { fatalError() }
    func configurePin(isPinned: Bool, action: @escaping () -> Void) {
        pinAction = action
        let button = NSButton(image: NSImage(), target: self, action: #selector(togglePin))
        button.isBordered = false
        button.refusesFirstResponder = true
        button.contentTintColor = colors.text
        addSubview(button)
        pin = button
        updatePin(isPinned: isPinned)
    }
    func updatePin(isPinned: Bool) {
        pin?.image = NSImage(systemSymbolName: isPinned ? "pin.fill" : "pin", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
        pin?.setArcTooltip(isPinned ? "Unpin extension" : "Pin extension")
        pin?.setAccessibilityLabel(isPinned ? "Unpin extension" : "Pin extension")
    }
    @objc private func togglePin() { pinAction?() }
    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 7, y: 8, width: 24, height: 24)
        let leading: CGFloat = icon.isHidden ? 8 : 39
        title.frame = NSRect(x: leading, y: 11, width: bounds.width - leading - (pin == nil ? 7 : 31), height: 18)
        pin?.frame = NSRect(x: bounds.width - 24, y: 12, width: 16, height: 16)
    }
    override func draw(_ dirtyRect: NSRect) {
        if highlighted { colors.hover.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { onHover?() }
    override func mouseDown(with event: NSEvent) { }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onActivate?() }
    }
    override func accessibilityPerformPress() -> Bool { onActivate?(); return true }
}

extension MainWindowController {
    func showDeveloperExtensionsPopover() {
        guard let window else { return }
        let mouse = NSEvent.mouseLocation
        let anchor: NSRect
        if let id = store.selectedTabID, let toolbar = shell.card(for: id)?.toolbarHost {
            func find(in view: NSView) -> DeveloperExtensionsAnchor.Marker? {
                if let marker = view as? DeveloperExtensionsAnchor.Marker,
                   marker.paneTabID == nil || marker.paneTabID == id { return marker }
                for child in view.subviews { if let marker = find(in: child) { return marker } }
                return nil
            }
            if let marker = find(in: toolbar) {
                let button = window.convertToScreen(marker.convert(marker.bounds, to: nil))
                let bar = window.convertToScreen(toolbar.convert(toolbar.bounds, to: nil))
                anchor = NSRect(x: button.minX, y: bar.minY, width: button.width, height: bar.height)
            } else {
                let rect = window.convertToScreen(toolbar.convert(toolbar.bounds, to: nil))
                anchor = NSRect(x: mouse.x - 14, y: rect.minY, width: 28, height: rect.height)
            }
        } else { anchor = NSRect(x: mouse.x - 14, y: mouse.y, width: 28, height: 28) }
        DeveloperExtensionsPopover.show(owner: self, anchor: anchor)
    }
}
