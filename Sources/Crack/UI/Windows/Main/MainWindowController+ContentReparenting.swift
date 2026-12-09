import AppKit

/// Arc's window content reparenting between standard windows that share one
/// sidebar. A sidebar tab's live page (one Chromium browser with its history,
/// DOM, scroll, form and media state) exists in one window at a time. The page
/// moves, without reloading, to the window that selects the tab or becomes key
/// while showing it. The window it leaves shows a placeholder snapshot while it
/// still shows the tab. When the holding window stops showing the tab, the page
/// returns to the window with the newest visible placeholder; when the holding
/// window closes, the page goes to a visible placeholder or else stays hidden
/// in another window. Incognito windows and Little Crack do not take part.
extension MainWindowController {
    /// Standard windows that share this window's sidebar.
    var reparentingPeers: [MainWindowController] {
        app.mainWindows.filter {
            ContentReparenting.isPeer(isSelf: $0 === self, selfIncognito: isIncognito, otherIncognito: $0.isIncognito,
                                      otherClosed: $0.closed, sharesSidebar: $0.store.sharesSidebarContent(with: store))
        }
    }

    /// The other window holding this tab's live page.
    func liveHolder(of id: UUID) -> MainWindowController? {
        reparentingPeers.first { $0.browsers.runtime(for: id) != nil }
    }

    /// The tab's live page, in this window or the one holding it. Reading it
    /// never moves the page (an AppleScript read does not reparent).
    func liveRuntime(for id: UUID) -> TabRuntime? {
        browsers.runtime(for: id) ?? liveHolder(of: id)?.browsers.runtime(for: id)
    }

    func shows(_ id: UUID) -> Bool { contentHandoff.displayedIDs.contains(id) }

    /// When this window's placeholder for a tab it shows was made.
    func visiblePlaceholderDate(for id: UUID) -> Date? {
        shows(id) ? contentHandoff.placeholders[id]?.creationDate : nil
    }

    // MARK: Refresh

    /// Before the panes are shown: a tab newly shown here (a selection, a
    /// Space switch) whose page another window holds is pulled over; a tab
    /// still shown here keeps its placeholder. A placeholder whose page is no
    /// longer live anywhere is dropped, and this window loads the tab itself.
    func prepareContentForDisplay(_ displayed: [UUID]) {
        contentHandoff.placeholders = contentHandoff.placeholders.filter { store.item($0.key)?.isTab == true }
        let plan = ContentReparenting.preparation(
            displayed: displayed, previouslyDisplayed: Set(contentHandoff.displayedIDs),
            placeholders: Set(contentHandoff.placeholders.keys),
            holdsPage: { browsers.runtime(for: $0) != nil }, heldElsewhere: { liveHolder(of: $0) != nil })
        for id in plan.drop { contentHandoff.placeholders[id] = nil }
        for id in plan.take {
            if let holder = liveHolder(of: id) { takeContent(id, from: holder, trigger: .itemSelected) }
        }
        browsers.placeholderIDs = Set(contentHandoff.placeholders.keys)
    }

    /// After the panes are shown: a page this window held and no longer shows
    /// goes to the window with the newest visible placeholder for it.
    func contentDidChangeDisplay(_ displayed: [UUID]) {
        let departed = ContentReparenting.departed(previouslyDisplayed: contentHandoff.displayedIDs, displayed: displayed,
                                                   holdsPage: { browsers.runtime(for: $0) != nil })
        contentHandoff.displayedIDs = displayed
        for id in departed {
            guard let target = ContentReparenting.newestPlaceholder(among: reparentingPeers,
                                                                    placeholderDate: { $0.visiblePlaceholderDate(for: id) })
            else { continue }
            if target.takeContent(id, from: self, trigger: .itemDeselected) { target.scheduleReparentingRefresh() }
        }
        updateContentPlaceholders()
    }

    func updateContentPlaceholders() {
        guard let shell else { return }
        for card in shell.paneCards {
            let placeholder = browsers.runtime(for: card.tabID) == nil ? contentHandoff.placeholders[card.tabID] : nil
            card.setContentPlaceholder(identity: placeholder?.identity, snapshot: placeholder?.snapshot)
        }
    }

    // MARK: Transfer

    /// Moves `id`'s live page from `source` into this window.
    @discardableResult
    func takeContent(_ id: UUID, from source: MainWindowController, trigger: ContentReparentingTrigger) -> Bool {
        guard source !== self, !closed, store.item(id)?.isTab == true,
              source.browsers.canTransferRuntime(id) else { return false }
        if trigger.leavesPlaceholder(visibleInSource: source.browsers.visibleTabIDs.contains(id)) {
            source.beginPlaceholder(for: id)
        }
        let companions = source.releaseContentCompanions(for: id)
        guard let content = source.browsers.detachRuntime(id) else {
            source.contentHandoff.placeholders[id] = nil
            source.receiveContentCompanions(companions, for: id)
            return false
        }
        contentHandoff.placeholders[id] = nil
        browsers.placeholderIDs.remove(id)
        browsers.attachRuntime(content)
        receiveContentCompanions(companions, for: id)
        if trigger.pausesMedia(destinationShows: shows(id)) { browsers.pauseMedia(for: id) }
        source.scheduleReparentingRefresh()
        if companions.peek != nil { scheduleReparentingRefresh() }
        return true
    }

    /// The source keeps a snapshot of the page it is giving away.
    private func beginPlaceholder(for id: UUID) {
        let placeholder = WindowContentHandoffState.Placeholder()
        contentHandoff.placeholders[id] = placeholder
        guard let browser = browsers.runtime(for: id)?.browser, let area = shell.card(for: id)?.webArea,
              !area.bounds.isEmpty else { return }
        let scale = window?.backingScaleFactor ?? 2
        let size = NSSize(width: area.bounds.width * scale, height: area.bounds.height * scale)
        TabSwitcherSnapshots.captureViewport(of: browser, maximumPixelSize: size) { [weak self] image in
            MainActor.assumeIsolated {
                guard let self, let image, self.contentHandoff.placeholders[id]?.identity == placeholder.identity else { return }
                self.contentHandoff.placeholders[id]?.snapshot = image
                self.updateContentPlaceholders()
            }
        }
    }

    func scheduleReparentingRefresh() {
        guard !contentHandoff.refreshScheduled else { return }
        contentHandoff.refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.contentHandoff.refreshScheduled = false
            self.refresh()
        }
    }

    // MARK: Entry points

    /// A window that becomes key takes over the pages it shows.
    func takeDisplayedContentOnBecomingKey() {
        var took = false
        for id in contentHandoff.displayedIDs where browsers.runtime(for: id) == nil {
            if let holder = liveHolder(of: id), takeContent(id, from: holder, trigger: .itemSelected) { took = true }
        }
        if took { refresh() }
    }

    /// AppleScript `select` reparents even when the tab is already selected,
    /// without activating the window.
    func takeSelectedContentForScript() {
        guard let id = store.selectedTabID, browsers.runtime(for: id) == nil,
              let holder = liveHolder(of: id), takeContent(id, from: holder, trigger: .itemSelected) else { return }
        refresh()
    }

    /// Before a command acts on the selected tab's page in this window.
    func takeContentIfHeldElsewhere(_ id: UUID) {
        guard browsers.runtime(for: id) == nil, let holder = liveHolder(of: id),
              takeContent(id, from: holder, trigger: .itemSelected) else { return }
        refresh()
    }

    /// A closing window hands each live page on: to the window with the newest
    /// visible placeholder, or else to another window that keeps it hidden.
    func handOffContentBeforeClosing() {
        guard !app.isQuitting else { return }
        let order = NSApp.orderedWindows
        for id in Array(browsers.runtimes.keys) where store.item(id)?.isTab == true {
            let peers = reparentingPeers
            guard !peers.isEmpty else { return }
            let target = ContentReparenting.closingDestination(
                peers: peers, placeholderDate: { $0.visiblePlaceholderDate(for: id) },
                orderIndex: { peer in peer.window.flatMap { order.firstIndex(of: $0) } })
            if let target, target.takeContent(id, from: self, trigger: .sourceWindowClosed) {
                target.scheduleReparentingRefresh()
            }
        }
    }

    /// A page torn down in its holder (a closed or reset pinned tab, a page
    /// that closed itself) invalidates the placeholders shown for it.
    func contentWasUnloaded(_ id: UUID) {
        for peer in reparentingPeers where peer.contentHandoff.placeholders[id] != nil {
            peer.scheduleReparentingRefresh()
        }
    }

    /// Unloads the tab's live page wherever it is.
    func unloadLiveContent(_ id: UUID) {
        browsers.unload(id)
        liveHolder(of: id)?.browsers.unload(id)
    }

    // MARK: Sidebar

    func reparentingRuntimeSetDidChange() {
        updateLiveElsewhere()
        for peer in reparentingPeers { peer.updateLiveElsewhere() }
    }

    func updateLiveElsewhere() {
        guard browsers != nil else { return }
        let ids = ContentReparenting.liveElsewhere(own: Set(browsers.runtimes.keys),
                                                   peers: reparentingPeers.map { Set($0.browsers.runtimes.keys) })
        if sidebarUI.liveElsewhereTabIDs != ids { sidebarUI.liveElsewhereTabIDs = ids }
    }
}
