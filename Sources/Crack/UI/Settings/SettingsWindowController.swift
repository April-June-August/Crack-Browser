import AppKit
import QuartzCore
import SwiftUI

/// Callbacks the panes hand back to the app.
struct SettingsActions {
    var importData: () -> Void = {}
    var openURL: (String) -> Void = { _ in }
    var openProfileNotifications: (UUID) -> Void = { _ in }
}

/// Local browser settings, with Arc-style Profile management and no account service.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, profiles, tabs, shortcuts, links, appIcon, advanced
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .profiles: return "Profiles"
        case .tabs: return "Tabs"
        case .shortcuts: return "Shortcuts"
        case .links: return "Links"
        case .appIcon: return "Icon"
        case .advanced: return "Advanced"
        }
    }

    /// Existing pane identities; the window uses native toolbar items.
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .profiles: return "person"
        case .tabs: return "square.on.square"
        case .shortcuts: return "keyboard"
        case .links: return "link"
        case .appIcon: return "app"
        case .advanced: return "slider.horizontal.3"
        }
    }
}

/// Arc's Settings module uses a titled, closable window, native preference-style
/// NSToolbar (icon and label), and a child controller for each pane. Crack retains
/// its available panes while replacing the previous hand-drawn toolbar.
@MainActor
final class SettingsWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate {
    private let store: SidebarStore
    private let bindings: KeyBindingRegistry
    private let downloads: DownloadCenter
    private let actions: SettingsActions
    private var selectedPane: SettingsPane = .general
    private var paneControllers: [SettingsPane: NSViewController] = [:]
    private let paneContainer = NSViewController()
    private let shortcutsState = ShortcutsPaneState()
    private let linksState = LinksPaneState()
    private var systemShortcutsTask: Task<Void, Never>?

    init(store: SidebarStore, bindings: KeyBindingRegistry, downloads: DownloadCenter, actions: SettingsActions) {
        self.store = store
        self.bindings = bindings
        self.downloads = downloads
        self.actions = actions
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable],
                              backing: .buffered, defer: true)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.toolbarStyle = .preference
        window.titleVisibility = .visible
        let toolbar = NSToolbar(identifier: "SettingsToolbar")
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.showsBaselineSeparator = true
        toolbar.delegate = self
        window.toolbar = toolbar
        paneContainer.view = NSView()
        paneContainer.view.wantsLayer = true
        window.contentViewController = paneContainer
        showPane(.general)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { systemShortcutsTask?.cancel() }

    /// Crack's native window owner supplies the Preferences onAppear boundary.
    /// Arc reads immediately, publishes only changed ordered arrays, then sleeps
    /// five seconds until cancellation.
    func prepareForPresentation() {
        guard systemShortcutsTask == nil else { return }
        systemShortcutsTask = Task { [weak self] in
            var previous: [Shortcut] = []
            while !Task.isCancelled {
                guard self != nil else { return }
                let current = CrackSystemShortcuts.read()
                if current != previous {
                    self?.shortcutsState.systemShortcuts = current
                    previous = current
                }
                do { try await Task.sleep(nanoseconds: 5_000_000_000) }
                catch { return }
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        systemShortcutsTask?.cancel()
        systemShortcutsTask = nil
        // The cached Crack controller outlives the presented Preferences session.
        shortcutsState.systemShortcuts = []
    }

    func selectShortcut(actionID: String) {
        guard bindings.action(actionID) != nil else { return }
        showPane(.shortcuts)
        shortcutsState.selectAction(actionID)
    }

    /// Arc's Air Traffic Control command opens Settings on Links with the
    /// sheet presented.
    func presentAirTrafficControl() {
        showPane(.links)
        linksState.showsAirTrafficControl = true
    }

    func showPane(_ pane: SettingsPane) {
        guard let window else { return }
        let previousController = paneControllers[selectedPane]
        if pane == selectedPane, previousController != nil { return }
        let previousFrame = window.frame
        window.makeFirstResponder(nil)
        let controller = paneControllers[pane] ?? makePaneController(pane)
        paneControllers[pane] = controller
        if controller.parent == nil { paneContainer.addChild(controller) }
        selectedPane = pane
        window.title = pane.title
        window.toolbar?.selectedItemIdentifier = NSToolbarItem.Identifier(pane.rawValue)
        // fittingSize → native frame conversion, preserving the old top edge. No
        // screenshot compensation.
        let contentSize = controller.view.fittingSize
        controller.view.frame = NSRect(origin: .zero, size: contentSize)
        controller.view.autoresizingMask = [.width, .height]
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize))
        frame.origin = NSPoint(x: previousFrame.minX, y: previousFrame.maxY - frame.height)
        if window.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                context.allowsImplicitAnimation = true
                window.animator().setFrame(frame, display: true)
                if let previousController {
                    // Crossfade, with a 0.25 s ease-in/ease-out context.
                    paneContainer.transition(from: previousController, to: controller, options: .crossfade)
                }
            }
        } else {
            window.setFrame(frame, display: false)
            previousController?.view.removeFromSuperview()
            paneContainer.view.addSubview(controller.view)
        }
    }

    private func makePaneController(_ pane: SettingsPane) -> NSViewController {
        let root = SettingsPaneContent(pane: pane, actions: actions, shortcutsState: shortcutsState,
                                       linksState: linksState)
            .environment(store).environment(bindings).environment(downloads)
        // Arc's panes use NSHostingController.init(rootView:). Keep native controller
        // sizing instead of overriding NSHostingView options.
        return NSHostingController(rootView: root.focusEffectDisabled())
    }

    @objc private func selectPane(_ sender: NSToolbarItem) {
        if let pane = SettingsPane(rawValue: sender.itemIdentifier.rawValue) { showPane(pane) }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map { NSToolbarItem.Identifier($0.rawValue) }
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let pane = SettingsPane(rawValue: identifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = pane.title
        item.paletteLabel = pane.title
        item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
        item.image = item.image?.withSymbolConfiguration(.init(pointSize: 18, weight: .medium))
        item.target = self
        item.action = #selector(selectPane(_:))
        return item
    }
}

private struct SettingsPaneContent: View {
    let pane: SettingsPane
    let actions: SettingsActions
    let shortcutsState: ShortcutsPaneState
    let linksState: LinksPaneState

    var body: some View {
        Group {
            switch pane {
            case .general: GeneralPane()
            case .profiles: ProfilesPane(actions: actions)
            case .tabs: TabsPane()
            case .shortcuts: ShortcutsPane(state: shortcutsState, openURL: actions.openURL)
            case .links: LinksPane(state: linksState)
            case .appIcon: AppIconPane()
            case .advanced: AdvancedPane(actions: actions)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
