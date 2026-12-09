import AppKit
import CoreLocation

/// Asks macOS for the location permission after the user has allowed a page's
/// location request, before that answer reaches the engine. When macOS has
/// already refused, a dialog offers to open the system's location settings.
@MainActor
final class SystemLocationAuthorizer: NSObject, CLLocationManagerDelegate {
    static let shared = SystemLocationAuthorizer()

    static let settingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices"

    /// Created with the first request.
    private lazy var manager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        return manager
    }()
    private var waiting: [(SystemLocationAuthorization.Outcome) -> Void] = []

    /// `completion` runs once macOS has a decision: at once when it had one
    /// already, otherwise after the user has answered the system prompt.
    func requestAuthorization(alertWindow: NSWindow?,
                              completion: @escaping (SystemLocationAuthorization.Outcome) -> Void) {
        switch SystemLocationAuthorization.step(forStatus: manager.authorizationStatus.rawValue) {
        case .request:
            waiting.append(completion)
            manager.requestWhenInUseAuthorization()
        case .finished(let outcome, let showsAlert):
            if showsAlert { presentSettingsDialog(on: alertWindow) }
            completion(outcome)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus.rawValue
        Task { @MainActor in self.authorizationChanged(to: status) }
    }

    private func authorizationChanged(to status: Int32) {
        // A new location manager reports the undecided status once before the
        // user has answered; that report is not an answer.
        guard SystemLocationAuthorization.step(forStatus: status) != .request, !waiting.isEmpty else { return }
        let callbacks = waiting
        waiting = []
        let outcome = SystemLocationAuthorization.outcome(afterStatus: status)
        callbacks.forEach { $0(outcome) }
    }

    /// The dialog does not hold the request back: the caller continues while
    /// it is open.
    private func presentSettingsDialog(on window: NSWindow?) {
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Crack"
        let configuration = BrowserDialogConfiguration.locationPermissionNeeded(
            appName: appName, appIcon: NSApp.applicationIconImage)
        BrowserDialogPresenter.shared.present(configuration, for: window) { response in
            guard response == .primary, let url = URL(string: Self.settingsURL) else { return }
            NSWorkspace.shared.open(url)
        }
    }
}
