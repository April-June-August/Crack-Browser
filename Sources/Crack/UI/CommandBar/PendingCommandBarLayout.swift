import CoreGraphics

/// The required root-view bounds constrain the lower-priority empty-pane
/// centering preference.
enum PendingCommandBarLayout {
    static func frame(anchor: CGRect, root: CGRect, height: CGFloat) -> CGRect? {
        guard root.width.isFinite, height.isFinite, height > 0 else { return nil }
        let preferredWidth: CGFloat = 766
        let margin: CGFloat = root.width < preferredWidth ? 10 : 80
        let width = min(preferredWidth, root.width - 2 * margin)
        guard width > 0 else { return nil }
        let minimumX = root.minX + margin
        let maximumX = root.maxX - margin - width
        let centeredX = anchor.midX - width / 2
        let x = min(max(centeredX, minimumX), maximumX)
        // This helper applies Arc's horizontal constraints only.
        // The existing results-driven height and vertical center are retained.
        return CGRect(x: x, y: anchor.midY - height / 2, width: width, height: height)
    }
}
