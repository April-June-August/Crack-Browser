import Foundation

/// Semantic cases, deliberately independent of Chromium and Swift enum ABI tags.
enum CrackLinkNavigationDisposition: Equatable {
    case currentTab, newForegroundTab, newBackgroundTab, newWindow, newPopup
    case littleWindow, splitView, download, pictureInPicture, ignore, other
}

struct CrackLinkNavigationModifiers: OptionSet, Equatable {
    let rawValue: UInt
    static let shift = Self(rawValue: 1)
    static let control = Self(rawValue: 2)
    static let option = Self(rawValue: 4)
    static let command = Self(rawValue: 8)
    static let numericPad = Self(rawValue: 16)
    static let capsLock = Self(rawValue: 32)
    static let help = Self(rawValue: 64)
    static let function = Self(rawValue: 128)

    var isExactlyShiftAmongPrimaryModifiers: Bool {
        (rawValue & ~UInt(0xf0)) == Self.shift.rawValue
    }
}

/// Arc's link decisions, with a CEF adaptation boundary.
struct CrackLinkNavigationPolicy {
    enum Phase { case navigationAction, newContent }
    enum SourceContext { case favorite, pinned, today, unassociated }
    enum WindowKind { case regular, little }
    /// Semantic parser results; these are not Swift ABI discriminant values.
    enum ArcNetURLKind: Equatable {
        case boost, document, easel, folder, splitView, space, invite, browseForMe, quit, restart
        case welcome(hasPayload: Bool)

        var preventsPeek: Bool {
            switch self {
            case .boost, .folder, .splitView, .space: return true
            case .welcome(let hasPayload): return !hasPayload
            default: return false
            }
        }
    }
    enum Outcome: Equatable {
        case open(CrackLinkNavigationDisposition)
        case peek
    }

    struct Preferences {
        var modalEnabled = true
        var disableShiftClickToOpenLinksInModal = false
        var optionCommandClickLittleArcEntryPointEnabled = true
    }

    struct Input {
        var phase: Phase
        var disposition: CrackLinkNavigationDisposition
        var targetURL: URL
        var modifiers: CrackLinkNavigationModifiers = []
        var sourceContext: SourceContext = .unassociated
        var windowKind: WindowKind = .regular
        var currentURL: URL? = nil
        var savedPinnedURL: URL? = nil
        var sourceIsInSplitView = false
        var authenticationFlowIsUnlocked = false
        var hasActivePeek = false
        /// The owner classifies native application URLs before CEF web routing.
        var targetIsNativeURL = false
        var preferences = Preferences()
    }

    static func resolve(_ input: Input) -> Outcome {
        switch input.phase {
        case .newContent:
            // No same-domain or image-type test on created content.
            guard input.disposition == .newForegroundTab,
                  peekIsEligible(input),
                  !isMeetingJoinURL(input.targetURL),
                  input.sourceContext == .favorite || input.sourceContext == .pinned else {
                return .open(input.disposition)
            }
            return .peek

        case .navigationAction:
            // New windows are handled before the source-context routing path.
            if input.disposition == .newWindow {
                if !input.hasActivePeek, input.modifiers.contains(.shift), peekIsEligible(input) {
                    return .peek
                }
                return .open(.newWindow)
            }
            // These rewrites apply to the supplied disposition, not to a guessed
            // disposition synthesized from the modifier keys.
            var disposition = input.disposition
            switch disposition {
            case .currentTab, .newForegroundTab: break
            case .newBackgroundTab:
                if input.modifiers.contains([.option, .command]),
                   input.preferences.optionCommandClickLittleArcEntryPointEnabled {
                    return .open(.littleWindow)
                }
                if input.modifiers.contains(.option) { return .open(.splitView) }
                if input.windowKind == .little { return .open(.currentTab) }
            case .newPopup: return .open(.newForegroundTab)
            default: return .open(disposition)
            }

            // Arc Search has a dedicated source path. Unlike the created-content gate,
            // this path can open Peek from Today.
            if input.currentURL?.host == "search.arc.net" {
                if disposition != .newBackgroundTab, !input.hasActivePeek, peekIsEligible(input) {
                    return .peek
                }
                return .open(disposition == .newBackgroundTab ? .newBackgroundTab : .newForegroundTab)
            }

            // Preserve a pinned tab's saved host and its live host.
            // Split children and an explicit authentication unlock bypass this
            // host lock. Air Traffic Control destinations are resolved by the
            // owner, independently of these ordinary same-Space decisions.
            guard input.sourceContext == .favorite || input.sourceContext == .pinned,
                  let saved = input.savedPinnedURL,
                  !input.sourceIsInSplitView,
                  !input.authenticationFlowIsUnlocked else { return .open(disposition) }
            if let current = input.currentURL {
                if input.targetURL.host == current.host || input.targetURL.host == saved.host {
                    return .open(disposition)
                }
                if isAuthenticationNavigation(from: current, to: input.targetURL) {
                    return .open(disposition)
                }
            }
            if disposition != .newBackgroundTab { disposition = .newForegroundTab }
            return .open(disposition)
        }
    }

    /// An owner that creates content directly after a navigation rewrite must
    /// apply the second phase too, just as Arc's later content-created callback
    /// does.
    static func resolveCreatedContent(_ input: Input,
                                      disposition: CrackLinkNavigationDisposition) -> Outcome {
        var created = input
        created.phase = .newContent
        created.disposition = disposition
        return resolve(created)
    }

    private static func peekIsEligible(_ input: Input) -> Bool {
        guard input.windowKind == .regular, !input.modifiers.contains(.command),
              !input.targetIsNativeURL, !targetPreventsPeek(input.targetURL) else { return false }
        if input.modifiers.isExactlyShiftAmongPrimaryModifiers {
            return !input.preferences.disableShiftClickToOpenLinksInModal
        }
        return input.preferences.modalEnabled
    }

    /// Excludes only boost/folder/split/space and welcome with no payload. A
    /// recognized arc.net URL is not automatically an exclusion.
    static func targetPreventsPeek(_ original: URL) -> Bool {
        classifyArcNetURL(original)?.preventsPeek ?? false
    }

    /// Parses arc.net URLs. Unrecognized URLs return nil, which the eligibility
    /// check permits. Crack's own internal URL handler remains an earlier
    /// transport boundary.
    static func classifyArcNetURL(_ original: URL) -> ArcNetURLKind? {
        guard original.host == "arc.net" || original.host == "search.arc.net",
              let url = URL(string: original.absoluteString.replacingOccurrences(
                of: "%2F", with: "_FORWARD_SLASH_")) else { return nil }
        let paths = url.pathComponents
        if let scheme = url.scheme, ["chrome", "arc", "arcbrowser"].contains(scheme) {
            if url.host == "quit" { return .quit }
            if url.host == "restart" { return .restart }
        }
        func queryValue(_ name: String) -> String? {
            URLComponents(string: url.absoluteString)?.queryItems?.first { $0.name == name }?.value
        }
        if let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            if paths.count == 3, paths[0] == "/", paths[1] == "gift", !paths[2].isEmpty { return .invite }
            if paths.isEmpty || paths == ["/"] {
                if let value = queryValue("gift"), !value.isEmpty { return .invite }
            }
        }
        if url.host == "search.arc.net", queryValue("q") != nil { return .browseForMe }
        guard paths.count > 1 else { return nil }
        if paths.count > 2, let identifier = paths[2].removingPercentEncoding, !identifier.isEmpty {
            switch paths[1] {
            case "boost": return .boost
            case "p": return .document
            case "e": return .easel
            case "folder": return .folder
            case "space": return .space
            case "split": return .splitView
            default: break
            }
        }
        // The URL parser emits welcome with both payload words zero. The
        // caller separately permits nonempty welcome payloads from other data.
        return paths[1] == "welcome-to-arc" ? .welcome(hasPayload: false) : nil
    }

    /// Calls the three existing meeting URL classifiers.
    static func isMeetingJoinURL(_ url: URL) -> Bool {
        guard let host = url.host else { return false }
        let paths = url.pathComponents
        let lowerHost = host.lowercased()
        if (lowerHost == "zoom.us" || lowerHost.hasSuffix(".zoom.us")), paths.count > 1,
           let last = paths.last, !last.isEmpty,
           CharacterSet.decimalDigits.isSuperset(of: CharacterSet(charactersIn: last)),
           paths[paths.count - 2] == "j" || paths[paths.count - 2] == "s" { return true }
        if host == "meet.google.com", paths.count == 2 { return true }
        if ["teams.microsoft.com", "teams.cloud.microsoft", "teams.live.com"].contains(lowerHost),
           paths.count > 3, paths[1] == "l", paths[2] == "meetup-join" { return true }
        return false
    }

    /// All nine rules are evaluated. These exceptions preserve authentication
    /// navigation in its existing tab; they are not Peek rules.
    static func isAuthenticationNavigation(from current: URL, to target: URL,
                                           suffixRules: CrackPublicSuffixRules = .bundled) -> Bool {
        guard let targetHost = target.host else { return false }
        let targetParts = targetHost.split(separator: ".").map(String.init)
        let paths = target.pathComponents
        let currentDomain = current.host.flatMap { suffixRules.registrableDomain($0) }
        let targetDomain = suffixRules.registrableDomain(targetHost)
        if let currentDomain, currentDomain == targetDomain {
            let authenticationLabels: Set<String> = [
                "myaccount", "profile", "account", "accounts", "signin", "user",
                "email", "secure", "login", "id", "auth",
            ]
            if paths.contains("login") || !authenticationLabels.isDisjoint(with: targetParts) { return true }
        }
        if let sourceHost = current.host {
            let sourceParts = sourceHost.split(separator: ".").map(String.init)
            if targetParts.count > sourceParts.count,
               Array(targetParts.dropFirst()) == sourceParts, targetParts.first == "console" { return true }
        }
        if targetHost == "accounts.google.com" { return true }
        if targetHost == "appleid.apple.com", paths.count > 1, paths[1] == "auth" { return true }
        if targetHost.contains("oauth") || paths.contains(where: { $0.hasPrefix("oauth") }) { return true }
        if targetDomain == "okta.com" { return true }
        if targetDomain == "google.com", paths.last == "acs" { return true }
        if targetHost == "login.microsoftonline.com", paths.contains(where: { $0.hasPrefix("oauth") }) { return true }
        if targetHost == "login.live.com", paths.last == "post.srf" { return true }
        if current.host?.hasSuffix(".atlassian.net") == true,
           target.absoluteString.hasPrefix("https://id.atlassian.com/login") { return true }
        return false
    }
}

/// The exact suffix dataset bundled by Arc, with its native
/// exception-before-wildcard-before-basic-rule order.
struct CrackPublicSuffixRules {
    private var basic: Set<String> = []
    private var wildcard: Set<String> = []
    private var exceptions: Set<String> = []

    init(text: String) {
        for line in text.split(whereSeparator: \.isNewline) {
            let rule = line.trimmingCharacters(in: .whitespaces)
            guard !rule.isEmpty, !rule.hasPrefix("//") else { continue }
            if rule.hasPrefix("!") { exceptions.insert(String(rule.dropFirst())) }
            else if rule.hasPrefix("*.") { wildcard.insert(String(rule.dropFirst(2))) }
            else { basic.insert(rule) }
        }
    }

    static let bundled: Self = {
        let url = Bundle.main.resourceURL?
            .appendingPathComponent("link-navigation/public_suffix_list.dat")
        return Self(text: url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
    }()

    func registrableDomain(_ host: String) -> String? {
        // The full-rule matcher preserves input case; only the basic fallback
        // lowercases. Neither trims empty labels.
        let parts = host.components(separatedBy: ".")
        guard parts.count >= 2 else { return nil }
        // DomainParser's exception/wildcard rules are ranked by specificity.
        for start in parts.indices {
            let candidate = parts[start...].joined(separator: ".")
            if exceptions.contains(candidate) { return candidate }
        }
        for start in parts.indices.dropLast() {
            let candidate = parts[(start + 1)...].joined(separator: ".")
            if wildcard.contains(candidate) {
                guard start > 0 else { return nil }
                return parts[(start - 1)...].joined(separator: ".")
            }
        }
        let lowerParts = host.lowercased().components(separatedBy: ".")
        for start in lowerParts.indices {
            if basic.contains(lowerParts[start...].joined(separator: ".")) {
                guard start > 0 else { return nil }
                return lowerParts[(start - 1)...].joined(separator: ".")
            }
        }
        return nil
    }
}
