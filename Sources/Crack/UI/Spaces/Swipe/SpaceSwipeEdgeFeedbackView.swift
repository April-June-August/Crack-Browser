import AppKit
import Observation
import SwiftUI

/// Colors of Arc's Space swipe edge feedback, from the sidebar's semantic
/// palette: `gradientKeyColor = maxContrastColor.withAlpha(0.22)`; the
/// progress view uses `iconTint = progress = maxContrastColor` and
/// `activatedIconTint = background = cutoutColor`. The static
/// `AddSpacePlus*` assets are only the pre-subscription defaults.
struct SpaceSwipeEdgeFeedbackColors: Equatable {
    var maxContrast: NSColor
    var cutout: NSColor

    init(maxContrast: NSColor, cutout: NSColor) {
        self.maxContrast = maxContrast
        self.cutout = cutout
    }

    init(palette: SpacePalette) {
        self.init(maxContrast: NSColor(palette.maxContrast), cutout: NSColor(palette.cutout))
    }

    var gradientKey: NSColor { maxContrast.withAlphaComponent(0.22) }
    var iconTint: NSColor { maxContrast }
    var progress: NSColor { maxContrast }
    var activatedIconTint: NSColor { cutout }
    var background: NSColor { cutout }
}

/// Native layer rendering with a SwiftUI animation clock. Arc uses Motion for
/// the same independently interruptible presentation spring; its 0.4 response
/// and 0.8 damping ratio are preserved here rather than a guessed duration.
/// Arc hosts this view in the sidebar (`SidebarView.trailingEdgeFeedbackView`),
/// an 85pt strip pinned to the sidebar's trailing, top and bottom edges.
@MainActor
final class SpaceSwipeEdgeFeedbackView: NSView {
    private let presentation = EdgeFeedbackPresentation()
    private var host: NSHostingView<EdgeFeedbackBody>!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        host = NSHostingView(rootView: EdgeFeedbackBody(presentation: presentation))
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(amount: Double, progress: Double, activated: Bool, colors: SpaceSwipeEdgeFeedbackColors) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            presentation.amount = amount
            presentation.progress = progress
            presentation.activated = activated
            presentation.colors = colors
        }
    }

    func animateReturn() {
        let omega = 2 * Double.pi / 0.4
        withAnimation(.interpolatingSpring(mass: 1, stiffness: omega * omega,
                                          damping: 2 * 0.8 * omega)) {
            presentation.amount = 0
        }
    }
}

@MainActor @Observable
private final class EdgeFeedbackPresentation {
    var amount = 0.0
    var progress = 0.0
    var activated = false
    var colors = SpaceSwipeEdgeFeedbackColors(maxContrast: .white, cutout: .black)
}

private struct EdgeFeedbackBody: View {
    let presentation: EdgeFeedbackPresentation
    var body: some View {
        EdgeFeedbackAnimatedSurface(amount: presentation.amount, progress: presentation.progress,
                                    activated: presentation.activated, colors: presentation.colors)
    }
}

private struct EdgeFeedbackAnimatedSurface: View, Animatable {
    var amount: Double
    let progress: Double
    let activated: Bool
    let colors: SpaceSwipeEdgeFeedbackColors
    var animatableData: Double {
        get { amount }
        set { amount = newValue }
    }
    var body: some View {
        EdgeFeedbackLayerSurface(amount: amount, progress: progress,
                                 activated: activated, colors: colors)
    }
}

private struct EdgeFeedbackLayerSurface: NSViewRepresentable {
    let amount: Double
    let progress: Double
    let activated: Bool
    let colors: SpaceSwipeEdgeFeedbackColors
    func makeNSView(context: Context) -> EdgeFeedbackLayerView { EdgeFeedbackLayerView() }
    func updateNSView(_ view: EdgeFeedbackLayerView, context: Context) {
        view.configure(amount: amount, progress: progress, activated: activated, colors: colors)
    }
}

/// Arc's edge feedback and circular progress views. The progress view's
/// layout runs without actions; its activation change is outside that
/// transaction, so the progress line width uses Core Animation's implicit
/// action, the icon tint changes inside a 0.05s implicit `NSAnimationContext`
/// group, and only activation bounces.
@MainActor
private final class EdgeFeedbackLayerView: NSView {
    private static let iconSide: CGFloat = 30
    private static let progressLineWidth: CGFloat = 2.5

    private let gradient = CAGradientLayer()
    private let shadowLayer = CALayer()
    private let progressContainer = NSView()
    private let ring = CAShapeLayer()
    private let icon = NSImageView()
    private var amount = 0.0
    private var progress = 0.0
    private var activated = false
    private var colors: SpaceSwipeEdgeFeedbackColors?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        // Radial, start (0.5,0.5), end y 1.
        gradient.type = .radial
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 0, y: 1)
        layer?.addSublayer(gradient)
        // A separate shadow layer, so the activation bounce never scales the shadow:
        // black, opacity 0.3, radius 1.5, offset (0,-1).
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = 0.3
        shadowLayer.shadowRadius = 1.5
        shadowLayer.shadowOffset = CGSize(width: 0, height: -1)
        layer?.addSublayer(shadowLayer)
        progressContainer.wantsLayer = true
        progressContainer.layer?.cornerRadius = Self.iconSide / 2
        progressContainer.layer?.masksToBounds = true
        addSubview(progressContainer)
        ring.fillColor = nil
        ring.lineWidth = Self.progressLineWidth
        ring.lineCap = .round
        ring.strokeEnd = 0
        progressContainer.layer?.addSublayer(ring)
        // SF "plus", 16pt medium.
        icon.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
        icon.imageScaling = .scaleNone
        icon.wantsLayer = true
        progressContainer.addSubview(icon)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(amount: Double, progress: Double, activated: Bool, colors: SpaceSwipeEdgeFeedbackColors) {
        let activationChanged = self.activated != activated
        let colorsChanged = self.colors != colors
        self.amount = amount
        self.progress = progress
        self.activated = activated
        self.colors = colors
        if colorsChanged { applyColors() }
        if activationChanged { applyActivation(animated: true) }
        needsLayout = true
    }

    /// Colors are applied without an activation bounce.
    private func applyColors() {
        guard let colors else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let resolved = effectiveAppearance
        resolved.performAsCurrentDrawingAppearance {
            gradient.colors = [colors.gradientKey.cgColor, colors.gradientKey.withAlphaComponent(0).cgColor]
            ring.strokeColor = colors.progress.cgColor
            progressContainer.layer?.backgroundColor = colors.background.cgColor
        }
        icon.contentTintColor = activated ? colors.activatedIconTint : colors.iconTint
        CATransaction.commit()
    }

    private func applyActivation(animated: Bool) {
        guard let colors else { return }
        let lineWidth = CGFloat(SpaceSwipeEdgeFeedbackGeometry.progressLineWidth(
            activated: activated, iconSide: Double(Self.iconSide), lineWidth: Double(Self.progressLineWidth)))
        // Arc sets the progress layer's lineWidth outside any disabled-action
        // transaction; Core Animation's default action is 0.25s with the
        // default media timing. Crack updates arrive through a SwiftUI host,
        // so the same default action is made explicit (transport adaptation).
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.25)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .default))
        ring.lineWidth = lineWidth
        CATransaction.commit()
        let tint = activated ? colors.activatedIconTint : colors.iconTint
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.allowsImplicitAnimation = true
                context.duration = 0.05
                icon.contentTintColor = tint
            }
        } else {
            icon.contentTintColor = tint
        }
        if animated && activated { animateActivationBounce() }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = CGRect(x: SpaceSwipeEdgeFeedbackGeometry.gradientX(width: bounds.width, amount: amount),
                                y: bounds.minY, width: bounds.width * 2, height: bounds.height)
        gradient.opacity = Float(SpaceSwipeEdgeFeedbackGeometry.gradientOpacity(amount: amount))
        let side = Self.iconSide
        let frame = CGRect(x: SpaceSwipeEdgeFeedbackGeometry.iconX(width: bounds.width, amount: amount),
                           y: (bounds.height - side) / 2, width: side, height: side)
        shadowLayer.frame = frame
        shadowLayer.shadowPath = CGPath(ellipseIn: CGRect(origin: .zero, size: frame.size), transform: nil)
        progressContainer.frame = frame
        progressContainer.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        progressContainer.layer?.position = CGPoint(x: frame.midX, y: frame.midY)
        // The progress layer is inset by half the configured line width. The ring
        // starts at 12 o'clock and grows counter-clockwise, as in Arc.
        let inset = Self.progressLineWidth / 2
        let ringBounds = progressContainer.bounds.insetBy(dx: inset, dy: inset)
        ring.frame = progressContainer.bounds
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: ringBounds.midX, y: ringBounds.midY), radius: ringBounds.width / 2,
                    startAngle: .pi / 2, endAngle: .pi / 2 + 2 * .pi, clockwise: false)
        ring.path = path
        ring.strokeEnd = min(1, max(0, progress))
        let opacity = SpaceSwipeEdgeFeedbackGeometry.iconOpacity(amount: amount)
        shadowLayer.opacity = Float(opacity)
        progressContainer.alphaValue = opacity
        icon.frame = progressContainer.bounds
        CATransaction.commit()
    }

    /// Transform scale 1.15, duration 0.07, begin +0.05, ease-out, autoreverse, on
    /// the container layer that also carries the background.
    private func animateActivationBounce() {
        let animation = CABasicAnimation(keyPath: "transform")
        animation.toValue = NSValue(caTransform3D: CATransform3DMakeScale(1.15, 1.15, 1))
        animation.duration = 0.07
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animation.repeatCount = 1
        animation.beginTime = CACurrentMediaTime() + 0.05
        animation.autoreverses = true
        animation.isRemovedOnCompletion = true
        progressContainer.layer?.add(animation, forKey: "bounceAnimation")
    }
}
