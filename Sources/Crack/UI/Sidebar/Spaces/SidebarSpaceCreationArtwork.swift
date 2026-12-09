import SwiftUI

/// Arc's Space creation artwork. The side cards and primary card share the
/// hover binding; only their emoji scales on hover. The white card
/// backgrounds keep Arc's sizes.
struct SidebarSpaceCreationArtwork: View {
    let selectedIcon: SidebarCustomIcon?
    let leaving: Bool
    let containerHeight: CGFloat
    let opacity: Double
    let splashColor: Color
    let splashColorIsVisible: Bool
    let splashBlurRadius: Double
    @State private var hovered = false

    var body: some View {
        ZStack {
            Group {
                CreationArtworkCard(emoji: "🌴", size: CGSize(width: 28, height: 36), expanded: hovered)
                    .offset(x: hovered ? -18 : -15, y: hovered ? -6 : -3)
                    .rotationEffect(.degrees(hovered ? -20 : -16))
                CreationArtworkCard(emoji: "📚", size: CGSize(width: 28, height: 36), expanded: hovered)
                    .offset(x: hovered ? 18 : 15, y: hovered ? -6 : -3)
                    .rotationEffect(.degrees(hovered ? 20 : 16))
            }
            .opacity(leaving ? 0 : 1)
            .animation(.easeInOut(duration: 0.01), value: leaving)
            .scaleEffect(leaving ? 0.6 : 1)

            // SplashView clips before its blur, so the expanding color remains
            // free to spread beyond the primary card after the 1.2s phase.
            (splashColorIsVisible ? splashColor : .clear)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                .blur(radius: splashBlurRadius)
                .animation(.easeOut(duration: 1.2), value: splashBlurRadius)
                .frame(width: 31, height: 39)

            ZStack {
                CreationArtworkCard(emoji: "💻", size: CGSize(width: 32, height: 40), expanded: hovered)
                    .opacity(leaving ? 0 : 1)
                SidebarCustomIconView(icon: selectedIcon ?? .emoji("🙌"), size: 16)
                    .background { CreationArtworkCardBackground(size: CGSize(width: 32, height: 40)) }
                    .rotation3DEffect(.radians(-.pi), axis: (x: 1, y: 0, z: 0), perspective: 1)
                    .opacity(leaving ? 1 : 0)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: hovered)
        .onHover { hovered = $0 }
        .padding(.top, 32)
        .rotation3DEffect(.radians(leaving ? .pi : 0), axis: (x: 1, y: 0, z: 0), perspective: 1)
        .scaleEffect(leaving ? 2 : 1)
        .offset(y: leaving ? containerHeight * 0.5 : 0)
        .opacity(opacity)
        .animation(.spring(response: 0.8, dampingFraction: 1).delay(0.3), value: leaving)
        .accessibilityHidden(true)
    }
}

private struct CreationArtworkCard: View {
    let emoji: String
    let size: CGSize
    let expanded: Bool

    var body: some View {
        Text(emoji)
            .font(.system(size: 22, weight: .bold))
            .scaleEffect(expanded ? 1 : 0.8)
            .animation(.easeInOut(duration: 0.15), value: expanded)
            .background { CreationArtworkCardBackground(size: size) }
    }
}

private struct CreationArtworkCardBackground: View {
    let size: CGSize

    var body: some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(Color(nsColor: .white))
            .frame(width: size.width, height: size.height)
            .overlay {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .stroke(Color.black.opacity(0.1), lineWidth: 1)
            }
    }
}
