import AppKit
import Observation
import SwiftUI

/// What a cell needs from its Space section besides its entry. Each SwiftUI
/// update of the section builds a new context; a cell keeps the one it was
/// last configured with (palette changes rebind every row).
@MainActor
final class SidebarRowCellContext {
    let store: SidebarStore
    let ui: SidebarUIState
    let actions: SidebarActions
    let favicons: FaviconCache
    let bindings: KeyBindingRegistry?
    let commandBar: CommandBarController?
    let palette: SpacePalette

    init(store: SidebarStore, ui: SidebarUIState, actions: SidebarActions, favicons: FaviconCache,
         bindings: KeyBindingRegistry?, commandBar: CommandBarController?, palette: SpacePalette) {
        self.store = store
        self.ui = ui
        self.actions = actions
        self.favicons = favicons
        self.bindings = bindings
        self.commandBar = commandBar
        self.palette = palette
    }
}

@MainActor
final class SidebarRowCellProvider: SidebarNativeCellProvider {
    // Distinct from SidebarNativeRowHost.reuseKind (1...3).
    static let tabKind = 101
    static let folderKind = 102
    static let splitKind = 103

    let context: SidebarRowCellContext

    init(context: SidebarRowCellContext) { self.context = context }

    /// Tab, folder and split rows are AppKit cells; the Today separator and
    /// the New Tab row stay SwiftUI hosts (nil).
    func cellKind(for entry: SidebarNativeListEntry) -> Int? {
        guard let item = entry.row?.item else { return nil }
        if item.isFolder { return Self.folderKind }
        if item.isSplit { return Self.splitKind }
        if item.tab == nil { return nil }
        return Self.tabKind
    }

    func makeCell(kind: Int) -> any SidebarNativeRowView {
        if let cell = SidebarRowCellPool.pool(for: context.ui).dequeue(kind: kind) { return cell }
        switch kind {
        case Self.folderKind: return SidebarFolderCellView()
        case Self.splitKind: return SidebarSplitCellView()
        default: return SidebarTabCellView()
        }
    }

    func recycle(_ cell: any SidebarNativeRowView) {
        guard let cell = cell as? SidebarRowCellView else { return }
        SidebarRowCellPool.pool(for: context.ui).enqueue(cell)
    }

    func configure(_ cell: any SidebarNativeRowView, with entry: SidebarNativeListEntry,
                   environment: EnvironmentValues, rebinding: Bool) {
        guard let row = entry.row else { return }
        let center = context.ui.rowStates!
        center.attach(context.store)
        // The cell holds its row state strongly while it is bound to this
        // item; the window's center holds it weakly (as the hosted root did).
        let state = center.state(for: row.item.id)
        if let cell = cell as? SidebarTabCellView {
            cell.configure(item: row.item, depth: row.depth, section: row.section, state: state,
                           context: context, environment: environment, rebinding: rebinding)
        } else if let cell = cell as? SidebarFolderCellView {
            cell.configure(item: row.item, depth: row.depth, state: state,
                           context: context, environment: environment, rebinding: rebinding)
        } else if let cell = cell as? SidebarSplitCellView {
            cell.configure(item: row.item, depth: row.depth, section: row.section, state: state,
                           context: context, environment: environment, rebinding: rebinding)
        }
    }
}

/// Detached cells shared by every Space page of one window. Arc gives each
/// Space controller its own tablist outline and dequeues cells from that
/// outline (makeViewWithIdentifier); the window-wide pool is a Crack
/// performance adaptation so a newly mounted page reuses cells a released
/// page no longer needs instead of building new ones. A pooled cell is reset
/// like a reused cell and takes its Space palette and store context from its
/// next configure. Only cells removed from every view are accepted.
@MainActor
final class SidebarRowCellPool {
    /// Crack memory bound, the same as one list's detached-host pool.
    static let limitPerKind = 64
    private static var pools: [ObjectIdentifier: (ui: Weak, pool: SidebarRowCellPool)] = [:]
    private struct Weak { weak var ui: SidebarUIState? }
    private var cells: [Int: [SidebarRowCellView]] = [:]
    private(set) var reuses = 0

    static func pool(for ui: SidebarUIState) -> SidebarRowCellPool {
        let id = ObjectIdentifier(ui)
        if let entry = pools[id], entry.ui.ui === ui { return entry.pool }
        pools = pools.filter { $0.value.ui.ui != nil }
        let pool = SidebarRowCellPool()
        pools[id] = (Weak(ui: ui), pool)
        return pool
    }

    var count: Int { cells.values.reduce(0) { $0 + $1.count } }

    func enqueue(_ cell: SidebarRowCellView) {
        guard cell.superview == nil, cell.window == nil, !cell.retainedForInteraction,
              cell.reuseKind != 0 else { return }
        var list = cells[cell.reuseKind, default: []]
        guard list.count < Self.limitPerKind, !list.contains(where: { $0 === cell }) else { return }
        cell.resetForWindowPool()
        list.append(cell)
        cells[cell.reuseKind] = list
    }

    func dequeue(kind: Int) -> SidebarRowCellView? {
        guard var list = cells[kind], !list.isEmpty else { return nil }
        let cell = list.removeLast()
        cells[kind] = list
        reuses += 1
        return cell
    }
}

/// The parts every sidebar cell shares: native-list bookkeeping, the row's
/// observation scope, its press/drag/hover recognizer, the reveal ring and the
/// drop preview. Subclasses draw their row in `render()`.
@MainActor
class SidebarRowCellView: NSView, SidebarNativeRowView {
    var entryID: SidebarNativeListEntry.ID?
    var reuseKind = 0
    var retainedForInteraction = false
    var contentRevision = 0
    var renderedKey: SidebarNativeListEntry.RenderKey?
    var onWindowAttachmentChanged: (() -> Void)?
    var sidebarRowAnimationLayer: CALayer? { layer }
    private lazy var attention = SidebarRowAttentionMotion { [weak self] in self?.layer }

    /// The row content, inset by the item's depth (TabRow's leading padding).
    let content = SidebarCellContentView()
    let interaction = SidebarRowInteractionView()
    private var revealRing: CALayer?
    private var combineHost: NSHostingView<AnyView>?
    var depth = 0 { didSet { if depth != oldValue { needsLayout = true } } }
    private(set) var environment = EnvironmentValues()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        content.wantsLayer = true
        content.onLayout = { [weak self] in self?.layoutContent() }
        addSubview(content)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }

    /// Leaves no binding behind: the next configure treats the cell as new
    /// (subclasses also clear their item, state and context).
    func resetForWindowPool() {
        entryID = nil
        renderedKey = nil
        contentRevision = Int.min
        onWindowAttachmentChanged = nil
    }

    /// Subclasses add their views below the interaction recognizer.
    func installInteractionOnTop() {
        content.addSubview(interaction, positioned: .above, relativeTo: nil)
    }

    func drawItemAttention(_ request: SidebarItemAttentionRequest, completion: @escaping (Bool) -> Void) {
        attention.draw(request, completion: completion)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { attention.viewDidDetach(self) }
        else if renderDeferred { renderNow() }
        onWindowAttachmentChanged?()
    }

    override func layout() {
        super.layout()
        let inset = CGFloat(depth) * CrackMetrics.indent
        content.frame = CGRect(x: inset, y: 0, width: max(0, bounds.width - inset), height: bounds.height)
        combineHost?.frame = bounds
    }

    /// Lays out the row content in `content.bounds`.
    func layoutContent() {
        interaction.frame = content.bounds
        if let revealRing { revealRing.frame = ringFrame(in: content.bounds) }
    }

    func ringFrame(in bounds: CGRect) -> CGRect {
        CGRect(x: 0, y: bounds.midY - SidebarRowVisuals.height / 2, width: bounds.width, height: SidebarRowVisuals.height)
    }

    // MARK: Binding and observation

    func beginBinding(environment: EnvironmentValues) {
        self.environment = environment
        // The window's appearance follows the sidebar's color scheme.
        isHidden = false
    }

    /// SwiftUI rows re-render when anything their body read changes. A cell
    /// renders inside the same kind of observation scope, so it reacts to the
    /// state it actually displays (its own SidebarRowState, its page title,
    /// its favicon), and to nothing else.
    private var renderGeneration = 0
    private var renderScheduled = false
    private var renderDeferred = false

    func renderNow() {
        renderScheduled = false
        renderDeferred = false
        renderGeneration += 1
        let generation = renderGeneration
        withObservationTracking {
            render()
        } onChange: { [weak self] in
            // willSet: the value is not written yet. Render later in this
            // run-loop turn, before Core Animation commits.
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated {
                    guard let self, self.renderGeneration == generation else { return }
                    // A pooled (detached) cell renders when it is attached or
                    // rebound, as a detached SwiftUI host does not update.
                    if self.window == nil { self.renderDeferred = true; return }
                    self.renderNow()
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        #if CRACK_SIDEBAR_LAB
        renderCount += 1
        #endif
    }

    #if CRACK_SIDEBAR_LAB
    private(set) var renderCount = 0
    #endif

    /// Coalesces local (non-observable) state changes, such as hover, and
    /// observed changes into one render per run-loop turn.
    func setNeedsRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.renderScheduled else { return }
                if self.window == nil { self.renderScheduled = false; self.renderDeferred = true; return }
                self.renderNow()
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    func render() {}

    // MARK: Shared decorations

    func setRevealRing(_ visible: Bool, color: NSColor) {
        if visible {
            let ring = revealRing ?? {
                let ring = CALayer()
                ring.borderWidth = 2
                ring.cornerRadius = 12
                ring.cornerCurve = .continuous
                content.layer?.addSublayer(ring)
                revealRing = ring
                return ring
            }()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ring.borderColor = color.cgColor
            ring.frame = ringFrame(in: content.bounds)
            // Above the row's own views, below the recognizer (hit testing
            // ignores layers).
            ring.zPosition = 10
            CATransaction.commit()
        } else if let ring = revealRing {
            ring.removeFromSuperlayer()
            revealRing = nil
        }
    }

    /// SidebarDropPreview: source/landing opacity and the delayed split preview.
    func applyDropPreview(state: SidebarRowState, isTab: Bool, item: SidebarItem,
                          context: SidebarRowCellContext) {
        let drop = state.drop
        let alpha: CGFloat = drop.combine != nil || drop.isLanding ? 0
            : (!isTab && state.isDragGroupMember ? 0.4 : 1)
        if content.alphaValue != alpha { content.alphaValue = alpha }
        if let combine = drop.combine, let target = context.store.item(item.id),
           let dragged = context.store.item(combine.dragged) {
            // Arc's TabCellView.splitPreviewView is lazy as well.
            let host = combineHost ?? {
                let host = SidebarCellPassthroughHost(rootView: AnyView(EmptyView()))
                host.sizingOptions = []
                addSubview(host, positioned: .above, relativeTo: content)
                combineHost = host
                return host
            }()
            host.rootView = AnyView(CombineDropPreview(kind: .split(leading: combine.leading), target: target,
                                                       dragged: dragged, depth: depth, palette: context.palette)
                .environment(\.self, environment)
                .environment(context.store).environment(context.ui)
                .environment(\.sidebarActions, context.actions)
                .focusEffectDisabled())
            host.frame = bounds
        } else if let host = combineHost {
            host.removeFromSuperview()
            combineHost = nil
        }
    }

    /// Arc's TabCellView.prepareForReuse also resets its split preview view.
    func clearDropPreview() {
        combineHost?.removeFromSuperview()
        combineHost = nil
        content.alphaValue = 1
    }
}

/// The cell's content container; its subclass owner lays out its subviews.
final class SidebarCellContentView: NSView {
    var onLayout: (() -> Void)?
    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// A SwiftUI preview that never takes input.
final class SidebarCellPassthroughHost: NSHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// AppKit owner of a row's rename field: the cells' counterpart of
/// SidebarTabRenameField, sharing its native field and coordinator.
@MainActor
final class SidebarCellRenameField {
    let session: SidebarRenameSession
    let field: SidebarRenameTextField
    private let coordinator: SidebarTabRenameField.Coordinator

    init(session: SidebarRenameSession, color: NSColor, font: NSFont, selectionBackground: NSColor?,
         usesTabTitleStyle: Bool, isCurrent: @escaping () -> Bool,
         onCommit: @escaping (String) -> Void, onCancel: @escaping () -> Void,
         in parent: NSView, below sibling: NSView?) {
        self.session = session
        coordinator = SidebarTabRenameField.Coordinator(session: session, isCurrent: isCurrent,
                                                        onCommit: onCommit, onCancel: onCancel)
        coordinator.updateSelectionBackground(selectionBackground)
        field = SidebarTabRenameField.makeField(session: session, color: color, font: font,
                                                clearsBackground: selectionBackground != nil,
                                                usesTabTitleStyle: usesTabTitleStyle)
        // Positioned once: moving an attached field reads as leaving its window.
        parent.addSubview(field, positioned: .below, relativeTo: sibling)
        coordinator.attach(field)
    }

    func update(color: NSColor, selectionBackground: NSColor?, isCurrent: @escaping () -> Bool,
                onCommit: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        SidebarTabRenameField.update(field, coordinator: coordinator, color: color, isCurrent: isCurrent,
                                     onCommit: onCommit, onCancel: onCancel, selectionBackground: selectionBackground)
    }

    func remove() {
        coordinator.detach()
        field.removeFromSuperview()
    }
}

/// SidebarIconButton(tabCloseGlyph:) as a native control: a 22 pt button with
/// Arc's close glyph, a 7 pt hover plate and the Arc tooltip.
final class SidebarCellCloseButton: NSButton {
    private let glyph = SidebarTabCloseGlyphView()
    private let tooltipView = SidebarTooltipTrackingView()
    private var tracking: NSTrackingArea?
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var hoverFill = NSColor.clear
    var onPress: () -> Void = {}

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        target = self
        action = #selector(pressed)
        wantsLayer = true
        addSubview(glyph)
        tooltipView.autoresizingMask = [.width, .height]
        tooltipView.setAccessibilityElement(false)
        addSubview(tooltipView)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { nil }

    func configure(isDark: Bool, isDeselect: Bool, hoverFill: NSColor, help: String,
                   tooltip: SidebarTooltipContent?) {
        glyph.configure(isDark: isDark, isDeselect: isDeselect)
        if self.hoverFill != hoverFill {
            self.hoverFill = hoverFill
            needsDisplay = true
        }
        tooltipView.content = tooltip
        setAccessibilityLabel(help)
    }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        window?.acceptsFirstMouseWithinBrowserWindowFamily == true
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }

    override func layout() {
        super.layout()
        glyph.frame = CGRect(x: bounds.midX - 7, y: bounds.midY - 7, width: 14, height: 14)
        tooltipView.frame = bounds
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if tracking == nil {
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { hovered = false }
    }
    override func viewDidHide() {
        super.viewDidHide()
        hovered = false
    }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (hovered ? hoverFill : .clear).cgColor
        }
        CATransaction.commit()
    }

    @objc private func pressed() { onPress() }
}

/// SidebarPeekBadgeView: a 24 pt GrayA4 plate with the Peek page's favicon.
final class SidebarCellPeekBadge: NSView {
    private let imageView = NSImageView()
    private static let bundle = Bundle(url: CrackIconResources.root.appendingPathComponent("ARCUI_ARCUI.bundle"))

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: SidebarPeekBadgeView.width, height: SidebarPeekBadgeView.width))
        wantsLayer = true
        imageView.wantsLayer = true
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.layer?.cornerRadius = 4
        imageView.layer?.masksToBounds = true
        addSubview(imageView)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }

    func configure(image: NSImage) {
        if imageView.image !== image { imageView.image = image }
    }

    override func layout() {
        super.layout()
        imageView.frame = CGRect(x: bounds.midX - 8, y: bounds.midY - 8, width: 16, height: 16)
    }

    override func updateLayer() {
        layer?.cornerRadius = 6
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (NSColor(named: "GrayA4", bundle: Self.bundle) ?? .clear).cgColor
        }
    }
}

/// The tab row's leading icon control. The row recognizer above it owns
/// presses; this view keeps the icon button's accessibility element and its
/// Reset Tab tooltip.
final class SidebarCellLeadingControl: NSView {
    private let tooltipView = SidebarTooltipTrackingView()
    var onPress: () -> Void = {}

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        tooltipView.autoresizingMask = [.width, .height]
        tooltipView.setAccessibilityElement(false)
        addSubview(tooltipView)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(label: String, tooltip: SidebarTooltipContent?) {
        setAccessibilityLabel(label)
        tooltipView.content = tooltip
    }

    override func layout() {
        super.layout()
        tooltipView.frame = bounds
    }

    override func accessibilityPerformPress() -> Bool {
        onPress()
        return true
    }
}
