import AppKit
import QuartzCore
import SwiftUI

/// SidebarSectionHeaderView's separate highlight layer in Manage Spaces.
struct ManagedSpaceHeaderHighlight: NSViewRepresentable {
    var isHighlighted: Bool

    func makeNSView(context: Context) -> ManagedSpaceHeaderHighlightView {
        let view = ManagedSpaceHeaderHighlightView(frame: .zero)
        view.setHighlighted(isHighlighted)
        return view
    }

    func updateNSView(_ view: ManagedSpaceHeaderHighlightView, context: Context) {
        view.setHighlighted(isHighlighted)
    }
}

final class ManagedSpaceHeaderHighlightView: NSView {
    let highlightLayer = CALayer()
    private var hasInitialValue = false
    private var highlighted = false

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        highlightLayer.cornerRadius = 8
        highlightLayer.cornerCurve = .continuous
        highlightLayer.opacity = 0
        layer?.addSublayer(highlightLayer)
        updateColor()
    }

    required init?(coder: NSCoder) { return nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Native inset: top=contentInset.top-4, left=8,
        // bottom=contentInset.bottom-4, right=8. Manage uses (6,14,2,12).
        highlightLayer.frame = CGRect(x: bounds.minX + 8, y: bounds.minY + 2,
                                      width: max(0, bounds.width - 16), height: bounds.height)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    func setHighlighted(_ value: Bool) {
        guard !hasInitialValue || highlighted != value else { return }
        let animate = hasInitialValue
        hasInitialValue = true
        highlighted = value
        let target: Float = value ? 1 : 0
        let start = highlightLayer.presentation()?.opacity ?? highlightLayer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlightLayer.opacity = target
        CATransaction.commit()
        if animate {
            // Explicit layer animation adapts native NSAnimationContext's
            // duration/ease-out while preserving interruption from presentation.
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = start
            animation.toValue = target
            animation.duration = 0.1
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            highlightLayer.add(animation, forKey: "opacity")
        }
    }

    private func updateColor() {
        let bundle = Bundle(url: CrackIconResources.root.appendingPathComponent("ARCClients_BaseAssets.bundle"))
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            highlightLayer.backgroundColor = NSColor(named: "SidebarItemBackground", bundle: bundle)?.cgColor
            CATransaction.commit()
        }
    }
}
