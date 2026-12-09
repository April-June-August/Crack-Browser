import AppKit

/// Crack's counterpart of Arc's PiP context menu. The menu is the overlay root
/// view's menu, as Arc assigns it to the PiP content view, so AppKit presents
/// it for the view's context-menu events. Items are rebuilt from the bound
/// source on every open (`menuNeedsUpdate:`).
///
/// Crack adaptation: an item enables only when it has an effective operation.
/// Arc leaves "Open automatically" enabled with an empty callback; here it is
/// disabled, keeping Arc's checkmark.
@MainActor
final class PictureInPictureContextMenu: NSObject, NSMenuDelegate {
    struct Source {
        var playback: PictureInPicturePlaybackSnapshot
        var actions: PictureInPictureActions?
    }

    let menu = NSMenu()
    /// Arc's `menuDidClose:` defers to the main queue.
    var onClose: (() -> Void)?
    private let source: () -> Source?

    init(source: @escaping () -> Source?) {
        self.source = source
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let source = source() else { return }
        let actions = source.actions.flatMap { $0.isSourceValid() ? $0 : nil }
        let url = source.playback.sourceURL.flatMap(URL.init(string:))
        for item in PictureInPictureMenuModel.items(sourceURL: url, isMuted: source.playback.isMuted) {
            menu.addItem(Self.menuItem(item, url: url, actions: actions))
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        DispatchQueue.main.async { [weak self] in self?.onClose?() }
    }

    private static func menuItem(_ item: PictureInPictureMenuItem, url: URL?,
                                 actions: PictureInPictureActions?) -> NSMenuItem {
        switch item {
        case .sourceHeader(let title):
            let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            header.isEnabled = false
            return header
        case .openAutomatically:
            let open = PictureInPictureMenuCallbackItem(title: "Open automatically", callback: nil)
            open.state = .on
            return open
        case .turnOff:
            return PictureInPictureMenuCallbackItem(title: "Turn off", callback: actions?.turnOffAutomatic)
        case .separator:
            return .separator()
        case .copyURL:
            return PictureInPictureMenuCallbackItem(title: "Copy URL", callback: url.map { url in
                {
                    let pasteboard = NSPasteboard.general
                    pasteboard.declareTypes([.URL, .string], owner: nil)
                    (url as NSURL).write(to: pasteboard)
                    pasteboard.setString(url.absoluteString, forType: .string)
                }
            })
        case .mute(let isMuted):
            return PictureInPictureMenuCallbackItem(title: isMuted ? "Unmute" : "Mute", callback: actions?.toggleMute)
        }
    }
}

/// A menu item that performs its own callback.
final class PictureInPictureMenuCallbackItem: NSMenuItem {
    private let callback: (() -> Void)?

    init(title: String, callback: (() -> Void)?) {
        self.callback = callback
        super.init(title: title, action: #selector(invokeCallback(_:)), keyEquivalent: "")
        target = self
        isEnabled = callback != nil
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func invokeCallback(_ sender: Any?) { callback?() }
}
