import AppKit
import SwiftUI

/// Draws source, landing, and delayed split preview state. Target geometry is
/// published separately by SidebarListLayout so feedback cannot move its own
/// hit-test boundary.
struct SidebarDropPreview: ViewModifier {
    enum Kind { case tab, folder, split }

    let id: UUID
    let palette: SpacePalette
    var depth = 0
    var isEnabled = true
    /// The row's projected state. Sidebar rows always pass it, so only the
    /// rows a drop actually involves re-render while a drag moves. nil (Manage
    /// Spaces previews) reads the window-global drop state directly.
    var state: SidebarRowState? = nil
    /// The row's item kind; nil resolves it from the store.
    var kind: Kind? = nil
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui

    @ViewBuilder func body(content: Content) -> some View {
        if isEnabled { preview(content: content) }
        else { content }
    }

    private func preview(content: Content) -> some View {
        #if CRACK_SIDEBAR_LAB
        SidebarRowRenderProbe.record(id)
        #endif
        let feedback = state.map(Self.feedback(from:)) ?? globalFeedback()
        let combine = feedback.combine
        // An `.on` folder/split destination is drawn natively by the row view
        // (Arc SidebarTableRowView.drawDraggingDestinationFeedbackInRect:):
        // a full-row fill, with no text badge or rounded inset highlight.
        return content
            // Current Arc ordinary sources keep their selected row and close
            // control visible during a held internal drag. Landing/combine
            // still own the distinct temporary hidden state.
            .opacity(combine != nil || feedback.isLanding ? 0
                : (!isTab && feedback.isDragGroupMember ? 0.4 : 1))
            .overlay {
                if let combine, let target = store.item(id), let dragged = store.item(combine.dragged) {
                    CombineDropPreview(kind: .split(leading: combine.leading), target: target, dragged: dragged,
                                       depth: depth, palette: palette)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            // SidebarListLayout alone publishes drop geometry. Feeding animated
            // SwiftUI row frames back into hit testing made the insertion line
            // alternate between boundaries, especially after scrolling.
    }

    private struct Feedback {
        var combine: SidebarRowState.Drop.Combine?
        var isLanding: Bool
        var isDragGroupMember: Bool
    }

    private static func feedback(from state: SidebarRowState) -> Feedback {
        Feedback(combine: state.drop.combine, isLanding: state.drop.isLanding,
                 isDragGroupMember: state.isDragGroupMember)
    }

    private var isTab: Bool {
        switch kind {
        case .tab?: return true
        case .folder?, .split?: return false
        case nil: return store.item(id)?.isTab == true
        }
    }

    /// The same values SidebarRowStateCenter projects, read from the window.
    private func globalFeedback() -> Feedback {
        let drop = ui.listDrop
        var combine: SidebarRowState.Drop.Combine?
        if let drop {
            switch drop.target {
            case .split(let t, let leading)? where t == id && ui.splitDropPreviewReadyID == id:
                if let dragged = drop.draggedID { combine = .init(leading: leading, dragged: dragged) }
            default: break
            }
        }
        let member = ui.draggingID.map { dragged in
            dragged == id || (ui.multiSelection.count > 1 && ui.multiSelection.contains(dragged) && ui.multiSelection.contains(id))
        } ?? false
        return Feedback(combine: combine, isLanding: ui.dragLandingIDs.contains(id), isDragGroupMember: member)
    }
}

/// Arc's split drag preview is an equal-width pair: the existing tab's
/// icon/title and an empty rounded drop slot. Its native source dragging image
/// supplies the dragged tab; drawing it here duplicates that image.
///
/// The cell hides its body stack and unhides the lazily added preview, with no
/// animation. The preview fills the cell; its container stack is horizontal,
/// fillEqually, centerY, spacing 6, edge insets top 2, left 14, bottom 2,
/// right 8. The info half (corner 12, no fill) centres a stack (spacing 6) of
/// the same icon container the row uses (24 pt, so the favicon stays at x 18)
/// and a title label; region right = [info, empty], left = [empty, info]. The
/// empty half (corner 12) is maxContrastColor at alpha 0.5.
struct CombineDropPreview: View {
    enum Kind: Equatable { case split(leading: Bool) }

    let kind: Kind
    let target: SidebarItem
    let dragged: SidebarItem
    let depth: Int
    let palette: SpacePalette
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(\.sidebarActions) private var actions

    var body: some View {
        HStack(spacing: 6) {
            switch kind {
            case .split(let leading):
                if leading { emptySlot }
                targetInfo
                if !leading { emptySlot }
            }
        }
        .padding(.leading, SidebarRowLayout.contentLeading + CGFloat(depth) * CrackMetrics.indent)
        .padding(.trailing, 8 - SidebarRowLayout.horizontalCellInset)
        .padding(.vertical, 2)
        .frame(height: CrackMetrics.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: SidebarRowVisuals.corner, style: .continuous)
                .fill(highlighted ? palette.selectedFill : .clear)
                .frame(height: SidebarRowVisuals.height)
        }
        .allowsHitTesting(false)
    }

    private var highlighted: Bool {
        ui.multiSelection.isEmpty ? store.selectedTabID == target.id : ui.multiSelection.contains(target.id)
    }

    private var emptySlot: some View {
        RoundedRectangle(cornerRadius: 12)
            // The palette's maxContrastColor with alpha replaced by 0.5.
            .fill(Color(nsColor: NSColor(palette.maxContrast).withAlphaComponent(0.5)))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var targetInfo: some View {
        HStack(spacing: 6) {
            FaviconView(key: target.tab?.iconKey, palette: palette, customIcon: target.customIcon)
                .frame(width: CrackMetrics.favicon)
                // The row's 24 pt icon container: the favicon keeps the
                // position it has in the unsplit row.
                .frame(width: SidebarRowLayout.iconContainer)
            Text(actions.tabDisplayTitle(target))
                .font(SidebarTypography.tab)
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

