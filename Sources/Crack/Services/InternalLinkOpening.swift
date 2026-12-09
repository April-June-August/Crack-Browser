import AppKit
import CrackCEF

extension MainWindowController {
    /// `sourceProfileID` identifies the actual source engine context. Native
    /// created content retains it even when its new sidebar Profile differs;
    /// current-stage profile migration and explicit Little create from a URL.
    func browserManagerOpenRoutedLink(url: String, parentID: UUID?, sourceProfileID: UUID,
                                     plan: LinkInternalRoutingPolicy.Plan, popup: Bool) -> CrackBrowser? {
        if plan.outcome == .open(.littleWindow) {
            let targetProfile = plan.littleProfileID ?? store.focusedProfileID
            guard store.profile(targetProfile) != nil else { return nil }
            let little = app.makeLittleWindow(url: url, ownerStore: store,
                profileID: targetProfile, privateSessionID: privateSessionID?.uuidString)
            little.show()
            return nil
        }
        guard let destination = plan.destinationSpaceID, store.space(destination) != nil,
              plan.outcome == .open(.newForegroundTab) || plan.outcome == .open(.newBackgroundTab) else { return nil }
        let background = plan.outcome == .open(.newBackgroundTab)
        let tab = store.createTab(url: url, in: destination, select: false,
            referrerID: plan.clearReferrer ? nil : parentID)
        if background { store.markUnread(tab.id, true) }
        let freshProfileCreation = plan.clearReferrer && plan.crossesProfile
        let engineProfileID = freshProfileCreation ? store.profileID(for: tab.id) : sourceProfileID
        let adopt = popup && !freshProfileCreation
        let host: CrackBrowser?
        if adopt { host = browsers.makePopupHost(for: tab.id, engineProfileID: engineProfileID) }
        else { browsers.ensureRuntime(for: tab.id, engineProfileID: engineProfileID); host = nil }
        if !background {
            store.selectTab(tab.id)
            browsers.show(tab.id, focus: true)
            showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        return host
    }
}

extension AppDelegate {
    /// External ATC chooses the frontmost standard, non-private window in
    /// NSWindow order; Little, incognito and settings windows are skipped and a
    /// minimized window sorts behind the visible ones. With no such window a new
    /// window opens with the link as its first tab. The receiving window is
    /// ordered to the front. Activation is left to the opening application, so
    /// a link sent in the background unhides Crack without activating it;
    /// `activates` is set only by callers the system does not activate for.
    func openExternalRoutedURL(_ url: String, activates: Bool = false) {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        let normal = mainWindows.filter { !$0.isIncognito }
        let existing = NSApp.orderedWindows.lazy.compactMap { window in
            normal.first { $0.window === window || $0.window === window.parent }
        }.first
        let source = existing?.store ?? rootStore
        let settings = rootStore.settings
        let destination = settings.destination(forExternalURL: url)
        if destination.isLittleWindow {
            if case .littleWindowInProfile(let profile) = destination, source.profile(profile) == nil { return }
            let remembered = settings.externalLittleProfileID(for: url, destination: destination)
            let lastSpace = rootStore.newWindowPreferences().focusedSpaceID.flatMap(rootStore.space)
            let fallback = existing?.store.focusedProfileID ?? lastSpace?.profileID ?? source.focusedProfileID
            let profile = remembered.flatMap { source.profile($0)?.id } ?? fallback
            openLittleWindow(url: url, ownerStore: source, profileID: profile)
            return
        }
        if case .profile(let profile) = destination,
           !rootStore.orderedSpaces.contains(where: { $0.profileID == profile }) { return }
        let target = existing ?? createMainWindow(show: false)
        let space = settings.externalMainSpaceID(destination: destination,
            currentSpaceID: target.store.focusedSpaceID, orderedSpaces: target.store.orderedSpaces)
        guard let space else { return }
        target.store.createTab(url: url, in: space, select: true)
        target.showWindow(nil)
        if activates { NSApp.activate(ignoringOtherApps: true) }
    }

}

/// Chromium's own "Open Link in Incognito Window" command arrives as the
/// off-the-record disposition. It opens through
/// AppDelegate.openLinkInIncognitoWindow, never in the source window or its
/// session.
@MainActor
enum IncognitoLinkOpening {
    static func handle(_ navigation: CrackLinkNavigation) -> Bool {
        guard navigation.disposition == .incognito else { return false }
        (NSApp.delegate as? AppDelegate)?.openLinkInIncognitoWindow(url: navigation.url)
        return true
    }
}
