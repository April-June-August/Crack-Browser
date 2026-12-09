import Combine
import Foundation

/// The section header's state scheduling, before its separate CALayer
/// animation. Arc's hover handling queues every distinct value, then its
/// callback reads the current hover/focus state.
@MainActor
final class ManagedSpaceHeaderHighlightState: ObservableObject {
    typealias Action = @MainActor () -> Void
    typealias Scheduler = @MainActor (TimeInterval, @escaping Action) -> Void

    @Published private(set) var isHighlighted = false
    private var isHovered = false
    private var containsFocus = false
    private let schedule: Scheduler

    init(schedule: @escaping Scheduler = { delay, action in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { action() }
    }) {
        self.schedule = schedule
        // The native Published subscription receives its initial false value;
        // only the later highlight-animation subscription drops its first value.
        schedule(0) { [weak self] in self?.updateHighlight() }
    }

    func hoverChanged(_ value: Bool) {
        guard value != isHovered else { return }
        isHovered = value
        // A false value is still queued. Do not cancel an earlier callback or
        // capture this Bool: rapid reentry can be observed by the older job.
        schedule(value ? 0.1 : 0) { [weak self] in
            self?.updateHighlight()
        }
    }

    func focusChanged(_ value: Bool) {
        guard value != containsFocus else { return }
        containsFocus = value
        updateHighlight()
    }

    private func updateHighlight() {
        let value = isHovered || containsFocus
        if value != isHighlighted { isHighlighted = value }
    }
}
