import AppKit
import SwiftUI

/// Arc's SidebarView supplies a menu for its entire background. More specific
/// menus (tabs, folders, favorites and native controls) take precedence.
final class SidebarHostingView: NSHostingView<AnyView> {
    var spaceMenuProvider: (() -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        super.menu(for: event) ?? spaceMenuProvider?()
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menu(for: event) else {
            super.rightMouseDown(with: event)
            return
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event) }
        else { super.mouseDown(with: event) }
    }
}
