import AppKit
import Observation
import SwiftUI

@MainActor
protocol CommandBarTextInput: AnyObject {
    @discardableResult func synchronizeFromController(focus: Bool) -> Bool
}

/// State + behaviour of the ⌘T / ⌘L bar. The panel and SwiftUI view read
/// from here; MainWindowController owns commits.
@MainActor
@Observable
final class CommandBarController {
    var isOpen = false
    var mode: CommandBarMode = .newTab
    var query = ""
    var result = SuggestionResult()
    var selectedIndex = 0
    /// Text pushed into the field from outside (prefill); bump version to apply.
    var fieldText = ""
    var fieldTextVersion = 0
    /// nil is ordinary select-all prefill; a transferred editor preserves its
    /// UTF-16 selection so continued typing appends instead of replacing it.
    var fieldTextSelection: NSRange?
    var allowCompletion = true
    /// Text shown in the field while arrowing through rows (Chrome/Arc fill the
    /// field with the selected row); nil shows what was typed. Bump version to apply.
    var previewText: String?
    var previewVersion = 0
    /// Layout hints set by the window controller before opening.
    var panelWidth: CGFloat = CrackMetrics.commandBarWidth
    /// Little's empty editor is the window content; after navigation the same
    /// editor floats over the page. Both use the themed 50-point cell layout.
    var isLittleWindow = false
    var fillsLittleWindow = false
    /// The centred bar uses Arc's PopoverBackgroundView chrome and layer shadow.
    var usesFloatingChrome: Bool { !fillsLittleWindow }
    /// The shadow margin the panel currently has: Arc's full shadow extent,
    /// clipped to the browser window (see `CommandBarPanel.placeBar`).
    private(set) var shadowOutsets = NSEdgeInsets()
    var isNewTabPlaceholderActive: Bool { isOpen && mode == .newTab }
    var highlight: Color = .accentColor.opacity(0.4)
    var focusedSpaceID: UUID?
    var spaceName: (UUID) -> String = { _ in "" }
    /// The native editor participates synchronously in toolbar handoff. Waiting
    /// for a SwiftUI update can send the next key to an old field editor.
    @ObservationIgnored weak var nativeTextInput: (any CommandBarTextInput)?

    let engine: SuggestionEngine
    unowned let store: SidebarStore
    var onCommit: (Suggestion?, String, CommandBarMode, Bool) -> Void = { _, _, _, _ in }
    var onClose: () -> Void = {}
    @ObservationIgnored private(set) var isCommitting = false
    /// Arc searches off the main thread: its sources work on a serial
    /// userInteractive queue and the output returns to the main queue.
    @ObservationIgnored private let searchQueue = DispatchQueue(label: "crack.command-bar.search", qos: .userInteractive)
    /// The typed query's search while its results are still being computed.
    @ObservationIgnored private var pendingSearch: (search: SuggestionSearch, allowCompletion: Bool, token: SuggestionSearchToken)?

    init(engine: SuggestionEngine, store: SidebarStore) {
        self.engine = engine
        self.store = store
        CommandInputTrace.installIfEnabled()
    }

    func applyShadowOutsets(_ outsets: NSEdgeInsets) {
        if !NSEdgeInsetsEqual(outsets, shadowOutsets) { shadowOutsets = outsets }
    }

    /// Resolve at display time as well as candidate creation. Binding changes
    /// must not require retyping the query or reset the selected suggestion.
    func trailingText(for suggestion: Suggestion) -> String? {
        if case .command(let id) = suggestion.kind {
            return engine.bindings.validShortcut(for: id)?.display
        }
        return suggestion.trailing
    }

    var placeholder: String {
        switch mode {
        case .newTab: return "Search or Enter URL…"
        case .editURL: return "Edit URL or search…"
        }
    }

    func open(mode: CommandBarMode, prefill: String?) {
        CommandInputTrace.record("controller.open.begin", controller: self,
                                 values: ["prefillUTF16": (prefill as NSString?)?.length ?? 0])
        self.mode = mode
        query = prefill ?? ""
        fieldText = query
        fieldTextSelection = nil
        fieldTextVersion += 1
        allowCompletion = false
        selectedIndex = 0
        previewText = nil
        cancelSearch()
        result = engine.suggestions(for: query, mode: mode, currentTabID: store.selectedTabID)
        isOpen = true
        synchronizeNativeTextInput()
        CommandInputTrace.record("controller.open.end", controller: self)
    }

    /// Replace the typed text (scripting / tests).
    func setQuery(_ text: String, selection: NSRange? = nil, allowCompletion: Bool = true) {
        CommandInputTrace.record("controller.setQuery", controller: self,
                                 values: ["incomingUTF16": (text as NSString).length])
        fieldText = text
        fieldTextSelection = selection
        fieldTextVersion += 1
        update(query: text, allowCompletion: allowCompletion)
        synchronizeNativeTextInput()
    }

    @discardableResult
    func synchronizeNativeTextInput(focus: Bool = false) -> Bool {
        let ready = nativeTextInput?.synchronizeFromController(focus: focus) ?? false
        CommandInputTrace.record("controller.sync.return", controller: self,
                                 values: ["focus": focus ? 1 : 0, "ready": ready ? 1 : 0])
        return ready
    }

    func update(query newQuery: String, allowCompletion: Bool) {
        cancelSearch()
        query = newQuery
        self.allowCompletion = allowCompletion
        result = engine.suggestions(for: newQuery, mode: mode, currentTabID: store.selectedTabID)
        if !allowCompletion { result.inlineCompletion = nil }
        selectedIndex = 0
        previewText = nil
    }

    /// Typing does not wait for results. Like Arc, each change takes the new
    /// query at once, starts its search and replaces the one in flight; the rows
    /// change when that search's output arrives.
    private func search(query newQuery: String, allowCompletion: Bool) {
        cancelSearch()
        query = newQuery
        self.allowCompletion = allowCompletion
        selectedIndex = 0
        previewText = nil
        // The replaced query's completion must not be applied to the new text.
        if result.inlineCompletion != nil { result.inlineCompletion = nil }
        let search = engine.search(for: newQuery, mode: mode, currentTabID: store.selectedTabID)
        guard search.typed != nil else {
            result = SuggestionResult(query: search.query)
            return
        }
        let token = SuggestionSearchToken()
        pendingSearch = (search, allowCompletion, token)
        searchQueue.async { [weak self] in
            guard let result = SuggestionEngine.result(of: search, isCancelled: { token.isCancelled }) else { return }
            DispatchQueue.main.async {
                guard let self, self.pendingSearch?.token === token else { return }
                self.finishSearch(result)
            }
        }
    }

    private func finishSearch(_ output: SuggestionResult) {
        guard let pending = pendingSearch else { return }
        pendingSearch = nil
        var output = output
        if !pending.allowCompletion { output.inlineCompletion = nil }
        result = output
    }

    private func cancelSearch() {
        pendingSearch?.token.cancel()
        pendingSearch = nil
    }

    /// Selection, completion and Return act on the typed query's rows, so an
    /// output still being computed is produced at once. This is Crack's rule:
    /// Arc's state has a `pendingSelection` whose handling is unresolved.
    func finishPendingSearch() {
        guard let pending = pendingSearch else { return }
        pending.token.cancel()
        if let output = SuggestionEngine.result(of: pending.search) { finishSearch(output) }
    }

    /// Keep the draft used by a newly realized field current without bumping
    /// its external-write version and echoing a keystroke back into the editor.
    func updateFromEditor(_ text: String, selection: NSRange, allowCompletion: Bool) {
        CommandInputTrace.record("controller.updateFromEditor", controller: self,
                                 values: ["incomingUTF16": (text as NSString).length,
                                          "selectionLocation": selection.location,
                                          "selectionLength": selection.length])
        fieldText = text
        fieldTextSelection = selection
        search(query: text, allowCompletion: allowCompletion)
    }

    func moveSelection(by delta: Int) {
        finishPendingSearch()
        guard !result.items.isEmpty else { return }
        let n = result.items.count
        selectedIndex = ((selectedIndex + delta) % n + n) % n
        // The top row is what was typed (plus its inline completion).
        previewText = selectedIndex == 0 ? nil : fillText(for: result.items[selectedIndex])
        previewVersion += 1
    }

    /// What the field shows for a selected row: the address for pages, the
    /// query for searches, the name for commands.
    private func fillText(for s: Suggestion) -> String {
        if s.id == "typed" { return query }
        switch s.kind {
        case .search, .command, .switchSpace, .moveToSpace, .openFolder, .moveToFolder:
            return s.title
        case .switchToTab, .archived, .history, .navigate, .topDomain:
            guard let url = s.url else { return s.title }
            var t = url
            for p in ["https://www.", "http://www.", "https://", "http://"] where t.hasPrefix(p) { t = String(t.dropFirst(p.count)); break }
            if t.hasSuffix("/") { t.removeLast() }
            return t
        }
    }

    /// Accept the inline completion (Tab / →).
    func acceptCompletion() -> Bool {
        finishPendingSearch()
        guard let c = result.inlineCompletion else { return false }
        fieldText = c
        fieldTextSelection = nil
        fieldTextVersion += 1
        update(query: c, allowCompletion: false)
        synchronizeNativeTextInput()
        return true
    }

    func commit(forceNewTab: Bool) {
        CommandInputTrace.record("controller.commit", controller: self,
                                 values: ["forceNewTab": forceNewTab ? 1 : 0])
        finishPendingSearch()
        let selected = result.items.indices.contains(selectedIndex) ? result.items[selectedIndex] : nil
        var typed = query
        // Enter on the typed row with an inline completion goes to the completion.
        if selectedIndex == 0, let c = result.inlineCompletion, selected?.id == "typed" { typed = c }
        isCommitting = true
        defer { isCommitting = false }
        close()
        onCommit(selected, typed, mode, forceNewTab)
    }

    func commit(_ suggestion: Suggestion) {
        CommandInputTrace.record("controller.commitSuggestion", controller: self)
        isCommitting = true
        defer { isCommitting = false }
        close()
        onCommit(suggestion, query, mode, false)
    }

    func close() {
        CommandInputTrace.record("controller.close", controller: self)
        guard isOpen else { return }
        cancelSearch()
        isOpen = false
        onClose()
    }
}

/// Borderless floating panel that can take keyboard focus.
final class CommandBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Transparent margin around the bar for its in-panel layer shadow.
    private(set) var barOutsets = NSEdgeInsets()
    /// A press in that margin. Arc's centred bar sits over a popover backdrop,
    /// so an outside press dismisses it rather than reaching the page.
    var onMarginMouseDown: () -> Void = {}

    /// Position the bar itself; the panel grows by `outsets`. The floating
    /// style draws Arc's layer shadow, so the window-server shadow (which also
    /// paints a dark rim around a borderless window) is turned off.
    /// Places the bar for `controller`. The centred bar (floating chrome)
    /// gets Arc's shadow margin clipped to `window`; other styles keep the
    /// window-server shadow and no margin.
    func placeBar(_ bar: NSRect, in window: NSRect, controller: CommandBarController) {
        let outsets = controller.usesFloatingChrome
            ? CommandBarStyle.outsets(CommandBarStyle.shadowOutsets, for: bar, clippedTo: window)
            : NSEdgeInsets()
        controller.applyShadowOutsets(outsets)
        setBarFrame(bar, outsets: outsets, floating: controller.usesFloatingChrome)
    }

    func setBarFrame(_ bar: NSRect, outsets: NSEdgeInsets = NSEdgeInsets(), floating: Bool = false,
                     display: Bool = true) {
        barOutsets = outsets
        if hasShadow == floating { hasShadow = !floating }
        setFrame(NSRect(x: bar.minX - outsets.left, y: bar.minY - outsets.bottom,
                        width: bar.width + outsets.left + outsets.right,
                        height: bar.height + outsets.top + outsets.bottom), display: display)
    }

    /// The bar's rect in screen coordinates, excluding the shadow margin.
    var barFrame: NSRect {
        NSRect(x: frame.minX + barOutsets.left, y: frame.minY + barOutsets.bottom,
               width: frame.width - barOutsets.left - barOutsets.right,
               height: frame.height - barOutsets.top - barOutsets.bottom)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let local = event.locationInWindow
            let bar = NSRect(x: barOutsets.left, y: barOutsets.bottom,
                             width: frame.width - barOutsets.left - barOutsets.right,
                             height: frame.height - barOutsets.top - barOutsets.bottom)
            if !NSEdgeInsetsEqual(barOutsets, NSEdgeInsets()), !bar.contains(local) {
                onMarginMouseDown()
                return
            }
        default: break
        }
        super.sendEvent(event)
    }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 680, height: 60),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        animationBehavior = .utilityWindow
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
    }
}
