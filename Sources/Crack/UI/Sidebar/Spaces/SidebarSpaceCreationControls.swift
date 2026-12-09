import AppKit
import SwiftUI

// Arc's Space creation controls.

/// Appearance-dependent ARCUI / BaseAssets colors from Arc's asset catalogs.
/// Arc resolves them through the sidebar's effective appearance; Crack
/// resolves them from the Space palette's light/dark appearance, matching the
/// creation page's `colorScheme`.
enum SpaceCreationAssets {
    private static func gray(_ dark: Bool, light: Float, darkAlpha: Float) -> Color {
        dark ? Color.white.opacity(Double(darkAlpha)) : Color.black.opacity(Double(light))
    }
    static func grayA3(dark: Bool) -> Color { gray(dark, light: 0.04699999839067459, darkAlpha: 0.0560000017285347) }
    static func grayA4(dark: Bool) -> Color { gray(dark, light: 0.07100000232458115, darkAlpha: 0.07699999958276749) }
    static func grayA5(dark: Bool) -> Color { gray(dark, light: 0.09000000357627869, darkAlpha: 0.10300000011920929) }
    static func grayA6(dark: Bool) -> Color { gray(dark, light: 0.11400000005960464, darkAlpha: 0.1289999932050705) }
    static func grayA7(dark: Bool) -> Color { gray(dark, light: 0.14100000262260437, darkAlpha: 0.1720000058412552) }
    static func grayA10(dark: Bool) -> Color { gray(dark, light: 0.4779999852180481, darkAlpha: 0.44600000977516174) }

    /// BaseAssets `SidebarItemBackground` / `SidebarItemHoveredBackground` (Display P3).
    static func cardBackground(dark: Bool, hovered: Bool) -> Color {
        dark
            ? Color(.displayP3, red: Double(Float(0.9800000190734863)), green: Double(Float(0.984000027179718)), blue: 1,
                    opacity: Double(hovered ? Float(0.15000000596046448) : Float(0.10000000149011612)))
            : Color(.displayP3, red: Double(Float(0.054999999701976776)), green: Double(Float(0.05900000035762787)),
                    blue: Double(Float(0.06300000101327896)),
                    opacity: Double(hovered ? Float(0.10000000149011612) : Float(0.05000000074505806)))
    }

    /// `ARC_SpaceCreation.bundle` vector image used by ProfileCardView.
    @MainActor static let smiley: NSImage? = {
        let image = Bundle(url: CrackIconResources.root.appendingPathComponent("ARC_SpaceCreation.bundle"))?
            .image(forResource: "smiley")
        image?.isTemplate = true
        return image
    }()
}

/// Convert to extended sRGB HSL, subtract the amount from lightness, clamp to
/// 0…1 and convert back.
enum SpaceCreationColorMath {
    static func darkened(_ color: NSColor, by amount: Double) -> NSColor {
        guard let rgb = color.usingColorSpace(.extendedSRGB) else { return color }
        let r = Double(rgb.redComponent), g = Double(rgb.greenComponent), b = Double(rgb.blueComponent)
        let maxC = max(r, g, b), minC = min(r, g, b)
        let l = (maxC + minC) / 2
        var h = 0.0, s = 0.0
        if maxC != minC {
            let d = maxC - minC
            s = l > 0.5 ? d / (2 - maxC - minC) : d / (maxC + minC)
            if maxC == r { h = (g - b) / d + (g < b ? 6 : 0) }
            else if maxC == g { h = (b - r) / d + 2 }
            else { h = (r - g) / d + 4 }
            h /= 6
        }
        let lightness = min(1, max(0, l - amount))
        func hue(_ p: Double, _ q: Double, _ t: Double) -> Double {
            var t = t
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        let q = lightness <= 0.5 ? lightness * (1 + s) : lightness + s - lightness * s
        let p = 2 * lightness - q
        let rr = s == 0 ? lightness : hue(p, q, h + 1.0 / 3)
        let gg = s == 0 ? lightness : hue(p, q, h)
        let bb = s == 0 ? lightness : hue(p, q, h - 1.0 / 3)
        return NSColor(colorSpace: .extendedSRGB,
                       components: [CGFloat(rr), CGFloat(gg), CGFloat(bb), rgb.alphaComponent], count: 4)
    }
}

/// The Space creation card background: content shape and background are
/// RoundedRectangle(6, .continuous). The fill is BaseAssets
/// SidebarItem(Hovered)Background; the shadow behind it uses GrayA6 (hovered)
/// / GrayA5 at opacity 1, radius 0, offset (0,1), with an even-odd mask that
/// hides the shadow inside the shape, leaving a 1pt lower edge.
struct SpaceCreationCardBackground<Content: View>: View {
    var forceHoveredAppearance = false
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        let dark = colorScheme == .dark
        let hovered = isHovered || forceHoveredAppearance
        content
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .onHover { isHovered = $0 }
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(SpaceCreationAssets.cardBackground(dark: dark, hovered: hovered))
                    .background(SpaceCreationCardEdgeShadow(
                        color: hovered ? SpaceCreationAssets.grayA6(dark: dark) : SpaceCreationAssets.grayA5(dark: dark)))
            )
    }
}

private struct SpaceCreationCardEdgeShadow: View {
    let color: Color
    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(color)
            .offset(y: 1)
            .mask(SpaceCreationOutsideShape(cornerRadius: 6, outset: 1).fill(style: FillStyle(eoFill: true)))
            .allowsHitTesting(false)
    }
}

/// ShadowView's mask path: bounds outset by `radius × 3.75 + max|offset|`
/// plus the rounded shape itself, filled with the even-odd rule.
private struct SpaceCreationOutsideShape: Shape {
    let cornerRadius: CGFloat
    let outset: CGFloat
    func path(in rect: CGRect) -> Path {
        var path = Path(rect.insetBy(dx: -outset, dy: -outset))
        path.addRoundedRect(in: rect, cornerSize: CGSize(width: cornerRadius, height: cornerRadius), style: .continuous)
        return path
    }
}

struct SpaceCreationCreateButtonStyle: ButtonStyle {
    let palette: SpacePalette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let dark = colorScheme == .dark
        // Fill: dark → cutoutColor, light → maxContrastColor.
        let fill = dark ? palette.cutout : palette.maxContrast
        // Shadow: dark → black 0.1; light → maxContrast darkened 0.1 HSL, opacity 0.9.
        let shadow = dark ? Color.black.opacity(0.1)
            : Color(nsColor: SpaceCreationColorMath.darkened(NSColor(palette.maxContrast), by: 0.1)).opacity(0.9)
        // Label: dark → foregroundPrimary, light → white; system 13 medium.
        let label = dark ? palette.foregroundPrimary : Color.white
        return ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(fill)
                .shadow(color: shadow, radius: 0, x: 0, y: 2)
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(label)
        }
        .frame(height: 36)
        .frame(maxWidth: .infinity)
        .scaleEffect(configuration.isPressed ? 0.98 : 1, anchor: .center)
        .animation(.spring(response: 0.15, dampingFraction: 0.95, blendDuration: 0), value: configuration.isPressed)
        .opacity(isEnabled ? 1 : 0.4)
    }
}

struct SpaceCreationCancelButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SpaceCreationCancelButtonBody(configuration: configuration)
    }
}

private struct SpaceCreationCancelButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundColor((colorScheme == .dark ? Color.white : .black).opacity(isHovered ? 0.8 : 0.6))
            .frame(height: 20)
            .scaleEffect(configuration.isPressed ? 0.98 : 1, anchor: .center)
            .onHover { isHovered = $0 }
    }
}

/// A 36pt RoundedRectangle(6) field with an 18pt icon well. Its focus token is
/// set to a fresh UUID string 0.3s after appearing and cleared on
/// disappearance; the text field turns a new token into first-responder
/// status.
struct SpaceCreationNameField: View {
    @Binding var title: String?
    @Binding var icon: SidebarCustomIcon?
    let width: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @State private var isIconHovered = false
    @State private var iconAnchor: NSView?
    @State private var focusToken: String?

    var body: some View {
        let dark = colorScheme == .dark
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(dark ? SpaceCreationAssets.grayA4(dark: true) : Color.white.opacity(0.6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .inset(by: 0.5)
                        .stroke(Color.black.opacity(0.1), style: StrokeStyle(lineWidth: 1, miterLimit: 10))
                )
            HStack(alignment: .center) {
                iconWell(dark: dark)
                // Placeholder "Space name…", NSFont.systemFont(14, .medium) when wider than
                // 190 (else 12), truncating tail, one line, nil text color and an empty
                // command handler (Return/Escape belong to the hosting controller's key
                // monitor).
                SpaceCreationTextField(text: $title, placeholder: "Space name\u{2026}",
                                       font: NSFont.systemFont(ofSize: width > 190 ? 14 : 12, weight: .medium),
                                       focusToken: focusToken)
            }
            .padding(.horizontal, 8)
        }
        .frame(height: 36)
        .padding(.bottom, -2)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { focusToken = UUID().uuidString }
        }
        .onDisappear { focusToken = nil }
    }

    @ViewBuilder
    private func iconWell(dark: Bool) -> some View {
        Button {
            guard let iconAnchor else { return }
            // Arc presents CustomInfoPickerView from the icon's bounds with the
            // bottom edge (Edge raw value 2); Crack reuses its icon picker.
            SidebarIconPopover.shared.show(kind: .space, selection: icon, from: iconAnchor) { icon = $0 }
        } label: {
            Group {
                if let icon {
                    Color.clear
                        .frame(width: 18, height: 18)
                        .overlay(SidebarCustomIconView(icon: icon, size: 14))
                } else {
                    // Dashed well: RoundedRectangle(4) with GrayA3 only while
                    // hovered, an inset dashed stroke (1pt, dash [2]) and a
                    // 10pt bold SF "plus", both GrayA10.
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isIconHovered ? SpaceCreationAssets.grayA3(dark: dark) : Color.clear)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .inset(by: 0.5)
                                .stroke(style: StrokeStyle(lineWidth: 1, miterLimit: 10, dash: [2]))
                        )
                        .frame(width: 18, height: 18)
                        .overlay(Image(systemName: "plus").font(.system(size: 10, weight: .bold)))
                        .foregroundColor(SpaceCreationAssets.grayA10(dark: dark))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isIconHovered = $0 }
        .background(SidebarPopoverAnchor { iconAnchor = $0 })
        .contextMenu {
            if icon != nil { Button("Remove icon") { icon = nil } }
        }
        .accessibilityLabel("Change Space Icon")
    }
}

private struct SpaceCreationProfilePill: View {
    let name: String
    let width: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        let dark = colorScheme == .dark
        HStack(alignment: .center, spacing: 4) {
            Text(name).lineLimit(1).truncationMode(.tail)
            if width <= 190 { Spacer() }
            Image(systemName: "chevron.down")
        }
        .padding(.horizontal, 8)
        .font(.system(size: 11, weight: .semibold))
        .frame(height: 22)
        .background(Capsule(style: .continuous)
            .fill(isHovered ? SpaceCreationAssets.grayA7(dark: dark) : SpaceCreationAssets.grayA5(dark: dark)))
        .onHover { isHovered = $0 }
    }
}

/// The profile card. The whole card pops the profile NSMenu at the mouse
/// location (`popUpMenuPositioningItem:nil atLocation:mouseLocation inView:nil`).
struct SpaceCreationProfileCard: View {
    let profileName: String
    let width: CGFloat
    let menu: () -> NSMenu
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button {
            menu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        } label: {
            SpaceCreationCardBackground {
                if width > 190 {
                    HStack(alignment: .center, spacing: 0) {
                        if width > 227 {
                            Color.clear
                                .frame(width: 16)
                                .overlay(smiley)
                                .padding(.trailing, 8)
                        }
                        profileLabel.fixedSize().padding(.trailing, 8)
                        SpaceCreationProfilePill(name: profileName, width: width)
                        // The Spacer has minLength 4.
                        Spacer(minLength: 4)
                        info.padding(.trailing, 8)
                    }
                    .padding(.leading, width > 227 ? 16 : 8)
                    .frame(height: 36)
                    .frame(maxWidth: .infinity)
                } else {
                    VStack(alignment: .center, spacing: 4) {
                        HStack(alignment: .center, spacing: 4) { profileLabel; info }
                            .padding(.horizontal, 16)
                        SpaceCreationProfilePill(name: profileName, width: width)
                            .padding(.horizontal, 8)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 8)
                }
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
    }

    private var profileLabel: some View {
        Text("Profile").font(.system(size: 13, weight: .medium))
    }

    @ViewBuilder
    private var smiley: some View {
        if let image = SpaceCreationAssets.smiley {
            // Template, resizable, aspect-fit, frame(width: 10).
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 10)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(SpaceCreationAssets.grayA10(dark: colorScheme == .dark))
        }
    }

    private var info: some View {
        Image(systemName: "info.circle")
            .font(.system(size: 12, weight: .semibold))
            .opacity(0.8)
            .arcTooltip("You can use a Profile to give\nthis Space its own logins,\nhistory, and browsing data.")
    }
}

/// The theme card: the popover anchors to the card bounds with the trailing
/// arrow edge and the card keeps its hovered appearance while the picker is
/// shown.
struct SpaceCreationThemeCard<Picker: View>: View {
    let width: CGFloat
    @ViewBuilder let picker: () -> Picker
    @Environment(\.colorScheme) private var colorScheme
    @State private var showThemePicker = false

    var body: some View {
        Button { showThemePicker = true } label: {
            SpaceCreationCardBackground(forceHoveredAppearance: showThemePicker) {
                HStack(alignment: .center) {
                    if width > 227 {
                        Image(systemName: "paintbrush.pointed.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(SpaceCreationAssets.grayA10(dark: colorScheme == .dark))
                    }
                    Text("Choose a Theme")
                        .font(.system(size: 13, weight: .medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.trailing, 12)
                .padding(.leading, width > 227 ? 16 : 8)
                .frame(height: 36)
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
        .popover(isPresented: $showThemePicker, attachmentAnchor: .rect(.bounds), arrowEdge: .trailing) {
            picker()
        }
    }
}
