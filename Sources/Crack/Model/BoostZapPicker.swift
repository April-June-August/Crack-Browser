import CoreGraphics
import Foundation

/// One selector the page script offers for a clicked element, with how many elements it matches.
struct BoostSelectorCandidate: Equatable {
    var selector: String
    var matches: Int
}

/// The calls into Arc's SelectorPicker.js (ARC_BoostsEditor.bundle) and the reading of its answers.
/// The script defines three functions on `window`; Arc calls them with these exact shapes.
enum BoostZapPicker {
    static let functionNames = ["getHoveredElement", "getSelectorCandidates", "rectsForSelector"]

    /// Evaluates `call` when the script is present; otherwise answers `missing` so the caller installs it.
    static let missing = "__crack_selector_picker_missing__"
    static func guarded(_ call: String) -> String {
        "(typeof window.getHoveredElement === 'function') ? (\(call)) : '\(missing)'"
    }

    static func hoveredElementCall(at point: CGPoint) -> String { "getHoveredElement({x: \(number(point.x)), y: \(number(point.y))})" }
    static func candidatesCall(at point: CGPoint) -> String { "getSelectorCandidates({x: \(number(point.x)), y: \(number(point.y))}, {})" }
    static func rectsCall(selector: String) -> String { "rectsForSelector(\(quoted(selector)))" }

    /// Crack runs the script in the page's own world, so its three functions are taken away again afterwards.
    static let uninstallCall = functionNames.map { "delete window.\($0)" }.joined(separator: "; ") + "; undefined"

    static func hoveredElement(from value: Any?) -> (hash: String, rect: CGRect)? {
        guard let object = value as? [String: Any], let hash = object["hash"] as? String, let rect = rect(from: object["rect"]) else { return nil }
        return (hash, rect)
    }

    static func candidates(from value: Any?) -> [BoostSelectorCandidate] {
        (value as? [[String: Any]] ?? []).compactMap { item in
            guard let selector = item["selector"] as? String, !selector.isEmpty, let matches = (item["matches"] as? NSNumber)?.intValue else { return nil }
            return BoostSelectorCandidate(selector: selector, matches: matches)
        }
    }

    static func rects(from value: Any?) -> [CGRect] { (value as? [Any] ?? []).compactMap(rect(from:)) }

    static func rect(from value: Any?) -> CGRect? {
        guard let object = value as? [String: Any] else { return nil }
        func double(_ key: String) -> Double? { (object[key] as? NSNumber)?.doubleValue }
        guard let x = double("x"), let y = double("y"), let width = double("width"), let height = double("height") else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// "Zap this": the script sorts by matches, fewest first, and Arc selects the first.
    static func thisCandidate(in candidates: [BoostSelectorCandidate]) -> BoostSelectorCandidate? { candidates.first }

    /// "Zap all related elements": the narrowest candidate that matches more than the element itself.
    /// On Arc's test page the script returns `:nth-child(17)` (1), `.zapme` (2), `:last-child > div` (13)
    /// and `div` (35), and Arc showed `2 .zapme` for this button. The rule's code was not located.
    static func relatedCandidate(in candidates: [BoostSelectorCandidate]) -> BoostSelectorCandidate? {
        candidates.dropFirst().first { $0.matches > 1 }
    }

    /// Chromium's page zoom: each level is a factor of 1.2.
    static func zoomFactor(level: Double) -> CGFloat { CGFloat(pow(1.2, level)) }
    /// A point of the web view to the page's CSS pixels, and a page rectangle back.
    static func pagePoint(_ point: CGPoint, zoom: CGFloat) -> CGPoint { CGPoint(x: point.x / zoom, y: point.y / zoom) }
    static func viewRect(_ rect: CGRect, zoom: CGFloat) -> CGRect {
        CGRect(x: rect.minX * zoom, y: rect.minY * zoom, width: rect.width * zoom, height: rect.height * zoom)
    }

    private static func number(_ value: CGFloat) -> String { String(Double((value * 100).rounded() / 100)) }
    private static func quoted(_ string: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [string]), let text = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(text.dropFirst().dropLast())
    }
}
