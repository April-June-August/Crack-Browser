import AppKit
import SwiftUI

/// Isolated-build diagnostics for the actual ScrollView host. This deliberately
/// records AppKit's realized viewport instead of inferring it from row pixels.
struct ManagedSpaceScrollDiagnostics: NSViewRepresentable {
    let spaceID: UUID

    func makeNSView(context: Context) -> ManagedSpaceScrollDiagnosticView {
        ManagedSpaceScrollDiagnosticView(spaceID: spaceID)
    }

    func updateNSView(_ view: ManagedSpaceScrollDiagnosticView, context: Context) {
        view.spaceID = spaceID
        view.scheduleObservation()
    }
}

final class ManagedSpaceScrollDiagnosticView: NSView {
    var spaceID: UUID
    private var observationScheduled = false
    private var lastObservation: String?

    init(spaceID: UUID) {
        self.spaceID = spaceID
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        scheduleObservation()
    }
    override func layout() {
        super.layout()
        scheduleObservation()
    }

    private var enabled: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["CRACK_TRACE_MANAGE_SCROLL"] == "1"
            && (environment["CRACK_DATA_DIR"] != nil
                || Bundle.main.object(forInfoDictionaryKey: "CRACKIsolatedDataSubdirectory") != nil)
    }

    func scheduleObservation() {
        guard enabled, !observationScheduled else { return }
        observationScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.observationScheduled = false
            self.observeViewport()
        }
    }

    private func observeViewport() {
        guard enabled, window != nil, let scroll = enclosingScrollView else { return }
        let vertical = scroll.verticalScroller
        let observation = "space=\(spaceID.uuidString) class=\(NSStringFromClass(type(of: scroll))) "
            + "frame=\(NSStringFromRect(scroll.frame)) content=\(NSStringFromSize(scroll.contentSize)) "
            + "clip=\(NSStringFromRect(scroll.contentView.frame)) document=\(scroll.documentView.map { NSStringFromRect($0.frame) } ?? "nil") "
            + "style=\(scroll.scrollerStyle.rawValue) preferred=\(NSScroller.preferredScrollerStyle.rawValue) "
            + "hasVertical=\(scroll.hasVerticalScroller) hasHorizontal=\(scroll.hasHorizontalScroller) auto=\(scroll.autohidesScrollers) "
            + "verticalClass=\(vertical.map { NSStringFromClass(type(of: $0)) } ?? "nil") "
            + "verticalFrame=\(vertical.map { NSStringFromRect($0.frame) } ?? "nil") "
            + "verticalHidden=\(vertical.map { String($0.isHidden) } ?? "nil") "
            + "showScrollBars=\(UserDefaults.standard.string(forKey: "AppleShowScrollBars") ?? "unset")"
        guard observation != lastObservation else { return }
        lastObservation = observation
        NSLog("Manage scroll: %@", observation)
    }
}
