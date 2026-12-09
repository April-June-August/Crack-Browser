import AppKit
import SwiftUI

/// AppTray's colored reveal state precedes its selected developer state.
/// Callers supply only the ordinary-tab developer predicate established here.
enum FavoriteDeveloperRingPredicate {
    static func shouldShow(isSelected: Bool, isDeveloperTab: Bool, isRevealHighlighted: Bool) -> Bool {
        isSelected && isDeveloperTab && !isRevealHighlighted
    }
}

/// AppTrayItemHighlightRingView differs from the list's developer ring: its
/// black stroke is solid, and its opaque system-yellow foreground has 6/6 dashes.
struct FavoriteDeveloperRing: NSViewRepresentable {
    @Environment(\.displayScale) private var displayScale

    func makeNSView(context: Context) -> FavoriteDeveloperRingView { FavoriteDeveloperRingView() }
    func updateNSView(_ view: FavoriteDeveloperRingView, context: Context) {
        view.renderScale = displayScale
        view.needsLayout = true
        view.needsDisplay = true
    }
}

enum FavoriteDeveloperRingMetrics {
    static let lineWidth: CGFloat = 2
    static let cornerRadius: CGFloat = 11
    static let dashPattern: [NSNumber] = [6, 6]

    static func path(in bounds: CGRect) -> CGPath {
        Path(roundedRect: bounds.insetBy(dx: 1, dy: 1),
             cornerSize: CGSize(width: cornerRadius, height: cornerRadius), style: .continuous).cgPath
    }
}

final class FavoriteDeveloperRingView: NSView {
    let blackRing = CAShapeLayer()
    let yellowRing = CAShapeLayer()
    var renderScale: CGFloat = 1

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
        for ring in [blackRing, yellowRing] {
            ring.lineWidth = FavoriteDeveloperRingMetrics.lineWidth
            ring.fillColor = nil
            layer?.addSublayer(ring)
        }
        yellowRing.lineDashPattern = FavoriteDeveloperRingMetrics.dashPattern
        updateLayer()
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let local = CGRect(origin: .zero, size: bounds.size)
        let path = local.width > 2 && local.height > 2 ? FavoriteDeveloperRingMetrics.path(in: local) : nil
        let scale = window?.backingScaleFactor ?? renderScale
        for ring in [blackRing, yellowRing] {
            ring.frame = bounds
            ring.path = path
            ring.contentsScale = scale.isFinite && scale > 0 ? scale : 1
        }
    }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            blackRing.strokeColor = NSColor.black.cgColor
            yellowRing.strokeColor = NSColor.systemYellow.cgColor
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
}
