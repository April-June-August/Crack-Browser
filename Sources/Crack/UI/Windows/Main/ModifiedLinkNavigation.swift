import AppKit
import CrackCEF

extension MainWindowController {
    func browserManagerHandleModifiedLink(url: String, parentID: UUID,
                                         disposition: CrackModifiedLinkDisposition, modifierFlags: UInt) -> Bool {
        openModifiedLink(url: url, sourceID: parentID, disposition: disposition,
                         modifierFlags: modifierFlags, popup: false).handled
    }

    func browserManagerModifiedLinkHost(url: String, parentID: UUID,
                                       disposition: CrackModifiedLinkDisposition, modifierFlags: UInt) -> CrackBrowser? {
        openModifiedLink(url: url, sourceID: parentID, disposition: disposition,
                         modifierFlags: modifierFlags, popup: true).host
    }

    /// Arc polls the native modifier state when its navigation delegate runs.
    /// CEF's native download/new-tab/split callbacks supply the transport entry;
    /// no DOM event or native event flags are rewritten.
    func openModifiedLink(url: String, sourceID: UUID,
                                  disposition: CrackModifiedLinkDisposition, modifierFlags: UInt,
                                  popup: Bool, engineProfileID: UUID? = nil) -> (handled: Bool, host: CrackBrowser?) {
        guard store.visiblePaneTabIDs(in: store.focusedSpaceID).contains(sourceID),
              store.item(sourceID)?.isTab == true else { return (false, nil) }
        let flags = NSEvent.ModifierFlags(rawValue: modifierFlags)
        let engineProfile = engineProfileID ?? browsers.runtime(for: sourceID)?.engineProfileID
            ?? store.profileID(for: sourceID)
        let outcome: LinkHoverOutcome?
        if disposition == .littleWindow {
            outcome = .littleCrack
        } else if flags.contains(.option), !flags.contains(.shift) {
            outcome = store.settings.linkHoverPolicy.outcome(for: flags, treatment: .regular)
        } else {
            // Chromium 156 independently produces an explicit Split View
            // disposition. Preserve it if its input modifiers have been released.
            outcome = disposition == .splitView ? .splitView : nil
        }
        switch outcome {
        case .splitView:
            guard store.paneTabIDs(for: sourceID).count < 4 else {
                showToast(.maximumPanes)
                return (true, nil)
            }
            var host: CrackBrowser?
            guard store.addEmptyPane(nextTo: sourceID, url: url, appendAtEnd: true,
                referrerID: sourceID, prepareNewTab: { [browsers] tab in
                    if popup { host = browsers.makePopupHost(for: tab.id, engineProfileID: engineProfile) }
                    else { host = browsers.ensureRuntime(for: tab.id, engineProfileID: engineProfile)?.browser }
                }) != nil else { return (true, nil) }
            refresh()
            browserManagerPageWindowsChanged(focus: true)
            return (true, host)
        case .littleCrack:
            let little = app.makeLittleWindow(url: popup ? nil : url, ownerStore: store,
                profileID: store.profileID(for: sourceID), privateSessionID: browsers.privateSessionID?.uuidString,
                engineProfileID: engineProfile)
            little.show(pendingNativePopup: popup)
            return (true, little.browser)
        default:
            return (false, nil)
        }
    }
}

extension LittleCrackWindowController {
    func browser(_ browser: CrackBrowser, handleModifiedLinkURL url: String,
                 disposition: CrackModifiedLinkDisposition, modifierFlags: UInt) -> Bool {
        guard self.browser === browser,
              store.settings.linkHoverPolicy.outcome(for: NSEvent.ModifierFlags(rawValue: modifierFlags),
                  treatment: .littleCrack) == .littleCrack else { return false }
        app.openLittleWindow(url: url, ownerStore: store, profileID: profileID, privateSessionID: privateSessionID,
                             engineProfileID: engineProfileID)
        return true
    }

    func browser(_ browser: CrackBrowser, popupHostForModifiedLinkURL url: String,
                 disposition: CrackModifiedLinkDisposition, modifierFlags: UInt) -> CrackBrowser? {
        guard self.browser === browser else { return nil }
        let outcome = store.settings.linkHoverPolicy.outcome(
            for: NSEvent.ModifierFlags(rawValue: modifierFlags), treatment: .littleCrack)
        guard outcome == .littleCrack || disposition == .splitView else { return nil }
        let little = app.makeLittleWindow(url: nil, ownerStore: store,
            profileID: profileID, privateSessionID: privateSessionID, engineProfileID: engineProfileID)
        little.show(pendingNativePopup: true)
        return little.browser
    }
}
