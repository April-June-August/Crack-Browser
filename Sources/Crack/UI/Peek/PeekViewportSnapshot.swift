import AppKit
import CrackCEF
import ImageIO

/// CEF compositor pixels for Peek. This uses the existing native viewport
/// service and does not capture another window or attach a DevTools debugger.
@MainActor
enum PeekViewportSnapshot {
    static func capture(_ browser: CrackBrowser, completion: @escaping (CGImage?) -> Void) {
        browser.sendOneShotDevToolsMethod("CrackSnapshot.captureViewport", params: "{}") { result, _ in
            MainActor.assumeIsolated { completion(image(fromResult: result)) }
        }
    }

    /// The image in a viewport capture result, a JSON object whose `data` is
    /// the base64 encoded image.
    static func image(fromResult result: String?) -> CGImage? {
        guard let result,
              let payload = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any],
              let encoded = payload["data"] as? String,
              let data = Data(base64Encoded: encoded),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
