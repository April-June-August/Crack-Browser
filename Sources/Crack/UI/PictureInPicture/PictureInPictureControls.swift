import AppKit
import SwiftUI

/// The Picture in Picture panel never becomes key. AppKit must accept the first
/// click on its actual hit view, not only on the non-control video/drag parent view.
private final class PictureInPictureHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        PictureInPictureDiagnostics.log("pip-host-mouseDown location=\(event.locationInWindow) key=\(window?.isKeyWindow ?? false) count=\(event.clickCount)")
        super.mouseDown(with: event)
    }
}

/// Arc-style SwiftUI controls laid over the video in the Picture in Picture
/// panel. Only actual control rectangles intercept input; other points reach
/// the panel's drag and gestures.
@MainActor
final class PictureInPictureControlsView: NSView {
    private let model: PictureInPictureControlsModel
    private var controlRects: [String: CGRect] = [:]
    private var hoverState = PictureInPictureHoverState()
    private var idleToken = UUID()
    private var tracedFirstHit = false
    private lazy var hosting: NSHostingView<PictureInPictureControlsSurface> = {
        let view = PictureInPictureHostingView(rootView: PictureInPictureControlsSurface(model: model) { [weak self] in self?.controlRects = $0 })
        view.sizingOptions = []
        return view
    }()

    init(frame: NSRect, actionProvider: (@MainActor () -> PictureInPictureActions?)? = nil) {
        model = PictureInPictureControlsModel(actionProvider: actionProvider ?? { PictureInPictureChrome.shared.actions })
        super.init(frame: frame)
        model.onInteraction = { [weak self] in
            guard let self else { return }
            self.hoverState.expire()
            self.idleToken = UUID()
            self.updateVisibility()
        }
        addSubview(hosting)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        hosting.frame = bounds
        if let state = deferredInteractionState, bounds.width > 0, bounds.height > 0 {
            deferredInteractionState = nil
            model.publicationWidth = bounds.width
            model.interactionState = state
        }
    }

    func apply(_ state: PictureInPicturePlaybackSnapshot) { model.playback = state }

    /// Mounts the hosting tree at its genuine initial zero bounds, before the
    /// panel is given its first frame.
    func prepareInitialHosting() {
        needsLayout = true
        layoutSubtreeIfNeeded()
        hosting.needsLayout = true
        hosting.layoutSubtreeIfNeeded()
    }

    /// Every assignment publishes, including an unchanged value, and the overlay's
    /// callback re-samples the rendered width each time. Arc publishes after
    /// the window frame is set; a publication requested at zero width is
    /// delivered once layout has the presented size.
    func setInteractionState(_ state: PictureInPictureWindowInteraction) {
        guard bounds.width > 0, bounds.height > 0 else {
            deferredInteractionState = state
            return
        }
        deferredInteractionState = nil
        model.publicationWidth = bounds.width
        model.interactionState = state
    }
    private var deferredInteractionState: PictureInPictureWindowInteraction?

    /// Gesture arbitration uses the same visible control rectangles as
    /// actual hit testing; a pan must never steal a button or scrub gesture.
    func containsInteractiveControl(at pointInSelf: CGPoint) -> Bool {
        model.visible && controlRects.values.contains { $0.contains(pointInSelf) }
    }

    /// The physical host inverse has already produced SwiftUI's flipped local
    /// point. NSView.convert does not include CALayer's perspective transform.
    func hitTestInLocalCoordinates(_ local: CGPoint) -> NSView? {
        guard containsInteractiveControl(at: local) else { return nil }
        let hit = hosting.hitTest(local)
        if !tracedFirstHit || NSApp.currentEvent?.type == .leftMouseDown {
            PictureInPictureDiagnostics.log("pip-hit projected=true local=\(local) visible=\(model.visible) rects=\(controlRects) hit=\(hit.map { String(describing: type(of: $0)) } ?? "nil")")
            tracedFirstHit = true
        }
        return hit
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let matches = controlRects.filter { $0.value.contains(local) }.map(\.key).sorted()
        let hit = model.visible && !matches.isEmpty ? hosting.hitTest(local) : nil
        if !tracedFirstHit || NSApp.currentEvent?.type == .leftMouseDown {
            PictureInPictureDiagnostics.log("pip-hit super=\(point) local=\(local) visible=\(model.visible) matches=\(matches) rects=\(controlRects) hit=\(hit.map { String(describing: type(of: $0)) } ?? "nil") firstMouse=\(hit?.acceptsFirstMouse(for: NSApp.currentEvent) ?? false) key=\(window?.isKeyWindow ?? false)")
            tracedFirstHit = true
        }
        return hit
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hoverState.isInside = true; updateVisibility() }
    override func mouseExited(with event: NSEvent) { hoverState.isInside = false; updateVisibility() }
    override func mouseMoved(with event: NSEvent) {
        hoverState.move(deltaX: event.deltaX, deltaY: event.deltaY)
        updateVisibility()
        let token = UUID()
        idleToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.idleToken == token else { return }
            self.hoverState.expire()
            self.updateVisibility()
        }
    }
    private func updateVisibility() {
        let visible = hoverState.controlsVisible(leftMouseButtonOnly: NSEvent.pressedMouseButtons == 1)
        guard visible != model.visible else { return }
        withAnimation(.easeInOut(duration: 0.2)) { model.visible = visible }
    }
}

@MainActor
private final class PictureInPictureControlsModel: ObservableObject {
    let actionProvider: @MainActor () -> PictureInPictureActions?
    @Published var playback = PictureInPicturePlaybackSnapshot()
    @Published var visible = false
    @Published var interactionState = PictureInPictureWindowInteraction.settled
    /// AppKit width at the moment of a publication. SwiftUI's captured
    /// GeometryProxy can still hold the pre-resize size at that point.
    var publicationWidth: CGFloat?
    var onInteraction: (() -> Void)?
    init(actionProvider: @escaping @MainActor () -> PictureInPictureActions?) {
        self.actionProvider = actionProvider
    }
}

private struct PiPControlRectsKey: PreferenceKey {
    static var defaultValue: [String: CGRect] { [:] }
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
private extension View {
    func pipControlRect(_ name: String) -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key: PiPControlRectsKey.self,
                value: [name: proxy.frame(in: .named("PiPControls"))])
        })
    }
}

private struct PictureInPictureControlsSurface: View {
    @ObservedObject var model: PictureInPictureControlsModel
    @State private var scrubMultiplier: Int?
    @State private var renderedSize = PictureInPictureRenderedSizeState()
    var onRects: ([String: CGRect]) -> Void
    private var state: PictureInPicturePlaybackSnapshot { model.playback }
    private var actions: PictureInPictureActions? { model.actionProvider() }

    var body: some View {
        GeometryReader { geometry in
            let size = renderedSize.rendered(width: geometry.size.width)
            ZStack {
                Color.black.opacity(model.visible ? 0.33 : 0).allowsHitTesting(false)
                ZStack {
                    HStack {
                        Button { actions?.backToTab() } label: { EmptyView() }
                            .buttonStyle(PiPBackToTabStyle(size: size))
                            .arcTooltip("Back to Tab", allowsNonKeyWindow: true)
                            .accessibilityLabel("Back to Tab")
                            .pipControlRect("backToTab")
                        Spacer()
                    }
                    .padding(.leading, size.edgePadding)
                    .padding(.top, size.edgePadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                    // As in Arc, the three groups of the top row are laid out
                    // independently: the source is centered in the panel
                    // whatever the width of Minimize and Close, and they can
                    // overlap in a narrow panel.
                    if let origin = state.originHost {
                        HStack {
                            Spacer()
                            Text(origin).frame(height: 26)
                                .onTapGesture { actions?.backToTab() }
                                .accessibilityAddTraits(.isButton)
                                .pipControlRect("origin")
                            Spacer()
                        }
                        .padding(.horizontal, size.edgePadding)
                        .padding(.top, size.edgePadding)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }

                    if state.closeEnabled {
                        HStack {
                            Spacer()
                            HStack(spacing: 8) {
                            if state.minimizeEnabled {
                                Button { actions?.minimize?() } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "minus")
                                        if size.closeShowsTitle { Text("Minimize").kerning(0.1) }
                                    }
                                }
                                .buttonStyle(PiPPillStyle(horizontalPadding: size.pillHorizontalPadding))
                                .arcTooltip("Minimize", allowsNonKeyWindow: true)
                                .accessibilityLabel("Minimize")
                                .pipControlRect("minimize")
                            }
                            Button { actions?.close() } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "xmark")
                                    if size.closeShowsTitle { Text("Close").kerning(0.1) }
                                }
                            }
                            .buttonStyle(PiPPillStyle(horizontalPadding: size.pillHorizontalPadding))
                            .arcTooltip("Close", allowsNonKeyWindow: true)
                            .pipControlRect("close")
                            }
                        }
                        .padding(size.edgePadding)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }

                    if state.showPlaybackControls {
                        HStack(spacing: 0) {
                            if state.skipEnabled {
                                if size != .tiny {
                                    skipButton(forward: false, size: size)
                                }
                            } else if state.showPreviousButton {
                                trackButton(forward: false, size: size)
                            }
                            if state.playPauseEnabled {
                                Button {
                                    let currentActions = actions
                                    PictureInPictureDiagnostics.log("pip-control-action name=togglePlayback providerAvailable=\(currentActions != nil)")
                                    currentActions?.togglePlayback()
                                } label: { EmptyView() }
                                    .buttonStyle(PiPPlayPauseStyle(playing: state.isPlaying, size: size))
                                    .arcTooltip(state.isPlaying ? "Pause" : "Play", allowsNonKeyWindow: true)
                                    .accessibilityLabel(state.isPlaying ? "Pause" : "Play")
                                    .pipControlRect("playPause")
                            }
                            if state.skipEnabled {
                                if size != .tiny {
                                    skipButton(forward: true, size: size)
                                }
                            } else if state.showNextButton {
                                trackButton(forward: true, size: size)
                            }
                        }
                        .opacity(scrubMultiplier == nil ? 1 : 0)
                        .allowsHitTesting(scrubMultiplier == nil)
                        if let multiplier = scrubMultiplier {
                            Text(multiplier < 2 ? "Drag upwards to seek precisely" : "Seeking at \(multiplier)× precision")
                                .font(.system(.headline))
                                .transition(.opacity)
                                .allowsHitTesting(false)
                        }
                    }

                    if state.showPlaybackControls, state.seekEnabled {
                        HStack(spacing: 0) {
                            Spacer()
                            PiPBasicScrubber(state: state, multiplier: $scrubMultiplier,
                                actionProvider: model.actionProvider)
                                .padding(.bottom, size == .tiny ? 4 : 8)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    } else if state.showMeetingControls {
                        HStack(spacing: 0) {
                            Spacer(minLength: 0)
                            if state.hangUpEnabled {
                                Button { actions?.hangUp?() } label: { Image(systemName: "phone.down.fill") }
                                    .arcTooltip("Hang up", allowsNonKeyWindow: true).accessibilityLabel("Hang up").pipControlRect("hangUp")
                            }
                            if state.microphoneEnabled {
                                Button { actions?.toggleMicrophone?() } label: {
                                    Image(systemName: state.microphoneOn ? "mic.fill" : "mic.slash.fill")
                                }
                                .accessibilityLabel(state.microphoneOn ? "Turn Microphone Off" : "Turn Microphone On")
                                .pipControlRect("microphone")
                            }
                            if state.cameraEnabled {
                                Button { actions?.toggleCamera?() } label: {
                                    Image(systemName: state.cameraOn ? "video.fill" : "video.slash.fill")
                                }
                                .accessibilityLabel(state.cameraOn ? "Turn Camera Off" : "Turn Camera On")
                                .pipControlRect("camera")
                            }
                            Spacer(minLength: 0)
                        }
                        .buttonStyle(PiPCornerStyle(size: size, padding: size.edgePadding))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                }
                .animation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.3), value: scrubMultiplier != nil)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.2), radius: 10, x: 0, y: 0)
                .opacity(model.visible ? 1 : 0)
            }
            .coordinateSpace(name: "PiPControls")
            .onPreferenceChange(PiPControlRectsKey.self, perform: onRects)
            .onReceive(model.$interactionState) { incoming in
                // Arc's interaction subscription ignores the incoming enum,
                // samples width and resets movement. No resize/onChange cache
                // invalidation.
                renderedSize.interactionPublished(width: model.publicationWidth ?? geometry.size.width)
                PictureInPictureDiagnostics.log("pip-size-publication incoming=\(incoming.rawValue) storedBeforeSet=\(model.interactionState.rawValue) width=\(model.publicationWidth ?? geometry.size.width) class=\(renderedSize.cached?.rawValue ?? -1)")
                model.onInteraction?()
            }
        }
    }

    private func skipButton(forward: Bool, size: PictureInPictureSizeClass) -> some View {
        Button { actions?.skip(forward ? 15 : -15) } label: { EmptyView() }
            .buttonStyle(PiPSkipStyle(forward: forward, size: size))
            .arcTooltip(forward ? "Skip ahead 15 seconds" : "Skip back 15 seconds", allowsNonKeyWindow: true)
            .accessibilityLabel(forward ? "Skip ahead 15 seconds" : "Skip back 15 seconds")
            .pipControlRect(forward ? "skipAhead" : "skipBack")
    }
    private func trackButton(forward: Bool, size: PictureInPictureSizeClass) -> some View {
        Button { if forward { actions?.next?() } else { actions?.previous?() } } label: { EmptyView() }
            .buttonStyle(PiPTrackStyle(forward: forward, size: size))
            .arcTooltip(forward ? "Next Track" : "Previous Track", allowsNonKeyWindow: true)
            .accessibilityLabel(forward ? "Next Track" : "Previous Track")
            .pipControlRect(forward ? "next" : "previous")
    }
}

private struct PiPPlayPauseStyle: ButtonStyle {
    let playing: Bool
    let size: PictureInPictureSizeClass
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        let scale: CGFloat = configuration.isPressed ? 0.8 : (hovered ? 1.05 : 1)
        ZStack {
            Image(systemName: "pause")
                .scaleEffect(playing ? scale : 0.4).opacity(playing ? 1 : 0)
                .animation(.spring(response: 0.25, dampingFraction: 0.7, blendDuration: 0), value: playing ? scale : 0.4)
            Image(systemName: "play.fill")
                .scaleEffect(playing ? 0.4 : scale).opacity(playing ? 0 : 1)
                .animation(.spring(response: 0.25, dampingFraction: 0.7, blendDuration: 0), value: playing ? 0.4 : scale)
        }
        .font(.system(size: size.playSize, weight: .bold))
        .frame(width: size.playSize, height: size.playSize)
        .padding(.horizontal, size.playHorizontalPadding)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .highPriorityGesture(DragGesture(minimumDistance: 10), including: .all)
    }
}

private enum PiPAssets {
    static let bundle = Bundle.main.resourceURL
        .flatMap { Bundle(url: $0.appendingPathComponent("CrackAssets/ARC_PictureInPicture.bundle")) }
    static func image(_ name: String) -> NSImage? { bundle?.image(forResource: NSImage.Name(name)) }
}

private struct PiPSkipStyle: ButtonStyle {
    let forward: Bool
    let size: PictureInPictureSizeClass
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        ZStack {
            if let image = PiPAssets.image(forward ? "GoForward" : "GoBack") {
                Image(nsImage: image).resizable().rotationEffect(.degrees(configuration.isPressed ? (forward ? 45 : -45) : 0))
            }
            Text("15").font(.system(size: size.skipNumberSize, weight: .bold))
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.7, blendDuration: 0.1), value: configuration.isPressed)
        .frame(width: size.skipSize, height: size.skipSize)
        .padding(size.skipHorizontalPadding)
        .scaleEffect(hovered ? 1.075 : 1)
        .opacity(hovered ? 1 : 0.925)
        .animation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.3), value: hovered)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .highPriorityGesture(DragGesture(minimumDistance: 10), including: .all)
    }
}

private struct PiPTrackStyle: ButtonStyle {
    let forward: Bool
    let size: PictureInPictureSizeClass
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        let imageSize: CGFloat = [24, 28, 40, 40][size.rawValue]
        let horizontalPadding: CGFloat = [12, 12, 14, 20][size.rawValue]
        Image(systemName: forward ? "forward.end.fill" : "backward.end.fill")
            .resizable()
            .scaleEffect(configuration.isPressed ? 0.8 : 1, anchor: UnitPoint(x: forward ? 0.8 : 0.2, y: 0.5))
            .offset(x: configuration.isPressed ? (forward ? 1 : -1) * (size.rawValue < 2 ? 3 : 4) : 0)
            .animation(.spring(response: 0.25, dampingFraction: 0.7, blendDuration: 0.1), value: configuration.isPressed)
            .frame(width: imageSize, height: imageSize)
            .padding(.horizontal, horizontalPadding)
            .scaleEffect(hovered ? 1.075 : 1)
            .opacity(hovered ? 1 : 0.925)
            .animation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.3), value: hovered)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .highPriorityGesture(DragGesture(minimumDistance: 10), including: .all)
    }
}

private struct PiPPillStyle: ButtonStyle {
    let horizontalPadding: CGFloat
    @State private var hovered = false
    private let base = Color(.displayP3, red: 0.98, green: 0.984, blue: 1, opacity: 0.1)
    private let hover = Color(.displayP3, red: 0.98, green: 0.984, blue: 1, opacity: 0.15)
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, horizontalPadding)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(configuration.isPressed ? .white.opacity(0.15) : (hovered ? hover : base)))
            .opacity(configuration.isPressed ? 0.95 : 1)
            .animation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.3), value: hovered)
            .onHover { hovered = $0 }
    }
}

private struct PiPBackToTabStyle: ButtonStyle {
    let size: PictureInPictureSizeClass
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            let pose = PictureInPictureBackArrowPose(hovered: hovered)
            PiPAnimatedArrow(lengthScale: pose.lengthScale,
                headWidth: PictureInPictureBackArrowPose.headFraction,
                headHeight: PictureInPictureBackArrowPose.headFraction)
                .stroke(style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .miter))
                .frame(width: PictureInPictureBackArrowPose.frameSize, height: PictureInPictureBackArrowPose.frameSize)
                .offset(pose.offset)
                .rotationEffect(.radians(PictureInPictureBackArrowPose.rotationRadians))
            if size.backShowsTitle { Text("Back to Tab").kerning(0.1) }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, size.backHorizontalPadding)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(background(pressed: configuration.isPressed)))
        .opacity(configuration.isPressed ? 0.95 : 1)
        .animation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.3), value: hovered)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .highPriorityGesture(DragGesture(minimumDistance: 10), including: .all)
    }
    private func background(pressed: Bool) -> Color {
        if pressed { return .white.opacity(0.15) }
        return Color(.displayP3, red: 0.98, green: 0.984, blue: 1, opacity: hovered ? 0.15 : 0.1)
    }
}

private struct PiPAnimatedArrow: Shape {
    var lengthScale: CGFloat
    var headWidth: CGFloat
    var headHeight: CGFloat
    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(lengthScale, AnimatablePair(headWidth, headHeight)) }
        set { lengthScale = newValue.first; headWidth = newValue.second.first; headHeight = newValue.second.second }
    }
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.maxY * lengthScale))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
            path.move(to: CGPoint(x: rect.midX - headWidth * rect.width, y: rect.minY + headHeight * rect.width))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX + headWidth * rect.width, y: rect.minY + headHeight * rect.width))
        }
    }
}

private struct PiPCornerStyle: ButtonStyle {
    let size: PictureInPictureSizeClass
    let padding: CGFloat
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        let fontSize: CGFloat = size == .tiny ? 16 : 18
        ZStack {
            Color.clear.frame(width: fontSize + padding * 2, height: fontSize + padding * 2)
                .contentShape(Rectangle())
            configuration.label
                .foregroundStyle(.white)
                .font(.system(size: fontSize, weight: .bold))
                .opacity(configuration.isPressed ? 0.7 : (hovered ? 1 : 0.925))
        }
        .scaleEffect(hovered ? 1.1 : 1)
        .animation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.3), value: hovered)
        .onHover { hovered = $0 }
        .highPriorityGesture(DragGesture(minimumDistance: 1), including: .all)
    }
}

private struct PiPBasicScrubber: View {
    let state: PictureInPicturePlaybackSnapshot
    @Binding var multiplier: Int?
    let actionProvider: @MainActor () -> PictureInPictureActions?
    @State private var interaction = PictureInPictureScrubState()
    @State private var hovered = false
    @State private var localTime: Double?
    @State private var traceGestureActive = false
    @State private var traceUpdateCount = 0
    private var actions: PictureInPictureActions? { actionProvider() }

    var body: some View {
        GeometryReader { geometry in
            let height: CGFloat = hovered || interaction.drag != nil ? 10 : 5
            let time = interaction.currentTime(width: geometry.size.width, duration: state.duration)
                ?? localTime ?? state.playbackTime
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height / 2, style: .continuous).fill(.white.opacity(0.3))
                if let width = PictureInPictureScrubState.fillWidth(width: geometry.size.width,
                        duration: state.duration, time: time) {
                    RoundedRectangle(cornerRadius: height / 2, style: .continuous).fill(.white)
                        .frame(width: width)
                }
            }
            .frame(height: height)
            .animation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.2), value: height)
            .frame(height: 15)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    if PictureInPictureDiagnostics.enabled {
                        if !traceGestureActive { traceGestureActive = true; traceUpdateCount = 0 }
                        traceUpdateCount += 1
                    }
                    let update = interaction.update(location: value.location,
                        translation: value.translation, width: geometry.size.width,
                        duration: state.duration, isPlaying: state.isPlaying)
                    if traceUpdateCount <= 3 {
                        PictureInPictureDiagnostics.log("pip-scrub phase=\(traceUpdateCount == 1 ? "begin" : "update") count=\(traceUpdateCount) location=\(value.location) startLocation=\(value.startLocation) translation=\(value.translation) width=\(geometry.size.width) duration=\(state.duration) computedTime=\(String(describing: update?.time)) transportSeconds=\(String(describing: update.flatMap { PictureInPictureScrubState.transportTime($0.time) })) multiplier=\(String(describing: update?.multiplier)) providerAvailable=\(actions != nil)")
                    }
                    guard let update else { return }
                    if update.began { setPlaying(false, previous: state.isPlaying) }
                    multiplier = update.multiplier
                    localTime = update.time
                    if let seconds = PictureInPictureScrubState.transportTime(update.time) { actions?.seek?(seconds) }
                }
                .onEnded { value in
                    let computedTime = interaction.currentTime(width: geometry.size.width, duration: state.duration)
                    let resume = interaction.finish()
                    PictureInPictureDiagnostics.log("pip-scrub phase=end location=\(value.location) startLocation=\(value.startLocation) translation=\(value.translation) width=\(geometry.size.width) duration=\(state.duration) computedTime=\(String(describing: computedTime)) transportSeconds=\(String(describing: computedTime.flatMap { PictureInPictureScrubState.transportTime($0) })) resume=\(resume) providerAvailable=\(actions != nil)")
                    traceGestureActive = false
                    multiplier = nil
                    if resume { setPlaying(true, previous: false) }
                }, including: .all)
            .pipControlRect("scrubber")
        }
        .frame(height: 15)
        .onChange(of: state.playbackTime) { _, _ in
            if interaction.drag == nil { localTime = nil }
        }
    }
    private func setPlaying(_ playing: Bool, previous: Bool) {
        if let setPlayback = actions?.setPlayback { setPlayback(playing) }
        else if playing != previous { actions?.togglePlayback() }
    }
}
