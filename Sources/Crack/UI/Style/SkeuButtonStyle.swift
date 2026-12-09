import SwiftUI

/// Arc's skeuomorphic secondary button style, with the rounded-rectangle
/// border shape used by the Site Control Center's extension tiles. Its circle
/// case adds a visual effect view whose configuration is not known, so it is
/// not offered.
///
/// The label is filled with black (light) or white (dark) at 5 %, 15 % while
/// pressed, clipped to a 6 pt continuous rounded rectangle that is also its
/// hit shape, then given the shared SiteControlCenterButtonInteraction (not
/// primary).
struct SkeuSecondaryButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let base: Color = colorScheme == .dark ? .white : .black
        configuration.label
            .background(base.opacity(configuration.isPressed ? 0.15 : 0.05))
            .clipShape(shape)
            .contentShape(shape)
            .modifier(SiteControlCenterButtonInteraction(isPrimary: false, isPressed: configuration.isPressed))
    }
}

/// Hover tracking, a one-point grow on hover and shrink while pressed, a
/// shadow that only primary buttons colour, all animated with easeOut 0.1 s
/// whenever hover or press changes.
struct SiteControlCenterButtonInteraction: ViewModifier {
    let isPrimary: Bool
    let isPressed: Bool
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        let radius: CGFloat = isPressed ? 1 : (isHovered ? 3 : 2)
        content
            .onHover { isHovered = $0 }
            .modifier(ScaleEffect(isPressed: isPressed, isHovered: isHovered && isEnabled))
            .shadow(color: isPrimary ? .black.opacity(0.15) : .clear, radius: radius, x: 0, y: radius)
            .animation(.easeOut(duration: 0.1), value: (isHovered ? 0 : 2) | (isPressed ? 0 : 1))
    }

    /// Its animatable data is empty, as in Arc.
    struct ScaleEffect: GeometryEffect {
        var isPressed: Bool
        var isHovered: Bool

        func effectValue(size: CGSize) -> ProjectionTransform {
            let longest = max(size.width, size.height)
            // Crack: an empty size has nothing to scale (Arc divides by it).
            guard longest > 0 else { return ProjectionTransform() }
            let scale = isPressed ? 1 - 1 / longest : (isHovered ? 1 / longest + 1 : 1)
            let offset = (1 - scale) * 0.5
            return ProjectionTransform(CGAffineTransform(scaleX: scale, y: scale)
                .translatedBy(x: size.width * offset, y: size.height * offset))
        }
    }
}
