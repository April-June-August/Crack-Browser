import Foundation
import Observation

/// Multipliers on a vibrant theme's gradient opacity, for calibration. They can
/// be changed at run time with `crack://debug?alpha=1&alphaTop=1&alphaBottom=1`.
@MainActor @Observable
final class CrackTuning {
    static let shared: CrackTuning = {
        let t = CrackTuning()
        // CRACK_TUNING="alpha=1&alphaTop=1" configures a test instance at launch.
        if let env = ProcessInfo.processInfo.environment["CRACK_TUNING"] {
            var q: [String: String] = [:]
            for pair in env.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { q[kv[0]] = kv[1] }
            }
            t.apply(q)
        }
        return t
    }()

    /// Multiplier on the theme's gradient opacity (vibrant themes only).
    var gradientAlphaScale: Double = 1
    /// Separate multipliers on the top and bottom gradient opacity (calibration only).
    var gradientAlphaTopScale: Double = 1
    var gradientAlphaBottomScale: Double = 1

    func apply(_ q: [String: String]) {
        if let v = q["alpha"].flatMap(Double.init) { gradientAlphaScale = v }
        if let v = q["alphaTop"].flatMap(Double.init) { gradientAlphaTopScale = v }
        if let v = q["alphaBottom"].flatMap(Double.init) { gradientAlphaBottomScale = v }
    }
}
