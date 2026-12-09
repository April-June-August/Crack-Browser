import AppKit
import SwiftUI

/// Arc SidebarUI.TabHighlightView's developerTab layers. The containing row
/// decides whether this state is present; selection is not a drawing input.
struct SidebarDeveloperRing: NSViewRepresentable {
    func makeNSView(context: Context) -> SidebarDeveloperRingView { SidebarDeveloperRingView() }
    func updateNSView(_ view: SidebarDeveloperRingView, context: Context) { view.needsDisplay = true }
}

enum SidebarDeveloperRingMetrics {
    static let lineWidth: CGFloat = 2
    static let cornerRadius: CGFloat = 11
    static let blackOpacity: Float = 0.8

    static func pathRect(in bounds: CGRect) -> CGRect { bounds.insetBy(dx: 1, dy: 1) }
    static func dashLength(in bounds: CGRect) -> CGFloat {
        let rect = pathRect(in: bounds)
        let divisions: CGFloat = rect.width >= 346 ? 100 : (rect.width >= 210 ? 80 : 60)
        return (2 * rect.width + 2 * rect.height - 88 + 22 * .pi) / divisions
    }
}

final class SidebarDeveloperRingView: NSView {
    let yellowRing = CAShapeLayer()
    let blackRing = CAShapeLayer()

    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for ring in [yellowRing, blackRing] {
            ring.lineWidth = SidebarDeveloperRingMetrics.lineWidth
            ring.fillColor = nil
            layer?.addSublayer(ring)
        }
        blackRing.opacity = SidebarDeveloperRingMetrics.blackOpacity
        updateLayer()
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        // Hosting invalidations can happen outside AppKit's layout transaction.
        // Suppressing implicit layer actions is a transport adaptation; the Arc
        // path/dashes below are independent of an animation's presentation state.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let rect = SidebarDeveloperRingMetrics.pathRect(in: bounds)
        guard rect.width > 0, rect.height > 0 else {
            yellowRing.path = nil
            blackRing.path = nil
            CATransaction.commit()
            return
        }
        let path = NSBezierPath(roundedRect: rect, xRadius: 11, yRadius: 11).cgPath
        for ring in [yellowRing, blackRing] {
            ring.frame = bounds
            ring.path = path
            ring.contentsScale = window?.backingScaleFactor ?? 2
        }
        let dash = NSNumber(value: Double(SidebarDeveloperRingMetrics.dashLength(in: bounds)))
        blackRing.lineDashPattern = [dash, dash]
        CATransaction.commit()
    }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            yellowRing.strokeColor = NSColor.systemYellow.cgColor
            blackRing.strokeColor = NSColor.black.cgColor
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
