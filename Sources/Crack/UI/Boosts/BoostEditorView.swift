import AppKit
import SwiftUI

/// Arc's Boost editor panel: 183×588. Images and colours come from
/// ARC_BoostsEditor.bundle. Corner radii, shadows and the pucks' fills are
/// matched to captures.
enum BoostEditorMetrics {
    static let size = CGSize(width: 183, height: 588)
    static let header: CGFloat = 40
    static let inset: CGFloat = 18
    static let picker = CGRect(x: 18, y: 58, width: 147, height: 147)
    static let toolRowY: CGFloat = 220
    static let button: CGFloat = 38
    static let fontCard = CGRect(x: 18, y: 272, width: 147, height: 120)
    static let fontGrid = CGRect(x: 23, y: 281, width: 137, height: 104)
    static let fontCell: CGFloat = 26
    static let sizeRowY: CGFloat = 408
    static let zapY: CGFloat = 461
    static let codeY: CGFloat = 514
    static let advancedPopover = CGSize(width: 250, height: 232)
}

enum BoostEditorPalette {
    static func color(_ name: String) -> Color { ManagedSpaceProfileControl.assetColor(name, bundle: "ARC_BoostsEditor") }
    static let panel = Color(red: 0.984, green: 0.984, blue: 0.996)
    static let headerFill = Color(red: 0.953, green: 0.953, blue: 0.961)
    static let buttonFill = Color.black.opacity(0.07)
    static var foreground: Color { color("GrayButtonForeground") }
    static let disabled = Color.black.opacity(0.2)
}

struct BoostEditorActions {
    var close: () -> Void = {}
    var rename: () -> Void = {}
    var delete: () -> Void = {}
    var allBoosts: () -> Void = {}
}

struct BoostEditorView: View {
    let model: BoostEditorModel
    let actions: BoostEditorActions

    var body: some View {
        @Bindable var model = model
        let content = model.boost.data
        ZStack(alignment: .topLeading) {
            header
            BoostColorPicker(model: model)
                .frame(width: BoostEditorMetrics.picker.width, height: BoostEditorMetrics.picker.height)
                .offset(x: BoostEditorMetrics.picker.minX, y: BoostEditorMetrics.picker.minY)
            HStack(spacing: 10) {
                BoostToolButton(symbol: "lightbulb", help: "Invert lightness",
                                selected: model.session.wheelScheme?.invertLightness == true) {
                    model.editScheme { $0.togglingInvert() }
                }
                BoostToolButton(symbol: "slider.horizontal.3", help: "Advanced color controls", selected: model.showingAdvanced) {
                    model.showingAdvanced.toggle()
                }
                .popover(isPresented: $model.showingAdvanced, arrowEdge: .bottom) {
                    BoostAdvancedColorControls(model: model)
                }
                BoostToolButton(symbol: "nosign", help: "Reset to original colors", action: model.resetColors)
                    .disabled(model.session.wheelScheme == nil)
            }
            .frame(width: BoostEditorMetrics.picker.width, height: BoostEditorMetrics.button)
            .offset(x: BoostEditorMetrics.inset, y: BoostEditorMetrics.toolRowY)
            fontGrid(selected: content.font?.family)
            HStack(spacing: 8) {
                BoostCycleButton(title: sizeTitle(content.textZoom?.level), fill: sizeFill(content.textZoom?.level), help: "Change text size") {
                    let next = BoostTextZoomOption(level: content.textZoom?.level).next
                    model.edit { $0.textZoom = next.level.map(BoostTextZoom.init(level:)) }
                }
                BoostCycleButton(title: caseTitle(content.textTransform), fill: caseFill(content.textTransform), help: "Change text case") {
                    model.edit { $0.textTransform = BoostTextTransform.next(after: content.textTransform) }
                }
            }
            .frame(width: BoostEditorMetrics.picker.width, height: BoostEditorMetrics.button)
            .offset(x: BoostEditorMetrics.inset, y: BoostEditorMetrics.sizeRowY)
            // With zaps, the bolt gives way to their number.
            BoostWideButton(title: "Zap", symbol: "bolt.fill", trailing: content.zaps.isEmpty ? nil : "\(content.zaps.count)",
                            selected: model.zapping) { model.zapping.toggle() }
                .accessibilityValue(content.zaps.isEmpty ? "" : "\(content.zaps.count)")
                .offset(x: BoostEditorMetrics.inset, y: BoostEditorMetrics.zapY)
            // Code arrives with the last part of the editor; until then it does nothing, so it is off.
            BoostWideButton(title: "Code", symbol: "curlybraces", action: {})
                .disabled(true)
                .offset(x: BoostEditorMetrics.inset, y: BoostEditorMetrics.codeY)
        }
        .frame(width: BoostEditorMetrics.size.width, height: BoostEditorMetrics.size.height, alignment: .topLeading)
        .background(BoostEditorPalette.panel)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
        .environment(\.colorScheme, .light)
        .accessibilityIdentifier("crack-boost-editor")
    }

    private var header: some View {
        ZStack {
            BoostEditorPalette.headerFill
            HStack(spacing: 0) {
                Button(action: actions.close) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(Color.black.opacity(0.3))
                        .frame(width: 40, height: 40).contentShape(Rectangle())
                }
                .accessibilityLabel("Done")
                Spacer(minLength: 0)
                BoostTitleMenuButton(title: model.boost.title) { showTitleMenu() }
                Spacer(minLength: 0)
                Button(action: model.undo) {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(model.session.canUndo ? BoostEditorPalette.foreground : BoostEditorPalette.disabled)
                        .frame(width: 40, height: 40).contentShape(Rectangle())
                }
                .disabled(!model.session.canUndo)
                .accessibilityLabel("Undo")
            }
            .buttonStyle(.plain).focusable(false)
        }
        .frame(width: BoostEditorMetrics.size.width, height: BoostEditorMetrics.header)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.08)).frame(height: 1) }
    }

    /// Arc: Rename this Boost… / Shuffle / Reset all Edits / Delete this Boost / — / All Boosts….
    private func showTitleMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) {
            let item = BoostEditorMenuItem(title: title, action: action)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        // A Boost that has not been edited yet is not in the list: there is nothing to rename or delete.
        add("Rename this Boost…", enabled: model.isStored, actions.rename)
        add("Shuffle") { model.shuffle() }
        add("Reset all Edits", enabled: !model.boost.data.isEmpty) { model.resetAll() }
        add("Delete this Boost", enabled: model.isStored, actions.delete)
        menu.addItem(.separator())
        add("All Boosts…", actions.allBoosts)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func fontGrid(selected: String?) -> some View {
        let families = BoostShuffle.fontFamilies
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white)
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                .frame(width: BoostEditorMetrics.fontCard.width, height: BoostEditorMetrics.fontCard.height)
                .offset(x: BoostEditorMetrics.fontCard.minX, y: BoostEditorMetrics.fontCard.minY)
            ForEach(families.indices, id: \.self) { index in
                let family = families[index] ?? BoostShuffle.systemFontFamily
                BoostFontCell(family: families[index], selected: selected == family) {
                    model.edit { $0.font = BoostShuffle.font(forOption: index) }
                }
                // Five columns 27.75 pt apart and four rows 26 pt apart.
                .offset(x: BoostEditorMetrics.fontGrid.minX + CGFloat(index % 5) * 27.75,
                        y: BoostEditorMetrics.fontGrid.minY + CGFloat(index / 5) * 26)
            }
        }
    }

    private func sizeTitle(_ level: Int?) -> String { level.map { "\($0)%" } ?? "Size" }
    private func sizeFill(_ level: Int?) -> Color? {
        switch level {
        case 110: BoostEditorPalette.color("BoostsYellow")
        case 125: BoostEditorPalette.color("BoostsOrange")
        case 150: BoostEditorPalette.color("BoostsRed")
        case 90: BoostEditorPalette.color("BoostsBlue")
        default: nil
        }
    }
    private func caseTitle(_ transform: BoostTextTransform?) -> String {
        switch transform {
        case .uppercase: "AA"
        case .lowercase: "aa"
        case .capitalize: "Aa"
        case nil: "Case"
        }
    }
    private func caseFill(_ transform: BoostTextTransform?) -> Color? {
        switch transform {
        case .uppercase: BoostEditorPalette.color("BoostsYellow")
        case .lowercase: BoostEditorPalette.color("BoostsOrange")
        case .capitalize: BoostEditorPalette.color("BoostsRed")
        case nil: nil
        }
    }
}

private final class BoostEditorMenuItem: NSMenuItem {
    private let block: () -> Void
    init(title: String, action: @escaping () -> Void) {
        block = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    @objc private func run() { block() }
}

private struct BoostTitleMenuButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(BoostEditorPalette.foreground)
            .frame(maxWidth: 96, minHeight: 24)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }
}

/// The three 42×38 buttons under the picker.
private struct BoostToolButton: View {
    let symbol: String
    let help: String
    var selected = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(selected ? Color.white : enabled ? BoostEditorPalette.foreground : BoostEditorPalette.disabled)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? BoostEditorPalette.foreground : Color.black.opacity(hovered && enabled ? 0.1 : 0.07)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hovered = $0 }
        .arcTooltip(help)
        .accessibilityLabel(help)
    }
}

/// Size and Case: each press moves to the next value; a set value colours the button.
private struct BoostCycleButton: View {
    let title: String
    let fill: Color?
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(fill == nil ? BoostEditorPalette.foreground : Color.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(fill ?? Color.black.opacity(hovered ? 0.1 : 0.07))
                    .brightness(fill != nil && hovered ? -0.06 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hovered = $0 }
        .accessibilityLabel(help)
        .accessibilityValue(title)
    }
}

/// Zap and Code: a label at the left and a symbol at the right, 147×38.
struct BoostWideButton: View {
    let title: String
    let symbol: String
    var trailing: String? = nil
    var selected = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                if let trailing { Text(trailing).font(.system(size: 13, weight: .semibold)) }
                else { Image(systemName: symbol).font(.system(size: 13, weight: .semibold)) }
            }
            .padding(.horizontal, 12)
            .foregroundStyle(selected ? Color.white : enabled ? BoostEditorPalette.foreground : BoostEditorPalette.disabled)
            .frame(width: BoostEditorMetrics.picker.width, height: BoostEditorMetrics.button)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? BoostEditorPalette.foreground : Color.black.opacity(hovered && enabled ? 0.1 : 0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
    }
}

/// One "Aa" of the 5×4 grid, drawn in its own font; the chosen one sits on a grey circle.
private struct BoostFontCell: View {
    let family: String?
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text("Aa")
                .font(family.map { Font.custom($0, size: 12) } ?? .system(size: 12))
                .foregroundStyle(Color.black.opacity(selected ? 0.75 : 0.5))
                .frame(width: BoostEditorMetrics.fontCell, height: BoostEditorMetrics.fontCell)
                .background(Circle().fill(Color.black.opacity(selected ? 0.12 : hovered ? 0.06 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hovered = $0 }
        .arcTooltip(family ?? "System")
        .accessibilityLabel(family ?? "System")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Arc's ColorPicker: the hue ring around a dotted square and two pucks. Dragging anywhere moves the
/// primary puck (its angle is the hue, its distance the saturation); the smaller puck sets how far
/// the dark colours' hue is turned from the primary one.
private struct BoostColorPicker: View {
    let model: BoostEditorModel
    @State private var draggingSecondary = false

    var body: some View {
        let scheme = model.session.wheelSchemeOrResting
        let isSet = model.session.wheelScheme != nil
        GeometryReader { geometry in
            let rect = CGRect(origin: .zero, size: geometry.size)
            let primary = BoostColorWheelGeometry.point(hueDegrees: scheme.primaryHueDegrees, saturation: scheme.primarySaturation, in: rect)
            let secondary = BoostColorWheelGeometry.point(hueDegrees: scheme.primaryHueDegrees + scheme.secondaryHueOffset,
                                                          saturation: scheme.primarySaturation, in: rect)
            ZStack(alignment: .topLeading) {
                ring.saturation(isSet ? 1 : 0)
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white).padding(7)
                dots.padding(7).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous).inset(by: 7))
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in model.editScheme(interactive: true) { $0.draggingPrimary(to: value.location, in: rect) } }
                        .onEnded { _ in model.endDrag() })
                puck(diameter: 24, fill: puckColor(hue: scheme.primaryHueDegrees + scheme.secondaryHueOffset, isSet: isSet, dark: true))
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("boost-picker"))
                        .onChanged { value in model.editScheme(interactive: true) { $0.draggingSecondary(to: value.location, in: rect) } }
                        .onEnded { _ in model.endDrag() })
                    .accessibilityLabel("Secondary color")
                    .position(secondary)
                puck(diameter: 2 * BoostColorWheelGeometry.puckRadius,
                     fill: puckColor(hue: scheme.primaryHueDegrees, isSet: isSet, dark: false))
                    .allowsHitTesting(false)
                    .accessibilityLabel("Primary color")
                    .position(primary)
            }
            .coordinateSpace(name: "boost-picker")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("crack-boost-color-picker")
    }

    @ViewBuilder private var ring: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        if let image = CrackIconResources.asset("HueRing", bundle: "ARC_BoostsEditor") {
            // The asset has yellow-green at the top; the editor shows it at the bottom, where 90° is.
            Image(nsImage: image).resizable().scaleEffect(x: 1, y: -1).clipShape(shape)
        } else {
            shape.fill(AngularGradient(gradient: Gradient(colors: stride(from: 0.0, through: 1.0, by: 1.0 / 12).map {
                Color(hue: $0, saturation: 0.85, brightness: 1)
            }), center: .center))
        }
    }

    @ViewBuilder private var dots: some View {
        if let image = CrackIconResources.asset("DotGrid", bundle: "ARC_BoostsEditor") {
            Rectangle().fill(ImagePaint(image: Image(nsImage: image))).opacity(0.3)
        }
    }

    private func puck(diameter: CGFloat, fill: Color) -> some View {
        Circle().fill(fill)
            .overlay(Circle().strokeBorder(BoostEditorPalette.color("PuckBackground"), lineWidth: 2.5))
            .frame(width: diameter, height: diameter)
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }

    /// The primary puck shows the hue light colours take, the secondary the hue dark colours take.
    private func puckColor(hue: Double, isSet: Bool, dark: Bool) -> Color {
        let turn = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360
        return Color(hue: turn, saturation: isSet ? (dark ? 0.45 : 0.65) : 0, brightness: dark ? 0.2 : (isSet ? 0.78 : 0.42))
    }
}

/// Arc's AdvancedColorControls popover (250×232): Contrast, Brightness, Original Saturation.
private struct BoostAdvancedColorControls: View {
    let model: BoostEditorModel

    var body: some View {
        let advanced = model.session.wheelScheme?.advancedSettings ?? BoostColorWheelScheme.defaultAdvanced
        let defaults = BoostColorWheelScheme.defaultAdvanced
        VStack(alignment: .leading, spacing: 14) {
            slider("Contrast", value: advanced.preservedLightness ?? defaults.preservedLightness!, range: 0...1) { value, settings in
                settings.preservedLightness = value
            }
            slider("Brightness", value: advanced.lightnessShift ?? defaults.lightnessShift!, range: -1...1) { value, settings in
                settings.lightnessShift = value
            }
            slider("Original Saturation", value: advanced.preservedSaturation ?? defaults.preservedSaturation!, range: 0...1) { value, settings in
                settings.preservedSaturation = value
            }
        }
        .padding(20)
        .frame(width: BoostEditorMetrics.advancedPopover.width, height: BoostEditorMetrics.advancedPopover.height)
        .environment(\.colorScheme, .light)
    }

    private func slider(_ title: String, value: Double, range: ClosedRange<Double>,
                        set: @escaping (Double, inout BoostColorWheelScheme.AdvancedSettings) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(BoostEditorPalette.foreground)
            Slider(value: Binding(get: { value }, set: { next in
                model.editScheme(interactive: true) { $0.settingAdvanced { set(next, &$0) } }
            }), in: range) { editing in
                if !editing { model.endDrag() }
            }
            .controlSize(.small)
            .tint(BoostEditorPalette.color("SliderTint"))
            .accessibilityLabel(title)
        }
    }
}
