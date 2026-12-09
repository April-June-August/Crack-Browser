import SwiftUI

struct FavoriteOriginalIndex: LayoutValueKey { static let defaultValue = -1 }

struct FavoritesCollectionLayout: Layout {
    let itemCount: Int
    let proposedDropIndex: Int?
    let sourceIndices: Set<Int>
    let operationIsCopy: Bool

    private func plan(width: CGFloat) -> FavoritesLayoutPlan? {
        FavoritesLayoutPlan(collectionWidth: width, itemCount: itemCount,
            proposedDropIndex: proposedDropIndex, sourceIndices: sourceIndices,
            operationIsCopy: operationIsCopy)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let width = proposal.width, let plan = plan(width: width) else { return .zero }
        return CGSize(width: width, height: plan.collectionHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let plan = plan(width: bounds.width) else { return }
        for view in subviews {
            guard let frame = plan.itemFrames[view[FavoriteOriginalIndex.self]] else { continue }
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

/// The native AppTray shadow is a separate CALayer with an explicit opaque
/// silhouette; it must not be multiplied by the tile fill's translucent alpha.
struct FavoriteTileShadow: NSViewRepresentable {
    func makeNSView(context: Context) -> FavoriteTileShadowView { FavoriteTileShadowView() }
    func updateNSView(_ nsView: FavoriteTileShadowView, context: Context) { nsView.needsLayout = true }
}

final class FavoriteTileShadowView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.1
        layer?.shadowRadius = 2
        layer?.shadowOffset = CGSize(width: 0, height: 1)
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.shadowPath = Path(roundedRect: bounds,
            cornerSize: CGSize(width: FavoritesLayoutMetrics.cornerRadius,
                               height: FavoritesLayoutMetrics.cornerRadius), style: .continuous).cgPath
        CATransaction.commit()
    }
}

