import AppKit
import CrackCEF

/// Where a main window hangs extension popups.
enum BrowserExtensionWindowAnchor {
    /// The sidebar's URL bar is showing (Arc `isCommandBarPlaceholderVisible`):
    /// the popup hangs from the window top, right edge 40 pt left of this x
    /// (window coordinates; Arc passes `sidebarWidth`).
    case sidebar(maxX: CGFloat)
    /// The focused content pane: right edge 40 pt inside it, top 10 pt below its top.
    case content(NSView)
}

@MainActor
protocol BrowserExtensionWindowAnchoring: AnyObject {
    var browserExtensionWindowAnchor: BrowserExtensionWindowAnchor? { get }
}

/// Arc's extension popup window: the popup's own page view as the content of
/// a titled, closable window (no fullSizeContentView), 300 × 300 until the
/// page reports its size, movable by its background, never tabbed, full-screen
/// auxiliary. It is a child window of the main window above it and becomes
/// key; it closes when that parent becomes key (`windowDidBecomeKey:`). Size
/// changes resize it and, until the user drags it, re-anchor it.
@MainActor
final class BrowserExtensionWindow: NSWindow, NSWindowDelegate {
    static let defaultContentSize = NSSize(width: 300, height: 300)
    /// `.browserExtensionWindowAutosaveFrame` after the bundle identifier.
    static var autosaveName: String { (Bundle.main.bundleIdentifier ?? "") + ".browserExtensionWindowAutosaveFrame" }

    let popupID: UInt64
    weak var anchorProvider: BrowserExtensionWindowAnchoring?
    /// Close requested by Chromium (window.close(), unload): don't ask it again.
    var closedByEngine = false
    var onClose: (() -> Void)?
    private(set) var userHasMovedWindow = false
    private var observers: [NSObjectProtocol] = []

    init(popupID: UInt64, view: NSView, size: NSSize) {
        self.popupID = popupID
        super.init(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        delegate = self
        let controller = NSViewController()
        controller.view = view
        contentViewController = controller
        setContentSize(size == .zero ? Self.defaultContentSize : size)
        collectionBehavior = .fullScreenAuxiliary
        isMovableByWindowBackground = true
        tabbingMode = .disallowed
        setFrameAutosaveName(Self.autosaveName)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let key = note.object as? NSWindow, let parent = self.parent, key === parent else { return }
                self.close()
            }
        })
        observers.append(center.addObserver(forName: NSWindow.willMoveNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, (note.object as? NSWindow) === self else { return }
                self.userHasMovedWindow = true
            }
        })
    }

    /// WindowViewController: child of the main window, anchored, then key.
    func show(in parent: NSWindow) {
        parent.addChildWindow(self, ordered: .above)
        position()
        makeKeyAndOrderFront(nil)
    }

    /// The popup page reported a new size.
    func pageDidResize(_ size: NSSize) {
        setContentSize(size)
        if !userHasMovedWindow { position() }
    }

    /// x is the anchor's right edge minus the window width and 40 pt, y the
    /// anchor's top minus the window height and 10 pt, in the parent's
    /// coordinates. The sidebar anchor keeps x ≥ 40 and uses the window top.
    func position() {
        guard let parent else { return }
        let size = frame.size
        let x: CGFloat
        let top: CGFloat
        switch anchorProvider?.browserExtensionWindowAnchor {
        case .sidebar(let maxX):
            x = max(maxX - size.width - 40, 40)
            top = parent.frame.height
        case .content(let view):
            // Arc converts into the parent's full-size content view; window
            // coordinates are the same space.
            let rect = view.convert(view.bounds, to: nil)
            x = rect.maxX - size.width - 40
            top = rect.maxY
        case nil:
            x = parent.frame.width - size.width - 40
            top = parent.frame.height
        }
        setFrameOrigin(parent.convertPoint(toScreen: NSPoint(x: x, y: top - size.height - 10)))
    }

    /// Arc's ⌘W (`closeCurrentItem:`) closes the popup, not the page behind it.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let app = NSApp.delegate as? AppDelegate, let action = app.bindings.action(for: event),
           ["closeTab", "closeWindow"].contains(action.id) {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func windowWillClose(_ notification: Notification) {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        parent?.removeChildWindow(self)
        if !closedByEngine { CrackCEFRuntime.closeExtensionPopup(popupID) }
        onClose?()
        onClose = nil
    }
}

extension MainWindowController: BrowserExtensionWindowAnchoring {
    /// With the sidebar URL bar showing (the sidebar is docked and the toolbar
    /// hidden), the sidebar width; else the focused content pane (here the
    /// focused pane card); else none.
    var browserExtensionWindowAnchor: BrowserExtensionWindowAnchor? {
        guard let shell else { return nil }
        if shell.sidebarVisible, !shell.floatingSidebar, !shell.contentFullscreen, !store.settings.showToolbar {
            return .sidebar(maxX: shell.sidebarWidth)
        }
        if let card = shell.focusedCard, card.window != nil { return .content(card) }
        return nil
    }
}
