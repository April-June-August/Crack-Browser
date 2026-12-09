import AppKit
import QuartzCore

// Arc-style menu: configuration, items and geometry.

/// Arc's menu configuration defaults for the fields Crack uses.
struct CrackArcMenuConfiguration {
    enum Location { case above, below }
    enum DisclosureAlignment { case topOrLeft, bottomOrRight, center }

    var width: CGFloat
    var edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
    var location: Location = .above
    var disclosureAlignment: DisclosureAlignment = .center
    var attemptCloseUponLosingFocus = true
    var separatorThickness: CGFloat = 1
    var separatorInsets = NSEdgeInsets(top: 8, left: 4, bottom: 8, right: 4)
    var itemFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    var itemHeight: CGFloat = 40
    var horizontalSpacing: CGFloat = 8
    var imageDimension: CGFloat = 24
    var subtitleFont = NSFont.systemFont(ofSize: 13, weight: .regular)
}

/// ArcMenuItem with the .item and .separator types.
struct CrackArcMenuItem {
    enum Kind: Equatable { case item, separator }

    var kind: Kind = .item
    var title = ""
    var image: NSImage?
    var subtitle: NSAttributedString?
    var isEnabled = true
    var accessibilityIdentifier: String?
    var action: ((NSEvent.ModifierFlags) -> Void)?

    static let separator = CrackArcMenuItem(kind: .separator)
    var isSelectable: Bool { kind == .item && isEnabled }
}

/// The colours ArcMenu resolves for a window theme.
struct CrackArcMenuColors {
    var appearance: NSAppearance
    /// Semantic palette backgroundExtra.
    var background: NSColor
    /// Semantic palette hover: the focused row and separators.
    var hover: NSColor
    /// Enabled text and icon tint: BaseAssets BasePrimary.
    var text: NSColor
    /// ArcMenu MenuDisabledText.
    var disabledText: NSColor
    /// ArcMenu MenuSubtitle. The observed Arc menu kept this grey on the
    /// focused row as well (runtime/user-arc-plus-menu.png).
    var subtitle: NSColor
}

/// Geometry of ArcMenu's window, card and disclosure.
enum CrackArcMenuGeometry {
    /// The window extends 6 pt past the card on every side (Arc places the
    /// window's trailing edge at anchor.maxX + 6 and measures the disclosure
    /// from window.minX + 6).
    static let windowMargin: CGFloat = 6
    /// 4 pt between the anchor and the window.
    static let anchorGap: CGFloat = 4
    /// The tooltip card's corner radius.
    static let cornerRadius: CGFloat = 12
    static let disclosureBase: CGFloat = 12
    static let disclosurePoint: CGFloat = 6

    static func contentHeight(_ kinds: [CrackArcMenuItem.Kind], _ configuration: CrackArcMenuConfiguration) -> CGFloat {
        let separator = configuration.separatorThickness + configuration.separatorInsets.top + configuration.separatorInsets.bottom
        return kinds.reduce(configuration.edgeInsets.top + configuration.edgeInsets.bottom) {
            $0 + ($1 == .separator ? separator : configuration.itemHeight)
        }
    }

    static func windowSize(width: CGFloat, contentHeight: CGFloat) -> NSSize {
        NSSize(width: width + 2 * windowMargin, height: contentHeight + 2 * windowMargin + disclosurePoint)
    }

    /// The frame the menu is kept inside: the frame of the top-level window the
    /// anchor's window hangs from. Arc keeps the menu inside the browser window
    /// that hosts its anchor; Crack hosts part of that window's interface, such
    /// as the floating sidebar, in child panels narrower than the menu.
    static func boundingFrame(of window: NSWindow) -> NSRect {
        var root = window
        while let parent = root.parent { root = parent }
        return root.frame
    }

    /// In screen coordinates.
    static func windowOrigin(anchor: NSRect, size: NSSize, parent: NSRect,
                             location: CrackArcMenuConfiguration.Location,
                             alignment: CrackArcMenuConfiguration.DisclosureAlignment) -> NSPoint {
        let x: CGFloat
        switch alignment {
        case .bottomOrRight: x = max(anchor.maxX + windowMargin - size.width, parent.minX)
        case .topOrLeft: x = min(anchor.minX - windowMargin, parent.maxX - size.width)
        case .center: x = min(max(anchor.midX - size.width / 2, parent.minX), parent.maxX - size.width)
        }
        let y = location == .above ? anchor.maxY + anchorGap : anchor.minY - size.height - anchorGap
        return NSPoint(x: x, y: y)
    }

    /// disclosureOffset = anchor.midX − window.minX − 6, then clamped to
    /// [r + 1 + base/2, width − r − 1 − base/2].
    static func disclosureLocation(anchorMidX: CGFloat, windowMinX: CGFloat, cardWidth: CGFloat) -> CGFloat {
        let low = cornerRadius + 1 + disclosureBase / 2
        let high = cardWidth - cornerRadius - 1 - disclosureBase / 2
        return min(max(anchorMidX - windowMinX - windowMargin, low), high)
    }

    /// The card outline with the disclosure on the anchor side, in the
    /// unflipped coordinates of a container of the given size.
    static func cardPath(size: NSSize, disclosure: CGFloat, pointsDown: Bool) -> CGPath {
        let path = CGMutablePath()
        let r = cornerRadius, half = disclosureBase / 2
        let minY = pointsDown ? disclosurePoint : 0
        let maxY = pointsDown ? size.height : size.height - disclosurePoint
        let minX: CGFloat = 0, maxX = size.width
        path.move(to: CGPoint(x: minX + r, y: minY))
        if pointsDown {
            path.addLine(to: CGPoint(x: disclosure - half, y: minY))
            path.addLine(to: CGPoint(x: disclosure, y: minY - disclosurePoint))
            path.addLine(to: CGPoint(x: disclosure + half, y: minY))
        }
        path.addLine(to: CGPoint(x: maxX - r, y: minY))
        path.addArc(center: CGPoint(x: maxX - r, y: minY + r), radius: r, startAngle: -.pi / 2, endAngle: 0, clockwise: false)
        path.addLine(to: CGPoint(x: maxX, y: maxY - r))
        path.addArc(center: CGPoint(x: maxX - r, y: maxY - r), radius: r, startAngle: 0, endAngle: .pi / 2, clockwise: false)
        if !pointsDown {
            path.addLine(to: CGPoint(x: disclosure + half, y: maxY))
            path.addLine(to: CGPoint(x: disclosure, y: maxY + disclosurePoint))
            path.addLine(to: CGPoint(x: disclosure - half, y: maxY))
        }
        path.addLine(to: CGPoint(x: minX + r, y: maxY))
        path.addArc(center: CGPoint(x: minX + r, y: maxY - r), radius: r, startAngle: .pi / 2, endAngle: .pi, clockwise: false)
        path.addLine(to: CGPoint(x: minX, y: minY + r))
        path.addArc(center: CGPoint(x: minX + r, y: minY + r), radius: r, startAngle: .pi, endAngle: 1.5 * .pi, clockwise: false)
        path.closeSubpath()
        return path
    }

    /// Open animation start: scale 0.95 about the disclosure on the anchor-side
    /// edge of the content view.
    static func collapsedTransform(size: NSSize, disclosure: CGFloat, pointsDown: Bool) -> CATransform3D {
        let y = pointsDown ? 0 : size.height
        var transform = CATransform3DMakeTranslation(disclosure, y, 0)
        transform = CATransform3DScale(transform, 0.95, 0.95, 1)
        return CATransform3DTranslate(transform, -disclosure, -y, 0)
    }
}

