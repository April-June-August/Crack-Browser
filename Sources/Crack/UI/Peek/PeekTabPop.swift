import AppKit
import QuartzCore

/// Arc's WindowLayoutController applies one centered, linear, autoreversing
/// transform to its destination content container after promoting a Peek.
@MainActor
enum PeekTabPop {
    private static let scale: CGFloat = 1.015
    private static let duration: CFTimeInterval = 0.12
    private static let animationKey = "crack.peek.tab-pop"

    static func play(in container: NSView, page: NSView, uncoloredUnderlay: NSView?) {
        guard let window = container.window, let pageWindow = page.window else { return }
        let containerBounds = window.convertToScreen(container.convert(container.bounds, to: nil))
        let pageBounds = pageWindow.convertToScreen(page.convert(page.bounds, to: nil))
        guard !containerBounds.isEmpty, !pageBounds.isEmpty else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        animate(container.layer, offset: .zero)
        // CEF's child window cannot inherit the shell's transform. Give its
        // layer the same visual center and clock without resizing the viewport.
        animate(page.layer,
                offset: CGPoint(x: pageBounds.midX - containerBounds.midX,
                                y: (pageBounds.midY - containerBounds.midY) * (page.isFlipped ? -1 : 1)))
        // If the renderer has not reported a canvas color, avoid exposing
        // the pane's default white backing around the clipped child window.
        if let underlay = uncoloredUnderlay?.layer {
            let hide = CABasicAnimation(keyPath: "opacity")
            hide.fromValue = 0
            hide.toValue = 0
            hide.duration = 2 * duration
            underlay.add(hide, forKey: animationKey)
        }
        CATransaction.commit()
    }

    private static func animate(_ layer: CALayer?, offset: CGPoint) {
        guard let layer else { return }
        let centerOffset = CGPoint(
            x: offset.x + (layer.anchorPoint.x - 0.5) * layer.bounds.width,
            y: offset.y + (layer.anchorPoint.y - 0.5) * layer.bounds.height
        )
        var pop = CATransform3DMakeScale(scale, scale, 1)
        pop.m41 = (scale - 1) * centerOffset.x
        pop.m42 = (scale - 1) * centerOffset.y

        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = NSValue(caTransform3D: layer.transform)
        animation.toValue = NSValue(caTransform3D: CATransform3DConcat(layer.transform, pop))
        animation.duration = duration
        animation.autoreverses = true
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        layer.add(animation, forKey: animationKey)
    }
}
