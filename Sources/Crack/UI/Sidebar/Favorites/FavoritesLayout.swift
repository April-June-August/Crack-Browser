import Foundation
import CoreGraphics

/// Arc's Favorites grid geometry.
/// Width includes the collection's own 8pt leading/trailing inset.
struct FavoritesLayoutMetrics: Equatable {
    static let sideInset: CGFloat = 8
    static let spacing: CGFloat = 8
    static let tileHeight: CGFloat = 47
    static let minimumTileWidth: CGFloat = 47
    static let maximumColumns = 4
    static let cornerRadius: CGFloat = 12

    let collectionWidth: CGFloat
    let effectiveItemCount: Int
    let columns: Int
    let rows: Int
    let tileWidth: CGFloat

    init?(collectionWidth: CGFloat, effectiveItemCount: Int) {
        guard collectionWidth.isFinite,
              collectionWidth > Self.sideInset * 2,
              effectiveItemCount >= 0 else { return nil }
        self.collectionWidth = collectionWidth
        self.effectiveItemCount = effectiveItemCount
        let available = collectionWidth - Self.sideInset * 2
        guard effectiveItemCount > 0 else {
            columns = 0
            rows = 0
            tileWidth = available
            return
        }
        // FRINTM then FRINTP/FRINTP in the native implementation. Integer
        // quotients express its two ceils without a floating count roundtrip.
        let fitting = floor((available + Self.spacing) / (Self.minimumTileWidth + Self.spacing))
        let capacity = Int(max(1, min(CGFloat(Self.maximumColumns), CGFloat(effectiveItemCount), fitting)))
        let balancedRows = (effectiveItemCount - 1) / capacity + 1
        columns = (effectiveItemCount - 1) / balancedRows + 1
        rows = (effectiveItemCount - 1) / columns + 1
        tileWidth = (available - Self.spacing * CGFloat(columns - 1)) / CGFloat(columns)
    }

    var tileSize: CGSize { CGSize(width: tileWidth, height: Self.tileHeight) }
    var collectionHeight: CGFloat {
        guard rows > 0 else { return Self.sideInset * 2 }
        return Self.sideInset * 2 + CGFloat(rows) * Self.tileHeight + CGFloat(rows - 1) * Self.spacing
    }

    /// Hidden source attributes can occupy a slot beyond the visible count;
    /// callers may request it without inventing another visible grid item.
    func frame(atSlot slot: Int) -> CGRect? {
        guard columns > 0, slot >= 0 else { return nil }
        return CGRect(x: Self.sideInset + CGFloat(slot % columns) * (tileWidth + Self.spacing),
                      y: Self.sideInset + CGFloat(slot / columns) * (Self.tileHeight + Self.spacing),
                      width: tileWidth, height: Self.tileHeight)
    }
}

/// The item attributes, independent target cursor and one native drop gap are
/// derived together so drawing, hit testing and destination images agree.
struct FavoritesLayoutPlan: Equatable {
    let metrics: FavoritesLayoutMetrics
    let itemFrames: [Int: CGRect]
    let dropTargets: [Int: CGRect]
    let dropGapFrame: CGRect?
    let hiddenSourceIndices: Set<Int>
    let collectionHeight: CGFloat

    init?(collectionWidth: CGFloat, itemCount: Int, proposedDropIndex: Int? = nil,
          sourceIndices: Set<Int> = [], operationIsCopy: Bool = false) {
        guard itemCount >= 0,
              sourceIndices.allSatisfy({ $0 >= 0 && $0 < itemCount }),
              proposedDropIndex.map({ $0 >= 0 && $0 <= itemCount }) ?? true else { return nil }
        let addsGap = proposedDropIndex != nil && (sourceIndices.isEmpty || operationIsCopy)
        guard !addsGap || itemCount < Int.max,
              let metrics = FavoritesLayoutMetrics(collectionWidth: collectionWidth,
                  effectiveItemCount: itemCount + (addsGap ? 1 : 0)) else { return nil }
        self.metrics = metrics
        let hidden = proposedDropIndex != nil && !operationIsCopy ? sourceIndices : []
        hiddenSourceIndices = hidden
        var frames: [Int: CGRect] = [:]
        var targets: [Int: CGRect] = [:]
        var gap: CGRect?
        var itemX = FavoritesLayoutMetrics.sideInset
        var itemY = FavoritesLayoutMetrics.sideInset
        var targetX = FavoritesLayoutMetrics.sideInset - FavoritesLayoutMetrics.spacing / 2
        var targetY = targetX
        let stepX = metrics.tileWidth + FavoritesLayoutMetrics.spacing
        let stepY = FavoritesLayoutMetrics.tileHeight + FavoritesLayoutMetrics.spacing
        func fittedItemFrame() -> CGRect {
            // Native comparison includes its explicit half-point tolerance.
            if itemX + metrics.tileWidth > collectionWidth - FavoritesLayoutMetrics.sideInset + 0.5 {
                itemX = FavoritesLayoutMetrics.sideInset
                itemY += stepY
            }
            return CGRect(x: itemX, y: itemY, width: metrics.tileWidth, height: FavoritesLayoutMetrics.tileHeight)
        }
        for index in 0..<itemCount {
            if proposedDropIndex == index {
                gap = fittedItemFrame()
                itemX += stepX
            }
            if hidden.contains(index) {
                // Hidden source attributes do not wrap or consume a slot.
                frames[index] = CGRect(x: itemX, y: itemY,
                    width: metrics.tileWidth, height: FavoritesLayoutMetrics.tileHeight)
            } else {
                frames[index] = fittedItemFrame()
                // Native dropTargets uses a separate compact cursor, not the
                // item frame displaced by the proposed gap.
                if targetX + stepX > collectionWidth {
                    targetX = FavoritesLayoutMetrics.sideInset - FavoritesLayoutMetrics.spacing / 2
                    targetY += stepY
                }
                targets[index] = CGRect(x: targetX, y: targetY, width: stepX, height: stepY)
                targetX += stepX
                itemX += stepX
            }
        }
        if itemCount > 0, proposedDropIndex == itemCount { gap = fittedItemFrame() }
        itemFrames = frames
        dropTargets = targets
        dropGapFrame = gap
        let lastItemBottom = frames.values.map(\.maxY).max() ?? 0
        collectionHeight = max(FavoritesLayoutMetrics.sideInset,
            lastItemBottom, gap?.maxY ?? 0) + FavoritesLayoutMetrics.sideInset
    }
}
