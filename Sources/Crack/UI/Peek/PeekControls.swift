import SwiftUI

/// Arc's Peek controls. Colors and modal state are supplied by the host;
/// intrinsic SF Symbol layout determines the button size, as in Arc.
struct PeekControls: View {
    let foreground: Color
    let background: Color
    var closeForeground: Color? = nil
    var closeBackground: Color? = nil
    var mediaInputActive = false
    var confirmingClose = false
    var dismissButtonScale: CGFloat = 1
    var splitIsHorizontal = false
    var showsSplit = true
    var alternateOrder = false
    let close: () -> Void
    let expand: () -> Void
    let split: () -> Void
    var onFrames: ([CGRect]) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PeekControlButton(
                symbol: confirmingClose && mediaInputActive ? "phone.down.fill" : "xmark",
                title: confirmingClose ? "Confirm" : nil,
                symbolPadding: 1,
                foreground: closeForeground ?? (confirmingClose ? .white : foreground),
                background: closeBackground ?? (confirmingClose ? Self.destructiveButtonFace : background),
                action: close,
                diagnosticIndex: 0
            )
            .scaleEffect(dismissButtonScale, anchor: .center)
            .animation(.spring(response: 0.25, dampingFraction: 0.8, blendDuration: 0),
                       value: dismissButtonScale)
            .animation(.spring(response: 0.25, dampingFraction: 0.8, blendDuration: 0),
                       value: confirmingClose)
            if alternateOrder {
                if showsSplit { splitButton }
                expandButton
            } else {
                expandButton
                if showsSplit { splitButton }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .coordinateSpace(name: "peek-controls")
        .onPreferenceChange(PeekControlFramesKey.self) { frames in
            onFrames(frames.keys.sorted().compactMap { frames[$0] })
        }
    }

    // Arc's destructive button face color. The confirmation foreground is
    // SwiftUI Color.white.
    private static let destructiveButtonFace = Color(.sRGB,
        red: 0.9610000252723694, green: 0.2160000056028366,
        blue: 0.07800000160932541, opacity: 1)

    private var expandButton: some View {
        PeekControlButton(symbol: "arrow.up.left.and.arrow.down.right",
                          foreground: foreground, background: background, action: expand,
                          diagnosticIndex: alternateOrder && showsSplit ? 2 : 1)
    }

    private var splitButton: some View {
        PeekControlButton(symbol: splitIsHorizontal ? "square.split.2x1" : "square.split.1x2",
                          foreground: foreground, background: background, action: split,
                          diagnosticIndex: alternateOrder ? 1 : 2)
    }
}

private struct PeekControlButton: View {
    let symbol: String
    var title: String? = nil
    var symbolPadding: CGFloat = 0
    let foreground: Color
    let background: Color
    let action: () -> Void
    let diagnosticIndex: Int

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .padding(symbolPadding)
                if let title {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
        }.focusable(false)
        .buttonStyle(PeekControlButtonStyle(foreground: foreground, background: background))
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: PeekControlFramesKey.self,
                                       value: [diagnosticIndex: geometry.frame(in: .named("peek-controls"))])
            }
        }
    }
}

private struct PeekControlFramesKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] { [:] }
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private struct PeekControlButtonStyle: ButtonStyle {
    let foreground: Color
    let background: Color
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundColor(foreground)
            .padding(8)
            .clipShape(Capsule(style: .continuous))
            .background {
                Capsule(style: .continuous)
                    .fill(background)
                    .shadow(color: .black.opacity(hovering ? 0.3 : 0.2),
                            radius: hovering && !configuration.isPressed ? 6 : 4,
                            x: 0, y: 1)
            }
            .offset(y: hovering ? -1 : 0)
            .animation(.spring(response: 0.15, dampingFraction: 0.95, blendDuration: 0),
                       value: hovering)
            .onHover { hovering = $0 }
            .scaleEffect(configuration.isPressed ? 0.95 : 1, anchor: .center)
            .animation(.spring(response: 0.28, dampingFraction: 0.63, blendDuration: 0),
                       value: configuration.isPressed)
    }
}
