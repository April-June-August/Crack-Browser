import AppKit
import SwiftUI

/// Native-session identity survives a SwiftUI destination-view replacement.
struct SidebarFavoritesDragSessionID: Equatable {
    let sequence: Int
    let pasteboardName: String
    let changeCount: Int

    init(_ info: NSDraggingInfo) {
        sequence = info.draggingSequenceNumber
        pasteboardName = info.draggingPasteboard.name.rawValue
        changeCount = info.draggingPasteboard.changeCount
    }

    func isSameDrag(as other: Self) -> Bool {
        sequence == other.sequence && pasteboardName == other.pasteboardName
    }
}

/// Preview only. Model writes belong to SidebarStore.performSidebarDrag.
struct SidebarFavoritesDropState: Equatable {
    let ownerID: UUID
    let sequence: Int
    let spaceID: UUID
    let containerID: UUID
    let dropIndex: Int
    let sourceIDs: [UUID]
    let operation: SidebarDragOperation
    let sourceIsFavorites: Bool
}

/// All rectangles use the full collection's flipped, local point coordinates.
/// The renderer and native destination must use the same pure layout output.
struct SidebarFavoritesDropGeometry {
    var itemFrames: [UUID: CGRect] = [:]
    var dropTargets: [Int: CGRect] = [:]
    var dropGapFrame: CGRect?
    var endInsertionIndex: Int = 0
}

/// Native drag destination above the tile content. Ordinary clicks, hover and
/// context menus pass through to the existing SwiftUI/native source controls.
struct SidebarFavoritesDropSurface: NSViewRepresentable {
    let space: Space
    let store: SidebarStore
    let ui: SidebarUIState
    /// Read current model values inside this closure: it is also called
    /// synchronously after commit, before a SwiftUI view update is guaranteed.
    let geometry: (CGSize, SidebarFavoritesDropState?) -> SidebarFavoritesDropGeometry
    /// Render the actual stateful Favorite tile, at the requested gap size.
    let image: (UUID, CGSize) -> NSImage?
    func makeNSView(context: Context) -> SidebarFavoritesDropView {
        let view = SidebarFavoritesDropView()
        view.configuration = self
        return view
    }

    func updateNSView(_ view: SidebarFavoritesDropView, context: Context) {
        view.configuration = self
    }

    static func dismantleNSView(_ view: SidebarFavoritesDropView, coordinator: ()) {
        view.invalidateDestination()
    }
}

@MainActor
final class SidebarFavoritesDropView: NSView {
    var configuration: SidebarFavoritesDropSurface? {
        willSet {
            if let old = configuration {
                let sameContext = newValue.map {
                    $0.ui === old.ui && $0.store === old.store && $0.space.id == old.space.id
                        && $0.space.favoritesContainerID == old.space.favoritesContainerID
                        && $0.space.profileID == old.space.profileID
                } ?? false
                if !sameContext {
                    clearPreview(restoringImage: true, sender: lastDraggingInfo)
                    finishLanding()
                    old.ui.favoriteDestinations.unregister(self)
                }
            }
        }
        didSet {
            if let c = configuration {
                c.ui.favoriteDestinations.register(self, spaceID: c.space.id, containerID: c.space.favoritesContainerID)
            }
        }
    }
    private let ownershipID = UUID()
    private var activeSession: SidebarFavoritesDragSessionID?
    private weak var lastDraggingInfo: NSDraggingInfo?
    private var imageSession: SidebarFavoritesDragSessionID?
    private var imageSize: CGSize?
    private weak var landingUI: SidebarUIState?
    private var landingSequence: Int?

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
             .otherMouseDown, .otherMouseUp, .otherMouseDragged: return nil
        default: return self
        }
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        if newSuperview == nil { invalidateDestination() }
        super.viewWillMove(toSuperview: newSuperview)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }

    private func readIDs(_ sender: NSDraggingInfo, configuration: SidebarFavoritesDropSurface) -> [UUID]? {
        let payload = SidebarExternalDrop.read(sender.draggingPasteboard)
        guard !payload.isEmpty else { return nil }
        var ids: [UUID] = []
        for value in payload {
            guard case .item(let id) = value, configuration.store.item(id) != nil else { return nil }
            if !ids.contains(id) { ids.append(id) }
        }
        // Crack currently publishes the pressed row once; retain its existing
        // ordered multi-selection transport when the source is one of the picks.
        return ids.count == 1 ? configuration.ui.group(for: ids[0], in: configuration.store) : ids
    }

    /// Arc chooses a containing target nearest its rectangle center, with
    /// an explicit last-section/end fallback supplied by the layout producer.
    static func targetIndex(at point: CGPoint, geometry: SidebarFavoritesDropGeometry) -> Int {
        geometry.dropTargets.filter { $0.value.contains(point) }
            .min { lhs, rhs in
                let a = hypot(point.x - lhs.value.midX, point.y - lhs.value.midY)
                let b = hypot(point.x - rhs.value.midX, point.y - rhs.value.midY)
                return a < b
            }?.key ?? geometry.endInsertionIndex
    }

    /// Arc compares each source's resolved Profile with the tray's captured
    /// Profile. Crack's imported profile UUID is the corresponding model identity;
    /// unlike profileID(for:), this lookup must not substitute the focused profile
    /// when an original Space/container has disappeared.
    static func suppressesLandingAnimation(_ state: SidebarFavoritesDropState, store: SidebarStore) -> Bool {
        if state.operation == .copy { return true }
        guard !state.sourceIDs.isEmpty, let targetProfile = store.space(state.spaceID)?.profileID else { return true }
        for id in state.sourceIDs {
            guard let kind = store.rootContainer(of: id) else { return true }
            switch kind {
            case .favorites(let profileID):
                if profileID != targetProfile { return true }
            case .pinned(let spaceID), .today(let spaceID):
                guard store.space(spaceID)?.profileID == targetProfile else { return true }
            }
        }
        return false
    }

    private func update(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let c = configuration else { return reject(sender) }
        let key = SidebarFavoritesDragSessionID(sender)
        // A completed callback can arrive after a different session already
        // owns this view. Reject it without clearing the newer preview/image.
        if c.ui.completedInternalSidebarDrop?.isSameDrag(as: key) == true {
            sender.animatesToDestination = false
            return []
        }
        guard let currentSpace = c.store.space(c.space.id),
              currentSpace.favoritesContainerID == c.space.favoritesContainerID,
              currentSpace.profileID == c.space.profileID,
              let ids = readIDs(sender, configuration: c), !ids.isEmpty,
              let operation = c.store.sidebarDragOperation(for: ids, optionPressed: NSEvent.modifierFlags.contains(.option)) else {
            return reject(sender)
        }
        if let activeSession, activeSession.isSameDrag(as: key), activeSession != key { return reject(sender) }
        let nativeOperation: NSDragOperation = operation == .copy ? .copy : .move
        guard sender.draggingSourceOperationMask.contains(nativeOperation),
              c.store.canPerformSidebarDrag(ids, to: c.space.favoritesContainerID, index: nil, operation: operation) else {
            return reject(sender)
        }
        activeSession = key
        lastDraggingInfo = sender
        let localSource = c.ui.favoriteDraggingContainerID == c.space.favoritesContainerID
        let previous = c.ui.favoriteDrop?.ownerID == ownershipID ? c.ui.favoriteDrop : nil
        let preliminary = SidebarFavoritesDropState(ownerID: ownershipID, sequence: key.sequence,
            spaceID: c.space.id, containerID: c.space.favoritesContainerID,
            dropIndex: previous?.dropIndex ?? c.store.children(of: c.space.favoritesContainerID).count,
            sourceIDs: ids, operation: operation, sourceIsFavorites: localSource)
        let geometry = c.geometry(bounds.size, preliminary)
        let index = Self.targetIndex(at: convert(sender.draggingLocation, from: nil), geometry: geometry)
        guard c.store.canPerformSidebarDrag(ids, to: c.space.favoritesContainerID, index: index, operation: operation) else {
            return reject(sender)
        }
        let state = SidebarFavoritesDropState(ownerID: ownershipID, sequence: key.sequence,
            spaceID: c.space.id, containerID: c.space.favoritesContainerID, dropIndex: index,
            sourceIDs: ids, operation: operation, sourceIsFavorites: localSource)
        if c.ui.favoriteDrop != state { c.ui.favoriteDrop = state }
        sender.animatesToDestination = !Self.suppressesLandingAnimation(state, store: c.store)
        updateImage(sender, state: state, configuration: c)
        return nativeOperation
    }

    private func updateImage(_ sender: NSDraggingInfo, state: SidebarFavoritesDropState,
                             configuration c: SidebarFavoritesDropSurface) {
        guard !state.sourceIsFavorites else { return }
        let geometry = c.geometry(bounds.size, state)
        let size = geometry.dropGapFrame?.size ?? CGSize(width: 47, height: 47)
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        let key = SidebarFavoritesDragSessionID(sender)
        guard imageSession != key || imageSize != size || c.ui.dragImageOwner != ownershipID else { return }
        var changed = false
        sender.enumerateDraggingItems(options: [], for: self, classes: [NSPasteboardItem.self], searchOptions: [:]) { draggingItem, _, _ in
            guard let item = draggingItem.item as? NSPasteboardItem,
                  case .item(let id)? = SidebarExternalDrop.read(item), state.sourceIDs.contains(id),
                  let image = c.image(id, size) else { return }
            draggingItem.setDraggingFrame(NSRect(origin: draggingItem.draggingFrame.origin, size: size), contents: image)
            changed = true
        }
        if changed {
            c.ui.dragImageOwner = ownershipID
            imageSession = key
            imageSize = size
        }
    }

    private func reject(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.animatesToDestination = false
        clearPreview(restoringImage: true, sender: sender)
        return []
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { !update(sender).isEmpty }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard prepareForDragOperation(sender), let c = configuration,
              let state = c.ui.favoriteDrop, state.ownerID == ownershipID else { return false }
        let key = SidebarFavoritesDragSessionID(sender)
        let animate = sender.animatesToDestination
        // Native acceptance clears transient layout state before model mutation.
        clearPreview(restoringImage: false, sender: sender)
        let created = c.store.performSidebarDrag(state.sourceIDs, to: state.containerID,
                                                 index: state.dropIndex, operation: state.operation)
        guard !created.isEmpty else {
            restoreImage(sender, ui: c.ui)
            return false
        }
        c.ui.completedInternalSidebarDrop = key
        if animate, configuration != nil {
            finishLanding()
            landingUI = c.ui
            landingSequence = key.sequence
            c.ui.dragLandingOwner = ownershipID
            c.ui.dragLandingIDs.removeAll()
            let frames = c.geometry(bounds.size, nil).itemFrames
            let destinations = Dictionary(zip(state.sourceIDs, created), uniquingKeysWith: { first, _ in first })
            sender.enumerateDraggingItems(options: [], for: self, classes: [NSPasteboardItem.self], searchOptions: [:]) { draggingItem, _, _ in
                guard let item = draggingItem.item as? NSPasteboardItem,
                      case .item(let sourceID)? = SidebarExternalDrop.read(item),
                      let id = destinations[sourceID], let frame = frames[id],
                      !frame.isEmpty, frame.width.isFinite, frame.height.isFinite else { return }
                draggingItem.draggingFrame = frame
                c.ui.dragLandingIDs.insert(id)
            }
        }
        return true
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if let sender, let activeSession, sender.draggingSequenceNumber != activeSession.sequence { return }
        clearPreview(restoringImage: true, sender: sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        if let activeSession, sender.draggingSequenceNumber != activeSession.sequence { return }
        if let imageSession, !imageSession.isSameDrag(as: SidebarFavoritesDragSessionID(sender)) {
            finishLanding(sequence: sender.draggingSequenceNumber)
            return
        }
        let completed = configuration?.ui.completedInternalSidebarDrop?.isSameDrag(as: SidebarFavoritesDragSessionID(sender)) == true
        clearPreview(restoringImage: !completed, sender: sender)
        finishLanding(sequence: sender.draggingSequenceNumber)
        if let c = configuration, c.ui.dragImageOwner == ownershipID { c.ui.dragImageOwner = nil }
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if let activeSession {
            guard let sender, activeSession.isSameDrag(as: SidebarFavoritesDragSessionID(sender)) else { return }
        }
        if let sender, let imageSession,
           !imageSession.isSameDrag(as: SidebarFavoritesDragSessionID(sender)) { return }
        finishLanding(sequence: sender?.draggingSequenceNumber)
        if let c = configuration, c.ui.dragImageOwner == ownershipID { c.ui.dragImageOwner = nil }
    }

    private func restoreImage(_ sender: NSDraggingInfo?, ui: SidebarUIState) {
        guard ui.dragImageOwner == ownershipID else { return }
        if let sender, let imageSession,
           !imageSession.isSameDrag(as: SidebarFavoritesDragSessionID(sender)) { return }
        if let sender { (sender.draggingSource as? SidebarDragImageSource)?.restoreSidebarDragImage(sender) }
        ui.dragImageOwner = nil
        imageSession = nil
        imageSize = nil
    }

    private func clearPreview(restoringImage: Bool, sender: NSDraggingInfo?) {
        if let c = configuration {
            if c.ui.favoriteDrop?.ownerID == ownershipID { c.ui.favoriteDrop = nil }
            if restoringImage { restoreImage(sender ?? lastDraggingInfo, ui: c.ui) }
        }
        activeSession = nil
        lastDraggingInfo = nil
    }

    private func finishLanding(sequence: Int? = nil) {
        if let sequence, let landingSequence, sequence != landingSequence { return }
        if let landingUI, landingUI.dragLandingOwner == ownershipID {
            landingUI.dragLandingIDs.removeAll()
            landingUI.dragLandingOwner = nil
        }
        landingUI = nil
        landingSequence = nil
    }

    /// Header forwarding and source-end fallback share this actual destination
    /// owner. An old header/session cannot cancel a newer direct Favorite drag.
    func cancelForwardedHeaderSession(_ session: SidebarFavoritesDragSessionID) {
        if let activeSession, !activeSession.isSameDrag(as: session) { return }
        if let imageSession, !imageSession.isSameDrag(as: session) { return }
        guard activeSession != nil || imageSession != nil || landingSequence == session.sequence else { return }
        let completed = configuration?.ui.completedInternalSidebarDrop?.isSameDrag(as: session) == true
        clearPreview(restoringImage: !completed, sender: lastDraggingInfo)
        finishLanding(sequence: session.sequence)
        if let c = configuration, c.ui.dragImageOwner == ownershipID { c.ui.dragImageOwner = nil }
    }

    func invalidateDestination() {
        clearPreview(restoringImage: true, sender: lastDraggingInfo)
        finishLanding()
        configuration = nil
    }
}
