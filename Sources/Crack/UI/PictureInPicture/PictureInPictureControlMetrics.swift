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

/// The arrow of Back to Tab: the shaft runs up the middle of its frame, with
/// the head at the top edge, and the whole is then turned to point up and to
/// the left. Hovering lengthens the shaft and moves the arrow forward along
/// its own direction, so the tip travels up and left by the same amount.
struct PictureInPictureBackArrowPose: Equatable {
    static let frameSize: CGFloat = 12
    static let headFraction: CGFloat = 0.4
    static let rotationRadians: Double = -.pi / 4

    let lengthScale: CGFloat
    /// Applied before the rotation.
    let offset: CGSize

    init(hovered: Bool) {
        lengthScale = hovered ? 1.2 : 0.8
        offset = CGSize(width: 0, height: hovered ? -2 : 2)
    }

    /// Where a point of the arrow's own frame lands, relative to the center of
    /// the frame and with y pointing down, after the offset and the rotation.
    func placed(_ point: CGPoint) -> CGPoint {
        let x = point.x - Self.frameSize / 2 + offset.width
        let y = point.y - Self.frameSize / 2 + offset.height
        let c = CGFloat(cos(Self.rotationRadians)), s = CGFloat(sin(Self.rotationRadians))
        return CGPoint(x: x * c - y * s, y: x * s + y * c)
    }

    var tip: CGPoint { placed(CGPoint(x: Self.frameSize / 2, y: 0)) }
    var tail: CGPoint { placed(CGPoint(x: Self.frameSize / 2, y: Self.frameSize * lengthScale)) }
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
