import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SpaceDock: View {
    let palette: SpacePalette
    var libraryButtonOffset = 0.0
    var homeTracking = SidebarHomeHoverTracking()
    var containerWidth: CGFloat = 0
    var onHomeHover: (SidebarHomeHoverAction) -> Void = { _ in }
    @Environment(SidebarStore.self) private var store
    @Environment(\.sidebarActions) private var actions
    @Environment(SidebarUIState.self) private var ui
    @State private var homeButtonLeading: CGFloat = 0
    var body: some View {
        HStack(spacing: 6) {
            if !ui.spaceCreationSelected {
                LibraryButton(palette: palette, yOffset: libraryButtonOffset) { actions.showLibrary() }
                    .background(SidebarHomeHoverAnchor(tracking: homeTracking, containerWidth: containerWidth,
                                                       buttonLeading: homeButtonLeading, send: onHomeHover))
                    .onGeometryChange(for: CGFloat.self) {
                        $0.frame(in: .named(SidebarHomeHoverAnchor.containerSpace)).minX
                    } action: { homeButtonLeading = $0 }
                    .offset(x: -2)
            }
            // An incognito window keeps Home and the plus button but has no
            // Space switcher (its dock list is empty).
            if store.isIncognitoWindow {
                Color.clear.frame(maxWidth: .infinity)
            } else {
                SpaceDockRepresentable(palette: palette).frame(maxWidth: .infinity)
            }
            if !ui.spaceCreationSelected {
                SidebarDockPlusButton(palette: palette)
                    .offset(x: 2)
            }
        }.frame(height: 36)
    }
}

private struct SpaceDockRepresentable: NSViewRepresentable {
    let palette: SpacePalette
    @Environment(KeyBindingRegistry.self) private var bindings
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(\.sidebarActions) private var actions
    func makeNSView(context: Context) -> SpaceDockView { SpaceDockView() }
    func updateNSView(_ view: SpaceDockView, context: Context) {
        var ids = store.spaceOrder
        if let draft = ui.spaceCreationSession {
            ids.insert(draft.id, at: min(ids.count, max(0, draft.insertionIndex)))
        }
        let selectedID = ui.spaceCreationSelected ? ui.spaceCreationSession?.id : store.focusedSpaceID
        let selected = CGFloat(ids.firstIndex { $0 == selectedID } ?? 0)
        view.configure(store: store, bindings: bindings, palette: palette,
                       swipe: Double((ui.spacePresentationPosition ?? (selected + ui.spaceSwipe)) - selected),
                       manage: actions.showArchive, creation: ui.spaceCreationSession,
                       creationSelected: ui.spaceCreationSelected, onSelectCreation: actions.selectSpaceCreation,
                       sidebarUI: ui)
    }
}

final class SpaceDockView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    let scroll = NSScrollView()
    let collection = SpaceDockCollectionView()
    private let dockLayout = SpaceDockCollectionLayout()
    private(set) var controls: [SpaceDockControl] = []
    private weak var store: SidebarStore?
    private weak var sidebarUI: SidebarUIState?
    private var dragOrder: [UUID]?
    private var dragSource: IndexPath?
    private var orderedIDs: [UUID] = []
    private var selectedID: UUID?
    private var needsReveal = true
    private var hoveredID: UUID?
    private var position = 0.0
    private var tracking: NSTrackingArea?
    private var focusObservers: [NSObjectProtocol] = []
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override init(frame: NSRect) {
        super.init(frame: frame)
        // Arc's dock creates an NSScrollView directly. AppKit owns wheel axes,
        // phases and clamping.
        scroll.wantsLayer = true
        collection.backgroundColors = [.clear]
        collection.isSelectable = true
        collection.dataSource = self
        collection.delegate = self
        collection.collectionViewLayout = dockLayout
        collection.register(SpaceDockCollectionItem.self, forItemWithIdentifier: SpaceDockCollectionItem.reuseIdentifier)
        collection.registerForDraggedTypes([.crackDockSpace])
        collection.setDraggingSourceOperationMask(.move, forLocal: true)
        collection.setDraggingSourceOperationMask([], forLocal: false)
        collection.onDragExit = { [weak self] in self?.setDropInsertion(nil) }
        scroll.documentView = collection
        scroll.drawsBackground = false
        scroll.backgroundColor = .clear
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false
        scroll.autohidesScrollers = true
        scroll.horizontalScroller = SpaceDockInvisibleScroller()
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 2)
        addSubview(scroll)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    func configure(store: SidebarStore, bindings: KeyBindingRegistry, palette: SpacePalette,
                   swipe: Double, manage: @escaping () -> Void,
                   creation: SpaceCreationSession? = nil, creationSelected: Bool = false,
                   onSelectCreation: (() -> Void)? = nil, sidebarUI: SidebarUIState? = nil) {
        self.store = store
        self.sidebarUI = sidebarUI
        let spaces = store.orderedSpaces
        let showsProfiles = Set(spaces.map(\.profileID)).count > 1
        var pages = spaces.map { (id: $0.id, space: Optional($0)) }
        if let creation {
            pages.insert((id: creation.id, space: nil), at: min(pages.count, max(0, creation.insertionIndex)))
        }
        let orderChanged = orderedIDs != pages.map(\.id)
        if orderChanged {
            if dragSource != nil { clearDragPresentation(animated: false) }
            let previous = Dictionary(uniqueKeysWithValues: controls.map { ($0.spaceID, $0) })
            for control in controls where !pages.contains(where: { $0.id == control.spaceID }) {
                control.resetInteraction()
                control.removeFromSuperview()
            }
            orderedIDs = pages.map(\.id)
            if !orderedIDs.contains(where: { $0 == hoveredID }) { hoveredID = nil }
            controls = pages.map { page in
                let control = previous[page.id] ?? SpaceDockControl()
                if let space = page.space {
                    control.controller = SpaceActionsButton.Coordinator(store: store, spaceID: space.id)
                }
                control.spaceID = page.id
                control.onDragHover = { [weak self] inside in
                    self?.setHovered(inside ? page.id : nil, animated: true)
                }
                return control
            }
            needsReveal = true
        }
        for control in controls { control.controller?.sidebarUI = sidebarUI }
        let selection = creationSelected ? creation?.id : store.focusedSpaceID
        if selectedID != selection { selectedID = selection; needsReveal = true }
        let selectedIndex = pages.firstIndex { $0.id == selectedID } ?? 0
        position = Double(selectedIndex) + swipe
        for (index, page) in pages.enumerated() {
            let control = controls[index]
            control.spaceID = page.id
            control.selected = page.id == selection
            control.palette = palette
            if let space = page.space {
                control.icon = space.displayIcon
                let ordinal = spaces.firstIndex { $0.id == space.id } ?? 0
                let shortcut = ordinal < 9 ? bindings.validShortcut(for: "space\(ordinal + 1)") : nil
                let profile = showsProfiles ? store.profile(space.profileID)?.name : nil
                var tooltip = SidebarTooltipContent(title: space.title, palette: palette, shortcut: shortcut, profile: profile)
                tooltip.isSpaceDockItem = true
                if profile != nil { tooltip.profileIcon = CrackIconResources.asset("archie", bundle: "ARC_ProfilesUI") }
                control.tooltipContent = tooltip
                control.onSelect = { store.focusSpace(space.id) }
                control.onDrop = { store.dropOnSpaceDock($0, toSpace: space.id) }
                control.controller?.manageSpaces = manage
                control.setAccessibilityLabel(space.title)
                control.setAccessibilityIdentifier("SidebarDockItem-\(space.id.uuidString)")
            } else {
                control.icon = nil
                control.tooltipContent = nil
                control.onSelect = onSelectCreation
                control.onDrop = nil
                control.controller = nil
                control.setAccessibilityLabel("Create Space")
                control.setAccessibilityIdentifier("SidebarDockItem-CreateSpace")
            }
        }
        if orderChanged { collection.reloadData() }
        refreshPresentation(animated: false)
        needsLayout = true
    }
    override func layout() {
        super.layout()
        scroll.frame = bounds
        dockLayout.invalidateLayout()
        dockLayout.prepare()
        collection.setFrameSize(dockLayout.collectionViewContentSize)
        collection.layoutSubtreeIfNeeded()
        // A representable can reload while its initial viewport is zero. The
        // collection already owns those items by the first real layout pass;
        // apply the now-valid attributes even if the focused ID did not change.
        dockLayout.applyItemFrames(animated: false)
        refreshPresentation(animated: false)
        if needsReveal, let selected = orderedIDs.firstIndex(where: { $0 == selectedID }) {
            collection.scrollToItems(at: [IndexPath(item: selected, section: 0)], scrollPosition: .nearestHorizontalEdge)
            needsReveal = false
        }
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { controls.count }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: SpaceDockCollectionItem.reuseIdentifier,
                                           for: indexPath) as! SpaceDockCollectionItem
        item.mount(controls[indexPath.item])
        return item
    }
    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        if let index = indexPaths.first?.item, controls.indices.contains(index) {
            controls[index].onSelect?()
        }
        // The native selection is transient. Arc dispatches the selected ID
        // and clears it; the current Space belongs to the sidebar model.
        collectionView.deselectAll(nil)
    }

    func collectionView(_ collectionView: NSCollectionView,
                        pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        guard indexPath.section == 0, orderedIDs.indices.contains(indexPath.item),
              let store, store.space(orderedIDs[indexPath.item]) != nil else { return nil }
        let item = NSPasteboardItem()
        item.setString(orderedIDs[indexPath.item].uuidString, forType: .crackDockSpace)
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        guard let source = indexPaths.first else { return }
        dragOrder = orderedIDs
        dragSource = source
        setDropInsertion(nil)
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                        proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        guard dropSpaceID(draggingInfo) != nil else {
            setDropInsertion(nil)
            return []
        }
        let point = collectionView.convert(draggingInfo.draggingLocation, from: nil)
        let insertion = dockLayout.dropIndexPath(at: point)
        proposedIndexPath.pointee = insertion as NSIndexPath
        dropOperation.pointee = .before
        setDropInsertion(insertion)
        return .move
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        guard dropOperation == .before, indexPath.section == 0,
              (0...orderedIDs.count).contains(indexPath.item),
              let store, let id = dropSpaceID(draggingInfo),
              let source = store.spaceOrder.firstIndex(of: id) else { return false }
        // Arc's drop action includes the leading moved item. The store takes
        // the final slot once the source has been removed. A draft is not a Space.
        let insertion = orderedIDs.prefix(indexPath.item).count { store.space($0) != nil }
        let destination = source < insertion ? insertion - 1 : insertion
        guard source != destination else { return false }
        store.moveSpace(id, to: destination)
        return true
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        clearDragPresentation()
        dragOrder = nil
    }

    private func dropSpaceID(_ info: NSDraggingInfo) -> UUID? {
        guard let origin = info.draggingSource as? SpaceDockCollectionView,
              origin === collection, dragOrder == orderedIDs,
              let source = dragSource, orderedIDs.indices.contains(source.item),
              let value = info.draggingPasteboard.string(forType: .crackDockSpace),
              let id = UUID(uuidString: value), id == orderedIDs[source.item],
              store?.space(id) != nil else { return nil }
        return id
    }

    private func setDropInsertion(_ insertion: IndexPath?) {
        dockLayout.setDrag(source: dragSource, insertion: insertion)
    }

    private func clearDragPresentation(animated: Bool = true) {
        dragSource = nil
        dockLayout.setDrag(source: nil, insertion: nil, animated: animated)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved,
                                                        .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        updatePointerLocation()
    }
    private func updatePointerLocation() {
        guard let window, ownsKeyboardFocus, !isHiddenOrHasHiddenAncestor else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let index = visibleRect.contains(point)
            ? collection.indexPathForItem(at: collection.convert(point, from: self))?.item : nil
        setHovered(index.flatMap { controls.indices.contains($0) ? controls[$0].spaceID : nil }, animated: true)
    }
    override func mouseExited(with event: NSEvent) { setHovered(nil, animated: true) }

    // Arc's tracking is activeInKeyWindow. Chromium and Crack's floating
    // sidebar use child windows, so the equivalent guard is the browser family.
    private var ownsKeyboardFocus: Bool {
        guard NSApp.isActive, let window, window.attachedSheet == nil else { return false }
        return SidebarHoverCoordinator.sharesFocusFamily(window, NSApp.keyWindow ?? NSApp.mainWindow)
    }

    func setHovered(_ id: UUID?, animated: Bool) {
        let id = id.flatMap { orderedIDs.contains($0) ? $0 : nil }
        guard hoveredID != id else { return }
        hoveredID = id
        refreshPresentation(animated: animated)
    }
    private func refreshPresentation(animated: Bool) {
        let selected = orderedIDs.firstIndex { $0 == selectedID }
        let hovered = orderedIDs.firstIndex { $0 == hoveredID }
        dockLayout.setFocus(hovered ?? selected, animated: animated)
        let compact = SpaceDockLayout(count: controls.count, selected: hovered ?? selected,
                                      available: SpaceDockCollectionLayout.availableWidth(in: scroll)).compact
        for (index, control) in controls.enumerated() {
            control.setState(.resolve(index: index, selected: selected, hovered: hovered,
                                      position: position, compact: compact), compact: compact, animated: animated)
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusObservers.forEach(NotificationCenter.default.removeObserver)
        focusObservers.removeAll()
        if window != nil {
            for name in [NSWindow.didResignKeyNotification, NSWindow.didBecomeKeyNotification,
                         NSApplication.didResignActiveNotification] {
                focusObservers.append(NotificationCenter.default.addObserver(forName: name,
                    object: nil, queue: .main) { [weak self] _ in
                        DispatchQueue.main.async { [weak self] in
                            guard let self else { return }
                            if self.ownsKeyboardFocus { self.updatePointerLocation() }
                            else { self.resetInteraction() }
                        }
                    })
            }
        }
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { resetInteraction() }
        super.viewWillMove(toWindow: newWindow)
    }
    override func viewDidHide() { super.viewDidHide(); resetInteraction() }
    private func resetInteraction() {
        setHovered(nil, animated: false)
        clearDragPresentation(animated: false)
        controls.forEach { $0.resetInteraction() }
    }
    deinit { focusObservers.forEach(NotificationCenter.default.removeObserver) }

}

final class SpaceDockCollectionView: NSCollectionView {
    var onDragExit: (() -> Void)?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        onDragExit?()
    }
}

private extension NSPasteboard.PasteboardType {
    static let crackDockSpace = Self("com.mayjunejuly.crack.space-dock-item")
}

private final class SpaceDockCollectionItem: NSCollectionViewItem {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("SpaceDockItem")

    override func loadView() {
        let container = NSView()
        container.setAccessibilityElement(false)
        view = container
    }

    func mount(_ control: SpaceDockControl) {
        // AppKit tracks the dequeued root for accessibility and hit testing.
        // Keep that root while moving the model's control into its bounds.
        guard control.superview !== view else { return }
        view.subviews.forEach { $0.removeFromSuperview() }
        control.frame = view.bounds
        control.autoresizingMask = [.width, .height]
        view.addSubview(control)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        view.subviews.forEach { $0.removeFromSuperview() }
    }
}

/// Arc's native layout keeps hit targets at least 8 pt and gives the focused
/// compact item 22 pt. Cell height is min(availableHeight, 32), centered.
final class SpaceDockCollectionLayout: NSCollectionViewLayout {
    // Arc exports this selector on its custom layout. AppKit queries it even
    // though the base layout header does not declare it; without it, AppKit
    // clamps the collection and hit testing to viewport width.
    @objc var scrollDirection: NSCollectionView.ScrollDirection { .horizontal }
    private var focused: Int?
    private var dragSource: IndexPath?
    private var dragInsertion: IndexPath?
    private var attributes: [NSCollectionViewLayoutAttributes] = []
    private var dropTargets: [(path: IndexPath, rect: NSRect)] = []
    private var contentSize = NSSize.zero
    static func availableWidth(in scroll: NSScrollView) -> CGFloat {
        scroll.bounds.width - scroll.contentInsets.left - scroll.contentInsets.right
    }
    override func prepare() {
        super.prepare()
        guard let collectionView, let scroll = collectionView.enclosingScrollView else { return }
        let viewport = scroll.contentView
        let count = collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0
        let available = Self.availableWidth(in: scroll)
        let source = dragSource?.item
        let insertion = dragInsertion?.item
        let slotCount = count - (source == nil ? 0 : 1) + (insertion == nil ? 0 : 1)
        // A proposed gap occupies one normal slot. Arc uses equal cell
        // widths while that gap is visible, then restores compact focus sizing.
        let layoutFocus = insertion == nil ? focused : nil
        let geometry = SpaceDockLayout(count: slotCount, selected: layoutFocus == nil ? nil : 0, available: available)
        let normalWidth = geometry.widths.last ?? 0
        let focusedWidth = geometry.widths.first ?? 0
        let height = min(32, viewport.bounds.height)
        // Arc's drop rectangles use a separate rail of equal widths and skip the
        // dragged path.
        var dropX = max(0, (scroll.bounds.width - CGFloat(count) * normalWidth) / 2)
        var x: CGFloat = 0
        dropTargets.removeAll(keepingCapacity: true)
        attributes = (0..<count).map { index in
            let path = IndexPath(item: index, section: 0)
            let result = NSCollectionViewLayoutAttributes(forItemWith: path)
            let hidden = index == source
            if !hidden {
                let rect = NSRect(x: dropX, y: 0, width: normalWidth, height: scroll.bounds.height)
                dropTargets.append((path, rect))
                dropX += normalWidth
            }
            if index == insertion { x += normalWidth }
            let width = index == layoutFocus ? focusedWidth : normalWidth
            result.frame = NSRect(x: x, y: (viewport.bounds.height - height) / 2, width: width, height: height)
            result.isHidden = hidden
            result.zIndex = 1
            if !hidden { x += width }
            return result
        }
        if insertion == count { x += normalWidth }
        let leading = max(0, (available - x) / 2)
        for attribute in attributes {
            attribute.frame = collectionView.backingAlignedRect(attribute.frame.offsetBy(dx: leading, dy: 0),
                                                                 options: .alignAllEdgesNearest)
        }
        contentSize = NSSize(width: max(available, x), height: viewport.bounds.height)
    }
    func dropIndexPath(at point: NSPoint) -> IndexPath {
        dropTargets.first { $0.rect.contains(point) }?.path ?? IndexPath(item: attributes.count, section: 0)
    }
    func setDrag(source: IndexPath?, insertion: IndexPath?, animated: Bool = true) {
        guard dragSource != source || dragInsertion != insertion else { return }
        dragSource = source
        dragInsertion = insertion
        guard let collectionView, animated, collectionView.window != nil else {
            invalidateLayout()
            prepare()
            applyItemFrames(animated: false)
            return
        }
        // Arc's drag state setters invalidate through the collection animator.
        collectionView.animator().performBatchUpdates({ self.invalidateLayout() }, completionHandler: nil)
    }
    func setFocus(_ index: Int?, animated: Bool) {
        guard focused != index else { return }
        focused = index
        invalidateLayout()
        prepare()
        applyItemFrames(animated: animated)
    }
    func applyItemFrames(animated: Bool) {
        guard let collectionView else { return }
        let apply = {
            for attribute in self.attributes {
                if let indexPath = attribute.indexPath, let item = collectionView.item(at: indexPath) {
                    if animated { item.view.animator().frame = attribute.frame }
                    else { item.view.frame = attribute.frame }
                    item.view.isHidden = attribute.isHidden
                    item.apply(attribute)
                }
            }
            collectionView.layoutSubtreeIfNeeded()
        }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.allowsImplicitAnimation = true
                apply()
            }
        } else { apply() }
    }
    override var collectionViewContentSize: NSSize { contentSize }
    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        attributes.filter { $0.frame.intersects(rect) }
    }
    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        attributes.indices.contains(indexPath.item) ? attributes[indexPath.item] : nil
    }
    override func layoutAttributesForDropTarget(at pointInCollectionView: NSPoint) -> NSCollectionViewLayoutAttributes? {
        layoutAttributesForInterItemGap(before: dragInsertion ?? IndexPath(item: attributes.count, section: 0))
    }
    override func layoutAttributesForInterItemGap(before indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        // The shifted cell frames show the gap. Arc returns the AppKit
        // inter-item attributes without specifying a separate indicator frame.
        NSCollectionViewLayoutAttributes(forInterItemGapBefore: indexPath)
    }
    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        true
    }
}

/// Arc's InvisibleScroller participates in native scroll view setup and
/// reports no geometry for knobs, tracks or its cross-axis width.
private final class SpaceDockInvisibleScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override class func scrollerWidth(for controlSize: NSControl.ControlSize,
                                      scrollerStyle: NSScroller.Style) -> CGFloat { 0 }
    override func rect(for partCode: NSScroller.Part) -> NSRect { .zero }
}

/// The pointer hover here only drives the glyph and its background. Whether
/// the download shelf expands comes from the Home hover regions
/// (SidebarHomeHoverAnchor), as in Arc's HomeButton.
struct LibraryButton: View {
    let palette: SpacePalette
    let yOffset: Double
    var onHover: (Bool) -> Void = { _ in }
    let action: () -> Void
    @Environment(KeyBindingRegistry.self) private var bindings
    @State private var hovered = false
    @State private var pressed = false

    var body: some View {
        LibraryThingsIcon(animation: .spring(response: 0.5, dampingFraction: 1, blendDuration: 0),
                          pointerHovered: hovered)
        .modifier(SidebarTranslucentButtonAppearance(palette: palette, enabled: true,
                                                     hovered: hovered, pressed: pressed))
        .offset(y: yOffset)
        .allowsHitTesting(false)
        .overlay {
            LibraryButtonAttachment(tooltip: SidebarTooltipContent(title: "View Library", palette: palette,
                                                                  shortcut: bindings.validShortcut(for: "openLibrary")),
                                    hover: {
                hovered = $0
                onHover($0)
            }, press: { pressed = $0 }, action: action)
        }
    }
}

private struct LibraryButtonAttachment: NSViewRepresentable {
    let tooltip: SidebarTooltipContent
    let hover: (Bool) -> Void
    let press: (Bool) -> Void
    let action: () -> Void

    func makeNSView(context: Context) -> LibraryButtonControl { LibraryButtonControl() }

    func updateNSView(_ view: LibraryButtonControl, context: Context) {
        view.tooltipTracking.content = tooltip
        view.onHover = hover
        view.onPress = press
        view.onSelect = action
    }
}

/// Library hides and reveals the sidebar's native ancestor in place. Keep
/// the Home tracking and activation in the same AppKit event path as its dock.
final class LibraryButtonControl: NSControl {
    let tooltipTracking = SidebarTooltipTrackingView()
    var onHover: ((Bool) -> Void)?
    var onPress: ((Bool) -> Void)?
    var onSelect: (() -> Void)?
    private var tracking: NSTrackingArea?
    private var hovered = false
    private var pressed = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Bottom-trailing anchor with 0.45 s, as Arc's Home button. At the bottom of
        // the screen the face falls back to the trailing position but keeps the 3 pt
        // top-left corner.
        tooltipTracking.attachment = .bottomTrailing
        tooltipTracking.frame = bounds
        tooltipTracking.autoresizingMask = [.width, .height]
        addSubview(tooltipTracking)
        setAccessibilityLabel("Home")
        setAccessibilityIdentifier("SidebarLibraryButton")
    }

    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeInActiveApp, .inVisibleRect,
                                                         .mouseEnteredAndExited, .mouseMoved], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        guard let window, event.window === window else { return }
        setHovered(!isHiddenOrHasHiddenAncestor && visibleRect.contains(convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
        setPressed(false)
    }

    override func mouseDown(with event: NSEvent) {
        guard !event.modifierFlags.contains(.control) else { return }
        tooltipTracking.dismiss()
        setPressed(true)
    }

    override func mouseUp(with event: NSEvent) {
        let activate = pressed && bounds.contains(convert(event.locationInWindow, from: nil))
        setPressed(false)
        if activate { onSelect?() }
    }

    override func viewDidHide() {
        super.viewDidHide()
        resetInteraction()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { resetInteraction() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool {
        tooltipTracking.dismiss()
        onSelect?()
        return true
    }

    private func resetInteraction() {
        tooltipTracking.dismiss()
        setHovered(false)
        setPressed(false)
    }

    private func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        onHover?(value)
    }

    private func setPressed(_ value: Bool) {
        guard pressed != value else { return }
        pressed = value
        onPress?(value)
    }
}

/// Arc's dock plus button: a translucent button showing the plus menu icon,
/// with its action on mouse down and no tooltip. Its mouse down never reaches
/// the SwiftUI button, so there is no pressed state.
private struct SidebarDockPlusButton: View {
    let palette: SpacePalette
    @Environment(SidebarUIState.self) private var ui
    @Environment(\.sidebarActions) private var actions
    @State private var hovered = false

    var body: some View {
        PlusMenuIcon(isOpen: ui.plusMenuOpen)
            .frame(width: 32, height: 32)
            .modifier(SidebarTranslucentButtonAppearance(palette: palette, enabled: true,
                                                         hovered: hovered, pressed: false))
            .allowsHitTesting(false)
            .overlay {
                SidebarMouseDownButtonAttachment(identifier: "sidebarPlusButton", hover: { hovered = $0 },
                                                 mouseDown: { view, event in actions.plusButtonMouseDown(view, event) })
            }
    }
}

/// Arc's plus menu icon: 14 pt; the two 2 pt bars have continuous 1 pt corners
/// and the second is turned 90°. The group turns π/4 while open, animated
/// with spring(response 0.2, dampingFraction 0.5).
private struct PlusMenuIcon: View {
    let isOpen: Bool

    var body: some View {
        // Apply the translucent foreground once to the union of both bars,
        // matching Arc's CompositedOpacityGroup at the intersection.
        Rectangle()
            .frame(width: 14, height: 14)
            .mask {
                ZStack {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .frame(width: 14, height: 2)
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .frame(width: 14, height: 2)
                        .rotationEffect(.degrees(90))
                }
                .foregroundStyle(.white)
            }
            .rotationEffect(.radians(isOpen ? .pi / 4 : 0), anchor: .center)
            .animation(.spring(response: 0.2, dampingFraction: 0.5, blendDuration: 0).delay(0), value: isOpen)
    }
}

/// A translucent button that acts on mouse down: the dock plus button and the
/// narrow header's More button. A title gives it an accessibility label and an
/// Arc tooltip.
struct SidebarMouseDownButtonAttachment: NSViewRepresentable {
    let identifier: String
    var title: String?
    var palette: SpacePalette?
    let hover: (Bool) -> Void
    let mouseDown: (NSView, NSEvent?) -> Void

    func makeNSView(context: Context) -> SidebarMouseDownButtonControl {
        let view = SidebarMouseDownButtonControl()
        view.setAccessibilityIdentifier(identifier)
        return view
    }

    func updateNSView(_ view: SidebarMouseDownButtonControl, context: Context) {
        view.onHover = hover
        view.onMouseDown = mouseDown
        view.setAccessibilityLabel(title)
        if let title { view.setArcTooltip(title, palette: palette) }
    }
}

/// The AppKit side of these buttons: hover tracking like Library, and the
/// action on mouse down.
final class SidebarMouseDownButtonControl: NSControl {
    var onHover: ((Bool) -> Void)?
    var onMouseDown: ((NSView, NSEvent?) -> Void)?
    private var tracking: NSTrackingArea?
    private var hovered = false

    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeInActiveApp, .inVisibleRect,
                                                         .mouseEnteredAndExited, .mouseMoved], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        guard let window, event.window === window else { return }
        setHovered(!isHiddenOrHasHiddenAncestor && visibleRect.contains(convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) { setHovered(false) }

    override func mouseDown(with event: NSEvent) { onMouseDown?(self, event) }

    override func viewDidHide() {
        super.viewDidHide()
        setHovered(false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { setHovered(false) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool {
        onMouseDown?(self, nil)
        return true
    }

    private func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        onHover?(value)
    }
}
