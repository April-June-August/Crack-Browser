import AppKit

/// Boost entry points of one window. Presentation and dispatch resolve the same target here.
extension MainWindowController {
    /// Whether this window offers Boosts at all: the "Enable Boosts on websites you visit" setting,
    /// and never in Incognito (Arc's own wording: "Boosts can’t be installed or used in Incognito Mode").
    var boostsAvailable: Bool { !isIncognito && store.settings.boostsEnabled }

    /// The host a Boost command acts on: the current page's, when that page can take a Boost.
    var boostPageHost: String? {
        guard boostsAvailable else { return nil }
        let content = contentCommandState()
        return content.canOperatePage ? BoostEntry.host(forPageURL: content.url) : nil
    }

    /// "Edit Boost" for a host with an enabled Boost, otherwise "New Boost".
    var boostEntryTarget: BoostEntryTarget? {
        boostPageHost.map { BoostEntry.target(forHost: $0, in: BoostStore.shared.library) }
    }

    var canPresentBoostEditor: Bool { window != nil && !closed }

    func isBoostCommandEnabled(_ id: String) -> Bool {
        switch id {
        case "viewBoosts": return !isIncognito
        case "newBoost":
            if case .new = boostEntryTarget { return canPresentBoostEditor }
            return false
        case "editBoost":
            if case .edit = boostEntryTarget { return canPresentBoostEditor }
            return false
        // The Site Control Center's button and menu item start a new Boost even beside an enabled one.
        case "newBoostInSiteControlCenter": return boostPageHost != nil && canPresentBoostEditor
        case "editBoostInSiteControlCenter": return boostsAvailable && canPresentBoostEditor
        default: return false
        }
    }

    func performBoostCommand(_ id: String) {
        guard isBoostCommandEnabled(id) else { return }
        switch id {
        case "viewBoosts": showLibrary(section: .boosts, toggle: true)
        case "newBoost", "editBoost":
            switch boostEntryTarget {
            case .new(let host): presentBoostEditor(for: BoostStore.shared.beginNewBoost(forHost: host))
            case .edit(let boost): presentBoostEditor(for: boost)
            case nil: break
            }
        case "newBoostInSiteControlCenter":
            if let host = boostPageHost { presentBoostEditor(for: BoostStore.shared.beginNewBoost(forHost: host)) }
        default: break
        }
    }

    /// The Site Control Center's ">" on a Boost row. The editor shows the enabled Boost of a host, so a
    /// disabled one is enabled first; what Arc does for a disabled row is not established.
    func editBoost(_ id: UUID) {
        guard isBoostCommandEnabled("editBoostInSiteControlCenter") else { return }
        BoostStore.shared.setActive(id, true)
        guard let boost = BoostStore.shared.library.boost(id) else { return }
        presentBoostEditor(for: boost)
    }

    /// Opens the editor beside the current page, or brings the open one to this Boost.
    func presentBoostEditor(for boost: Boost, peek: PeekController? = nil) {
        guard canPresentBoostEditor else { return }
        if let editor = boostEditor, editor.boostID == boost.id { return }
        boostEditor?.close(dismissingPeek: false)
        let anchor: BoostEditorPanelController.Anchor
        if let peek { anchor = .peek(peek) }
        else if let tab = browsers.visibleTabID { anchor = .tab(tab) }
        else { return }
        boostEditor = BoostEditorPanelController(owner: self, boost: boost, anchor: anchor)
    }

    func boostEditorDidClose(_ editor: BoostEditorPanelController) {
        if boostEditor === editor { boostEditor = nil }
    }

    /// The editor belongs to one page: it closes when its tab shows another site or its Peek ends.
    /// How Arc treats tab switches with the editor open is not established.
    func reconcileBoostEditor() {
        guard let editor = boostEditor else { return }
        switch editor.anchor {
        case .tab(let id):
            let url = browsers.visibleTabID == id ? browsers.visibleRuntime?.browser.currentURL : nil
            if !boostsAvailable || BoostEntry.host(forPageURL: url) != editor.host { editor.close() } else { editor.layout() }
        case .peek(let controller):
            if !boostsAvailable || peek !== controller { editor.close(dismissingPeek: false) } else { editor.layout() }
        }
    }

    /// A click on an enabled Boost in the Library: Arc opens "https://<host>/" in a Peek over the
    /// current tab and the Boost's editor with it. Without a tab to peek from, Crack opens a tab.
    func openBoostFromLibrary(_ boost: Boost) {
        let url = BoostEntry.homeURL(forHost: boost.hostPattern)
        if let parent = store.selectedTabID, browsers.runtime(for: parent) != nil {
            _ = browserManagerPeek(url: url, parentID: parent, popup: false)
            if let peek { presentBoostEditor(for: boost, peek: peek) }
        } else {
            hideLibrary()
            store.createTab(url: url, select: true)
        }
    }
}
