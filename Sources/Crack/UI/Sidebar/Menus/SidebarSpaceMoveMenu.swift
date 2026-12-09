import AppKit

@MainActor
enum SidebarSpaceMoveMenu {
    static func item(spaces: [Space], currentSpaceID: UUID?,
                     move: @escaping (UUID) -> Void,
                     moveToNewSpace: @escaping () -> Void) -> NSMenuItem {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for space in spaces {
            let item = SidebarContextMenuAction.item(space.title) { move(space.id) }
            item.image = image(for: space)
            item.state = space.id == currentSpaceID ? .on : .off
            submenu.addItem(item)
        }
        if !spaces.isEmpty { submenu.addItem(.separator()) }
        submenu.addItem(SidebarContextMenuAction.item("New Space…", moveToNewSpace))
        let item = NSMenuItem(title: "Move to", action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    static func image(for space: Space) -> NSImage? {
        // A Space's custom image and fallback icon both use the destination theme's
        // appearance-dependent maxContrastColor.
        let icon = space.displayIcon
        let customImage: NSImage?
        if case .emoji = icon {
            if let image = CrackIconResources.nsImage(for: icon, size: 12) { return image }
            customImage = nil
        } else {
            customImage = CrackIconResources.nsImage(for: icon, size: 14)
        }
        guard let image = customImage ?? CrackIconResources.image(named: "ellipse", size: 14) else { return nil }
        let tint = space.theme.nativeMaxContrastColor
        return NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            tint.setFill()
            rect.fill(using: .sourceIn)
            return true
        }
    }
}

/// Keep an action target alive until the menu finishes tracking.
@MainActor
final class SidebarContextMenuAction: NSObject {
    private let run: () -> Void

    private init(_ run: @escaping () -> Void) { self.run = run }

    static func item(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let target = SidebarContextMenuAction(run)
        let item = NSMenuItem(title: title, action: #selector(invoke(_:)), keyEquivalent: "")
        item.target = target
        item.representedObject = target
        return item
    }

    @objc private func invoke(_ sender: NSMenuItem) {
        let run = run
        DispatchQueue.main.async { run() }
    }
}
