import AppKit
import SwiftUI

extension MediaCaptureIndicator {
    /// System orange and system green, the colors of the macOS and iOS
    /// privacy indicators. They follow the appearance and Increase Contrast.
    var nsColor: NSColor {
        switch self {
        case .microphone: return .systemOrange
        case .camera: return .systemGreen
        }
    }
}

/// A capture dot: a white disc `dimension` wide, the indicator color inset
/// by `stroke`, and `padding` of empty space on every side.
struct MediaCaptureDotMetrics: Equatable {
    var dimension: CGFloat
    var stroke: CGFloat
    var padding: CGFloat
    var showsShadow = false

    /// The square the dot occupies in a row, padding included.
    var side: CGFloat { dimension + 2 * padding }

    static let sidebarRow = MediaCaptureDotMetrics(dimension: 8, stroke: 1, padding: 3)
    static let favorite = MediaCaptureDotMetrics(dimension: 8, stroke: 1, padding: 0)
    static let tabSwitcher = MediaCaptureDotMetrics(dimension: 20, stroke: 3, padding: 0, showsShadow: true)
}

/// The dot as a layer-backed view. It never takes input and does not animate.
@MainActor
final class MediaCaptureDotView: NSView {
    let metrics: MediaCaptureDotMetrics
    private let backgroundLayer = CALayer()
    private let foregroundLayer = CALayer()

    var indicator: MediaCaptureIndicator = .camera {
        didSet { if indicator != oldValue { needsDisplay = true } }
    }

    init(metrics: MediaCaptureDotMetrics) {
        self.metrics = metrics
        super.init(frame: CGRect(x: 0, y: 0, width: metrics.side, height: metrics.side))
        wantsLayer = true
        layer?.addSublayer(backgroundLayer)
        layer?.addSublayer(foregroundLayer)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: metrics.side, height: metrics.side) }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateLayer() {
        var color = NSColor.clear.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { color = indicator.nsColor.cgColor }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.backgroundColor = NSColor.white.cgColor
        foregroundLayer.backgroundColor = color
        backgroundLayer.shadowColor = NSColor.black.cgColor
        backgroundLayer.shadowOpacity = metrics.showsShadow ? 0.15 : 0
        backgroundLayer.shadowRadius = metrics.showsShadow ? 1 : 0
        backgroundLayer.shadowOffset = metrics.showsShadow ? CGSize(width: 0, height: isFlipped ? 1 : -1) : .zero
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        let outer = CGRect(x: bounds.midX - metrics.dimension / 2, y: bounds.midY - metrics.dimension / 2,
                           width: metrics.dimension, height: metrics.dimension)
        let inner = outer.insetBy(dx: metrics.stroke, dy: metrics.stroke)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.frame = outer
        backgroundLayer.cornerRadius = outer.height / 2
        foregroundLayer.frame = inner
        foregroundLayer.cornerRadius = inner.height / 2
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// The same dot for SwiftUI surfaces.
struct MediaCaptureDot: View {
    let indicator: MediaCaptureIndicator
    var metrics = MediaCaptureDotMetrics.sidebarRow

    var body: some View {
        Circle().fill(.white)
            .overlay { Circle().fill(Color(nsColor: indicator.nsColor)).padding(metrics.stroke) }
            .frame(width: metrics.dimension, height: metrics.dimension)
            .shadow(color: .black.opacity(metrics.showsShadow ? 0.15 : 0), radius: metrics.showsShadow ? 1 : 0, x: 0, y: 1)
            .padding(metrics.padding)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
