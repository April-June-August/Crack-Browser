import Foundation

/// The single dot a tab shows while its page uses a capture device.
enum MediaCaptureIndicator: Equatable, Sendable {
    case microphone
    case camera
}

/// The capture devices a tab's page is using right now.
struct MediaCaptureState: Equatable, Sendable {
    var camera = false
    var microphone = false

    var isActive: Bool { camera || microphone }

    /// Crack follows the macOS and iOS privacy indicators: orange while only
    /// the microphone is in use, green for the camera, and green when both
    /// are in use. This is a Crack adaptation. Arc shows one red dot, and
    /// only while the camera and the microphone are in use together.
    var indicator: MediaCaptureIndicator? {
        if camera { return .camera }
        return microphone ? .microphone : nil
    }

    /// What the indicator means, for tooltips.
    var explanation: String? {
        switch (camera, microphone) {
        case (true, true): return "This tab is using your camera and microphone"
        case (true, false): return "This tab is using your camera"
        case (false, true): return "This tab is using your microphone"
        case (false, false): return nil
        }
    }
}
