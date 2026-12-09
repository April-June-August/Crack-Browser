import SwiftUI

/// Stable native hosting slots follow presentation position. Content roots
/// observe their own model/UI dependencies; a paging tick only moves slots.
struct SidebarSpacePages: View, Animatable {
    var position: CGFloat
    var downloadShelfMask = SidebarDownloadShelfMask()
    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(FaviconCache.self) private var favicons
    @Environment(KeyBindingRegistry.self) private var bindings
    @Environment(\.sidebarActions) private var actions

    var body: some View {
        let spaces = store.orderedSpaces
        let draft = ui.spaceCreationSession
        let insertion = min(spaces.count, max(0, draft?.insertionIndex ?? spaces.count))
        let indexed = spaces.enumerated().map {
            (index: $0.offset + (draft != nil && $0.offset >= insertion ? 1 : 0), space: $0.element)
        }
        let groups = Self.profileGroups(indexed)
        let hiddenTrayIDs = Set(groups.compactMap { group -> UUID? in
            // An incognito Space has no Favorites, so neither the grid nor its guide.
            if store.isIncognitoWindow { return group.id }
            let space = indexed.first { group.pageRange.contains($0.index) && $0.space.id == store.focusedSpaceID }?.space
                ?? indexed.first { $0.space.id == group.id }?.space
            guard let space, store.children(of: space.favoritesContainerID).isEmpty,
                  store.isFavoritesGuideDismissed(for: space.profileID) else { return nil }
            let preview = ui.favoriteDrop
            let hasMatchingDrop = preview?.spaceID == space.id && preview?.containerID == space.favoritesContainerID
            let hasMatchingHeaderNear = ui.headerFavoritesNear?.matches(spaceID: space.id,
                containerID: space.favoritesContainerID) == true
            return hasMatchingDrop || hasMatchingHeaderNear ? nil : group.id
        })
        var pages = indexed.map { entry in
            SidebarPagerPage(id: entry.space.id, index: entry.index, isCreation: false,
                            trayID: groups.first { $0.pageRange.contains(entry.index) }?.id)
        }
        if let draft {
            pages.insert(SidebarPagerPage(id: draft.id, index: insertion, isCreation: true, trayID: nil), at: insertion)
        }
        return SidebarNativePager(position: position, pages: pages,
            trays: groups.map { SidebarPagerTray(id: $0.id, profileID: $0.profileID, pageRange: $0.pageRange) },
            hiddenTrayIDs: hiddenTrayIDs,
            retainedPageID: ui.dragSourceSpaceID,
            downloadShelfMask: downloadShelfMask,
            pageContent: { page in
                let content = page.isCreation ? AnyView(SidebarObservedCreationPage(id: page.id))
                    : AnyView(SidebarObservedSpacePage(id: page.id))
                return AnyView(content.environment(store).environment(ui).environment(favicons)
                    .environment(bindings).environment(\.sidebarActions, actions))
            }, trayHeight: { tray, width in
                let space = indexed.first { tray.pageRange.contains($0.index) && $0.space.id == store.focusedSpaceID }?.space
                    ?? indexed.first { $0.space.id == tray.id }?.space
                guard let space else { return nil }
                let count = store.children(of: space.favoritesContainerID).count
                let preview = ui.favoriteDrop
                // The guide wraps native text. A drag can change effective
                // item count. Both still use the hosted intrinsic height.
                guard count > 0, preview?.containerID != space.favoritesContainerID else { return nil }
                return FavoritesLayoutPlan(collectionWidth: width, itemCount: count)?.collectionHeight
            }, trayContent: { tray in
                AnyView(SidebarObservedTray(group: tray).environment(store).environment(ui)
                    .environment(favicons).environment(bindings).environment(\.sidebarActions, actions))
            })
    }

    private static func profileGroups(_ indexed: [(index: Int, space: Space)]) -> [SidebarProfilePages] {
        var groups: [SidebarProfilePages] = []
        for entry in indexed {
            if let last = groups.last, last.profileID == entry.space.profileID,
               last.pageRange.upperBound + 1 == entry.index {
                groups[groups.count - 1].pageRange = last.pageRange.lowerBound...entry.index
            } else {
                groups.append(SidebarProfilePages(id: entry.space.id, profileID: entry.space.profileID,
                                                  pageRange: entry.index...entry.index))
            }
        }
        return groups
    }
}

/// These roots deliberately do not read paging position. Model changes still
/// update native list snapshots, but moving an unchanged host does not.
private struct SidebarObservedSpacePage: View {
    let id: UUID
    @Environment(SidebarStore.self) private var store
    var body: some View {
        if let space = store.space(id) {
            SpaceSectionView(space: space, palette: space.theme.palette)
                .foregroundStyle(space.theme.palette.textPrimary)
        }
    }
}

private struct SidebarObservedTray: View {
    let group: SidebarPagerTray
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    var body: some View {
        let spaces = store.orderedSpaces
        let insertion = min(spaces.count, max(0, ui.spaceCreationSession?.insertionIndex ?? spaces.count))
        let indexed = spaces.enumerated().map {
            (index: $0.offset + (ui.spaceCreationSession != nil && $0.offset >= insertion ? 1 : 0), space: $0.element)
        }
        let space = indexed.first { group.pageRange.contains($0.index) && $0.space.id == store.focusedSpaceID }?.space
            ?? indexed.first { $0.space.id == group.id }?.space
        // An incognito Space has no Favorites: no grid, guide or drop target.
        if let space, !store.isIncognitoWindow {
            FavoritesGrid(space: space, palette: space.theme.palette)
                .foregroundStyle(space.theme.palette.textPrimary)
        }
    }
}

private struct SidebarObservedCreationPage: View {
    let id: UUID
    @Environment(SidebarUIState.self) private var ui
    @Environment(\.sidebarActions) private var actions
    var body: some View {
        if let draft = ui.spaceCreationSession, draft.id == id {
            SidebarSpaceCreationView(session: draft, onCreate: {
                guard ui.spaceCreationSession?.id == id else { return }
                actions.completeSpaceCreation()
            }, onCancel: {
                guard ui.spaceCreationSession?.id == id else { return }
                actions.cancelSpaceCreation()
            })
        }
    }
}
