import Foundation

/// Arc's sidebar external-drop URL gate and loose-string conversion.
/// A nil result is passed to the destination profile's search engine by the caller.
enum SidebarExternalNavigation {
    private static let urlPatterns: [Regex<AnyRegexOutput>] = [
        #"^(http(s)?:\/\/)?(localhost|127\.0\.0\.1)(:[0-9]{1,5})?((\?|\/|#).*)?"#,
        #"^(http(s)?:\/\/)?(([0-9]{1,3})\.){3}([0-9]{1,3})(:[0-9]{1,5})?((\?|\/|#).*)?"#,
        #"^(http(s)?:\/\/)?(([a-z0-9\-]+)\.)+[a-z]{2,}(:[0-9]{1,5})?((\?|\/|#).*)?"#,
        #"^(chrome:\/\/)(.*)"#,
        #"^(arc:\/\/)(.*)"#,
        #"^(file:\/\/)(.*)"#,
    ].map { try! Regex($0) }

    // The scheme helper deliberately has no arc:// case even though the
    // recognition gate above includes it. Preserve that distinction.
    private static let schemePatterns: [Regex<AnyRegexOutput>] = [
        #"^(http(s)?:\/\/)(.*)"#,
        #"^(chrome:\/\/)(.*)"#,
        #"^(file:\/\/)(.*)"#,
    ].map { try! Regex($0) }

    private static let allowedURLCharacters: CharacterSet = {
        var result = CharacterSet(charactersIn: "#")
        result.formUnion(.urlUserAllowed)
        result.formUnion(.urlPasswordAllowed)
        result.formUnion(.urlHostAllowed)
        result.formUnion(.urlPathAllowed)
        result.formUnion(.urlQueryAllowed)
        result.formUnion(.urlFragmentAllowed)
        return result
    }()

    static func looseURL(_ value: String) -> URL? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let lowercased = value.lowercased()
        guard matchesWhole(lowercased, patterns: urlPatterns) else { return nil }
        let withScheme = matchesWhole(lowercased, patterns: schemePatterns)
            ? value : "http://" + value
        guard let decoded = withScheme.removingPercentEncoding,
              let encoded = decoded.addingPercentEncoding(withAllowedCharacters: allowedURLCharacters)
        else { return nil }
        return URLComponents(string: encoded)?.url
    }

    private static func matchesWhole(_ value: String, patterns: [Regex<AnyRegexOutput>]) -> Bool {
        patterns.contains { (try? $0.wholeMatch(in: value)) != nil }
    }
}
