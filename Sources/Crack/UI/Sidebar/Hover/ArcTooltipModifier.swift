import SwiftUI

extension View {
    func arcTooltip(_ title: String, anchor: SidebarTooltipAnchor = .bottomTrailing,
                    delay: TimeInterval = SidebarTooltipController.controlDelay,
                    requiresNoModifiers: Bool = false, allowsNonKeyWindow: Bool = false) -> some View {
        background {
            ArcTooltipAttachment(title: title, anchor: anchor, delay: delay,
                                 requiresNoModifiers: requiresNoModifiers, allowsNonKeyWindow: allowsNonKeyWindow)
                .accessibilityHidden(true)
        }
    }

    func arcTooltip(_ title: String, palette: SpacePalette, shortcut: Shortcut? = nil,
                    anchor: SidebarTooltipAnchor = .bottomTrailing) -> some View {
        arcTooltip(title.isEmpty ? nil : SidebarTooltipContent(title: title, palette: palette, shortcut: shortcut),
                   anchor: anchor)
    }

    func arcTooltip(_ content: SidebarTooltipContent?, anchor: SidebarTooltipAnchor = .bottomTrailing,
                    delay: TimeInterval = SidebarTooltipController.controlDelay) -> some View {
        background {
            ArcTooltipAttachment(content: content, anchor: anchor, delay: delay)
                .accessibilityHidden(true)
        }
    }
}

extension SidebarTooltipContent {
    init(title: String, subtitle: String? = nil, palette: SpacePalette,
         shortcut: Shortcut? = nil, profile: String? = nil) {
        self.init(title: title, subtitle: subtitle, foreground: NSColor(palette.textPrimary),
                  isDark: palette.isDark, background: NSColor(palette.tooltipBackground),
                  keys: shortcut?.tooltipKeys ?? [], profile: profile, theme: palette.arcTooltipTheme)
    }
}

private struct ArcTooltipAttachment: NSViewRepresentable {
    private var content: SidebarTooltipContent?
    private var title: String?
    let anchor: SidebarTooltipAnchor
    let delay: TimeInterval
    let requiresNoModifiers: Bool
    let allowsNonKeyWindow: Bool

    init(content: SidebarTooltipContent?, anchor: SidebarTooltipAnchor, delay: TimeInterval) {
        self.content = content
        self.anchor = anchor
        self.delay = delay
        requiresNoModifiers = false
        allowsNonKeyWindow = false
    }

    init(title: String, anchor: SidebarTooltipAnchor, delay: TimeInterval, requiresNoModifiers: Bool,
         allowsNonKeyWindow: Bool) {
        self.title = title.isEmpty ? nil : title
        self.anchor = anchor
        self.delay = delay
        self.requiresNoModifiers = requiresNoModifiers
        self.allowsNonKeyWindow = allowsNonKeyWindow
    }

    func makeNSView(context: Context) -> SidebarTooltipTrackingView { SidebarTooltipTrackingView() }

    func updateNSView(_ view: SidebarTooltipTrackingView, context: Context) {
        view.attachment = anchor
        view.delay = delay
        view.requiresNoModifiers = requiresNoModifiers
        view.allowsNonKeyWindow = allowsNonKeyWindow
        view.content = content
        view.unthemedTitle = title
    }

    static func dismantleNSView(_ view: SidebarTooltipTrackingView, coordinator: ()) { view.dismiss() }

    /// The tracking view follows its SwiftUI host and has no intrinsic content.
    /// Without an explicit finite size SwiftUI asks AppKit's fittingSize, which
    /// asserts `!isnan(minY)` when an attached sidebar download cell is
    /// dismissed.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SidebarTooltipTrackingView,
                      context: Context) -> CGSize? {
        let size = proposal.replacingUnspecifiedDimensions(by: .zero)
        return CGSize(width: size.width.isFinite ? max(0, size.width) : 0,
                      height: size.height.isFinite ? max(0, size.height) : 0)
    }
}
