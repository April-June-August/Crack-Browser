#if CRACK_SIDEBAR_LAB
import AppKit
import SwiftUI

/// Model and row-command checks for Arc's modifier-click and folder-pick
/// rules, run inside the sidebar lab with the production list mounted. The
/// pointer paths and the window-level actions (Option-click split, Reveal
/// Return) are covered by a real-window walkthrough.
@MainActor enum SidebarModifierLab {
    static func run(store: SidebarStore, ui: SidebarUIState, host: NSView,
                    settle: () async -> Void) async -> [String: Any] {
        var checks: [[String: Any]] = []
        func check(_ name: String, _ passed: Bool, _ detail: Any = "") {
            checks.append(["name": name, "passed": passed, "detail": "\(detail)"])
        }
        let space = store.focusedSpace
        let pinned = space.pinnedContainerID
        // Later lab stages (SidebarLabChecks) expect the lab's selection.
        let originalSelection = store.selectedTabID
        func tab(_ name: String, parent: UUID, index: Int) -> UUID {
            store.createTab(url: "about:blank#\(name)", title: name, in: space.id, select: false,
                            parent: parent, index: index).id
        }
        let p1 = tab("mod-p1", parent: pinned, index: 0)
        let folder = store.createFolder(named: "mod-folder", in: pinned, index: 1).id
        let c1 = tab("mod-c1", parent: folder, index: 0), c2 = tab("mod-c2", parent: folder, index: 1)
        let p2 = tab("mod-p2", parent: pinned, index: 2), p3 = tab("mod-p3", parent: pinned, index: 3)
        store.setExpanded(folder, true)
        await settle()
        func names(_ ids: Set<UUID>) -> [String] {
            ids.compactMap { store.item($0)?.displayTitle }.sorted()
        }

        // 1. A folder row joins a pick with other rows.
        store.selectTab(p1); ui.clearPicks(anchor: p1)
        ui.pick(folder, range: false, in: store)
        check("⌘ folder joins the current row", ui.multiSelection == [p1, folder], names(ui.multiSelection))
        // A lone folder empties, then the current row comes back: no picks.
        ui.pick(p1, range: false, in: store)
        check("a lone folder pick empties", ui.multiSelection.isEmpty && store.selectedTabID == p1, names(ui.multiSelection))
        // ⇧ range across the expanded folder includes the folder and its rows.
        store.selectTab(p1); ui.clearPicks(anchor: p1)
        ui.pick(p2, range: true, in: store)
        check("⇧ range includes a folder and its visible rows", ui.multiSelection == [p1, folder, c1, c2, p2],
              names(ui.multiSelection))
        // The group a drag/move carries leaves rows under a picked folder to it.
        check("a picked folder carries its subtree", ui.group(for: p1, in: store) == [p1, folder, p2],
              ui.group(for: p1, in: store).compactMap { store.item($0)?.displayTitle })
        check("close acts on picked tabs only", ui.closablePicks(in: store) == [p1, c1, c2, p2],
              names(ui.closablePicks(in: store)))

        // 2. The resolver: a group with a folder inserts, never splits, and
        // cannot drop inside the dragged folder.
        let savedFrames = ui.rowFrames
        SidebarListLayout(space: space, store: store).publishFrames(space: space, width: 320, ui: ui)
        let delegate = SidebarListDropDelegate(space: space, store: store, ui: ui, autoscroller: DragAutoscroller())
        if let target = ui.rowFrames[p3], let inner = ui.rowFrames[c2] {
            let centre = delegate.resolve(dragged: p1, at: CGPoint(x: target.midX + 4, y: target.midY))
            if case .split? = centre.target { check("a folder group never splits", false, centre.target as Any) }
            else { check("a folder group never splits", true, centre.target as Any) }
            let into = delegate.resolve(dragged: p1, at: CGPoint(x: inner.midX, y: inner.minY + 2))
            check("a folder group cannot drop inside the dragged folder", into.target == nil, into.target as Any)
            ui.clearPicks()
            let single = delegate.resolve(dragged: p1, at: CGPoint(x: target.midX + 4, y: target.midY))
            check("a single pinned tab over a pinned tab centre splits", single.target == .split(with: p3, leading: false),
                  single.target as Any)
        } else {
            check("resolver rows published", false)
        }
        ui.rowFrames = savedFrames

        // 3. Row commands with real NSEvents.
        let actions = SidebarActions()
        var split: [UUID] = []
        actions.openInSplitAsLastPane = { split.append($0) }
        func event(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags, clicks: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                               context: nil, eventNumber: 0, clickCount: clicks, pressure: 0)!
        }
        guard let p2Item = store.item(p2), let folderItem = store.item(folder) else {
            check("lab items exist", false); return ["checks": checks]
        }
        let commands = SidebarTabCommands(item: p2Item, section: .pinned, store: store, ui: ui, actions: actions,
                                          anchor: { nil })
        store.selectTab(p1); ui.clearPicks(anchor: p1)
        ui.pick(p3, range: false, in: store)
        let picks = ui.multiSelection
        commands.select(event(.leftMouseUp, .option))
        check("exactly ⌥ opens the row as the last pane", split == [p2] && store.selectedTabID == p1
              && ui.multiSelection == picks, "\(split.count) \(names(ui.multiSelection))")
        split = []
        commands.select(event(.leftMouseUp, [.option, .command]))
        commands.select(event(.leftMouseUp, [.option, .shift]))
        check("⌥⌘ and ⌥⇧ change nothing", split.isEmpty && store.selectedTabID == p1 && ui.multiSelection == picks,
              names(ui.multiSelection))
        commands.select(event(.leftMouseUp, .option, clicks: 2))
        check("⌥ double-click still renames", split.isEmpty && ui.renamingID == p2)
        ui.renamingID = nil
        check("the close button closes only its row", commands.closeGroup(isInMultiGroup: true) == [p2])

        // 4. Folder clicks: ⌘/⇧ pick, ⌥ and plain clicks toggle.
        let folderCommands = SidebarFolderCommands(item: folderItem, store: store, ui: ui, actions: actions,
                                                   iconAnchor: { nil }, showIconPicker: {})
        store.selectTab(p1); ui.clearPicks(anchor: p1)
        folderCommands.click(event(.leftMouseUp, .command), expanded: true)
        check("⌘-click picks a folder", ui.multiSelection == [p1, folder] && store.isExpanded(folder),
              names(ui.multiSelection))
        ui.clearPicks(anchor: p1)
        folderCommands.click(event(.leftMouseUp, [.command, .option]), expanded: true)
        check("⌥⌘-click on a folder changes nothing", ui.multiSelection.isEmpty && store.isExpanded(folder))
        folderCommands.click(event(.leftMouseUp, .option), expanded: true)
        check("⌥-click toggles a folder", !store.isExpanded(folder))
        store.setExpanded(folder, true)
        await settle()

        // 5. The middle button closes the row it presses.
        // A Today row (its close action archives it; a pinned row would
        // close and keep its pin through the window's actions), scrolled to
        // so it is mounted in any tier.
        let victim = store.createTab(url: "about:blank#mod-middle", title: "mod-middle", in: space.id, select: false,
                                     parent: space.todayContainerID, index: 0).id
        await settle()
        store.scrollToHighlightedSidebarItem(victim)
        await settle(); await settle()
        if let view = SidebarCellLab.all(SidebarRowInteractionView.self, in: host).first(where: { $0.itemID == victim }),
           view.window != nil,
           let cg = CGEvent(mouseEventSource: nil, mouseType: .otherMouseDown,
                            mouseCursorPosition: .zero, mouseButton: .center),
           let down = NSEvent(cgEvent: cg) {
            // The synthetic event has no row location, so the press itself
            // (hit test + otherMouseDown) is covered by the real-pointer
            // walkthrough; here the row's middle action is invoked directly.
            check("the row view has a middle action", view.onMiddleClick != nil && down.buttonNumber == 2)
            view.onMiddleClick?()
            await settle()
            check("the middle button closes the row", store.children(of: space.todayContainerID).allSatisfy { $0.id != victim })
        } else {
            check("middle-click row mounted", false)
        }

        // Cleanup: leave the lab data as it was.
        ui.clearPicks()
        for id in [p1, p2, p3, c1, c2] where store.item(id) != nil { store.archiveTab(id, reason: .manual) }
        if store.item(folder) != nil { store.deleteFolder(folder) }
        if store.item(victim) != nil { store.archiveTab(victim, reason: .manual) }
        store.selectTab(originalSelection.flatMap { store.item($0) != nil ? $0 : nil })
        ui.clearPicks()
        await settle()
        return ["checks": checks]
    }
}
#endif
