import AppKit

/// Lives in the shell's top scrim, outside the clipped Chromium pane. It never
/// participates in hit testing, so the existing window-edge drag still works.
final class LoadingIndicatorView: NSView {
    private let track = CALayer()
    private let fill = CALayer()
    private let bar = CAShapeLayer()
    private var state: LoadingIndicatorState?
    private var timer: Timer?
    private var lastPhase: LoadingIndicatorState.Phase?
    private var observers: [NSObjectProtocol] = []
    var presented = false { didSet { if oldValue != presented { updateScheduling() } } }
    private(set) var renderedSample: LoadingIndicatorState.Sample?
    var isTicking: Bool { timer != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        track.masksToBounds = true
        track.actions = ["bounds": NSNull(), "cornerRadius": NSNull(), "transform": NSNull(), "position": NSNull()]
        fill.actions = ["opacity": NSNull(), "backgroundColor": NSNull()]
        bar.actions = ["strokeStart": NSNull(), "strokeEnd": NSNull(), "opacity": NSNull(), "strokeColor": NSNull()]
        layer?.addSublayer(track)
        track.addSublayer(fill)
        track.addSublayer(bar)
        fill.frame = CGRect(x: 0, y: 0, width: 128, height: 4)
        bar.frame = fill.frame
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 2)); path.addLine(to: CGPoint(x: 128, y: 2))
        bar.path = path; bar.lineWidth = 4; bar.fillColor = nil
        setAccessibilityElement(false)
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification] {
            let center = name == NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
                ? NSWorkspace.shared.notificationCenter : NotificationCenter.default
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                if name == NSWorkspace.accessibilityDisplayOptionsDidChangeNotification {
                    self?.stopTimer()
                    self?.track.removeAllAnimations(); self?.bar.removeAllAnimations()
                }
                self?.updateScheduling()
            })
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        timer?.invalidate()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateScheduling() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        render()
    }
    override func layout() { super.layout(); track.position = CGPoint(x: bounds.midX, y: bounds.midY) }

    /// Arc's AppKit scrim receives BaseAssets.ForegroundPrimary, independently
    /// of WindowTheme's tinted semantic palette. Preserve the catalog spaces
    /// and alpha; layer opacity is applied separately below.
    private var foregroundColor: NSColor {
        if effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
            return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: CGFloat(Float(0.8)))
        }
        return NSColor(displayP3Red: 14 / 255, green: 15 / 255, blue: 16 / 255,
                       alpha: CGFloat(Float(0.9)))
    }

    func bind(_ state: LoadingIndicatorState?) {
        if self.state !== state {
            self.state = state
            lastPhase = nil
            track.removeAllAnimations(); bar.removeAllAnimations()
        }
        updateScheduling()
    }

    private var canRender: Bool {
        presented && window != nil && window?.isMiniaturized == false
            && window?.occlusionState.contains(.visible) == true
    }
    private func updateScheduling() {
        isHidden = !presented || state == nil
        guard canRender, state != nil else { stopTimer(); return }
        render()
        guard renderedSample?.needsFrames == true else { stopTimer(); return }
        guard timer == nil else { return }
        // Reduce Motion retains a static loading mark; poll only for timeout.
        let interval = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.25 : 1 / 60.0
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.render()
            if self.renderedSample?.needsFrames != true { self.stopTimer() }
        }
        timer.tolerance = interval * 0.1
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func stopTimer() { timer?.invalidate(); timer = nil }

    private func render() {
        guard let state else { return }
        let sample = state.sample(at: ProcessInfo.processInfo.systemUptime)
        renderedSample = sample
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let color = foregroundColor
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if lastPhase != sample.phase {
            let newBounds = CGRect(x: 0, y: 0, width: sample.width, height: sample.height)
            let opacity: Float = sample.phase == .progressCarousel ? 0.92 : 0
            if lastPhase != nil, !reduceMotion, canRender {
                springAnimation(track, key: "bounds", to: NSValue(rect: newBounds))
                springAnimation(track, key: "cornerRadius", to: NSNumber(value: sample.height / 2))
                springAnimation(bar, key: "opacity", to: NSNumber(value: opacity))
            }
            track.bounds = newBounds; track.cornerRadius = sample.height / 2
            bar.opacity = opacity
            lastPhase = sample.phase
        }
        fill.backgroundColor = color.cgColor; bar.strokeColor = color.cgColor
        if reduceMotion {
            track.transform = CATransform3DIdentity
            fill.opacity = sample.phase == .hidden ? 0 : 0.5
            bar.opacity = 0
        } else {
            bar.opacity = sample.phase == .progressCarousel ? 0.92 : 0
            track.transform = CATransform3DMakeScale(sample.scale, sample.scale, 1)
            // The native top-scrim view model initializes its separate SwiftUI
            // foregroundPrimaryColor to clear. Its brightness is zero in this
            // path, even when the actual stroke resource resolves to white.
            fill.opacity = Float(max(0, min(1, sample.fillOpacity(brightness: 0))))
            bar.strokeStart = sample.strokeStart; bar.strokeEnd = sample.strokeEnd
        }
        CATransaction.commit()
    }
    private func springAnimation(_ layer: CALayer, key: String, to value: Any) {
        let animation = CASpringAnimation(keyPath: key)
        animation.mass = 1
        animation.stiffness = pow(2 * .pi / 0.8, 2)
        animation.damping = 4 * .pi * 0.92 / 0.8
        animation.fromValue = (layer.presentation() ?? layer).value(forKeyPath: key)
        animation.toValue = value
        animation.duration = animation.settlingDuration
        layer.add(animation, forKey: key)
    }
}
