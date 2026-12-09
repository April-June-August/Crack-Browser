import AppKit
import SwiftUI

/// A native title-bar target for empty SwiftUI layout space. A SwiftUI tap
/// recognizer can consume background drags once the shell is the key window.
struct WindowDragArea: NSViewRepresentable {
    var onDoubleClick: () -> Void

    func makeNSView(context: Context) -> WindowDragView {
        let view = WindowDragView()
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ view: WindowDragView, context: Context) {
        view.onDoubleClick = onDoubleClick
    }
}

final class WindowDragView: NSView {
    var onDoubleClick: () -> Void = {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Handle the press ourselves, including the first press in an inactive app.
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        window.makeKeyAndOrderFront(nil)
        if event.clickCount == 2 { onDoubleClick() }
        else { window.performDrag(with: event) }
    }
}
