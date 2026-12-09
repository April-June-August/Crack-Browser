import AppKit
import SwiftUI

/// Arc's TextFieldContainer displays a borderless native NSTextField. Its cell
/// owns the text inset and intrinsic size; a SwiftUI Text draws different ink
/// at the same origin. Editing remains owned by the surrounding Space card.
struct ManagedSpaceNameLabel: NSViewRepresentable {
    let title: String
    let color: NSColor
    var onActivate: (() -> Void)? = nil

    func makeNSView(context: Context) -> ManagedSpaceNameTextField {
        let field = ManagedSpaceNameTextField(frame: .zero)
        field.font = .systemFont(ofSize: 13, weight: .semibold)
        field.focusRingType = .none
        field.isBezeled = false
        field.backgroundColor = .clear
        field.isEditable = false
        field.isSelectable = false
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        updateNSView(field, context: context)
        return field
    }

    func updateNSView(_ field: ManagedSpaceNameTextField, context: Context) {
        if field.stringValue != title { field.stringValue = title }
        field.textColor = color
        field.onActivate = onActivate
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ManagedSpaceNameTextField, context: Context) -> CGSize? {
        let intrinsic = nsView.intrinsicContentSize
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? intrinsic.width
        return CGSize(width: width, height: intrinsic.height)
    }
}

final class ManagedSpaceNameTextField: NSTextField {
    private var nameCursorArea: NSTrackingArea?
    var onActivate: (() -> Void)?

    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        // The native control owns the pointer target; the card retains all
        // editing state, focus, cancel and commit behavior in this callback.
        onActivate?()
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onActivate else { return false }
        onActivate()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let nameCursorArea { removeTrackingArea(nameCursorArea) }
        // TextFieldContainer's tracking factory uses0x224: cursor updates,
        // active key window, and the native visible rectangle. Keeping this
        // local leaves the rest of the header outside the text cursor region.
        let area = NSTrackingArea(rect: .zero,
                                  options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        nameCursorArea = area
        addTrackingArea(area)
    }

    override func cursorUpdate(with event: NSEvent) {
        // Arc checks the live pointer hit, not the incoming event's area or
        // saved coordinates. This also rejects a child popup over the name.
        if let window, window.isKeyWindow,
           ownsPointer(at: window.mouseLocationOutsideOfEventStream) {
            NSCursor.iBeam.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    func ownsPointer(at pointInWindow: NSPoint) -> Bool {
        guard let window, let content = window.contentView,
              visibleRect.contains(convert(pointInWindow, from: nil)),
              let hit = content.hitTest(pointInWindow),
              hit === self || hit.isDescendant(of: self) else { return false }
        let screenPoint = window.convertPoint(toScreen: pointInWindow)
        func childOccludes(_ child: NSWindow) -> Bool {
            guard child.isVisible, child.level.rawValue >= window.level.rawValue else { return false }
            if let content = child.contentView,
               content.hitTest(child.convertPoint(fromScreen: screenPoint)) != nil { return true }
            return (child.childWindows ?? []).contains(where: childOccludes)
        }
        return !(window.childWindows ?? []).contains(where: childOccludes)
    }
}
