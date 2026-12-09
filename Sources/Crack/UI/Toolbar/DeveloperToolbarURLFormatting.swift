import Foundation

/// Arc's developer toolbar display formatting.
/// Navigation keeps the original URL; only this presentation string is trimmed.
enum DeveloperToolbarURLFormatting {
    static func string(for raw: String) -> String {
        guard let url = URL(string: raw) else { return raw }
        let slash = CharacterSet(charactersIn: "/")
        return url.query == nil && url.path.trimmingCharacters(in: slash).isEmpty
            ? url.absoluteString.trimmingCharacters(in: slash)
            : url.absoluteString
    }
}
