import SwiftUI

/// Arc's sidebar navigation uses SF Symbols in its TranslucentButtonItem,
/// at the button size's font size (16 pt for _32/_32thin, 14 pt for the
/// narrow header's _28) and medium weight. The different appearance comes
/// from that configuration, rather than another icon font.
struct SidebarNavigationGlyph: View {
    enum Kind: Equatable {
        case back, forward, reload, stop, forceReload
    }

    let kind: Kind
    var isPressed = false
    var isLoading = false
    var ordinaryIsLoading = false
    var fontSize: CGFloat = 16

    var body: some View {
        Group {
            switch kind {
            case .back, .forward:
                Image(systemName: kind == .back ? "arrow.left" : "arrow.right")
                    .offset(x: isPressed ? (kind == .back ? -3 : 3) : 0)
            case .reload, .stop, .forceReload:
                reloadPresentation
            }
        }
        .font(.system(size: fontSize, weight: .medium))
    }

    private var reloadPresentation: some View {
        // Native keeps both lazy buttons alive and hides the unused one.
        // Keep the force image subscribed to loading across mode changes too.
        ZStack {
            reloadOrStop.opacity(kind == .forceReload ? 0 : 1)
            forceReload.opacity(kind == .forceReload ? 1 : 0)
        }
    }

    @ViewBuilder private var forceReload: some View {
        if let image = CrackIconResources.asset("icon-browser-navigation-force-reload", bundle: "ARCUI_ARCUI") {
            // ForceReloadIcon observes page loading, rather than pressed state.
            // The original 20 pt asset rotates about its native off-center pivot.
            Image(nsImage: image).renderingMode(.template)
                .rotationEffect(.radians(isLoading ? 2 * .pi : 0), anchor: UnitPoint(x: 0.5, y: 0.6))
                .animation(.spring(response: 0.4, dampingFraction: 0.6, blendDuration: 0), value: isLoading)
        }
    }

    private var reloadOrStop: some View {
        let stopping = kind == .stop || ordinaryIsLoading
        return ZStack {
            Image(systemName: "arrow.clockwise")
                .rotationEffect(.degrees(isPressed ? 90 : 0))
                .offset(x: isPressed ? 1 : 0, y: isPressed ? 1 : 0)
                .scaleEffect(stopping ? 0.7 : 1)
                .opacity(stopping ? 0 : 1)
            Image(systemName: "xmark")
                .scaleEffect(stopping ? 1 : 0.7)
                .opacity(stopping ? 1 : 0)
        }
        // ReloadIcon's spring is keyed to the icon case. Pressed motion is
        // supplied by the enclosing Arc-style button, as in the native view.
        .animation(.spring(response: 0.2, dampingFraction: 0.6, blendDuration: 0)
            .delay(stopping ? 0.2 : 0.1), value: stopping)
    }
}
