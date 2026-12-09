import AppKit
import SwiftUI

/// Arc's ContextMenus.SpaceMenu is a context menu, independent from its style editor.
/// Keep native menu tracking, keyboard navigation and nested profile/export menus.
struct SpaceActionsButton: NSViewRepresentable {
    /// The delete confirmation sheet on the Space's window.
    @MainActor static func confirmDeletion(of space: Space, in window: NSWindow?, confirmed: @escaping () -> Void) {
        BrowserDialogPresenter.shared.present(.deleteSpace(named: space.title, appPicture: CrackDialogPictures.appMark),
                                              for: window) { response in
            if response == .primary { confirmed() }
        }
    }

    /// The same sheet for Crack's Foundation redo path, which must decide in the call.
    @MainActor static func confirmDeletionModally(of space: Space, in window: NSWindow?) -> Bool {
        BrowserDialogPresenter.shared.runModal(.deleteSpace(named: space.title, appPicture: CrackDialogPictures.appMark),
                                               for: window) == .primary
    }
    /// Crack-specific: the Dialogs sheet that confirms archiving a Space.
    @MainActor static func confirmArchive(of space: Space, in window: NSWindow?, confirmed: @escaping () -> Void) {
        BrowserDialogPresenter.shared.present(.archiveSpace(named: space.title, appPicture: CrackDialogPictures.appMark),
                                              for: window) { response in
            if response == .primary { confirmed() }
        }
    }

    enum MenuContext: Equatable {
        case standard
        case manageSpaceFooter
    }

    let spaceID: UUID
    var themeOnly = false
    var iconOnly = false
    var menuContext: MenuContext = .standard
    @Environment(\.sidebarActions) private var sidebarActions
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var sidebarUI: SidebarUIState?

    func makeCoordinator() -> Coordinator { Coordinator(store: store, spaceID: spaceID) }

    func makeNSView(context: Context) -> NSButton {
        let button = SpaceActionNativeButton(image: NSImage(), target: context.coordinator, action: #selector(Coordinator.clicked(_:)))
        button.isBordered = false
        button.wantsLayer = true
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.bezelStyle = .inline
        button.setButtonType(.momentaryChange)
        button.refusesFirstResponder = true
        button.focusRingType = .none
        updateNSView(button, context: context)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.spaceID = spaceID
        context.coordinator.themeOnly = themeOnly
        context.coordinator.iconOnly = iconOnly
        context.coordinator.menuContext = menuContext
        context.coordinator.manageSpaces = sidebarActions.showArchive
        context.coordinator.sidebarUI = sidebarUI
        let space = store.spaces[spaceID]
        (button as? SpaceActionNativeButton)?.usesFooterHover = !iconOnly && !themeOnly
        // Native template painting supplies the footer state/appearance color.
        // The icon target shares SidebarSectionHeaderView's semantic foreground.
        button.contentTintColor = iconOnly ? space.map { NSColor($0.theme.palette.controlForegroundTertiary) } : nil
        if iconOnly, let space {
            // A missing Arc Space icon stays empty. Manage Spaces reveals its
            // dashed editing target rather than inventing a circle glyph.
            button.image = CrackIconResources.nsImage(for: space.displayIcon, size: 16)
        } else if themeOnly {
            button.image = NSImage(systemSymbolName: "paintbrush.pointed.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .medium))
                ?? CrackIconResources.glyph(0xe95b, font: "icomoon", size: 16)
        } else {
            button.image = CrackIconResources.glyph(0xe9a4, font: "icomoon", size: 16)
        }
        button.setArcTooltip(iconOnly ? "Change Space Icon…" : themeOnly ? "Edit Theme Color…" : "Space Actions")
        button.setAccessibilityLabel(iconOnly ? "Change Space Icon" : themeOnly ? "Edit Theme Color" : "Space Actions for \(space?.title ?? "Space")")
        button.setAccessibilityIdentifier("crack-space-\(iconOnly ? "icon" : themeOnly ? "theme" : "menu")-\(spaceID.uuidString)")
    }

    @MainActor final class Coordinator: NSObject {
        let store: SidebarStore
        var spaceID: UUID
        var themeOnly = false
        var iconOnly = false
        var menuContext: MenuContext = .standard
        var manageSpaces: (() -> Void)?
        /// The window's sidebar state, for the new folder's delayed rename.
        weak var sidebarUI: SidebarUIState?
        private weak var anchor: NSView?
        /// The browser window that owns the menu's anchor. A floating sidebar or
        /// other child panel hands the sheet to its top-level parent.
        private var dialogWindow: NSWindow? {
            var window = anchor?.window
            while let parent = window?.parent { window = parent }
            return window
        }
        private var actions: [Int: () -> Void] = [:]

        init(store: SidebarStore, spaceID: UUID) { self.store = store; self.spaceID = spaceID }

        @objc func clicked(_ sender: NSButton) {
            anchor = sender
            if themeOnly { showTheme(); return }
            if iconOnly { showIcon(); return }
            if menuContext == .manageSpaceFooter {
                // SpaceManagementCollectionViewItem's More callback requires
                // the current event and uses AppKit's context-menu placement.
                guard let event = NSApp.currentEvent else { return }
                showMenu(from: sender, event: event)
            } else {
                showMenu(from: sender)
            }
        }

        func showMenu(from sender: NSView, event: NSEvent? = nil) {
            guard let menu = makeMenu(from: sender) else { return }
            if let event { NSMenu.popUpContextMenu(menu, with: event, for: sender) }
            else { menu.popUp(positioning: nil, at: NSPoint(x: sender.bounds.maxX, y: sender.bounds.maxY), in: sender) }
        }

        func makeMenu(from sender: NSView) -> NSMenu? {
            anchor = sender
            guard let space = store.spaces[spaceID] else { return nil }
            actions.removeAll()
            let menu = NSMenu()
            menu.autoenablesItems = false
            add("Change Space Icon…", to: menu) { [weak self] in self?.showIcon() }
            add("Rename Space…", to: menu) { [weak self] in self?.rename() }
            add("Edit Theme Color…", to: menu) { [weak self] in self?.showTheme() }
            let profiles = NSMenu()
            // SpaceMenu's context2 submenu uses the same native display-name
            // String.< ordering as the standalone profile capsule.
            for profile in store.orderedProfiles.sorted(by: { $0.name < $1.name }) {
                let item = add(profile.name, to: profiles) { [weak self] in
                    guard let self else { return }
                    self.store.assignProfile(profile.id, toSpace: self.spaceID)
                }
                item.state = profile.id == space.profileID ? .on : .off
            }
            profiles.addItem(.separator())
            add("New Profile…", to: profiles) { [weak self] in self?.newProfile() }
            let profileItem = NSMenuItem(title: "Set Profile", action: nil, keyEquivalent: "")
            profileItem.submenu = profiles; menu.addItem(profileItem)
            menu.addItem(.separator())
            add("New Folder", to: menu) { [weak self] in
                guard let self, let space = self.store.spaces[self.spaceID] else { return }
                // The Space menu's New Folder inserts an untitled folder at the end of that
                // Space's Pinned container, then scrolls to it and edits it.
                let folder = self.store.createFolder(named: nil, in: space.pinnedContainerID)
                if let ui = self.sidebarUI {
                    ui.revealNewFolderForRename(folder.id, in: self.store, window: self.anchor?.window)
                } else {
                    self.store.scrollToHighlightedSidebarItem(folder.id)
                }
            }
            menu.addItem(.separator())
            let destinations = NSMenu()
            for destination in store.orderedSpaces {
                let item = add(destination.title, to: destinations) { [weak self] in self?.export(to: destination.id) }
                item.isEnabled = destination.id != space.id
            }
            let exportItem = NSMenuItem(title: "Export “\(space.title)” into Folder", action: nil, keyEquivalent: "")
            exportItem.submenu = destinations; menu.addItem(exportItem)
            menu.addItem(.separator())
            if menuContext != .manageSpaceFooter, let manageSpaces {
                add("Manage Spaces…", to: menu, action: manageSpaces)
                menu.addItem(.separator())
            }
            // Crack-specific; wherever a Space can be deleted it can be archived.
            let archiving = add("Archive Space…", to: menu) { [weak self] in self?.archiveSpace() }
            archiving.isEnabled = store.canArchiveSpace(space.id)
            let deletion = add("Delete Space…", to: menu) { [weak self] in self?.deleteSpace() }
            deletion.isEnabled = store.spaceOrder.count > 1
            return menu
        }

        @discardableResult private func add(_ title: String, to menu: NSMenu, action: @escaping () -> Void) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: "")
            item.tag = actions.count; item.target = self
            actions[item.tag] = action; menu.addItem(item)
            return item
        }

        @objc private func run(_ item: NSMenuItem) {
            let action = actions[item.tag]
            // Present after native menu tracking finishes, so the menu cannot steal focus.
            DispatchQueue.main.async { action?() }
        }

        func showTheme(from view: NSView? = nil) {
            if let view { anchor = view }
            guard let anchor, store.spaces[spaceID] != nil else { return }
            SpaceThemePopover.shared.show(spaceID: spaceID, store: store, from: anchor)
        }

        func showIcon(from view: NSView? = nil, rect: NSRect? = nil) {
            if let view { anchor = view }
            guard let anchor, let space = store.spaces[spaceID] else { return }
            SidebarIconPopover.shared.show(kind: .space, selection: space.displayIcon, from: anchor, rect: rect) { [weak self] icon in
                guard let self, var space = self.store.spaces[self.spaceID] else { return }
                space.setIcon(icon); self.store.updateSpace(space)
            }
        }

        /// A text input sheet. Rename trims whitespace and newlines and stores no
        /// title when nothing is left; Crack's untitled Space is "".
        private func rename() {
            guard let space = store.spaces[spaceID] else { return }
            var token: BrowserDialogToken?
            token = BrowserDialogPresenter.shared.present(.renameSpace(named: space.title), for: dialogWindow) {
                [weak self] response in
                defer { token = nil }
                guard response == .primary, let self, let text = token?.text,
                      var current = self.store.spaces[self.spaceID] else { return }
                current.title = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.store.updateSpace(current)
            }
        }

        /// The two-step Create Profile sheet with this Space preselected; the created
        /// Profile is assigned to the Spaces chosen in it.
        private func newProfile() {
            ProfileCreationSheet.present(on: dialogWindow, store: store, behavior: .createAndSelect,
                                         selectedSpaces: [spaceID]) { _, _ in }
        }

        private func deleteSpace() {
            guard let space = store.spaces[spaceID], store.spaceOrder.count > 1 else { return }
            guard store.spaceDeletionRequiresConfirmation(space.id) else { store.deleteSpace(space.id); return }
            SpaceActionsButton.confirmDeletion(of: space, in: dialogWindow) { [weak self] in
                guard let self, self.store.spaces[space.id] != nil, self.store.spaceOrder.count > 1 else { return }
                self.store.deleteSpace(space.id)
            }
        }

        private func archiveSpace() {
            guard let space = store.spaces[spaceID], store.canArchiveSpace(space.id) else { return }
            SpaceActionsButton.confirmArchive(of: space, in: dialogWindow) { [weak self] in
                guard let self, self.store.canArchiveSpace(space.id) else { return }
                self.store.archiveSpace(space.id)
            }
        }

        private func export(to destinationID: UUID) {
            guard let source = store.spaces[spaceID], let destination = store.spaces[destinationID], source.id != destination.id else { return }
            let alert = NSAlert(); alert.messageText = "Turn “\(source.title)” into a folder?"
            alert.informativeText = "Move its pinned and open tabs into a folder in “\(destination.title)”, then remove the empty Space. Shared Favorites stay with the original Profile."
                + (source.profileID == destination.profileID ? "" : " These tabs will use the destination Space’s Profile and website logins.")
            alert.addButton(withTitle: "Move into Folder"); alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn { store.turnSpaceIntoFolder(source.id, destination: destination.id) }
        }
    }
}

private final class SpaceActionNativeButton: NSButton {
    var usesFooterHover = false { didSet { needsDisplay = true } }
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    override var wantsUpdateLayer: Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: NSTrackingArea.Options(rawValue: 0x223), owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func updateLayer() {
        super.updateLayer()
        guard usesFooterHover else { return }
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let bundle = Bundle(url: CrackIconResources.root.appendingPathComponent("ARCUI_ARCUI.bundle"))
            let fill = NSColor(named: "GrayA4", bundle: bundle) ?? .clear
            layer?.backgroundColor = (hovered && isEnabled ? fill : .clear).cgColor
        }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}
