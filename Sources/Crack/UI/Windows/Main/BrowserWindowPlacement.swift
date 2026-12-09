import CoreGraphics

/// Arc's standard browser window geometry: the frame a window gets when there
/// is neither a frame saved under the shared autosave name nor a current
/// browser window to copy, and the constraint applied each time a window
/// appears on screen.
enum BrowserWindowPlacement {
    static let defaultSize = CGSize(width: 1280, height: 776)
    /// Distance of the default frame from the visible area's left edge, and of
    /// its origin from the visible area's top edge.
    static let defaultInset: CGFloat = 256
    /// Amount of the window kept on screen at the right and at the bottom.
    static let onScreenMargin: CGFloat = 250

    /// The frame used when nothing was saved under the shared autosave name.
    /// With a main screen its origin is 256pt in from the visible area's left
    /// and top edges; the appearance constraint then brings the top edge down
    /// into the visible area.
    static func defaultFrame(size: CGSize = defaultSize, mainVisibleFrame: CGRect?) -> CGRect {
        guard let visible = mainVisibleFrame else {
            return CGRect(x: defaultInset, y: defaultInset, width: size.width, height: size.height)
        }
        return CGRect(x: visible.minX + defaultInset, y: visible.maxY - defaultInset,
                      width: size.width, height: size.height)
    }

    /// The frame a window takes when it appears on a screen with this visible
    /// frame. A resizable window first shrinks to fit (keeping its top edge
    /// where it was); then the top edge stays inside the visible area, the left
    /// edge never passes its left side, and at least `onScreenMargin` stays
    /// visible at the right and at the bottom.
    static func constrainedFrame(_ frame: CGRect, visibleFrame visible: CGRect, isResizable: Bool) -> CGRect {
        var width = frame.size.width, height = frame.size.height, y = frame.origin.y
        if isResizable {
            let overflow = max(0, height - visible.height)
            height -= overflow
            y += overflow
            width = min(width, visible.width)
        }
        let highest = visible.maxY - height
        let lowest = min(highest, visible.minY - height + onScreenMargin)
        y = max(lowest, min(y, highest))
        let rightmost = max(visible.minX, visible.maxX - onScreenMargin)
        let x = max(visible.minX, min(frame.origin.x, rightmost))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
