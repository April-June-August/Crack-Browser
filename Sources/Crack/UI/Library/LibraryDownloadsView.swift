import Quartz
import SwiftUI
import UniformTypeIdentifiers

struct LibraryDownloadsView: View {
    let downloads: DownloadCenter
    @Environment(SidebarStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var filtering = false
    @State private var profileID: UUID?
    @State private var preview = LibraryDownloadPreview()

    private var palette: SpacePalette { store.focusedSpace.theme.palette }

    private var groups: [(title: String, entries: [DownloadEntry])] {
        let calendar = Calendar.current
        let relative = RelativeDateTimeFormatter()
        let now = Date()
        let search = query.lowercased()
        var titles: [String] = []
        var sections: [String: [DownloadEntry]] = [:]
        for entry in downloads.entries where profileID == nil || entry.profileID == profileID {
            guard search.isEmpty || entry.name.lowercased().contains(search) else { continue }
            let date = entry.startedAt
            let title: String
            if calendar.isDateInToday(date) {
                title = "Today"
            } else if calendar.isDateInYesterday(date) {
                title = "Yesterday"
            } else {
                title = relative.localizedString(for: date, relativeTo: now)
            }
            if sections[title] == nil { titles.append(title) }
            sections[title, default: []].append(entry)
        }
        return titles.map { ($0, sections[$0, default: []]) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 7).padding(.top, 10)
            let sections = groups
            if sections.isEmpty {
                emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(sections, id: \.title) { section in
                            LibraryGroupHeading(title: section.title)
                            ForEach(section.entries) { entry in
                                LibraryDownloadRow(entry: entry, palette: palette, preview: preview,
                                                   readable: downloads.canReadWithoutAsking(entry), onPreview: {
                                    downloads.whenReadable(entry) {
                                        preview.show(entry, among: section.entries, downloads: downloads,
                                                     palette: palette, reduceMotion: reduceMotion)
                                    }
                                }, perform: { downloads.perform($0, on: entry) })
                            }
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.bottom, 10)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DownloadPreviewAnchor(preview: preview))
        .accessibilityIdentifier("crack-library-downloads")
        .onAppear { downloads.refreshFileAvailability() }
        .onDisappear { preview.dismiss() }
    }

    @ViewBuilder private var header: some View {
        if filtering {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Filter Downloads…").font(.system(size: 14, weight: .semibold))
                        .padding(.leading, 4)
                    Spacer(minLength: 4)
                    Button("Done") { toggleFilter() }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 12).frame(height: 36)
                        .background(palette.hoverFill, in: RoundedRectangle(cornerRadius: 12))
                }
                Text("Profiles").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.secondary).padding(.leading, 4)
                LibraryFilterFlow {
                    ForEach(store.orderedProfiles) { profile in
                        Button {
                            profileID = profileID == profile.id ? nil : profile.id
                        } label: {
                            Text(profile.name).lineLimit(1)
                                .padding(.horizontal, 12).frame(height: 34)
                                .background(profileID == profile.id ? palette.selectedFill : palette.hoverFill,
                                            in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(profileID == profile.id ? .isSelected : [])
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                LibrarySearchHeader(prompt: "Search Downloads…", identifier: "crack-download-search",
                                    query: $query, onFilter: toggleFilter)
                if let profileID, let profile = store.profile(profileID) {
                    Button { self.profileID = nil } label: {
                        Label(profile.name, systemImage: "xmark")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 9).frame(height: 26)
                            .background(palette.selectedFill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(profile.name) Filter")
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: query.isEmpty ? "arrow.down.circle" : "magnifyingglass")
                .font(.system(size: 34, weight: .light))
            if query.isEmpty { Text("Nothing here yet!").font(.headline) }
            Text(query.isEmpty ? "Come back after you’ve found some\ncool stuff to save." : "No results found for “\(query)”")
                .font(.system(size: 13))
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(Color.secondary)
        .padding(.horizontal, 15)
    }

    private func toggleFilter() {
        let motion = Animation.timingCurve(0.25, 0.3, 0.25, 1, duration: 0.3)
        withAnimation(reduceMotion ? nil : motion) { filtering.toggle() }
    }
}

struct LibrarySearchHeader: View {
    let prompt: String
    let identifier: String
    @Binding var query: String
    var onFilter: (() -> Void)?

    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 11) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.secondary)
                TextField(prompt, text: $query)
                    .font(.system(size: 14, weight: .medium))
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier(identifier)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            if let onFilter {
                Button(action: onFilter) {
                    Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.secondary)
                        .padding(.horizontal, 8)
                        .frame(height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct LibraryGroupHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.primary.opacity(0.45))
            .padding(.leading, 4)
            .padding(.top, 18)
            .padding(.bottom, 5)
            .accessibilityAddTraits(.isHeader)
    }
}

struct LibraryItemLabel: View {
    let title: String
    let subtitle: String
    let highlighted: Bool
    var dimmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(dimmed ? Color.secondary : Color.primary.opacity(highlighted ? 1 : 0.85))
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(Color.secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LibraryFilterFlow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width + 6 }
        let frames = frames(width: width, subviews: subviews)
        return CGSize(width: width, height: frames.last?.maxY ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var x: CGFloat = 0
        var y: CGFloat = 0
        return subviews.map { subview in
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += size.height + 6
            }
            defer { x += size.width + 6 }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}

private struct LibraryDownloadRow: View {
    let entry: DownloadEntry
    let palette: SpacePalette
    let preview: LibraryDownloadPreview
    let readable: Bool
    let onPreview: () -> Void
    let perform: (DownloadEntry.Action) -> Void
    @State private var hovered = false

    private var fileURL: URL { URL(fileURLWithPath: entry.path) }
    private var available: Bool { entry.state == .complete && entry.fileExists }
    private var fileType: UTType {
        UTType(mimeType: entry.mimeType) ?? UTType(filenameExtension: fileURL.pathExtension) ?? .data
    }

    private var detail: String {
        switch entry.state {
        case .complete:
            guard available else { return "File deleted or moved" }
            let type = downloadKind(entry)
            let source = URL(string: entry.sourceURL)?.host() ?? URL(string: entry.url)?.host()
            return source.map { "\(type) from \($0)" } ?? type
        case .inProgress:
            if entry.isPaused { return "Paused" }
            let received = ByteCountFormatter.string(fromByteCount: entry.receivedBytes, countStyle: .file)
            guard entry.totalBytes > 0 else { return received }
            let total = ByteCountFormatter.string(fromByteCount: entry.totalBytes, countStyle: .file)
            return "\(received) of \(total)"
        case .cancelled: return "Cancelled"
        case .interrupted: return "Interrupted"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            if entry.state == .inProgress {
                DownloadProgressBadge(progress: entry.percent >= 0 ? Double(entry.percent) / 100 : nil)
            } else if available {
                DownloadFileIcon(file: fileURL, size: 24, readable: readable)
                    .background(DownloadPreviewAnchor(preview: preview, itemID: entry.id))
            } else {
                Image(nsImage: NSWorkspace.shared.icon(for: fileType))
                    .resizable().scaledToFit().frame(width: 24, height: 24)
            }
            LibraryItemLabel(title: entry.name, subtitle: detail, highlighted: hovered,
                             dimmed: entry.state == .complete && !available)
            LibraryDownloadActions(entry: entry, perform: perform)
                .opacity(hovered ? 1 : 0)
                .allowsHitTesting(hovered)
                .accessibilityHidden(!hovered)
        }
        .padding(.horizontal, 10)
        .frame(height: 56)
        .background(hovered ? palette.hoverFill : .clear, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture {
            guard available, FileManager.default.fileExists(atPath: entry.path) else { return }
            onPreview()
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("crack-download-row-\(entry.id)")
    }

}

private struct LibraryDownloadActions: View {
    let entry: DownloadEntry
    let perform: (DownloadEntry.Action) -> Void

    var body: some View {
        Menu { actions } label: { Image(systemName: "ellipsis").frame(width: 20, height: 24) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Download actions")
    }

    @ViewBuilder private var actions: some View {
        if entry.state == .inProgress {
            Button(entry.openWhenFinished ? "Don’t Open When Finished" : "Open When Finished") { perform(.openWhenFinished) }
            Button("Cancel Download") { perform(.cancel) }
        } else {
            let available = entry.state == .complete && entry.fileExists
            if available {
                let kind = downloadKind(entry)
                Button("Open \(kind)") { perform(.open) }
                Button("Copy \(kind)") { perform(.copy) }
                Button("Show in Finder") { perform(.reveal) }
                Divider()
            }
            if !entry.isFolderItem { Button("Hide from Crack") { perform(.remove) } }
            if available { Button("Move to Trash", role: .destructive) { perform(.trash) } }
        }
    }
}

private func downloadKind(_ entry: DownloadEntry) -> String {
    let type = UTType(mimeType: entry.mimeType) ?? entry.fileURL.flatMap { UTType(filenameExtension: $0.pathExtension) }
    if type?.conforms(to: .image) == true { return "Image" }
    if type?.conforms(to: .movie) == true { return "Video" }
    return "File"
}

struct DownloadPreviewAnchor: NSViewRepresentable {
    let preview: LibraryDownloadPreview
    var itemID: UUID? = nil

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.preview = preview
        view.itemID = itemID
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Anchor, context: Context) -> CGSize? {
        // The anchor follows its SwiftUI host and has no intrinsic content.
        let size = proposal.replacingUnspecifiedDimensions(by: .zero)
        return CGSize(width: size.width.isFinite ? max(0, size.width) : 0,
                      height: size.height.isFinite ? max(0, size.height) : 0)
    }

    final class Anchor: NSView {
        weak var preview: LibraryDownloadPreview?
        var itemID: UUID?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let itemID {
                if window == nil { preview?.unregister(self, for: itemID) }
                else { preview?.register(self, for: itemID) }
            } else {
                if window == nil { preview?.dismiss() }
                preview?.owner = window.map { SidebarHoverCoordinator.browserWindow(for: $0) }
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

@MainActor
final class LibraryDownloadPreview {
    private struct Source { weak var view: NSView? }
    weak var owner: NSWindow?
    private weak var panel: LibraryDownloadPreviewPanel?
    private var sources: [UUID: Source] = [:]

    func register(_ view: NSView, for id: UUID) { sources[id] = Source(view: view) }

    func unregister(_ view: NSView, for id: UUID) {
        if sources[id]?.view === view { sources[id] = nil }
    }

    func sourceRect(for id: UUID) -> CGRect? {
        guard let view = sources[id]?.view, let window = view.window, !view.bounds.isEmpty else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    @discardableResult
    func show(_ item: DownloadEntry, among section: [DownloadEntry], downloads: DownloadCenter,
              palette: SpacePalette, reduceMotion: Bool, onDismiss: (() -> Void)? = nil) -> Bool {
        guard let owner, let file = item.fileURL, FileManager.default.fileExists(atPath: file.path) else { return false }
        let items = section.filter { $0.state == .complete && $0.fileExists && downloads.canReadWithoutAsking($0) }
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return false }
        dismiss()
        let panel = LibraryDownloadPreviewPanel(contentRect: owner.frame, styleMask: .borderless,
                                                backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.onDiscard = onDismiss
        panel.setAccessibilityIdentifier("crack-download-preview")
        let host = NSHostingView(rootView: DownloadPreviewContent(items: items, downloads: downloads, palette: palette,
            reduceMotion: reduceMotion, initialSource: sourceRect(for: item.id),
            sourceRect: { [weak self] in self?.sourceRect(for: $0) }, index: index, panel: panel))
        host.sizingOptions = []
        panel.contentView = host
        owner.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        return true
    }

    func dismiss() { panel?.discard() }
}

final class LibraryDownloadPreviewPanel: NSPanel {
    var animateDismissal: (() -> Void)?
    var onDiscard: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func dismiss() {
        if let animateDismissal { animateDismissal() }
        else { discard() }
    }

    func discard() {
        guard let owner = parent else { return }
        let restoreKey = isKeyWindow && NSApp.isActive
        animateDismissal = nil
        let didDiscard = onDiscard
        onDiscard = nil
        owner.removeChildWindow(self)
        orderOut(nil)
        contentView = nil
        close()
        if restoreKey { owner.makeKey() }
        didDiscard?()
    }
}

private struct DownloadPreviewContent: View {
    let items: [DownloadEntry]
    let downloads: DownloadCenter
    let palette: SpacePalette
    let reduceMotion: Bool
    let initialSource: CGRect?
    let sourceRect: (UUID) -> CGRect?
    @State var index: Int
    weak var panel: LibraryDownloadPreviewPanel?
    @State private var visible = false
    @State private var closing = false
    @State private var closingSource: CGRect?
    @State private var previewBackdrop: NSImage?
    @FocusState private var keyboardFocus: Bool

    private var entry: DownloadEntry { items[index] }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let width = previewLength(size.width), height = previewLength(size.height)
            let transitionSource = closing ? closingSource : initialSource
            let source = visible ? nil : transitionSource
            let panelFrame = panel?.frame ?? .zero
            ZStack {
                Color.black.opacity(visible ? 0.7 : 0).onTapGesture { panel?.dismiss() }
                VStack(spacing: 0) {
                    toolbar
                    if let file = entry.fileURL {
                        DownloadQuickLook(url: file).id(file)
                    }
                }
                .frame(width: width, height: height)
                .background {
                    ZStack {
                        palette.gradientColors.first ?? .gray
                        if let previewBackdrop {
                            Color.clear.frame(width: width * 0.2, height: height * 0.2)
                                .overlay { Image(nsImage: previewBackdrop).resizable().scaledToFill() }
                                .blur(radius: 30).scaleEffect(7)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .scaleEffect(source.map { $0.width / width } ?? 1)
                .position(x: source.map { $0.midX - panelFrame.minX } ?? size.width / 2,
                          y: source.map { panelFrame.maxY - $0.midY } ?? size.height / 2)
                .opacity(visible ? 1 : 0)
                .accessibilityIdentifier("crack-download-preview-content")
            }
        }
        .onAppear {
            keyboardFocus = true
            panel?.animateDismissal = closePreview
            withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.9)) { visible = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { change in
            guard let panel, change.object as? NSWindow === panel.parent, let owner = panel.parent else { return }
            panel.setFrame(owner.frame, display: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { change in
            guard let panel, change.object as? NSWindow === panel.parent else { return }
            panel.discard()
        }
        .focusable().focused($keyboardFocus)
        .onExitCommand { panel?.dismiss() }
        .onKeyPress(.leftArrow) { move(by: -1); return .handled }
        .onKeyPress(.rightArrow) { move(by: 1); return .handled }
        .task(id: entry.id) {
            previewBackdrop = nil
            guard let file = entry.fileURL else { return }
            let thumbnail = await DownloadFileIcon.thumbnail(for: file, size: 64)
            if !Task.isCancelled { previewBackdrop = thumbnail }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            toolbarButton("Close", symbol: "xmark") { panel?.dismiss() }
            toolbarButton("Previous", symbol: "chevron.left") { move(by: -1) }.disabled(index == 0)
            toolbarButton("Next", symbol: "chevron.right") { move(by: 1) }.disabled(index == items.count - 1)
            Text(entry.name).fontWeight(.semibold).lineLimit(1)
            Text(RelativeDateTimeFormatter().localizedString(for: entry.startedAt, relativeTo: Date()))
                .opacity(0.5).lineLimit(1)
            Spacer(minLength: 4)
            LibraryDownloadActions(entry: entry) { downloads.perform($0, on: entry) }
            Button {
                downloads.perform(.open, on: entry)
                panel?.dismiss()
            } label: {
                Label(openTitle, systemImage: "arrow.up.right")
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
        }
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .frame(height: 46)
        .background(.black.opacity(0.3))
    }

    private var openTitle: String {
        guard let url = entry.fileURL, let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return "Open" }
        return "Open in \(app.deletingPathExtension().lastPathComponent)"
    }

    private func toolbarButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 26, height: 30) }
            .buttonStyle(.plain).accessibilityLabel(title)
    }

    private func move(by offset: Int) {
        let target = index + offset
        if !closing, items.indices.contains(target) { index = target }
    }

    private func closePreview() {
        guard !closing else { return }
        closingSource = sourceRect(entry.id)
        closing = true
        withAnimation(reduceMotion ? nil : .spring(response: 0.15, dampingFraction: 0.95),
                      completionCriteria: .removed) {
            visible = false
        } completion: { [weak panel] in
            panel?.discard()
        }
    }

    private func previewLength(_ ownerLength: CGFloat) -> CGFloat {
        // MediaPreviewRootViewController sizes each axis independently.
        max(100, (ownerLength * 0.8).rounded() - 50)
    }
}

private struct DownloadQuickLook: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .normal) else { return NSView() }
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? QLPreviewView)?.close() }
}
