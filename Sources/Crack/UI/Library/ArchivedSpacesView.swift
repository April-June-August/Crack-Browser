import SwiftUI

/// The Library's Archived Spaces page. Crack-specific: Arc has no Space archive.
/// It uses the same controls as Archived Tabs, which follow Arc's Library
/// archive page: search header, day headings, content rows whose two actions
/// appear on hover, empty states. The row content, the actions and the copy
/// are Crack's own design.
struct ArchivedSpacesView: View {
    let onRestore: (UUID) -> Void
    let onDelete: (UUID) -> Void
    @Environment(SidebarStore.self) private var store
    @State private var query = ""

    var body: some View {
        let all = store.archivedSpaces
        VStack(spacing: 0) {
            LibraryPageSearchHeader(prompt: "Search Archived Spaces…", identifier: "crack-archived-spaces-search",
                                    query: $query)
            let rows = ArchivedSpaceRowModel.rows(all, profiles: store.profiles, query: query)
            if rows.isEmpty {
                if all.isEmpty {
                    LibraryEmptyState(title: "Nothing here yet!", subtitle: "Spaces you archive end up here.")
                } else {
                    LibraryEmptyState(subtitle: LibraryEmptyState.noResults(for: query))
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        // Grouped by the day of archiving, as Archived Tabs is.
                        ForEach(ArchivedSpaceRowModel.grouped(rows), id: \.0) { label, items in
                            LibraryListHeading(title: label)
                            ForEach(items) { row in
                                ArchivedSpaceRow(row: row, onRestore: { onRestore(row.id) },
                                                 onDelete: { onDelete(row.id) })
                                    .contextMenu {
                                        Button("Restore Space") { onRestore(row.id) }
                                        Divider()
                                        Button("Delete Permanently…") { onDelete(row.id) }
                                    }
                            }
                        }
                    }
                    .padding(.bottom, 10)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityIdentifier("crack-library-archived-spaces")
    }
}

private struct ArchivedSpaceRow: View {
    let row: ArchivedSpaceRowModel
    let onRestore: () -> Void
    let onDelete: () -> Void

    var body: some View {
        // Clicking the row itself does nothing: restoring a Space is a larger
        // change than restoring a tab, so it stays on the Restore action.
        LibraryContentRow(title: row.title, subtitle: row.counts, titleTooltip: row.profileLine) {
            // A Space without an icon shows the dot it has everywhere else. An
            // emoji is fitted by its line height, so its glyph is smaller than
            // the requested size: 20 gives about 17 points in the 24-point slot.
            SidebarCustomIconView(icon: row.icon, size: row.icon == nil ? 16 : 20)
                .foregroundStyle(Color.secondary)
                .accessibilityHidden(true)
        } accessory: { hovered in
            LibraryRowActions(hovered: hovered) {
                LibraryAccessoryButton(title: "Delete Permanently…", systemImage: "trash", action: onDelete)
                LibraryAccessoryButton(title: "Restore Space", systemImage: "arrow.uturn.left", action: onRestore)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.accessibilityLabel)
    }
}
