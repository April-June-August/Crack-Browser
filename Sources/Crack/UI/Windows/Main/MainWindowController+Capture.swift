import AppKit
import CrackCEF
import ObjectiveC
import SwiftUI
import UniformTypeIdentifiers

private var captureSessionKey: UInt8 = 0

/// Only explicitly isolated test builds retain bounded native event records.
/// Ordinary browser builds do not record pointer/key activity.
@MainActor
private enum PageCaptureDiagnostics {
    private static var count = 0
    static func record(_ phase: String, fields: [String: Any]) {
        guard Bundle.main.object(forInfoDictionaryKey: "CRACKIsolatedDataSubdirectory") != nil,
              Bundle.main.object(forInfoDictionaryKey: "CRACKLinkNavigationDiagnostics") as? Bool == true,
              count < 4096 else { return }
        count += 1
        var object = fields
        object["sequence"] = count; object["phase"] = phase
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(10)
        let url = AppPaths.file("capture-input.jsonl")
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd(); try? handle.write(contentsOf: data)
        } else { try? data.write(to: url) }
    }
}

/// A non-interactive backing view for the actual toolbar control. Retaining its
/// bounds across the asynchronous viewport capture avoids anchoring to a later
/// mouse event or to an unrelated corner of the page.
struct CaptureWindowAnchor: NSViewRepresentable {
    var paneTabID: UUID?
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) { view.paneTabID = paneTabID }

    final class Marker: NSView {
        var paneTabID: UUID?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension MainWindowController {
    private var existingCaptureSession: PageCaptureSession? {
        objc_getAssociatedObject(self, &captureSessionKey) as? PageCaptureSession
    }

    private var captureSession: PageCaptureSession {
        if let current = objc_getAssociatedObject(self, &captureSessionKey) as? PageCaptureSession { return current }
        let session = PageCaptureSession(owner: self)
        objc_setAssociatedObject(self, &captureSessionKey, session, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return session
    }

    func installCaptureGesture() { captureSession.installGesture() }
    func showPageCapture() { captureSession.begin(portrait: false) }
    func showPortraitCapture() { captureSession.begin(portrait: true) }
    var isPageCaptureActive: Bool { existingCaptureSession?.isActive == true }
    func ownsCaptureTransient(_ window: NSWindow?) -> Bool { existingCaptureSession?.owns(window) == true }
    func reconcilePageCapture() { existingCaptureSession?.reconcileContext() }
    func dismissPageCapture() { existingCaptureSession?.dismissCapture() }
}

/// CEF transport for Arc's two independent capture presentations. Capture pixels
/// come from the addressed browser's viewport, never from the desktop/window list.
@MainActor
final class PageCaptureSession: NSObject, NSPopoverDelegate, @preconcurrency NSSharingServicePickerDelegate {
    weak var owner: MainWindowController?
    private(set) var isActive = false
    private(set) var snapshot: NSImage?
    private(set) var sourceSize = NSSize.zero
    private weak var sourceBrowser: CrackBrowser?
    private weak var sourceWindow: NSWindow?
    private weak var sourceHostView: NSView?
    private var isPortraitCapture = false
    private var sourceFrame = NSRect.zero
    private var selectionOverlay: CaptureSelectionOverlay?
    private var resultOverlay: CapturedImageOverlay?
    private var portraitPopover: NSPopover?
    private weak var portraitAnchor: CaptureWindowAnchor.Marker?
    private var portraitAnchorPoint: NSPoint?
    private var toast: CaptureToastPanel?
    private var requestID = UUID()
    private var observers: [NSObjectProtocol] = []
    private var latestHover: NSPoint?
    private var isResolvingHover = false
    private var gestureInstalled = false
    private var gestureBindings: [ObjectIdentifier: PageCapturePanGestureBinding] = [:]
    private var ownerWindowCloseObserver: NSObjectProtocol?
    private var externalPan: PageCaptureExternalPan?
    private var sessionMonitor: Any?
    private var sourceTabID: UUID?
    private var sourcePeekIdentity: ObjectIdentifier?
    private var sourceSpaceID: UUID?
    private var sourcePaneIDs: [UUID] = []
    private var sourceURL = ""
    private var savePanel: NSSavePanel?
    private var sharePicker: NSSharingServicePicker?

    init(owner: MainWindowController) { self.owner = owner }

    func begin(portrait: Bool, browser requestedBrowser: CrackBrowser? = nil,
               sourceID: UUID? = nil, externalPan: PageCaptureExternalPan? = nil) {
        dismissCapture()
        guard let owner, let browser = requestedBrowser ?? owner.currentBrowser,
              browser.isCreated, !browser.isClosed else { return }
        let hostView = pageHostView(browser: browser)
        guard let window = portrait
            ? (browser.hostWindow ?? browser.containerView.window ?? owner.window)
            : hostView?.window else { return }
        let peek = owner.peek.flatMap { $0.browser === browser ? $0 : nil }
        let tabID = sourceID ?? peek?.session.parentID ?? owner.browsers.visibleTabID
        guard let tabID, owner.store.visiblePaneTabIDs(in: owner.store.focusedSpaceID).contains(tabID),
              peek == nil || peek?.session.parentID == tabID,
              peek != nil || owner.browsers.runtime(for: tabID)?.browser === browser else { return }
        sourceBrowser = browser
        sourceWindow = window
        sourceHostView = hostView
        isPortraitCapture = portrait
        sourceFrame = portrait ? portraitPageFrame(browser: browser, owner: owner)
            : hostView.map { pageFrame(hostView: $0) } ?? .zero
        guard sourceFrame.width > 0, sourceFrame.height > 0 else { return }
        isActive = true
        self.externalPan = externalPan
        sourceTabID = tabID
        sourcePeekIdentity = peek.map(ObjectIdentifier.init)
        sourceSpaceID = owner.store.focusedSpaceID
        sourcePaneIDs = owner.store.visiblePaneTabIDs(in: owner.store.focusedSpaceID)
        sourceURL = browser.currentURL
        recordInput("capture.began")
        installSessionMonitor()
        observeSourceWindow()
        if portrait {
            portraitAnchor = findPortraitAnchor(in: owner.shell, tabID: owner.browsers.visibleTabID)
            if let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp].contains(event.type) {
                portraitAnchorPoint = NSEvent.mouseLocation
            }
        }
        let id = UUID(); requestID = id
        takeSnapshot(browser) { [weak self, weak browser] image in
            guard let self, let browser, self.requestID == id else { return }
            self.reconcileContext()
            guard self.isActive, self.requestID == id else { return }
            guard self.sourceBrowser === browser, let image else {
                self.dismissCapture()
                return
            }
            self.snapshot = image
            self.sourceSize = self.sourceFrame.size
            image.size = self.sourceSize
            if portrait {
                self.presentPortrait()
            } else if self.externalPan != nil {
                self.replayGesture()
            } else {
                self.presentSelection()
            }
        }
    }

    private func pageHostView(browser: CrackBrowser) -> NSView? {
        // Chrome-style CEF owns a frameless page window. Alloy embeds its
        // container in the owner window. Both capture presentations must stay
        // in that actual page host; there is no outer-window/panel fallback.
        if let window = browser.hostWindow { return window.contentView }
        return browser.containerView.window == nil ? nil : browser.containerView
    }

    private func pageFrame(hostView: NSView) -> NSRect {
        guard let window = hostView.window else { return .zero }
        return window.convertToScreen(hostView.convert(hostView.bounds, to: nil))
    }

    // The independent full-window popover retains its existing anchor path.
    private func portraitPageFrame(browser: CrackBrowser, owner: MainWindowController) -> NSRect {
        if let host = browser.hostWindow { return host.frame }
        let anchor = browser.containerView.window != nil ? browser.containerView : owner.shell.webContainer
        guard let window = anchor.window else { return .zero }
        return window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
    }

    private func takeSnapshot(_ browser: CrackBrowser, completion: @escaping (NSImage?) -> Void) {
        browser.sendOneShotDevToolsMethod("Page.captureScreenshot", params: #"{"format":"png","fromSurface":true,"captureBeyondViewport":false}"#) { result, error in
            let image: NSImage? = result.flatMap { result in
                guard let object = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any],
                      let encoded = object["data"] as? String, let data = Data(base64Encoded: encoded) else { return nil }
                return NSImage(data: data)
            }
            Task { @MainActor in
                if let error { NSLog("Crack viewport capture: %@", error) }
                completion(image)
            }
        }
    }

    private func presentSelection() {
        guard selectionOverlay == nil, let host = sourceHostView,
              host.window === sourceWindow, let snapshot else { return }
        let overlay = CaptureSelectionOverlay(frame: host.bounds, image: snapshot)
        overlay.onCancel = { [weak self] in self?.dismissCapture(restoreFocus: true) }
        overlay.onHover = { [weak self] point in self?.resolveElement(at: point) }
        overlay.onCapture = { [weak self] rect in self?.capture(rect: rect) }
        selectionOverlay = overlay
        overlay.present(in: host)
        recordInput("capture.selection.presented")
    }

    func installGesture() {
        gestureInstalled = true
        reconcileGestureBindings()
    }

    private func reconcileGestureBindings() {
        guard gestureInstalled, let owner else { return }
        if ownerWindowCloseObserver == nil, let window = owner.window {
            ownerWindowCloseObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.uninstallGesture()
                    self?.dismissCapture()
                }
            }
        }
        let visibleIDs = Set(owner.browsers.visibleTabIDs)
            .intersection(owner.store.visiblePaneTabIDs(in: owner.store.focusedSpaceID))
        var hosts: [ObjectIdentifier: (UUID, CrackBrowser, NSView)] = [:]
        for id in visibleIDs {
            guard let browser = owner.browsers.runtime(for: id)?.browser,
                  browser.isCreated, !browser.isClosed else { continue }
            let view = browser.hostWindow?.contentView ?? browser.containerView
            guard view.window != nil else { continue }
            hosts[ObjectIdentifier(browser)] = (id, browser, view)
        }
        if let peek = owner.peek, let browser = peek.browser,
           browser.isCreated, !browser.isClosed,
           owner.store.visiblePaneTabIDs(in: owner.store.focusedSpaceID).contains(peek.session.parentID) {
            let view = browser.hostWindow?.contentView ?? browser.containerView
            if view.window != nil { hosts[ObjectIdentifier(browser)] = (peek.session.parentID, browser, view) }
        }
        for (id, binding) in gestureBindings {
            guard let (_, browser, view) = hosts[id],
                  binding.sourceIdentity == ObjectIdentifier(browser), binding.view === view else {
                if sourceBrowser.map(ObjectIdentifier.init) == id, externalPan != nil { dismissCapture() }
                binding.invalidate()
                gestureBindings.removeValue(forKey: id)
                continue
            }
        }
        for (id, host) in hosts where gestureBindings[id] == nil {
            let (sourceID, browser, view) = host
            gestureBindings[id] = PageCapturePanGestureBinding(sourceIdentity: ObjectIdentifier(browser), view: view,
                accepts: { [weak self, weak browser] event in
                    guard let self, let browser else { return false }
                    return self.acceptsGesture(event, sourceID: sourceID, browser: browser)
                }, receive: { [weak self, weak browser] recognizer in
                    guard let self, let browser else { return }
                    self.handleGesture(recognizer, sourceID: sourceID, browser: browser)
                })
        }
    }

    private func uninstallGesture() {
        gestureInstalled = false
        for binding in gestureBindings.values { binding.invalidate() }
        gestureBindings.removeAll()
        if let ownerWindowCloseObserver { NotificationCenter.default.removeObserver(ownerWindowCloseObserver) }
        ownerWindowCloseObserver = nil
    }

    /// Region capture is a subtree in the source page window. Include its
    /// source window and native sheet descendants while the browser family
    /// refreshes, without introducing a second key window for the capture.
    func owns(_ candidate: NSWindow?) -> Bool {
        var window = candidate
        while let current = window {
            if current === selectionOverlay?.window || current === resultOverlay?.window || current === savePanel
                || current === portraitPopover?.contentViewController?.view.window { return true }
            window = current.parent ?? current.sheetParent
        }
        return false
    }

    func reconcileContext() {
        reconcileGestureBindings()
        guard isActive, let owner else { return }
        guard let id = sourceTabID, let browser = sourceBrowser,
              browser.isCreated, !browser.isClosed,
              owner.store.focusedSpaceID == sourceSpaceID,
              owner.store.visiblePaneTabIDs(in: owner.store.focusedSpaceID) == sourcePaneIDs,
              (browser.hostWindow ?? browser.containerView.window ?? owner.window) === sourceWindow,
              browser.currentURL == sourceURL else {
            dismissCapture()
            return
        }
        if !isPortraitCapture {
            guard let host = sourceHostView, pageHostView(browser: browser) === host,
                  host.window === sourceWindow else { dismissCapture(); return }
        }
        if let sourcePeekIdentity {
            guard let peek = owner.peek, ObjectIdentifier(peek) == sourcePeekIdentity,
                  peek.session.parentID == id, peek.browser === browser else { dismissCapture(); return }
        } else {
            guard owner.browsers.visibleTabIDs.contains(id),
                  owner.browsers.runtime(for: id)?.browser === browser else { dismissCapture(); return }
        }
        // Native Split focus updates focusedContentID without cancelling the
        // Capture state. Ownership follows the still-visible source above,
        // rather than the independently focused pane.
    }

    private func installSessionMonitor() {
        sessionMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self else { return false }
                return self.handleSessionEvent(event) == nil
            }
            return consumed ? nil : event
        }
    }

    func handleSessionEvent(_ event: NSEvent) -> NSEvent? {
        guard event.type == .keyDown else { return event }
        recordInput("capture.keyDown", event: event)
        reconcileContext()
        guard isActive, savePanel == nil, sharePicker == nil else { return event }
        // Arc's ContentCaptureView monitor ignores Escape while the
        // external Began presentation remains hidden. Its first valid crop
        // reveals that view independently of CEF's asynchronous pixels.
        if event.keyCode == 53, externalPan?.surpassedThreshold == false {
            recordInput("capture.escape.hidden.pass", event: event)
            return event
        }
        // Native monitor does not require an addressed/focused window.
        // Mouse cancellation belongs to the source Capture views themselves.
        guard event.keyCode == 53 else { return event }
        recordInput("capture.escape.accepted", event: event)
        dismissCapture(restoreFocus: true)
        return nil
    }

    private func acceptsGesture(_ event: NSEvent, sourceID: UUID, browser: CrackBrowser) -> Bool {
        let isPeek = owner?.peek?.browser === browser && owner?.peek?.session.parentID == sourceID
        guard let owner, !owner.store.settings.dragToCaptureDisabled,
              event.modifierFlags.contains([.command, .shift]),
              owner.store.item(sourceID)?.isTab == true,
              owner.store.visiblePaneTabIDs(in: owner.store.focusedSpaceID).contains(sourceID),
              isPeek || (owner.browsers.visibleTabIDs.contains(sourceID)
                         && owner.browsers.runtime(for: sourceID)?.browser === browser),
              browser.isCreated, !browser.isClosed,
              let binding = gestureBindings[ObjectIdentifier(browser)], let view = binding.view,
              binding.sourceIdentity == ObjectIdentifier(browser),
              !view.isHiddenOrHasHiddenAncestor, event.window === view.window else { return false }
        return view.bounds.contains(view.convert(event.locationInWindow, from: nil))
    }

    private func handleGesture(_ recognizer: NSPanGestureRecognizer, sourceID: UUID, browser: CrackBrowser) {
        guard gestureBindings[ObjectIdentifier(browser)]?.recognizer === recognizer else { return }
        if recognizer.state != .changed { recordInput("capture.pan", panState: recognizer.state.rawValue) }
        switch recognizer.state {
        case .began:
            begin(portrait: false, browser: browser, sourceID: sourceID,
                  externalPan: PageCaptureExternalPan(beganLocationInWindow: recognizer.location(in: nil)))
        case .changed:
            reconcileContext()
            guard isActive, self.sourceTabID == sourceID, sourceBrowser === browser,
                  let window = sourceWindow, var pan = externalPan else { return }
            pan.change(to: recognizer.location(in: nil), bounds: NSRect(origin: .zero, size: sourceFrame.size)) { point in
                let screenPoint = window.convertPoint(toScreen: point)
                return NSPoint(x: screenPoint.x - self.sourceFrame.minX, y: self.sourceFrame.maxY - screenPoint.y)
            }
            externalPan = pan
            replayGesture()
        case .ended:
            reconcileContext()
            guard self.sourceTabID == sourceID, sourceBrowser === browser else { return }
            externalPan?.end()
            replayGesture()
        case .cancelled, .failed:
            guard self.sourceTabID == sourceID, sourceBrowser === browser, externalPan != nil else { return }
            dismissCapture()
        default: break
        }
    }

    private func replayGesture() {
        guard let pan = externalPan else { return }
        if pan.ended, !PageCaptureExternalPan.isValid(pan.rectangle) {
            dismissCapture()
            return
        }
        // Arc's external pan hides the capture view until its first valid
        // expanded crop, then keeps it visible through later Changed events.
        guard pan.surpassedThreshold, snapshot != nil else { return }
        presentSelection()
        selectionOverlay?.selectionView.setExternalDrag(rectangle: pan.rectangle)
        if pan.ended, let rect = pan.rectangle {
            externalPan = nil
            capture(rect: rect)
        }
    }

    private func observeSourceWindow() {
        guard let sourceWindow else { return }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: sourceWindow, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if self.isPortraitCapture, let owner = self.owner, let browser = self.sourceBrowser {
                        self.sourceFrame = self.portraitPageFrame(browser: browser, owner: owner)
                    } else if let host = self.sourceHostView {
                        self.sourceFrame = self.pageFrame(hostView: host)
                        self.selectionOverlay?.frame = host.bounds
                    }
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: sourceWindow, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.dismissCapture() }
        })
    }

    /// CEF adaptation of Arc's click-to-capture target lookup. DevTools supplies
    /// the actual DOM border box; there is no guessed list of HTML element types.
    private func resolveElement(at point: NSPoint) {
        latestHover = point
        guard !isResolvingHover, let browser = sourceBrowser else { return }
        isResolvingHover = true
        let id = requestID
        let point = latestHover!; latestHover = nil
        let params = #"{"x":\#(Int(point.x)),"y":\#(Int(point.y)),"includeUserAgentShadowDOM":true}"#
        browser.sendOneShotDevToolsMethod("DOM.getNodeForLocation", params: params) { [weak self, weak browser] result, _ in
            guard let result, let data = result.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let node = json["backendNodeId"] as? Int, let browser else {
                Task { @MainActor in self?.finishElementLookup(nil, id: id) }; return
            }
            browser.sendOneShotDevToolsMethod("DOM.getBoxModel", params: "{\"backendNodeId\":\(node)}") { result, _ in
                var rect: NSRect?
                if let result, let data = result.data(using: .utf8),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let model = json["model"] as? [String: Any], let border = model["border"] as? [Double], border.count == 8 {
                    let xs = stride(from: 0, to: 8, by: 2).map { border[$0] }
                    let ys = stride(from: 1, to: 8, by: 2).map { border[$0] }
                    rect = NSRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                }
                Task { @MainActor in self?.finishElementLookup(rect, id: id) }
            }
        }
    }

    private func finishElementLookup(_ rect: NSRect?, id: UUID) {
        guard requestID == id else { return }
        isResolvingHover = false
        selectionOverlay?.selectionView.hoveredRect = rect
        if let point = latestHover { resolveElement(at: point) }
    }

    private func capture(rect: NSRect) {
        guard let image = snapshot, let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              sourceSize.width > 0, sourceSize.height > 0 else { return }
        let clipped = rect.intersection(NSRect(origin: .zero, size: sourceSize))
        guard clipped.width > 0, clipped.height > 0 else { return }
        let sx = CGFloat(pixels.width) / sourceSize.width, sy = CGFloat(pixels.height) / sourceSize.height
        let pixelRect = NSRect(x: clipped.minX * sx, y: clipped.minY * sy,
                               width: clipped.width * sx, height: clipped.height * sy).integral
        guard let cropped = pixels.cropping(to: pixelRect) else { return }
        let result = NSImage(cgImage: cropped, size: clipped.size)
        selectionOverlay?.removeFromSuperview()
        presentResult(result, rect: clipped)
    }

    private func presentResult(_ image: NSImage, rect: NSRect) {
        guard let host = sourceHostView, host.window === sourceWindow else { return }
        resultOverlay?.removeFromSuperview()
        let screenRect = NSRect(x: sourceFrame.minX + rect.minX, y: sourceFrame.maxY - rect.maxY,
                                width: rect.width, height: rect.height)
        let overlay = CapturedImageOverlay(image: image, selectionFrame: screenRect, pageFrame: sourceFrame)
        overlay.onCancel = { [weak self] in self?.dismissCapture(restoreFocus: true) }
        overlay.onCopy = { [weak self] in self?.copy(image, showToast: false) }
        overlay.onSave = { [weak self] in self?.save(image) }
        overlay.onRetake = { [weak self] in self?.retake() }
        overlay.onShare = { [weak self] anchor in self?.share(image, from: anchor) }
        resultOverlay = overlay
        overlay.present(in: host)
        recordInput("capture.result.presented")
    }

    private func retake() {
        resultOverlay?.removeFromSuperview(); resultOverlay = nil
        guard let browser = sourceBrowser else { return }
        let id = requestID
        takeSnapshot(browser) { [weak self, weak browser] image in
            guard let self, let browser, self.requestID == id else { return }
            self.reconcileContext()
            guard self.isActive, self.requestID == id, self.sourceBrowser === browser, let image else { return }
            self.snapshot = image; image.size = self.sourceSize
            self.selectionOverlay?.selectionView.image = image
            self.selectionOverlay?.selectionView.reset()
            if let host = self.sourceHostView, host.window === self.sourceWindow {
                self.selectionOverlay?.present(in: host)
                self.recordInput("capture.selection.retaken")
            }
        }
    }

    private func presentPortrait() {
        guard let owner, let snapshot else { return }
        let tint = owner.browsers.visibleRuntime.flatMap { NSColor(hex: $0.backgroundColor) }
        let model = PortraitCaptureModel(snapshot: snapshot, tint: tint)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        // The capture presentation uses a dark surface independently of the
        // page/Space appearance, as in Arc.
        popover.appearance = NSAppearance(named: .darkAqua)
        let contentController = NSHostingController(rootView: PortraitCaptureView(model: model) { [weak self, weak popover] image in
            popover?.close()
            self?.copy(image, showToast: true)
        }.environment(\.colorScheme, .dark))
        popover.contentViewController = contentController
        // NSHostingController initially has a zero frame/preferredContentSize,
        // even when fittingSize is already 264×220. Position at the measured
        // size so the subsequent SwiftUI layout cannot move the arrow by half
        // the popover height after AppKit has anchored a zero-sized view.
        let contentSize = contentController.view.fittingSize
        contentController.view.setFrameSize(contentSize)
        contentController.preferredContentSize = contentSize
        popover.contentSize = contentSize
        portraitPopover = popover
        if let anchor = portraitAnchor, let window = anchor.window,
           let contentView = window.contentView, !anchor.isHiddenOrHasHiddenAncestor {
            // Resolve the SwiftUI marker once into the stable AppKit root view.
            // AppKitPlatformViewHost is an implementation-detail intermediate
            // view, not the coordinate system the popover should retain.
            let rect = contentView.convert(anchor.bounds, from: anchor)
            if ProcessInfo.processInfo.environment["CRACK_CAPTURE_GEOMETRY_LOG"] != nil {
                NSLog("Crack portrait geometry content=%@ marker=%@ root=%@ screen=%@",
                      NSStringFromSize(contentSize), NSStringFromRect(anchor.bounds),
                      NSStringFromRect(rect), NSStringFromRect(window.convertToScreen(rect)))
            }
            popover.show(relativeTo: rect, of: contentView, preferredEdge: .minY)
        } else {
            guard let anchor = owner.shell, let window = anchor.window else { return }
            let screenPoint = portraitAnchorPoint ?? NSPoint(x: sourceFrame.midX, y: sourceFrame.maxY)
            let point = anchor.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
            popover.show(relativeTo: NSRect(origin: point, size: NSSize(width: 1, height: 1)),
                         of: anchor, preferredEdge: .minY)
        }
    }

    private func findPortraitAnchor(in view: NSView, tabID: UUID?) -> CaptureWindowAnchor.Marker? {
        guard !view.isHiddenOrHasHiddenAncestor else { return nil }
        if let anchor = view as? CaptureWindowAnchor.Marker,
           anchor.paneTabID == nil || anchor.paneTabID == tabID { return anchor }
        for child in view.subviews {
            if let anchor = findPortraitAnchor(in: child, tabID: tabID) { return anchor }
        }
        return nil
    }

    private func copy(_ image: NSImage, showToast: Bool) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        if showToast, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
           let jpeg = bitmap.representation(using: .jpeg, properties: [:]) {
            NSPasteboard.general.setData(jpeg, forType: NSPasteboard.PasteboardType("public.jpeg"))
        }
        guard showToast, let owner, let url = temporaryFile(image) else { return }
        toast?.close()
        toast = CaptureToastPanel(owner: owner, fileURL: url) { [weak self] in self?.save(image) }
        toast?.present()
    }

    private func temporaryFile(_ image: NSImage) -> URL? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Crack Captures", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(UUID().uuidString + ".png")
            try png.write(to: url, options: .atomic)
            return url
        } catch { NSLog("Crack capture staging: %@", error.localizedDescription); return nil }
    }

    private func save(_ image: NSImage) {
        guard savePanel == nil, let source = temporaryFile(image), let window = sourceWindow else { return }
        let panel = NSSavePanel()
        savePanel = panel
        let id = requestID
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Capture.png"
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let destination = panel.url {
                do { try Data(contentsOf: source).write(to: destination, options: .atomic) }
                catch { NSLog("Crack capture save: %@", error.localizedDescription) }
            }
            guard let self, self.savePanel === panel else { return }
            self.savePanel = nil
            self.reconcileContext()
            if self.isActive, self.requestID == id { self.resultOverlay?.focusActions() }
        }
    }

    private func share(_ image: NSImage, from anchor: NSView) {
        guard let url = temporaryFile(image) else { return }
        let picker = NSSharingServicePicker(items: [url])
        sharePicker = picker
        picker.delegate = self
        picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        if sharePicker === sharingServicePicker { sharePicker = nil }
    }

    func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover, popover === portraitPopover else { return }
        dismissCapture()
    }

    deinit {
        MainActor.assumeIsolated {
            uninstallGesture()
            dismissCapture()
        }
    }

    func dismissCapture(restoreFocus: Bool = false) {
        if isActive { recordInput("capture.dismiss") }
        isActive = false
        requestID = UUID()
        if let sessionMonitor { NSEvent.removeMonitor(sessionMonitor); self.sessionMonitor = nil }
        externalPan = nil
        isResolvingHover = false; latestHover = nil
        if let panel = savePanel {
            savePanel = nil
            panel.sheetParent?.endSheet(panel, returnCode: .cancel)
        }
        sharePicker = nil
        selectionOverlay?.removeFromSuperview(); selectionOverlay = nil
        resultOverlay?.removeFromSuperview(); resultOverlay = nil
        let popover = portraitPopover; portraitPopover = nil; popover?.close()
        portraitAnchor = nil; portraitAnchorPoint = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        snapshot = nil
        sourceBrowser = nil; sourceWindow = nil; sourceHostView = nil
        isPortraitCapture = false
        sourceTabID = nil; sourcePeekIdentity = nil; sourceSpaceID = nil
        sourcePaneIDs.removeAll(); sourceURL = ""
        sourceFrame = .zero; sourceSize = .zero
        if restoreFocus {
            DispatchQueue.main.async { [weak owner] in owner?.focusVisiblePageIfBrowsing() }
        }
    }

    private func recordInput(_ phase: String, event: NSEvent? = nil, panState: Int? = nil) {
        PageCaptureDiagnostics.record(phase, fields: ["active": isActive,
            "externalPan": externalPan != nil, "snapshot": snapshot != nil,
            "selectionPanel": selectionOverlay != nil, "resultPanel": resultOverlay != nil,
            "presentation": "sourceHostOverlay",
            "selectionAttached": selectionOverlay?.superview === sourceHostView && selectionOverlay?.superview != nil,
            "resultAttached": resultOverlay?.superview === sourceHostView && resultOverlay?.superview != nil,
            "selectionWindow": selectionOverlay?.window?.windowNumber ?? 0,
            "resultWindow": resultOverlay?.window?.windowNumber ?? 0,
            "sourceWindow": sourceWindow?.windowNumber ?? 0, "ownerWindow": owner?.window?.windowNumber ?? 0,
            "keyWindow": NSApp.keyWindow?.windowNumber ?? 0, "eventWindow": event?.windowNumber ?? 0,
            "keyCode": event.map { Int($0.keyCode) } ?? -1,
            "modifiers": event.map { $0.modifierFlags.rawValue } ?? 0,
            "panState": panState ?? -1])
    }
}
