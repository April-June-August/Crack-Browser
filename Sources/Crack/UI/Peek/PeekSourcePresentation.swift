import AppKit
import QuartzCore

/// The page behind Peek is downscaled: centered scale (W-18)/W, (H-18)/H,
/// opacity .3. CEF owns a separate NSWindow; apply the same pane-space
/// transform to its root layer and the native toolbar. Neither viewport nor
/// browser is replaced.
@MainActor
protocol PeekSourceHost: AnyObject {
    /// The pane cards the window shows.
    var peekSourceCards: [any PeekSourceCard] { get }
    /// The separate native window of a tab's Chromium page, if it has one.
    func peekSourcePageWindow(for tabID: UUID) -> NSWindow?
}

/// A pane card that can show the tab behind a Peek.
@MainActor
protocol PeekSourceCard: NSView {
    var tabID: UUID { get }
    var peekPresentationActive: Bool { get set }
}

@MainActor
final class PeekSourcePresentation {
    private struct Entry {
        let view: NSView
        let anchor: CGPoint
        let position: CGPoint
        let transform: CATransform3D
        let opacity: Float
    }
    private weak var owner: (any PeekSourceHost)?
    private let sourceID: UUID
    private var entries: [Entry] = []
    private var cards: [any PeekSourceCard] = []
    private(set) var backgroundViews: [PeekBackgroundView] = []
    var backgroundAction: () -> Void = {}
    var blocksInput: Bool { !backgroundViews.isEmpty }
    private(set) var restored = true

    init(owner: any PeekSourceHost, sourceID: UUID) { self.owner = owner; self.sourceID = sourceID }

    func setDownscaled(_ downscaled: Bool, animated: Bool) {
        guard let owner else { return }
        let spring: ContentSpring = downscaled ? .peekDismiss : .peekPresent
        if downscaled, entries.isEmpty {
            cards = owner.peekSourceCards.filter { $0.tabID == sourceID }
            for card in cards {
                remember(card)
                if let view = owner.peekSourcePageWindow(for: card.tabID)?.contentView {
                    remember(view); card.peekPresentationActive = true
                }
            }
            restored = false
        }
        // Arc's source-pane DimState installs a FirstResponderAcceptingView
        // above its contents. A clear window above a separate Chromium window
        // cannot provide that input boundary: WindowServer can skip its clear
        // pixels. Install the same boundary in both native content roots.
        if downscaled { installBackgroundViews() }
        else { removeBackgroundViews() }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for entry in entries {
            guard let layer = entry.view.layer else { continue }
            let fromTransform = layer.presentation()?.transform ?? layer.transform
            let fromOpacity = layer.presentation()?.opacity ?? layer.opacity
            let card = cards.first { $0 === entry.view || owner.peekSourcePageWindow(for: $0.tabID)?.contentView === entry.view }
            var target = entry.transform
            if downscaled, let card, card.bounds.width > 18, card.bounds.height > 18 {
                let sx = (card.bounds.width - 18) / card.bounds.width
                let sy = (card.bounds.height - 18) / card.bounds.height
                target = CATransform3DMakeScale(sx, sy, 1)
                if entry.view !== card, let w = entry.view.window, let parent = card.window {
                    let page = w.convertToScreen(entry.view.convert(entry.view.bounds, to: nil))
                    let pane = parent.convertToScreen(card.convert(card.bounds, to: nil))
                    target.m41 = (page.midX - pane.midX) * (sx - 1)
                    target.m42 = (page.midY - pane.midY) * (sy - 1) * (entry.view.isFlipped ? -1 : 1)
                }
            }
            layer.transform = target
            layer.opacity = downscaled ? 0.3 : entry.opacity
            if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let transform = spring.animation(keyPath: "transform", from: 0, to: 1)
                transform.fromValue = NSValue(caTransform3D: fromTransform)
                transform.toValue = NSValue(caTransform3D: target)
                layer.add(transform, forKey: "crack.peek.source.transform")
                layer.add(spring.animation(keyPath: "opacity", from: Double(fromOpacity), to: Double(layer.opacity)), forKey: "crack.peek.source.opacity")
            } else {
                layer.removeAnimation(forKey: "crack.peek.source.transform")
                layer.removeAnimation(forKey: "crack.peek.source.opacity")
            }
        }
        CATransaction.commit()
    }

    private func installBackgroundViews() {
        for entry in entries where !backgroundViews.contains(where: { $0.superview === entry.view }) {
            let background = PeekBackgroundView(frame: entry.view.bounds)
            background.autoresizingMask = [.width, .height]
            background.mouseDownAction = { [weak self] in self?.backgroundAction() }
            entry.view.addSubview(background, positioned: .above, relativeTo: nil)
            backgroundViews.append(background)
        }
    }

    private func removeBackgroundViews() {
        for view in backgroundViews { view.removeFromSuperview() }
        backgroundViews.removeAll()
    }

    /// Called before the shell's child-window activation workaround. Chromium
    /// must not become key before the source background accepts this press.
    /// Other panes, the sidebar and unrelated windows keep their own events.
    func containsSourceEvent(_ event: NSEvent) -> Bool {
        guard blocksInput, let target = event.window, let owner else { return false }
        if target === owner.peekSourcePageWindow(for: sourceID) { return true }
        return cards.contains { card in
            card.window === target && card.bounds.contains(card.convert(event.locationInWindow, from: nil))
        }
    }

    private func remember(_ view: NSView) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        entries.append(Entry(view: view, anchor: layer.anchorPoint, position: layer.position,
                             transform: layer.transform, opacity: layer.opacity))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let old = layer.anchorPoint
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.position.x += (0.5 - old.x) * layer.bounds.width
        layer.position.y += (0.5 - old.y) * layer.bounds.height
        CATransaction.commit()
    }

    func restore() {
        removeBackgroundViews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for entry in entries {
            guard let layer = entry.view.layer else { continue }
            layer.removeAnimation(forKey: "crack.peek.source.transform")
            layer.removeAnimation(forKey: "crack.peek.source.opacity")
            layer.transform = entry.transform; layer.opacity = entry.opacity
            let old = layer.anchorPoint
            layer.anchorPoint = entry.anchor
            layer.position.x += (entry.anchor.x - old.x) * layer.bounds.width
            layer.position.y += (entry.anchor.y - old.y) * layer.bounds.height
        }
        for card in cards { card.peekPresentationActive = false }
        CATransaction.commit()
        entries.removeAll(); cards.removeAll(); restored = true
    }
}

/// Arc's source background is responder accepting and calls its left-down
/// action. Absorb the remaining events at CEF's native boundary: forwarding to
/// Chromium's parent responder would expose the covered page. Arc's modal host
/// separately has empty mouse/scroll handlers (1.170 and 1.171).
final class PeekBackgroundView: NSView {
    var mouseDownAction: () -> Void = {}
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        window?.acceptsFirstMouseWithinBrowserWindowFamily == true
    }
    override func mouseDown(with event: NSEvent) { mouseDownAction() }
    override func mouseUp(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func rightMouseDragged(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func otherMouseDragged(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}
