import AppKit
import SwiftUI
import CrackCEF

@MainActor
enum CaptureAssets {
    static let bundle = Bundle(url: CrackIconResources.root.appendingPathComponent("ARC_Capture.bundle"))
    static func color(_ name: String) -> NSColor { NSColor(named: name, bundle: bundle) ?? .clear }
}

@MainActor
final class CaptureSelectionOverlay: NSView, CrackNativePageKeyboardRoot {
    let selectionView: CaptureSelectionView
    var onCancel: (() -> Void)? { didSet { selectionView.onCancel = onCancel } }
    var onCapture: ((NSRect) -> Void)? { didSet { selectionView.onCapture = onCapture } }
    var onHover: ((NSPoint) -> Void)? { didSet { selectionView.onHover = onHover } }

    init(frame: NSRect, image: NSImage) {
        selectionView = CaptureSelectionView(frame: NSRect(origin: .zero, size: frame.size), image: image)
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        selectionView.autoresizingMask = [.width, .height]
        addSubview(selectionView)
        setAccessibilityLabel("Capture")
    }
    required init?(coder: NSCoder) { fatalError() }

    func present(in host: NSView) {
        frame = host.bounds
        host.addSubview(self, positioned: .above, relativeTo: nil)
        host.window?.makeFirstResponder(selectionView)
    }
}

@MainActor
final class CaptureSelectionView: NSView {
    var image: NSImage { didSet { needsDisplay = true } }
    var hoveredRect: NSRect? { didSet { if start == nil { needsDisplay = true } } }
    var onCancel: (() -> Void)?
    var onCapture: ((NSRect) -> Void)?
    var onHover: ((NSPoint) -> Void)?
    private var start: NSPoint?
    private var dragRect: NSRect?
    private var tracking: NSTrackingArea?
    private var pointer = NSPoint.zero
    private lazy var pan = NSPanGestureRecognizer(target: self, action: #selector(didPan(_:)))
    private lazy var click = NSClickGestureRecognizer(target: self, action: #selector(didClick(_:)))
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(frame: NSRect, image: NSImage) {
        self.image = image
        super.init(frame: frame)
        addGestureRecognizer(pan)
        addGestureRecognizer(click)
    }
    required init?(coder: NSCoder) { fatalError() }

    func reset() { start = nil; dragRect = nil; hoveredRect = nil; needsDisplay = true }
    func setExternalDrag(from start: NSPoint, to point: NSPoint) {
        dragRect = NSRect(x: min(start.x, point.x), y: min(start.y, point.y),
                          width: abs(point.x - start.x), height: abs(point.y - start.y)).intersection(bounds)
        needsDisplay = true
    }
    func setExternalDrag(rectangle: NSRect?) {
        dragRect = rectangle
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(tracking!)
        super.updateTrackingAreas()
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        onHover?(pointer)
        needsDisplay = true
    }
    @objc private func didPan(_ recognizer: NSPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            window?.makeFirstResponder(self)
            // Store the recognizer's began location, not the preceding mouseDown. Let
            // NSPanGestureRecognizer own its threshold.
            start = recognizer.location(in: nil)
            dragRect = nil
        case .changed:
            guard let start else { return }
            let first = convert(start, from: nil)
            let point = convert(recognizer.location(in: nil), from: nil)
            dragRect = NSRect(x: min(first.x, point.x), y: min(first.y, point.y),
                              width: abs(point.x - first.x), height: abs(point.y - first.y)).intersection(bounds)
            needsDisplay = true
        case .ended:
            // The native ended branch commits the last changed rectangle.
            // Reading mouseUp here would change short/fast gestures.
            let rect = dragRect
            start = nil
            if let rect, min(rect.width, rect.height) + 8 > 30 { onCapture?(rect) }
        case .cancelled:
            start = nil
            onCancel?()
        default: break
        }
    }
    @objc private func didClick(_ recognizer: NSClickGestureRecognizer) {
        guard recognizer.state == .ended, start == nil, dragRect == nil,
              let rect = hoveredRect?.intersection(bounds), !rect.isEmpty else { return }
        onCapture?(rect)
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        // The focus outline/container expands the real capture by four points;
        // those display points never enter the captured image pixels.
        let selected = (dragRect ?? hoveredRect)?.intersection(bounds).insetBy(dx: -4, dy: -4)
        let mask = NSBezierPath(rect: bounds)
        if let selected, !selected.isEmpty { mask.append(NSBezierPath(rect: selected)) }
        mask.windingRule = .evenOdd
        CaptureAssets.color("BlurredBackground").setFill()
        mask.fill()
        if let selected, !selected.isEmpty {
            NSColor.white.setStroke()
            let outline = NSBezierPath(roundedRect: selected, xRadius: 4, yRadius: 4)
            outline.lineWidth = 1
            outline.stroke()
        }
    }
}

/// Arc's region result and actions are views in the source WindowContent, not
/// additional key windows. Copy leaves this source-bound presentation intact.
@MainActor
final class CapturedImageOverlay: NSView, CrackNativePageKeyboardRoot {
    var onCancel: (() -> Void)?
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onRetake: (() -> Void)?
    var onShare: ((NSView) -> Void)?
    private let image: NSImage
    private let imageFrame: NSRect
    private let backgroundView: CaptureResultBackgroundView
    private let resultView: CaptureResultImageView
    private var actions: CaptureActionOverlay?

    init(image: NSImage, selectionFrame: NSRect, pageFrame: NSRect) {
        self.image = image
        imageFrame = NSRect(x: selectionFrame.minX - pageFrame.minX, y: selectionFrame.minY - pageFrame.minY,
                            width: selectionFrame.width, height: selectionFrame.height)
        backgroundView = CaptureResultBackgroundView(frame: NSRect(origin: .zero, size: pageFrame.size))
        resultView = CaptureResultImageView(frame: imageFrame, image: image)
        super.init(frame: NSRect(origin: .zero, size: pageFrame.size))
        autoresizingMask = [.width, .height]
        backgroundView.autoresizingMask = [.width, .height]
        addSubview(backgroundView)
        addSubview(resultView)
        backgroundView.didBecomeFirstResponder = { [weak self] in self?.onCancel?() }
    }
    required init?(coder: NSCoder) { fatalError() }

    func present(in host: NSView) {
        frame = host.bounds
        host.addSubview(self, positioned: .above, relativeTo: nil)
        showActions()
    }

    func focusActions() { actions?.focus() }

    private func showActions() {
        if let actions {
            actions.focus()
            return
        }
        let model = CaptureActionsModel(copy: { [weak self] in self?.onCopy?() },
            save: { [weak self] in self?.onSave?() },
            share: { [weak self] in guard let self else { return }; self.onShare?(self.resultView) },
            retake: { [weak self] in self?.onRetake?() })
        let menu = CaptureActionOverlay(model: model, cancel: { [weak self] in self?.onCancel?() })
        menu.position(alongside: imageFrame, within: bounds)
        actions = menu
        addSubview(menu)
        menu.focus()
    }

    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// Extra drawing room keeps Arc's 12-point shadow inside this view; it does
/// not change the menu's 252+20-point visible width.
@MainActor
private final class CaptureActionOverlay: NSView {
    private static let shadowMargin: CGFloat = 12
    private let menuSize: NSSize
    private let host: CaptureActionsHost

    init(model: CaptureActionsModel, cancel: @escaping () -> Void) {
        host = CaptureActionsHost(rootView: CaptureActionsView(model: model), model: model, cancel: cancel)
        let size = host.fittingSize
        menuSize = NSSize(width: size.width - Self.shadowMargin * 2, height: size.height - Self.shadowMargin * 2)
        super.init(frame: NSRect(origin: .zero, size: size))
        host.frame = bounds
        addSubview(host)
    }
    required init?(coder: NSCoder) { fatalError() }

    func position(alongside selected: NSRect, within page: NSRect) {
        // The real capture expands by four points. The menu is anchored ten points
        // outside that container, aligning top edges, falling back to bottom edges
        // when the menu would not fit.
        let container = selected.insetBy(dx: -4, dy: -4)
        let fitsRight = container.maxX + 273 < page.maxX
        var x = fitsRight ? container.maxX + 10 : container.minX - menuSize.width - 10
        let fitsBelow = container.maxY + 4 - 273 >= page.minY + 10
        var y = fitsBelow ? container.maxY - menuSize.height : container.minY
        x = max(page.minX + 10, min(x, page.maxX - menuSize.width - 10))
        y = max(page.minY + 10, min(y, page.maxY - menuSize.height - 10))
        setFrameOrigin(NSPoint(x: x - Self.shadowMargin, y: y - Self.shadowMargin))
    }

    func focus() { window?.makeFirstResponder(host) }
}

@MainActor
private final class CaptureActionsHost: NSHostingView<AnyView> {
    let model: CaptureActionsModel
    let cancel: () -> Void
    override var acceptsFirstResponder: Bool { true }

    init(rootView: CaptureActionsView, model: CaptureActionsModel, cancel: @escaping () -> Void) {
        self.model = model
        self.cancel = cancel
        super.init(rootView: AnyView(rootView.padding(12).fixedSize()))
    }
    @MainActor required init(rootView: AnyView) { fatalError("Use the capture action model initializer") }
    @MainActor required dynamic init?(coder: NSCoder) { fatalError() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: model.moveSelection(1)
        case 126: model.moveSelection(-1)
        case 36, 76: model.performSelected()
        case 53: cancel()
        default: super.keyDown(with: event)
        }
    }
}

@MainActor
private final class CaptureResultBackgroundView: NSView {
    var didBecomeFirstResponder: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityIdentifier("captureResultBackground")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func becomeFirstResponder() -> Bool {
        // Native DimmedBackgroundView invokes this closure before super.
        didBecomeFirstResponder?()
        return super.becomeFirstResponder()
    }

    override func draw(_ dirtyRect: NSRect) {
        CaptureAssets.color("BlurredBackground").setFill()
        bounds.fill()
    }
}

@MainActor
private final class CaptureResultImageView: NSView {
    let image: NSImage
    init(frame: NSRect, image: NSImage) {
        self.image = image; super.init(frame: frame)
        setAccessibilityIdentifier("capturedImage")
        setAccessibilityRole(.image)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).addClip()
        image.draw(in: bounds)
        NSGraphicsContext.restoreGraphicsState()
    }
}

@MainActor
private final class CaptureActionsModel: ObservableObject {
    @Published var selected: Int?
    let copy: () -> Void
    let save: () -> Void
    let share: () -> Void
    let retake: () -> Void

    init(copy: @escaping () -> Void, save: @escaping () -> Void, share: @escaping () -> Void, retake: @escaping () -> Void) {
        self.copy = copy; self.save = save; self.share = share; self.retake = retake
    }
    func moveSelection(_ delta: Int) {
        selected = selected.map { ($0 + delta + 4) % 4 } ?? (delta > 0 ? 0 : 3)
    }
    func performSelected() { if let selected { perform(selected) } }
    func perform(_ index: Int) {
        switch index {
        case 0: copy()
        case 1: save()
        case 2: share()
        case 3: retake()
        default: break
        }
    }
}

private struct CaptureActionsView: View {
    @ObservedObject var model: CaptureActionsModel

    var body: some View {
        VStack(spacing: 0) {
            row("Copy", icon: "doc.on.clipboard", index: 0)
            row("Save…", icon: "square.and.arrow.down.fill", index: 1)
            row("Send via iMessage…", icon: "message.fill", index: 2)
            row("Retake", icon: "arrow.counterclockwise", index: 3)
        }
        .frame(width: 252)
        .padding(10)
        .background(Color(nsColor: CaptureAssets.color("Background")), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .shadow(color: .black.opacity(0.1), radius: 12, x: 0, y: 2)
        .shadow(color: .black.opacity(0.1), radius: 2, x: 0, y: 2)
    }

    private func row(_ title: String, icon: String, index: Int) -> some View {
        Button { model.perform(index) } label: {
            HStack {
                Image(systemName: icon).frame(width: 16)
                Text(title)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(CaptureActionButtonStyle(keyboardSelected: model.selected == index))
        .focusable(false)
    }
}

private struct CaptureActionButtonStyle: ButtonStyle {
    let keyboardSelected: Bool
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Color(nsColor: CaptureAssets.color(keyboardSelected ? "TextColorForSelectedCells" : "TextColor")))
            .padding(.horizontal, 7)
            .frame(height: 32)
            .background(background(pressed: configuration.isPressed),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .onHover { hovered = $0 }
    }
    private func background(pressed: Bool) -> Color {
        if keyboardSelected {
            return Color(nsColor: hovered || pressed ? CaptureAssets.color("HoveredAndKeyboardSelectedBackground") : .selectedControlColor)
        }
        return hovered || pressed ? Color(nsColor: CaptureAssets.color("HoveredCellBackground")) : .clear
    }
}
