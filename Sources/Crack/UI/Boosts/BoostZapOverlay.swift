import AppKit
import CrackCEF
import Observation
import SwiftUI

/// What the Zap overlay shows over the page, as in Arc.
@MainActor
@Observable
final class BoostZapOverlayModel {
    struct Picked: Equatable {
        var point: CGPoint
        var this: BoostSelectorCandidate
        var related: BoostSelectorCandidate?
    }

    /// The element under the pointer, in overlay points.
    var hoverRect: CGRect?
    /// The element that was clicked, awaiting "Zap this" / "Zap all related elements" / "Cancel".
    var picked: Picked?
    /// The candidate whose button the pointer is on, and where its matches are.
    var previewed: BoostSelectorCandidate?
    var previewRects: [CGRect] = []
    /// A zapped selector being shown again from the shelf, and where it is.
    var restoring: String?
    var restoreRects: [CGRect] = []
}

/// Runs Arc's SelectorPicker.js in the page and turns the pointer into highlights and zaps.
@MainActor
final class BoostZapOverlayController {
    let state = BoostZapOverlayModel()
    private let editor: BoostEditorModel
    private weak var browser: CrackBrowser?
    private let panel: NSPanel
    private var hoverPoint: CGPoint?
    private var hoverBusy = false
    private var closed = false
    private static let source: String? = {
        let url = CrackIconResources.root.appendingPathComponent("ARC_BoostsEditor.bundle/Contents/Resources/SelectorPicker.js")
        return try? String(contentsOf: url, encoding: .utf8)
    }()

    init(editor: BoostEditorModel, browser: CrackBrowser, onDone: @escaping () -> Void) {
        self.editor = editor
        self.browser = browser
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        // A clear window lets clicks on its transparent parts fall through to the page unless told otherwise.
        panel.ignoresMouseEvents = false
        panel.setAccessibilityIdentifier("crack-boost-zap-overlay")
        let view = BoostZapOverlayView(state: state, editor: editor, actions: .init(
            hover: { [weak self] in self?.hover($0) },
            click: { [weak self] in self?.pick(at: $0) },
            preview: { [weak self] in self?.preview($0) },
            zap: { [weak self] in self?.zap($0) },
            cancel: { [weak self] in self?.cancelPick() },
            restorePreview: { [weak self] in self?.previewRestore($0) },
            restore: { [weak self] in self?.restore($0) },
            done: onDone))
        let host = BoostZapHostingView(rootView: AnyView(view.focusEffectDisabled()))
        host.onScroll = { [weak self] event in self?.scroll(event) }
        panel.contentView = host
    }

    /// Covers the page: the browser's view, on screen.
    func attach(to window: NSWindow, below editorPanel: NSWindow) {
        layout()
        window.addChildWindow(panel, ordered: .above)
        // The editor stays on top of the overlay and clickable.
        window.removeChildWindow(editorPanel)
        window.addChildWindow(editorPanel, ordered: .above)
    }

    func layout() {
        guard !closed, let view = browser?.containerView, let window = view.window else { return }
        let frame = window.convertToScreen(view.convert(view.bounds, to: nil)).intersection(window.frame)
        if !frame.isEmpty, panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    func close() {
        guard !closed else { return }
        closed = true
        BoostRegistrar.shared.setPreviewedZap(nil, for: editor.boost.id)
        browser?.evaluateJavaScript(BoostZapPicker.uninstallCall) { _, _ in }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    // MARK: Page script

    private var zoom: CGFloat { BoostZapPicker.zoomFactor(level: browser?.zoomLevel() ?? 0) }

    /// Evaluates one call of the script, installing the script first when the page does not have it
    /// (a fresh page, or one that reloaded while the overlay was up).
    private func call(_ expression: String, retry: Bool = true, completion: @escaping (Any?) -> Void) {
        guard !closed, let browser else { completion(nil); return }
        browser.evaluateJavaScript(BoostZapPicker.guarded(expression)) { [weak self] value, _ in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if value as? String == BoostZapPicker.missing, retry, let source = Self.source {
                    browser.evaluateJavaScript(source + "; undefined") { _, _ in
                        MainActor.assumeIsolated { self.call(expression, retry: false, completion: completion) }
                    }
                } else {
                    completion(value as? String == BoostZapPicker.missing ? nil : value)
                }
            }
        }
    }

    // MARK: Pointer

    /// The shelf's strip at the bottom belongs to the shelf: nothing under it is highlighted or picked.
    static let shelfHeight: CGFloat = 54
    private func isOnShelf(_ point: CGPoint) -> Bool { point.y > panel.frame.height - Self.shelfHeight }

    /// Follows the pointer: one query in flight, and the newest position wins.
    private func hover(_ point: CGPoint?) {
        let point = point.flatMap { isOnShelf($0) ? nil : $0 }
        hoverPoint = point
        guard state.picked == nil else { return }
        guard let point else { state.hoverRect = nil; return }
        guard !hoverBusy else { return }
        hoverBusy = true
        let zoom = zoom
        call(BoostZapPicker.hoveredElementCall(at: BoostZapPicker.pagePoint(point, zoom: zoom))) { [weak self] value in
            guard let self else { return }
            self.hoverBusy = false
            if self.state.picked == nil, self.hoverPoint != nil {
                self.state.hoverRect = BoostZapPicker.hoveredElement(from: value).map { BoostZapPicker.viewRect($0.rect, zoom: zoom) }
            }
            if let latest = self.hoverPoint, latest != point { self.hover(latest) }
        }
    }

    private func pick(at point: CGPoint) {
        BoostZapTrace.log("pick \(point) picked=\(state.picked != nil)")
        guard state.picked == nil else { cancelPick(); return }
        guard !isOnShelf(point) else { return }
        let zoom = zoom
        call(BoostZapPicker.candidatesCall(at: BoostZapPicker.pagePoint(point, zoom: zoom))) { [weak self] value in
            guard let self else { return }
            let candidates = BoostZapPicker.candidates(from: value)
            BoostZapTrace.log("candidates \(candidates.map { "\($0.matches) \($0.selector)" }) raw=\(String(describing: value).prefix(200))")
            guard let this = BoostZapPicker.thisCandidate(in: candidates) else { return }
            self.state.picked = .init(point: point, this: this, related: BoostZapPicker.relatedCandidate(in: candidates))
            // Arc selects the first candidate as soon as they arrive.
            self.preview(this)
        }
    }

    private func preview(_ candidate: BoostSelectorCandidate?) {
        guard state.previewed != candidate else { return }
        state.previewed = candidate
        guard let candidate else { state.previewRects = []; return }
        rects(for: candidate.selector) { [weak self] rects in
            if self?.state.previewed == candidate { self?.state.previewRects = rects }
        }
    }

    private func rects(for selector: String, completion: @escaping ([CGRect]) -> Void) {
        let zoom = zoom
        call(BoostZapPicker.rectsCall(selector: selector)) { value in
            completion(BoostZapPicker.rects(from: value).map { BoostZapPicker.viewRect($0, zoom: zoom) })
        }
    }

    private func zap(_ candidate: BoostSelectorCandidate) {
        clearPick()
        editor.appendZap(candidate.selector)
    }

    private func cancelPick() {
        clearPick()
        if let point = hoverPoint { hover(point) }
    }

    private func clearPick() {
        state.picked = nil
        state.previewed = nil
        state.previewRects = []
        state.hoverRect = nil
    }

    // MARK: Shelf

    /// Hovering a zapped entry shows its elements again, dimmed around; leaving hides them again.
    private func previewRestore(_ selector: String?) {
        guard state.restoring != selector else { return }
        state.restoring = selector
        state.restoreRects = []
        BoostRegistrar.shared.setPreviewedZap(selector, for: editor.boost.id)
        guard let selector else { return }
        // The page lays the elements out again after the style change reaches it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.state.restoring == selector else { return }
            self.rects(for: selector) { [weak self] rects in
                if self?.state.restoring == selector { self?.state.restoreRects = rects }
            }
        }
    }

    private func restore(_ selector: String) {
        previewRestore(nil)
        editor.removeZap(selector)
    }

    /// The overlay covers the page, so the wheel is handed on to it; what was highlighted has moved.
    private func scroll(_ event: NSEvent) {
        guard let view = browser?.containerView, let window = view.window else { return }
        let target = view.hitTest(view.superview?.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil) ?? .zero)
        target?.scrollWheel(with: event)
        if state.picked != nil { clearPick() }
        state.hoverRect = nil
    }
}

/// Opt-in trace for isolated tests (CRACK_BOOST_ZAP_LOG=<file>): what the overlay received and decided.
enum BoostZapTrace {
    private static let path = ProcessInfo.processInfo.environment["CRACK_BOOST_ZAP_LOG"]
    static func log(_ line: @autoclosure () -> String) {
        guard let path, let data = (line() + "\n").data(using: .utf8) else { return }
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        guard let file = FileHandle(forWritingAtPath: path) else { return }
        defer { try? file.close() }
        _ = try? file.seekToEnd()
        try? file.write(contentsOf: data)
    }
}

/// Hands scroll events to the page under the overlay.
private final class BoostZapHostingView: NSHostingView<AnyView> {
    var onScroll: ((NSEvent) -> Void)?
    override func scrollWheel(with event: NSEvent) { onScroll?(event) }
    override func mouseDown(with event: NSEvent) {
        BoostZapTrace.log("host down \(convert(event.locationInWindow, from: nil)) hit=\(String(describing: hitTest(superview?.convert(event.locationInWindow, from: nil) ?? .zero).map { type(of: $0) }))")
        super.mouseDown(with: event)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct BoostZapOverlayActions {
    var hover: (CGPoint?) -> Void
    var click: (CGPoint) -> Void
    var preview: (BoostSelectorCandidate?) -> Void
    var zap: (BoostSelectorCandidate) -> Void
    var cancel: () -> Void
    var restorePreview: (String?) -> Void
    var restore: (String) -> Void
    var done: () -> Void
}

/// Colours are ARC_BoostsEditor's assets; sizes follow Arc's frames where recorded (Done 58.5×38,
/// shelf entries 38×38) and captures of its Zap mode otherwise.
struct BoostZapOverlayView: View {
    let state: BoostZapOverlayModel
    let editor: BoostEditorModel
    let actions: BoostZapOverlayActions

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                BoostZapPointerCatcher(hover: actions.hover, click: actions.click)
                highlights
                if state.restoring != nil { restoreDim(in: geometry.size) }
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(BoostEditorPalette.color("BoostsBlue"), lineWidth: 3)
                    .allowsHitTesting(false)
                shelf.frame(width: geometry.size.width, height: BoostZapOverlayController.shelfHeight)
                    .offset(y: geometry.size.height - BoostZapOverlayController.shelfHeight)
                if let picked = state.picked { popup(picked, in: geometry.size) }
            }
        }
        .environment(\.colorScheme, .light)
    }

    @ViewBuilder private var highlights: some View {
        let yellow = BoostEditorPalette.color("BoostsYellow")
        if state.picked != nil {
            ForEach(Array(state.previewRects.enumerated()), id: \.offset) { _, rect in
                Rectangle().fill(yellow.opacity(0.75)).frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
            .allowsHitTesting(false)
        } else if let rect = state.hoverRect {
            Rectangle().fill(yellow.opacity(0.75))
                .overlay(Rectangle().strokeBorder(yellow, lineWidth: 1.5))
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .allowsHitTesting(false)
        }
    }

    /// The page dims and the elements of the hovered entry stay clear.
    private func restoreDim(in size: CGSize) -> some View {
        Canvas { context, _ in
            var path = Path(CGRect(origin: .zero, size: size))
            for rect in state.restoreRects { path.addRect(rect) }
            context.fill(path, with: .color(.black.opacity(0.35)), style: FillStyle(eoFill: true))
        }
        .allowsHitTesting(false)
    }

    private var shelf: some View {
        HStack(spacing: 8) {
            ForEach(editor.boost.data.zaps, id: \.self) { selector in
                BoostZapShelfEntry(selector: selector, hover: { actions.restorePreview($0 ? selector : nil) },
                                   restore: { actions.restore(selector) })
            }
            if !editor.boost.data.zaps.isEmpty {
                Group {
                    if let restoring = state.restoring { Text("Restore \(restoring)") }
                    else { Label("Click to unzap", systemImage: "arrow.left") }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(BoostEditorPalette.color("BoostsBlue").opacity(0.45))
                .lineLimit(1)
                .padding(.leading, 6)
            }
            Spacer(minLength: 8)
            Button(action: actions.done) {
                Text("Done").font(.system(size: 13, weight: .semibold)).foregroundStyle(BoostEditorPalette.foreground)
                    .frame(width: 58.5, height: 38)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(red: 0.93, green: 0.92, blue: 1)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false)
        }
        .padding(.horizontal, 12)
        .overlay {
            if editor.boost.data.zaps.isEmpty {
                (Text("Click elements on the page to ") + Text("Zap").fontWeight(.heavy) + Text(" them"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BoostEditorPalette.color("BoostsBlue").opacity(0.45))
                    .allowsHitTesting(false)
            }
        }
    }

    private func popup(_ picked: BoostZapOverlayModel.Picked, in size: CGSize) -> some View {
        let shown = state.previewed ?? picked.this
        let width: CGFloat = picked.related == nil ? 200 : 416, height: CGFloat = 90
        let x = min(max(8, picked.point.x - width / 2), max(8, size.width - width - 8))
        let y = min(max(8, picked.point.y - 12), max(8, size.height - height - 62))
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                BoostZapChoiceButton(title: "Zap this", fill: BoostEditorPalette.color("BoostsRed"),
                                     hover: { if $0 { actions.preview(picked.this) } }) { actions.zap(picked.this) }
                if let related = picked.related {
                    BoostZapChoiceButton(title: "Zap all related elements", fill: BoostEditorPalette.color("BoostsOrange"), wide: true,
                                         hover: { actions.preview($0 ? related : picked.this) }) { actions.zap(related) }
                }
                BoostZapChoiceButton(title: "Cancel", fill: Color(white: 0.36), hover: { _ in }, action: actions.cancel)
            }
            .padding(8)
            HStack(spacing: 8) {
                Text("\(shown.matches)").foregroundStyle(Color.black.opacity(0.45))
                Text(shown.selector).foregroundStyle(Color.black.opacity(0.6)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .font(.system(size: 10, design: .monospaced))
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(Color.black.opacity(0.06))
        }
        .frame(width: width)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 10, y: 3)
        .offset(x: x, y: y)
        .accessibilityIdentifier("crack-boost-zap-choice")
    }
}

/// The page-sized layer under the overlay's controls: reports where the pointer is and where it clicked,
/// in points from the top left.
private struct BoostZapPointerCatcher: NSViewRepresentable {
    let hover: (CGPoint?) -> Void
    let click: (CGPoint) -> Void

    func makeNSView(context: Context) -> Catcher { Catcher(hover: hover, click: click) }
    func updateNSView(_ view: Catcher, context: Context) { view.hover = hover; view.click = click }

    final class Catcher: NSView {
        var hover: (CGPoint?) -> Void
        var click: (CGPoint) -> Void
        private var down: CGPoint?

        init(hover: @escaping (CGPoint?) -> Void, click: @escaping (CGPoint) -> Void) {
            self.hover = hover
            self.click = click
            super.init(frame: .zero)
            // A faint veil, so every point of the overlay belongs to it for the window server as well.
            wantsLayer = true
            layer?.backgroundColor = NSColor(white: 1, alpha: 0.01).cgColor
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        private func location(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
        override func mouseEntered(with event: NSEvent) { hover(location(event)) }
        override func mouseMoved(with event: NSEvent) { hover(location(event)) }
        override func mouseExited(with event: NSEvent) { hover(nil) }
        override func mouseDown(with event: NSEvent) { down = location(event); BoostZapTrace.log("catcher down \(location(event))") }
        override func mouseUp(with event: NSEvent) {
            let up = location(event)
            BoostZapTrace.log("catcher up \(up)")
            if let down, hypot(up.x - down.x, up.y - down.y) < 4 { click(up) }
            down = nil
        }
    }
}

private struct BoostZapChoiceButton: View {
    let title: String
    let fill: Color
    var wide = false
    let hover: (Bool) -> Void
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.white)
                .frame(maxWidth: wide ? .infinity : nil, alignment: .leading)
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill).brightness(hovered ? -0.06 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hovered = $0; hover($0) }
    }
}

/// One zapped selector on the shelf: hover previews it, click brings it back.
private struct BoostZapShelfEntry: View {
    let selector: String
    let hover: (Bool) -> Void
    let restore: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: restore) {
            Image(systemName: "square.slash").font(.system(size: 14, weight: .medium))
                .foregroundStyle(BoostEditorPalette.foreground)
                .frame(width: 38, height: 38)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(red: 0.93, green: 0.92, blue: 1)).brightness(hovered ? -0.05 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hovered = $0; hover($0) }
        .accessibilityLabel("Restore \(selector)")
    }
}
