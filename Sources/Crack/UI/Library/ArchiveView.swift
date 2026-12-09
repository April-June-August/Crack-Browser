import SwiftUI

/// Searchable list of archived tabs grouped by day (Arc: Archive / ⌘Y).
/// Header, filter panel, rows and empty states follow Arc's Library archive
/// page (see LibraryArcControls.swift).
struct ArchiveView: View {
    let onRestore: (UUID) -> Void
    @Environment(SidebarStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var filtering = false
    @State private var closeFilter: CloseFilter?
    @State private var sourceFilter: SourceFilter?

    private enum CloseFilter: String, CaseIterable {
        case automatic = "Auto-Closed"
        case manual = "Manually Closed"
    }

    private enum SourceFilter: Equatable {
        case littleWindow
        case space(UUID)
    }

    private var filtered: [ArchivedItem] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        return store.archive.filter {
            if let closeFilter, ($0.reason == .auto) != (closeFilter == .automatic) { return false }
            switch sourceFilter {
            case .littleWindow where $0.fromLittleWindow != true: return false
            case .space(let id) where $0.sourceSpaceID != id: return false
            default: break
            }
            return q.isEmpty || $0.item.displayTitle.lowercased().contains(q)
                || ($0.item.tab?.url.lowercased().contains(q) ?? false)
        }
    }

    private var grouped: [(String, [ArchivedItem])] {
        let cal = Calendar.current
        let relative = RelativeDateTimeFormatter()
        let now = Date()
        var order: [String] = []
        var groups: [String: [ArchivedItem]] = [:]
        for e in filtered {
            let label: String
            if cal.isDateInToday(e.archivedAt) { label = "Today" }
            else if cal.isDateInYesterday(e.archivedAt) { label = "Yesterday" }
            else { label = relative.localizedString(for: e.archivedAt, relativeTo: now) }
            if groups[label] == nil { order.append(label) }
            groups[label, default: []].append(e)
        }
        return order.map { ($0, groups[$0, default: []]) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            let sections = grouped
            if sections.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(sections, id: \.0) { label, items in
                            LibraryListHeading(title: label)
                            ForEach(items) { entry in
                                ArchiveRow(entry: entry, onRestore: { onRestore(entry.id) },
                                           onRemove: { store.removeFromArchive(entry.id) })
                                    .onTapGesture { onRestore(entry.id) }
                                    .contextMenu {
                                        // Arc's archive menu items: "Restore", "Delete".
                                        Button("Restore") { onRestore(entry.id) }
                                        Button("Copy Link") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(entry.item.tab?.url ?? "", forType: .string)
                                        }
                                        Divider()
                                        Button("Delete") { store.removeFromArchive(entry.id) }
                                    }
                            }
                        }
                    }
                    .padding(.bottom, 10)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("crack-library-archive")
    }

    /// Arc's archive empty states (HomeButton ArchiveContentView strings).
    @ViewBuilder private var emptyState: some View {
        if store.archive.isEmpty {
            LibraryEmptyState(title: "Nothing here yet!",
                              subtitle: "Hover your mouse over a tab and press the × to archive it.")
        } else {
            LibraryEmptyState(subtitle: LibraryEmptyState.noResults(for: query))
        }
    }

    @ViewBuilder private var header: some View {
        if filtering {
            LibraryFilterPanel(title: "Filter Archived Tabs", onDone: toggleFilter) {
                LibraryFilterSection(title: "How was the tab closed?") {
                    ForEach(CloseFilter.allCases, id: \.self) { filter in
                        LibraryFilterItem(title: filter.rawValue, selected: closeFilter == filter) {
                            closeFilter = closeFilter == filter ? nil : filter
                        }
                    }
                }
                LibraryFilterSection(title: "Where was the tab?") {
                    sourceItem("Little Crack", filter: .littleWindow)
                    ForEach(store.orderedSpaces) { space in
                        sourceItem(space.title, filter: .space(space.id), icon: space.displayIcon)
                    }
                }
            }
        } else {
            LibraryPageSearchHeader(prompt: "Search Archive…", identifier: "crack-archive-search",
                                    query: $query, onFilter: toggleFilter) {
                if closeFilter != nil || sourceFilter != nil {
                    LibraryFilterFlow {
                        if let closeFilter {
                            LibrarySelectedFilter(title: closeFilter.rawValue) { self.closeFilter = nil }
                        }
                        if let sourceFilter {
                            switch sourceFilter {
                            case .littleWindow:
                                LibrarySelectedFilter(title: "Little Crack") { self.sourceFilter = nil }
                            case .space(let id):
                                if let space = store.space(id) {
                                    LibrarySelectedFilter(title: space.title) { self.sourceFilter = nil }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func sourceItem(_ title: String, filter: SourceFilter, icon: SidebarCustomIcon? = nil) -> some View {
        LibraryFilterItem(title: title, selected: sourceFilter == filter, icon: icon) {
            sourceFilter = sourceFilter == filter ? nil : filter
        }
    }

    private func toggleFilter() {
        withAnimation(reduceMotion ? nil : LibraryArcMotion.filter) { filtering.toggle() }
    }
}

private struct ArchiveRow: View {
    let entry: ArchivedItem
    let onRestore: () -> Void
    let onRemove: () -> Void
    @Environment(FaviconCache.self) private var favicons

    var body: some View {
        LibraryContentRow(title: entry.item.displayTitle,
                          subtitle: SuggestionEngine.humanURL(entry.item.tab?.url ?? "")) {
            // TabCell's image size is 16 inside the cell's 24-point icon frame.
            if let image = favicons.image(forKey: entry.item.tab?.faviconKey) {
                Image(nsImage: image).resizable().frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            } else {
                CrackIcon(name: "EmptyFavicon", size: 16).foregroundStyle(Color.secondary)
            }
        } accessory: { hovered in
            // "trash" → Delete, "arrow.uturn.left" → Restore.
            LibraryRowActions(hovered: hovered) {
                LibraryAccessoryButton(title: "Delete", systemImage: "trash", action: onRemove)
                LibraryAccessoryButton(title: "Restore", systemImage: "arrow.uturn.left", action: onRestore)
            }
        }
    }
}
