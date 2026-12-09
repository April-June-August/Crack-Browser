import AppKit
import Combine

/// WindowState+Lifecycle's bounded media-visibility observation. Arc arms it
/// when the application resigns, rather than observing every content window's
/// occlusion changes for the lifetime of a media session.
@MainActor
final class BrowserMediaWindowVisibilityObserver {
    private let windowProvider: @MainActor () -> NSWindow?
    private let keyWindowProvider: @MainActor () -> NSWindow?
    private let diagnostic: (@MainActor (String) -> Void)?
    private let onVisibilityChanged: @MainActor (Bool) -> Void
    private var lifecycleSubscriptions: Set<AnyCancellable> = []
    private var occlusionSubscription: AnyCancellable?
    private weak var observedWindow: NSWindow?
    private var observationID: UUID?
    private var emittedObservationID: UUID?
    private var stopped = false

    init(windowProvider: @escaping @MainActor () -> NSWindow?,
         keyWindowProvider: @escaping @MainActor () -> NSWindow? = { NSApp.keyWindow },
         diagnostic: (@MainActor (String) -> Void)? = nil,
         onVisibilityChanged: @escaping @MainActor (Bool) -> Void) {
        self.windowProvider = windowProvider
        self.keyWindowProvider = keyWindowProvider
        self.diagnostic = diagnostic
        self.onVisibilityChanged = onVisibilityChanged

        let center = NotificationCenter.default
        // Arc registers these selectors with object:nil. Do not impose an
        // NSApp-only sender filter on the application lifecycle notification.
        center.publisher(for: NSApplication.willResignActiveNotification)
            .sink { [weak self] notification in
                MainActor.assumeIsolated {
                    self?.applicationWillResignActive(notificationObject: notification.object)
                }
            }
            .store(in: &lifecycleSubscriptions)
        center.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] notification in
                MainActor.assumeIsolated {
                    self?.applicationDidBecomeActive(notificationObject: notification.object)
                }
            }
            .store(in: &lifecycleSubscriptions)
        center.publisher(for: NSWindow.willCloseNotification)
            .sink { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self, let closingWindow = notification.object as? NSWindow,
                          closingWindow === self.observedWindow || closingWindow === self.windowProvider() else { return }
                    self.stop()
                }
            }
            .store(in: &lifecycleSubscriptions)
    }

    /// Owner teardown and window close cancel silently. A cancelled timer or
    /// notification must not publish a delayed visibility change.
    func stop() {
        guard !stopped else { return }
        stopped = true
        trace("stop")
        cancelOcclusionObservation(reason: "stop")
        lifecycleSubscriptions.forEach { $0.cancel() }
        lifecycleSubscriptions.removeAll()
    }

    private func applicationWillResignActive(notificationObject: Any?) {
        guard !stopped else { return }
        trace("willResign notificationObject=\(notificationClass(notificationObject))")
        guard let window = windowProvider(), isBrowserKeyWindow(window) else {
            trace("willResign rejected=providerOrKey")
            return
        }
        guard window.occlusionState.contains(.visible) else {
            trace("willResign immediate visible=false", window: window)
            onVisibilityChanged(false)
            return
        }

        cancelOcclusionObservation(reason: "replace")
        let id = UUID()
        observationID = id
        emittedObservationID = nil
        observedWindow = window
        trace("arm", window: window)
        // The delayed publisher terminates the observation. It does not emit
        // a false visibility value at the end of the one-second interval.
        let expiry = Just(()).delay(for: .seconds(1), scheduler: DispatchQueue.main)
        let subscription = NotificationCenter.default
            .publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window)
            .filter { notification in
                guard let sender = notification.object as? NSWindow else { return false }
                return !sender.occlusionState.contains(.visible)
            }
            .first()
            .prefix(untilOutputFrom: expiry)
            .sink(receiveCompletion: { [weak self] _ in
                MainActor.assumeIsolated { self?.finishObservation(id) }
            }, receiveValue: { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.stopped, self.observationID == id,
                          let window, self.windowProvider() === window else { return }
                    self.emittedObservationID = id
                    self.trace("occlusion visible=false", window: window)
                    self.onVisibilityChanged(false)
                }
            })
        // A synchronous completion or a reentrant callback may already have
        // cancelled this generation before sink returns its cancellable.
        if observationID == id {
            occlusionSubscription = subscription
        } else {
            subscription.cancel()
        }
    }

    private func applicationDidBecomeActive(notificationObject: Any?) {
        guard !stopped else { return }
        trace("didActive notificationObject=\(notificationClass(notificationObject))")
        // Native cancellation precedes the window/key guard, including when
        // another browser window has become key in the meantime.
        cancelOcclusionObservation(reason: "resume")
        guard let window = windowProvider(), isBrowserKeyWindow(window) else {
            trace("didActive rejected=providerOrKey")
            return
        }
        trace("didActive visible=true", window: window)
        onVisibilityChanged(true)
    }

    private func cancelOcclusionObservation(reason: String) {
        trace("cancel reason=\(reason) pending=\(observationID != nil)", window: observedWindow)
        observationID = nil
        emittedObservationID = nil
        observedWindow = nil
        occlusionSubscription?.cancel()
        occlusionSubscription = nil
    }

    private func finishObservation(_ id: UUID) {
        guard observationID == id else { return }
        trace(emittedObservationID == id ? "complete reason=first" : "expiry", window: observedWindow)
        observationID = nil
        emittedObservationID = nil
        observedWindow = nil
        occlusionSubscription = nil
    }

    /// CEF transport adaptation: a webpage child NSWindow can be key while its
    /// browser container is not. Arc's provider returns one browser NSWindow.
    /// Accept only that browser's ancestry; a detached ProxyKeyWindow does not
    /// satisfy this test merely because it is the application's key window.
    private func isBrowserKeyWindow(_ window: NSWindow) -> Bool {
        if window.isKeyWindow { return true }
        var candidate = keyWindowProvider()
        var visited: Set<ObjectIdentifier> = []
        while let current = candidate, visited.insert(ObjectIdentifier(current)).inserted {
            if current === window { return true }
            candidate = current.parent
        }
        return false
    }

    private func notificationClass(_ object: Any?) -> String {
        object.map { String(reflecting: type(of: $0)) } ?? "nil"
    }

    /// Opt-in diagnostics contain window identity and flags only. Window
    /// titles, URLs, notification descriptions and user content are omitted.
    private func trace(_ event: String, window: NSWindow? = nil) {
        guard let diagnostic else { return }
        let provider = window ?? windowProvider()
        var chain: [String] = []
        var candidate = keyWindowProvider()
        var visited: Set<ObjectIdentifier> = []
        while let current = candidate, visited.insert(ObjectIdentifier(current)).inserted {
            chain.append("\(String(reflecting: type(of: current)))#\(current.windowNumber)")
            candidate = current.parent
        }
        let identity = provider.map { "\(String(reflecting: type(of: $0)))#\($0.windowNumber)" } ?? "nil"
        diagnostic("media-window-visibility event=\(event) provider=\(identity) mainIsKey=\(provider?.isKeyWindow ?? false) occlusion=\(provider?.occlusionState.rawValue ?? 0) keyChain=\(chain.joined(separator: ">"))")
    }
}
