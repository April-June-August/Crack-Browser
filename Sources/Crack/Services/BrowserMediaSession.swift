import AppKit
import CrackCEF

/// Browser-process Chromium state, carried by Crack's private CEF adapter.
/// Values follow media_session.mojom; no DOM heuristic or audio redirection.
struct BrowserMediaState: Decodable, Equatable {
    var available = false
    var audible = false
    var muted = false
    var volume: Double?
    var pip = false
    var documentPiP = false
    var fullscreen = false
    var url = ""
    var sessionID: String?
    var status = 3
    var playing = false
    var controllable: Bool?
    var microphone: Int?
    var camera: Int?
    var contentTypes: [Int]?
    var actions: [Int]?
    var title: String?
    var artist: String?
    var origin: String?
    var routedURL: String?
    var autoPiPPermission: Int?
    var pipPlayPauseVisible: Bool?
    var pipNextTrackVisible: Bool?
    var pipPreviousTrackVisible: Bool?
    var pipMicrophoneVisible: Bool?
    var pipCameraVisible: Bool?
    var pipHangUpVisible: Bool?
    var duration: Double?
    var time: Double?
    var rate: Double?
    var sourceElementBoundsPhysical: Bounds?
    var sourceRootViewBoundsInScreenDIP: Bounds?
    var sourceDeviceScaleFactor: Double?
    struct Bounds: Decodable, Equatable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
        var rect: NSRect { NSRect(x: x, y: y, width: width, height: height) }
    }
    func supports(_ action: Int) -> Bool { actions?.contains(action) == true }
}

@MainActor
final class BrowserMediaSession {
    let id = UUID()
    private(set) var state = BrowserMediaState()
    private(set) var sidebarStateChanged = true
    private weak var browser: CrackBrowser?
    var onUpdate: ((BrowserMediaState) -> Void)?
    private var timer: Timer?
    private var pending = false
    private var stopped = false
    private var failed = false
    private var lastTrace: String?
    var volume: Double { state.volume ?? 1 }

    init(browser: CrackBrowser) {
        self.browser = browser
        // CEF adaptation cadence, not an Arc animation or eligibility constant.
        // The in-process API is bound to this browser and uses no network port.
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stop() {
        stopped = true
        timer?.invalidate()
        timer = nil
        onUpdate = nil
    }

    func refresh(completion: ((BrowserMediaState) -> Void)? = nil) {
        guard !stopped, let browser, !browser.isClosed, browser.isCreated else { return }
        // Explicit action refreshes must not depend on an older periodic sample.
        guard !pending || completion != nil else { return }
        pending = true
        browser.queryNativeMediaSession { [weak self] json, error in
            guard let self, !self.stopped else { return }
            self.pending = false
            guard error == nil, let data = json?.data(using: .utf8) else {
                if !self.failed { NSLog("Crack media adapter unavailable: %@", error ?? "Invalid native snapshot") }
                self.failed = true
                return
            }
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let decoded = object?["available"] as? Bool == false
                ? BrowserMediaState() : (try? JSONDecoder().decode(BrowserMediaState.self, from: data))
            guard let state = decoded else {
                if !self.failed { NSLog("Crack media adapter returned an invalid native snapshot") }
                self.failed = true
                return
            }
            self.failed = false
            let changed = self.state != state
            var previousSidebar = self.state
            var nextSidebar = state
            previousSidebar.time = nil; nextSidebar.time = nil
            previousSidebar.rate = nil; nextSidebar.rate = nil
            previousSidebar.duration = nil; nextSidebar.duration = nil
            self.sidebarStateChanged = previousSidebar != nextSidebar
            self.state = state
            self.trace(state)
            if changed { self.onUpdate?(state) }
            completion?(state)
        }
    }

    private func trace(_ state: BrowserMediaState) {
        guard Bundle.main.bundleIdentifier == "local.crack.test",
              ProcessInfo.processInfo.environment["CRACK_MEDIA_TRACE"] == "1" else { return }
        let features = "play:\(state.pipPlayPauseVisible ?? false),next:\(state.pipNextTrackVisible ?? false),previous:\(state.pipPreviousTrackVisible ?? false)"
        let geometry = state.pip ? " source=\(String(describing: state.sourceElementBoundsPhysical)) root=\(String(describing: state.sourceRootViewBoundsInScreenDIP)) scale=\(state.sourceDeviceScaleFactor ?? 0)" : ""
        let value = "session=\(id) status=\(state.status) playing=\(state.playing) audible=\(state.audible) muted=\(state.muted) pip=\(state.pip) volume=\(state.volume ?? 1) types=\(state.contentTypes ?? []) features=\(features)\(geometry)"
        guard value != lastTrace else { return }
        lastTrace = value
        NSLog("CrackMediaState %@", value)
    }

    func perform(_ action: String, seconds: Double? = nil, pause: Bool? = nil, volume: Double? = nil,
                 external: Bool? = nil, refreshAfter: Bool = true, completion: ((Bool) -> Void)? = nil) {
        guard !stopped, let browser, !browser.isClosed, let sessionID = state.sessionID else { completion?(false); return }
        var params: [String: Any] = ["sessionID": sessionID, "action": action]
        if let seconds, seconds.isFinite { params["seconds"] = seconds }
        if let pause { params["pause"] = pause }
        if let volume, volume.isFinite { params["volume"] = min(1, max(0, volume)) }
        if let external { params["external"] = external }
        PictureInPictureDiagnostics.log("media-action source=\(id) name=\(action) seconds=\(String(describing: seconds)) volume=\(String(describing: volume))")
        guard let data = try? JSONSerialization.data(withJSONObject: params),
              let json = String(data: data, encoding: .utf8) else { completion?(false); return }
        browser.sendDevToolsMethod("CrackMedia.action", params: json) { [weak self] json, error in
            var accepted = false
            if let error { NSLog("Crack media action failed: %@", error) }
            else if let data = json?.data(using: .utf8),
                    let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let error = result["error"] as? String { NSLog("Crack media action rejected: %@", error) }
                accepted = result["accepted"] as? Bool == true
            }
            completion?(accepted)
            if refreshAfter { self?.refresh() }
        }
    }
}
