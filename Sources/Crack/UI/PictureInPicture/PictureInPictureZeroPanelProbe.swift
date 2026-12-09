import AppKit
import SwiftUI

/// Test-only diagnostic of the zero-panel attachment sequence. It never
/// changes the Picture in Picture panel, PiP policy, preferences or key/main window.
/// The caller must explicitly opt in while it owns the actual UI test.
@MainActor
enum PictureInPictureZeroPanelProbe {
    private static var didRun = false

    static func runOnceIfRequested() {
        guard !didRun,
              Bundle.main.bundleIdentifier == "local.crack.test",
              ProcessInfo.processInfo.environment["CRACK_MEDIA_TRACE"] == "1",
              ProcessInfo.processInfo.environment["CRACK_PIP_ZERO_PANEL_PROBE"] == "1" else { return }
        didRun = true
        let state = ProbeState()
        let video = NSView(frame: .zero)
        let hosting = NSHostingView(rootView: ProbeBody(state: state))
        let content = ProbeContent(frame: .zero)
        content.addSubview(video)
        content.addSubview(hosting)
        let wrapper = ProbeWrapper(frame: .zero)
        wrapper.addSubview(content)
        let host = ProbeHost(frame: .zero)
        host.wantsLayer = true
        host.addSubview(wrapper)
        let panel = ProbePanel(contentRect: .zero, styleMask: NSWindow.StyleMask(rawValue: 0x88),
            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = NSWindow.CollectionBehavior(rawValue: 0x104)
        panel.level = .floating
        panel.isMovableByWindowBackground = false
        panel.ignoresMouseEvents = true
        var records = 0
        func frame(_ r: CGRect) -> [Double] { [r.minX, r.minY, r.width, r.height] }
        func record(_ stage: String) {
            guard records < 24 else { return }
            records += 1
            let row: [String: Any] = [
                "stage": stage, "uptime": ProcessInfo.processInfo.systemUptime,
                "windowNumber": panel.windowNumber, "visible": panel.isVisible,
                "key": panel.isKeyWindow, "main": panel.isMainWindow,
                "animationBehavior": panel.animationBehavior.rawValue,
                "floating": panel.isFloatingPanel,
                "windowFrame": frame(panel.frame),
                "screenFrame": panel.screen.map { frame($0.frame) } as Any? ?? NSNull(),
                "hostWindowMatches": host.window === panel,
                "hostFrame": frame(host.frame), "hostBounds": frame(host.bounds),
                "wrapperFrame": frame(wrapper.frame), "wrapperBounds": frame(wrapper.bounds),
                "contentFrame": frame(content.frame), "contentBounds": frame(content.bounds),
                "hostingFrame": frame(hosting.frame), "hostingBounds": frame(hosting.bounds)
            ]
            if let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]),
               let text = String(data: data, encoding: .utf8) {
                PictureInPictureDiagnostics.log("pip-zero-panel-probe \(text)")
            }
        }
        defer {
            host.record = nil
            panel.orderOut(nil)
            record("orderedOut")
            panel.close()
            record("closed")
        }
        host.record = { record($0) }
        record("beforeAttach")
        panel.contentView = host
        record("afterAttach")
        // Native construction updates constraints/content-frame state but does
        // not force the overlay's initial SwiftUI layout. Preserve that order.
        panel.minSize = CGSize(width: 224, height: 126)
        record("beforeOrderAbove")
        panel.order(.above, relativeTo: 0)
        record("afterOrderAbove")
        PictureInPictureDiagnostics.log("pip-zero-panel-probe-gate screenNil=\(panel.screen == nil) reduceMotion=\(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)")
    }
}

@MainActor private final class ProbePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor private final class ProbeState: ObservableObject {
    @Published var interaction = PictureInPictureWindowInteraction.settled
}

private struct ProbeBody: View {
    @ObservedObject var state: ProbeState
    var body: some View {
        GeometryReader { geometry in
            Color.clear.onReceive(state.$interaction) { incoming in
                PictureInPictureDiagnostics.log("pip-zero-panel-probe-geometry incoming=\(incoming.rawValue) width=\(geometry.size.width) height=\(geometry.size.height)")
            }
        }
    }
}

/// Normal, unengaged/no-fullbleed subset of the NSView host layout.
/// This diagnostic intentionally contains no spring or product decision.
@MainActor private final class ProbeHost: NSView {
    var record: ((String) -> Void)?
    private var applying = false
    override func layout() {
        super.layout()
        guard !applying, let window else { return }
        applying = true
        defer { applying = false }
        record?("hostLayoutBeforeFrame")
        let logical = CGRect(x: 0, y: 0, width: 320, height: 180)
        if window.frame != logical { window.setFrame(logical, display: true) }
        subviews.first?.frame = CGRect(origin: .zero, size: logical.size)
        record?("hostLayoutAfterFrame")
    }
}

@MainActor private final class ProbeWrapper: NSView {
    override func layout() { super.layout(); subviews.first?.frame = bounds }
}

@MainActor private final class ProbeContent: NSView {
    override func layout() { super.layout(); for child in subviews { child.frame = bounds } }
}
