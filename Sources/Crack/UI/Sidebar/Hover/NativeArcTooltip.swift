import AppKit

extension NSView {
    func setArcTooltip(_ title: String, palette: SpacePalette? = nil,
                       anchor: SidebarTooltipAnchor = .bottomTrailing) {
        let attachment: SidebarTooltipTrackingView
        if let existing = subviews.first(where: { $0 is SidebarTooltipTrackingView }) as? SidebarTooltipTrackingView {
            attachment = existing
        } else {
            attachment = SidebarTooltipTrackingView(frame: bounds)
            attachment.autoresizingMask = [.width, .height]
            attachment.setAccessibilityElement(false)
            addSubview(attachment)
        }
        attachment.attachment = anchor
        attachment.unthemedTitle = title.isEmpty || palette != nil ? nil : title
        attachment.content = title.isEmpty ? nil : palette.map { SidebarTooltipContent(title: title, palette: $0) }
    }
}
