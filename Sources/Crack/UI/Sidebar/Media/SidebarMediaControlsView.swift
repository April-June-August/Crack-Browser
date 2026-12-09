import AppKit
import SwiftUI

/// Arc's bottom media shelf. Browser/session lifetime is owned by the native
/// adapter; expansion, stacking and the volume drawer are transient UI state.
struct SidebarMediaControlsView: View {
    let palette: SpacePalette
    @Environment(SidebarUIState.self) private var ui
    @State private var expanded = false
    @State private var volumeExpanded: Set<UUID> = []
    @State private var delayedCollapse: Task<Void, Never>?
    @State private var pointerProbe = SidebarMediaPointerProbe.Reference()

    private let animation = Animation.spring(response: 0.25, dampingFraction: 0.9, blendDuration: 0)
    private var ids: [UUID] {
        ui.orderedVisibleMediaSessionIDs.filter { ui.mediaSessions[$0] != nil }
    }

    var body: some View {
        let layout = SidebarMediaControlsLayout.entries(ids: ids, expanded: expanded, volumeExpanded: volumeExpanded)
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                ForEach(layout) { entry in
                    if let session = ui.mediaSessions[entry.id] {
                        SidebarMiniPlayerView(session: session, palette: palette, expanded: expanded,
                            volumeExpanded: volumeExpanded.contains(entry.id),
                            toggleVolume: { toggleVolume(entry.id) },
                            send: { ui.onMediaSessionAction?(entry.id, $0) })
                            .frame(width: max(0, geometry.size.width - entry.widthOffset), height: entry.height)
                            .opacity(entry.opacity)
                            .offset(y: entry.yOffset)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: SidebarMediaControlsLayout.height(ids: ids, expanded: expanded, volumeExpanded: volumeExpanded))
        .animation(animation, value: expanded)
        .animation(animation, value: volumeExpanded)
        .animation(animation, value: ids)
        .background(SidebarMediaPointerProbe(reference: pointerProbe))
        .onHover(perform: hover)
        .onChange(of: ids) { _, remaining in
            volumeExpanded.formIntersection(remaining)
            if remaining.isEmpty { collapse(); return }
            // Arc's media controls live in their own hosting view, whose
            // height shrinks with the shelf; a pointer left outside then gets
            // the ordinary hover-off (immediate, or 2 s with an open volume
            // drawer). This shelf shares the sidebar's hosting view, so a
            // removal under a stationary pointer is re-evaluated explicitly.
            guard expanded else { return }
            let finalHeight = SidebarMediaControlsLayout.height(ids: remaining, expanded: true,
                                                                volumeExpanded: volumeExpanded)
            if pointerProbe.containsPointer(bottomAnchoredHeight: finalHeight) == false { hover(false) }
        }
        .onDisappear { delayedCollapse?.cancel() }
    }

    private func hover(_ inside: Bool) {
        delayedCollapse?.cancel()
        if inside {
            withAnimation(animation) { expanded = true }
        } else if volumeExpanded.isEmpty {
            collapse()
        } else {
            // Native counts open volume rows, sends hover booleans through a
            // 2-second main-queue debounce, and filters the hover-on values.
            delayedCollapse = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                collapse()
            }
        }
    }

    private func collapse() {
        delayedCollapse?.cancel()
        withAnimation(animation) {
            expanded = false
            // MiniPlayerView.onChange(isExpanded) closes each open drawer.
            volumeExpanded.removeAll()
        }
    }

    private func toggleVolume(_ id: UUID) {
        withAnimation(animation) {
            if !volumeExpanded.insert(id).inserted { volumeExpanded.remove(id) }
        }
    }
}

private struct SidebarMiniPlayerView: View {
    let session: SidebarMediaSessionSnapshot
    let palette: SpacePalette
    let expanded: Bool
    let volumeExpanded: Bool
    let toggleVolume: () -> Void
    let send: (SidebarMediaSessionAction) -> Void
    @State private var screenAnchor = SidebarMediaScreenAnchor.Reference()

    private var recording: Bool {
        if case .recording = session.mediaType { return true }
        return false
    }
    private var foreground: Color {
        ManagedSpaceProfileControl.assetColor("PlaybackControlForeground", bundle: "ARC_MediaControlsFeature")
    }
    private var volumeSymbol: String {
        if session.isTabMuted { return "speaker.slash.fill" }
        if session.volume == 0 { return "speaker.fill" }
        if session.volume < 1.0 / 3.0 { return "speaker.wave.1.fill" }
        if session.volume < 2.0 / 3.0 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    var body: some View {
        GeometryReader { geometry in
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.backgroundExtra)
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.isDark ? Color.white.opacity(0.1) : .clear, lineWidth: 0.5)
                }
                .overlay(alignment: volumeExpanded ? .center : .bottom) {
                    controls(width: geometry.size.width)
                        .padding(.horizontal, 10)
                        .frame(height: 33)
                }
                .overlay(alignment: .topLeading) {
                    titleRow
                        .padding(.horizontal, 10)
                        .frame(height: 33)
                        .opacity(expanded ? 1 : 0)
                        .allowsHitTesting(expanded)
                        .accessibilityHidden(!expanded)
                }
                .overlay(alignment: .bottomLeading) {
                    Slider(value: Binding(get: { session.volume }, set: { send(.setVolume($0)) }), in: 0...1)
                        .tint(palette.maxContrast)
                        .disabled(session.isTabMuted)
                        .padding(.horizontal, 8)
                        .frame(height: 33)
                        .opacity(volumeExpanded ? 1 : 0)
                        .allowsHitTesting(volumeExpanded)
                        .accessibilityHidden(!volumeExpanded)
                }
                .shadow(color: Color.black.opacity(palette.isDark ? 0.2 : 0.08), radius: 4, x: 0, y: 0)
        }
        .foregroundStyle(foreground)
        .background(SidebarMediaScreenAnchor(reference: screenAnchor))
    }

    private var titleRow: some View {
        HStack {
            Spacer().frame(width: 4)
            Text(session.title)
                .font(.system(size: 13))
                .foregroundStyle(palette.controlForegroundPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if session.isBackToPictureInPictureEnabled {
                SidebarMediaButton(symbol: "pip", size: 12, label: "Open Picture in Picture", palette: palette) {
                    send(.backToPictureInPicture(screenAnchor.screenRect))
                }
            }
            SidebarMediaButton(symbol: "xmark", label: "Close Mini Player", palette: palette) { send(.close) }
        }
        .contentShape(Rectangle())
        .onTapGesture { send(.backToTab) }
        .arcTooltip("Back to Tab", palette: palette)
    }

    @ViewBuilder private func controls(width: CGFloat) -> some View {
        HStack {
            if width >= 160 || recording {
                SidebarMediaButton(label: "Back to Tab", palette: palette, action: { send(.backToTab) }) {
                    icon.frame(width: 16, height: 16)
                }
                controlsSpacer
            }
            if recording {
                SidebarMediaButton(symbol: session.isMicrophoneOn ? "mic.fill" : "mic.slash.fill",
                    label: "Toggle Microphone", palette: palette, enabled: session.canToggleMicrophone) { send(.toggleMicrophone) }
                Spacer().frame(maxWidth: 4)
                SidebarMediaButton(symbol: session.isCameraOn ? "video.fill" : "video.slash.fill",
                    label: "Toggle Camera", palette: palette, enabled: session.canToggleCamera) { send(.toggleCamera) }
                Spacer()
            } else {
                SidebarMediaButton(symbol: "backward.end.fill", label: "Previous Track", palette: palette,
                                   enabled: session.hasPreviousTrack) { send(.previousTrack) }
                controlsSpacer
                SidebarMediaButton(symbol: session.status == .suspended ? "play.fill" : "pause.fill",
                    label: session.status == .suspended ? "Play" : "Pause", palette: palette,
                    enabled: session.status != .inactive,
                    identifier: session.status == .active ? "mediaControlsPauseButton" : "mediaControlsPlayButton") {
                    send(.setPaused(session.status != .suspended))
                }
                controlsSpacer
                SidebarMediaButton(symbol: "forward.end.fill", label: "Next Track", palette: palette,
                                   enabled: session.hasNextTrack) { send(.nextTrack) }
                if width >= 126 {
                    controlsSpacer
                    SidebarMediaButton(symbol: volumeSymbol, label: "Adjust Tab Volume", palette: palette) {
                        if session.isTabMuted || NSApp.currentEvent?.modifierFlags.contains(.option) == true {
                            send(.toggleMuted)
                        } else {
                            toggleVolume()
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { send(.backToTab) }
    }

    @ViewBuilder private var icon: some View {
        if let image = session.icon {
            Image(nsImage: image).resizable()
                .renderingMode(session.iconTint == nil ? .original : .template)
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(session.iconTint.map { Color(nsColor: $0) } ?? foreground)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else {
            CrackIcon(name: "EmptyFavicon", size: 16)
        }
    }

    @ViewBuilder private var controlsSpacer: some View {
        if volumeExpanded { Spacer().frame(maxWidth: 34) }
        else { Spacer() }
    }
}

/// Reports whether the pointer is inside the media shelf's current frame.
private struct SidebarMediaPointerProbe: NSViewRepresentable {
    @MainActor final class Reference {
        weak var view: NSView?
        /// The shelf sits on the dock, so its bottom edge is fixed while its
        /// height animates; test against the final laid-out height.
        func containsPointer(bottomAnchoredHeight height: Double) -> Bool? {
            guard let view, let window = view.window else { return nil }
            let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let bottom = view.isFlipped ? view.bounds.maxY - CGFloat(height) : view.bounds.minY
            return CGRect(x: view.bounds.minX, y: bottom, width: view.bounds.width, height: CGFloat(height)).contains(point)
        }
    }
    final class ProbeView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func accessibilityIsIgnored() -> Bool { true }
    }
    let reference: Reference
    func makeNSView(context: Context) -> NSView {
        let view = ProbeView()
        reference.view = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) { reference.view = nsView }
}

/// Crack/AppKit transport for native MiniPlayerView's convertToScreen callback.
/// The rectangle belongs to the whole mini-player, not its PiP button.
private struct SidebarMediaScreenAnchor: NSViewRepresentable {
    @MainActor final class Reference {
        weak var view: NSView?
        var screenRect: CGRect? {
            guard let view, let window = view.window else {
                PictureInPictureDiagnostics.log("mini-screen-anchor missing-view-or-window")
                return nil
            }
            let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
            PictureInPictureDiagnostics.log("mini-screen-anchor bounds=\(view.bounds) screen=\(rect)")
            return rect
        }
    }
    final class AnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func accessibilityIsIgnored() -> Bool { true }
    }
    let reference: Reference
    func makeNSView(context: Context) -> NSView {
        let view = AnchorView()
        reference.view = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) { reference.view = nsView }
}

private struct SidebarMediaButton<Content: View>: View {
    let label: String
    let palette: SpacePalette
    var enabled = true
    var identifier = ""
    let action: () -> Void
    @ViewBuilder var content: () -> Content
    @State private var hovered = false

    var body: some View {
        Button(action: action) { content().frame(width: 24, height: 24).contentShape(Rectangle()) }
            .buttonStyle(SidebarMediaButtonStyle(hovered: hovered))
            .disabled(!enabled)
            .focusable(false)
            .onHover { hovered = $0 }
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
            .arcTooltip(label, palette: palette)
    }
}

private extension SidebarMediaButton where Content == AnyView {
    init(symbol: String, size: CGFloat = 14, label: String, palette: SpacePalette, enabled: Bool = true,
         identifier: String = "", action: @escaping () -> Void) {
        self.label = label
        self.palette = palette
        self.enabled = enabled
        self.identifier = identifier
        self.action = action
        self.content = { AnyView(Image(systemName: symbol).font(.system(size: size, weight: .medium)).frame(width: 16, height: 16)) }
    }
}

private struct SidebarMediaButtonStyle: ButtonStyle {
    let hovered: Bool
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(enabled ? 1 : 0.33).background {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(ManagedSpaceProfileControl.assetColor(configuration.isPressed ? "GrayA5" : "GrayA4", bundle: "ARCUI_ARCUI"))
                .opacity(configuration.isPressed || hovered ? 1 : 0)
        }
    }
}
