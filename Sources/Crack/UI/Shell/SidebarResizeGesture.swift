import CoreGraphics
import Foundation

/// The sidebar width while its trailing edge is dragged. The anchored sidebar
/// and the floating one share it, like Arc's sidebar resize gesture.
struct SidebarResizeGesture: Equatable {
    enum Metrics {
        static let minWidth: CGFloat = 164
        static let maxWidth: CGFloat = 500
        /// A drag narrower than this previews the hidden sidebar.
        static let collapseWidth: CGFloat = 82
        static let snapDistance: CGFloat = 14
        static let snapSpeed: CGFloat = 50
        static let releaseHapticInterval: TimeInterval = 0.5
        /// Four Favorites columns at their minimum size: the tray's side
        /// insets, four items and three gaps.
        static let defaultWidth: CGFloat = 8 + 8 + 4 * 47 + 3 * 8
    }

    /// One drag update. A width of zero previews the hidden sidebar.
    struct Change: Equatable {
        var width: CGFloat
        /// The width just stuck to the default width.
        var didSnap = false
        var haptic = false
    }

    struct Completion: Equatable {
        var width: CGFloat
        var hidesSidebar = false
    }

    let widthOnBegin: CGFloat
    /// Only an anchored sidebar is hidden by dragging it narrow.
    let anchoredOnBegin: Bool
    /// Set once the width has been 14 pt away from the default width, so a
    /// drag that starts there does not stick at once.
    private(set) var canSnapToDefaultWidth = false
    private(set) var timeOfSnap: TimeInterval?

    init(widthOnBegin: CGFloat, anchoredOnBegin: Bool) {
        self.widthOnBegin = widthOnBegin
        self.anchoredOnBegin = anchoredOnBegin
    }

    static func clamped(_ width: CGFloat) -> CGFloat {
        min(max(width, Metrics.minWidth), Metrics.maxWidth)
    }

    private func proposedWidth(translation: CGFloat) -> CGFloat {
        (widthOnBegin + translation).rounded(.toNearestOrAwayFromZero)
    }

    /// The width sticks to the default width when the pointer slowly crosses
    /// it, and lets go once the pointer is 14 pt away again.
    mutating func changed(translation: CGFloat, velocity: CGFloat, now: TimeInterval) -> Change {
        let proposed = proposedWidth(translation: translation)
        var change = Change(width: proposed < Metrics.collapseWidth ? 0 : Self.clamped(proposed))
        let offset = Metrics.defaultWidth - change.width
        let isFar = abs(offset) >= Metrics.snapDistance
        if !canSnapToDefaultWidth || isFar {
            canSnapToDefaultWidth = canSnapToDefaultWidth || isFar
            if let timeOfSnap {
                change.haptic = now - timeOfSnap > Metrics.releaseHapticInterval
                self.timeOfSnap = nil
            }
        } else if timeOfSnap != nil {
            change.width = Metrics.defaultWidth
        } else if abs(velocity) < Metrics.snapSpeed, (velocity < 0) != (offset < 0) {
            timeOfSnap = now
            change.width = Metrics.defaultWidth
            change.didSnap = true
            change.haptic = true
        }
        return change
    }

    /// The pointer was released at `translation` with the sidebar at `currentWidth`.
    func ended(translation: CGFloat, currentWidth: CGFloat) -> Completion {
        if !anchoredOnBegin || proposedWidth(translation: translation) > Metrics.collapseWidth {
            return Completion(width: Self.clamped(currentWidth))
        }
        return Completion(width: Self.clamped(widthOnBegin), hidesSidebar: true)
    }

    /// The gesture was cancelled.
    var cancelled: Completion { Completion(width: Self.clamped(widthOnBegin)) }
}
