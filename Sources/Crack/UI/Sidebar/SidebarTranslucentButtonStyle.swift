import SwiftUI

private struct SidebarTranslucentPressedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var sidebarTranslucentPressed: Bool {
        get { self[SidebarTranslucentPressedKey.self] }
        set { self[SidebarTranslucentPressedKey.self] = newValue }
    }
}

/// CrackButtonStyle's default Properties and press/hover transitions. Geometry
/// belongs to the native _32 or _32thin label, rather than the style.
struct SidebarTranslucentButtonStyle: ButtonStyle {
    let palette: SpacePalette
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(SidebarTranslucentButtonAppearance(palette: palette, enabled: enabled,
                                                         hovered: hovered, pressed: configuration.isPressed))
            .onHover { hovered = $0 }
    }
}

struct SidebarTranslucentButtonAppearance: ViewModifier {
    let palette: SpacePalette
    let enabled: Bool
    let hovered: Bool
    let pressed: Bool

    func body(content: Content) -> some View {
        let alpha: Float = pressed
            ? (palette.isDark ? 0.103 : 0.09)
            : (palette.isDark ? 0.077 : 0.071)
        let background = (palette.isDark ? Color.white : .black).opacity(Double(alpha))
        return content
            .environment(\.sidebarTranslucentPressed, pressed)
            .foregroundStyle(palette.sidebarButtonForeground(enabled: enabled, pressed: pressed))
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(enabled && (hovered || pressed) ? background : .clear))
            .contentShape(Rectangle())
            .scaleEffect(pressed ? 0.95 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.6, blendDuration: 0), value: pressed)
            .animation(.easeIn(duration: 0.1), value: hovered)
    }
}

struct SidebarNavigationButtonLabel: View {
    let kind: SidebarNavigationGlyph.Kind
    var isLoading = false
    var ordinaryIsLoading = false
    var fontSize: CGFloat = 16
    @Environment(\.sidebarTranslucentPressed) private var pressed

    var body: some View {
        SidebarNavigationGlyph(kind: kind, isPressed: pressed, isLoading: isLoading,
                               ordinaryIsLoading: ordinaryIsLoading, fontSize: fontSize)
    }
}
