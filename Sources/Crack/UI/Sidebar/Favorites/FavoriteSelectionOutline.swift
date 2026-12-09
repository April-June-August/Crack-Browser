import AppKit
import SwiftUI

enum FavoriteSelectionOutlineMetrics {
    static func path(in bounds: CGRect) -> CGPath {
        var path = Path(roundedRect: bounds, cornerSize: CGSize(width: 12, height: 12), style: .continuous)
        path.addPath(Path(roundedRect: bounds.insetBy(dx: 2, dy: 2),
            cornerSize: CGSize(width: 10, height: 10), style: .continuous))
        return path.cgPath
    }
}

/// The optional dimmed color describes the native dimmed drawing operation;
/// its application-state mapping is deliberately not inferred by this leaf.
struct FavoriteSelectionOutline: NSViewRepresentable {
    let image: NSImage?
    var dimmedColor: NSColor?

    func makeNSView(context: Context) -> FavoriteSelectionOutlineView { FavoriteSelectionOutlineView() }
    func updateNSView(_ view: FavoriteSelectionOutlineView, context: Context) {
        view.configure(image: image, dimmedColor: dimmedColor)
    }
}

final class FavoriteSelectionOutlineView: NSView {
    private final class FlippedContentView: NSView {
        override var isFlipped: Bool { true }
        override var isOpaque: Bool { false }
    }
    let imageView = NSImageView()
    let maskLayer = CAShapeLayer()
    private let contentView = FlippedContentView()

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        imageView.setAccessibilityElement(false)
        imageView.imageScaling = .scaleAxesIndependently
        contentView.wantsLayer = true
        maskLayer.fillColor = NSColor.black.cgColor
        maskLayer.strokeColor = nil
        maskLayer.backgroundColor = nil
        maskLayer.fillRule = .evenOdd
        contentView.layer?.mask = maskLayer
        contentView.addSubview(imageView)
        addSubview(contentView)
    }
    required init?(coder: NSCoder) { nil }

    func configure(image: NSImage?, dimmedColor: NSColor? = nil) {
        imageView.image = image
        imageView.isHidden = dimmedColor != nil
        contentView.layer?.backgroundColor = dimmedColor?.withAlphaComponent(0.2).cgColor
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentView.frame = bounds
        imageView.frame = contentView.bounds
        maskLayer.frame = contentView.bounds
        maskLayer.path = bounds.width > 4 && bounds.height > 4
            ? FavoriteSelectionOutlineMetrics.path(in: contentView.bounds) : nil
        CATransaction.commit()
    }
}
