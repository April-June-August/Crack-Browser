import AppKit
import Observation
import SwiftUI

/// Shows a Space's theme editor the way Arc does: in a transient system
/// popover without an arrow, beside the sidebar and level with the pointer.
/// The popover's own open and close animations are the editor's.
@MainActor
final class SpaceThemePopover: NSObject, NSPopoverDelegate {
    static let shared = SpaceThemePopover()

    private var popover: NSPopover?
    private var keyMonitor: Any?
    private var windowObserver: NSObjectProtocol?
    private weak var store: SidebarStore?
    private var spaceID: UUID?
    private var focusedAtPresentation: UUID?
    /// Invalidates the observation of an earlier presentation.
    private var presentation = 0

    var isShown: Bool { popover != nil }

    func show(spaceID: UUID, store: SidebarStore, from anchor: NSView) {
        dismiss()
        guard let window = anchor.window, store.spaces[spaceID] != nil else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        Self.hideAnchor(of: popover)
        let size = NSSize(width: SpaceThemeEditorView.size.width, height: SpaceThemeEditorView.size.height)
        let controller = SpaceThemePopoverController(
            rootView: AnyView(SpaceThemePopoverContent(spaceID: spaceID).environment(store).focusEffectDisabled()))
        controller.sizingOptions = []
        controller.windowUndoManager = store.undoManager
        controller.view.setFrameSize(size)
        controller.view.setAccessibilityIdentifier("crack-space-popover")
        popover.contentViewController = controller
        popover.contentSize = size
        self.popover = popover
        self.store = store
        self.spaceID = spaceID
        focusedAtPresentation = store.focusedSpaceID
        presentation &+= 1
        applyAppearance()

        if let sidebar = Self.sidebarView(containing: anchor) {
            let pointer = sidebar.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            popover.show(relativeTo: SpaceThemePopoverPolicy.anchorRect(pointerY: pointer.y, in: sidebar.frame.size),
                         of: sidebar, preferredEdge: .maxX)
        } else {
            // Crack-specific: an entry point outside the sidebar anchors to its own control.
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxX)
        }
        controller.view.window?.makeKey()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, let self, self.isShown else { return event }
            self.dismiss()
            return nil
        }
        windowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        track(presentation)
    }

    func dismiss() {
        guard let popover else { return }
        forget()
        popover.close()
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        forget()
    }

    private func forget() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
        keyMonitor = nil
        windowObserver = nil
        popover = nil
        store = nil
        spaceID = nil
        focusedAtPresentation = nil
        presentation &+= 1
    }

    /// Follows the Space the window focuses, the edited Space and the
    /// application's appearance for as long as this presentation is up.
    private func track(_ presentation: Int) {
        withObservationTracking {
            _ = store?.focusedSpaceID
            _ = spaceID.flatMap { store?.spaces[$0] }
            _ = ApplicationAppearanceInvalidation.shared.revision
        } onChange: { [weak self] in
            Task { @MainActor in self?.refresh(presentation) }
        }
    }

    private func refresh(_ presentation: Int) {
        guard presentation == self.presentation, popover != nil,
              let store, let spaceID, let focusedAtPresentation else { return }
        if SpaceThemePopoverPolicy.shouldDismiss(focusedAtPresentation: focusedAtPresentation,
                                                 focusedNow: store.focusedSpaceID,
                                                 spaceExists: store.spaces[spaceID] != nil) {
            dismiss()
            return
        }
        applyAppearance()
        track(presentation)
    }

    /// The popover takes the browser window's appearance, which follows the
    /// application and the system. Left alone it would take the sidebar's,
    /// which follows the Space's colors.
    private func applyAppearance() {
        guard let popover, let store, let spaceID, let theme = store.spaces[spaceID]?.theme else { return }
        let appearance = theme.libraryWindowAppearance(in: NSApp.effectiveAppearance)
        if popover.appearance?.name != appearance.name { popover.appearance = appearance }
    }

    /// Hides the popover's arrow when AppKit offers that.
    private static func hideAnchor(of popover: NSPopover) {
        let key = "shouldHideAnchor"
        if popover.responds(to: NSSelectorFromString(key)) { popover.setValue(true, forKeyPath: key) }
    }

    private static func sidebarView(containing view: NSView) -> NSView? {
        var current: NSView? = view
        while let candidate = current {
            if candidate is SidebarHostingView { return candidate }
            current = candidate.superview
        }
        return nil
    }
}

/// The popover's window has an undo manager of its own, so Undo and Redo are
/// answered here with the browser window's.
private final class SpaceThemePopoverController: NSHostingController<AnyView>, NSMenuItemValidation {
    var windowUndoManager: UndoManager?
    override var undoManager: UndoManager? { windowUndoManager ?? super.undoManager }

    @objc func undo(_ sender: Any?) { windowUndoManager?.undo() }
    @objc func redo(_ sender: Any?) { windowUndoManager?.redo() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let manager = windowUndoManager else { return false }
        if item.action == #selector(undo(_:)) {
            item.title = manager.undoMenuItemTitle
            return manager.canUndo
        }
        if item.action == #selector(redo(_:)) {
            item.title = manager.redoMenuItemTitle
            return manager.canRedo
        }
        return true
    }
}

private struct SpaceThemePopoverContent: View {
    let spaceID: UUID
    @Environment(SidebarStore.self) private var store
    var body: some View {
        if let space = store.spaces[spaceID] {
            // The editor takes the browser window's appearance, which follows
            // the application and the system, not this Space's own colors.
            SpaceThemeEditorView(theme: Binding(get: { store.spaces[spaceID]?.theme ?? space.theme }, set: { theme in
                guard var current = store.spaces[spaceID] else { return }
                current.theme = theme
                store.withoutUndoRegistration { store.updateSpace(current) }
            }), registerUndo: { previous in
                store.registerSpaceThemeUndo(spaceID: spaceID, previousTheme: previous)
            }).modifier(ThemeWindowColorScheme(theme: space.theme))
        }
    }
}
