#if CRACK_SIDEBAR_LAB
import AppKit

@MainActor enum CrackToastLab {
    static func run(main: MainWindowController) async {
        let output = ProcessInfo.processInfo.environment["CRACK_TOAST_LAB_OUTPUT"]
            ?? AppPaths.file("native-toast-checks.json").path
        let deadline = Date().addingTimeInterval(20)
        while (main.currentBrowser?.hostWindow == nil || main.currentBrowser?.isLoading != false), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        // The lab may launch in the background. A WindowServer hit probe and key/main
        // assertions need the window in front; wait for actual activation.
        let activationDeadline = Date().addingTimeInterval(60)
        while (!NSApp.isActive || NSApp.keyWindow == nil || NSApp.mainWindow == nil), Date() < activationDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let checks = await ConsumedShortcutHostLab.run(main: main)
        let report: [String: Any] = ["checks": checks, "passed": checks.allSatisfy { $0["passed"] as? Bool == true },
                                     "scope": "synthetic toast input; actual AppKit/SwiftUI windows above CEF; no synthetic engine ACK"]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: output), options: .atomic)
        }
    }
}
#endif
