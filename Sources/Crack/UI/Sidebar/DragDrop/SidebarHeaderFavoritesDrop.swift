import AppKit
import SwiftUI

/// Header proximity is independent of item eligibility. It may show the empty
/// guide for a folder even though the Favorite validator rejects that payload.
struct SidebarHeaderFavoritesNearState: Equatable {
    let ownerID: UUID
    let session: SidebarFavoritesDragSessionID
    let spaceID: UUID
    let containerID: UUID

    func matches(spaceID: UUID, containerID: UUID) -> Bool {
        self.spaceID == spaceID && self.containerID == containerID
    }
}

/// A profile-shared tray can change its current Space without replacing its
/// hosting view. Resolve only the exact current Space/container, never a nearby
/// or former page. All entries are weak to avoid a UI/view/configuration cycle.
@MainActor
final class SidebarFavoritesDestinationRegistry {
    private final class Entry {
        weak var view: SidebarFavoritesDropView?
        let containerID: UUID
        init(_ view: SidebarFavoritesDropView, containerID: UUID) {
            self.view = view
            self.containerID = containerID
        }
    }
    private final class HeaderEntry {
        weak var view: SidebarHeaderFavoritesDropView?
        init(_ view: SidebarHeaderFavoritesDropView) { self.view = view }
    }
    private var destinations: [UUID: Entry] = [:]
    private var headers: [ObjectIdentifier: HeaderEntry] = [:]

    func register(_ view: SidebarFavoritesDropView, spaceID: UUID, containerID: UUID) {
        destinations = destinations.filter { $0.value.view != nil && $0.value.view !== view }
        destinations[spaceID] = Entry(view, containerID: containerID)
    }

    func unregister(_ view: SidebarFavoritesDropView) {
        destinations = destinations.filter { $0.value.view != nil && $0.value.view !== view }
    }

    func destination(spaceID: UUID, containerID: UUID) -> SidebarFavoritesDropView? {
        guard let entry = destinations[spaceID] else { return nil }
        guard let view = entry.view else { destinations[spaceID] = nil; return nil }
        guard entry.containerID == containerID,
              let config = view.configuration,
              config.space.id == spaceID, config.space.favoritesContainerID == containerID else { return nil }
        return view
    }

    func registerHeader(_ view: SidebarHeaderFavoritesDropView) {
        headers = headers.filter { $0.value.view != nil }
        headers[ObjectIdentifier(view)] = HeaderEntry(view)
    }

    func unregisterHeader(_ view: SidebarHeaderFavoritesDropView) {
        headers[ObjectIdentifier(view)] = nil
    }

    /// Source cleanup is a fallback when AppKit omits a destination-ended
    /// callback, including a release outside every registered destination.
    func sourceDragEnded() {
        let views = headers.values.compactMap(\.view)
        headers = headers.filter { $0.value.view != nil }
        for view in views { view.sourceDragEnded() }
    }
}

/// Geometry and z-order belong to the native header's background container.
/// This adapter never adds another target model, image owner, or drop commit.
struct SidebarHeaderFavoritesDropSurface: NSViewRepresentable {
    let store: SidebarStore
    let ui: SidebarUIState

    func makeNSView(context: Context) -> SidebarHeaderFavoritesDropView {
        let view = SidebarHeaderFavoritesDropView()
        view.configuration = self
        return view
    }

    func updateNSView(_ view: SidebarHeaderFavoritesDropView, context: Context) {
        view.configuration = self
    }

    static func dismantleNSView(_ view: SidebarHeaderFavoritesDropView, coordinator: ()) {
        view.invalidateDestination()
    }
}

@MainActor
final class SidebarHeaderFavoritesDropView: NSView {
    var configuration: SidebarHeaderFavoritesDropSurface? {
        willSet {
            if let old = configuration,
               newValue?.ui !== old.ui || newValue?.store !== old.store {
                finishSession(cancelForwardedPreview: true)
                old.ui.favoriteDestinations.unregisterHeader(self)
            }
        }
        didSet { configuration?.ui.favoriteDestinations.registerHeader(self) }
    }
    private let ownershipID = UUID()
    private var activeSession: SidebarFavoritesDragSessionID?
    private var activeSpaceID: UUID?
    private var activeContainerID: UUID?
    private weak var activeUI: SidebarUIState?
    private weak var activeDestination: SidebarFavoritesDropView?
    private weak var lastDraggingInfo: NSDraggingInfo?
    private var forwardingHover = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([SidebarExternalDrop.internalType])
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard !isHiddenOrHasHiddenAncestor, bounds.contains(local), visibleRect.contains(local),
              NSEvent.pressedMouseButtons & 1 != 0,
              NSPasteboard(name: .drag).availableType(from: [SidebarExternalDrop.internalType]) != nil else { return nil }
        switch NSApp.currentEvent?.type {
        case .leftMouseDown, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
             .otherMouseDown, .otherMouseUp, .otherMouseDragged, .mouseMoved,
             .mouseEntered, .mouseExited, .cursorUpdate: return nil
        default: return self
        }
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        if newSuperview == nil { invalidateDestination() }
        super.viewWillMove(toSuperview: newSuperview)
    }

    private func isCompleted(_ key: SidebarFavoritesDragSessionID, ui: SidebarUIState) -> Bool {
        ui.completedInternalSidebarDrop?.isSameDrag(as: key) == true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let c = configuration else { return [] }
        let key = SidebarFavoritesDragSessionID(sender)
        guard !isCompleted(key, ui: c.ui) else { sender.animatesToDestination = false; return [] }
        guard sender.draggingPasteboard.availableType(from: [SidebarExternalDrop.internalType]) != nil,
              !c.store.orderedSpaces.isEmpty, let space = c.store.space(c.store.focusedSpaceID) else { return [] }
        if activeSession != key || activeSpaceID != space.id || activeContainerID != space.favoritesContainerID {
            finishSession(cancelForwardedPreview: true)
        }
        activeSession = key
        activeSpaceID = space.id
        activeContainerID = space.favoritesContainerID
        activeUI = c.ui
        lastDraggingInfo = sender
        forwardingHover = true
        c.ui.headerFavoritesNear = SidebarHeaderFavoritesNearState(ownerID: ownershipID, session: key,
            spaceID: space.id, containerID: space.favoritesContainerID)
        if let destination = currentDestination(sender) { _ = destination.draggingUpdated(sender) }
        // Native header entry does not use the Favorite eligibility result.
        return sender.draggingSourceOperationMask
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let destination = currentDestination(sender) else { sender.animatesToDestination = false; return [] }
        forwardingHover = true
        return destination.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        currentDestination(sender)?.prepareForDragOperation(sender) == true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        currentDestination(sender)?.performDragOperation(sender) == true
    }

    /// The native header has no exited near=false handler. Crack restores a
    /// borrowed image/preview here but leaves proximity until the session ends.
    override func draggingExited(_ sender: NSDraggingInfo?) {
        guard let sender, ownsSession(sender) else { return }
        activeDestination?.draggingExited(sender)
        forwardingHover = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        guard ownsSession(sender) else { return }
        activeDestination?.draggingEnded(sender)
        finishSession(cancelForwardedPreview: false)
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        guard let sender, ownsSession(sender) else { return }
        activeDestination?.concludeDragOperation(sender)
    }

    private func ownsSession(_ sender: NSDraggingInfo) -> Bool {
        activeSession?.isSameDrag(as: SidebarFavoritesDragSessionID(sender)) == true
    }

    /// Forward explicitly even while the exact Favorite endpoint has zero
    /// physical height. Its existing update/commit pipeline resolves the same
    /// sender's window point and all model/session guards; no fake local event.
    private func currentDestination(_ sender: NSDraggingInfo) -> SidebarFavoritesDropView? {
        guard let c = configuration, let session = activeSession, ownsSession(sender),
              !isCompleted(SidebarFavoritesDragSessionID(sender), ui: c.ui),
              let spaceID = activeSpaceID, let containerID = activeContainerID,
              !c.store.orderedSpaces.isEmpty,
              c.store.focusedSpaceID == spaceID,
              let space = c.store.space(spaceID), space.favoritesContainerID == containerID else { return nil }
        lastDraggingInfo = sender
        guard let destination = c.ui.favoriteDestinations.destination(spaceID: spaceID, containerID: containerID) else { return nil }
        if activeDestination !== destination {
            if forwardingHover { activeDestination?.cancelForwardedHeaderSession(session) }
            activeDestination = destination
        }
        return destination
    }

    private func finishSession(cancelForwardedPreview: Bool) {
        if cancelForwardedPreview, forwardingHover, let activeSession {
            activeDestination?.cancelForwardedHeaderSession(activeSession)
        }
        if let ui = activeUI, let state = ui.headerFavoritesNear, state.ownerID == ownershipID,
           activeSession?.isSameDrag(as: state.session) == true { ui.headerFavoritesNear = nil }
        activeSession = nil
        activeSpaceID = nil
        activeContainerID = nil
        activeUI = nil
        activeDestination = nil
        lastDraggingInfo = nil
        forwardingHover = false
    }

    func sourceDragEnded() {
        guard activeSession != nil else { return }
        if let info = lastDraggingInfo { activeDestination?.draggingEnded(info) }
        else if let activeSession { activeDestination?.cancelForwardedHeaderSession(activeSession) }
        finishSession(cancelForwardedPreview: false)
    }

    func invalidateDestination() {
        finishSession(cancelForwardedPreview: true)
        configuration?.ui.favoriteDestinations.unregisterHeader(self)
        configuration = nil
    }
}
