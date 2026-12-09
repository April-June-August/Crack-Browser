import AppKit
import SwiftUI

/// Arc's Space style editor. The pad is a polar hue/lightness wheel, not a map
/// of gradient stop positions.
struct SpaceThemeEditorView: View {
    // The editor draws no background of its own: both places that show it
    // put it in a system popover, which has one.

    @Binding var theme: SpaceTheme
    @State private var editor: ThemeColorEditorState
    @State private var page = 0
    @State private var draggingColor = false
    @State private var dragAnchor: CGPoint?
    @State private var gesture = ThemeEditorGesture()
    @State private var hasAppeared = false
    @Environment(SidebarStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    private let registerUndo: ((SpaceTheme) -> Void)?

    static let size = CGSize(width: 356, height: 508)
    private let padSize = ThemeEditorRules.padSize
    private var colors: [String] { ThemeColorWheel.colors(editor) }
    /// Every tint follows the color scheme of the window showing the editor,
    /// not the theme being edited.
    private var style: ThemeEditorStyle { ThemeEditorStyle(dark: colorScheme == .dark) }
    private var tooltipPalette: SpacePalette { theme.palette }

    init(theme: Binding<SpaceTheme>, registerUndo: ((SpaceTheme) -> Void)? = nil) {
        _theme = theme
        _editor = State(initialValue: ThemeColorWheel.editor(for: theme.wrappedValue))
        self.registerUndo = registerUndo
    }

    var body: some View {
        // 8 + 340 + 16 + 32 + 16 + 80 + 16 = 508.
        VStack(spacing: 16) {
            colorPad
            presetStrip
            HStack(spacing: 8) {
                ThemeIntensitySlider(value: $theme.intensity, style: style, tooltipPalette: tooltipPalette,
                                     begin: beginGesture, end: endGesture)
                    .frame(width: 224, height: 80)
                ThemeNoiseDial(value: $theme.noise, style: $theme.noiseStyle, colors: style,
                               tooltipPalette: tooltipPalette, begin: beginGesture, end: endGesture)
                    .frame(width: 80, height: 80)
            }
            .frame(height: 80)
        }
        .padding(EdgeInsets(top: 8, leading: 8, bottom: 16, trailing: 8))
        .frame(width: Self.size.width, height: Self.size.height)
        .onChange(of: theme) { _, updated in
            // Native window Undo/Redo can update the bound theme while the
            // editor remains open. Its knobs must follow the restored state.
            if !gesture.isActive { editor = ThemeColorWheel.editor(for: updated) }
        }
        .onAppear { hasAppeared = true }
        .focusEffectDisabled()
        .accessibilityIdentifier("space-theme-editor")
    }

    private var colorPad: some View {
        ZStack(alignment: .top) {
            // The fill and the dot grid share one rounded mask.
            Color.primary.opacity(0.05)
                .overlay {
                    if let grid = ThemeEditorStyle.dotGrid {
                        Image(nsImage: grid).resizable().opacity(0.4)
                    }
                }
                .mask(RoundedRectangle(cornerRadius: 8))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            Color.clear.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("theme-color-pad"))
                    .onChanged { value in dragColor(value.location) }
                    .onEnded { _ in finishColorDrag() })
            ForEach(Array(colors.enumerated()), id: \.offset) { index, hex in
                colorKnob(index: index, hex: hex)
            }
            if colors.isEmpty {
                Text("Click anywhere to add a color")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(style.glyph)
                    .position(x: 170, y: 170).allowsHitTesting(false)
            }
            // A 48 pt row, 16 pt below the pad's top edge.
            HStack(spacing: 8) {
                appearanceButton(.automaticMode, icon: "automatic", label: "Automatic Appearance")
                appearanceButton(.lightMode, icon: "sun", label: "Light Appearance")
                appearanceButton(.darkMode, icon: "moon", label: "Dark Appearance")
            }
            .frame(height: 48)
            .padding(.top, 16)
            // 16 pt above the pad's bottom edge.
            HStack(spacing: 8) {
                colorCountButton("minus", tooltip: "Remove color", label: "Remove color",
                                 enabled: editor.numberOfColors > 0) { changeColorCount(-1) }
                colorCountButton("plus", tooltip: "Add color", label: "Add color",
                                 enabled: editor.numberOfColors < 3) { changeColorCount(1) }
            }
            .position(x: padSize / 2, y: padSize - 16 - 16)
        }
        .frame(width: padSize, height: padSize)
        .coordinateSpace(name: "theme-color-pad")
    }

    /// The three buttons show and set the application's appearance, the same
    /// one as View > Appearance. They leave this Space's theme and its
    /// lightness range alone, so every Space shows the same choice.
    private func appearanceButton(_ command: ApplicationAppearanceCommand, icon: String, label: String) -> some View {
        let selected = isSelected(command)
        return ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? ThemeEditorStyle.highlight : .clear)
                .frame(width: 32, height: 32)
            Button {
                store.setApplicationAppearance(command.appearanceName)
            } label: {
                CrackAppearanceIcon(name: icon)
                    .frame(width: 20, height: 20)
                    .foregroundStyle(style.icon)
                    .opacity(0.5)
                    .frame(width: 32, height: 32)
            }.focusable(false)
            .buttonStyle(ThemeEditorButtonStyle())
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .arcTooltip(label, palette: tooltipPalette, anchor: .bottom)
    }

    private func colorCountButton(_ symbol: String, tooltip: String, label: String, enabled: Bool,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ThemeEditorStyle.baseColor("ForegroundSecondary"))
                .frame(width: 32, height: 32)
        }.focusable(false)
        .buttonStyle(ThemeEditorButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(label)
        .arcTooltip(tooltip, palette: tooltipPalette, anchor: .bottom)
    }

    /// Automatic is selected while the application has no appearance of its
    /// own, once the editor has appeared; otherwise Light or Dark by that
    /// appearance's best match.
    private func isSelected(_ command: ApplicationAppearanceCommand) -> Bool {
        ThemeEditorRules.isSelected(command, applicationAppearance: store.settings.applicationAppearance,
                                    hasAppeared: hasAppeared)
    }

    /// A white ring 5 pt (primary) or 3 pt wide centred on a 40 / 24 pt circle,
    /// so the outer diameter is 45 / 27.
    private func colorKnob(index: Int, hex: String) -> some View {
        let selected = index == 0
        let lifted = selected && draggingColor
        let point = ThemeColorWheel.position(hex, editor: editor)
        let center = ThemeEditorRules.knobCenter(point)
        return Circle().fill(Color(hex: hex))
            .overlay(Circle().strokeBorder(.white, lineWidth: selected ? 5 : 3))
            .frame(width: selected ? 45 : 27, height: selected ? 45 : 27)
            .shadow(color: style.liftShadow, radius: lifted ? 3 : 1.5, y: lifted ? 4 : 2)
            .scaleEffect(lifted ? 1.1 : 1)
            .position(center)
            .zIndex(selected ? 2 : 1)
            .animation(draggingColor ? nil : .spring(response: 0.28, dampingFraction: 0.63), value: point)
            .animation(.spring(response: 0.25, dampingFraction: 0.9), value: draggingColor)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("theme-color-pad"))
                .onChanged { value in
                    if dragAnchor == nil { dragAnchor = center }
                    let anchor = dragAnchor ?? value.startLocation
                    dragColor(CGPoint(x: anchor.x + value.translation.width, y: anchor.y + value.translation.height))
                }
                .onEnded { _ in finishColorDrag() })
            .accessibilityLabel(index == 0 ? "Primary theme color" : "Related theme color \(index + 1)")
            .accessibilityValue(hex)
    }

    private var presetStrip: some View {
        HStack(spacing: 0) {
            pageButton("chevron.left", label: "Previous color presets", enabled: page > 0) { changePage(-1) }
            HStack(spacing: 5.5) {
                ForEach(0..<9) { index in
                    let hex = ThemeColorWheel.presets[page][index]
                    Button {
                        let previous = theme
                        editor = ThemeEditorRules.preset(hex, page: page)
                        applyColors()
                        registerUndo?(previous)
                    } label: {
                        Circle().fill(Color(hex: hex))
                    }.focusable(false)
                    .buttonStyle(ThemeSwatchButtonStyle())
                    .accessibilityLabel("Color preset \(page * 9 + index + 1)")
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .padding(.horizontal, 5.5)
            .mask {
                HStack(spacing: 0) {
                    ThemeEditorStyle.edgeFade(from: .trailing, to: .leading).frame(width: 10)
                    Color.white
                    ThemeEditorStyle.edgeFade(from: .leading, to: .trailing).frame(width: 10)
                }
            }
            pageButton("chevron.right", label: "Next color presets",
                       enabled: page < ThemeColorWheel.presets.count - 1) { changePage(1) }
        }
        .frame(width: padSize, height: 32)
        .animation(.spring(response: 0.35, dampingFraction: 0.9), value: page)
    }

    private func pageButton(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .frame(width: 32, height: 32)
                .foregroundStyle(Color.primary.opacity(0.6))
                .contentShape(Rectangle())
        }.focusable(false)
        .buttonStyle(ThemeEditorButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private func changePage(_ delta: Int) { page = ThemeEditorRules.presetPage(page, changedBy: delta) }
    private func changeColorCount(_ delta: Int) {
        let previous = theme
        editor.numberOfColors = ThemeEditorRules.colorCount(editor.numberOfColors, changedBy: delta)
        applyColors()
        registerUndo?(previous)
    }
    private func dragColor(_ location: CGPoint) {
        beginGesture(); draggingColor = true
        editor = ThemeEditorRules.dragging(editor, to: location)
        applyColors()
    }
    private func finishColorDrag() { draggingColor = false; dragAnchor = nil; endGesture() }
    private func applyColors() { ThemeEditorRules.apply(editor, to: &theme) }
    // Capture the first color/intensity sample, then register one undo on gesture end.
    private func beginGesture() { gesture.begin(theme) }
    private func endGesture() {
        if let start = gesture.end(theme) { registerUndo?(start) }
    }
}

/// Makes a view take the color scheme of the browser window that shows a
/// theme: the theme's own window appearance when it has one, otherwise the
/// host's, which follows the application and through it the system.
struct ThemeWindowColorScheme: ViewModifier {
    let theme: SpaceTheme
    @Environment(\.colorScheme) private var host
    func body(content: Content) -> some View {
        content.environment(\.colorScheme, theme.windowColorScheme(in: host))
    }
}

/// The editor's own tints. They depend only on the color scheme.
@MainActor struct ThemeEditorStyle {
    let dark: Bool

    /// The looping icons' tint, shown at half opacity.
    var icon: Color { dark ? .white : .black }
    /// Dial dots and the empty-state text.
    var glyph: Color { dark ? .white.opacity(0.48) : .black.opacity(0.43) }
    /// The shadow under a knob or thumb.
    var liftShadow: Color { (dark ? Color.white : .black).opacity(0.05) }

    /// Selected and hovered button background.
    static let highlight = Color.secondary.opacity(0.2)

    private static let baseAssets = Bundle(url: CrackIconResources.root.appendingPathComponent("ARCClients_BaseAssets.bundle"))
    private static let editorAssets = Bundle(url: CrackIconResources.root.appendingPathComponent("ARC_SpaceStyleEditor.bundle"))

    /// An appearance-dependent base color, resolved where it is drawn.
    static func baseColor(_ name: String) -> Color {
        Color(nsColor: NSColor(named: name, bundle: baseAssets) ?? .secondaryLabelColor)
    }

    /// The pad's dot pattern, a template image stretched over the pad.
    static let dotGrid: NSImage? = editorAssets?.image(forResource: "DotGrid")

    static func edgeFade(from start: UnitPoint, to end: UnitPoint) -> LinearGradient {
        LinearGradient(gradient: Gradient(stops: [.init(color: .white, location: 0), .init(color: .clear, location: 0.85)]),
                       startPoint: start, endPoint: end)
    }
}

/// Shared by the appearance, color-count, page and texture buttons.
private struct ThemeEditorButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { StyledLabel(configuration: configuration) }

    private struct StyledLabel: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false
        var body: some View {
            let lit = hovered && enabled
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.9 : 1)
                .animation(.spring(response: 0.3, dampingFraction: 0.5), value: configuration.isPressed)
                .background(lit ? ThemeEditorStyle.highlight : .clear)
                .scaleEffect(lit ? 1.05 : 1)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .opacity(enabled ? 1 : 0.33)
                .contentShape(Rectangle())
                .onHover { inside in withAnimation(.easeOut(duration: 0.1)) { hovered = inside } }
        }
    }
}

/// A preset swatch: 24 pt, a 2 pt black 0.1 edge, larger while hovered and
/// smaller while pressed.
private struct ThemeSwatchButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { StyledLabel(configuration: configuration) }

    private struct StyledLabel: View {
        let configuration: ButtonStyle.Configuration
        @State private var hovered = false
        var body: some View {
            let scale = configuration.isPressed ? 0.9 : (hovered ? 1.075 : 1)
            configuration.label
                .overlay(Circle().strokeBorder(.black.opacity(0.1), lineWidth: 2))
                .frame(width: 24, height: 24)
                .scaleEffect(scale)
                .animation(.spring(response: 0.28, dampingFraction: 0.63), value: scale)
                .contentShape(Circle())
                .onHover { hovered = $0 }
        }
    }
}

private func themeHaptic(old: Double, new: Double, step: Double) {
    if ThemeControlFeedback.crossed(old, new, step: step) {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }
}

private struct ThemeIntensitySlider: View {
    @Binding var value: Double
    let style: ThemeEditorStyle
    let tooltipPalette: SpacePalette
    let begin: () -> Void
    let end: () -> Void
    @State private var dragging = false
    private func update(_ proposed: Double) {
        let next = ThemeEditorRules.unit(proposed)
        themeHaptic(old: value, new: next, step: 0.2)
        value = next
    }
    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let travel = width - 16
            let amplitude = CGFloat(ThemeControlFeedback.amplitude(value))
            let thumbWidth = 12 + amplitude
            ZStack(alignment: .leading) {
                Capsule().fill(ThemeEditorStyle.baseColor("SidebarSeparator")).opacity(0.5).frame(height: 16)
                Path { path in
                    let start: CGFloat = 8
                    path.move(to: CGPoint(x: start, y: 40))
                    for step in 1...200 {
                        let x = start + travel * CGFloat(step) / 200
                        path.addLine(to: CGPoint(x: x, y: 40 - sin(CGFloat(step) / 200 * .pi * 11) * amplitude))
                    }
                }
                .stroke(ThemeEditorStyle.baseColor("SidebarForeground"),
                        style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                Capsule().fill(.white)
                    .shadow(color: style.liftShadow, radius: dragging ? 3 : 1.5, y: dragging ? 4 : 2)
                    .scaleEffect(dragging ? 1.1 : 1)
                    .animation(.spring(response: 0.25, dampingFraction: 0.9), value: dragging)
                    .frame(width: thumbWidth, height: 44 + amplitude)
                    .arcTooltip("Intensity", palette: tooltipPalette, anchor: .bottom)
                    .offset(x: 8 + travel * value - thumbWidth / 2)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                begin(); dragging = true; update((event.location.x - 8) / travel)
            }.onEnded { _ in dragging = false; end() })
        }
        .accessibilityElement().accessibilityLabel("Theme intensity")
        .accessibilityValue("\(Int(value * 100)) percent")
        .accessibilityAdjustableAction { direction in
            begin(); update(value + (direction == .increment ? 0.05 : -0.05)); end()
        }
    }
}

private struct ThemeNoiseDial: View {
    @Binding var value: Double
    @Binding var style: String
    let colors: ThemeEditorStyle
    let tooltipPalette: SpacePalette
    let begin: () -> Void
    let end: () -> Void
    private var ink: Color { colors.glyph }
    @State private var lastAngle: Double?
    private func update(_ proposed: Double) {
        let next = ThemeEditorRules.unit(proposed)
        themeHaptic(old: value, new: next, step: 0.1)
        value = next
    }
    var body: some View {
        ZStack {
            ForEach(0..<20) { index in
                let angle = Double(index) / 20 * 2 * Double.pi - .pi / 2
                Circle().fill(ink).frame(width: 5, height: 5)
                    .position(x: 40 + cos(angle) * 32, y: 40 + sin(angle) * 32)
            }
            Capsule().fill(.white).frame(width: 8, height: 16)
                .shadow(color: colors.liftShadow, radius: 1.5, y: 2)
                .offset(y: -32).rotationEffect(.degrees(-150 + value * 300))
                .allowsHitTesting(false)
            Circle().fill(ink.opacity(0.12)).frame(width: 40, height: 40)
                .overlay(Image(nsImage: NoiseTexture.image(for: style)).resizable(resizingMode: .tile)
                    .opacity(0.27).clipShape(Circle()))
                .overlay(Circle().strokeBorder(ThemeEditorStyle.baseColor("SidebarSeparator"), lineWidth: 1))
                .frame(width: 40, height: 40)
                .arcTooltip("Noise", palette: tooltipPalette, anchor: .bottom)
                .onTapGesture {
                    begin(); style = ThemeEditorRules.noiseStyle(after: style); end()
                }
                .accessibilityLabel("Texture: \(style). Click to change texture")
        }
        .frame(width: 80, height: 80)
        .contentShape(Circle())
        .simultaneousGesture(DragGesture(minimumDistance: 3).onChanged { event in
            begin()
            let angle = ThemeEditorRules.dialAngle(event.location)
            update(value + ThemeEditorRules.dialStep(from: lastAngle ?? ThemeEditorRules.dialAngle(event.startLocation), to: angle))
            lastAngle = angle
        }.onEnded { _ in lastAngle = nil; end() })
        .background(ThemeDialScrollHandler(action: { delta in
            // Arc's scrollWheel noise source registers each changed sample;
            // rotation/drag use the gesture start/end pair above.
            begin(); update(value + delta * 0.01); end()
        }))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Theme grain")
        .accessibilityValue("\(Int(value * 100)) percent")
        .accessibilityAdjustableAction { direction in
            begin(); update(value + (direction == .increment ? 0.05 : -0.05)); end()
        }
    }
}

/// Observe only scrolls whose pointer is inside this dial. A background NSView's
/// scrollWheel override alone never receives events hit-tested to the SwiftUI ring.
private struct ThemeDialScrollHandler: NSViewRepresentable {
    let action: (Double) -> Void
    func makeNSView(context: Context) -> ScrollView { ScrollView(action: action) }
    func updateNSView(_ nsView: ScrollView, context: Context) { nsView.action = action }
    final class ScrollView: NSView {
        var action: (Double) -> Void
        private var monitor: Any?
        init(action: @escaping (Double) -> Void) {
            self.action = action; super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === self.window,
                      self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                // Momentum must not continue rotating the dial after the fingers stop.
                if !event.momentumPhase.isEmpty { return nil }
                let delta = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
                    ? event.scrollingDeltaY : event.scrollingDeltaX
                self.action(Double(delta))
                return nil
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
