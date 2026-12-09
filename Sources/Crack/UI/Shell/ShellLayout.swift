import AppKit

/// The shell's geometry for a window state: where the sidebar, its resize strip,
/// the content and the pane cards go. ShellView applies these frames.
enum ShellLayout {
    struct Frames: Equatable {
        var sidebar: NSRect
        var handle: NSRect
        var content: NSRect
        var cornerRadius: CGFloat
        var sidebarCorner: CGFloat
    }

    /// The theme and floating sidebar constants the layout uses.
    struct Style {
        var contentInset: CGFloat
        var contentCornerRadius: CGFloat
        var floatingMargin: CGFloat
        var floatingCornerRadius: CGFloat
    }

    /// The frames before any Library transition. `fullscreenSinglePane`: a
    /// fullscreen window shows one pane.
    static func frames(in b: NSRect, sidebarVisible: Bool, floating: Bool, fullscreen: Bool, sidebarWidth width: CGFloat,
                       fullscreenSinglePane: Bool, style: Style) -> Frames {
        if fullscreen {
            return Frames(sidebar: NSRect(x: -width, y: 0, width: width, height: b.height),
                          handle: .zero, content: b, cornerRadius: 0, sidebarCorner: 0)
        }
        if sidebarVisible {
            let inset = style.contentInset
            let content = NSRect(x: width, y: inset, width: max(0, b.width - width - inset), height: max(0, b.height - 2 * inset))
            let sidebar = NSRect(x: 0, y: 0, width: width, height: b.height)
            return Frames(sidebar: sidebar, handle: SidebarResizeRegionView.frame(forSidebar: sidebar, in: b),
                          content: content, cornerRadius: style.contentCornerRadius, sidebarCorner: 0)
        }
        // Not anchored: in a fullscreen window with one pane the card fills the window.
        let fills = fullscreenSinglePane
        let inset = style.contentInset
        let card = fills ? b : b.insetBy(dx: inset, dy: inset)
        let radius = fills ? 0 : style.contentCornerRadius
        if floating {
            // The floating sidebar hovers over the page; the card does not move (Arc).
            let m = style.floatingMargin
            return Frames(sidebar: NSRect(x: m, y: m, width: width, height: max(0, b.height - 2 * m)),
                          handle: .zero, content: card, cornerRadius: radius,
                          sidebarCorner: style.floatingCornerRadius)
        }
        // Sidebar hidden: Arc keeps the rounded card floating in its inset (measured 25 Oct:
        // card edge 10 pt from the window edge after ⌘S), with a sidebar toggle in the bar.
        return Frames(sidebar: NSRect(x: -width - 20, y: 0, width: width, height: b.height),
                      handle: .zero, content: card, cornerRadius: radius, sidebarCorner: 0)
    }

    /// Opening the Library moves the content toward `targetContentX`. A
    /// floating sidebar slides out to the left by its width plus 10 pt.
    static func movedForLibrary(_ frames: Frames, progress: CGFloat, targetContentX: CGFloat,
                                floating: Bool, sidebarWidth: CGFloat) -> Frames {
        var result = frames
        let delta = targetContentX - result.content.minX
        result.content.origin.x += delta * progress
        if floating {
            // Translate the floating container by (-sidebarWidth - 10) * progress.
            // Apply the displacement relative to Crack's established hosting
            // coordinate origin.
            result.sidebar.origin.x -= (sidebarWidth + 10) * progress
        }
        return result
    }

    /// The window contents container: from a docked sidebar's trailing edge (or
    /// the leading edge) to the trailing edge, at full height. The Library moves
    /// it toward `targetContentX` and keeps its width.
    static func contentsContainerFrame(in bounds: NSRect, dockedSidebarWidth: CGFloat?,
                                       libraryProgress: CGFloat?, targetContentX: CGFloat) -> NSRect {
        let leading = dockedSidebarWidth ?? 0
        var frame = NSRect(x: bounds.minX + leading, y: bounds.minY,
                           width: max(0, bounds.width - leading), height: bounds.height)
        if let libraryProgress { frame.origin.x += (targetContentX - frame.minX) * libraryProgress }
        return frame
    }

    /// The sidebar's opacity while the Library opens: a floating sidebar stays
    /// opaque until the Library covers it; a docked one fades at twice the pace.
    static func sidebarOpacity(floating: Bool, libraryProgress progress: CGFloat) -> CGFloat {
        floating ? (progress >= 1 ? 0 : 1) : max(0, min(1, 1 - 2 * progress))
    }

    /// The panes laid out in the content. A drop that inserts adds `placeholder`
    /// at its index, in its orientation, and gives every pane an equal share.
    static func panes(ids: [UUID], factors: [UUID: CGFloat], orientation: SplitOrientation,
                      drop: ContentDropProposal?, placeholder: UUID) -> (panes: [SplitPaneLayout.Pane], orientation: SplitOrientation) {
        var ids = ids
        var orientation = orientation
        var factors = factors
        if let drop, case .insert(let i) = drop.target, (0...ids.count).contains(i) {
            ids.insert(placeholder, at: i); orientation = drop.orientation
            factors = Dictionary(uniqueKeysWithValues: ids.map { ($0, 1 / CGFloat(ids.count)) })
        }
        return (ids.map { SplitPaneLayout.Pane(id: $0, factor: factors[$0] ?? (1 / CGFloat(max(1, ids.count)))) }, orientation)
    }

    /// The card whose edge shadow is emphasized: the pane a drop would replace;
    /// none while a drop would insert; otherwise the focused pane of several.
    static func emphasizedPane(drop: SplitDropTarget?, paneIDs: [UUID], focused: UUID?) -> UUID? {
        switch drop {
        case .replace(let index): return paneIDs.indices.contains(index) ? paneIDs[index] : nil
        case nil: return paneIDs.count > 1 ? focused : nil
        case .insert: return nil
        }
    }

    /// Several panes: every card is rounded. A single card follows the window state.
    static func paneCornerRadius(paneCount: Int, roundedRadius: CGFloat, singlePaneRadius: CGFloat) -> CGFloat {
        paneCount > 1 ? roundedRadius : singlePaneRadius
    }

    /// Whether DevTools shows in the focused card: always when its frontend docks
    /// itself, otherwise beside the page only in a card wider than 640 pt.
    static func showsDevTools(visible: Bool, hasTab: Bool, hasFocusedCard: Bool, frontendDocked: Bool,
                              cardWidth: CGFloat) -> Bool {
        visible && hasTab && hasFocusedCard && (frontendDocked || cardWidth > 640)
    }

    /// DevTools beside the page: the requested width, at least 320 pt and at most 70% of the card.
    static func devToolsSideWidth(requested: CGFloat, cardWidth: CGFloat) -> CGFloat {
        min(max(320, requested), cardWidth * 0.7)
    }

    /// A pane's page area in its card frame: below the toolbar, and beside
    /// DevTools (`devToolsWidth`, when it docks beside this page) in a card wider than 640 pt.
    static func pageArea(cardFrame f: NSRect, toolbarHeight: CGFloat, devToolsWidth: CGFloat?) -> NSRect {
        var web = NSRect(x: f.minX, y: f.minY, width: f.width, height: max(0, f.height - toolbarHeight))
        if let devToolsWidth, f.width > 640 {
            web.size.width -= devToolsSideWidth(requested: devToolsWidth, cardWidth: f.width)
        }
        return web
    }
}
