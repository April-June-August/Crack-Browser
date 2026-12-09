#if CRACK_SIDEBAR_LAB
import AppKit
import SwiftUI

/// Component checks for the AppKit sidebar cells (P2/P3), run inside the
/// sidebar lab with the production SidebarRootView. Enabled with
/// CRACK_SIDEBAR_LAB_CELLS=1; images go to CRACK_SIDEBAR_LAB_CELL_IMAGES.
@MainActor enum SidebarCellLab {
    static func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { all(type, in: $0) }
    }

    static func run(store: SidebarStore, ui: SidebarUIState, host: NSView,
                    coordinator: SidebarHoverCoordinator, setPointer: (NSPoint?) -> Void) async -> [String: Any] {
        var out: [String: Any] = [:]
        func settle() async {
            for _ in 0..<3 { host.layoutSubtreeIfNeeded(); host.displayIfNeeded(); await SidebarPerformanceLab.pause(0.05) }
        }
        await settle()
        let tabCells = all(SidebarTabCellView.self, in: host)
        let folderCells = all(SidebarFolderCellView.self, in: host)
        let splitCells = all(SidebarSplitCellView.self, in: host)
        let itemHosts = all(SidebarNativeRowHost.self, in: host).filter {
            if case .item? = $0.entryID { return true }
            return false
        }
        out["mounted"] = ["tabCells": tabCells.count, "folderCells": folderCells.count,
                          "splitCells": splitCells.count, "swiftUIItemHosts": itemHosts.count]
        var checks: [[String: Any]] = []
        func check(_ name: String, _ passed: Bool, _ detail: Any = "") {
            checks.append(["name": name, "passed": passed, "detail": "\(detail)"])
        }
        check("item rows are AppKit cells", !tabCells.isEmpty && itemHosts.isEmpty,
              "tabCells=\(tabCells.count) folderCells=\(folderCells.count) splitCells=\(splitCells.count) hosts=\(itemHosts.count)")
        guard let sample = tabCells.first, let context = sample.labContext else {
            out["checks"] = checks
            return out
        }
        let environment = sample.environment
        let provider = SidebarRowCellProvider(context: context)
        let width = sample.bounds.width
        let pinned = store.children(of: store.focusedSpace.pinnedContainerID)
        let tabs = store.tabs(under: store.focusedSpace.pinnedContainerID).prefix(400).map { $0 }
        _ = pinned
        // Folders whose collapse is a plain collapse (no selected descendant,
        // which would make it a peek).
        let selectedID = store.selectedTabID
        let folders = store.items.values.filter { folder in
            folder.isFolder && store.spaceID(ofItem: folder.id) == store.focusedSpaceID
                && !store.tabs(under: folder.id).contains { $0.id == selectedID }
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        func entry(_ item: SidebarItem, section: SidebarSection = .pinned) -> SidebarNativeListEntry {
            SidebarNativeListEntry(id: .item(item.id), row: SidebarListLayout.Row(item: item, depth: 0, section: section, y: 0),
                                   height: CrackMetrics.rowHeight)
        }
        // An offscreen strip inside the lab window, so cells draw for real.
        let strip = NSView(frame: NSRect(x: 0, y: -200, width: width, height: 200))
        strip.wantsLayer = true
        host.addSubview(strip)
        defer { strip.removeFromSuperview() }
        let frame = NSRect(x: 0, y: 0, width: width, height: CrackMetrics.rowHeight)

        // E1: rebinding a tab cell clears hover, the close button, the
        // rename field and the drop preview of the previous item.
        if tabs.count >= 2 {
            let cell = provider.makeCell(kind: SidebarRowCellProvider.tabKind) as! SidebarTabCellView
            cell.frame = frame
            strip.addSubview(cell)
            provider.configure(cell, with: entry(tabs[0]), environment: environment, rebinding: false)
            cell.entryID = .item(tabs[0].id)
            cell.interaction.onHover(true)
            await settle()
            check("hovered tab cell shows its close button", cell.labCloseButtonVisible && cell.labIsHovered)
            ui.renamingID = tabs[0].id
            await settle()
            check("renaming tab cell shows its rename field", cell.labHasRenameField)
            provider.configure(cell, with: entry(tabs[1]), environment: environment, rebinding: true)
            cell.entryID = .item(tabs[1].id)
            await settle()
            check("rebound tab cell is not hovered", !cell.labIsHovered && !cell.labCloseButtonVisible)
            check("rebound tab cell has no rename field", !cell.labHasRenameField)
            check("rebound tab cell shows the new item", cell.item?.id == tabs[1].id && cell.interaction.itemID == tabs[1].id)
            ui.renamingID = nil
            cell.removeFromSuperview()
        }
        // E4: rebinding a folder cell applies the new folder's icon state
        // without animating from the previous one.
        if folders.count >= 2 {
            let cell = provider.makeCell(kind: SidebarRowCellProvider.folderKind) as! SidebarFolderCellView
            cell.frame = frame
            strip.addSubview(cell)
            let (a, b) = (folders[0], folders[1])
            store.setExpanded(a.id, true)
            store.setExpanded(b.id, false)
            provider.configure(cell, with: entry(a), environment: environment, rebinding: false)
            await settle()
            let expandedState = cell.labIconState
            store.setExpanded(a.id, false)
            // The bound folder's own transition animates (render as the
            // run-loop observer would, then inspect the icon's layers).
            cell.renderNow()
            let animatesOwnChange = cell.labIconLastStateAnimated == true
            let collapsedState = cell.labIconState
            store.setExpanded(a.id, true)
            cell.renderNow()
            provider.configure(cell, with: entry(b), environment: environment, rebinding: true)
            let expected: SidebarFolderIconState = {
                switch ui.rowStates.state(for: b.id).expansion {
                case .expanded: return .expanded
                case .peeked: return .peekedClosed
                case .collapsed: return .collapsed
                }
            }()
            check("folder cell animates its own expansion change", animatesOwnChange,
                  "\(expandedState) -> \(collapsedState)")
            check("rebound folder cell applies its icon state without animation",
                  cell.labIconLastStateAnimated == false && !cell.labIconHasAnimations,
                  "\(String(describing: cell.labIconLastStateAnimated))")
            check("rebound folder cell shows the new folder state", cell.labIconState == expected && cell.item?.id == b.id,
                  "\(cell.labIconState) expected \(expected)")
            store.setExpanded(b.id, true)
            cell.removeFromSuperview()
            await settle()
        }
        out["checks"] = checks

        // Timing: cell creation and rebinding.
        if tabs.count >= 40 {
            var created: [NSView] = []
            out["cellCreate"] = SidebarPerformanceLab.timed(40) { i in
                let cell = provider.makeCell(kind: SidebarRowCellProvider.tabKind)
                cell.frame = frame
                strip.addSubview(cell)
                provider.configure(cell, with: entry(tabs[i]), environment: environment, rebinding: false)
                cell.layoutSubtreeIfNeeded(); cell.displayIfNeeded()
                created.append(cell)
            }
            // Where creation time goes: views alone, then the first bind.
            out["cellCreateParts"] = [
                "surfaceInit": SidebarPerformanceLab.timed(40) { _ in _ = SidebarAppKitTabSurface() },
                "interactionInit": SidebarPerformanceLab.timed(40) { _ in _ = SidebarRowInteractionView() },
                "cellInit": SidebarPerformanceLab.timed(40) { _ in _ = SidebarTabCellView() },
                "cellInitAttachConfigure": SidebarPerformanceLab.timed(40) { i in
                    let cell = provider.makeCell(kind: SidebarRowCellProvider.tabKind)
                    cell.frame = frame
                    strip.addSubview(cell)
                    provider.configure(cell, with: entry(tabs[(i + 100) % tabs.count]), environment: environment, rebinding: false)
                    created.append(cell)
                },
            ]
            let rebound = created[0] as! SidebarTabCellView
            out["cellRebind"] = SidebarPerformanceLab.timed(40) { i in
                provider.configure(rebound, with: entry(tabs[(i + 41) % tabs.count]), environment: environment, rebinding: true)
                rebound.layoutSubtreeIfNeeded(); rebound.displayIfNeeded()
            }
            created.forEach { $0.removeFromSuperview() }
            await settle()
        }

        // Captures of the same sidebar states, compared with an earlier
        // run's captures when CRACK_SIDEBAR_LAB_CELL_REFERENCE names its
        // images directory.
        if let directory = SidebarPerformanceLab.env["CRACK_SIDEBAR_LAB_CELL_IMAGES"] {
            out["pixels"] = await capturePixels(store: store, ui: ui, host: host, coordinator: coordinator,
                                                setPointer: setPointer, directory: URL(fileURLWithPath: directory),
                                                settle: settle)
        }
        out["selection"] = await selectionChecks(store: store, ui: ui, host: host, settle: settle)
        out["split"] = await splitChecks(store: store, ui: ui, provider: provider, environment: environment,
                                         strip: strip, width: width, settle: settle,
                                         directory: SidebarPerformanceLab.env["CRACK_SIDEBAR_LAB_CELL_IMAGES"]
                                             .map { URL(fileURLWithPath: $0) })
        out["modifiers"] = await SidebarModifierLab.run(store: store, ui: ui, host: host, settle: settle)
        return out
    }

    /// Arc-aligned row picking (split rows, New Tab rejection, current row)
    /// and the picked group's drag items. Model-level: the pointer path is
    /// covered by the real-window walkthrough.
    private static func selectionChecks(store: SidebarStore, ui: SidebarUIState, host: NSView,
                                        settle: () async -> Void) async -> [String: Any] {
        var checks: [[String: Any]] = []
        func check(_ name: String, _ passed: Bool, _ detail: Any = "") {
            checks.append(["name": name, "passed": passed, "detail": "\(detail)"])
        }
        let space = store.focusedSpace
        func make(_ name: String) -> UUID {
            store.createTab(url: "about:blank#\(name)", title: name, in: space.id, select: false).id
        }
        let (a, b, c, d) = (make("lab-a"), make("lab-b"), make("lab-c"), make("lab-d"))
        let (e, f) = (make("lab-e"), make("lab-f"))
        guard let split = store.createSplit(with: [e, f]) else {
            check("split created", false); return ["checks": checks]
        }
        await settle()
        let today = store.children(of: space.todayContainerID).map(\.id)
        func names(_ ids: Set<UUID>) -> [String] {
            today.filter(ids.contains).map { store.item($0)?.displayTitle ?? $0.uuidString }
        }
        func pos(_ id: UUID) -> Int { today.firstIndex(of: id) ?? -1 }
        // Plain click on the split row (anchor = split), then ⇧-click a tab.
        store.selectTab(e); ui.clearPicks(anchor: ui.selectionRowID(for: e, in: store))
        ui.pick(a, range: true, in: store)
        let lo = min(pos(split.id), pos(a)), hi = max(pos(split.id), pos(a))
        let expected = Set(today[lo...hi])
        check("shift range starts at a split row", ui.multiSelection == expected && ui.multiSelection.contains(split.id),
              names(ui.multiSelection))
        // ⇧-click on a split pane from a tab anchor ends the run at the split row.
        store.selectTab(c); ui.clearPicks(anchor: c)
        ui.pick(f, range: true, in: store)
        let lo2 = min(pos(split.id), pos(c)), hi2 = max(pos(split.id), pos(c))
        check("shift range ends at a split row", ui.multiSelection == Set(today[lo2...hi2]), names(ui.multiSelection))
        check("a pane drags as its picked split", ui.dragSourceID(for: f, in: store) == split.id
              && ui.group(for: f, in: store).contains(split.id))
        // ⌘-picks keep the current row; a lone non-current pick is selected.
        store.selectTab(a); ui.clearPicks(anchor: a)
        ui.pick(c, range: false, in: store); ui.pick(d, range: false, in: store)
        ui.pick(a, range: false, in: store)
        check("current row stays in a multi-row pick", ui.multiSelection == [a, c, d], names(ui.multiSelection))
        store.selectTab(a); ui.clearPicks(anchor: a)
        ui.pick(c, range: false, in: store); ui.pick(a, range: false, in: store)
        check("a single remaining pick is selected", store.selectedTabID == c && ui.multiSelection.isEmpty,
              "\(store.item(store.selectedTabID ?? UUID())?.displayTitle ?? "nil") \(names(ui.multiSelection))")
        // A run that joins pinned and Today rows contains Arc's New Tab row.
        if let pinned = store.tabs(under: space.pinnedContainerID).first {
            store.selectTab(pinned.id); ui.clearPicks(anchor: pinned.id)
            ui.pick(b, range: true, in: store)
            check("a run across the New Tab row is rejected", ui.multiSelection.isEmpty, names(ui.multiSelection))
        }
        // Group drag items: leader first, the others in sidebar order.
        store.selectTab(a); ui.clearPicks(anchor: a)
        ui.pick(split.id, range: false, in: store); ui.pick(d, range: false, in: store)
        await settle()
        let outlines = all(SidebarNativeOutlineView.self, in: host)
        var drag: SidebarGroupDrag?, paneDrag: SidebarGroupDrag?, source: NSView?
        for outline in outlines {
            if let value = outline.groupDrag?(a, outline) { drag = value; source = outline
                paneDrag = outline.groupDrag?(e, outline); break }
        }
        let order = today.filter { ui.multiSelection.contains($0) && $0 != a }
        check("group drag leads with the pressed row", drag?.leaderID == a && drag?.leader == nil)
        check("group drag lists the other picks in order", drag?.others.map(\.id) == order,
              (drag?.others ?? []).map { store.item($0.id)?.displayTitle ?? "?" })
        var renderMs: [Double] = []
        let images = (drag?.others ?? []).map { item -> NSImage? in
            let t = CACurrentMediaTime(); let image = item.image()
            renderMs.append((CACurrentMediaTime() - t) * 1000); return image
        }
        check("group drag images render at row size", !images.isEmpty && images.allSatisfy { $0 != nil }
              && zip(images, drag?.others ?? []).allSatisfy { $0?.size == $1.frame.size },
              (drag?.others ?? []).map { "\($0.frame)" })
        if let source, let drag {
            let rows = drag.others.map { source.convert($0.frame, to: nil).minY }
            check("group drag frames follow row order", zip(rows, rows.dropFirst()).allSatisfy { $0 > $1 }, rows)
        }
        check("a pane leads a group drag as its split row", paneDrag?.leaderID == split.id && paneDrag?.leader != nil
              && paneDrag?.others.map(\.id) == today.filter { ui.multiSelection.contains($0) && $0 != split.id })
        if let directory = SidebarPerformanceLab.env["CRACK_SIDEBAR_LAB_CELL_IMAGES"] {
            for (i, image) in images.enumerated() {
                guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { continue }
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent("group-drag-\(i).png"))
            }
        }
        ui.clearPicks()
        return ["checks": checks, "groupImageRenderMs": renderMs]
    }

    /// P5b split cells (E7): reuse, whole-row hover, pane close controls,
    /// custom info and rename, and the AppKit cell against SwiftUI SplitRow
    /// drawn at the same size with the same environment and row state.
    private static func splitChecks(store: SidebarStore, ui: SidebarUIState, provider: SidebarRowCellProvider,
                                    environment: EnvironmentValues, strip: NSView, width: CGFloat,
                                    settle: () async -> Void, directory: URL?) async -> [String: Any] {
        var checks: [[String: Any]] = []
        func check(_ name: String, _ passed: Bool, _ detail: Any = "") {
            checks.append(["name": name, "passed": passed, "detail": "\(detail)"])
        }
        let space = store.focusedSpace
        func make(_ name: String) -> UUID {
            store.createTab(url: "about:blank#\(name)", title: name, in: space.id, select: false).id
        }
        let other = make("split-lab-other")
        let (a1, a2) = (make("split-lab-a1"), make("split-lab-a2"))
        let (b1, b2, b3) = (make("split-lab-b1"), make("split-lab-b2"), make("split-lab-b3"))
        guard let splitA = store.createSplit(with: [a1, a2]), let splitB = store.createSplit(with: [b1, b2, b3]) else {
            check("splits created", false); return ["checks": checks]
        }
        store.selectTab(other); ui.clearPicks(anchor: other)
        await settle()
        func entry(_ id: UUID) -> SidebarNativeListEntry {
            SidebarNativeListEntry(id: .item(id), row: SidebarListLayout.Row(item: store.item(id)!, depth: 0,
                                                                            section: .today, y: 0),
                                   height: CrackMetrics.rowHeight)
        }
        let frame = NSRect(x: 4, y: 4, width: width, height: CrackMetrics.rowHeight)
        let cellBox = NSView(frame: NSRect(x: 0, y: 0, width: width + 8, height: CrackMetrics.rowHeight + 8))
        cellBox.wantsLayer = true
        strip.addSubview(cellBox)
        defer { cellBox.removeFromSuperview() }
        let cell = provider.makeCell(kind: SidebarRowCellProvider.splitKind) as! SidebarSplitCellView
        cell.frame = frame
        cellBox.addSubview(cell)
        func bind(_ id: UUID, rebinding: Bool) async {
            provider.configure(cell, with: entry(id), environment: environment, rebinding: rebinding)
            cell.entryID = .item(id)
            await settle()
        }
        await bind(splitA.id, rebinding: false)
        check("split row is an AppKit cell with one view per pane", cell.labPaneIDs == [a1, a2]
              && cell.labPanes.map(\.interaction.itemID) == [a1, a2], cell.labPaneIDs)
        check("unselected split draws separators between panes", cell.labSeparatorCount == 1)
        // Whole-row hover shows the group close button (not the Today-selected case).
        cell.labSetGroupHovered(true)
        await settle()
        check("hovered split shows its outer close button", cell.labIsHovered && cell.labOuterCloseVisible
              && !cell.labPanes.contains(where: \.labCloseButtonVisible))
        cell.labSetGroupHovered(false)
        // A pane's own hover counts as the row's (SplitRow.hoveredChildID).
        cell.labPanes[1].interaction.onHover(true)
        await settle()
        check("pane hover hovers the row", cell.labIsHovered && cell.labOuterCloseVisible)
        cell.labPanes[1].interaction.onHover(false)
        await settle()
        // A selected Today split shows each pane's close control instead.
        store.selectTab(a2); ui.clearPicks(anchor: ui.selectionRowID(for: a2, in: store))
        await settle()
        cell.labSetGroupHovered(true)
        await settle()
        check("selected Today split shows pane close buttons", !cell.labOuterCloseVisible
              && cell.labPanes.allSatisfy(\.labCloseButtonVisible) && cell.labPanes.allSatisfy(\.labHasBackground)
              && cell.labSeparatorCount == 0)
        // E7 reuse: the next split gets fresh panes and no hover.
        await bind(splitB.id, rebinding: true)
        check("rebound split cell is not hovered", !cell.labIsHovered && !cell.labOuterCloseVisible)
        check("rebound split cell shows the new panes", cell.labPaneIDs == [b1, b2, b3] && cell.item?.id == splitB.id
              && cell.labSeparatorCount == 2, cell.labPaneIDs)
        // Custom title: the custom-info view replaces the panes; renaming
        // hosts SplitCustomInfoRow's field.
        store.rename(splitB.id, to: "Lab Split")
        await bind(splitB.id, rebinding: false)
        check("titled split shows custom info", cell.labHasCustomInfo && cell.labPaneIDs.isEmpty)
        let hostsBefore = cell.labRenameHostsCreated
        ui.renamingID = splitB.id
        await settle()
        // The hosted SwiftUI field ends the rename once it cannot keep focus
        // in the (never key) lab window, so count the field's creation.
        check("renaming split hosts its rename field", cell.labRenameHostsCreated == hostsBefore + 1,
              "created=\(cell.labRenameHostsCreated - hostsBefore) renaming=\(ui.renamingID == splitB.id) host=\(cell.labHasRenameHost)")
        ui.renamingID = nil
        await settle()
        check("ended rename restores custom info", cell.labHasCustomInfo && !cell.labHasRenameHost)
        store.rename(splitB.id, to: nil)
        await bind(splitB.id, rebinding: false)
        check("untitled split shows panes again", cell.labPaneIDs == [b1, b2, b3] && !cell.labHasCustomInfo)

        // Timing: a split cell against the SwiftUI SplitRow host it replaces
        // (create = first configure, layout and display; rebind = another split).
        var timing: [String: Any] = [:]
        do {
            func hostRoot(_ id: UUID) -> AnyView {
                AnyView(SplitRow(item: store.item(id)!, depth: 0, palette: provider.context.palette, section: .today,
                                 rowState: ui.rowStates.state(for: id))
                    .frame(height: CrackMetrics.rowHeight)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .environment(\.self, environment).focusEffectDisabled())
            }
            let ids = [splitA.id, splitB.id]
            var made: [NSView] = []
            timing["cellCreate"] = SidebarPerformanceLab.timed(20) { i in
                let made1 = provider.makeCell(kind: SidebarRowCellProvider.splitKind)
                made1.frame = frame
                cellBox.addSubview(made1)
                provider.configure(made1, with: entry(ids[i % 2]), environment: environment, rebinding: false)
                made1.layoutSubtreeIfNeeded(); made1.displayIfNeeded()
                made.append(made1)
            }
            timing["hostCreate"] = SidebarPerformanceLab.timed(20) { i in
                let host = SidebarNativeRowHost(rootView: hostRoot(ids[i % 2]))
                host.frame = frame
                cellBox.addSubview(host)
                host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
                made.append(host)
            }
            let reboundCell = made[0] as! SidebarSplitCellView
            timing["cellRebind"] = SidebarPerformanceLab.timed(20) { i in
                provider.configure(reboundCell, with: entry(ids[(i + 1) % 2]), environment: environment, rebinding: true)
                reboundCell.layoutSubtreeIfNeeded(); reboundCell.displayIfNeeded()
            }
            let reboundHost = made[20] as! SidebarNativeRowHost
            timing["hostRebind"] = SidebarPerformanceLab.timed(20) { i in
                reboundHost.rootView = hostRoot(ids[(i + 1) % 2])
                reboundHost.layoutSubtreeIfNeeded(); reboundHost.displayIfNeeded()
            }
            made.forEach { $0.removeFromSuperview() }
            await settle()
        }

        // Pixels: the cell against SplitRow in the same box and environment.
        var pixels: [String: Any] = [:]
        if let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let hostBox = NSView(frame: cellBox.frame.offsetBy(dx: 0, dy: CrackMetrics.rowHeight + 16))
            hostBox.wantsLayer = true
            strip.addSubview(hostBox)
            defer { hostBox.removeFromSuperview() }
            // Premultiplied RGBA: translucent pixels compare by what they show
            // (unpremultiplied PNG bytes magnify rounding at low alpha).
            func capture(_ view: NSView) -> NSBitmapImageRep? {
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: bitmap.pixelsWide,
                                                 pixelsHigh: bitmap.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0),
                      let context = NSGraphicsContext(bitmapImageRep: out) else { return nil }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                bitmap.draw(in: NSRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh))
                NSGraphicsContext.restoreGraphicsState()
                return out
            }
            func compare(_ name: String, _ id: UUID) async {
                await bind(id, rebinding: true)
                let reference = SidebarNativeRowHost(rootView: AnyView(
                    SplitRow(item: store.item(id)!, depth: 0, palette: provider.context.palette, section: .today,
                             rowState: ui.rowStates.state(for: id))
                        .frame(height: CrackMetrics.rowHeight)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .environment(\.self, environment).focusEffectDisabled()))
                reference.frame = frame
                hostBox.addSubview(reference)
                await settle(); await SidebarPerformanceLab.pause(0.2); await settle()
                guard let mine = capture(cellBox), let theirs = capture(hostBox) else {
                    pixels[name] = ["comparable": false]; reference.removeFromSuperview(); return
                }
                for (suffix, image) in [("cell", mine), ("swiftui", theirs)] {
                    try? image.representation(using: .png, properties: [:])?
                        .write(to: directory.appendingPathComponent("split-\(name)-\(suffix).png"))
                }
                pixels[name] = diff(mine, theirs, write: directory.appendingPathComponent("split-\(name)-diff.png"))
                reference.removeFromSuperview()
            }
            store.selectTab(other); ui.clearPicks(anchor: other)
            await compare("rest2", splitA.id)
            await compare("rest3", splitB.id)
            store.selectTab(a1); ui.clearPicks(anchor: ui.selectionRowID(for: a1, in: store))
            await compare("selected2", splitA.id)
            store.selectTab(other); ui.clearPicks(anchor: other)
            ui.pick(splitB.id, range: false, in: store)
            await compare("picked3", splitB.id)
            ui.clearPicks(anchor: other)
            store.rename(splitA.id, to: "Lab Split")
            await compare("custom", splitA.id)
            store.selectTab(a2); ui.clearPicks(anchor: ui.selectionRowID(for: a2, in: store))
            await compare("customSelected", splitA.id)
            store.rename(splitA.id, to: nil)
            store.selectTab(other); ui.clearPicks(anchor: other)
        }
        cell.removeFromSuperview()
        await settle()
        return ["checks": checks, "pixels": pixels, "timing": timing]
    }

    /// Forces SpaceSectionView to rebuild its native list, so the captures
    /// start from freshly mounted rows.
    private static func remount(ui: SidebarUIState, settle: () async -> Void) async {
        ui.pendingEmptyPaneID = UUID()
        await settle()
        ui.pendingEmptyPaneID = nil
        await settle()
    }

    private static func capture(_ view: NSView) -> NSBitmapImageRep? {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    private static func capturePixels(store: SidebarStore, ui: SidebarUIState, host: NSView,
                                      coordinator: SidebarHoverCoordinator, setPointer: (NSPoint?) -> Void,
                                      directory: URL, settle: () async -> Void) async -> [String: Any] {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Fixed rows by item: a hovered tab, a pinned tab that navigated to
        // another host (slash + subtitle), and an audible tab (speaker).
        let visibleTabs = SidebarPerformanceLab.nativeRows(host)
            .filter { store.item($0.itemID)?.isTab == true && !$0.bounds.intersection($0.visibleRect).isEmpty }
            .sorted { $0.convert(.zero, to: nil).y > $1.convert(.zero, to: nil).y }
            .map(\.itemID)
        guard visibleTabs.count >= 5 else { return ["skipped": "fewer than five visible tabs"] }
        let hovered = visibleTabs[2], navigated = visibleTabs[3], audible = visibleTabs[4]
        store.updateTab(navigated, url: "https://example.org/elsewhere")
        ui.audibleTabIDs.insert(audible)
        defer {
            if let saved = store.item(navigated)?.tab?.savedURL { store.updateTab(navigated, url: saved) }
            ui.audibleTabIDs.remove(audible)
        }
        func row(_ id: UUID) -> SidebarRowInteractionView? {
            SidebarPerformanceLab.nativeRows(host).first { $0.itemID == id && $0.window != nil }
        }
        func shots(_ label: String) async -> [String: NSBitmapImageRep] {
            setPointer(nil); coordinator.validatePointer(); coordinator.reconcile()
            await settle(); await SidebarPerformanceLab.pause(0.3); await settle()
            var result: [String: NSBitmapImageRep] = [:]
            result["rest"] = capture(host)
            // Deliver hover the way SidebarHoverCoordinator does.
            if let target = row(hovered) {
                target.onHover(true)
                await settle(); await SidebarPerformanceLab.pause(0.3); await settle()
                result["hover"] = capture(host)
                target.onHover(false)
            }
            if let target = row(navigated) {
                target.onHover(true)
                target.onLeadingHover?(true)
                await settle(); await SidebarPerformanceLab.pause(0.3); await settle()
                result["resetHover"] = capture(host)
                target.onLeadingHover?(false)
                target.onHover(false)
            }
            await settle(); await SidebarPerformanceLab.pause(0.3); await settle()
            for (name, image) in result {
                try? image.representation(using: .png, properties: [:])?
                    .write(to: directory.appendingPathComponent("\(label)-\(name).png"))
            }
            return result
        }
        await remount(ui: ui, settle: settle)
        let cells = await shots("cells")
        guard let reference = SidebarPerformanceLab.env["CRACK_SIDEBAR_LAB_CELL_REFERENCE"], !reference.isEmpty else {
            return ["captured": cells.keys.sorted()]
        }
        // Both sides are read back from PNG so their pixel formats match.
        func load(_ url: URL) -> NSBitmapImageRep? {
            (try? Data(contentsOf: url)).flatMap { NSBitmapImageRep(data: $0) }
        }
        var out: [String: Any] = ["reference": reference]
        for name in ["rest", "hover", "resetHover"] {
            guard let a = load(URL(fileURLWithPath: reference).appendingPathComponent("cells-\(name).png")),
                  let b = load(directory.appendingPathComponent("cells-\(name).png")) else {
                out[name] = ["comparable": false, "missing": true]; continue
            }
            out[name] = diff(a, b, write: directory.appendingPathComponent("diff-\(name).png"))
        }
        return out
    }

    /// Counts pixels whose RGBA channels differ by more than 8 / 255 and
    /// writes an amplified difference image.
    private static func diff(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, write url: URL) -> [String: Any] {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh,
              let pa = a.bitmapData, let pb = b.bitmapData,
              let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: a.pixelsWide, pixelsHigh: a.pixelsHigh,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let po = out.bitmapData else {
            return ["comparable": false, "a": "\(a.pixelsWide)x\(a.pixelsHigh)", "b": "\(b.pixelsWide)x\(b.pixelsHigh)"]
        }
        let spp = a.samplesPerPixel, bpr = a.bytesPerRow, bprB = b.bytesPerRow, bprO = out.bytesPerRow
        var differing = 0, maximum = 0
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in 0..<a.pixelsHigh {
            for x in 0..<a.pixelsWide {
                var delta = 0
                for c in 0..<min(spp, 4) {
                    delta = max(delta, abs(Int(pa[y * bpr + x * spp + c]) - Int(pb[y * bprB + x * b.samplesPerPixel + c])))
                }
                maximum = max(maximum, delta)
                let o = y * bprO + x * 4
                let v = UInt8(min(255, delta * 8))
                po[o] = v; po[o + 1] = v; po[o + 2] = v; po[o + 3] = 255
                if delta > 8 {
                    differing += 1
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        try? out.representation(using: .png, properties: [:])?.write(to: url)
        var result: [String: Any] = ["comparable": true, "pixels": a.pixelsWide * a.pixelsHigh,
                                     "differingPixels": differing, "maxChannelDelta": maximum]
        if differing > 0 { result["differingBounds"] = [minX, minY, maxX, maxY] }
        return result
    }
}
#endif
