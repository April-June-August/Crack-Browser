import AppKit

/// Commands a key Little window handles, by command ID.
enum LittleWindowCommand: Equatable {
    case close, openCommandBar, goBack, goForward, reload, hardReload, clearSiteData, clearCache, stop
    case zoomIn, zoomOut, resetZoom, copyURL, copyURLMarkdown, viewSource, devTools, print, promote
    /// Consumed without effect, so that it does not reach a main window: a
    /// Little window has no find bar, capture, sidebar or tab list.
    case ignored

    init?(action id: String) {
        switch id {
        case "closeTab", "closeWindow": self = .close
        case "newTab", "editURL": self = .openCommandBar
        case "goBack": self = .goBack
        case "goForward": self = .goForward
        case "reload": self = .reload
        case "hardReload": self = .hardReload
        case "clearCookies": self = .clearSiteData
        case "clearCache": self = .clearCache
        case "stop": self = .stop
        case "zoomIn": self = .zoomIn
        case "zoomOut": self = .zoomOut
        case "resetZoom": self = .resetZoom
        case "copyURL": self = .copyURL
        case "copyURLMarkdown": self = .copyURLMarkdown
        case "viewSource": self = .viewSource
        case "devTools", "jsConsole", "inspectElement": self = .devTools
        case "print": self = .print
        case "promoteLittleWindow": self = .promote
        case "find", "findNext", "findPrevious", "capturePage", "toggleSidebar", "pinTab", "favoriteTab", "renameTab",
             "duplicateTab", "resetTab", "muteTab", "nextTab", "previousTab", "recentTab", "recentTabBackward":
            self = .ignored
        default: return nil
        }
    }
}

/// One Back or Forward step in a Little window.
enum LittleHistoryStep: Equatable {
    /// Nothing happens.
    case none
    /// Back on a page with no history: close it and show the local page it was
    /// opened from.
    case returnToReferrer(UUID)
    /// The engine has no URL for the step and navigates by itself.
    case navigate
    /// The link routing policy decides where the history entry opens.
    case route(target: String, url: URL)

    /// `referrer` is asked only for Back on a page with no history: the local
    /// page to return to, if any. `target` is asked only otherwise: the URL of
    /// the history entry.
    static func decide(back: Bool, canGoBack: Bool, referrer: () -> UUID?, target: () -> String?) -> LittleHistoryStep {
        if back, !canGoBack { return referrer().map { .returnToReferrer($0) } ?? .none }
        guard let string = target(), let url = URL(string: string) else { return .navigate }
        return .route(target: string, url: url)
    }
}

/// Where a Little window's page goes when it is opened in a Space.
enum LittlePromotion {
    /// The requested Space, or else the window's target Space, when the
    /// destination window has it; otherwise the destination's focused Space.
    static func destinationSpace(requested: UUID?, windowTarget: UUID, destinationHas: (UUID) -> Bool,
                                 destinationFocused: () -> UUID) -> UUID {
        let space = requested ?? windowTarget
        return destinationHas(space) ? space : destinationFocused()
    }

    /// The live page moves only into the same profile and private session;
    /// otherwise the destination opens the URL with its own browsing identity.
    static func keepsLivePage(tabProfile: UUID, littleProfile: UUID,
                              destinationSession: String?, littleSession: String?) -> Bool {
        tabProfile == littleProfile && destinationSession == littleSession
    }
}

/// The Spaces menu's list: the window's target Space first, then the others in
/// their order, filtered by the search text.
enum LittleSpacesMenu {
    static func list<Item>(_ ordered: [Item], targetID: UUID, query: String,
                           id: (Item) -> UUID, title: (Item) -> String) -> [Item] {
        let primary = ordered.first { id($0) == targetID }
        let list = primary.map { target in [target] + ordered.filter { id($0) != id(target) } } ?? ordered
        return query.isEmpty ? list : list.filter { title($0).localizedCaseInsensitiveContains(query) }
    }
}

extension LittleWindowPresentation {
    /// The remembered page size, at least the minimum page size; the default
    /// size when none was remembered.
    static func pageSize(saved: CGSize?) -> CGSize {
        guard let saved, saved.width.isFinite, saved.height.isFinite else { return pageDefaultSize }
        return CGSize(width: max(minimumPageSize.width, saved.width), height: max(minimumPageSize.height, saved.height))
    }

    /// The Spaces menu under the window's top-right corner: a header and one
    /// row per Space, at most 396 pt tall.
    static func spacesMenuFrame(windowFrame wf: CGRect, spaceCount: Int) -> CGRect {
        let h = min(396, LittleMetrics.popupHeaderHeight + CGFloat(spaceCount) * LittleMetrics.popupRowHeight)
        return CGRect(x: wf.maxX - 4 - LittleMetrics.popupWidth, y: wf.maxY - 4 - h,
                      width: LittleMetrics.popupWidth, height: h)
    }
}
