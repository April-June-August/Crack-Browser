/// The inputs of Arc's web-content visibility update for media controls.
/// Native media transport supplies these values; this policy does not infer
/// eligibility from DOM elements or audibility.
struct MediaControlsRegistrationContext: Equatable {
    enum MediaContentType: Int {
        case deprecatedUnknown = 0
        case audioOnly = 1
        case audioVideo = 2
        case videoOnly = 3
    }

    var isWebContentVisible: Bool
    var isRecording: Bool
    var recordingControlsEnabled: Bool
    var hasWebContent: Bool
    var mediaContentType: MediaContentType?
    var mediaSessionIsActive: Bool
    var isMuted: Bool
    var isCurrentlyRegistered: Bool
}

/// Raw ordering matches BaseModels.MediaControlsType in the verified image.
enum MediaControlsRegistrationType: Int, Equatable {
    case recording = 0
    case audioVideo = 1
}

enum MediaControlsRegistrationDecision: Equatable {
    case none
    case present(MediaControlsRegistrationType)
    case dismiss
}

enum MediaControlsRegistrationPolicy {
    /// Evaluate only when the source's visibility changes. Media status polls
    /// update an existing card's contents without reevaluating registration:
    /// pausing in the background retains the card; closing it does not create
    /// a permanent suppression latch. A later visibility update may present it
    /// again during the same playing session. The registry owns deduplication.
    static func evaluate(_ context: MediaControlsRegistrationContext) -> MediaControlsRegistrationDecision {
        let mediaType: MediaControlsRegistrationType?
        if context.isRecording && context.recordingControlsEnabled {
            // Native recording eligibility precedes the playback/mute guards.
            mediaType = context.isWebContentVisible ? nil : .recording
        } else if context.hasWebContent && !context.isRecording
                    && context.mediaSessionIsActive && !context.isWebContentVisible
                    && !context.isMuted {
            switch context.mediaContentType {
            case .audioOnly, .audioVideo:
                mediaType = .audioVideo
            case .deprecatedUnknown, .videoOnly, nil:
                mediaType = nil
            }
        } else {
            mediaType = nil
        }

        if let mediaType { return .present(mediaType) }
        // Dismiss is emitted only for an existing entry.
        return context.isCurrentlyRegistered ? .dismiss : .none
    }
}
