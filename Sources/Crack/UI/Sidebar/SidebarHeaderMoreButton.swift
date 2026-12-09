import SwiftUI

/// Arc's More menu icon. Closed it is three 3 pt dots 2 pt apart. Opening
/// stretches the last dot into a 14 × 2 pt bar and turns the row 45°, while
/// the other dots fade out and a second bar turned -45° fades in from 3 pt up
/// and to the right, making a cross. The row moves first when opening and
/// the bar first when closing; the other part waits 0.15 s. Both use
/// spring(response 0.3, dampingFraction 0.6).
struct MoreMenuIcon: View {
    let isOpen: Bool
    var barLength: CGFloat = 14
    var dotSpacing: CGFloat = 2

    private static let spring = Animation.spring(response: 0.3, dampingFraction: 0.6, blendDuration: 0)

    var body: some View {
        ZStack {
            capsule
                .frame(width: barLength, height: 2)
                .rotationEffect(.radians(-.pi / 4))
                .opacity(isOpen ? 1 : 0)
                .offset(isOpen ? .zero : CGSize(width: 3, height: -3))
                .animation(Self.spring.delay(isOpen ? 0.15 : 0), value: isOpen)
            HStack(spacing: dotSpacing) {
                if !isOpen {
                    capsule.frame(width: 3, height: 3).transition(.opacity)
                    capsule.frame(width: 3, height: 3).transition(.opacity)
                }
                capsule.frame(width: isOpen ? barLength : 3, height: isOpen ? 2 : 3)
            }
            .rotationEffect(.radians(isOpen ? .pi / 4 : 0))
            .animation(Self.spring.delay(isOpen ? 0 : 0.15), value: isOpen)
        }
    }

    private var capsule: some View {
        Rectangle().clipShape(RoundedRectangle(cornerRadius: 9999, style: .continuous))
    }
}

/// The narrow header's More button: a 28 pt translucent button with the More
/// menu icon, acting on mouse down like the dock plus button, with a tooltip.
struct SidebarHeaderMoreButton: View {
    static let title = "More options"

    let palette: SpacePalette
    @Environment(SidebarUIState.self) private var ui
    @Environment(\.sidebarActions) private var actions
    @State private var hovered = false

    var body: some View {
        MoreMenuIcon(isOpen: ui.moreMenuOpen)
            .frame(width: 28, height: 28)
            .modifier(SidebarTranslucentButtonAppearance(palette: palette, enabled: true,
                                                         hovered: hovered, pressed: false))
            .allowsHitTesting(false)
            .overlay {
                SidebarMouseDownButtonAttachment(identifier: "navigationButtonsMore", title: Self.title,
                                                 palette: palette, hover: { hovered = $0 },
                                                 mouseDown: { view, _ in actions.moreButtonMouseDown(view) })
            }
    }
}
