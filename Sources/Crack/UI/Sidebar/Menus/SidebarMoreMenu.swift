import AppKit

/// The items of the narrow sidebar header's More menu: the reload commands the
/// header no longer shows, then Toggle Sidebar.
enum SidebarMoreMenuItemType: Equatable, CaseIterable {
    case reload, forceReload, clearCookies, toggleSidebar

    var title: String {
        switch self {
        case .reload: "Reload"
        case .forceReload: "Force Reload"
        case .clearCookies: "Clear Cookies"
        case .toggleSidebar: "Toggle Sidebar"
        }
    }

    /// The Crack command each item performs, also used for its enabled state.
    var commandID: String {
        switch self {
        case .reload: "reload"
        case .forceReload: "hardReload"
        case .clearCookies: "clearCookies"
        case .toggleSidebar: "toggleSidebar"
        }
    }

    /// The key binding shown as the subtitle. Clear Cookies has none.
    var shortcutID: String? { self == .clearCookies ? nil : commandID }

    /// The menu image, a template from Arc's application asset catalog.
    var imageName: String {
        switch self {
        case .reload: "icon-browser-navigation-reload"
        case .forceReload: "icon-browser-navigation-force-reload"
        case .clearCookies: "icon-browser-navigation-clear-cookies"
        case .toggleSidebar: "icon-browser-navigation-sidebar"
        }
    }
}

enum SidebarMoreMenu {
    /// The menu opens below the More button, 200 pt wide and centred on it.
    static let width: CGFloat = 200

    static var configuration: CrackArcMenuConfiguration {
        var configuration = CrackArcMenuConfiguration(width: width)
        configuration.location = .below
        return configuration
    }

    /// Reload, then Force Reload and Clear Cookies in Developer Mode, then
    /// Toggle Sidebar. Arc leaves the reload items out when the header has no
    /// reload control at all; Crack's header always has one, disabled while
    /// there is no page to reload.
    static func itemTypes(developerMode: Bool) -> [SidebarMoreMenuItemType] {
        developerMode ? [.reload, .forceReload, .clearCookies, .toggleSidebar] : [.reload, .toggleSidebar]
    }

    /// The shortcut text with kerning 2, as in the plus menu.
    static func shortcutSubtitle(keyEquivalent: String, modifiers: NSEvent.ModifierFlags) -> NSAttributedString? {
        guard let text = SidebarPlusMenu.shortcutText(keyEquivalent: keyEquivalent, modifiers: modifiers) else { return nil }
        return NSAttributedString(string: text, attributes: [.kern: 2.0])
    }
}
