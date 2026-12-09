import Foundation

/// CEF single-bit types. Keep the request item and its source together even
/// when Chromium groups several entries into one decision.
struct SitePermissionDescriptor: Equatable {
    let type: UInt32
    let origin: String
    var protocolScheme: String? = nil
}

enum SitePermissionOrigin {
    static func webOrigin(_ input: String) -> String? {
        guard let components = URLComponents(string: input), let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = components.host, !host.isEmpty else { return nil }
        var origin = URLComponents()
        origin.scheme = scheme
        origin.host = host.lowercased()
        if let port = components.port, !(scheme == "http" && port == 80), !(scheme == "https" && port == 443) {
            origin.port = port
        }
        return origin.url?.absoluteString
    }

    static func detailsURL(_ input: String) -> String {
        let fallback = "chrome://settings/content"
        guard let origin = webOrigin(input),
              var components = URLComponents(string: fallback + "/siteDetails") else { return fallback }
        components.queryItems = [URLQueryItem(name: "site", value: origin)]
        return components.string ?? fallback
    }

    static func label(_ input: String) -> String {
        guard let url = URL(string: input), let host = url.host, !host.isEmpty else { return input }
        if let port = url.port { return "\(host):\(port)" }
        return host
    }
}

struct SitePermissionPromptContent: Equatable {
    let title: String
    let symbol: String

    init(items: [SitePermissionDescriptor], origin: String, embeddingOrigin: String, pageTitle: String) {
        let source = SitePermissionOrigin.webOrigin(origin)
        let isTopLevelSource = source != nil && source == SitePermissionOrigin.webOrigin(embeddingOrigin)
        let titleFromPage = pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let site = isTopLevelSource && !titleFromPage.isEmpty
            ? titleFromPage : (origin.isEmpty ? "this website" : SitePermissionOrigin.label(origin))
        if items.count == 1, let item = items.first {
            switch item.type {
            case 1 << 15: title = "Allow \(site) to send you notifications?"; symbol = "bell.fill"; return
            case 1 << 14: title = "Allow \(site) to download multiple files?"; symbol = "arrow.down.circle.fill"; return
            case 1 << 11: title = "Allow \(site) to know when you’re actively using this device?"; symbol = "hand.raised.fill"; return
            case 1 << 6: title = "Allow \(site) to store files on your device?"; symbol = "externaldrive.fill"; return
            case 1 << 19 where item.protocolScheme == "mailto":
                title = "Make \(site) your default mail app?"; symbol = "envelope.fill"; return
            default: break
            }
        }
        let types = items.map(\.type)
        if types.count == 2 && Set(types) == [1 << 2, 1 << 12] {
            title = "Allow \(site) to access your camera, microphone?"
            symbol = "video.fill"
        } else {
            let labels = types.map { Self.resource(for: $0).0 }
            if labels.isEmpty || labels.contains("unknown") {
                title = "Allow the requested access for \(site)?"
            } else {
                title = "Allow \(site) to access your \(labels.joined(separator: ", "))?"
            }
            symbol = types.count == 1 ? Self.resource(for: types[0]).1 : "hand.raised.fill"
        }
    }

    private static func resource(for type: UInt32) -> (String, String) {
        switch type {
        case 1 << 0: return ("AR", "arkit")
        case 1 << 1: return ("camera controls", "video.fill")
        case 1 << 2: return ("camera", "video.fill")
        case 1 << 3: return ("shared screen controls", "rectangle.on.rectangle")
        case 1 << 4: return ("clipboard", "doc.on.clipboard")
        case 1 << 5, 1 << 20: return ("storage", "externaldrive.fill")
        case 1 << 6: return ("storage", "externaldrive.fill")
        case 1 << 7: return ("local fonts", "textformat")
        case 1 << 8: return ("location", "location.fill")
        case 1 << 9: return ("hand tracking", "hand.raised.fill")
        case 1 << 10, 1 << 29: return ("identity provider login", "person.crop.circle.fill")
        case 1 << 11: return ("device activity", "hand.raised.fill")
        case 1 << 12: return ("microphone", "mic.fill")
        case 1 << 13: return ("MIDI devices", "pianokeys")
        case 1 << 14: return ("downloads", "arrow.down.circle.fill")
        case 1 << 15: return ("notifications", "bell.fill")
        case 1 << 16: return ("keyboard lock", "keyboard")
        case 1 << 17: return ("pointer lock", "cursorarrow")
        case 1 << 18: return ("protected media", "play.rectangle")
        case 1 << 19: return ("protocol handler", "link")
        case 1 << 21: return ("VR", "visionpro")
        case 1 << 22: return ("web app installation", "app.badge")
        case 1 << 23: return ("window management", "macwindow")
        case 1 << 24: return ("files", "folder.fill")
        case 1 << 25, 1 << 26: return ("local network", "network")
        case 1 << 27: return ("loopback network", "network")
        case 1 << 28: return ("sensors", "sensor.fill")
        default: return ("unknown", "hand.raised.fill")
        }
    }
}

enum SitePermissionSettingDisplay {
    // The native bridge translates these indices to the pinned engine's
    // content-settings enum. No raw Chromium enum ordinals cross into Swift.
    private static let entries: [(title: String, symbol: String)] = [
        ("Location", "location.fill"), ("Location", "location.fill"),
        ("Camera", "video.fill"), ("Camera Pan, Tilt and Zoom", "video.fill"),
        ("Microphone", "mic.fill"), ("Motion Sensors", "sensor.fill"),
        ("Notifications", "bell.fill"), ("JavaScript", "chevron.left.forwardslash.chevron.right"),
        ("Images", "photo"), ("Pop-ups and Redirects", "macwindow.on.rectangle"),
        ("Window Management", "macwindow"), ("Intrusive Ads", "rectangle.slash"),
        ("Background Sync", "arrow.trianglehead.clockwise"), ("Sound", "speaker.wave.2.fill"),
        ("Automatic Downloads", "arrow.down.circle.fill"), ("MIDI Devices", "pianokeys"),
        ("Clipboard", "doc.on.clipboard"), ("USB Devices", "cable.connector"),
        ("HID Devices", "gamecontroller"), ("Serial Ports", "cable.connector"),
        ("File Editing", "folder.fill"), ("Fonts", "textformat"),
        ("Bluetooth Devices", "antenna.radiowaves.left.and.right"),
        ("Bluetooth Scanning", "antenna.radiowaves.left.and.right"),
        ("Hand Tracking", "hand.raised.fill"), ("Virtual Reality", "visionpro"),
        ("Augmented Reality", "arkit"), ("Device Activity", "hand.raised.fill"),
        ("Third-party Sign-in", "person.crop.circle.fill"), ("Automatic Picture-In-Picture", "pip"),
        ("Shared Screen Controls", "rectangle.on.rectangle"), ("Automatic Full Screen", "arrow.up.left.and.arrow.down.right"),
        ("Keyboard Lock", "keyboard"), ("Pointer Lock", "cursorarrow"),
        ("Web App Installation", "app.badge"), ("Local Network", "network"), ("Loopback Network", "network"),
    ]

    static func forOrdinal(_ ordinal: Int) -> (title: String, symbol: String)? {
        entries.indices.contains(ordinal) ? entries[ordinal] : nil
    }
}

/// What the app settles with macOS before it passes the user's answer for a
/// prompt on to the engine.
enum SitePermissionSystemStep: Equatable {
    case none
    /// Ask macOS for the location permission first.
    case location

    /// Only an allowing answer to a prompt with a location entry asks macOS.
    /// Camera and microphone are left to the engine.
    static func before(types: [UInt32], allows: Bool) -> SitePermissionSystemStep {
        allows && types.contains(1 << 8) ? .location : .none
    }
}

/// How a macOS location authorization status is treated. The raw values are
/// those of CLAuthorizationStatus.
enum SystemLocationAuthorization {
    enum Outcome: Equatable {
        case authorized
        case denied
    }

    enum Step: Equatable {
        /// macOS has not been asked yet.
        case request
        case finished(Outcome, showsAlert: Bool)
    }

    /// Not determined asks macOS; restricted and denied end as denied and show
    /// the dialog that leads to the system settings; only "always" counts as
    /// authorized. Any other value ends as denied without a dialog.
    static func step(forStatus status: Int32) -> Step {
        switch status {
        case 0: return .request
        case 1, 2: return .finished(.denied, showsAlert: true)
        case 3: return .finished(.authorized, showsAlert: false)
        default: return .finished(.denied, showsAlert: false)
        }
    }

    /// The result once macOS has reported a status for the request.
    static func outcome(afterStatus status: Int32) -> Outcome {
        status == 3 ? .authorized : .denied
    }
}
