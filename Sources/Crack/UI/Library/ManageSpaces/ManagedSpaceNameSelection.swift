import AppKit
import SwiftUI

/// The text field container configures its current NSTextView when editing
/// starts. Keep SwiftUI's editor lifecycle and scope this AppKit transport to
/// the one field behind this background anchor.
struct ManagedSpaceNameSelection: NSViewRepresentable {
    let assetBundle: Bundle?
    let isDark: Bool

    func makeNSView(context: Context) -> ManagedSpaceNameSelectionAnchor {
        let view = ManagedSpaceNameSelectionAnchor()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: ManagedSpaceNameSelectionAnchor, context: Context) {
        guard let assetBundle,
              let background = NSColor(named: "SidebarSeparator", bundle: assetBundle),
              let foreground = NSColor(named: "ForegroundPrimary", bundle: assetBundle) else {
            view.configure(attributes: nil)
            return
        }
        // The editor belongs to a shared window, while each Manage card can
        // have its own appearance. Resolve the assets in that card's appearance
        // without changing the window or another field's effective appearance.
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)!
        var attributes: [NSAttributedString.Key: Any] = [:]
        appearance.performAsCurrentDrawingAppearance {
            attributes = [
                .backgroundColor: background.usingColorSpace(.extendedSRGB) ?? background,
                .foregroundColor: foreground.usingColorSpace(.extendedSRGB) ?? foreground
            ]
        }
        view.configure(attributes: attributes)
    }

    static func dismantleNSView(_ view: ManagedSpaceNameSelectionAnchor, coordinator: ()) {
        view.invalidate()
    }
}

final class ManagedSpaceNameSelectionAnchor: NSView {
    private var attributes: [NSAttributedString.Key: Any]?
    private weak var field: NSTextField?
    private var beginEditingObserver: NSObjectProtocol?
    private weak var observedWindow: NSWindow?
    private var firstResponderObservation: NSKeyValueObservation?
    private var synchronizationScheduled = false
    private var isInvalidated = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(attributes: [NSAttributedString.Key: Any]?) {
        self.attributes = attributes
        synchronizeField()
        scheduleSynchronization()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        synchronizeField()
        scheduleSynchronization()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        synchronizeField()
        scheduleSynchronization()
    }

    override func layout() {
        super.layout()
        synchronizeField()
    }

    private func scheduleSynchronization() {
        guard !isInvalidated, window != nil, attributes != nil, !synchronizationScheduled else { return }
        synchronizationScheduled = true
        // SwiftUI mounts the background before giving it its final allocation.
        // Resolve after that mount completes as well as on native layout.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.synchronizationScheduled = false
            self.synchronizeField()
        }
    }

    private func synchronizeField() {
        guard !isInvalidated, window != nil, attributes != nil, !bounds.isEmpty,
              !isHiddenOrHasHiddenAncestor else {
            stopObserving()
            return
        }
        if observedWindow !== window {
            firstResponderObservation = nil
            observedWindow = window
            firstResponderObservation = window?.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.applyToCurrentEditor() }
            }
        }
        let owner = owningField()
        if owner !== field {
            stopObservingField()
            field = owner
            if let owner {
                beginEditingObserver = NotificationCenter.default.addObserver(
                    forName: NSControl.textDidBeginEditingNotification, object: owner, queue: .main
                ) { [weak self] notification in
                    MainActor.assumeIsolated {
                        guard let self, notification.object as? NSTextField === self.field else { return }
                        self.applyToCurrentEditor()
                    }
                }
            }
        }
        applyToCurrentEditor()
    }

    /// SwiftUI owns the native field. Its background anchor occupies the same
    /// allocation without participating in layout or input. Resolve only the
    /// unique visible field covering this anchor in its nearest native branch;
    /// no private SwiftUI class names, window-wide editor or fixed inset is used.
    private func owningField() -> NSTextField? {
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        var ancestor = superview
        while let branch = ancestor {
            var matches: [NSTextField] = []
            func visit(_ view: NSView) {
                if let candidate = view as? NSTextField,
                   candidate.window === window, !candidate.isHiddenOrHasHiddenAncestor,
                   candidate.bounds.contains(candidate.convert(center, from: self)) {
                    matches.append(candidate)
                }
                for child in view.subviews { visit(child) }
            }
            visit(branch)
            if !matches.isEmpty { return matches.count == 1 ? matches[0] : nil }
            ancestor = branch.superview
        }
        return nil
    }

    private func applyToCurrentEditor() {
        guard let attributes, let field, field.window === window,
              let editor = field.currentEditor() as? NSTextView,
              window?.firstResponder === editor else { return }
        editor.selectedTextAttributes = attributes
    }

    func stopObserving() {
        firstResponderObservation = nil
        observedWindow = nil
        stopObservingField()
    }

    func invalidate() {
        isInvalidated = true
        stopObserving()
    }

    private func stopObservingField() {
        if let beginEditingObserver {
            NotificationCenter.default.removeObserver(beginEditingObserver)
        }
        beginEditingObserver = nil
        field = nil
    }
}
