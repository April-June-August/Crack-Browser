import Foundation

/// What one row shows, derived from the archive index and the live Profiles.
struct ArchivedSpaceRowModel: Identifiable, Equatable {
    let id: UUID
    let title: String
    let icon: SidebarCustomIcon?
    let counts: String
    /// nil when the Space's Profile no longer exists.
    let profileName: String?
    /// The Profile's name when the Space was archived, for the missing case.
    let recordedProfileName: String
    let archivedAt: Date

    var profileLine: String { profileName.map { "Profile: \($0)" } ?? "Profile no longer exists" }

    var accessibilityLabel: String {
        let profile = profileName.map { "Profile \($0)" }
            ?? (recordedProfileName.isEmpty ? "Profile no longer exists"
                : "Profile \(recordedProfileName) no longer exists")
        return "\(title), \(counts), \(profile)"
    }

    init(_ record: ArchivedSpace, profiles: [UUID: BrowserProfile]) {
        id = record.id
        title = record.space.title
        icon = record.space.displayIcon
        counts = "Pinned: \(record.pinnedTabCount), Today: \(record.todayTabCount)"
        profileName = profiles[record.space.profileID]?.name
        recordedProfileName = record.profileName
        archivedAt = record.archivedAt
    }

    /// Most recently archived first; the query matches the Space's name and
    /// its Profile's current or recorded name.
    static func rows(_ records: [ArchivedSpace], profiles: [UUID: BrowserProfile], query: String) -> [Self] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        return records.sorted { $0.archivedAt > $1.archivedAt }.map { Self($0, profiles: profiles) }.filter {
            q.isEmpty || $0.title.lowercased().contains(q)
                || ($0.profileName ?? $0.recordedProfileName).lowercased().contains(q)
        }
    }

    static func grouped(_ rows: [Self], now: Date = Date(), calendar: Calendar = .current) -> [(String, [Self])] {
        let relative = RelativeDateTimeFormatter()
        var order: [String] = []
        var groups: [String: [Self]] = [:]
        for row in rows {
            let label: String
            if calendar.isDateInToday(row.archivedAt) { label = "Today" }
            else if calendar.isDateInYesterday(row.archivedAt) { label = "Yesterday" }
            else { label = relative.localizedString(for: row.archivedAt, relativeTo: now) }
            if groups[label] == nil { order.append(label) }
            groups[label, default: []].append(row)
        }
        return order.map { ($0, groups[$0, default: []]) }
    }
}
