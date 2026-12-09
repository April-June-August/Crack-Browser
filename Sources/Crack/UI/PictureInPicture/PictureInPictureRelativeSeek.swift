import Foundation
import CoreMedia

/// ObservablePlayer seek binding quantizes through CMTime's millisecond
/// timescale before PIPPlaybackController's fcvtzs Int64-second boundary.
/// Keep the local optimistic time fractional; only the transport is converted.
enum PictureInPictureRelativeSeek {
    static func transportTime(_ target: Double) -> Double? {
        guard target.isFinite else { return nil }
        let time = CMTime(seconds: target, preferredTimescale: 1000)
        guard time.isValid, !time.isIndefinite, time.seconds.isFinite,
              let seconds = Int64(exactly: time.seconds.rounded(.towardZero)) else { return nil }
        return Double(seconds)
    }
}
