import AppKit

extension MainWindowController {
    /// MainWindowController focuses and synchronizes the addressed pane first.
    func performDeveloperToolbarAction(_ action: String) {
        if !["focusPane", "focusPage"].contains(action) {
            guard contentCommandState().canOperatePage else { return }
        }
        switch action {
        case "focusPane": break // pane selection is resolved before dispatch
        case "focusPage": focusVisiblePageIfBrowsing()
        case "copyURL": app.perform("copyURL")
        case "siteSettings": showSiteControlCenter()
        case "toggleConsole": currentBrowser?.toggleDevToolsPanel("console")
        case "toggleNetwork": currentBrowser?.toggleDevToolsPanel("network")
        case "inspectElement": currentBrowser?.toggleInspectElement()
        case "extensions":
            showDeveloperExtensionsPopover()
        case "splitView": showDeveloperSplitMenu()
        case "capture": showPageCapture()
        case "captureWindow": showPortraitCapture()
        default:
            if action.hasPrefix("extension:") {
                runExtensionAction(String(action.dropFirst("extension:".count)))
            }
        }
    }

    /// Arc's ContentPanel URL is focused while its window's first responder is
    /// the field or its field editor; clicking the page moves that window's
    /// first responder to the web contents view. Crack's page is a child
    /// window, so the field must resign when a page window of this browser
    /// window becomes key (CEF transport adaptation).
    func resignDeveloperURLFieldIfPageBecameKey(_ target: NSWindow) {
        guard let window, target.parent === window,
              browsers.runtimes.values.contains(where: { $0.hostWindow === target }),
              let responder = window.firstResponder as? NSView else { return }
        let owner = (responder as? NSTextView).flatMap { $0.delegate as? NSView } ?? responder
        guard owner is DeveloperToolbarTextField
                || sequence(first: owner, next: { $0.superview }).contains(where: { $0 is DeveloperToolbarTextField })
        else { return }
        window.makeFirstResponder(nil)
    }
}
