import Foundation

/// The theme pair and progress while swiping Spaces, expressed in sidebar
/// page coordinates. The native pager owns the presentation position; the
/// renderer does not create a second animation for the background.
struct SpaceThemeTransition: Equatable {
    let lowerIndex: Int
    let upperIndex: Int
    let progress: Double

    static func resolve(position: Double, pageCount: Int,
                        sourceIndex: Int? = nil, selectedIndex: Int? = nil) -> Self? {
        guard pageCount > 0, position.isFinite else { return nil }
        let last = pageCount - 1
        if let sourceIndex, let selectedIndex,
           (0...last).contains(sourceIndex), (0...last).contains(selectedIndex),
           sourceIndex != selectedIndex {
            let lower = min(sourceIndex, selectedIndex)
            let upper = max(sourceIndex, selectedIndex)
            return Self(lowerIndex: lower, upperIndex: upper,
                        progress: min(1, max(0, (position - Double(lower)) / Double(upper - lower))))
        }
        // Arc's actual pair helper rejects an off-strip pair, leaving its last
        // background configuration in place. The outermost palette is the same
        // limiting value; using it here keeps the SwiftUI renderer stateless.
        let position = min(Double(last), max(0, position))
        let lower = Int(floor(position)), upper = Int(ceil(position))
        return Self(lowerIndex: lower, upperIndex: upper, progress: position - Double(lower))
    }
}
