import AppKit
import CrackCEF

/// Extension toolbar actions and their popups, as Arc runs them: the action
/// runs for the page like a click on its Chrome toolbar button (activeTab,
/// onClicked or its popup), and a popup's page is handed to Crack (engine
/// layer extension-popup) and shown in a BrowserExtensionWindow of the window
/// that shows the page.
/// Popups opened without Crack's buttons (an extension's shortcut,
/// chrome.action.openPopup()) arrive the same way.
@MainActor
final class ExtensionActions: NSObject, CrackExtensionPopupHost {
    static let shared = ExtensionActions()

    /// The window that owns a popup and its anchor: the one showing `browser`,
    /// else the frontmost main window.
    var ownerWindow: (CrackBrowser?) -> (window: NSWindow, anchor: BrowserExtensionWindowAnchoring?)? = { _ in nil }
    /// Keys the popup page left unhandled.
    var unhandledKey: (NSEvent) -> Bool = { _ in false }

    private var windows: [UInt64: BrowserExtensionWindow] = [:]

    var isAvailable: Bool { CrackCEFRuntime.hasExtensionPopupHosting() }

    /// Main thread, after Chromium is initialized.
    func install() {
        guard isAvailable else { return }
        CrackCEFRuntime.setExtensionPopupHost(self)
    }

    /// Runs the action on `browser`'s page. False when the engine, page or
    /// action is unavailable (the caller falls back).
    func run(_ extensionID: String, on browser: CrackBrowser) -> Bool {
        isAvailable && browser.runExtensionAction(extensionID)
    }

    // MARK: CrackExtensionPopupHost

    func extensionPopupOpened(_ popupID: UInt64, view: NSView, size: NSSize, browser: CrackBrowser?, extensionID: String) {
        guard let owner = ownerWindow(browser) else {
            CrackCEFRuntime.closeExtensionPopup(popupID)
            return
        }
        let parent = owner.window
        let window = BrowserExtensionWindow(popupID: popupID, view: view, size: size)
        window.anchorProvider = owner.anchor
        window.onClose = { [weak self] in self?.windows[popupID] = nil }
        windows[popupID] = window
        window.show(in: parent)
        _ = CrackCEFRuntime.focusExtensionPopup(popupID)
    }

    func extensionPopup(_ popupID: UInt64, didResize size: NSSize) {
        windows[popupID]?.pageDidResize(size)
    }

    func extensionPopupClosed(_ popupID: UInt64) {
        guard let window = windows.removeValue(forKey: popupID) else { return }
        window.closedByEngine = true
        window.close()
    }

    func extensionPopup(_ popupID: UInt64, handleUnhandledKeyEvent event: NSEvent) -> Bool {
        guard let window = windows[popupID] else { return false }
        if let app = NSApp.delegate as? AppDelegate, let action = app.bindings.action(for: event),
           ["closeTab", "closeWindow"].contains(action.id) {
            window.performClose(nil)
            return true
        }
        return unhandledKey(event)
    }
}
