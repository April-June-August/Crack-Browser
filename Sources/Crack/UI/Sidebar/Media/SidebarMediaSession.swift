import AppKit

/// Ephemeral transport value for Arc's source-scoped MiniPlayerFeature.State.
/// Session existence and mini-player visibility are separate: pausing does not
/// remove a session, and showing its source page suppresses the mini-player.
struct SidebarMediaSessionSnapshot: Identifiable {
    enum Status: String {
        case active, ducking, suspended, inactive
    }

    enum MediaType {
        case audioVideo
        case recording
    }

    /// Stable media-controls identity, independently of sidebar selection.
    let id: UUID
    let tabID: UUID
    /// Crack's native media adapter owns the precise browser/frame routing.
    var sourceFrameID: String? = nil
    var title: String
    var icon: NSImage? = nil
    var iconTint: NSColor? = nil
    var url: URL? = nil
    var volume: Double = 1
    var isTabMuted = false
    var mediaType: MediaType = .audioVideo
    var status: Status = .inactive
    var hasNextTrack = false
    var hasPreviousTrack = false
    var canToggleMicrophone = false
    var canToggleCamera = false
    var isMicrophoneOn = false
    var isCameraOn = false
    var isBackToPictureInPictureEnabled = false
}

/// UI intent, routed by stable controls ID to the original source session.
/// `.close` means dismiss these media controls; its native side effects must
/// follow Arc's data store behavior, rather than archive the sidebar item.
enum SidebarMediaSessionAction {
    case setVolume(Double)
    case setPaused(Bool)
    case nextTrack
    case previousTrack
    case backToTab
    case backToPictureInPicture(CGRect?)
    case toggleMuted
    case toggleCamera
    case toggleMicrophone
    case close
}
