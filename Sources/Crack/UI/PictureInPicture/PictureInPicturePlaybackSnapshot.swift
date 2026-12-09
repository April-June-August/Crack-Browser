import Foundation

/// A source-bound native media-session snapshot. Capability flags are supplied
/// by Chromium's media session and the per-site control settings.
struct PictureInPicturePlaybackSnapshot: Equatable {
    var isPlaying = false
    var duration: Double = 0
    var playbackTime: Double = 0
    var showPlaybackControls = false
    var closeEnabled = true
    var playPauseEnabled = false
    var skipEnabled = false
    var seekEnabled = false
    var showNextButton = false
    var showPreviousButton = false
    var microphoneEnabled = false
    var cameraEnabled = false
    var hangUpEnabled = false
    var microphoneOn = false
    var cameraOn = false
    var originHost: String?
    /// The source web content's URL.
    var sourceURL: String?
    var isMuted = false
    var minimizeEnabled = false
    var showMeetingControls = false
}
