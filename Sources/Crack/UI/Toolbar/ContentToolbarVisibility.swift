import Foundation

/// Arc's regular TopBar and developer ContentPanel have independent gates.
/// The window controller supplies only URL-backed developer panes; a missing
/// pane (including the no-tab placeholder) cannot inherit another pane's mode.
struct ContentToolbarVisibility: Equatable {
    static let developerHeight: CGFloat = 40

    enum Mode: Equatable {
        case hidden, standard, developer
    }

    var showToolbarPreference: Bool
    var developerPaneIDs: Set<UUID>
    var splitPaneIDs: Set<UUID> = []

    static func showsSidebarButton(sidebarVisible: Bool, paneID: UUID?, splitPaneIDs: [UUID]) -> Bool {
        guard !sidebarVisible else { return false }
        guard let firstPaneID = splitPaneIDs.first else { return true }
        return paneID == firstPaneID
    }

    static func fittingExtensionCount(titleRight: CGFloat, extensionsRight: CGFloat) -> Int {
        max(0, Int((extensionsRight - titleRight) / 36))
    }

    func mode(for paneID: UUID?, contentFullscreen: Bool) -> Mode {
        guard !contentFullscreen else { return .hidden }
        if let paneID, developerPaneIDs.contains(paneID) { return .developer }
        if let paneID, splitPaneIDs.contains(paneID) { return .standard }
        return showToolbarPreference ? .standard : .hidden
    }

    func height(for paneID: UUID?, contentFullscreen: Bool, standardHeight: CGFloat) -> CGFloat {
        switch mode(for: paneID, contentFullscreen: contentFullscreen) {
        case .hidden: return 0
        case .standard: return standardHeight
        case .developer: return Self.developerHeight
        }
    }
}
