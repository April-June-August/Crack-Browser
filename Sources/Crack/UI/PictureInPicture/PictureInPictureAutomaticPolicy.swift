import Foundation

/// Inputs of Arc's picture-in-picture visibility update. BrowserManager
/// supplies native media state; this policy does not infer media eligibility
/// from the presence of a DOM video element.
struct PictureInPictureAutomaticContext {
    enum MediaContentType: Int {
        case deprecatedUnknown = 0
        case audioOnly = 1
        case audioVideo = 2
        case videoOnly = 3
    }

    var hasSourceURL: Bool
    var sourceMatchesDisallowList: Bool
    var globallyDisabled: Bool
    var sitePermissionBlocked: Bool
    var isWebContentVisible: Bool
    var isWebContentFullscreen: Bool
    var isApplicationHidden: Bool
    var isPictureInPictureActive: Bool
    var isRecording: Bool
    var hasWebContent: Bool
    var mediaSessionIsActive: Bool
    var mediaContentType: MediaContentType?
    var isMuted: Bool
    var isAudible: Bool
    var activatesWhenInaudible: Bool
    /// The native caller passes a separate request-suppression flag. Its
    /// upstream reason must be decided by the caller, not by the UI layer.
    var suppressRequest: Bool
}

enum PictureInPictureAutomaticDecision: Equatable {
    case none
    case request
    case exit
}

enum PictureInPictureAutomaticPolicy {
    static func evaluate(_ context: PictureInPictureAutomaticContext) -> PictureInPictureAutomaticDecision {
        // These guards suppress the visibility update, including an exit.
        guard context.hasSourceURL, !context.sourceMatchesDisallowList,
              !context.globallyDisabled, !context.sitePermissionBlocked,
              !context.isWebContentFullscreen, !context.isApplicationHidden else { return .none }

        let eligible: Bool
        if context.isRecording {
            eligible = !context.isWebContentVisible
        } else if !context.hasWebContent || !context.mediaSessionIsActive {
            eligible = false
        } else {
            switch context.mediaContentType {
            case .audioOnly:
                eligible = context.isPictureInPictureActive
            case .audioVideo:
                eligible = !context.isWebContentVisible && !context.isMuted
                    && (context.activatesWhenInaudible || context.isAudible)
            case .deprecatedUnknown, .videoOnly, nil:
                eligible = false
            }
        }

        if eligible && !context.suppressRequest { return .request }
        return context.isPictureInPictureActive ? .exit : .none
    }
}
