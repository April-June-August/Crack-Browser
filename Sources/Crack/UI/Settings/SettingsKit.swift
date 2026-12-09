import AppKit
import SwiftUI

/// Arc's settings presentation primitives. Crack's settings and groups
/// remain its own.
enum SettingsMetrics {
    static let paneWidth: CGFloat = 684
    static let paneHeight: CGFloat = 562
    static let paneInset: CGFloat = 64
    static let paneTop: CGFloat = 20
    static let cardCorner: CGFloat = 6
    static let cardRowInset: CGFloat = 10
    static let dividerInset: CGFloat = 8
    static let profileListWidth: CGFloat = 205
}

/// PreferencesPaneContainer: a vertical ScrollView, with a 562 pt viewport.
struct SettingsPaneContainer<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView(.vertical) { content }
            .frame(width: SettingsMetrics.paneWidth, height: SettingsMetrics.paneHeight)
    }
}

/// PreferencesPaneSectionBackground: centered 2 pt stroke, clipped to the same
/// continuous shape, over quinaryLabelColor at 30%. This leaves a 1 pt inner edge.
struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity)
            .overlay(shape.stroke(Color(nsColor: .separatorColor), lineWidth: 2))
            .clipShape(shape)
            .background(shape.fill(Color(nsColor: .quinaryLabel).opacity(0.3)))
    }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: SettingsMetrics.cardCorner, style: .continuous)
    }
}

struct SettingsCardRow<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing
    var body: some View {
        HStack {
            leading.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            trailing
        }
        .padding(SettingsMetrics.cardRowInset)
    }
}

struct SettingsCardDivider: View {
    var body: some View { Divider().padding(.horizontal, SettingsMetrics.dividerInset) }
}

struct SettingsHeader: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.leading, SettingsMetrics.cardRowInset)
    }
}

struct SettingsFootnote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct SettingsCardPane<Content: View>: View {
    var spacing: CGFloat? = nil
    @ViewBuilder let content: Content
    var body: some View {
        SettingsPaneContainer {
            VStack(alignment: .leading, spacing: spacing) { content }
                .font(.system(size: 13))
                .padding(.horizontal, SettingsMetrics.paneInset)
                .padding(.vertical, SettingsMetrics.paneTop)
                .frame(width: SettingsMetrics.paneWidth, alignment: .leading)
        }
    }
}

/// QuittingPreference and AutoUpdatePreferences use SwitchToggleStyle + mini.
struct SettingsSwitch: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        Toggle(isOn: $isOn) {
            // The label itself expands, not the enclosing Toggle.
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
        }.focusable(false)
            .toggleStyle(.switch)
            .controlSize(.mini)
    }
}

/// Retains Arc's column geometry. The list also fills the remaining viewport
/// when Crack's shorter details would otherwise shrink it. Measure the
/// introduction so wrapping never pushes the list footer offscreen.
struct SettingsProfilesLayout: Layout {
    private func measurements(width: CGFloat, subviews: Subviews) -> (intro: CGFloat, details: CGSize, columns: CGFloat) {
        let intro = subviews[0].sizeThatFits(.init(width: width, height: nil)).height
        let details = subviews[2].sizeThatFits(.init(width: width - SettingsMetrics.profileListWidth - 10, height: nil))
        let remaining = SettingsMetrics.paneHeight - 2 * SettingsMetrics.paneTop - intro - 20
        return (intro, details, max(remaining, details.height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let width = proposal.width ?? SettingsMetrics.paneWidth - 2 * SettingsMetrics.paneInset
        let measured = measurements(width: width, subviews: subviews)
        return CGSize(width: width, height: measured.intro + 20 + measured.columns)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let measured = measurements(width: bounds.width, subviews: subviews)
        subviews[0].place(at: bounds.origin, proposal: .init(width: bounds.width, height: measured.intro))
        let top = bounds.minY + measured.intro + 20
        subviews[1].place(at: CGPoint(x: bounds.minX, y: top),
                          proposal: .init(width: SettingsMetrics.profileListWidth, height: measured.columns))
        subviews[2].place(at: CGPoint(x: bounds.minX + SettingsMetrics.profileListWidth + 10, y: top),
                          proposal: .init(measured.details))
    }
}

/// PreferencesFeature.NSButtonRepresentable constructs buttonWithTitle:target:action:.
struct SettingsButton: NSViewRepresentable {
    let title: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }
    func makeCoordinator() -> Coordinator { Coordinator(action) }
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.invoke))
        button.refusesFirstResponder = true
        button.focusRingType = .none
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }
    func updateNSView(_ button: NSButton, context: Context) {
        button.title = title
        button.setAccessibilityLabel(title)
        button.isEnabled = isEnabled
        context.coordinator.action = action
    }
    final class Coordinator: NSObject {
        var action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func invoke() { action() }
    }
}
