import AppKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

struct DownloadFileIcon: View {
    let file: URL
    let size: CGFloat
    /// False while reading the file could make macOS ask for its folder.
    let readable: Bool
    @State private var image: NSImage?

    private struct Source: Equatable { let file: URL, readable: Bool }

    var body: some View {
        Image(nsImage: image ?? placeholder)
            .resizable().scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
            .task(id: Source(file: file, readable: readable)) {
                image = nil
                guard readable else { return }
                let thumbnail = await Self.thumbnail(for: file, size: size)
                if !Task.isCancelled { image = thumbnail }
            }
    }

    private var placeholder: NSImage {
        readable ? NSWorkspace.shared.icon(forFile: file.path) : Self.typeIcon(for: file)
    }

    static func typeIcon(for file: URL) -> NSImage {
        NSWorkspace.shared.icon(for: UTType(filenameExtension: file.pathExtension) ?? .data)
    }

    static func thumbnail(for file: URL, size: CGFloat) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: size, height: size),
            scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }
}

/// Arc's sidebar file icon. A file or completed download asks QuickLook on a
/// global queue for a 256×256, scale 1, icon-or-thumbnail representation and
/// publishes every delivered representation on the main queue. The image is
/// stretched, filled into 40×40, masked by a continuous 6 pt rectangle and
/// given BaseAssets' one-point "Shadow" elevation (radius 1, y 1). Until an
/// image arrives Arc lays out a plain 40×40 rectangle. Its fill is not
/// visible in Arc's sidebar, which shows an empty slot for over two seconds;
/// Crack keeps the slot and draws it clear.
struct SidebarBadgingIconImage: View {
    let file: URL
    let shadow: Color
    /// False while reading the file could make macOS ask for its folder. The
    /// slot then shows the icon of the file's type.
    let readable: Bool
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 40, height: 40)
                    .mask(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: shadow, radius: 1, x: 0, y: 1)
            } else {
                Rectangle().fill(.clear).frame(width: 40, height: 40)
            }
        }
        .accessibilityHidden(true)
        .onAppear { load(file) }
        .onChange(of: file) { load(file) }
        .onChange(of: readable) { load(file) }
    }

    private func load(_ url: URL) {
        guard readable else {
            image = DownloadFileIcon.typeIcon(for: url)
            return
        }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 256, height: 256),
                                                   scale: 1, representationTypes: [.icon, .thumbnail])
        DispatchQueue.global(qos: .userInitiated).async {
            QLThumbnailGenerator.shared.generateRepresentations(for: request) { representation, _, _ in
                guard let delivered = representation?.nsImage else { return }
                DispatchQueue.main.async {
                    // Crack keeps a reused row from showing another file's
                    // late representation; Arc's rows do not change file.
                    if file == url { image = delivered }
                }
            }
        }
    }
}
