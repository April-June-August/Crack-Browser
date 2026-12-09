import AppKit
import QuartzCore

enum FloatingSidebarMetrics {
    static let margin: CGFloat = 5
    static let sidebarHoverSlack: CGFloat = 75
    static let nearOutside: CGFloat = 50
    static let extendedOutside: CGFloat = 250
    static let innerLinger: TimeInterval = 0.15
    static let outerLinger: TimeInterval = 0.16
    static let mouseStop: TimeInterval = 0.08
    /// The sidebar slides in and out on the same spring.
    static let slideResponse = 0.18
    static let slideDampingRatio = 0.8
    /// The hidden sidebar rests this far past the window's edge, which
    /// takes its shadow out of sight too.
    static let hiddenGap: CGFloat = 10
    /// Arc's card shadow image reaches 10 pt beyond the sidebar at 20 % opacity.
    static let shadowOutset: CGFloat = 10
    static let shadowOpacity: CGFloat = 0.2

    static var cornerRadius: CGFloat {
        if #available(macOS 26.0, *) { return 12 }
        return 8
    }
}

extension FloatingSidebarMetrics {
    /// Both directions use Arc's spring on the frame origin.
    static func slideSpring() -> CASpringAnimation {
        let spring = CASpringAnimation()
        let frequency = 2 * Double.pi / slideResponse
        spring.stiffness = spring.mass * frequency * frequency
        spring.damping = 2 * spring.mass * frequency * slideDampingRatio
        spring.duration = spring.settlingDuration
        return spring
    }
}

/// When the hidden sidebar comes out: the pointer rests at the window's
/// leading edge, just inside it or just outside it.
struct FloatingSidebarReveal {
    enum Decision: Equatable {
        /// No reveal is pending.
        case idle
        /// The shown sidebar goes away.
        case hide
        /// The sidebar comes out now.
        case show
        /// The sidebar comes out at this time unless the pointer moves on.
        case wait(TimeInterval)
    }

    /// Where a pointer location lies, measured from the window's leading edge.
    struct Edges: Equatable {
        var x: CGFloat
        var inWindow: Bool
        var onInnerEdge: Bool
        var onOuterEdge: Bool
    }

    private(set) var wasInWindow = false
    private(set) var innerEntered: TimeInterval?
    private(set) var outerEntered: TimeInterval?

    /// The pointer left the conditions for a floating sidebar.
    mutating func reset() {
        wasInWindow = false
        innerEntered = nil
        outerEntered = nil
    }

    /// The edges a location is on. Both exclude the top 16 pt of a window
    /// with a toolbar. The outer edge reaches 50 pt out, or 250 pt once the
    /// pointer came from inside the window or is already on it. The inner edge
    /// is 0.6 insets wide; coming from inside, it reaches from two insets out
    /// to 1.5 insets in until the pointer has rested on it.
    func edges(at location: CGPoint, windowFrame frame: NSRect, toolbarShown: Bool, contentInset inset: CGFloat) -> Edges {
        let x = location.x - frame.minX
        let edgeTopInset: CGFloat = toolbarShown ? 16 : 0
        let withinEdgeHeight = location.y >= frame.minY && location.y < frame.maxY - edgeTopInset
        let outsideWidth = wasInWindow || outerEntered != nil ? FloatingSidebarMetrics.extendedOutside : FloatingSidebarMetrics.nearOutside
        let onOuterEdge = withinEdgeHeight && x >= -outsideWidth && x < 0
        let prewarming = wasInWindow && innerEntered == nil
        let innerMinX: CGFloat = prewarming ? -2 * inset : 0
        let innerMaxX = prewarming ? 1.5 * inset : 0.6 * inset
        let onInnerEdge = withinEdgeHeight && x >= innerMinX && x < innerMaxX
        return Edges(x: x, inWindow: frame.contains(location), onInnerEdge: onInnerEdge, onOuterEdge: onOuterEdge)
    }

    /// Records an observation at `now`. `lastMovement` is when the pointer last
    /// moved. A shown sidebar stays while the pointer is within it (plus 80 pt)
    /// or on an edge, or while `keepShown`. A hidden one comes out at the
    /// earliest of: the pointer stopped for 0.08 s, rested 0.15 s on the inner
    /// edge, or rested 0.16 s on the outer edge.
    mutating func record(_ edges: Edges, now: TimeInterval, lastMovement: TimeInterval, isShown: Bool,
                         sidebarWidth: CGFloat, keepShown: () -> Bool) -> Decision {
        outerEntered = edges.onOuterEdge ? outerEntered ?? now : nil
        innerEntered = edges.onInnerEdge ? innerEntered ?? now : nil
        wasInWindow = edges.inWindow
        if isShown {
            let withinSidebar = edges.inWindow
                && edges.x < sidebarWidth + FloatingSidebarMetrics.margin + FloatingSidebarMetrics.sidebarHoverSlack
            return !withinSidebar && !edges.onOuterEdge && !edges.onInnerEdge && !keepShown() ? .hide : .idle
        }
        guard edges.onInnerEdge || edges.onOuterEdge else { return .idle }
        let deadline = min(lastMovement + FloatingSidebarMetrics.mouseStop,
                           innerEntered.map { $0 + FloatingSidebarMetrics.innerLinger } ?? .infinity,
                           outerEntered.map { $0 + FloatingSidebarMetrics.outerLinger } ?? .infinity)
        return now >= deadline ? .show : .wait(deadline)
    }
}

/// The floating sidebar's panels and views, from its floating frame on screen
/// (`target`) and the browser window's frame.
struct FloatingSidebarGeometry {
    var target: NSRect
    var window: NSRect

    /// The panel reaches from the window's left edge to the resize strip past the sidebar's
    /// right edge, so the sidebar slides in from the window edge and is clipped there (Arc
    /// draws it inside its window), instead of sliding across whatever lies left of the window.
    var panel: NSRect {
        let strip = SidebarResizeRegionView.Metrics.width - SidebarResizeRegionView.Metrics.overlap
        return NSRect(x: window.minX, y: target.minY, width: target.maxX - window.minX + strip, height: target.height)
    }

    /// The sidebar inside the panel: in place, or tucked out past the window edge.
    func slider(shown: Bool) -> NSRect {
        NSRect(x: shown ? target.minX - window.minX : -target.width - FloatingSidebarMetrics.hiddenGap, y: 0,
               width: target.width, height: target.height)
    }

    /// The shadow panel covers the window's height from its left edge to the
    /// shadow's right edge; like Arc's in-window shadow it is cut off at the
    /// window's edges.
    var shadowPanel: NSRect {
        NSRect(x: window.minX, y: window.minY,
               width: min(window.width, target.maxX - window.minX + FloatingSidebarMetrics.shadowOutset), height: window.height)
    }

    /// The shadow image's frame in the shadow panel for a sidebar frame in the panel.
    func shadow(forSlider frame: NSRect) -> NSRect {
        frame.offsetBy(dx: 0, dy: panel.minY - window.minY)
            .insetBy(dx: -FloatingSidebarMetrics.shadowOutset, dy: -FloatingSidebarMetrics.shadowOutset)
    }

    /// The resize strip beside the shown sidebar, in the panel.
    func resizeRegion(previewsHidden: Bool) -> NSRect {
        let margin = panel.minY - window.minY
        let container = NSRect(x: 0, y: -margin, width: panel.width, height: window.height)
        var sidebar = slider(shown: true)
        // Previewing the hidden sidebar is a zero-width container, which takes the strip to the window's edge.
        if previewsHidden { sidebar.size.width = 0 }
        return SidebarResizeRegionView.frame(forSidebar: sidebar, in: container)
    }
}
