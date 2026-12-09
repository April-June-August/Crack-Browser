import Foundation

/// Arc's ordered URL rules, copied from its shipped behavior resource.
struct PictureInPictureSiteConfiguration: Sendable {
    struct Configuration: Equatable, Sendable {
        let disallowed: Bool
        let customAttributes: Set<String>
    }

    private struct DisallowedURL: Decodable, Sendable {
        let urlRegex: String
    }

    private struct Site: Decodable, Sendable {
        let urlRegex: String
        let customAttributes: [String]
    }

    private struct Rules: Decodable, Sendable {
        let pipDisallowList: [DisallowedURL]
        let pipSiteConfigs: [Site]
    }

    private let rules: Rules

    init(data: Data) throws {
        rules = try JSONDecoder().decode(Rules.self, from: data)
    }

    private init(rules: Rules) {
        self.rules = rules
    }

    private static let empty = Self(rules: Rules(pipDisallowList: [], pipSiteConfigs: []))

    private static let bundled: Self = {
        let assetDirectory: URL
        if let override = ProcessInfo.processInfo.environment["CRACK_ASSETS"] {
            assetDirectory = URL(fileURLWithPath: override, isDirectory: true)
        } else if let resources = Bundle.main.resourceURL {
            assetDirectory = resources.appendingPathComponent("CrackAssets", isDirectory: true)
        } else {
            return empty
        }
        let url = assetDirectory.appendingPathComponent("PictureInPictureSiteConfiguration.json")
        do {
            return try Self(data: Data(contentsOf: url))
        } catch {
            // Native RemoteConfig falls back to empty arrays if no data decodes.
            return empty
        }
    }()

    static func configuration(for url: String) -> Configuration {
        bundled.evaluate(url)
    }

    func evaluate(_ absoluteURLString: String) -> Configuration {
        // Native uses String.range on the full absolute URL, options 0x401.
        func matches(_ pattern: String) -> Bool {
            absoluteURLString.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        let disallowed = rules.pipDisallowList.contains { matches($0.urlRegex) }
        // The first matching site config wins; native does not merge attributes.
        let attributes = rules.pipSiteConfigs.first { matches($0.urlRegex) }?.customAttributes ?? []
        return Configuration(disallowed: disallowed, customAttributes: Set(attributes))
    }
}
