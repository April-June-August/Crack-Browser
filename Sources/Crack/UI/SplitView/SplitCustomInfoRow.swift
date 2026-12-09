import SwiftUI

/// SplitViewCellCustomInfoView replaces the pane thumbnails when the group
/// has a custom title/icon or its title is being edited.
struct SplitCustomInfoRow: View {
    var isDragImage = false
    let item: SidebarItem
    let palette: SpacePalette
    let section: SidebarSection
    let children: [SidebarItem]
    let selected: Bool
    let commands: SidebarSplitCommands
    var onHoverChanged: (Bool) -> Void = { _ in }
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(\.sidebarActions) private var actions
    @State private var hover = false
    @State private var draft = ""
    @FocusState private var renameFocused: Bool
    private var editing: Bool { !isDragImage && ui.renamingID == item.id }

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if let icon = item.customIcon {
                    SidebarCustomIconView(icon: icon, size: 16)
                        .foregroundStyle(palette.textPrimary)
                } else {
                    Text("\(children.count)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(palette.controlForegroundSecondary)
                        .frame(width: 16, height: 16)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(palette.cutout.opacity(0.8)))
                }
            }
            .frame(width: 24)
            if editing {
                TextField("Title", text: $draft)
                    .textFieldStyle(.plain)
                    .font(SidebarTypography.tab)
                    .focused($renameFocused)
                    .onSubmit { commitRename() }
                    .onExitCommand { ui.renamingID = nil }
                    .onAppear { draft = item.title ?? ""; renameFocused = true }
                    .onChange(of: renameFocused) { _, focused in if !focused && editing { commitRename() } }
            } else {
                Text(item.title ?? "\(children.count) Tabs")
                    .font(SidebarTypography.tab)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        // Native cell starts at zero; Crack's host already has a 10 pt inset.
        .padding(.leading, 14 - SidebarRowLayout.horizontalCellInset)
        .padding(.trailing, 18 - SidebarRowLayout.horizontalCellInset)
        .frame(height: CrackMetrics.rowHeight)
        .contentShape(Rectangle())
        .overlay {
            SidebarRowInteraction(itemID: item.id, title: item.displayTitle, hoverCoordinator: ui.rowHover,
                enabled: !editing,
                onClick: { event in commands.customInfoClicked(event: event) },
                onHover: { hover = $0; onHoverChanged($0) },
                onDragStart: { commands.customInfoDragStarted() },
                onDragEnd: { commands.dragEnded() })
        }
    }

    private func commitRename() {
        guard editing else { return }
        store.rename(item.id, to: draft)
        ui.renamingID = nil
    }
}

@MainActor final class SidebarSplitIconPopover {
    static let shared = SidebarSplitIconPopover()
    func show(item: SidebarItem, store: SidebarStore, from anchor: NSView) {
        // IconPickerState.changeTabIcon is shared by tabs and split groups;
        // CustomInfoPicker's tabAndSpacePicker supplies the non-folder catalog.
        SidebarIconPopover.shared.show(kind: .tab, selection: item.customIcon, from: anchor) { icon in
            store.setSplitCustomIcon(icon, for: item.id)
        }
    }
}
