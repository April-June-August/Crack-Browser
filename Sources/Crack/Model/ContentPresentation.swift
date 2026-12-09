import Foundation
import CoreGraphics
import QuartzCore

/// Arc's modal spring. Response is a spring period, not a wall-clock duration.
struct ContentSpring {
    var response: Double
    var dampingRatio: Double
    static let peekPresent = Self(response: 0.245, dampingRatio: 0.865)
    static let peekDismiss = Self(response: 0.225, dampingRatio: 0.895)
    func animation(keyPath: String, from: Double, to: Double, velocity: Double = 0) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        let w = 2 * Double.pi / response
        animation.stiffness = animation.mass * w * w
        animation.damping = 2 * dampingRatio * animation.mass * w
        animation.initialVelocity = abs(to - from) > 0.0001 ? velocity / (to - from) : 0
        animation.fromValue = from; animation.toValue = to
        animation.duration = animation.settlingDuration
        return animation
    }
    var settlingTime: Double {
        let animation = CASpringAnimation()
        let w = 2 * Double.pi / response
        animation.stiffness = animation.mass * w * w
        animation.damping = 2 * dampingRatio * animation.mass * w
        return animation.settlingDuration
    }
    func value(at time: Double, from: Double, to: Double, velocity: Double = 0) -> (value: Double, velocity: Double) {
        let w = 2 * Double.pi / response, a = dampingRatio * w
        let wd = w * sqrt(1 - dampingRatio * dampingRatio)
        let displacement = from - to, b = (velocity + a * displacement) / wd
        let decay = exp(-a * max(0, time)), c = cos(wd * time), s = sin(wd * time)
        return (to + decay * (displacement * c + b * s),
                decay * ((b * wd - a * displacement) * c - (displacement * wd + a * b) * s))
    }
}

/// Arc ModalV2: a fixed-width viewport changes height while the entire
/// transition uniformly scales. The full webpage keeps its expanded size.
struct PeekGeometry {
    let contentSize: CGSize
    let viewportHeight: CGFloat
    let center: CGPoint
    let scale: CGFloat
    let expanded: Bool
    var transitionSize: CGSize { CGSize(width: contentSize.width + 292, height: viewportHeight) }
    var visibleCard: CGRect {
        CGRect(x: center.x - contentSize.width * scale / 2,
               y: center.y - viewportHeight * scale / 2,
               width: contentSize.width * scale, height: viewportHeight * scale)
    }
    static func expanded(to frame: CGRect) -> Self {
        Self(contentSize: frame.size, viewportHeight: frame.height,
             center: CGPoint(x: frame.midX, y: frame.midY), scale: 1, expanded: true)
    }
    static func collapsed(source: CGRect, in bounds: CGRect) -> Self {
        collapsed(source: source, card: PeekSession.card(in: bounds))
    }
    /// `full` is the presented card, so the page keeps one size from the
    /// collapsed start to the expanded end.
    static func collapsed(source: CGRect, card full: CGRect) -> Self {
        let scale = source.width / max(1, full.width)
        return Self(contentSize: full.size, viewportHeight: source.height / max(0.0001, scale),
                    center: CGPoint(x: source.midX, y: source.midY), scale: scale, expanded: false)
    }
}

/// Arc caches the source rect in the window with the content bounds. Its
/// dismissal reuses it only while all four bounds edges differ by < .25 pt.
/// After layout changes it uses an 80 × 40 rectangle centered in the current
/// content bounds.
struct PeekOrigin: Equatable {
    let sourceRect: CGRect?
    let sourceBounds: CGRect
    init(rect: CGRect?, in bounds: CGRect) {
        sourceBounds = bounds
        guard let rect, bounds.width > 0, bounds.height > 0,
              [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite),
              !rect.isEmpty else { sourceRect = nil; return }
        sourceRect = rect
    }
    func rect(in bounds: CGRect) -> CGRect? {
        guard let sourceRect else { return nil }
        return matches(bounds) ? sourceRect : Self.fallback(at: CGPoint(x: bounds.midX, y: bounds.midY))
    }
    func matches(_ bounds: CGRect) -> Bool {
        zip([bounds.minX, bounds.maxX, bounds.minY, bounds.maxY],
                        [sourceBounds.minX, sourceBounds.maxX, sourceBounds.minY, sourceBounds.maxY])
            .allSatisfy { abs($0 - $1) < 0.25 }
    }
    static func fallback(at point: CGPoint) -> CGRect {
        CGRect(x: point.x - 40, y: point.y - 20, width: 80, height: 40)
    }
}

/// Arc's Peek dismissal gate.
/// Media means camera/microphone capture, not audio/video playback.
struct PeekDismissalGate: Equatable {
    enum Reason { case closeButton, background, escape(prefersConfirmation: Bool), exit }
    enum Confirmation: Equatable { case escape, media }
    enum Result: Equatable { case allow, confirm, keepConfirmation }
    private(set) var confirmation: Confirmation?

    mutating func evaluate(_ reason: Reason, mediaInputActive: Bool) -> Result {
        if let confirmation {
            if case .background = reason, confirmation == .media { return .keepConfirmation }
            self.confirmation = nil
            return .allow
        }
        if case .escape(let prefersConfirmation) = reason {
            if prefersConfirmation { confirmation = .escape; return .confirm }
            return .allow
        }
        if mediaInputActive { confirmation = .media; return .confirm }
        return .allow
    }
    mutating func reset() { confirmation = nil }
}

/// Arc's Escape key heuristics for web content. Input must be a real
/// consumed, non-debugger Chromium ACK, never inferred from a missing callback.
/// The bridge preserves the explicit RawKeyDown/KeyDown/KeyUp/Char enum.
struct PeekEscapeHeuristics: Equatable {
    enum EventType: Int { case rawKeyDown, keyDown, keyUp, char }
    enum Status: Equatable { case possiblyConsumed(Date), unconsumed, consuming }
    enum RepeatStatus: Equatable { case first, repeated }
    struct Action: Equatable {
        var status: Status
        var isTextFieldActive: Bool
        var repeatStatus: RepeatStatus
        var prefersConfirmation: Bool { status == .consuming || isTextFieldActive }
    }
    private(set) var status: Status

    /// Arc starts each page as possibly consuming Escape since its creation;
    /// the default suits a fresh test state.
    init(status: Status = .unconsumed) { self.status = status }

    mutating func consume(_ type: EventType, isTextFieldActive: Bool,
                          now: Date, keyRepeatDelay: TimeInterval) -> Action? {
        switch type {
        case .rawKeyDown:
            status = .consuming
            return nil
        case .keyDown, .keyUp:
            return nil
        case .char:
            let previous = status
            switch previous {
            case .consuming:
                status = .unconsumed
                return Action(status: previous, isTextFieldActive: isTextFieldActive, repeatStatus: .first)
            case .unconsumed:
                status = .possiblyConsumed(now)
                return Action(status: previous, isTextFieldActive: isTextFieldActive, repeatStatus: .first)
            case .possiblyConsumed(let timestamp):
                if now.timeIntervalSince(timestamp) <= keyRepeatDelay {
                    status = .unconsumed
                    return Action(status: .unconsumed, isTextFieldActive: isTextFieldActive, repeatStatus: .repeated)
                }
                status = .possiblyConsumed(now)
                return Action(status: previous, isTextFieldActive: isTextFieldActive, repeatStatus: .first)
            }
        }
    }
}

/// CEF transport for Arc's ordinary modal Escape branch. Only a real consumed,
/// non-debugger ACK may enter the Escape heuristics. Arc's loading check is
/// downstream of that state mutation.
/// Exit-priority overrides and additional fullscreen branches are not modeled:
/// Crack currently has no configurable Exit binding and promotes fullscreen Peek.
struct PeekEscapeAcknowledgements: Equatable {
    enum Effect: Equatable {
        case none
        case stopLoading
        case dismiss(PeekEscapeHeuristics.Action)
    }
    private(set) var heuristics: PeekEscapeHeuristics

    init(heuristics: PeekEscapeHeuristics = PeekEscapeHeuristics()) { self.heuristics = heuristics }

    mutating func receive(type: Int, keyCode: UInt16, consumed: Bool,
                          fromDebugger: Bool, isTextFieldActive: Bool,
                          phase: PeekSession.Phase, hasBlockingConfirmation: Bool,
                          isLoading: Bool, now: Date,
                          keyRepeatDelay: TimeInterval) -> Effect {
        guard consumed, !fromDebugger, keyCode == 53,
              let type = PeekEscapeHeuristics.EventType(rawValue: type),
              let action = heuristics.consume(type, isTextFieldActive: isTextFieldActive,
                                              now: now, keyRepeatDelay: keyRepeatDelay) else { return .none }
        // The WebContent heuristic precedes the modal reducer. Keep receiving
        // real ACK state while a beforeunload close is pending, because that
        // close can be cancelled. Only its presentation side effects are gated.
        // PeekController separately rejects callbacks from a different browser.
        guard phase == .presenting || phase == .presented || phase == .awaitingConfirmation,
              !hasBlockingConfirmation else { return .none }
        return isLoading ? .stopLoading : .dismiss(action)
    }

    static func unhandledReason(hasAcknowledgements: Bool,
                                isTextFieldActive: Bool) -> PeekDismissalGate.Reason {
        // Arc's native Exit forwards mechanism 7 with no consumption payload.
        // Mapping CEF's unhandled callback onto that entry is a Crack transport
        // adaptation; Arc's ordinary unhandled-to-native bridge remains open.
        // Stock CEF has no ACK, so retain its explicit editable-focus fallback.
        hasAcknowledgements ? .exit : .escape(prefersConfirmation: isTextFieldActive)
    }
}

struct PeekSession: Equatable {
    enum Phase: Equatable { case presenting, presented, awaitingConfirmation, awaitingDismissal, promoting, dismissing, dismissed }
    let id = UUID()
    let parentID: UUID
    var spaceID: UUID
    let profileID: UUID
    var phase: Phase = .presenting
    mutating func promote() -> Bool {
        guard phase == .presenting || phase == .presented || phase == .awaitingConfirmation else { return false }
        phase = .promoting; return true
    }
    mutating func dismiss() -> Bool {
        guard phase == .presenting || phase == .presented || phase == .awaitingConfirmation || phase == .awaitingDismissal else { return false }
        phase = .dismissing; return true
    }
    mutating func requestDismissal() -> Bool {
        guard phase == .presenting || phase == .presented || phase == .awaitingConfirmation else { return false }
        phase = .awaitingDismissal; return true
    }
    mutating func cancelDismissal() { if phase == .awaitingDismissal { phase = .presented } }
    mutating func presented() { if phase == .presenting { phase = .presented } }
    /// Arc's popover layout in the Peek host's bounds, which are the window
    /// contents container's (`ShellView.contentsContainerFrame`), not a pane
    /// card's: the transition host is 0.8 W + 292 wide, centered, 12 pt below
    /// the top and 24 pt shorter than the host.
    static func transition(in bounds: CGRect) -> CGRect {
        let width = bounds.width * 0.8 + 292
        return CGRect(x: bounds.minX + (bounds.width - width) / 2, y: bounds.minY + 12,
                      width: width, height: max(1, bounds.height - 24))
    }
    /// The card removes the transition host's 146 pt overflow on each side,
    /// so it is 80% of the host width.
    static func card(in bounds: CGRect) -> CGRect {
        transition(in: bounds).insetBy(dx: 146, dy: 0)
    }
}

/// kCAMediaTimingFunctionEaseOut: solve x(t) for the cubic (0,0),(0,0),(.58,1),(1,1).
enum ContentTiming {
    static func easeOut(_ fraction: Double) -> Double {
        let x = min(1, max(0, fraction))
        var lo = 0.0, hi = 1.0
        for _ in 0..<24 {
            let t = (lo + hi) / 2
            let bx = 3 * (1 - t) * t * t * 0.58 + t * t * t
            if bx < x { lo = t } else { hi = t }
        }
        let t = (lo + hi) / 2
        return 3 * (1 - t) * t * t + t * t * t
    }
}

/// Where a dragged tab or link would go in the split (Arc: SplitViewControllerLayout.DropTarget).
enum SplitDropTarget: Equatable {
    case insert(index: Int)
    case replace(index: Int)
}

struct ContentDropProposal: Equatable {
    var target: SplitDropTarget
    var orientation: SplitOrientation

    /// Arc's sidebar-item branch uses forty-percent horizontal regions and
    /// fifty-point-capped vertical regions for a single content pane. A self
    /// item cannot replace its own pane, so the center falls back to insertion.
    /// The existing multi-pane routing below is kept separate from this case.
    static func resolve(point: CGPoint, frames: [CGRect], orientation: SplitOrientation,
                        allowSecondaryAxis: Bool = true, allowReplacement: Bool = true) -> Self? {
        guard let i = frames.firstIndex(where: { $0.contains(point) }) else { return nil }
        let f = frames[i]
        if frames.count == 1 {
            if allowSecondaryAxis {
                let verticalBand = min(50, f.height * 0.25)
                if point.y < f.minY + verticalBand { return Self(target: .insert(index: 1), orientation: .vertical) }
                if point.y > f.maxY - verticalBand { return Self(target: .insert(index: 0), orientation: .vertical) }
            }
            let horizontalBand = f.width * (allowSecondaryAxis ? 0.4 : 0.45)
            if point.x < f.minX + horizontalBand { return Self(target: .insert(index: 0), orientation: .horizontal) }
            if point.x > f.maxX - horizontalBand { return Self(target: .insert(index: 1), orientation: .horizontal) }
            return Self(target: allowReplacement ? .replace(index: 0) : .insert(index: 0), orientation: orientation)
        }
        // With more than one pane the horizontal edge band is min(width / 3, 80) and
        // the vertical band min(height / 3, 50).
        let band = orientation == .horizontal ? min(f.width / 3, 80) : min(f.height / 3, 50)
        let location = orientation == .horizontal ? point.x - f.minX : f.maxY - point.y
        let length = orientation == .horizontal ? f.width : f.height
        if location < band { return Self(target: .insert(index: i), orientation: orientation) }
        if location > length - band { return Self(target: .insert(index: i + 1), orientation: orientation) }
        return Self(target: .replace(index: i), orientation: orientation)
    }
}
