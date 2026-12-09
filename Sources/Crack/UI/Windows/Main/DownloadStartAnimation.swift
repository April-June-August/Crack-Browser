import AppKit
import SwiftUI

/// Arc's download projectile and temporary hidden-sidebar bin.
@MainActor
enum DownloadStartAnimation {
    static func present(in window: NSWindow, from sourceRect: CGRect,
                        showsBin: Bool, palette: SpacePalette) {
        guard window.isVisible, !window.isMiniaturized,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let bounds = window.frame
        let sourceOnScreen = window.convertToScreen(sourceRect)
        let source = CGPoint(x: sourceOnScreen.midX - bounds.minX + 15,
                             y: sourceOnScreen.midY - bounds.minY - 15)
        let existing = window.childWindows?.first { $0 is DownloadFlightPanel } as? DownloadFlightPanel
        guard existing?.ending != true,
              let flight = Flight(source: source, height: bounds.height,
                                  showsBin: existing?.bin != nil || (existing == nil && showsBin)) else { return }

        let panel = existing ?? DownloadFlightPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                                                     backing: .buffered, defer: false)
        if existing == nil {
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = true
            panel.isReleasedWhenClosed = false
            panel.contentView = NSView(frame: CGRect(origin: .zero, size: bounds.size))
            if flight.showsBin {
                let bin = BinMotion()
                let host = NSHostingView(rootView: DownloadBin(motion: bin, height: bounds.height, palette: palette))
                host.sizingOptions = []
                host.frame = panel.contentView?.bounds ?? .zero
                panel.contentView?.addSubview(host)
                panel.bin = bin
                panel.motion.move(bin.track, to: 53)
            }
            window.addChildWindow(panel, ordered: .above)
        }
        guard let container = panel.contentView else { return }
        let exitTrack = flight.showsBin ? FlightMotion.Track(position: 0) : nil
        let host = NSHostingView(rootView: Projectile(flight: flight, palette: palette, exitTrack: exitTrack))
        host.sizingOptions = []
        host.frame = container.bounds
        container.addSubview(host)
        panel.orderFront(nil)
        if let bin = panel.bin, let exitTrack {
            let group = panel.hiddenFlights
            group.enter()
            DispatchQueue.main.asyncAfter(deadline: .now() + flight.exitTime) { [weak panel] in
                panel?.motion.move(exitTrack, to: -133)
                group.leave()
            }
            if existing == nil {
                group.notify(queue: .main) { [weak panel, weak bin] in
                    guard let panel, let bin else { return }
                    panel.ending = true
                    panel.motion.move(bin.track, to: -80) { [weak panel] in panel?.finish() }
                }
            }
        } else {
            Task { @MainActor [weak panel, weak host] in
                try? await Task.sleep(for: .seconds(flight.arrivalTime + 2 / 15))
                host?.removeFromSuperview()
                if panel?.contentView?.subviews.isEmpty == true { panel?.finish() }
            }
        }
    }

    private final class DownloadFlightPanel: NSPanel {
        lazy var motion = FlightMotion.forCurrentDisplay()
        let hiddenFlights = DispatchGroup()
        var ending = false
        var bin: BinMotion?

        func finish() {
            parent?.removeChildWindow(self)
            close()
        }
    }

    private struct Flight {
        let source: CGPoint
        let height: CGFloat
        let showsBin: Bool
        let verticalVelocity: Double
        let horizontalVelocity: Double
        let arrivalTime: Double
        private let gravity = 2648.7

        var exitTime: Double { arrivalTime + 1 }

        init?(source: CGPoint, height: CGFloat, showsBin: Bool) {
            guard source.x.isFinite, source.y.isFinite, height.isFinite, height > 0 else { return nil }
            self.source = source
            self.height = height
            self.showsBin = showsBin
            let target = showsBin ? CGPoint(x: 62, y: 70) : CGPoint(x: 32, y: 40)
            verticalVelocity = 1600 - 1100 * source.y / height
            let discriminant = verticalVelocity * verticalVelocity - 2 * gravity * (target.y - source.y)
            guard discriminant >= 0 else { return nil }
            arrivalTime = (verticalVelocity + sqrt(discriminant)) / gravity
            guard arrivalTime.isFinite, arrivalTime > 0 else { return nil }
            horizontalVelocity = (target.x - source.x) / arrivalTime
        }

        func point(at time: Double) -> CGPoint {
            if showsBin && time > arrivalTime {
                let t = time - arrivalTime
                let bounceX = FlightSpring(initial: 62, target: 70, velocity: horizontalVelocity,
                                           response: 0.48, damping: 0.72)
                let bounceY = FlightSpring(initial: 70, target: 70, velocity: verticalVelocity - gravity * arrivalTime,
                                           response: 0.48, damping: 0.72)
                return CGPoint(x: bounceX.sample(at: t).position, y: height - bounceY.sample(at: t).position)
            }
            let y = source.y + verticalVelocity * time - gravity * time * time / 2
            return CGPoint(x: source.x + horizontalVelocity * time, y: height - y)
        }

        func scale(at time: Double) -> CGSize {
            let apex = verticalVelocity / gravity
            if time < apex {
                let rising = time / apex
                return CGSize(width: 0.8 + 0.8 * rising, height: 1.2 + 0.4 * rising)
            }
            let falling = ((showsBin ? min(time, arrivalTime) : time) - apex) / (arrivalTime - apex)
            let scale = max(0, 1.6 - (showsBin ? 0.9 : 1.3) * falling)
            return CGSize(width: scale, height: scale)
        }
    }

    private struct FlightSpring {
        let initial: Double
        let target: Double
        let velocity: Double
        let response: Double
        let damping: Double

        func sample(at time: Double) -> (position: Double, velocity: Double) {
            let omega = 2 * Double.pi / response
            let decay = omega * damping
            let frequency = omega * sqrt(1 - damping * damping)
            let delta = initial - target
            let sineCoefficient = (velocity + decay * delta) / frequency
            let sine = sin(frequency * time), cosine = cos(frequency * time)
            let displacement = delta * cosine + sineCoefficient * sine
            let derivative = -delta * frequency * sine + sineCoefficient * frequency * cosine
            let envelope = exp(-decay * time)
            return (target + envelope * displacement, envelope * (derivative - decay * displacement))
        }
    }

    @MainActor
    private final class FlightMotion {
        final class Track {
            var position: Double
            var velocity = 0.0
            var elapsed = 0.0
            var spring: FlightSpring?
            var onValueChanged: ((Double) -> Void)?
            var completion: (() -> Void)?

            init(position: Double) {
                self.position = position
            }
        }

        private static var displays: [CGDirectDisplayID: FlightMotion] = [:]
        private let displayID: CGDirectDisplayID
        private let running = NSHashTable<Track>.weakObjects()
        private var frameDriver: SpaceSwipeFrameDriver?

        private init(displayID: CGDirectDisplayID) {
            self.displayID = displayID
        }

        static func forCurrentDisplay() -> FlightMotion {
            let screen = NSScreen.main ?? NSScreen.screens.first
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            let displayID = (screen?.deviceDescription[key] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
            if let existing = displays[displayID] { return existing }
            let motion = FlightMotion(displayID: displayID)
            displays[displayID] = motion
            return motion
        }

        func move(_ track: Track, to target: Double, completion: (() -> Void)? = nil) {
            track.spring = FlightSpring(initial: track.position, target: target,
                                        velocity: track.velocity, response: 0.9, damping: 0.82)
            track.elapsed = 0
            track.completion = completion
            running.add(track)
            if frameDriver == nil {
                frameDriver = SpaceSwipeFrameDriver(displayID: displayID) { [weak self] frame in
                    self?.advance(by: frame.duration)
                }
            }
            if frameDriver?.setPaused(false) != true { finish(track, at: target) }
        }

        private func advance(by duration: Double) {
            let snapshot = running.allObjects
            if snapshot.isEmpty { frameDriver?.setPaused(true) }
            for track in snapshot {
                guard let spring = track.spring else { continue }
                track.elapsed += duration
                let sample = spring.sample(at: track.elapsed)
                if abs(sample.position - spring.target) <= 0.01, abs(sample.velocity) <= 0.01 {
                    finish(track, at: spring.target)
                } else {
                    track.position = sample.position
                    track.velocity = sample.velocity
                    track.onValueChanged?(sample.position)
                }
            }
        }

        private func finish(_ track: Track, at target: Double) {
            running.remove(track)
            if running.allObjects.isEmpty { frameDriver?.setPaused(true) }
            track.position = target
            track.velocity = 0
            track.spring = nil
            track.onValueChanged?(target)
            let onComplete = track.completion
            track.completion = nil
            onComplete?()
        }
    }

    @MainActor
    private final class BinMotion: ObservableObject {
        @Published private(set) var x = -80.0
        let track = FlightMotion.Track(position: -80)

        init() {
            track.onValueChanged = { [weak self] x in self?.x = x }
        }
    }

    private struct DownloadBin: View {
        @ObservedObject var motion: BinMotion
        let height: CGFloat
        let palette: SpacePalette

        var body: some View {
            LibraryThingsIcon(animation: .default, pointerHovered: false)
                .foregroundStyle(palette.maxContrast)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(palette.tooltipBackground)
                        .shadow(color: (palette.isDark ? Color.white.opacity(0.15) : .black.opacity(0.3)), radius: 12)
                }
                .padding(8)
                .frame(width: 62, height: 62)
                .position(x: motion.x, y: height - 53)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private struct Projectile: View {
        let flight: Flight
        let palette: SpacePalette
        let exitTrack: FlightMotion.Track?
        @State private var started = Date()
        @State private var alpha = 0.0
        @State private var rotation = -35.0

        var body: some View {
            TimelineView(.animation(minimumInterval: 1 / 60)) { timeline in
                let time = max(0, timeline.date.timeIntervalSince(started))
                let scale = flight.scale(at: time)
                ZStack {
                    Circle().fill(palette.tooltipBackground)
                    Image(systemName: "arrow.down.circle")
                        .resizable()
                        .foregroundStyle(palette.textPrimary)
                }
                .frame(width: 30, height: 30)
                .rotationEffect(.degrees(rotation))
                .opacity(alpha)
                .scaleEffect(x: scale.width, y: scale.height)
                .shadow(color: .blue.opacity(0.25), radius: 4, x: 8)
                .position(flight.point(at: time))
            }
            // The child model shares the bin's driver without observing the offset.
            .offset(x: exitTrack?.position ?? 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                started = Date()
                withAnimation(.spring(response: 1.2, dampingFraction: 1)) { rotation = 5 }
                withAnimation(.spring(response: 0.3, dampingFraction: 1)) { alpha = 1 }
            }
        }
    }
}
