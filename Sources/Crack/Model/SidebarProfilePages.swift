import Foundation

/// Arc's tray spans each consecutive run of pages with the same profile.
/// Separate runs of one profile remain separate trays.
struct SidebarProfilePages: Identifiable, Equatable {
    let id: UUID
    let profileID: UUID
    var pageRange: ClosedRange<Int>

    static func groups(in spaces: [Space]) -> [Self] {
        var result: [Self] = []
        for (index, space) in spaces.enumerated() {
            if result.last?.profileID == space.profileID {
                result[result.count - 1].pageRange = result[result.count - 1].pageRange.lowerBound...index
            } else {
                result.append(Self(id: space.id, profileID: space.profileID, pageRange: index...index))
            }
        }
        return result
    }

    /// Content coordinates clamp the tray to its group's first/last page.
    /// Subtract the viewport origin to obtain its visible x coordinate.
    func viewportOffset(position: CGFloat, pageWidth: CGFloat) -> CGFloat {
        (min(max(position, CGFloat(pageRange.lowerBound)), CGFloat(pageRange.upperBound)) - position) * pageWidth
    }
}
