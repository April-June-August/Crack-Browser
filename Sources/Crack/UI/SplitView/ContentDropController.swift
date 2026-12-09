import AppKit
import UniformTypeIdentifiers

/// Arc's content split drop: the split view registers only its own pane type
/// and the sidebar item type, so a link or other web drag never reaches the
/// split destination and stays with the page. Entering asks whether the
/// window can drag onto a split and requires exactly one decoded sidebar item
/// in exactly one pasteboard item, answering `.move`.
@MainActor
final class ContentDropController {
    enum Payload: Equatable { case tab(UUID) }
    private weak var owner: MainWindowController?
    private var monitor: Any?
    private var timer: Timer?
    private var baseline = 0
    private var panel: NSPanel?
    private var surface: ContentDropSurface?
    private var payload: Payload?
    private var initialPaneIDs: [UUID] = []
    private var initialFrames: [NSRect] = []
    private var proposal: ContentDropProposal?
    private var completed = false
    private var dragImageActive = false
    private var interactionPrepared = false

    init(owner: MainWindowController) {
        self.owner = owner
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .keyDown]) { [weak self] event in
            guard let self, let owner = self.owner, let window = owner.window else { return event }
            if event.type == .keyDown, event.keyCode == 53, self.panel != nil { self.cancel(); return nil }
            if event.type == .leftMouseDown, let eventWindow = event.window,
               SidebarHoverCoordinator.sharesFocusFamily(eventWindow, window) {
                self.startWatching()
            }
            if event.type == .leftMouseUp { DispatchQueue.main.async { [weak self] in self?.cancel() } }
            return event
        }
        owner.sidebarUI.onNativeDragChanged = { [weak self] id in
            if let id, let self, let owner = self.owner {
                self.startWatching()
                if self.payload == nil, self.valid(.tab(id), owner: owner) { self.begin(.tab(id)) }
            }
            else { self?.cancel() }
        }
        owner.sidebarUI.onSidebarDropPreview = { [weak self] drop in self?.sidebarPreview(drop) }
        owner.sidebarUI.onSidebarDropCommit = { [weak self] drop in
            guard let owner = self?.owner else { return }
            if case .intoSplit(let target, _)? = drop.target,
               let split = owner.store.item(target), split.isSplit, split.children.count >= 4 {
                // The native accepted-row reducer emits maxNumberPanes at
                // commit, while leaving the existing group and undo untouched.
                owner.showToast(.maximumPanes)
                return
            }
            guard case .split(let target, _)? = drop.target,
                  owner.store.visiblePaneTabIDs(in: owner.store.focusedSpaceID) == [target] else { return }
            owner.shell.commitDropPreview()
        }
    }
    private func trace(_ message: String) {
        if ProcessInfo.processInfo.environment["CRACK_CONTENT_TRACE"] == "1" { NSLog("Crack content-drop: %@", message) }
    }
    func raise() {
        guard let panel, let window = owner?.window else { return }
        window.removeChildWindow(panel); window.addChildWindow(panel, ordered: .above)
    }
    func uninstall() {
        cancel(); if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
        owner?.sidebarUI.onNativeDragChanged = nil; owner?.sidebarUI.onSidebarDropPreview = nil
        owner?.sidebarUI.onSidebarDropCommit = nil
    }
    private func startWatching() {
        guard timer == nil else { return }
        baseline = NSPasteboard(name: .drag).changeCount
        completed = false
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer = t; RunLoop.main.add(t, forMode: .common); RunLoop.main.add(t, forMode: .eventTracking)
    }
    private func tick() {
        guard let owner, owner.window?.isVisible == true, !owner.isLibraryVisible, owner.peek == nil else { cancel(); return }
        if NSEvent.pressedMouseButtons & 1 == 0, owner.sidebarUI.draggingID == nil { cancel(); return }
        let pb = NSPasteboard(name: .drag)
        guard !completed, payload == nil, pb.changeCount != baseline || owner.sidebarUI.draggingID != nil,
              let value = Self.read(pb), valid(value, owner: owner) else { return }
        begin(value)
    }
    static func read(_ pb: NSPasteboard) -> Payload? {
        // Only one pasteboard item, as the native delegate requires.
        guard (pb.pasteboardItems?.count ?? 0) <= 1,
              let data = pb.data(forType: NSPasteboard.PasteboardType(UTType.crackSidebarItem.identifier)),
              let item = try? JSONDecoder().decode(SidebarDragItem.self, from: data) else { return nil }
        return .tab(item.id)
    }
    private func valid(_ value: Payload, owner: MainWindowController) -> Bool {
        guard let anchor = owner.store.selectedTabID else { return false }
        switch value {
        case .tab(let id):
            // A multi-row sidebar drag is not a split candidate (exactly one item).
            return owner.store.item(id)?.isTab == true && owner.sidebarUI.group(for: id, in: owner.store).count == 1
                && owner.store.profileID(for: id) == owner.store.profileID(for: anchor)
        }
    }
    private func begin(_ value: Payload) {
        guard let owner, let window = owner.window else { return }
        payload = value
        trace("begin \(value)")
        initialPaneIDs = owner.store.visiblePaneTabIDs(in: owner.store.focusedSpaceID)
        initialFrames = owner.shell.paneCards.map(\.frame)
        let view = ContentDropSurface()
        let p = NSPanel(contentRect: window.convertToScreen(owner.shell.contentContainer.convert(owner.shell.contentContainer.bounds, to: nil)),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.hidesOnDeactivate = false
        p.contentView = view
        view.onEnter = { [weak self] info in self?.enterContent(info) }
        view.onUpdate = { [weak self] info in self?.update(info) ?? [] }
        view.onExit = { [weak self] info in
            self?.clearDragImage(info)
            self?.clearPreview()
        }
        view.onDrop = { [weak self] info in self?.commit(info) ?? false }
        window.addChildWindow(p, ordered: .above); p.orderFront(nil)
        surface = view; panel = p
    }
    private func enterContent(_ info: NSDraggingInfo) {
        guard Self.read(info.draggingPasteboard) == payload, let owner else { return }
        if !interactionPrepared {
            interactionPrepared = true
            if case .tab(let id)? = payload,
               owner.store.prepareSidebarContentDrag(draggedItemIDs: owner.sidebarUI.group(for: id, in: owner.store)) {
                // Native performs the selection before proposing a pane target.
                // Resolve the restored Space/group synchronously, then capture
                // its final geometry instead of the source page's old frames.
                owner.refresh()
                owner.shell.layoutSubtreeIfNeeded()
            }
            initialPaneIDs = owner.store.visiblePaneTabIDs(in: owner.store.focusedSpaceID)
            initialFrames = owner.shell.paneCards.map(\.frame)
        }
        presentDragImage(info)
    }
    private func presentDragImage(_ info: NSDraggingInfo) {
        guard !dragImageActive, Self.read(info.draggingPasteboard) == payload, let owner, let surface,
              case .tab(let id)? = payload, let item = owner.store.item(id),
              let icon = CrackIconResources.nsImage(for: item.customIcon, size: 16)
                ?? owner.app.favicons.image(forKey: item.tab?.iconKey)
                ?? CrackIconResources.image(named: "EmptyFavicon", size: 16) else { return }
        let paneSize = NSSize(width: surface.bounds.width / CGFloat(initialPaneIDs.count + 1),
                              height: surface.bounds.height)
        // Arc creates this detached card without assigning its Space's window
        // appearance. Crack's window appearance is explicitly theme-driven, so
        // retain the application's appearance for the detached snapshot.
        guard let image = ContentDropDragImage.image(title: item.displayTitle, icon: icon,
                                                     paneSize: paneSize, appearance: NSApp.effectiveAppearance) else { return }
        info.enumerateDraggingItems(options: [], for: surface, classes: [NSPasteboardItem.self], searchOptions: [:]) { draggingItem, _, _ in
            guard let pasteboardItem = draggingItem.item as? NSPasteboardItem,
                  let data = pasteboardItem.data(forType: .init(UTType.crackSidebarItem.identifier)),
                  let value = try? JSONDecoder().decode(SidebarDragItem.self, from: data), value.id == id else { return }
            draggingItem.setDraggingFrame(NSRect(origin: draggingItem.draggingFrame.origin, size: image.size), contents: image)
        }
        dragImageActive = true
    }
    private func clearDragImage(_ info: NSDraggingInfo?) {
        guard dragImageActive else { return }
        // The native destination clears its custom image providers on exit.
        // The original row image and return anchor belong to the source
        // session; this destination must not replace that source state.
        info?.enumerateDraggingItems(options: [.clearNonenumeratedImages], for: surface,
                                     classes: [], searchOptions: [:]) { _, _, _ in }
        dragImageActive = false
    }
    private func update(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let owner, let value = payload, valid(value, owner: owner),
              initialPaneIDs == owner.store.visiblePaneTabIDs(in: owner.store.focusedSpaceID), let surface else { return [] }
        trace("update \(info.draggingLocation)")
        let isCurrentSingleTab: Bool
        switch value { case .tab(let id): isCurrentSingleTab = initialPaneIDs == [id] }
        let next = ContentDropProposal.resolve(point: surface.convert(info.draggingLocation, from: nil), frames: initialFrames,
                                              orientation: owner.shell.splitOrientation, allowReplacement: !isCurrentSingleTab)
        if proposal != next {
            proposal = next
            owner.shell.setDropPreview(next)
            // Over the centre of a single page the drag card floats over an unchanged
            // page, with no fill or border. Arc's multi-pane replace presentation is not
            // known, so the existing highlight is kept only there.
            surface.highlight = next.flatMap { p in
                if case .replace(let i) = p.target, initialFrames.count > 1, initialFrames.indices.contains(i) { return initialFrames[i] }
                return nil
            }
            if next != nil, owner.store.settings.hapticFeedbackOnReorder {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
        guard next != nil else { return [] }
        return Self.read(info.draggingPasteboard) == nil ? [] : .move
    }
    private func commit(_ info: NSDraggingInfo) -> Bool {
        guard !completed, update(info) != [], let owner, let value = Self.read(info.draggingPasteboard),
              value == payload, let proposal else { cancel(); return false }
        completed = true
        trace("commit \(proposal)")
        if case .tab(let id) = value, initialPaneIDs == [id] {
            // The dragged page already has a card. Its drop region must not
            // become the initial frame of the *new empty* pane beside it.
            owner.shell.setDropPreview(nil)
        } else {
            owner.shell.commitDropPreview()
        }
        let accepted = owner.applyContentDrop(value, proposal: proposal, expectedPanes: initialPaneIDs)
        clearPreview()
        cancel()
        if !accepted { owner.refresh() }
        return accepted
    }
    private func clearPreview() {
        proposal = nil; surface?.highlight = nil
        owner?.shell.setDropPreview(nil)
    }
    private func cancel() {
        if payload != nil { trace("cancel buttons=\(NSEvent.pressedMouseButtons)") }
        timer?.invalidate(); timer = nil
        clearPreview()
        panel?.parent?.removeChildWindow(panel!); panel?.orderOut(nil)
        panel = nil; surface = nil; payload = nil; initialFrames = []; initialPaneIDs = []
        dragImageActive = false
        interactionPrepared = false
        if NSEvent.pressedMouseButtons & 1 == 0, owner?.sidebarUI.draggingID != nil { owner?.sidebarUI.draggingID = nil }
    }
    #if CRACK_SIDEBAR_LAB
    func testingBegin(_ value: Payload, at point: NSPoint) -> (ContentTestDraggingInfo, NSDragOperation) {
        cancel(); completed = false
        begin(value)
        let info = ContentTestDraggingInfo(value: value, point: point, window: panel)
        return (info, surface?.draggingEntered(info) ?? [])
    }
    func testingCommit(_ info: ContentTestDraggingInfo) -> Bool { surface?.performDragOperation(info) ?? false }
    func testingCancel() { cancel() }
    #endif

    private func sidebarPreview(_ drop: SidebarListDrop?) {
        guard let owner else { return }
        // The same visible tab responds to a sidebar combine target. Leaving
        // the row restores the presentation without touching the sidebar model.
        if case .split(let target, let leading)? = drop?.target,
           owner.store.visiblePaneTabIDs(in: owner.store.focusedSpaceID) == [target] {
            owner.shell.setDropPreview(ContentDropProposal(target: .insert(index: leading ? 0 : 1), orientation: .horizontal))
        } else if proposal == nil { owner.shell.setDropPreview(nil) }
    }
}

private final class ContentDropSurface: NSView {
    var onEnter: (NSDraggingInfo) -> Void = { _ in }
    var onUpdate: (NSDraggingInfo) -> NSDragOperation = { _ in [] }
    var onExit: (NSDraggingInfo?) -> Void = { _ in }
    var onDrop: (NSDraggingInfo) -> Bool = { _ in false }
    var highlight: NSRect? { didSet { needsDisplay = true } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([NSPasteboard.PasteboardType(UTType.crackSidebarItem.identifier)])
    }
    required init?(coder: NSCoder) { nil }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { onEnter(sender); return onUpdate(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { onUpdate(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { onExit(sender) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { onUpdate(sender) != [] }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { onDrop(sender) }
    override func draw(_ dirtyRect: NSRect) {
        // WindowServer excludes completely transparent pixels from hit testing.
        NSColor.black.withAlphaComponent(0.005).setFill(); bounds.fill()
        if let highlight { NSColor.controlAccentColor.withAlphaComponent(0.22).setFill(); NSBezierPath(roundedRect: highlight, xRadius: 10, yRadius: 10).fill() }
    }
}

extension MainWindowController {
    /// Arc's sidebar Option-click on a tab row: it selects the row as a new last
    /// pane of the current split without moving it from its original location —
    /// the same input a content-region drop uses, so this takes the same path with
    /// an insertion after the last visible pane.
    /// Not covered (Arc branches not known): a row already shown in a pane, and
    /// the state that falls back to replacing all panes. With nothing shown, a
    /// plain selection is that replace-all result.
    func openSidebarItemAsLastPane(_ id: UUID) {
        let panes = store.visiblePaneTabIDs(in: store.focusedSpaceID)
        switch SidebarOptionClickOpening.decide(id: id, isTab: store.item(id)?.isTab == true, peekShown: peek != nil,
                                                visiblePanes: panes,
                                                orientation: { store.splitContaining(panes[0])?.split?.orientation ?? .horizontal }) {
        case .ignore:
            return
        case .select:
            sidebarUI.clearPicks(anchor: id)
            store.selectTab(id)
        case .insert(let proposal):
            applyContentDrop(.tab(id), proposal: proposal, expectedPanes: panes)
        }
    }

    @discardableResult
    func applyContentDrop(_ payload: ContentDropController.Payload, proposal: ContentDropProposal, expectedPanes: [UUID]) -> Bool {
        guard expectedPanes == store.visiblePaneTabIDs(in: store.focusedSpaceID), let anchor = expectedPanes.first else { return false }
        if case .tab(let id) = payload, expectedPanes == [id] {
            // This exact self-drop path is observed in Arc: keep the current
            // page, present the second pane without a sidebar item, and fill
            // it through the command bar. Other source/pane cases continue
            // through the existing split model path below.
            let index: Int
            switch proposal.target {
            case .insert(let value), .replace(let value): index = value
            }
            guard (0...1).contains(index) else { return false }
            return beginPendingContentSplit(sourceID: id, sourceIndex: index, orientation: proposal.orientation)
        }
        let index: Int
        switch proposal.target {
        case .insert(let i): guard (0...expectedPanes.count).contains(i) else { return false }; index = i
        case .replace(let i): guard expectedPanes.indices.contains(i) else { return false }; index = i
        }
        if case .tab(let value) = payload {
            guard store.item(value)?.isTab == true,
                  store.profileID(for: value) == store.profileID(for: anchor), expectedPanes != [value] else { return false }
        }
        if expectedPanes.count == 1, case .replace = proposal.target {
            // Replacing a single pane is ordinary selection, not creation.
            switch payload { case .tab(let id): store.selectTab(id) }
            refresh()
            return true
        }
        let applied = store.withSplitCreationUndo {
            let id: UUID
            switch payload { case .tab(let value): id = value }
            if let existing = store.splitContaining(anchor) {
                if expectedPanes.contains(id) {
                    store.moveWithinSplit(existing.id, tabID: id, to: index)
                } else {
                    store.addToSplit(existing.id, tabID: id, at: index)
                    if case .replace(let i) = proposal.target { store.separateFromSplit(expectedPanes[i]) }
                }
                if let current = store.item(existing.id), current.split?.orientation != proposal.orientation { store.flipSplitOrientation(existing.id) }
                store.setSplitWidthFactors(existing.id, [:])
                if let split = store.item(existing.id) { store.selectTab(store.paneID(for: id, in: split)) }
            } else {
                var order = expectedPanes; order.insert(id, at: index)
                guard let split = store.createSplit(with: order, at: anchor) else { return false }
                if split.split?.orientation != proposal.orientation { store.flipSplitOrientation(split.id) }
                store.selectTab(store.paneID(for: id, in: split))
            }
            return true
        }
        if applied { refresh() }
        return applied
    }
}
