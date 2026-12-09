import Foundation

/// What a window restores when a page leaves element fullscreen.
struct WebContentFullscreenRestoration: Equatable {
    /// Whether the sidebar was shown before the page went fullscreen.
    var sidebarVisible: Bool
    /// The pane that went fullscreen. Arc dismisses every other pane of the
    /// window and restores them afterwards; Crack keeps them in the split
    /// model and only leaves them off screen (see `visiblePanes`).
    var fullscreenPaneID: UUID?
    /// The other panes that were on screen. Empty when the page was a Peek.
    var restorablePaneIDs: [UUID]
    /// Whether the window was already fullscreen; it then stays fullscreen
    /// when the page leaves fullscreen.
    var windowIsFullscreen: Bool
}

enum WindowFullscreenMode: Equatable {
    case webContent(WebContentFullscreenRestoration)
    case window

    var restoration: WebContentFullscreenRestoration? {
        if case .webContent(let restoration) = self { return restoration }
        return nil
    }
}

/// A window's fullscreen state, as Arc keeps it per window; `nil` means windowed.
struct WindowFullscreenState: Equatable {
    enum Phase: Equatable { case entering, expanded, exiting }

    var phase: Phase
    var mode: WindowFullscreenMode

    var isWindowFullscreen: Bool { phase != .exiting }
    var isTransitioning: Bool { phase != .expanded }
    var isWebContentFullscreen: Bool { phase != .exiting && mode.restoration != nil }
    var shouldHideStandardButtons: Bool { phase != .expanded }
}

/// How a window reacts to page and window fullscreen events, following Arc.
/// Each function mutates the state and returns the side effects for the
/// window controller to run in order.
enum WindowFullscreenMachine {
    enum Effect: Equatable {
        /// Show or hide the sidebar for the fullscreen page.
        case setSidebarVisible(Bool)
        /// Ask the window's fullscreen page to leave element fullscreen.
        case exitPageFullscreen
        /// The "To exit full screen" toast.
        case showEnteredFullScreenToast
    }

    /// The panes the window shows. While a page is fullscreen it is the only
    /// one, until the window restores the others.
    static func visiblePanes(_ panes: [UUID], state: WindowFullscreenState?) -> [UUID] {
        guard let id = state?.mode.restoration?.fullscreenPaneID, panes.contains(id) else { return panes }
        return [id]
    }

    /// A page's element fullscreen changed.
    static func pageFullscreenChanged(_ fullscreen: Bool, state: inout WindowFullscreenState?,
                                      sidebarVisible: Bool, focusedPaneID: UUID?,
                                      otherPaneIDs: [UUID], focusedIsPeek: Bool) -> [Effect] {
        let inWebContent = state?.isWebContentFullscreen ?? false
        if fullscreen {
            guard !inWebContent else { return [] }
            return prepareForWebContent(state: &state, sidebarVisible: sidebarVisible,
                                        focusedPaneID: focusedPaneID, otherPaneIDs: otherPaneIDs,
                                        focusedIsPeek: focusedIsPeek)
        }
        guard inWebContent else { return [] }
        return webContentLeft(state: &state)
    }

    /// Hide the sidebar, keep only the fullscreen pane and record what to
    /// restore. The window then enters fullscreen unless it already is.
    static func prepareForWebContent(state: inout WindowFullscreenState?, sidebarVisible: Bool,
                                     focusedPaneID: UUID?, otherPaneIDs: [UUID],
                                     focusedIsPeek: Bool) -> [Effect] {
        if let current = state, current.phase != .exiting, current.mode.restoration != nil { return [] }
        let windowIsFullscreen = state.map { $0.phase != .exiting } ?? false
        let restoration = WebContentFullscreenRestoration(
            sidebarVisible: sidebarVisible,
            fullscreenPaneID: focusedPaneID,
            restorablePaneIDs: focusedIsPeek ? [] : otherPaneIDs,
            windowIsFullscreen: windowIsFullscreen)
        state = WindowFullscreenState(phase: .entering, mode: .webContent(restoration))
        return [.setSidebarVisible(false)]
    }

    /// The page left fullscreen while the window still presents it: restore
    /// now if the window stays fullscreen, else after the window has exited.
    private static func webContentLeft(state: inout WindowFullscreenState?) -> [Effect] {
        guard let restoration = state?.mode.restoration else { return [] }
        if restoration.windowIsFullscreen {
            state = WindowFullscreenState(phase: .expanded, mode: .window)
            return restore(restoration, state: &state)
        }
        state = WindowFullscreenState(phase: .exiting, mode: .webContent(restoration))
        return []
    }

    private static func restore(_ restoration: WebContentFullscreenRestoration,
                                state: inout WindowFullscreenState?) -> [Effect] {
        state = restoration.windowIsFullscreen ? WindowFullscreenState(phase: .expanded, mode: .window) : nil
        return [.setSidebarVisible(restoration.sidebarVisible)]
    }

    // MARK: Window events

    static func windowWillEnter(state: inout WindowFullscreenState?) -> [Effect] {
        if state == nil { state = WindowFullscreenState(phase: .entering, mode: .window) }
        return []
    }

    /// Every completed entry, page or window, shows the toast.
    static func windowDidEnter(state: inout WindowFullscreenState?) -> [Effect] {
        state = WindowFullscreenState(phase: .expanded, mode: state?.mode ?? .window)
        return [.showEnteredFullScreenToast]
    }

    static func windowDidFailToEnter(state: inout WindowFullscreenState?) -> [Effect] {
        guard let current = state, current.phase == .entering else { return [] }
        guard let restoration = current.mode.restoration else {
            state = nil
            return []
        }
        return [.exitPageFullscreen] + restore(restoration, state: &state)
    }

    static func windowWillExit(state: inout WindowFullscreenState?) -> [Effect] {
        guard let current = state else { return [] }
        guard current.mode.restoration != nil else {
            state = WindowFullscreenState(phase: .exiting, mode: .window)
            return []
        }
        guard current.phase != .exiting else { return [] }
        return [.exitPageFullscreen] + webContentLeft(state: &state)
    }

    static func windowDidExit(state: inout WindowFullscreenState?) -> [Effect] {
        guard let current = state, var restoration = current.mode.restoration else {
            state = nil
            return []
        }
        restoration.windowIsFullscreen = false
        return restore(restoration, state: &state)
    }

    /// Exit (Escape) while fully fullscreen: a fullscreen page leaves element
    /// fullscreen and the window restores as for any page exit; a window in
    /// window fullscreen drops its state, so the window follows out of
    /// fullscreen. Entering or exiting windows are left alone.
    static func exit(state: inout WindowFullscreenState?) -> [Effect] {
        guard let current = state, current.phase == .expanded else { return [] }
        guard current.mode.restoration != nil else {
            state = nil
            return []
        }
        return [.exitPageFullscreen] + webContentLeft(state: &state)
    }

    /// Whether the page card drops its window margins on every edge: a single
    /// pane, a window that is (or is becoming) fullscreen, and a sidebar that
    /// is not anchored. The card then fills the window.
    static func hidesContentMargins(_ state: WindowFullscreenState?, paneCount: Int,
                                    sidebarAnchored: Bool) -> Bool {
        guard let state, state.phase != .exiting else { return false }
        return paneCount == 1 && !sidebarAnchored
    }

    /// The fullscreen state the window is driven to, or nil when the window
    /// is left alone (it is already leaving fullscreen on its own).
    static func requestedWindowFullscreen(_ state: WindowFullscreenState?) -> Bool? {
        guard let state else { return false }
        switch state.phase {
        case .entering, .expanded: return true
        case .exiting:
            guard let restoration = state.mode.restoration, !restoration.windowIsFullscreen else { return nil }
            return false
        }
    }
}
