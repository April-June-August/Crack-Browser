import CoreGraphics
import Foundation

/// Where the Space theme editor's popover attaches, and when a change of the
/// window's Space takes it away.
enum SpaceThemePopoverPolicy {
    /// A one-point strip across the sidebar at the pointer's height. The
    /// popover opens on the strip's trailing edge, so it sits beside the
    /// sidebar, level with the pointer.
    static func anchorRect(pointerY: CGFloat, in size: CGSize) -> CGRect {
        let y = min(max(pointerY, 0), size.height - 1)
        return CGRect(x: 0, y: y, width: size.width, height: 1)
    }

    /// The editor closes as soon as the window focuses another Space, however
    /// that happens, and when the Space it edits is gone.
    static func shouldDismiss(focusedAtPresentation: UUID, focusedNow: UUID, spaceExists: Bool) -> Bool {
        !spaceExists || focusedNow != focusedAtPresentation
    }
}
