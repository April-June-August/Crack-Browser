import Foundation
import Combine

/// Lifecycle of Arc's toasts, shared by their content types. Rendering is
/// separate: this type does not invent the toast's font, material, insets or
/// shadow.
struct CrackToastState {
    enum Phase: Equatable { case preShowing, showing, postShowing }
    struct Effects: Equatable {
        var startRepeatingTimer = false
        var invalidateTimer = false
        var dismissed = false
    }

    static let timerInterval: TimeInterval = 5
    static let removalDelay: TimeInterval = 1
    static let minimumVerticalDrag: Double = 10
    private(set) var phase: Phase = .preShowing
    private(set) var isHovered = false
    private(set) var timerIsActive = false

    mutating func show() -> Effects {
        guard phase == .preShowing else { return Effects() }
        phase = .showing
        timerIsActive = true
        return Effects(startRepeatingTimer: true)
    }

    mutating func setHovered(_ value: Bool) { isHovered = value }

    /// Arc uses a repeating NSTimer. Hover does not reset its cadence; leaving
    /// hover waits for the next tick. A tick invalidates before dismissing.
    mutating func timerFired() -> Effects {
        guard timerIsActive, !isHovered else { return Effects() }
        timerIsActive = false
        var effects = dismiss()
        effects.invalidateTimer = true
        return effects
    }

    mutating func scrollObserved() -> Effects {
        isHovered ? dismiss() : Effects()
    }

    mutating func dragged(verticalTranslation: Double) -> Effects {
        abs(verticalTranslation) >= Self.minimumVerticalDrag ? dismiss() : Effects()
    }

    /// Removal requests and gesture dismissal share the postShowing guard.
    /// Arc's independent timer can still finish later without a second callback.
    mutating func dismiss() -> Effects {
        guard phase != .postShowing else { return Effects() }
        phase = .postShowing
        return Effects(dismissed: true)
    }
}

@MainActor
protocol CrackToastTimer: AnyObject {
    func invalidate()
}

@MainActor
protocol CrackToastScheduling {
    func repeating(every interval: TimeInterval, action: @escaping @MainActor () -> Void)
        -> any CrackToastTimer
    func after(_ delay: TimeInterval, action: @escaping @MainActor () -> Void)
        -> any CrackToastTimer
}

@MainActor
struct NativeCrackToastScheduler: CrackToastScheduling {
    private final class Token: CrackToastTimer {
        private var timer: Timer?
        init(interval: TimeInterval, repeats: Bool, action: @escaping @MainActor () -> Void) {
            timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: repeats) { _ in
                MainActor.assumeIsolated { action() }
            }
        }
        func invalidate() { timer?.invalidate(); timer = nil }
        deinit { timer?.invalidate() }
    }

    private final class DeferredToken: CrackToastTimer {
        private var work: DispatchWorkItem?
        init(delay: TimeInterval, action: @escaping @MainActor () -> Void) {
            let work = DispatchWorkItem { MainActor.assumeIsolated { action() } }
            self.work = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
        func invalidate() { work?.cancel(); work = nil }
        deinit { work?.cancel() }
    }

    func repeating(every interval: TimeInterval, action: @escaping @MainActor () -> Void)
        -> any CrackToastTimer {
        Token(interval: interval, repeats: true, action: action)
    }

    func after(_ delay: TimeInterval, action: @escaping @MainActor () -> Void)
        -> any CrackToastTimer {
        DeferredToken(delay: delay, action: action)
    }
}

/// Coordinator for the shared state/timer contract. The renderer binds hover,
/// vertical drag and observed scroll to these entry points.
@MainActor
final class CrackToastLifecycle: ObservableObject {
    @Published private(set) var state = CrackToastState()
    private let scheduler: any CrackToastScheduling
    private var timer: (any CrackToastTimer)?
    private var removalTimer: (any CrackToastTimer)?
    private let onDismiss: () -> Void
    private let onRemove: () -> Void

    init(scheduler: (any CrackToastScheduling)? = nil,
         onDismiss: @escaping () -> Void,
         onRemove: @escaping () -> Void = {}) {
        self.scheduler = scheduler ?? NativeCrackToastScheduler()
        self.onDismiss = onDismiss
        self.onRemove = onRemove
    }

    func show() { apply(state.show()) }
    func setHovered(_ value: Bool) { state.setHovered(value) }
    func scrollObserved() { apply(state.scrollObserved()) }
    func dragged(verticalTranslation: Double) { apply(state.dragged(verticalTranslation: verticalTranslation)) }
    func dismiss() { apply(state.dismiss()) }

    private func apply(_ effects: CrackToastState.Effects) {
        if effects.startRepeatingTimer {
            timer = scheduler.repeating(every: CrackToastState.timerInterval) { [weak self] in
                guard let self else { return }
                self.apply(self.state.timerFired())
            }
        }
        if effects.invalidateTimer { timer?.invalidate(); timer = nil }
        if effects.dismissed {
            onDismiss()
            removalTimer = scheduler.after(CrackToastState.removalDelay) { [weak self] in
                guard let self else { return }
                self.removalTimer = nil
                self.onRemove()
            }
        }
    }
}
