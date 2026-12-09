import AppKit
import SwiftUI

private extension SidebarOverflowDirection {
    var symbol: String { self == .up ? "arrow.up" : "arrow.down" }
    var entranceOffset: CGFloat { self == .up ? -40 : 40 }
}

struct SidebarOverflowIndicatorView: View {
    let direction: SidebarOverflowDirection
    let title: String
    let palette: SpacePalette
    let interaction: SidebarOverflowInteraction

    private static let entranceAnimation = Animation.interpolatingSpring(
        mass: 1, stiffness: 350, damping: 25, initialVelocity: 10)

    @State private var displayed = false
    @State private var hovered = false

    var body: some View {
        ZStack {
            Circle()
                .fill(tabFill)
                .background(palette.foregroundPrimary)
                .clipShape(Circle())
                .shadow(color: palette.isDark ? .clear : .black.opacity(0.2), radius: 3, y: 1.5)
            Image(systemName: direction.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.isDark ? palette.backgroundExtra : Color.primary)
        }
        .frame(width: 28, height: 28)
        .scaleEffect(scale)
        .onHover { inside in
            withAnimation(Self.entranceAnimation) { hovered = inside }
        }
        .offset(y: displayed ? 0 : direction.entranceOffset)
        .padding(6)
        .onAppear {
            withAnimation(Self.entranceAnimation) { displayed = true }
        }
        .arcTooltip(title, palette: palette)
    }

    private var scale: CGFloat {
        if !displayed { return 0.001 }
        if interaction.pressed { return 0.95 }
        return hovered ? 1.1 : 1
    }

    private var tabFill: Color {
        palette.isDark
            ? Color(.displayP3, red: 0.98, green: 0.984, blue: 1, opacity: 0.20)
            : Color.white.opacity(0.85)
    }
}
