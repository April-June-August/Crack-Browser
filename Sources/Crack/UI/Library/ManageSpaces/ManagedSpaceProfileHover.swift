import AppKit
import SwiftUI

/// The profile hover: a flipped background view with a key-window tracking
/// area, independent of the tap/drag gestures.
struct ManagedSpaceProfileHover: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onChange: onChange)
    }

    func makeNSView(context: Context) -> NSView {
        let view = ProfileHoverTrackingView()
        view.addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow,
                      .inVisibleRect, .enabledDuringMouseDrag],
            owner: context.coordinator,
            userInfo: nil
        ))
        return view
    }

    // The native representable installs its callback once in the coordinator;
    // its updateNSView is a no-op as well.
    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        for area in nsView.trackingAreas {
            nsView.removeTrackingArea(area)
        }
    }

    final class Coordinator: NSResponder {
        let onChange: (Bool) -> Void

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init()
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func mouseEntered(with event: NSEvent) {
            onChange(true)
        }

        override func mouseExited(with event: NSEvent) {
            onChange(false)
        }
    }
}

private final class ProfileHoverTrackingView: NSView {
    override var isFlipped: Bool { true }
}
