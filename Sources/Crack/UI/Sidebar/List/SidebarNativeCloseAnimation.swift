import AppKit
import QuartzCore

/// Only a dedicated sidebar row may receive the native close-button bounce.
/// The list's stable hosting view supplies its own layer through this boundary.
@MainActor
protocol SidebarRowAnimationHosting: AnyObject {
    var sidebarRowAnimationLayer: CALayer? { get }
}

@MainActor
enum SidebarNativeCloseAnimation {
    static func rowLayer(from anchor: NSView?) -> CALayer? {
        var ancestor = anchor
        while let view = ancestor {
            if let host = view as? any SidebarRowAnimationHosting { return host.sidebarRowAnimationLayer }
            ancestor = view.superview
        }
        return nil
    }

    /// Deselecting a cell bounces it to scale 0.9 before sending the action,
    /// leaving CABasicAnimation's timing/duration unspecified.
    static func deselect(from anchor: NSView?) {
        guard let layer = rowLayer(from: anchor) else { return }
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = NSValue(caTransform3D: CATransform3DMakeAffineTransform(
            CGAffineTransform(scaleX: 0.9, y: 0.9)))
        animation.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        let frame = layer.frame
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.frame = frame
        layer.add(animation, forKey: "transform")
    }
}

@MainActor
enum SidebarNativePressAnimation {
    static let key = "press_bounce"

    static func setPressed(_ pressed: Bool, on layer: CALayer) {
        // Center, scale to .992 and spring back from the current presentation value.
        let center = CGPoint(x: 0.5, y: 0.5)
        if layer.anchorPoint != center {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let frame = layer.frame
            layer.anchorPoint = center
            layer.frame = frame
            CATransaction.commit()
        }

        // Compose with the host's independent horizontal attention offset.
        let animation = CASpringAnimation(keyPath: "transform.scale")
        let frequency = 2 * Double.pi / 0.2
        animation.stiffness = animation.mass * frequency * frequency
        animation.damping = 2 * 0.5 * animation.mass * frequency
        animation.duration = animation.settlingDuration
        animation.fromValue = layer.presentation()?.value(forKeyPath: "transform.scale") ?? 1.0
        animation.toValue = pressed ? 0.992 : 1.0
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = !pressed
        layer.add(animation, forKey: key)
    }
}
