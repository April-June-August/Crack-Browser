import AppKit

extension NSWindow {
    /// A Peek's Chromium window is a child of its panel, which is itself a
    /// child of the browser document. The activation boundary is the document.
    var acceptsFirstMouseWithinBrowserWindowFamily: Bool {
        guard NSApp.isActive, NSApp.modalWindow == nil,
              let key = NSApp.keyWindow, !key.isSheet, !isSheet else { return false }
        var root = self
        while let parent = root.parent { root = parent }
        guard root.attachedSheet == nil else { return false }
        var candidate: NSWindow? = key
        while let window = candidate {
            if window === root { return true }
            candidate = window.parent
        }
        return false
    }
}
