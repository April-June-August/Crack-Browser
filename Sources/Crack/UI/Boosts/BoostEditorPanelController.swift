import AppKit
import CrackCEF
import SwiftUI

/// The floating editor beside the page. Arc's is a 183×588 panel at the web area's right edge
/// (observed 10 pt in from the edge and 97 pt below the area's top in a 1512×949 window).
@MainActor
final class BoostEditorPanelController {
    enum Anchor {
        /// The tab whose page is being boosted. The editor closes when that tab stops showing the host.
        case tab(UUID)
        /// The Peek the Library opened for the Boost. The editor closes with it, and takes it along.
        case peek(PeekController)
    }

    let model: BoostEditorModel
    let anchor: Anchor
    private weak var owner: MainWindowController?
    private let panel: NSPanel
    private var zapOverlay: BoostZapOverlayController?
    private var closed = false

    init(owner: MainWindowController, boost: Boost, anchor: Anchor) {
        self.owner = owner
        self.anchor = anchor
        model = BoostEditorModel(boost: boost)
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: BoostEditorMetrics.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.setAccessibilityIdentifier("boostsEditor")
        var actions = BoostEditorActions()
        actions.close = { [weak self] in self?.close() }
        actions.rename = { [weak self] in
            guard let self else { return }
            BoostDialogs.rename(self.model.boost.id, in: self.owner?.window)
        }
        actions.delete = { [weak self] in
            guard let self else { return }
            BoostDialogs.confirmDelete(self.model.boost.id, in: self.owner?.window)
        }
        actions.allBoosts = { [weak self] in self?.owner?.showLibrary(section: .boosts) }
        let host = NSHostingView(rootView: BoostEditorView(model: model, actions: actions).focusEffectDisabled())
        host.frame = NSRect(origin: .zero, size: BoostEditorMetrics.size)
        panel.contentView = host
        model.onFinished = { [weak self] in self?.close() }
        model.onZappingChanged = { [weak self] in self?.setZapping($0) }
        if let window = owner.window {
            layout()
            window.addChildWindow(panel, ordered: .above)
        }
    }

    var boostID: UUID { model.boost.id }
    var host: String { model.boost.hostPattern }

    /// Keeps the panel at the content area's right edge, inside it.
    func layout() {
        guard !closed, let owner, let window = owner.window else { return }
        let container = owner.shell.contentContainer
        let content = window.convertToScreen(container.convert(container.bounds, to: nil)).intersection(window.frame)
        guard !content.isEmpty else { return }
        let size = BoostEditorMetrics.size
        let x = max(content.minX + 10, content.maxX - 10 - size.width)
        // 97 pt below the top where the area is tall enough; otherwise as high as fits.
        let y = max(content.minY + 10, content.maxY - 97 - size.height)
        let frame = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        zapOverlay?.layout()
    }

    /// The page the Boost is being edited on.
    private var browser: CrackBrowser? {
        switch anchor {
        case .tab(let id): owner?.browsers.runtime(for: id)?.browser
        case .peek(let peek): peek.browser
        }
    }

    /// Zap mode puts the picking overlay over the page, under this panel.
    private func setZapping(_ on: Bool) {
        zapOverlay?.close()
        zapOverlay = nil
        guard on, !closed else { return }
        guard let browser, let window = owner?.window else { model.zapping = false; return }
        let overlay = BoostZapOverlayController(editor: model, browser: browser) { [weak self] in self?.model.zapping = false }
        overlay.attach(to: window, below: panel)
        zapOverlay = overlay
    }

    /// Closes the panel. A Peek opened for the Boost goes with it, as in Arc.
    func close(dismissingPeek: Bool = true) {
        guard !closed else { return }
        closed = true
        zapOverlay?.close()
        zapOverlay = nil
        model.invalidate()
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if case .peek(let peek) = anchor, dismissingPeek { peek.dismissImmediately() }
        owner?.boostEditorDidClose(self)
    }
}
