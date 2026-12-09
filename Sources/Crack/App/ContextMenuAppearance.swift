import AppKit

/// Gives native context and pop-up menus the browser window's appearance.
/// AppKit would otherwise use the appearance of the view a menu opens from,
/// which inside a browser window is the sidebar's: light or dark by the
/// Space's own colors rather than by the application's appearance.
/// The menu bar is left alone.
@MainActor
final class ContextMenuAppearance {
    private var observer: NSObjectProtocol?

    /// `resolve` receives the key (or main) window when a menu starts tracking.
    init(resolve: @escaping @MainActor (NSWindow?) -> NSAppearance) {
        observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                          object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu, Self.isContextMenu(menu, mainMenu: NSApp.mainMenu) else { return }
                let appearance = resolve(NSApp.keyWindow ?? NSApp.mainWindow)
                if menu.appearance?.name != appearance.name { menu.appearance = appearance }
            }
        }
    }

    /// Tracking notifications carry the root menu: the menu bar itself, or
    /// the top menu of a context or pop-up menu.
    nonisolated static func isContextMenu(_ menu: NSMenu, mainMenu: NSMenu?) -> Bool {
        menu !== mainMenu && menu.supermenu == nil
    }
}
