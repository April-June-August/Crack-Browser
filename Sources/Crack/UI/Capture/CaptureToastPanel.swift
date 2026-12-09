import AppKit
import SwiftUI

/// ScreenshotCopied uses the existing toast palette and lifecycle, with its
/// own native Save and sharing controls (Toasts.ToastType.screenshotCopied).
@MainActor
final class CaptureToastPanel {
    private weak var owner: MainWindowController?
    private let fileURL: URL
    private let save: () -> Void
    private var window: CaptureToastWindow?
    private var lifecycle: CrackToastLifecycle?

    init(owner: MainWindowController, fileURL: URL, save: @escaping () -> Void) {
        self.owner = owner; self.fileURL = fileURL; self.save = save
    }

    func present() {
        close()
        guard let owner, let parent = owner.currentBrowser?.hostWindow ?? owner.window else { return }
        let frame = CrackToastCoordinator.hostFrame(contentScreenRect: parent.frame)
        let window = CaptureToastWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.isOpaque = false; window.backgroundColor = .clear
        let lifecycle = CrackToastLifecycle(onDismiss: {}, onRemove: { [weak self] in self?.close() })
        self.lifecycle = lifecycle
        window.contentViewController = NSHostingController(rootView:
            ScreenshotCopiedToast(lifecycle: lifecycle, theme: owner.store.focusedSpace.theme,
                                  save: save, share: { [fileURL] in CrackToastSharingMenu.present(urls: [fileURL]) })
                .frame(width: frame.width, height: frame.height, alignment: .topTrailing)
                .focusEffectDisabled())
        self.window = window
        parent.addChildWindow(window, ordered: .above)
        window.orderFront(nil)
    }

    func close() {
        window?.parent?.removeChildWindow(window!)
        window?.orderOut(nil); window?.close(); window = nil
        lifecycle = nil
    }
}

private final class CaptureToastWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private struct ScreenshotCopiedToast: View {
    @ObservedObject var lifecycle: CrackToastLifecycle
    let theme: SpaceTheme
    let save: () -> Void
    let share: () -> Void

    private var components: SIMD4<Double> {
        let base: [ThemeRGBA]
        if let source = theme.gradientSource { base = source.base.map { $0.nsColor.themeRGBA } }
        else if let editor = theme.editor { base = Array(ThemeColorWheel.colors(editor).prefix(2)).map { ThemeRGBA(hex: $0) } }
        else { base = Array(theme.colors.prefix(2)).map { ThemeRGBA(hex: $0) } }
        return CrackToastColors.average(base.map { CrackToastColors.mapped(SIMD4($0.r, $0.g, $0.b, $0.a)) })
    }
    private var dark: Bool { CrackToastColors.isDark(components) }
    private var foreground: Color { CrackToastColors.usesWhiteForeground(components) ? .white : .black }

    var body: some View {
        HStack {
            Text("Screenshot Copied to Clipboard").font(.system(size: 14, weight: .medium))
            Button("Save", action: save).buttonStyle(CaptureToastButtonStyle(foreground: foreground, dark: dark))
            Button(action: share) { Image(systemName: "square.and.arrow.up") }
                .buttonStyle(CaptureToastButtonStyle(foreground: foreground, dark: dark))
                .accessibilityLabel("Share")
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 42)
        .background {
            let c = components
            ZStack {
                Color(nsColor: NSColor(red: c.x, green: c.y, blue: c.z, alpha: c.w)).opacity(0.8)
                LinearGradient(colors: dark ? [.black.opacity(0.2), .black.opacity(0.4)] : [.white.opacity(0.4), .white.opacity(0.2)],
                               startPoint: .top, endPoint: .bottom)
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.black.opacity(0.3), lineWidth: 1 / (NSScreen.screens.map(\.backingScaleFactor).min() ?? 1))
            }.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .shadow(color: .black.opacity(0.2), radius: 16, x: 0, y: 6)
        .padding(.top, 8).padding(.trailing, 8)
        .opacity(lifecycle.state.phase == .showing ? 1 : 0)
        .scaleEffect(lifecycle.state.phase == .showing ? 1 : 0, anchor: UnitPoint(x: 0.5, y: 0.1))
        .animation(.spring(response: 0.4, dampingFraction: 0.7, blendDuration: 0.1), value: lifecycle.state.phase)
        .onHover { lifecycle.setHovered($0) }
        .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { lifecycle.dragged(verticalTranslation: $0.translation.height) })
        .onAppear { lifecycle.show() }
    }
}

private struct CaptureToastButtonStyle: ButtonStyle {
    let foreground: Color
    let dark: Bool
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label.font(.system(size: 13, weight: .semibold))
            .foregroundStyle(foreground).padding(.horizontal, 8).frame(minHeight: 27)
            .background {
                shape.fill(.white.opacity(dark ? 0.2 : 0.6))
                    .overlay { shape.strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.12 : 0.2), .white.opacity(0)], startPoint: .top,
                                                                 endPoint: UnitPoint(x: 0.5, y: 0.25)), lineWidth: 3) }
                    .overlay { shape.fill(.black.opacity(configuration.isPressed ? 0.05 : hovered ? 0.025 : 0)) }
                    .overlay { shape.stroke(foreground.opacity(dark ? 0.2 : 0.36), lineWidth: 0.5) }
            }.onHover { hovered = $0 }
    }
}
