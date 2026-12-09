import SwiftUI

struct SidebarTrayPagesKey: LayoutValueKey {
    static let defaultValue: SidebarProfilePages? = nil
}

struct SidebarSpaceIndexKey: LayoutValueKey {
    static let defaultValue: Int? = nil
}

/// SwiftUI transport for Arc's separate AppTray/Space collection sections.
/// Measure each tray once and reserve its actual height for every page in its
/// group, including an empty tray or a changing drag destination.
struct SidebarPagingLayout: Layout {
    let position: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var trayHeights: [Int: CGFloat] = [:]
        for subview in subviews {
            guard let group = subview[SidebarTrayPagesKey.self] else { continue }
            let height = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
            for index in group.pageRange { trayHeights[index] = height }
            subview.place(at: CGPoint(x: bounds.minX + group.viewportOffset(position: position, pageWidth: bounds.width),
                                      y: bounds.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: height))
        }
        for subview in subviews {
            guard let index = subview[SidebarSpaceIndexKey.self] else { continue }
            let top = trayHeights[index] ?? 0
            subview.place(at: CGPoint(x: bounds.minX + (CGFloat(index) - position) * bounds.width,
                                      y: bounds.minY + top),
                          anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: max(0, bounds.height - top)))
        }
    }
}
