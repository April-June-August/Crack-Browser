import AppKit
import CoreImage

/// Inputs are already resolved by the shared center-icon provider. This leaf
/// does not choose between current/saved/custom images or infer icon size.
struct FavoritePreparedIcon {
    let image: CGImage?
    let renderSize: CGSize

    init(cgImage: CGImage?, renderSize: CGSize) {
        self.image = cgImage
        self.renderSize = renderSize
    }

    init(image: NSImage?, renderSize: CGSize) {
        var rect = CGRect(origin: .zero, size: image?.size ?? .zero)
        self.image = image?.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        self.renderSize = renderSize
    }
}

/// Pure AppTray visual-effect/composition leaf. Request throttling, visibility,
/// asynchronous delivery and cache ownership belong to its caller.
final class FavoriteVisualEffectRenderer {
    private static let sharedContext = CIContext()
    private let filterFactory: (String) -> CIFilter?
    private let imageFactory: (CIImage, CGRect) -> CGImage?

    /// The default context is shared and initialized on the first render.
    /// Injectable resource factories let checks exercise real failure paths
    /// without changing the normal pipeline or adding a product preference.
    init(context: CIContext? = nil,
         filterFactory: @escaping (String) -> CIFilter? = { CIFilter(name: $0) },
         imageFactory: ((CIImage, CGRect) -> CGImage?)? = nil) {
        self.filterFactory = filterFactory
        self.imageFactory = imageFactory ?? { (context ?? Self.sharedContext).createCGImage($0, from: $1) }
    }

    func processedCGImage(_ source: CGImage) -> CGImage {
        guard let blur = filterFactory("CIGaussianBlur") else { return source }
        blur.setValue(CIImage(cgImage: source), forKey: kCIInputImageKey)
        blur.setValue(5, forKey: kCIInputRadiusKey)
        guard let blurred = blur.outputImage,
              let controls = filterFactory("CIColorControls") else { return source }
        controls.setValue(blurred, forKey: kCIInputImageKey)
        controls.setValue(1.5, forKey: kCIInputSaturationKey)
        controls.setValue(0.05, forKey: kCIInputBrightnessKey)
        controls.setValue(0.85, forKey: kCIInputContrastKey)
        guard let output = controls.outputImage,
              let image = imageFactory(output, output.extent) else { return source }
        return image
    }

    func processedImage(_ source: CGImage) -> NSImage {
        let image = processedCGImage(source)
        return NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
    }

    static func drawRect(canvasWidth: CGFloat, renderSize: CGSize, childRect: CGRect) -> CGRect {
        let factor = canvasWidth / 5
        let size = CGSize(width: factor * renderSize.width, height: factor * renderSize.height)
        return CGRect(x: childRect.midX - size.width / 2, y: childRect.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    func composite(canvasSize: CGSize, icons: [FavoritePreparedIcon], childRects: [CGRect]) -> NSImage? {
        guard icons.count == childRects.count,
              canvasSize.width.isFinite, canvasSize.height.isFinite,
              canvasSize.width > 0, canvasSize.height > 0 else { return nil }
        let image = NSImage(size: canvasSize)
        image.lockFocus()
        defer { image.unlockFocus() }
        for (icon, frame) in zip(icons, childRects) {
            guard let source = icon.image else { continue }
            processedImage(source).draw(in: Self.drawRect(canvasWidth: canvasSize.width,
                renderSize: icon.renderSize, childRect: frame))
        }
        return image
    }
}
