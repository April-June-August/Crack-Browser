import AppKit

/// A destination may temporarily render the same drag item as a tile or row.
/// Its original image and grab anchor remain owned by the native source.
@MainActor
protocol SidebarDragImageSource: AnyObject {
    func restoreSidebarDragImage(_ info: NSDraggingInfo)
}
