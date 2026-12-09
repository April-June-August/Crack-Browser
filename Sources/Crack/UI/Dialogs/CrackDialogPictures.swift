import AppKit

/// Crack's pictures for its Arc-style dialog sheets.
@MainActor
enum CrackDialogPictures {
    /// Crack's counterpart of Arc's default dialog picture, the ARCUI asset
    /// "AppIconBorderless": the app mark without its tile.
    static let appMark: NSImage? = Bundle.main
        .url(forResource: "crack-mark@2x", withExtension: "png", subdirectory: "brand")
        .flatMap(NSImage.init(contentsOf:))
}
