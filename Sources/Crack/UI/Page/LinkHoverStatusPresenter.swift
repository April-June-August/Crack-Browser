import AppKit

/// Arc's controller uses separate debounce (visibility) and switchToLatest
/// (expansion) streams. The native pill lives in its CEF page's own window so
/// the within-window visual effect can sample the page beneath it.
@MainActor
final class LinkHoverStatusPresenter {
    static let visibilityDelay: TimeInterval = 0.5
    static let plainExpansionDelay: TimeInterval = 1.5
    static let inset: CGFloat = 10

    let view = LinkHoverStatusView(frame: .zero)
    private weak var sourceView: NSView?
    private weak var parentWindow: NSWindow?
    private weak var hostingView: NSView?
    private let mouseAvoidanceEnabled: Bool
    private var status = ""
    private var treatment = LinkHoverTreatment.regular
    private var policy = LinkHoverPolicy(optionCommandClickLittleCrackEnabled: true, shiftClickPeekEnabled: true)
    private var outcome: LinkHoverOutcome?
    private var visibilityWork: DispatchWorkItem?
    private var expansionWork: DispatchWorkItem?
    private var visibilityGeneration = 0
    private var expansionGeneration = 0
    private var animationID = UUID()
    private var eventMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var pinnedTrailing = false
    private(set) var isVisible = false

    init(mouseAvoidanceEnabled: Bool = false) {
        // Arc's feature metadata defaults status-pill-mouse-avoidance-enabled
        // to false. A remote experiment can enable its algorithm.
        self.mouseAvoidanceEnabled = mouseAvoidanceEnabled
        view.alphaValue = 0
        view.isHidden = true
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .mouseMoved]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideImmediately() }
        })
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSView.frameDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if name == NSView.frameDidChangeNotification {
                        guard let changed = note.object as? NSView,
                              let source = self.sourceView, source.isDescendant(of: changed) else { return }
                    } else {
                        guard let changed = note.object as? NSWindow, let parent = self.parentWindow,
                              changed === parent || changed === self.sourceView?.window || changed === self.root(of: parent) else { return }
                    }
                    self.reposition()
                }
            })
        }
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, (note.object as? NSWindow) === self.parentWindow else { return }
                self.hideImmediately()
            }
        })
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow, let parent = self.parentWindow,
                      self.root(of: window) !== self.root(of: parent) else { return }
                self.hideImmediately()
            }
        })
    }

    deinit {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        visibilityWork?.cancel()
        expansionWork?.cancel()
    }

    func update(status: String, sourceView: NSView, parentWindow: NSWindow,
                treatment: LinkHoverTreatment, policy: LinkHoverPolicy,
                overlayColor: NSColor?, appearance: NSAppearance? = nil,
                modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        if self.sourceView !== sourceView || self.parentWindow !== parentWindow {
            hideImmediately()
            self.sourceView = sourceView
            self.parentWindow = parentWindow
            sourceView.postsFrameChangedNotifications = true
        }
        self.treatment = treatment
        self.policy = policy
        view.overlayColor = overlayColor
        view.appearance = appearance
        attachToPageWindow()
        setStatus(status, modifiers: modifiers)
        reposition()
    }

    func configure(policy: LinkHoverPolicy, overlayColor: NSColor?, appearance: NSAppearance? = nil) {
        self.policy = policy
        view.overlayColor = overlayColor
        view.appearance = appearance
        setStatus(status, modifiers: NSEvent.modifierFlags)
    }

    private func setStatus(_ newStatus: String, modifiers: NSEvent.ModifierFlags) {
        // Arc only creates an explanation when Foundation can form a URL.
        let nextOutcome = !newStatus.isEmpty && URL(string: newStatus) != nil
            ? policy.outcome(for: modifiers, treatment: treatment) : nil
        guard newStatus != status || nextOutcome != outcome else { return }
        status = newStatus
        outcome = nextOutcome
        expansionGeneration += 1
        expansionWork?.cancel()
        expansionWork = nil
        if !status.isEmpty {
            let content = LinkHoverStatusContent.make(status: status, outcome: outcome)
            view.setContent(content.text, image: content.icon, preferredLineBreakMode: content.preferredLineBreakMode)
            // The old style remains until the delayed expansion fires. Only
            // hiding resets it to compact, as in StatusTextController.
            let generation = expansionGeneration
            let item = DispatchWorkItem { [weak self] in
                guard let self, generation == self.expansionGeneration, !self.status.isEmpty else { return }
                self.view.style = .expanded
                self.reposition()
            }
            expansionWork = item
            DispatchQueue.main.asyncAfter(deadline: .now() + (outcome == nil ? Self.plainExpansionDelay : 0), execute: item)
        }
        // removeDuplicates applies to the Base, then a Bool publisher is
        // debounced. Changing an explanation restarts the same 0.5s stream.
        visibilityGeneration += 1
        visibilityWork?.cancel()
        let generation = visibilityGeneration
        let show = !status.isEmpty
        let item = DispatchWorkItem { [weak self] in
            guard let self, generation == self.visibilityGeneration else { return }
            self.setVisible(show)
        }
        visibilityWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.visibilityDelay, execute: item)
        reposition()
    }

    private func setVisible(_ show: Bool) {
        guard parentWindow != nil, let sourceView, sourceView.window != nil else { hideImmediately(); return }
        animationID = UUID()
        let id = animationID
        isVisible = show
        if show {
            attachToPageWindow()
            view.isHidden = false
            reposition()
        }
        // Arc leaves the native NSAnimationContext duration/timing defaults in
        // place, sets allowsImplicitAnimation, and animates alphaValue.
        NSAnimationContext.runAnimationGroup { context in
            context.allowsImplicitAnimation = true
            view.animator().alphaValue = show ? 1 : 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.animationID == id, !show else { return }
                self.view.isHidden = true
                self.view.style = .compact
                self.pinnedTrailing = false
            }
        }
    }

    func hideImmediately() {
        visibilityGeneration += 1
        expansionGeneration += 1
        visibilityWork?.cancel(); visibilityWork = nil
        expansionWork?.cancel(); expansionWork = nil
        animationID = UUID()
        status = ""
        outcome = nil
        isVisible = false
        view.layer?.removeAllAnimations()
        view.alphaValue = 0
        view.style = .compact
        pinnedTrailing = false
        view.isHidden = true
        view.removeFromSuperview()
        hostingView = nil
        sourceView = nil
        parentWindow = nil
    }

    private func root(of window: NSWindow) -> NSWindow {
        var root = window
        while let parent = root.parent { root = parent }
        return root
    }

    private var pageFrame: NSRect? {
        guard let sourceView, let window = sourceView.window,
              !sourceView.isHiddenOrHasHiddenAncestor else { return nil }
        return window.convertToScreen(sourceView.convert(sourceView.bounds, to: nil))
    }

    private func attachToPageWindow() {
        guard let parentWindow, let host = parentWindow.contentView else { return }
        if hostingView !== host || view.superview !== host {
            view.removeFromSuperview()
            hostingView = host
            host.addSubview(view, positioned: .above, relativeTo: nil)
        } else if host.subviews.last !== view {
            host.addSubview(view, positioned: .above, relativeTo: nil)
        }
    }

    private func handle(_ event: NSEvent) {
        guard !status.isEmpty, let parentWindow, let key = NSApp.keyWindow,
              root(of: key) === root(of: parentWindow) else { return }
        if event.type == .flagsChanged {
            modifiersChanged(event.modifierFlags)
        } else if isVisible && mouseAvoidanceEnabled {
            reposition(avoiding: NSEvent.mouseLocation)
        }
    }

    func modifiersChanged(_ modifiers: NSEvent.ModifierFlags) {
        setStatus(status, modifiers: modifiers)
    }

    func reposition(avoiding pointer: NSPoint? = nil) {
        guard let pageFrame, let parentWindow,
              pageFrame.width > 2 * Self.inset, pageFrame.height > Self.inset else { return }
        attachToPageWindow()
        guard let hostingView else { return }
        let size = NSSize(width: min(view.fittingSize.width, pageFrame.width - 2 * Self.inset),
                          height: view.fittingSize.height)
        if isVisible && mouseAvoidanceEnabled {
            let pointer = pointer ?? NSEvent.mouseLocation
            let left = NSRect(x: pageFrame.minX, y: pageFrame.minY,
                              width: size.width + 20, height: 44)
            let right = NSRect(x: pageFrame.maxX - size.width - 20, y: pageFrame.minY,
                               width: size.width + 20, height: 44)
            let onLeft = left.contains(pointer), onRight = right.contains(pointer)
            if !(onLeft && onRight) { pinnedTrailing = onLeft }
        }
        let x = pinnedTrailing ? pageFrame.maxX - Self.inset - size.width : pageFrame.minX + Self.inset
        let screenRect = NSRect(x: x, y: pageFrame.minY + Self.inset,
                                width: size.width, height: size.height)
        view.frame = hostingView.convert(parentWindow.convertFromScreen(screenRect), from: nil)
        view.layoutSubtreeIfNeeded()
    }
}
