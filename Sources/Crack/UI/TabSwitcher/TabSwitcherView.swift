import AppKit
import SwiftUI

/// Presentation values mirror ModalItemSwitcher.State.Item. Browser ownership and
/// asynchronous snapshot requests remain in the window coordinator.
struct TabSwitcherItem: Identifiable {
    struct Component: Identifiable {
        let id: UUID
        var title: String?
        var icon: NSImage?
        var snapshot: NSImage?
        var templateTitle: String? = nil
        var captureIndicator: MediaCaptureIndicator? = nil
    }

    struct CustomInfo {
        var icon: NSImage?
        var title: String
    }

    struct Overlay {
        var icon: NSImage?
        var snapshot: NSImage?
    }

    let id: UUID
    var components: [Component]
    var customInfo: CustomInfo? = nil
    var overlay: Overlay? = nil
    var isVertical = false
    var isHidden = false
}

/// Arc's tab switcher layout.
enum TabSwitcherLayout {
    static let contentHeight: CGFloat = 190
    static let contentPadding: CGFloat = 16
    static let itemPadding: CGFloat = 12
    static let itemAspectRatio: CGFloat = 1.15
    static let itemHeight = contentHeight - contentPadding * 2
    static let itemWidth = itemHeight * itemAspectRatio
    static let outerRadius: CGFloat = 24
    static let focusRadius: CGFloat = 8
    static let previewRadius: CGFloat = 6
    static let shadowRadius: CGFloat = 48
    static let shadowInsets = NSEdgeInsets(top: 120, left: 144, bottom: 168, right: 144)
    static let spring = Animation.spring(response: 0.15, dampingFraction: 0.95, blendDuration: 0)

    static func viewportItemCount(_ items: [TabSwitcherItem]) -> Int {
        // The root subtracts the last measured item width only when that last
        // item is hidden. Hidden interior items keep their layout width.
        items.count - (items.last?.isHidden == true ? 1 : 0)
    }

    static func contentSize(itemCount: Int) -> NSSize {
        NSSize(width: CGFloat(max(0, itemCount)) * itemWidth + contentPadding * 2,
               height: contentHeight)
    }

    static func panelSize(itemCount: Int, viewportWidth: CGFloat? = nil) -> NSSize {
        let content = contentSize(itemCount: itemCount)
        return NSSize(width: (viewportWidth ?? content.width) + shadowInsets.left + shadowInsets.right,
                      height: content.height + shadowInsets.top + shadowInsets.bottom)
    }
}

struct TabSwitcherView: View {
    let items: [TabSwitcherItem]
    let focusedItemID: UUID?
    let palette: SpacePalette
    var viewportWidth: CGFloat? = nil
    let onHover: (UUID) -> Void
    let onClick: (UUID) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var coordinateSpace
    @State private var itemRects: [UUID: CGRect] = [:]

    private var visibleStripWidth: CGFloat {
        TabSwitcherLayout.contentSize(itemCount: TabSwitcherLayout.viewportItemCount(items)).width
    }

    private var width: CGFloat {
        viewportWidth ?? visibleStripWidth
    }

    private var focusColor: Color {
        palette.tabSwitcherFocus
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(items) { item in
                        // Keep the reserve mounted for promotion after a close,
                        // with no extra scrollable space beyond the visible strip.
                        let isReserve = item.isHidden && item.id == items.last?.id
                        TabSwitcherItemView(item: item, isFocused: item.id == focusedItemID,
                                            palette: palette)
                            .frame(width: TabSwitcherLayout.itemWidth,
                                   height: TabSwitcherLayout.itemHeight)
                            .frame(width: isReserve ? 0 : TabSwitcherLayout.itemWidth, alignment: .leading)
                            .opacity(item.isHidden ? 0 : 1)
                            .animation(TabSwitcherLayout.spring, value: item.isHidden)
                            .background(GeometryReader { geometry in
                                Color.clear.preference(key: TabSwitcherItemRectsKey.self,
                                    value: [item.id: geometry.frame(in: .named(coordinateSpace))])
                            })
                            .contentShape(Rectangle())
                            .background(TabSwitcherMouseMovement {
                                if !item.isHidden && item.id != focusedItemID { onHover(item.id) }
                            })
                            .onTapGesture { if !item.isHidden { onClick(item.id) } }
                            .id(item.id)
                    }
                }
                .padding(TabSwitcherLayout.contentPadding)
                .coordinateSpace(name: coordinateSpace)
                .background(alignment: .leading) {
                    if let focusedItemID, let rect = itemRects[focusedItemID] {
                        RoundedRectangle(cornerRadius: TabSwitcherLayout.focusRadius, style: .continuous)
                            .fill(focusColor)
                            .frame(width: rect.width, height: rect.height)
                            .offset(x: rect.minX)
                    }
                }
                .onPreferenceChange(TabSwitcherItemRectsKey.self) { itemRects = $0 }
            }
            .onChange(of: focusedItemID) { _, id in
                if let id, width < visibleStripWidth {
                    withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
        .frame(width: width, height: TabSwitcherLayout.contentHeight, alignment: .leading)
        .background(TabSwitcherMaterial(isDark: colorScheme == .dark))
        .clipShape(RoundedRectangle(cornerRadius: TabSwitcherLayout.outerRadius, style: .continuous))
        .shadow(color: popoverShadow, radius: TabSwitcherLayout.shadowRadius, x: 0, y: -24)
        .padding(EdgeInsets(top: TabSwitcherLayout.shadowInsets.top,
                            leading: TabSwitcherLayout.shadowInsets.left,
                            bottom: TabSwitcherLayout.shadowInsets.bottom,
                            trailing: TabSwitcherLayout.shadowInsets.right))
    }

    private var popoverShadow: Color {
        // BaseAssets PopoverShadow, copied as numeric P3 color values from the
        // target Assets.car, not a dependency on the installed Arc bundle.
        Color(nsColor: NSColor(displayP3Red: 0.082, green: 0.11, blue: 0.196,
                               alpha: colorScheme == .dark ? 0.8 : 0.3))
    }
}

private struct TabSwitcherItemRectsKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] { [:] }
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Arc's MouseMoveModifier uses a native flipped background and actual
/// mouseMoved delivery. Entering or laying out the tracking area does not
/// highlight a card; mouseExited's nil position is ignored by the item view.
struct TabSwitcherMouseMovement: NSViewRepresentable {
    let onMove: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.isEnabled = isEnabled
        coordinator.onMove = onMove
        return coordinator
    }

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        context.coordinator.view = view
        view.addTrackingArea(NSTrackingArea(rect: .zero,
            options: NSTrackingArea.Options(rawValue: 0x6a3),
            owner: context.coordinator, userInfo: nil))
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        context.coordinator.view = view
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onMove = onMove
    }

    static func dismantleNSView(_ view: TrackingView, coordinator: Coordinator) {
        coordinator.view = nil
        for area in view.trackingAreas { view.removeTrackingArea(area) }
    }

    final class TrackingView: NSView {
        override var isFlipped: Bool { true }
    }

    final class Coordinator: NSResponder {
        weak var view: TrackingView?
        var isEnabled = true
        var onMove: (() -> Void)?

        override func mouseMoved(with event: NSEvent) {
            guard isEnabled, view != nil else { return }
            // Arc supplies local/unit positions; this item's callback only
            // tests their presence before sending the item's identity.
            onMove?()
        }

        override func mouseExited(with event: NSEvent) {}
    }
}

private struct TabSwitcherItemView: View {
    let item: TabSwitcherItem
    let isFocused: Bool
    let palette: SpacePalette
    @Environment(\.colorScheme) private var colorScheme

    private var ink: Color {
        colorScheme == .dark ? .white : Color.black.opacity(isFocused ? 1 : 0.7)
    }

    var body: some View {
        VStack(spacing: 12) {
            previews
                .background {
                    RoundedRectangle(cornerRadius: TabSwitcherLayout.previewRadius, style: .continuous)
                        .fill(Color(white: colorScheme == .dark ? 0.085 : 0.99))
                }
                .contentShape(RoundedRectangle(cornerRadius: TabSwitcherLayout.previewRadius, style: .continuous))
                .shadow(color: .black.opacity(0.06), radius: 2, x: 0, y: 2)
                .shadow(color: .black.opacity(0.2), radius: 9, x: 0, y: 2)
            titleRow
        }
        .padding(TabSwitcherLayout.itemPadding)
        .animation(TabSwitcherLayout.spring, value: item.components.count)
    }

    private var previews: some View {
        ZStack {
            Group {
                if item.isVertical {
                    VStack(spacing: 4) { ForEach(item.components) { componentPreview($0) } }
                } else {
                    HStack(spacing: 4) { ForEach(item.components) { componentPreview($0) } }
                }
            }
            .padding(item.components.count > 1 || item.components.first?.templateTitle != nil ? 4 : 0)
            if let overlay = item.overlay {
                Color.black.opacity(0.5)
                overlayPreview(overlay)
                    .padding(12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func componentPreview(_ component: TabSwitcherItem.Component) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let title = component.templateTitle {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(palette.maxContrast.opacity(0.05))
                        .overlay {
                            Text(title).font(.system(size: 15, weight: .semibold))
                                .lineLimit(2).multilineTextAlignment(.center)
                                .foregroundStyle(palette.maxContrast)
                                .padding(8)
                        }
                } else if let snapshot = component.snapshot {
                    GeometryReader { geometry in
                        Image(nsImage: snapshot).interpolation(.high).antialiased(true)
                            .resizable().aspectRatio(contentMode: .fill)
                            .frame(width: geometry.size.width, alignment: .topLeading)
                    }
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .clipShape(RoundedRectangle(cornerRadius: componentCornerRadius, style: .continuous))
        .overlay(alignment: .topLeading) {
            if let indicator = component.captureIndicator {
                TabSwitcherRecordingIndicator(indicator: indicator)
                    .offset(x: -6, y: -6)
            }
        }
    }

    private var componentCornerRadius: CGFloat {
        item.components.count > 1 || item.components.first?.templateTitle != nil ? 4 : 6
    }

    private func overlayPreview(_ overlay: TabSwitcherItem.Overlay) -> some View {
        Group {
            if let snapshot = overlay.snapshot {
                Image(nsImage: snapshot).resizable().aspectRatio(contentMode: .fit)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: colorScheme == .dark ? 0.085 : 0.99))
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 2, x: 0, y: 0.5)
    }

    @ViewBuilder
    private var titleRow: some View {
        if let info = item.customInfo {
            label(icon: info.icon, title: info.title).padding(.horizontal, 2)
        } else if item.components.count == 1, let component = item.components.first {
            label(icon: component.icon, title: component.title).padding(.horizontal, 2)
        } else {
            HStack(spacing: 4) {
                ForEach(item.components) { component in
                    iconView(icon: component.icon, title: component.title)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func label(icon: NSImage?, title: String?) -> some View {
        HStack(spacing: 8) {
            iconView(icon: icon, title: title)
            if let title {
                Text(title).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ink).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func iconView(icon: NSImage?, title: String?) -> some View {
        if let icon {
            Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit)
                .frame(width: 16, height: 16)
        } else {
            Text(title.map { String($0.prefix(1)) } ?? "")
                .font(.system(size: 10, weight: .bold))
                .frame(minWidth: 16, minHeight: 16)
                .background(palette.cutout,
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
    }
}

private struct TabSwitcherRecordingIndicator: View {
    /// Orange for the microphone, green for the camera (see MediaCaptureState).
    let indicator: MediaCaptureIndicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animate = false

    var body: some View {
        Circle().fill(.white)
            .overlay {
                Circle().fill(Color(nsColor: indicator.nsColor))
                    .frame(width: 14, height: 14)
                    .opacity(animate ? 0.4 : 1)
            }
            .shadow(color: .black.opacity(0.15), radius: 1, x: 0, y: 1)
            .frame(width: 20, height: 20)
            .onAppear {
                if !reduceMotion {
                    withAnimation(.easeInOut.speed(0.5).repeatForever(autoreverses: true)) {
                        animate = true
                    }
                }
            }
    }
}

private struct TabSwitcherMaterial: NSViewRepresentable {
    let isDark: Bool

    func makeNSView(context: Context) -> BackgroundView {
        let view = BackgroundView()
        view.configure(isDark: isDark)
        return view
    }

    func updateNSView(_ view: BackgroundView, context: Context) {
        view.configure(isDark: isDark)
    }

    /// A popover background. Keep the native material, wash and the two
    /// independent decorative borders.
    final class BackgroundView: NSView {
        let effect = NSVisualEffectView()
        let wash = NSView()
        let outerBorder = NSView()
        let innerBorder = NSView()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            effect.material = .popover
            effect.state = .followsWindowActiveState
            effect.blendingMode = .withinWindow
            effect.isEmphasized = false
            addSubview(effect)
            for decoration in [wash, outerBorder, innerBorder] {
                decoration.wantsLayer = true
                decoration.layer?.cornerCurve = .continuous
                addSubview(decoration)
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override var isFlipped: Bool { true }

        func configure(isDark: Bool) {
            appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            wash.layer?.backgroundColor = NSColor(white: isDark ? 0.065 : 1, alpha: 0.7).cgColor
            outerBorder.layer?.borderColor = NSColor.black.withAlphaComponent(isDark ? 0.9 : 0.34).cgColor
            innerBorder.layer?.borderColor = isDark
                ? NSColor.white.withAlphaComponent(0.23).cgColor : NSColor.clear.cgColor
            CATransaction.commit()
            needsLayout = true
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            needsLayout = true
        }

        override func layout() {
            super.layout()
            let pixel = 1 / (window?.backingScaleFactor ?? 1)
            effect.frame = bounds
            effect.wantsLayer = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            effect.layer?.cornerRadius = TabSwitcherLayout.outerRadius
            effect.layer?.cornerCurve = .continuous
            effect.layer?.masksToBounds = true
            wash.frame = bounds
            wash.layer?.cornerRadius = TabSwitcherLayout.outerRadius
            outerBorder.frame = bounds
            outerBorder.layer?.cornerRadius = TabSwitcherLayout.outerRadius
            outerBorder.layer?.borderWidth = pixel
            innerBorder.frame = bounds.insetBy(dx: pixel, dy: pixel)
            innerBorder.layer?.cornerRadius = TabSwitcherLayout.outerRadius - pixel
            innerBorder.layer?.borderWidth = 1
            CATransaction.commit()
        }
    }
}
