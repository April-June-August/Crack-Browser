import Foundation

/// Runtime URL ownership, independent of a tab's pinned/sidebar structure.
/// Arc returns an optional state update before replacing the live URL; a
/// missing update preserves the existing authentication entry URL.
enum CrackLinkAuthenticationLock: Equatable {
    case intrinsic
    case authentication(entryURL: URL)

    var isUnlocked: Bool {
        if case .authentication = self { return true }
        return false
    }

    /// `currentURL` is the last committed engine URL, not the already-updated
    /// sidebar/model URL. Native/imperative navigation admission is a separate
    /// transport concern; this URL-update state machine has no gesture or
    /// redirect predicate.
    @discardableResult
    mutating func update(currentURL: URL?, targetURL: URL?, savedPinnedURL: URL?,
                         sourceContext: CrackLinkNavigationPolicy.SourceContext,
                         suffixRules: CrackPublicSuffixRules = .bundled) -> Bool {
        let next: Self
        switch self {
        case .intrinsic:
            guard let currentURL, let targetURL,
                  currentURL.host != targetURL.host,
                  CrackLinkNavigationPolicy.isAuthenticationNavigation(from: currentURL, to: targetURL,
                                                                     suffixRules: suffixRules) else { return false }
            next = .authentication(entryURL: currentURL)
        case let .authentication(entryURL):
            guard let targetHost = targetURL?.host else { return false }
            if targetHost == entryURL.host {
                next = .intrinsic
            } else if (sourceContext == .favorite || sourceContext == .pinned),
                      targetHost == savedPinnedURL?.host {
                next = .intrinsic
            } else {
                return false
            }
        }
        self = next
        return true
    }
}
