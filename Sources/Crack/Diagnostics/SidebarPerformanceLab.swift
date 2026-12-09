#if CRACK_SIDEBAR_LAB
import AppKit
import SwiftUI
import Darwin

/// Compiled only by scripts/build.sh with CRACK_SIDEBAR_LAB_BUILD=1. Uses the
/// shipping sidebar views and store, but does not initialize Chromium or import data.
@MainActor enum SidebarPerformanceLab {
    static let fm = FileManager.default
    static let env = ProcessInfo.processInfo.environment
    static var capturePaging = false
    static var pageFrames: [(position: CGFloat, mounted: Set<Int>)] = []
    static func recordPageFrame(position: CGFloat, mounted: Set<Int>) {
        if capturePaging { pageFrames.append((position, mounted)) }
    }
    static func trace(_ message: String) {
        guard env["CRACK_SIDEBAR_TRACE"] == "1" else { return }
        let url = AppPaths.file("sidebar-interaction-trace.log")
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        guard let file = try? FileHandle(forWritingTo: url) else { return }
        defer { try? file.close() }
        try? file.seekToEnd(); try? file.write(contentsOf: Data((message + "\n").utf8))
    }
    static func run() {
        do {
            NSApp.setActivationPolicy(env["CRACK_SIDEBAR_LAB_VISIBLE"] == "1" ? .accessory : .prohibited)
            if env["CRACK_SIDEBAR_LAB"] == "generate" { try generate(); return }
            guard let dir = env["CRACK_DATA_DIR"], fm.fileExists(atPath: dir + "/sidebar-lab.json") else {
                fatalError("The sidebar lab requires an explicitly generated, isolated CRACK_DATA_DIR")
            }
            if env["CRACK_SIDEBAR_LAB"] == "theme" { try SidebarThemeLab.run(); return }
            // Run the async diagnostic on AppKit's real event loop. Nesting
            // RunLoop.run inside a synchronous benchmark can leave native
            // outline animation completions and CA transactions uncommitted.
            var failure: Error?
            Task { @MainActor in
                do { try await benchmark() } catch { failure = error }
                NSApp.stop(nil)
                if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                                timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                    NSApp.postEvent(wake, atStart: false)
                }
            }
            NSApp.run()
            if let failure { throw failure }
        } catch { fputs("Sidebar lab failed: \(error)\n", stderr); exit(1) }
    }

    static func encode<T: Encodable>(_ value: T, to url: URL) throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        try e.encode(value).write(to: url, options: .atomic)
    }
    static func json(_ value: [String: Any], to url: URL) throws {
        try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
    }

    static func generate() throws {
        guard let path = env["CRACK_SIDEBAR_LAB_ROOT"] else { fatalError("Missing CRACK_SIDEBAR_LAB_ROOT") }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let page = root.appendingPathComponent("fixture.html")
        try "<!doctype html><meta charset=utf-8><title>CRACK Sidebar Lab</title><style>body{font:20px system-ui;padding:48px;background:#e8eced;color:#26343a}</style><h1>CRACK isolated sidebar lab</h1><p>18 Profiles · 21 Spaces · 18,000 pinned tabs · 1,000 folders · depth ≤ 3</p><p>A local synthetic page with no network requests.</p><p id=tab></p><script>document.querySelector('#tab').textContent=location.hash</script>".write(to: page, atomically: true, encoding: .utf8)
        for (name, profiles, spaces, pinned, folders, today) in [
            ("stress",18,21,18000,1000,420), ("flat-50",1,1,50,0,0),
            ("flat-500",1,1,500,0,0), ("flat-2000",1,1,2000,0,0),
            ("tree-2000",1,1,2000,49,20)] {
            let dir = root.appendingPathComponent(name, isDirectory: true)
            guard !fm.fileExists(atPath: dir.appendingPathComponent("sidebar.json").path) else { fatalError("Refusing to overwrite \(dir.path)") }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var items: [UUID: SidebarItem] = [:], ps: [BrowserProfile] = [], ss: [Space] = []
            var prefs = WindowPrefs(), folderIDs: [UUID] = []
            let date = Date(timeIntervalSince1970: 1793102400)
            func insert(_ item: SidebarItem) {
                var item = item; item.createdAt = date; items[item.id] = item
                if let parent = item.parentID { items[parent]!.children.append(item.id) }
            }
            for i in 0..<profiles {
                let id = i == 0 ? BrowserProfile.defaultID : UUID()
                let f = SidebarItem.container(.favorites(spaceID: id)); insert(f)
                ps.append(BrowserProfile(id: id, name: String(format: "LAB Profile %02d", i + 1), favoritesContainerID: f.id))
            }
            for i in 0..<spaces {
                let id = UUID(), profile = ps[i % ps.count]
                let p = SidebarItem.container(.pinned(spaceID: id)), t = SidebarItem.container(.today(spaceID: id))
                insert(p); insert(t)
                let space = Space(id: id, title: String(format: "LAB Space %02d", i + 1), emoji: "🧪", theme: SpaceTheme(colors: [ThemeColorWheel.standard[i % ThemeColorWheel.standard.count]], intensity: 0.8, noise: 0.15, appearance: "auto"), favoritesContainerID: profile.favoritesContainerID, pinnedContainerID: p.id, todayContainerID: t.id, createdAt: date, profileID: profile.id)
                ss.append(space)
                var localFolders: [UUID] = []
                let fc = folders / spaces + (i < folders % spaces ? 1 : 0)
                // Seven-node families: root, two children, and four grandchildren.
                for j in 0..<fc {
                    let offset = j % 7, start = j - offset
                    let parent: UUID = offset == 0 ? p.id : localFolders[start + (offset <= 2 ? 0 : (offset <= 4 ? 1 : 2))]
                    let folder = SidebarItem.folder(String(format: "Folder %02d-%03d", i + 1, j + 1), parent: parent)
                    insert(folder); localFolders.append(folder.id); folderIDs.append(folder.id)
                }
                let pc = pinned / spaces + (i < pinned % spaces ? 1 : 0)
                for j in 0..<pc {
                    let parent = localFolders.isEmpty || j % 5 == 0 ? p.id : localFolders[j % localFolders.count]
                    var tab = SidebarItem.tab(page.absoluteString + "#pinned-\(i + 1)-\(j + 1)", title: "Pinned \(i + 1) / \(j + 1)", parent: parent)
                    tab.title = String(format: "Pinned %02d-%05d", i + 1, j + 1); insert(tab)
                }
                for j in 0..<(today / spaces + (i < today % spaces ? 1 : 0)) {
                    let tab = SidebarItem.tab(page.absoluteString + "#today-\(i + 1)-\(j + 1)", title: "Today \(i + 1) / \(j + 1)", parent: t.id)
                    insert(tab)
                    if j == 0 { prefs.selectedTabPerSpace[id] = tab.id }
                }
            }
            prefs.focusedSpaceID = ss[0].id
            prefs.expandedItems = Dictionary(uniqueKeysWithValues: folderIDs.map { ($0, .expanded) })
            prefs.windowFrame = "{{180, 120}, {1200, 850}}"
            let doc = SidebarDocument(spaceOrder: ss.map(\.id), spaces: ss, items: items.values.sorted { $0.id.uuidString < $1.id.uuidString }, profiles: ps)
            var settings = AppSettings(); settings.hasSeenImportPrompt = true; settings.autoArchiveEnabled = false; settings.showToolbar = true
            try encode(doc, to: dir.appendingPathComponent("sidebar.json")); try encode(prefs, to: dir.appendingPathComponent("windows.json")); try encode(settings, to: dir.appendingPathComponent("settings.json"))
            let counts: [String: Any] = ["name": name, "profiles": profiles, "spaces": spaces, "pinnedTabs": pinned, "folders": folders, "maxFolderDepth": folders == 0 ? 0 : 3, "unpinnedTabs": today, "synthetic": true, "allFoldersInitiallyExpanded": true]
            try json(counts, to: dir.appendingPathComponent("sidebar-lab.json"))
        }
        print("Generated isolated fixtures at \(root.path)")
    }

    static func cpu() -> Double {
        var r = rusage(); getrusage(RUSAGE_SELF, &r)
        return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
    }
    static func peakMB() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r); return Double(r.ru_maxrss) / 1048576 }
    static func pump(_ seconds: Double = 0.015) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }
    static func pause(_ seconds: Double = 0.015) async {
        NSApp.updateWindows()
        CATransaction.flush()
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        NSApp.updateWindows()
        CATransaction.flush()
    }
    static func nativeRows(_ view: NSView) -> [SidebarRowInteractionView] {
        (view as? SidebarRowInteractionView).map { [$0] } ?? view.subviews.flatMap(nativeRows)
    }
    static func scrollViews(_ view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
    }
    /// Every scroll view, including those nested in another one (the Space
    /// pager's SidebarPagingScrollBridge contains each page's list).
    static func nestedScrollViews(_ view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(nestedScrollViews)
    }
    static func timed(_ count: Int, _ work: (Int) -> Void) -> [String: Double] {
        var samples: [Double] = [], cpuSamples: [Double] = []
        for i in 0..<count { let c = cpu(), t = CACurrentMediaTime(); work(i); samples.append((CACurrentMediaTime() - t) * 1000); cpuSamples.append((cpu() - c) * 1000) }
        samples.sort(); cpuSamples.sort()
        return ["samples": Double(count), "wallMedianMs": samples[count / 2], "wallP95Ms": samples[min(count - 1, Int(Double(count) * 0.95))], "cpuMedianMs": cpuSamples[count / 2], "cpuP95Ms": cpuSamples[min(count - 1, Int(Double(count) * 0.95))]]
    }

    static func timedAsync(_ count: Int, _ work: @MainActor (Int) async -> Void) async -> [String: Double] {
        var samples: [Double] = [], cpuSamples: [Double] = []
        for i in 0..<count {
            let c = cpu(), t = CACurrentMediaTime()
            await work(i)
            samples.append((CACurrentMediaTime() - t) * 1000)
            cpuSamples.append((cpu() - c) * 1000)
        }
        samples.sort(); cpuSamples.sort()
        return ["samples": Double(count), "wallMedianMs": samples[count / 2], "wallP95Ms": samples[min(count - 1, Int(Double(count) * 0.95))], "cpuMedianMs": cpuSamples[count / 2], "cpuP95Ms": cpuSamples[min(count - 1, Int(Double(count) * 0.95))]]
    }

    /// Which sidebar rows re-render for one selection change and for drag
    /// hover target changes (SidebarRowStateCenter acceptance). Counts are
    /// row body evaluations after the change has been laid out and drawn.
    static func rowRenderCounts(store: SidebarStore, ui: SidebarUIState, host: NSView, tabs: [UUID]) async -> [String: Any] {
        func settle() async {
            for _ in 0..<3 { host.layoutSubtreeIfNeeded(); host.displayIfNeeded(); await pause(0.05) }
        }
        func measure(_ change: () -> Void) async -> [String: Any] {
            await settle()
            SidebarRowRenderProbe.reset()
            let refreshes = ui.rowStates.refreshCount, deliveries = ui.rowStates.rowDeliveries
            change()
            await settle()
            let counts = SidebarRowRenderProbe.counts
            return ["renderedRows": counts.count, "bodyEvaluations": counts.values.reduce(0, +),
                    "rows": counts.keys.map(\.uuidString).sorted(),
                    "centerRefreshes": ui.rowStates.refreshCount - refreshes,
                    "rowStateDeliveries": ui.rowStates.rowDeliveries - deliveries]
        }
        var out: [String: Any] = ["mountedNativeRows": nativeRows(host).count, "liveRowStates": ui.rowStates.liveStateCount]
        guard tabs.count >= 3 else { return out }
        let a = tabs[0], b = tabs[1], dragged = tabs[2]
        store.selectTab(a)
        var select = await measure { store.selectTab(b) }
        select["expected"] = [a.uuidString, b.uuidString].sorted()
        select["passed"] = (select["rows"] as? [String]) == [a.uuidString, b.uuidString].sorted()
        out["selectTab"] = select
        let folders = nativeRows(host).map(\.itemID).filter { store.item($0)?.isFolder == true }
        ui.draggingID = dragged
        await settle()
        if folders.count >= 2 {
            let f = folders[0], g = folders[1]
            var enter = await measure { ui.listDrop = SidebarListDrop(draggedID: dragged, target: .into(f)) }
            enter["expected"] = [f.uuidString]
            enter["passed"] = (enter["rows"] as? [String]) == [f.uuidString]
            out["dragEnterFolder"] = enter
            var move = await measure { ui.listDrop = SidebarListDrop(draggedID: dragged, target: .into(g)) }
            move["expected"] = [f.uuidString, g.uuidString].sorted()
            move["passed"] = (move["rows"] as? [String]) == [f.uuidString, g.uuidString].sorted()
            out["dragMoveBetweenFolders"] = move
        }
        if let parent = store.item(dragged)?.parentID {
            ui.listDrop = SidebarListDrop(draggedID: dragged, target: .insert(parent: parent, index: 0))
            var insert = await measure {
                ui.listDrop = SidebarListDrop(draggedID: dragged, target: .insert(parent: parent, index: 1))
            }
            insert["expected"] = [String]()
            insert["passed"] = (insert["rows"] as? [String])?.isEmpty == true
            out["dragMoveInsertion"] = insert
        }
        ui.listDrop = nil
        ui.draggingID = nil
        await settle()
        return out
    }

    static func benchmark() async throws {
        let start = CACurrentMediaTime(), startCPU = cpu()
        let store = SidebarStore()
        let load: [String: Double] = ["wallMs": (CACurrentMediaTime() - start) * 1000, "cpuMs": (cpu() - startCPU) * 1000]
        var pointer: NSPoint?, active = Set<UUID>(), maximum = 0, deliveries = 0
        let coordinator = SidebarHoverCoordinator { _ in pointer }
        coordinator.didDeliverHover = { id, value in
            deliveries += 1
            if value { active.insert(id) } else { active.remove(id) }
            maximum = max(maximum, active.count); precondition(active.count <= 1, "Multiple hovered rows")
        }
        let ui = SidebarUIState(rowHover: coordinator), favicons = FaviconCache()
        let visibleWindow = env["CRACK_SIDEBAR_LAB_VISIBLE"] == "1"
        let origin: CGFloat = visibleWindow ? 20 : -10000
        let window = NSWindow(contentRect: NSRect(x: origin, y: origin, width: 328, height: 850), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let t = CACurrentMediaTime(), c = cpu()
        let host = NSHostingView(rootView: SidebarRootView().environment(store).environment(ui).environment(favicons).environment(KeyBindingRegistry(persistent: false)))
        window.contentView = host; window.orderFront(nil); await pause(0.2); host.layoutSubtreeIfNeeded(); host.displayIfNeeded(); await pause(0.1)
        let mount: [String: Double] = ["wallMs": (CACurrentMediaTime() - t) * 1000, "cpuMs": (cpu() - c) * 1000, "fixedSettlingMs": 300]
        func visible() -> [SidebarRowInteractionView] { nativeRows(host).filter { !$0.bounds.intersection($0.visibleRect).isEmpty }.sorted { $0.convert(.zero, to: nil).y > $1.convert(.zero, to: nil).y } }
        let nativeCount = nativeRows(host).count
        var result: [String: Any] = ["fixture": env["CRACK_DATA_DIR"]!, "mode": "production SidebarRootView / release, \(visibleWindow ? "visible" : "offscreen") NSHostingView, Chromium excluded", "visibleDiagnosticWindow": visibleWindow, "eventLoop": "NSApplication.run / MainActor async", "os": ProcessInfo.processInfo.operatingSystemVersionString, "storeLoad": load, "mount": mount, "nativeRowsAfterMount": nativeCount, "visibleRowsAfterMount": visible().count]
        result["resize"] = await timedAsync(12) { i in host.setFrameSize(NSSize(width: 328 + (i % 2) * 20, height: 850)); host.layoutSubtreeIfNeeded(); host.displayIfNeeded(); await pause(0.003) }
        let candidates = visible().filter { row in
            store.item(row.itemID)?.isTab == true && row.containsHover(at: row.convert(NSPoint(x: 35, y: row.bounds.midY), to: nil))
        }
        precondition(!candidates.isEmpty)
        result["hoverTransition"] = await timedAsync(40) { i in
            let row = candidates[i % candidates.count]
            pointer = row.convert(NSPoint(x: 35, y: row.bounds.midY), to: nil)
            coordinator.pointerMoved(over: row); coordinator.reconcile(); host.layoutSubtreeIfNeeded(); await pause(0.003)
            if active != [row.itemID] { fputs("Hover failed at sample \(i), active=\(active), expected=\(row.itemID), bounds=\(row.bounds), visible=\(row.visibleRect)\n", stderr); exit(2) }
        }
        let stable = candidates[0]
        pointer = stable.convert(NSPoint(x: 35, y: stable.bounds.midY), to: nil)
        coordinator.pointerMoved(over: stable); coordinator.reconcile(); await pause()
        let before = deliveries
        result["sameRow1000Events"] = timed(10) { _ in for _ in 0..<1000 { coordinator.pointerMoved(over: stable); coordinator.reconcile() } }
        precondition(deliveries == before, "Repeated hover sent callbacks")
        pointer = nil; coordinator.validatePointer(); coordinator.reconcile()
        if env["CRACK_SIDEBAR_LAB_RENDER_COUNTS"] == "1" {
            // No hovered row: a hovered tab shows its close button, whose
            // archive / close-and-keep-pinned form depends on the selection.
            await pause(0.1)
            result["rowRenderCounts"] = await rowRenderCounts(store: store, ui: ui, host: host, tabs: candidates.map(\.itemID))
        }
        if env["CRACK_SIDEBAR_LAB_CELLS"] == "1" {
            result["cells"] = await SidebarCellLab.run(store: store, ui: ui, host: host, coordinator: coordinator,
                                                       setPointer: { pointer = $0 })
            pointer = nil; coordinator.validatePointer(); coordinator.reconcile()
        }
        let scroll = scrollViews(host).first { $0.documentView != nil }!
        result["scroll"] = await timedAsync(30) { i in
            let clip = scroll.contentView
            let y = CGFloat(i + 1) * 125
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin)
            scroll.reflectScrolledClipView(clip); host.layoutSubtreeIfNeeded(); host.displayIfNeeded(); await pause(0.003)
        }
        result["selectTab"] = await timedAsync(12) { i in store.selectTab(candidates[i % candidates.count].itemID); host.layoutSubtreeIfNeeded(); await pause(0.003) }
        if store.orderedSpaces.count > 1 {
            result["switchSpace"] = await timedAsync(12) { i in store.focusSpace(store.orderedSpaces[i % store.orderedSpaces.count].id); host.layoutSubtreeIfNeeded(); await pause(0.5) }
            result["switchSpaceFixedSettlingMs"] = 500
            // P4 mechanisms (no window controller here, so pages jump without
            // the spring; counts show whether the shared caches are used).
            result["switchSpaceCaches"] = [
                "layoutComputations": SidebarListLayoutCache.computations,
                "windowCellPoolReuses": SidebarRowCellPool.pool(for: ui).reuses,
                "windowCellPoolSize": SidebarRowCellPool.pool(for: ui).count
            ]
        }
        if let folder = store.children(of: store.focusedSpace.pinnedContainerID).first(where: \.isFolder) {
            result["folderToggle"] = await timedAsync(12) { i in store.setExpanded(folder.id, i % 2 == 1); host.layoutSubtreeIfNeeded(); await pause(0.003) }
        }
        if env["CRACK_SIDEBAR_LAB_DRAG"] == "1" { result["dragUpdate"] = await dragUpdateSweep(store: store, ui: ui, host: host) }
        result["nativeRowsAfterScroll"] = nativeRows(host).count
        result["maximumHoveredRows"] = maximum; result["hoverCallbackDeliveries"] = deliveries; result["peakResidentMB"] = peakMB()
        result["totalWallSeconds"] = CACurrentMediaTime() - start
        if env["CRACK_SIDEBAR_LAB_VERIFY"] == "1" { result["regressions"] = await verify(store: store, ui: ui, host: host) }
        guard let out = env["CRACK_SIDEBAR_LAB_OUTPUT"] else { fatalError("Missing CRACK_SIDEBAR_LAB_OUTPUT") }
        try json(result, to: URL(fileURLWithPath: out)); print(String(data: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), encoding: .utf8)!)
        window.contentView = nil; window.close(); await pause()
    }
}
#endif
