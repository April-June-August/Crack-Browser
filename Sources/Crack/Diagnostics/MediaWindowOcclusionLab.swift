import AppKit

/// Actual WindowServer occlusion test for a test build.
/// It neither changes visibility flags nor posts synthetic lifecycle events.
@MainActor
final class MediaWindowOcclusionLab {
    static let shared = MediaWindowOcclusionLab()
    private var cover: OccluderWindow?
    private var resignObserver: NSObjectProtocol?
    private var ownerCloseObserver: NSObjectProtocol?
    private var generation = UUID()

    private init() {}

    /// This endpoint is dormant in normal use and accepts only a trace-enabled
    /// test build. The cover never becomes key.
    func handle(_ command: String, window: NSWindow?) {
        guard PictureInPictureDiagnostics.enabled else { return }
        if command == "clear" { clear(); return }
        guard let window else { return }
        switch command {
        case "onResign":
            clear()
            observeOwnerClose(window)
            let token = generation
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willResignActiveNotification, object: nil, queue: .main
            ) { [weak self, weak window] _ in
                // Let the product observer arm before ordering an opaque
                // cover over its exact browser window in this run-loop turn.
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, self.generation == token,
                          self.resignObserver != nil else { return }
                    self.removeResignObserver()
                    guard let window else { self.clear(); return }
                    self.showCover(over: window)
                }
            }
            PictureInPictureDiagnostics.log("occlusion-lab armed-on-resign browser=\(window.windowNumber)")
        case "cover":
            clear()
            observeOwnerClose(window)
            showCover(over: window)
        default:
            break
        }
    }

    private func showCover(over window: NSWindow) {
        guard let screen = window.screen else { clear(); return }
        let bounds = window.frame.insetBy(dx: -20, dy: -20).intersection(screen.frame)
        guard !bounds.isEmpty else { return }
        let cover = OccluderWindow(contentRect: bounds, styleMask: .borderless,
            backing: .buffered, defer: false)
        cover.isReleasedWhenClosed = false
        cover.isOpaque = true
        cover.backgroundColor = NSColor(calibratedWhite: 0.18, alpha: 1)
        cover.hasShadow = false
        cover.isMovable = false
        cover.ignoresMouseEvents = true
        cover.hidesOnDeactivate = false
        let label = NSTextField(labelWithString: "Crack media occlusion test")
        label.textColor = .white
        label.frame = CGRect(x: 30, y: 30, width: 350, height: 28)
        cover.contentView?.addSubview(label)
        self.cover = cover
        cover.orderFrontRegardless()
        PictureInPictureDiagnostics.log("occlusion-lab ordered browser=\(window.windowNumber) cover=\(cover.windowNumber) opaque=\(cover.isOpaque) key=\(cover.isKeyWindow) browserOcclusion=\(window.occlusionState.rawValue)")
    }

    private func removeResignObserver() {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
    }

    private func observeOwnerClose(_ window: NSWindow) {
        ownerCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.clear() }
        }
    }

    private func clear() {
        generation = UUID()
        removeResignObserver()
        if let ownerCloseObserver { NotificationCenter.default.removeObserver(ownerCloseObserver) }
        ownerCloseObserver = nil
        cover?.close()
        cover = nil
        PictureInPictureDiagnostics.log("occlusion-lab cleared")
    }

    private final class OccluderWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}
