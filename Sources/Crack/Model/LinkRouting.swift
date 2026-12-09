import Foundation

/// The native rule resolver reads Space identity/profile from the owning
/// sidebar container. Little owns a separate synthetic Space, not a global one.
protocol LinkRoutingSpaceContext {
    var id: UUID { get }
    var profileID: UUID { get }
}
extension Space: LinkRoutingSpaceContext {}

struct LinkRoutingSpace: LinkRoutingSpaceContext, Equatable {
    let id: UUID
    let profileID: UUID
}

/// Arc LinkSourceTextMatchingStyle: `matches` / `contains`.
enum LinkMatchStyle: String, Codable, CaseIterable, Identifiable {
    case equals, contains
    var id: String { rawValue }
    var label: String { self == .equals ? "Is equal to" : "Contains" }
}

/// Preserve both native destination enums: the window kind and its
/// ProfileDestination (`mostRecent`, `space`, or `profile`).
enum LinkDestination: Codable, Hashable {
    case mostRecentSpace
    case space(UUID)
    case profile(UUID)
    case littleWindow
    case littleWindowInSpace(UUID)
    case littleWindowInProfile(UUID)

    var isLittleWindow: Bool {
        switch self {
        case .littleWindow, .littleWindowInSpace, .littleWindowInProfile: return true
        default: return false
        }
    }

    /// An explicit internal rule is normalized before navigation. A profile
    /// destination uses the nearest Space in sidebar order, not MRU.
    func normalizedInternalDestination<S: LinkRoutingSpaceContext>(currentSpaceID: UUID, orderedSpaces: [S]) -> LinkDestination? {
        switch self {
        case .mostRecentSpace: return nil
        case .space(let id): return id == currentSpaceID ? nil : self
        case .profile(let profile):
            let currentIndex = orderedSpaces.firstIndex { $0.id == currentSpaceID } ?? 0
            if orderedSpaces.first(where: { $0.id == currentSpaceID })?.profileID == profile { return nil }
            var chosen: (distance: Int, id: UUID)?
            for (index, space) in orderedSpaces.enumerated() where space.profileID == profile {
                let distance = abs(index - currentIndex)
                if chosen == nil || distance < chosen!.distance { chosen = (distance, space.id) }
            }
            return chosen.flatMap { $0.id == currentSpaceID ? nil : .space($0.id) }
        case .littleWindowInSpace: return .littleWindow
        case .littleWindow, .littleWindowInProfile: return self
        }
    }
}

struct LinkRouteComponent: Codable, Equatable {
    var match: LinkMatchStyle = .contains
    var text = ""
    var sourceID: String? = nil

    func matches(_ url: URL) -> Bool {
        switch match {
        case .equals:
            // Only host and path are compared.
            guard let target = Self.matchURL(Self.canonicalURL(url).absoluteString),
                  let rule = Self.matchURL(text) else { return false }
            let normalizedRule = Self.canonicalURL(rule)
            return target.host == normalizedRule.host && target.path == normalizedRule.path
        case .contains:
            let target = url.absoluteString.lowercased()
            if let parsed = Self.looseURL(text) {
                let rule = Self.canonicalURL(parsed)
                if rule.scheme == "https", let host = rule.host, !host.isEmpty,
                   target.contains(rule.absoluteString.lowercased()) { return true }
            }
            let text = text.lowercased()
            return target.contains(text) || Self.canonicalURL(url).absoluteString.lowercased().contains(text)
        }
    }

    // The same six URL gates as external sidebar navigation, without the trimming
    // performed by that separate path.
    private static let urlPatterns = [
        #"^(http(s)?:\/\/)?(localhost|127\.0\.0\.1)(:[0-9]{1,5})?((\?|\/|#).*)?"#,
        #"^(http(s)?:\/\/)?(([0-9]{1,3})\.){3}([0-9]{1,3})(:[0-9]{1,5})?((\?|\/|#).*)?"#,
        #"^(http(s)?:\/\/)?(([a-z0-9\-]+)\.)+[a-z]{2,}(:[0-9]{1,5})?((\?|\/|#).*)?"#,
        #"^(chrome:\/\/)(.*)"#, #"^(arc:\/\/)(.*)"#, #"^(file:\/\/)(.*)"#,
    ].map { try! Regex($0) }
    private static let schemePatterns = [
        #"^(http(s)?:\/\/)(.*)"#, #"^(chrome:\/\/)(.*)"#, #"^(file:\/\/)(.*)"#,
    ].map { try! Regex($0) }
    private static let allowedURLCharacters: CharacterSet = {
        var value = CharacterSet(charactersIn: "#")
        for part in [CharacterSet.urlUserAllowed, .urlPasswordAllowed, .urlHostAllowed,
                     .urlPathAllowed, .urlQueryAllowed, .urlFragmentAllowed] { value.formUnion(part) }
        return value
    }()
    private static func looseURL(_ text: String) -> URL? {
        let lowercase = text.lowercased()
        guard urlPatterns.contains(where: { (try? $0.wholeMatch(in: lowercase)) != nil }) else { return nil }
        let value = schemePatterns.contains(where: { (try? $0.wholeMatch(in: lowercase)) != nil }) ? text : "http://" + text
        guard let decoded = value.removingPercentEncoding,
              let encoded = decoded.addingPercentEncoding(withAllowedCharacters: allowedURLCharacters) else { return nil }
        return URLComponents(string: encoded)?.url
    }

    /// Parse a host-bearing URL, supplying HTTPS when no scheme is present. Its
    /// initial www removal is deliberately case sensitive.
    private static func matchURL(_ text: String) -> URL? {
        guard var components = URLComponents(string: text) else { return nil }
        if components.scheme == nil { return matchURL("https://" + text) }
        guard let host = components.host else { return nil }
        if host.hasPrefix("www.") { components.host = String(host.dropFirst(4)) }
        return components.url
    }

    /// Lowercase the complete URL, normalize HTTP, one www label and one trailing
    /// slash, retain hashbang fragments and remove empty / utm_ query values. This
    /// is not a general URL equivalence.
    private static func canonicalURL(_ url: URL) -> URL {
        guard var components = URLComponents(string: url.absoluteString.lowercased()) else { return url }
        // A relative URLComponents string is handled before the rest.
        if components.scheme == nil, components.host == nil,
           let text = components.string, let absolute = URLComponents(string: "https://" + text) {
            components = absolute
        }
        if components.scheme == nil || components.scheme == "http" { components.scheme = "https" }
        if let host = components.host, host.lowercased().hasPrefix("www.") {
            components.host = host.split(separator: ".").dropFirst().joined(separator: ".")
        }
        if let fragment = components.fragment, fragment.hasPrefix("!") {
            if fragment.hasSuffix("/") { components.fragment = String(fragment.dropLast()) }
        } else {
            components.fragment = nil
            if components.path.hasSuffix("/") { components.path.removeLast() }
        }
        if let items = components.queryItems {
            let retained = items.filter { !($0.value ?? "").isEmpty && !$0.name.hasPrefix("utm_") }
            components.queryItems = retained.isEmpty ? nil : retained
        }
        return components.url ?? url
    }
}

struct LinkRoute: Codable, Identifiable, Equatable {
    var id = UUID()
    var sourceID: String? = nil
    var sourceComponents: [LinkRouteComponent]
    var destination: LinkDestination

    init(id: UUID = UUID(), sourceID: String? = nil,
         sourceComponents: [LinkRouteComponent], destination: LinkDestination = .mostRecentSpace) {
        self.id = id
        self.sourceID = sourceID
        self.sourceComponents = sourceComponents
        self.destination = destination
    }

    init(match: LinkMatchStyle = .contains, text: String = "", destination: LinkDestination = .mostRecentSpace) {
        self.init(sourceComponents: [LinkRouteComponent(match: match, text: text)], destination: destination)
    }

    // The existing single-condition editor edits the first condition only;
    // imported additional AND conditions retain their values and identities.
    var match: LinkMatchStyle {
        get { sourceComponents.first?.match ?? .contains }
        set {
            if sourceComponents.isEmpty { sourceComponents.append(LinkRouteComponent()) }
            sourceComponents[0].match = newValue
        }
    }
    var text: String {
        get { sourceComponents.first?.text ?? "" }
        set {
            if sourceComponents.isEmpty { sourceComponents.append(LinkRouteComponent()) }
            sourceComponents[0].text = newValue
        }
    }

    func matches(_ url: String) -> Bool {
        guard let url = URL(string: url) else { return false }
        // Every component must match; an empty list succeeds.
        return sourceComponents.allSatisfy { $0.matches(url) }
    }

    static let googleMeet = LinkRoute(match: .contains, text: "meet.google.com", destination: .mostRecentSpace)
}

extension AppSettings {
    /// Little's implicit profile is a per-host directory preference, not the
    /// Space carried by the Little destination. The owner supplies the last
    /// standard profile when no matching saved preference exists.
    func externalLittleProfileID(for url: String, destination: LinkDestination) -> UUID? {
        if case .littleWindowInProfile(let id) = destination { return id }
        guard var host = URL(string: url)?.host else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return domainToProfilePreferences[host]
    }

    /// External profile admission keeps a suitable window's current Space when
    /// its Profile already matches, otherwise takes the first Space belonging to
    /// the target Profile. Unlike internal routing this is not a nearest-index
    /// search. An absent target profile has no opening effect.
    func externalMainSpaceID(destination: LinkDestination, currentSpaceID: UUID?, orderedSpaces: [Space]) -> UUID? {
        switch destination {
        case .profile(let id):
            guard let first = orderedSpaces.first(where: { $0.profileID == id }) else { return nil }
            if let currentSpaceID, orderedSpaces.first(where: { $0.id == currentSpaceID })?.profileID == id { return currentSpaceID }
            return first.id
        case .space(let id): return orderedSpaces.contains(where: { $0.id == id }) ? id : currentSpaceID
        case .mostRecentSpace: return currentSpaceID
        default: return nil
        }
    }
    /// Internal navigation uses explicit routes only. A returned most-recent-Space
    /// destination is a matched rule, which its owner normalizes to no internal
    /// rerouting; it must not fall through to a later rule.
    func internalMatchingDestination(for url: String) -> LinkDestination? {
        linkRoutes.first { $0.matches(url) }?.destination
    }

    /// External URL admission additionally uses State.defaultDestination.
    func destination(forExternalURL url: String) -> LinkDestination {
        internalMatchingDestination(for: url) ?? defaultLinkDestination
    }
}
