import SwiftUI

/// Arc's passive Peek favicon accessory on the source tab row.
struct SidebarPeekBadgeView: View {
    static let width: CGFloat = 24
    static let spacing: CGFloat = 2
    static let reservedWidth = width + spacing

    let image: NSImage

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .renderingMode(.original)
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: 16, height: 16)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .circular))
            .frame(width: Self.width, height: Self.width)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .circular)
                    .fill(ManagedSpaceProfileControl.assetColor("GrayA4", bundle: "ARCUI_ARCUI"))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
