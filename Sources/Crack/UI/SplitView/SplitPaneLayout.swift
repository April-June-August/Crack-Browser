import AppKit

/// Pure layout for Arc-style split panes: each pane gets
/// `widthFactor × (container − gaps)` along the main axis, clamped to a
/// minimum, with the dragger handles living in the gaps.
struct SplitPaneLayout {
    struct Pane: Equatable {
        let id: UUID
        var factor: CGFloat
    }

    struct Result: Equatable {
        /// Card frame per pane, in the container's coordinates.
        var frames: [UUID: NSRect] = [:]
        /// Gap rects between consecutive panes (the dragger handle lives here), in pane order.
        var gaps: [NSRect] = []
        /// Factors after clamping to the minimum size; sum to 1.
        var factors: [UUID: CGFloat] = [:]
    }

    enum Constants {
        /// Gap between two pane cards: 20 px at 2x.
        static let gap: CGFloat = 10
        /// Arc browser controller construction retains minimumPaneWidth220pt.
        static let minimumPaneLength: CGFloat = 220
        /// Arc's divider has no extra hit-target outset.
        static let handleHitOutset: CGFloat = 0
        /// The split view's state-transition animation duration.
        static let transitionDuration: TimeInterval = 0.2
        static let transitionTiming = CAMediaTimingFunction(name: .easeOut)
    }

    var panes: [Pane]
    var orientation: SplitOrientation
    var containerSize: CGSize
    var backingScaleFactor: CGFloat = 2
    var gap: CGFloat = Constants.gap
    var minimumPaneLength: CGFloat = Constants.minimumPaneLength

    /// Equal shares for panes without a stored factor; the stored ones keep
    /// their share of what is left (Arc stores only the dragged factors).
    static func normalizedFactors(ids: [UUID], stored: [UUID: Double]) -> [UUID: CGFloat] {
        guard !ids.isEmpty else { return [:] }
        let known = ids.filter { stored[$0] != nil }
        let knownSum = known.reduce(0.0) { $0 + (stored[$1] ?? 0) }
        var out: [UUID: CGFloat] = [:]
        if known.count == ids.count, knownSum > 0 {
            for id in ids { out[id] = CGFloat(stored[id]! / knownSum) }
            return out
        }
        let unknown = ids.count - known.count
        let remaining = max(0, 1 - min(knownSum, 1))
        for id in ids {
            if let f = stored[id] { out[id] = CGFloat(min(f, 1)) }
            else { out[id] = CGFloat(remaining / Double(unknown)) }
        }
        let sum = out.values.reduce(0, +)
        if sum > 0 { for id in ids { out[id]! /= sum } }
        return out
    }

    /// A native divider gesture starts at the views the user is seeing, even
    /// while a previous pane transition is between its model endpoints.
    /// Normalizing rendered lengths converts that AppKit geometry back to the
    /// model's width factors without selecting the interrupted target layout.
    static func factorsFromRenderedFrames(ids: [UUID], frames: [UUID: NSRect], orientation: SplitOrientation) -> [UUID: CGFloat]? {
        guard !ids.isEmpty, ids.allSatisfy({ frames[$0] != nil }) else { return nil }
        let lengths = ids.map { max(0, orientation == .horizontal ? frames[$0]!.width : frames[$0]!.height) }
        let total = lengths.reduce(0, +)
        guard total.isFinite, total > 0 else { return nil }
        return Dictionary(uniqueKeysWithValues: zip(ids, lengths).map { ($0, $1 / total) })
    }

    func compute() -> Result {
        var result = Result()
        let n = panes.count
        guard n > 0 else { return result }
        let horizontal = orientation == .horizontal
        let total = (horizontal ? containerSize.width : containerSize.height) - gap * CGFloat(n - 1)
        let cross = horizontal ? containerSize.height : containerSize.width
        let scale = max(1, backingScaleFactor)
        func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }

        // Clamp to the minimum, redistributing from the larger panes.
        var factors = panes.map { max(0, $0.factor) }
        let fsum = factors.reduce(0, +)
        if fsum <= 0 { factors = Array(repeating: 1 / CGFloat(n), count: n) } else { factors = factors.map { $0 / fsum } }
        var lengths = factors.map { $0 * total }
        let minLen = min(minimumPaneLength, total / CGFloat(n))
        for _ in 0..<n {
            var deficit: CGFloat = 0
            var flexible: [Int] = []
            for i in 0..<n {
                if lengths[i] < minLen { deficit += minLen - lengths[i]; lengths[i] = minLen } else { flexible.append(i) }
            }
            guard deficit > 0, !flexible.isEmpty else { break }
            let flexSum = flexible.reduce(0) { $0 + lengths[$1] - minLen }
            for i in flexible {
                let share = flexSum > 0 ? (lengths[i] - minLen) / flexSum : 1 / CGFloat(flexible.count)
                lengths[i] -= deficit * share
            }
        }

        var cursor: CGFloat = 0
        for (i, pane) in panes.enumerated() {
            let start = snap(cursor)
            let end = i == n - 1 ? (horizontal ? containerSize.width : containerSize.height) : snap(cursor + lengths[i])
            let frame: NSRect
            if horizontal {
                frame = NSRect(x: start, y: 0, width: max(0, end - start), height: cross)
            } else {
                // AppKit's y grows upward: the first pane sits at the top.
                frame = NSRect(x: 0, y: containerSize.height - end, width: cross, height: max(0, end - start))
            }
            result.frames[pane.id] = frame
            result.factors[pane.id] = total > 0 ? lengths[i] / total : 0
            if i < n - 1 {
                let gapStart = end
                let gapEnd = snap(cursor + lengths[i] + gap)
                if horizontal {
                    result.gaps.append(NSRect(x: gapStart, y: 0, width: gapEnd - gapStart, height: cross))
                } else {
                    result.gaps.append(NSRect(x: 0, y: containerSize.height - gapEnd, width: cross, height: gapEnd - gapStart))
                }
            }
            cursor += lengths[i] + gap
        }
        return result
    }

    /// Arc's PaneResizeState persists across the gesture. Leaving the centre
    /// arms snapping; returning within 14 pt while moving toward it can latch.
    struct ResizeState {
        var canSnapToCenter = false
        var isCenterSnapped = false
    }

    func dragging(dividerAfter index: Int, by delta: CGFloat, state: inout ResizeState) -> (factors: [UUID: CGFloat], snapped: Bool, haptic: Bool) {
        let n = panes.count
        let unchanged = Dictionary(uniqueKeysWithValues: panes.map { ($0.id, $0.factor) })
        guard index >= 0, index + 1 < n else { return (unchanged, false, false) }
        let horizontal = orientation == .horizontal
        let total = (horizontal ? containerSize.width : containerSize.height) - gap * CGFloat(n - 1)
        guard total > 0 else { return (unchanged, false, false) }
        var lengths = panes.map { $0.factor * total }
        let pairSum = lengths[index] + lengths[index + 1]
        let proposed = lengths[index] + delta
        let centerDelta = proposed - pairSum / 2
        let wasSnapped = state.isCenterSnapped
        if !state.canSnapToCenter || abs(centerDelta) >= 14 {
            state.canSnapToCenter = state.canSnapToCenter || abs(centerDelta) >= 14
            state.isCenterSnapped = false
        } else if wasSnapped {
            state.isCenterSnapped = true
        } else {
            state.isCenterSnapped = abs(delta) <= 120 && ((delta >= 0) == (centerDelta < 0))
        }
        let minLen = min(minimumPaneLength, total / CGFloat(n))
        let target = state.isCenterSnapped ? pairSum / 2 : proposed
        lengths[index] = max(minLen, min(pairSum - minLen, target))
        lengths[index + 1] = pairSum - lengths[index]
        var out: [UUID: CGFloat] = [:]
        for (i, pane) in panes.enumerated() { out[pane.id] = lengths[i] / total }
        return (out, state.isCenterSnapped, wasSnapped != state.isCenterSnapped)
    }
}

/// CEF child-window transport for a native pane resize. Hidden runtimes retain
/// their parked geometry until an ordinary presentation update needs it.
enum SplitResizeWindowUpdates {
    static func targetIDs(visible: [UUID], loaded: [UUID], frames: Set<UUID>, interactive: Bool) -> [UUID] {
        interactive ? visible.filter { frames.contains($0) } : loaded
    }
}
