import AppKit
import SwiftUI

/// Arc's icon picker: eight columns, 30 pt buttons, 2 pt gaps, with 56 and 24
/// icon types.
struct SidebarIconPicker: View {
    enum Kind { case space, folder, tab }
    let kind: Kind
    let selection: SidebarCustomIcon?
    let onSelect: (SidebarCustomIcon?) -> Void
    @State private var emojiPage: Bool
    @State private var query = ""
    @State private var category: String? = nil
    @Environment(\.colorScheme) private var scheme

    init(kind: Kind, selection: SidebarCustomIcon?, onSelect: @escaping (SidebarCustomIcon?) -> Void) {
        self.kind = kind; self.selection = selection; self.onSelect = onSelect
        if kind == .folder { _emojiPage = State(initialValue: false) }
        else if case .emoji = selection { _emojiPage = State(initialValue: true) }
        else { _emojiPage = State(initialValue: selection == nil) }
    }
    static func size(for kind: Kind) -> NSSize { NSSize(width: 272, height: kind == .folder ? 144 : 272) }
    private var ink: Color { scheme == .dark ? .white.opacity(0.55) : .black.opacity(0.43) }
    private var icons: [String] { kind == .folder ? CrackIconResources.catalog.folder : CrackIconResources.catalog.space }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if kind != .folder {
                    Picker("Icon type", selection: $emojiPage) { Text("Emoji").tag(true); Text("Icon").tag(false) }.focusable(false)
                        .pickerStyle(.segmented).labelsHidden().frame(width: 114)
                } else {
                    Text("Icon").font(.system(size: 14, weight: .semibold))
                }
                if selection != nil {
                    Button { onSelect(nil) } label: { Image(systemName: "trash").font(.system(size: 14)).frame(width: 22, height: 24) }.focusable(false)
                        .buttonStyle(.plain).arcTooltip("Remove Icon").accessibilityLabel("Remove Icon")
                }
            }.frame(height: 24)
            if kind != .folder && emojiPage { emojiGrid }
            else {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 2), count: 8), spacing: 2) {
                    ForEach(icons, id: \.self) { name in
                        IconPickerCell(selected: selection == .icon(name), label: name) {
                            onSelect(.icon(name))
                        } content: { CrackIcon(name: name, size: 16).foregroundStyle(ink) }
                    }
                }
            }
        }
        .padding(.horizontal, 9).padding(.top, 14).padding(.bottom, 4)
        .frame(width: 272, height: kind == .folder ? 144 : 272, alignment: .top)
        .accessibilityIdentifier(kind == .space ? "arc-space-icon-picker" : (kind == .folder ? "arc-folder-icon-picker" : "arc-tab-icon-picker"))
    }

    private var filteredEmojis: [CrackIconResources.Emoji] {
        CrackIconResources.emojis.filter { entry in
            if !query.isEmpty { return entry.keywords.localizedCaseInsensitiveContains(query) || entry.emoji == query }
            return category == nil || entry.category == category
        }
    }
    private var emojiGrid: some View {
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search Emoji", text: $query).textFieldStyle(.plain).font(.system(size: 11))
            }.padding(5).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 2), count: 8), spacing: 2) {
                    ForEach(filteredEmojis) { entry in
                        IconPickerCell(selected: selection == .emoji(entry.emoji), label: entry.description) {
                            onSelect(.emoji(entry.emoji))
                        } content: { Text(entry.emoji).font(.system(size: 22)) }
                        .contextMenu {
                            if entry.skin_tones == true {
                                ForEach(Self.skinToneVariants(entry.emoji), id: \.self) { value in
                                    Button(value) { onSelect(.emoji(value)) }
                                }
                            }
                        }
                    }
                }
            }.scrollIndicators(.hidden)
            HStack(spacing: 2) {
                ForEach(Self.categories, id: \.name) { item in
                    Button { category = item.name; query = "" } label: {
                        Image(systemName: item.symbol).font(.system(size: 12)).frame(width: 26, height: 22)
                            .background(RoundedRectangle(cornerRadius: 4).fill(category == item.name ? Color.primary.opacity(0.12) : Color.clear))
                    }.focusable(false).buttonStyle(.plain).arcTooltip(item.name).accessibilityLabel(item.name)
                }
            }.foregroundStyle(ink)
        }.frame(height: 214)
    }
    private static let categories: [(name: String, symbol: String)] = [
        ("Smileys & Emotion", "face.smiling"), ("People & Body", "hand.raised"),
        ("Animals & Nature", "leaf"), ("Food & Drink", "fork.knife"), ("Activities", "sportscourt"),
        ("Travel & Places", "airplane"), ("Objects", "lightbulb"), ("Symbols", "heart"), ("Flags", "flag")
    ]
    static func skinToneVariants(_ emoji: String) -> [String] {
        let scalars = Array(emoji.unicodeScalars)
        guard let first = scalars.first else { return [] }
        let rest = scalars.dropFirst().filter { $0.value != 0xfe0f }
        return [emoji] + (0x1f3fb...0x1f3ff).compactMap { tone in
            guard let modifier = UnicodeScalar(tone) else { return nil }
            return String(String.UnicodeScalarView([first, modifier] + rest))
        }
    }
}

private struct IconPickerCell<Content: View>: View {
    let selected: Bool
    let label: String
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            content().frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 5).fill(.primary.opacity(selected ? 0.13 : hovered ? 0.08 : 0)))
                .contentShape(Rectangle())
        }.focusable(false)
        .buttonStyle(.plain).onHover { hovered = $0 }
        .accessibilityLabel(label).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

@MainActor
final class SidebarIconPopover: NSObject, NSPopoverDelegate {
    static let shared = SidebarIconPopover()
    private var popover: NSPopover?
    private var keyMonitor: Any?
    private var onClose: (() -> Void)?
    func show(kind: SidebarIconPicker.Kind, selection: SidebarCustomIcon?, from anchor: NSView,
              rect: NSRect? = nil, onClose: (() -> Void)? = nil, onSelect: @escaping (SidebarCustomIcon?) -> Void) {
        dismiss()
        self.onClose = onClose
        let popover = NSPopover()
        popover.behavior = .transient; popover.animates = false; popover.delegate = self
        let view = SidebarIconPicker(kind: kind, selection: selection) { [weak self] icon in
            onSelect(icon); self?.dismiss()
        }
        let host = NSHostingController(rootView: view.focusEffectDisabled())
        host.sizingOptions = []
        host.view.setFrameSize(SidebarIconPicker.size(for: kind))
        popover.contentViewController = host
        popover.contentSize = SidebarIconPicker.size(for: kind)
        self.popover = popover
        popover.show(relativeTo: rect ?? anchor.bounds, of: anchor, preferredEdge: kind == .folder ? .maxX : .maxY)
        host.view.window?.makeKey()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.dismiss(); return nil }
            return event
        }
    }
    func dismiss() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        popover?.close(); popover = nil
        notifyClosed()
    }
    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        popover = nil
        notifyClosed()
    }
    private func notifyClosed() {
        let callback = onClose
        onClose = nil
        callback?()
    }
}
