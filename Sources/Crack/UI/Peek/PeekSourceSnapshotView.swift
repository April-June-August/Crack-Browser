import AppKit

/// Arc's stretchable chin image: fixed viewport, proportional top image, a
/// stretched one-point strip, and a bottom-aligned chin.
final class PeekSourceSnapshotView: NSView {
    private let topSection = NSView()
    private let repeatedPixels = NSView()
    private let chin = NSView()
    private var bottomMargin: CGFloat = 20
    private var chinImage: NSImage?
    var image: NSImage? { didSet { updateImage() } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for (view, gravity) in [(chin, CALayerContentsGravity.resizeAspect),
                                (repeatedPixels, .resize), (topSection, .resizeAspect)] {
            view.wantsLayer = true
            view.layer?.contentsGravity = gravity
            addSubview(view)
        }
    }
    required init?(coder: NSCoder) { nil }

    private func updateImage() {
        // Crack can invalidate its CEF capture after a host-window resize.
        // Discard those transported pixels when the configuration has no image.
        guard let image else {
            topSection.layer?.contents = nil
            repeatedPixels.layer?.contents = nil
            chin.layer?.contents = nil
            chinImage = nil
            layer?.backgroundColor = nil
            isHidden = true
            return
        }
        isHidden = false
        topSection.layer?.contents = image
        needsLayout = true
        needsDisplay = true
        switch image.size.height {
        case ..<40: bottomMargin = 0
        case ..<100: bottomMargin = 2
        case ..<200: bottomMargin = 6
        case ..<300: bottomMargin = 10
        default: bottomMargin = 12
        }
        if bottomMargin > 0 {
            let stripRect = NSRect(x: 0, y: bottomMargin, width: image.size.width, height: 1)
            repeatedPixels.layer?.contents = crop(image, source: stripRect)
            let chinRect = NSRect(x: 0, y: 0, width: image.size.width, height: bottomMargin + 1)
            chinImage = crop(image, source: chinRect)
            chin.layer?.contents = chinImage
        } else {
            layer?.backgroundColor = CGColor.white
        }
    }

    private func crop(_ image: NSImage, source: NSRect) -> NSImage {
        NSImage(size: source.size, flipped: false) { destination in
            image.draw(in: destination, from: source, operation: .copy, fraction: 1)
            return true
        }
    }

    override func layout() {
        super.layout()
        guard let image, image.size.width * image.size.height > 0 else { return }
        let ratio = bounds.width / image.size.width
        let topHeight = image.size.height * ratio
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        topSection.frame = NSRect(x: 0, y: 0, width: bounds.width, height: topHeight)
        if let chinImage, chinImage.size.width * chinImage.size.height > 0 {
            repeatedPixels.frame = NSRect(x: 0, y: topHeight - bottomMargin * ratio,
                                           width: bounds.width, height: bounds.height - topHeight)
            let chinHeight = chinImage.size.height * ratio
            chin.frame = NSRect(x: 0, y: bounds.height - chinHeight,
                                width: bounds.width, height: chinHeight)
        }
        CATransaction.commit()
    }
}
