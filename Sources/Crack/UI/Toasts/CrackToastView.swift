import AppKit
import SwiftUI

/// Arc ShinyToastDropdown, shared by default content and shortcut content.
/// The caller owns the
/// transparent content-relative host and removes it in lifecycle.onRemove.
struct CrackToastView: View {
    @ObservedObject var lifecycle: CrackToastLifecycle
    let content: CrackToastContent
    let theme: SpaceTheme
    var editShortcut: (() -> Void)?
    var activate: (() -> Void)?
    var windowScoped = false
    @State private var showAccessory = false
    @State private var accessoryHovered = false

    private let spring = Animation.spring(response: 0.4, dampingFraction: 0.7, blendDuration: 0.1)
    private var sourceComponents: SIMD4<Double> {
        let base: [ThemeRGBA]
        if let source = theme.gradientSource {
            // Arc's stored color space is extendedSRGB. This also normalizes
            // Crack's additional local color formats to that input contract.
            base = source.base.map { $0.nsColor.themeRGBA }
        } else if let editor = theme.editor {
            base = Array(ThemeColorWheel.colors(editor).prefix(2)).map { ThemeRGBA(hex: $0) }
        } else {
            base = Array(theme.colors.prefix(2)).map { ThemeRGBA(hex: $0) }
        }
        // Map each base before averaging; overlays do not contribute to this
        // representative color in Arc's solid-background branch.
        return CrackToastColors.average(base.map {
            CrackToastColors.mapped(SIMD4($0.r, $0.g, $0.b, $0.a))
        })
    }
    private var sourceColor: NSColor {
        let color = sourceComponents
        return NSColor(red: color.x, green: color.y, blue: color.z, alpha: color.w)
    }
    private var sourceIsDark: Bool { CrackToastColors.isDark(sourceComponents) }
    private var foreground: Color {
        CrackToastColors.usesWhiteForeground(sourceComponents) ? .white : .black
    }
    private var outlineWidth: CGFloat {
        1 / (NSScreen.screens.map(\.backingScaleFactor).min() ?? 1)
    }

    var body: some View {
        toastContent
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minHeight: 42)
        .background {
            ZStack {
                toastBackground
                LinearGradient(colors: sourceIsDark
                               ? [.black.opacity(0.2), .black.opacity(0.4)]
                               : [.white.opacity(0.4), .white.opacity(0.2)],
                               startPoint: .top, endPoint: .bottom)
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.black.opacity(0.3), lineWidth: outlineWidth)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .overlay(alignment: .bottomTrailing) {
            // The accessory hangs below the toast. SwiftUI ignores an alignment
            // guide set on a view inside a conditional, so the guide is set on
            // the stack around it.
            ZStack {
                if showAccessory, let editShortcut, content.shortcut != nil {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("Edit the shortcut")
                        Image(systemName: "arrow.up.right")
                    }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(foreground)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background { toastBackground }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture(perform: editShortcut)
                    .onHover { accessoryHovered = $0 }
                    .padding(.trailing, 13)
                    .opacity(accessoryHovered ? 0.6 : 1)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .alignmentGuide(.bottom) { $0[.bottom] - $0.height }
        }
        .shadow(color: .black.opacity(0.2), radius: 16, x: 0, y: 6)
        .padding(.top, windowScoped ? 4 : 8)
        .padding(.trailing, windowScoped ? 4 : 8)
        .opacity(lifecycle.state.phase == .showing ? 1 : 0)
        .scaleEffect(lifecycle.state.phase == .showing ? 1 : 0,
                     anchor: UnitPoint(x: 0.5, y: 0.1))
        .animation(spring, value: lifecycle.state.phase)
        .onHover { lifecycle.setHovered($0) }
        .onTapGesture { activate?() }
        .simultaneousGesture(DragGesture(minimumDistance: 10, coordinateSpace: .local)
            .onChanged { lifecycle.dragged(verticalTranslation: $0.translation.height) })
        .onAppear {
            lifecycle.show()
            // Arc schedules this appearance change independently of hover.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showAccessory.toggle() }
        }
    }

    @ViewBuilder private var toastContent: some View {
        if let hint = content.shortcutHint {
            HStack {
                if let leading = hint.leading {
                    Text(leading)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(foreground)
                }
                shortcutPill(hint.shortcut.display)
                if let trailing = hint.trailing {
                    Text(trailing)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(foreground)
                }
            }
        } else if content.undoText != nil {
            // Arc UndoableToastContentView: label + ToastBigKeyView + label.
            // This is a shortcut hint; the native content has no Undo button.
            HStack {
                Text(content.label ?? "")
                    .font(.system(size: 14, weight: .medium))
                shortcutPill("⌘Z")
                Text("to undo.")
                    .font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(foreground)
        } else {
            HStack {
                if let icon = content.icon {
                    Image(systemName: icon)
                }
                Text(content.label ?? "")
                    .font(.system(size: 14, weight: .medium))
                if !content.shareURLs.isEmpty {
                    Button {
                        CrackToastSharingMenu.present(urls: content.shareURLs)
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }.focusable(false)
                    .buttonStyle(CrackToastButtonStyle(foreground: foreground, isDark: sourceIsDark))
                    .accessibilityLabel("Share")
                }
            }
            .foregroundStyle(foreground)
        }
    }

    private func shortcutPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .frame(minHeight: 27)
            .background(foreground.opacity(0.1), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .padding(.horizontal, -2)
    }

    private var toastBackground: some View {
        // Matches Arc's default, with the new toast background disabled.
        Color(nsColor: sourceColor).opacity(0.8)
    }
}

/// ToastButtonStyle.ButtonView: 8 pt horizontal inset, 27 pt minimum height,
/// 6 pt continuous corners; hover and press are independent of toast lifetime.
private struct CrackToastButtonStyle: ButtonStyle {
    let foreground: Color
    let isDark: Bool
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .frame(minHeight: 27)
            .background {
                shape.fill(.white.opacity(isDark ? 0.2 : 0.6))
                    .overlay {
                        shape.strokeBorder(LinearGradient(
                            colors: [.white.opacity(isDark ? 0.12 : 0.2), .white.opacity(0)],
                            startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.25)), lineWidth: 3)
                    }
                    .overlay {
                        shape.fill(.black.opacity(configuration.isPressed ? 0.05 : (hovered ? 0.025 : 0)))
                    }
                    .overlay { shape.stroke(foreground.opacity(isDark ? 0.2 : 0.36), lineWidth: 0.5) }
            }
            .onHover { hovered = $0 }
    }
}
