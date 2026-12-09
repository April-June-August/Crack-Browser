import Foundation

/// Arc's explicit ATC owner boundary, separate from modifier rewriting and
/// created-content Peek eligibility. See routing/REPORT.md, internal ATC section.
enum LinkInternalRoutingPolicy {
    enum HistoryRoute: Equatable {
        case navigate
        case createNewTab(spaceID: UUID)
        case createNewTabInLittleWindow(profileID: UUID?)
    }
    struct Plan: Equatable {
        var outcome: CrackLinkNavigationPolicy.Outcome
        var destinationSpaceID: UUID? = nil
        var littleProfileID: UUID? = nil
        var clearReferrer = false
        var crossesProfile = false
        var hasExplicitOwnerRoute: Bool {
            destinationSpaceID != nil || littleProfileID != nil || clearReferrer
        }
    }

    /// `applicationSpaceIDs` lists the Spaces of the application sidebar. An
    /// incognito or Little window's own container holds none of them; a rule
    /// that names one of them opens its link in a new tab of that window.
    static func resolve<S: LinkRoutingSpaceContext>(_ input: CrackLinkNavigationPolicy.Input, settings: AppSettings,
                        currentSpaceID: UUID, orderedSpaces: [S],
                        applicationSpaceIDs: Set<UUID> = []) -> Plan {
        let action = CrackLinkNavigationPolicy.resolve(input)
        let explicit = allowsExplicitRouting(input)
            ? settings.internalMatchingDestination(for: input.targetURL.absoluteString)?
                .normalizedInternalDestination(currentSpaceID: currentSpaceID, orderedSpaces: orderedSpaces)
            : nil
        // Routing is only admitted for ordinary current / foreground / regular
        // background dispositions. Popup and modifier-specific owners bypass it.
        if navigationStageAdmitsRouting(input), let explicit {
            switch explicit {
            case .littleWindow:
                return Plan(outcome: .open(.littleWindow), clearReferrer: true)
            case .littleWindowInProfile(let profile):
                return Plan(outcome: .open(.littleWindow), littleProfileID: profile, clearReferrer: true)
            case .space(let destination):
                // A dangling current-stage Space destination aborts.
                let disposition: CrackLinkNavigationDisposition = input.disposition == .newBackgroundTab
                    ? .newBackgroundTab : .newForegroundTab
                guard let target = orderedSpaces.first(where: { $0.id == destination }) else {
                    // A Space of the application sidebar that this window's
                    // container does not hold (incognito and Little windows)
                    // opens the link in a new tab of the source window, keeping
                    // the source page. Whether Arc treats a deleted Space the
                    // same way is not established, so that case still aborts.
                    guard applicationSpaceIDs.contains(destination) else {
                        return Plan(outcome: .open(.ignore))
                    }
                    return Plan(outcome: CrackLinkNavigationPolicy.resolveCreatedContent(input, disposition: disposition))
                }
                let current = orderedSpaces.first { $0.id == currentSpaceID }
                if current?.profileID != target.profileID {
                    // Native current-stage profile migration creates directly,
                    // bypasses newContent Peek, and supplies no referrerID.
                    return Plan(outcome: .open(disposition), destinationSpaceID: destination,
                        clearReferrer: true, crossesProfile: true)
                }
                let outcome = CrackLinkNavigationPolicy.resolveCreatedContent(input, disposition: disposition)
                return Plan(outcome: outcome,
                    destinationSpaceID: outcome == .peek ? nil : destination)
            default: break // normalizedInternalDestination removes these cases.
            }
        }
        // Core creates content after the first phase. Its owner obtains a
        // container override before Peek, but Peek itself has no Space override.
        guard case .open(let disposition) = action,
              disposition == .newForegroundTab || disposition == .newBackgroundTab else {
            return Plan(outcome: action)
        }
        let outcome = CrackLinkNavigationPolicy.resolveCreatedContent(input, disposition: disposition)
        guard outcome != .peek, case .space(let destination) = explicit,
              orderedSpaces.contains(where: { $0.id == destination }) else {
            // Creation-stage Little is explicitly unexpected in Arc; a missing
            // container override falls back to the ordinary source destination.
            return Plan(outcome: outcome)
        }
        let current = orderedSpaces.first { $0.id == currentSpaceID }
        let target = orderedSpaces.first { $0.id == destination }
        return Plan(outcome: outcome, destinationSpaceID: destination,
                    crossesProfile: current?.profileID != target?.profileID)
    }

    /// History consumes the classifier before UI presentation rewriting.
    /// A Space result always clones into a full tab, including Arc Search's
    /// prefers-modal result; history does not consult that preference.
    static func resolveHistory<S: LinkRoutingSpaceContext>(_ input: CrackLinkNavigationPolicy.Input, settings: AppSettings,
                               currentSpaceID: UUID, orderedSpaces: [S]) -> HistoryRoute {
        if input.currentURL?.host == "search.arc.net" { return .createNewTab(spaceID: currentSpaceID) }
        if allowsExplicitRouting(input), let destination = settings.internalMatchingDestination(for: input.targetURL.absoluteString)?
            .normalizedInternalDestination(currentSpaceID: currentSpaceID, orderedSpaces: orderedSpaces) {
            switch destination {
            case .space(let id): return .createNewTab(spaceID: id)
            case .littleWindow: return .createNewTabInLittleWindow(profileID: nil)
            case .littleWindowInProfile(let id): return .createNewTabInLittleWindow(profileID: id)
            default: break
            }
        }
        var ordinary = input
        ordinary.phase = .navigationAction
        ordinary.disposition = .currentTab
        ordinary.modifiers = []
        // This is only the pinned host-lock classification. UI Peek rewriting
        // is intentionally excluded from the resulting history route.
        if CrackLinkNavigationPolicy.resolve(ordinary) == .open(.newForegroundTab) {
            return .createNewTab(spaceID: currentSpaceID)
        }
        return .navigate
    }

    static func navigationStageAdmitsRouting(_ input: CrackLinkNavigationPolicy.Input) -> Bool {
        guard input.phase == .navigationAction else { return false }
        switch input.disposition {
        case .currentTab, .newForegroundTab: return true
        case .newBackgroundTab:
            return input.windowKind == .regular && !input.modifiers.contains(.option)
        default: return false
        }
    }

    /// The host lock calls ATC only after its own same-host/auth exemptions;
    /// Today / missing saved URL / Split uses the explicit rule evaluator.
    static func allowsExplicitRouting(_ input: CrackLinkNavigationPolicy.Input) -> Bool {
        if input.currentURL?.host == "search.arc.net" { return false }
        guard input.sourceContext == .favorite || input.sourceContext == .pinned,
              let saved = input.savedPinnedURL, !input.sourceIsInSplitView else { return true }
        if input.authenticationFlowIsUnlocked { return false }
        if let current = input.currentURL {
            if input.targetURL.host == current.host || input.targetURL.host == saved.host { return false }
            if CrackLinkNavigationPolicy.isAuthenticationNavigation(from: current, to: input.targetURL) { return false }
        }
        return true
    }
}
