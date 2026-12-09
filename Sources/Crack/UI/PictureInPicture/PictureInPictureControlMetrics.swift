import Foundation
import CoreGraphics

/// Diagnostics are scoped to the already authorized isolated test bundle.
enum PictureInPictureDiagnostics {
    static let enabled = Bundle.main.bundleIdentifier == "local.crack.test"
        && ProcessInfo.processInfo.environment["CRACK_MEDIA_TRACE"] == "1"

    static func log(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let line = "[crack-media] test=local.crack.test \(message())\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}

/// Arc's PiP size classes and player-control tables.
enum PictureInPictureSizeClass: Int, CaseIterable {
    case tiny, small, normal, large

    init(width: CGFloat) {
        if width < 280 { self = .tiny }
        else if width < 400 { self = .small }
        else if width < 600 { self = .normal }
        else { self = .large }
    }

    var playSize: CGFloat { [48, 50, 75, 75][rawValue] }
    var playHorizontalPadding: CGFloat { self == .tiny ? 0 : 8 }
    var skipSize: CGFloat { self == .tiny ? 0 : (self == .small ? 36 : 44) }
    var skipNumberSize: CGFloat { self == .tiny ? 0 : (self == .small ? 10.8 : 13.2) }
    var skipHorizontalPadding: CGFloat { rawValue < 2 ? 0 : 10 }
    var edgePadding: CGFloat { self == .tiny ? 12 : 16 }
    var pillHorizontalPadding: CGFloat { self == .tiny ? 8 : 10 }
    var backHorizontalPadding: CGFloat { rawValue < 2 ? 8 : 10 }
    var backShowsTitle: Bool { rawValue >= 2 }
    var closeShowsTitle: Bool { self != .tiny }
}

enum PictureInPictureWindowInteraction: Int {
    case settled, tracking, animating
}

/// Geometry changes alone do not invalidate Arc's rendered class. The native
/// Published interaction subscription samples GeometryProxy.size on delivery.
struct PictureInPictureRenderedSizeState {
    private(set) var cached: PictureInPictureSizeClass?

    func rendered(width: CGFloat) -> PictureInPictureSizeClass {
        cached ?? PictureInPictureSizeClass(width: width)
    }

    mutating func interactionPublished(width: CGFloat) {
        cached = PictureInPictureSizeClass(width: width)
    }
}

/// Native hover requires cumulative pointer movement, not just mouseEntered.
/// Idle timeout resets both the movement accumulator and recent-movement flag.
struct PictureInPictureHoverState {
    var isInside = false
    private(set) var movement = CGPoint.zero
    private(set) var movedRecently = false

    mutating func move(deltaX: CGFloat, deltaY: CGFloat) {
        movement.x += abs(deltaX)
        movement.y += abs(deltaY)
        movedRecently = true
    }

    mutating func expire() {
        movedRecently = false
        movement = .zero
    }

    func controlsVisible(isStashed: Bool = false, leftMouseButtonOnly: Bool) -> Bool {
        isInside && !isStashed && hypot(movement.x, movement.y) > 3
            && (movedRecently || leftMouseButtonOnly)
    }
}
