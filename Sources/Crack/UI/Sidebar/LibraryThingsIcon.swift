import SwiftUI

/// Arc's box-of-things icon, used by the Library button's `.things`
/// animation. This is separate from the older LibraryIcon.
@MainActor
struct LibraryThingsIcon: View {
    let animation: Animation
    let pointerHovered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false
    @State private var twinkle1 = false
    @State private var twinkle2 = false

    private var darkHover: Bool { colorScheme == .dark && hovered }
    private var itemMask: some View {
        Rectangle().frame(width: 28, height: 11).foregroundStyle(.black).offset(y: -8)
    }

    var body: some View {
        ZStack {
            asset("glow")
                .scaleEffect(x: 0.275, y: 0.4)
                .offset(y: -7)
                .animation(animation, value: hovered)
                .foregroundStyle(Color.white.opacity(hovered ? 0.3 : 0))
                .blur(radius: 0.875)
                .opacity(colorScheme == .dark ? 1 : 0)

            asset("star")
                .rotationEffect(.degrees(hovered ? 105 : -9))
                .offset(x: -2.5, y: hovered ? -4.5 : -3)
                .shadow(color: .white.opacity(darkHover ? 1 : 0), radius: 1)
                .mask(itemMask)
                .animation(animation, value: hovered)

            asset("triangle")
                .font(.system(size: 12, weight: .ultraLight))
                .scaleEffect(twinkle1 ? 0.15 : 1)
                .rotationEffect(.degrees(hovered ? 85 : 225))
                .offset(x: hovered ? 6.5 : 4.5, y: hovered ? -5 : -3.5)
                .opacity(twinkle1 ? 0.2 : 1)
                .shadow(color: .white.opacity(darkHover ? 1 : 0), radius: 1)
                .mask(itemMask)
                .animation(animation, value: hovered)

            asset("circle")
                .font(.system(size: 12, weight: .ultraLight))
                .scaleEffect(twinkle2 ? 0.1 : 1)
                .offset(x: hovered ? 3 : 2, y: hovered ? -10 : -7.5)
                .opacity(twinkle2 ? 0.2 : 1)
                .shadow(color: .white.opacity(darkHover ? 1 : 0), radius: 2)
                .mask(itemMask)
                .animation(animation, value: hovered)

            asset("box").offset(y: 3.5).opacity(0.9)
        }
        .shadow(color: .white.opacity(darkHover ? 0.2 : 0), radius: 2)
        .frame(width: 32, height: 32)
        .onChange(of: pointerHovered) { _, inside in hoverChanged(inside) }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func asset(_ name: String) -> some View {
        if let image = CrackIconResources.asset(name, bundle: "ARCUI_ARCUI") {
            Image(nsImage: image).renderingMode(.template)
        }
    }

    private func hoverChanged(_ inside: Bool) {
        // Arc's reduce-motion branch returns before changing any icon state.
        guard !reduceMotion else { return }
        hovered = inside
        twinkle1.toggle()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            twinkle1.toggle()
            twinkle2.toggle()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            twinkle2.toggle()
        }
    }
}
