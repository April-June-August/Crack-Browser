import AppKit
import QuartzCore

/// Arc's launch highlight for browser windows. A light band sweeps vertically
/// across the window, revealing a thin white rounded outline as it passes,
/// while a soft white sheen crosses the content. Both overlays sit above the
/// window's content and are removed afterwards; the window itself does not
/// move or fade.
@MainActor
enum WindowLaunchShimmer {
    static let outlineDuration: TimeInterval = 0.65
    static let sheenDuration: TimeInterval = 0.45

    /// Adds both overlays to the window's content view and removes them once
    /// the longer sweep has finished.
    static func play(on window: NSWindow, completion: (() -> Void)? = nil) {
        let size = window.frame.size
        let outline = makeOutline(size: size, duration: outlineDuration)
        window.contentView?.addSubview(outline)
        let sheen = makeSheen(size: size, duration: sheenDuration)
        window.contentView?.addSubview(sheen)
        DispatchQueue.main.asyncAfter(deadline: .now() + outlineDuration) {
            outline.removeFromSuperview()
            sheen.removeFromSuperview()
            completion?()
        }
    }

    /// A 2pt white continuous-corner outline, masked by a clear-black-clear
    /// gradient so that only the band currently passing is visible.
    static func makeOutline(size: CGSize, duration: TimeInterval) -> NSView {
        let view = NSView(frame: CGRect(origin: .zero, size: size))
        view.wantsLayer = true
        view.layer?.borderColor = CGColor.white
        view.layer?.borderWidth = 2
        view.layer?.cornerRadius = 10
        view.layer?.cornerCurve = .continuous
        let mask = CAGradientLayer()
        mask.frame = CGRect(origin: .zero, size: size)
        mask.colors = [NSColor.clear, NSColor.black, NSColor.clear].map(\.cgColor)
        view.layer?.mask = mask
        mask.add(sweep(duration: duration, height: size.height), forKey: nil)
        return view
    }

    /// A transparent-white-transparent gradient band, 40% white at its centre.
    static func makeSheen(size: CGSize, duration: TimeInterval) -> NSView {
        let view = NSView(frame: CGRect(origin: .zero, size: size))
        view.wantsLayer = true
        let gradient = CAGradientLayer()
        gradient.frame = view.frame
        gradient.colors = [0, 0.4, 0].map { NSColor.white.withAlphaComponent($0).cgColor }
        view.layer?.addSublayer(gradient)
        gradient.add(sweep(duration: duration, height: size.height), forKey: nil)
        return view
    }

    /// Moves a full-height gradient from one height below the view to half a
    /// height beyond its far edge, so the band enters and leaves completely.
    static func sweep(duration: TimeInterval, height: CGFloat) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: "position.y")
        animation.duration = duration
        animation.fromValue = -height
        animation.toValue = height * 1.5
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return animation
    }
}
