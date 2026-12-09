import Foundation

/// The media shelf's value layout. Input order is registration order; the
/// newest entry is drawn at the front, at the bottom of the shelf.
enum SidebarMediaControlsLayout {
    struct Entry: Identifiable {
        let id: UUID
        let height: Double
        let opacity: Double
        let yOffset: Double
        let widthOffset: Double
    }

    static func entries(ids: [UUID], expanded: Bool, volumeExpanded: Set<UUID>) -> [Entry] {
        var offset = 0.0
        var values: [Entry] = []
        for (depth, id) in ids.reversed().enumerated() {
            let height = expanded ? (volumeExpanded.contains(id) ? 99.0 : 66.0) : 33.0
            values.append(Entry(id: id, height: height,
                opacity: expanded ? 1 : max(1 - Double(depth) * 0.2, 0.4),
                yOffset: expanded ? -offset : -Double(depth) * 7,
                widthOffset: expanded ? 0 : min(Double(depth) * 10, 90)))
            if expanded { offset += height + 5 }
        }
        return values.reversed()
    }

    static func height(ids: [UUID], expanded: Bool, volumeExpanded: Set<UUID>) -> Double {
        guard !ids.isEmpty else { return 0 }
        if !expanded { return 33 + Double(ids.count - 1) * 7 }
        return ids.reduce(0) { $0 + (volumeExpanded.contains($1) ? 99.0 : 66.0) }
            + Double(ids.count - 1) * 5
    }
}
