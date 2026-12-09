import Foundation

/// Keep an obsolete outline parent only until its surviving descendants have
/// been reparented. Other obsolete subtrees can retire before target placement.
enum SidebarNativeSnapshotRetirement {
    static func retainingAncestors<ID: Hashable>(of wanted: Set<ID>, parents: [ID: ID]) -> Set<ID> {
        var retained = wanted
        for id in wanted {
            var parent = parents[id]
            while let current = parent {
                guard retained.insert(current).inserted else { break }
                parent = parents[current]
            }
        }
        return retained
    }
}
