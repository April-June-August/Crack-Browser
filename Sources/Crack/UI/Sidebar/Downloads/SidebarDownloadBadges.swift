import AppKit
import SwiftUI

/// The dock shows the recent activity stack independently of the Library's
/// persistent download history. The newest row sits closest to the button.
struct SidebarDownloadBadges: View {
    let items: [DownloadEntry]
    let center: DownloadCenter
    let palette: SpacePalette
    let sidebarSize: CGSize
    let homeHover: SidebarHomeHoverState
    let lastLibraryCloseDate: Date?
    @Binding var buttonYOffset: Double
    let showDownloads: () -> Void
    let maskChanged: (SidebarDownloadShelfMask) -> Void
    let trackingChanged: (SidebarHomeHoverTracking) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(SidebarUIState.self) private var ui
    /// HomeBadgingFeatureState.eligibleToExpand.
    @State private var eligible = false
    /// displayAsExpanded: eligible with at least one item.
    @State private var expanded = false
    @State private var visibleBadgeHovered = false
    @State private var previewVisible = false
    @State private var preview = LibraryDownloadPreview()
    @State private var compactBadgeID: UUID?
    @State private var renderedCompactBadgeID: UUID?
    @State private var compactOffset = CGSize.zero
    @State private var compactOpacity = 1.0
    @State private var compactExit = false

    private struct BadgeEvent: Equatable {
        let id: UUID
        let state: DownloadEntry.State
        let isFolderItem: Bool
    }

    private var badgeEvents: [BadgeEvent] {
        items.map { BadgeEvent(id: $0.id, state: $0.state, isFolderItem: $0.isFolderItem) }
    }

    private var compactEvent: BadgeEvent? { badgeEvents.first { $0.id == compactBadgeID } }

    static func recentEntries(_ center: DownloadCenter, spaces: [Space]) -> [DownloadEntry] {
        let profiles = Set(spaces.map(\.profileID))
        let browserEntries = center.entries.filter {
            profiles.contains($0.profileID) && ($0.state != .complete || $0.fileExists)
        }
        let browserPaths = Set(browserEntries.compactMap { $0.fileURL?.standardizedFileURL })
        let folderEntries = center.folderEntries.filter {
            guard let url = $0.fileURL?.standardizedFileURL else { return false }
            return !browserPaths.contains(url)
        }
        return Array((browserEntries + folderEntries).sorted { $0.startedAt > $1.startedAt }.prefix(4))
    }

    var body: some View {
        let width = max(40, min(sidebarSize.width, 1_000) - 16)
        let visibleCount = max(1, Int((sidebarSize.height - 40) / 56))
        let visible = Array(items.prefix(visibleCount).reversed())
        let mask = SidebarDownloadShelfMask(rows: expanded ? visible.count : 0,
                                            sidebarHeight: sidebarSize.height, availableRows: visible.count)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, item in
                badgeRow(item, width: width, reverseIndex: visible.count - index - 1)
            }
        }
        .offset(x: 4, y: -38)
        .background(DownloadPreviewAnchor(preview: preview))
        .onChange(of: mask, initial: true) { _, mask in maskChanged(mask) }
        .onChange(of: homeHover, initial: true) { updateEligibility() }
        .onChange(of: items.isEmpty) { updateDisplay() }
        .onChange(of: homeTracking, initial: true) { _, tracking in trackingChanged(tracking) }
        .onChange(of: badgeEvents, initial: true) { previous, current in
            updateCompactBadge(previous: previous, current: current)
            // Crack safety: a removed badge cannot report its hover ending.
            if visibleBadgeHovered, let id = renderedCompactBadgeID, !current.contains(where: { $0.id == id }) {
                visibleBadgeHovered = false
                updateEligibility()
            }
        }
        .task(id: compactEvent) {
            guard let event = compactEvent, event.state != .inProgress else { return }
            do {
                let longDisplay = event.state == .complete && !event.isFolderItem
                try await Task.sleep(for: .seconds(longDisplay ? 30 : 5))
            } catch { return }
            dismissCompactBadge(event.id)
        }
        .task(id: compactBadgeID) { await animateCompactBadge(compactBadgeID) }
        .onDisappear {
            preview.dismiss()
            buttonYOffset = 0
            maskChanged(SidebarDownloadShelfMask())
            trackingChanged(SidebarHomeHoverTracking())
        }
    }

    /// The Home button hover state and frame inputs. Crack mounts the shelf only
    /// where Arc allows it to expand.
    private var homeTracking: SidebarHomeHoverTracking {
        SidebarHomeHoverTracking(shouldTrackHomeButtonHover: true,
                                 shouldTrackFlyoutHover: eligible,
                                 shouldTrackDockRegionHover: eligible && !items.isEmpty,
                                 displayAsExpanded: expanded,
                                 visibleBadge: compactBadgeID != nil)
    }

    private var animation: Animation? {
        reduceMotion ? nil : .interactiveSpring(response: 0.15, dampingFraction: 0.86, blendDuration: 0.25)
    }

    private var insertion: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .scale(scale: 1.5).combined(with: .offset(y: -80)).combined(with: .opacity),
            removal: .opacity)
    }

    private func updateCompactBadge(previous: [BadgeEvent], current: [BadgeEvent]) {
        if let latest = current.first, let item = items.first,
           (previous == current && compactBadgeID == nil) || previous.first?.id != latest.id,
           Date().timeIntervalSince(item.startedAt) < 300 {
            compactBadgeID = latest.id
        } else if let id = compactBadgeID, !current.contains(where: { $0.id == id }) {
            dismissCompactBadge(id)
        }
    }

    private func dismissCompactBadge(_ id: UUID) {
        guard compactBadgeID == id else { return }
        compactBadgeID = items.first { $0.id != id && $0.state == .inProgress && !$0.isPaused }?.id
    }

    private func badgeRow(_ item: DownloadEntry, width: CGFloat, reverseIndex: Int) -> some View {
        let compact = !expanded && item.id == renderedCompactBadgeID
        let interactive = expanded || (compact && !compactExit && compactOpacity > 0)
        let size: CGFloat = item.state == .inProgress ? 24 : 40
        let compactScale = item.state == .complete || item.isFolderItem ? 0.55 : 0.8
        let verticalOffset: CGFloat = if expanded { 0 }
            else if compact { CGFloat(56 * reverseIndex + 30) + compactOffset.height }
            else { reverseIndex == 0 ? 20 : 56 }
        let delay = min(1, Double(reverseIndex) / 4) * 0.05
        let staggered = animation?.delay(delay)
        return row(item, expanded: !compact, interactive: interactive)
            .frame(width: compact ? size : width, height: compact ? size : 56)
            .background {
                // The cells sit above the pinned/tab rows. Those rows must not
                // keep hover or their 1.5 s tooltip underneath a cell.
                if interactive { SidebarHoverOccluder(coordinator: ui.rowHover) }
            }
            .onHover { hovered in
                // Only the visible badge cell reports, and only while the stack is
                // collapsed. Expanded cells lie inside the Home flyout region instead.
                guard item.id == renderedCompactBadgeID, !expanded else { return }
                let value = hovered && interactive
                guard visibleBadgeHovered != value else { return }
                visibleBadgeHovered = value
                updateEligibility()
            }
            .scaleEffect(compact ? (compactExit ? 0.2 : compactScale) : 1)
            .rotationEffect(.degrees(compact && compactExit ? -45 : 0))
            .frame(width: compact ? 40 : width, height: 56)
            .offset(x: compact ? 10 + compactOffset.width : 0, y: verticalOffset)
            .opacity(expanded ? 1 : compact ? compactOpacity : 0)
            .allowsHitTesting(interactive)
            .accessibilityHidden(!interactive)
            .animation(staggered, value: expanded)
            .transition(insertion.animation(staggered))
    }

    private func animateCompactBadge(_ id: UUID?) async {
        guard !reduceMotion else {
            renderedCompactBadgeID = id
            compactOffset = .zero
            compactOpacity = 1
            compactExit = false
            buttonYOffset = 0
            return
        }
        if let id {
            renderedCompactBadgeID = id
            compactOffset = CGSize(width: 0, height: -8)
            compactOpacity = 0
            compactExit = false
            buttonYOffset = 0
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(.timingCurve(0.78, 0, 0.7, 1, duration: 0.2)) {
                compactOffset.height = 12
                compactOpacity = 1
                buttonYOffset = 6
            }
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            withAnimation(.interpolatingSpring(mass: 1, stiffness: 500, damping: 25, initialVelocity: 10)) {
                compactOffset = .zero
                buttonYOffset = 0
            }
        } else if renderedCompactBadgeID != nil {
            withAnimation(.linear(duration: 0.14)) {
                compactOffset = CGSize(width: -14, height: 20)
                compactOpacity = 0
                compactExit = true
                buttonYOffset = 0
            }
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            renderedCompactBadgeID = nil
        }
    }

    /// eligibleToExpand = buttonHovered || flyoutHovered || visibleBadgeHovered,
    /// except that a hovered result within 100 ms of closing Library is not
    /// written. An open item preview keeps the shelf as before (Crack adaptation).
    private func updateEligibility() {
        let hovered = homeHover.buttonHovered || homeHover.flyoutHovered || visibleBadgeHovered || previewVisible
        if hovered, !previewVisible, let lastLibraryCloseDate,
           Date().timeIntervalSince(lastLibraryCloseDate) <= 0.1 { return }
        eligible = hovered
        updateDisplay()
    }

    private func updateDisplay() {
        let display = eligible && !items.isEmpty
        guard display != expanded else { return }
        if display {
            if let event = compactEvent, !event.isFolderItem, event.state != .inProgress {
                dismissCompactBadge(event.id)
            }
            // Expanding the flyout clears visibleBadgeHovered without recomputing
            // eligibility.
            visibleBadgeHovered = false
        }
        expanded = display
    }

    private func row(_ item: DownloadEntry, expanded: Bool, interactive: Bool) -> some View {
        SidebarDownloadBadgeRow(item: item, center: center, palette: palette, expanded: expanded,
                                interactive: interactive, preview: preview, onPreview: {
            center.whenReadable(item) {
                previewVisible = preview.show(item, among: items, downloads: center, palette: palette,
                                              reduceMotion: reduceMotion, onDismiss: {
                    previewVisible = false
                    updateEligibility()
                })
                updateEligibility()
            }
        }) {
            compactBadgeID = nil
            visibleBadgeHovered = false
            eligible = false
            self.expanded = false
            showDownloads()
        }
    }
}

private struct SidebarDownloadBadgeRow: View {
    let item: DownloadEntry
    let center: DownloadCenter
    let palette: SpacePalette
    let expanded: Bool
    let interactive: Bool
    let preview: LibraryDownloadPreview
    let onPreview: () -> Void
    let showDownloads: () -> Void

    @State private var hovered = false
    @State private var cancelHovered = false

    private var completeFile: URL? { item.state == .complete && item.fileExists ? item.fileURL : nil }
    private var active: Bool { item.state == .inProgress }

    var body: some View {
        draggableCard
            .onHover { hovered = $0 }
            .contextMenu { contextActions }
            // After the context menu, the whole cell gets a tooltip whose text is the
            // same title as its Text, bottomTrailing, 0.45 s. Crack keeps hidden stack
            // cells mounted at opacity 0; AppKit tracking ignores allowsHitTesting, so
            // only interactive cells attach it.
            .arcTooltip(interactive ? item.name : "", palette: palette)
            .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var draggableCard: some View {
        if let file = completeFile, expanded {
            card.onDrag { NSItemProvider(object: file as NSURL) }
        } else {
            card
        }
    }

    private var card: some View {
        HStack(spacing: 0) {
            Button(action: select) {
                HStack(spacing: 0) {
                    let iconSlot = !expanded && active ? 24.0 : 40.0
                    icon.frame(width: iconSlot, height: iconSlot)
                    if expanded {
                        Spacer(minLength: 0).frame(width: 12)
                        // System 14 regular and system 12, colored by the appearance-based
                        // BaseAssets ForegroundPrimary / ForegroundSecondary, not the Space palette.
                        VStack(alignment: .leading, spacing: 0) {
                            Text(item.name)
                                .font(.system(size: 14, weight: .regular))
                                .foregroundStyle(palette.controlForegroundPrimary)
                            Text(subtitle)
                                .font(.system(size: 12))
                                .foregroundStyle(palette.controlForegroundSecondary)
                        }
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            if expanded && active {
                // A plain xmark button framed 24 pt, ForegroundPrimary at 0.1 behind it while
                // hovered, clipped to a continuous 6 pt rectangle, with a 0.45 s
                // bottomTrailing "Cancel Download" tooltip. The glyph's font is inherited in
                // Arc and remains Crack's existing 12 pt.
                Button { center.perform(.cancel, on: item) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.downloadCancelForeground)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .frame(width: 24, height: 24)
                .background(cancelHovered ? palette.controlForegroundPrimary.opacity(0.1) : .clear)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onHover { cancelHovered = $0 }
                .accessibilityLabel("Cancel Download")
                .arcTooltip("Cancel Download", palette: palette)
            }
        }
        .padding(expanded ? 4 : 0)
        .background {
            // SidebarItemBackground while hovered.
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(expanded && hovered ? palette.newTabHoverFill : .clear)
        }
        .accessibilityIdentifier("SidebarDownload-\(item.id.uuidString)")
    }

    /// In-progress shows the progress badge, completed shows the file icon, and
    /// paused, not-started, failed and cancelled downloads show nothing.
    @ViewBuilder
    private var icon: some View {
        if active {
            if !item.isPaused {
                DownloadProgressBadge(progress: item.percent < 0 ? nil : Double(item.percent) / 100)
            }
        } else if item.state == .complete, let file = item.fileURL {
            SidebarBadgingIconImage(file: file, shadow: palette.baseAssetsShadow,
                                    readable: center.canReadWithoutAsking(item))
                .background {
                    if completeFile != nil { DownloadPreviewAnchor(preview: preview, itemID: item.id) }
                }
        }
    }

    private var subtitle: String {
        switch item.state {
        case .inProgress:
            if item.isPaused { return "Paused" }
            if item.openWhenFinished { return "Opens when finished" }
            return progressDescription
        case .cancelled: return "Cancelled"
        case .interrupted: return "Failed to Download"
        case .complete: return item.startedAt.formatted(.relative(presentation: .numeric))
        }
    }

    private var progressDescription: String {
        guard item.totalBytes > 0 else {
            return item.receivedBytes > 0
                ? ByteCountFormatter.string(fromByteCount: item.receivedBytes, countStyle: .file)
                : "Downloading"
        }
        let units: [(divisor: Double, name: String)] = [(1e12, "TB"), (1e9, "GB"), (1e6, "MB"), (1e3, "KB"), (1, "B")]
        guard let unit = units.first(where: { Double(item.totalBytes) >= $0.divisor }) else { return "Downloading" }
        let precision = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(unit.divisor == 1 ? 0 : 1))
        let received = (Double(item.receivedBytes) / unit.divisor).formatted(precision)
        let total = (Double(item.totalBytes) / unit.divisor).formatted(precision)
        let size = "\(received)/\(total) \(unit.name)"
        guard item.speed > 0, item.totalBytes > item.receivedBytes else { return size }
        let duration = Double(item.totalBytes - item.receivedBytes) / Double(item.speed)
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        guard let time = formatter.string(from: duration.rounded(.up)) else { return size }
        return "\(size) · \(time)"
    }

    private func select() {
        if completeFile != nil { onPreview() }
        else { showDownloads() }
    }

    @ViewBuilder
    private var contextActions: some View {
        if active {
            Button(item.isPaused ? "Resume" : "Pause") { center.perform(item.isPaused ? .resume : .pause, on: item) }
            Button("Cancel") { center.perform(.cancel, on: item) }
        } else if completeFile != nil {
            Button("Open") { center.perform(.open, on: item) }
            Button("Show in Finder") { center.perform(.reveal, on: item) }
            Button("Copy") { center.perform(.copy, on: item) }
            Divider()
            Button("Move to Trash") { center.perform(.trash, on: item) }
        }
        if !active && !item.isFolderItem {
            Button("Remove from Downloads") { center.perform(.remove, on: item) }
        }
    }
}

private struct SidebarHoverOccluder: NSViewRepresentable {
    let coordinator: SidebarHoverCoordinator

    func makeNSView(context: Context) -> SidebarHoverOccluderView { SidebarHoverOccluderView() }

    func updateNSView(_ view: SidebarHoverOccluderView, context: Context) { view.coordinator = coordinator }

    static func dismantleNSView(_ view: SidebarHoverOccluderView, coordinator: ()) { view.coordinator = nil }

    /// Inert marker sized by its host, like DownloadPreviewAnchor: never let
    /// SwiftUI fall back to AppKit fittingSize inside the badge cells.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SidebarHoverOccluderView,
                      context: Context) -> CGSize? {
        let size = proposal.replacingUnspecifiedDimensions(by: .zero)
        return CGSize(width: size.width.isFinite ? max(0, size.width) : 0,
                      height: size.height.isFinite ? max(0, size.height) : 0)
    }
}
