import AppKit
import SwiftUI

/// Arc's floating command bar colours and chrome.
///
/// Every colour here is appearance-dynamic, like Arc's asset-catalogue
/// colours: the panel's resolved appearance (see
/// `SpaceTheme.commandBarAppearance`) chooses the light or dark variant.
enum CommandBarStyle {
    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    private static func gray(_ white: CGFloat, _ alpha: CGFloat) -> NSColor {
        NSColor(srgbRed: white, green: white, blue: white, alpha: alpha)
    }

    // MARK: ARC_CommandBar.bundle colour assets (CommandBar/Assets.swift)

    /// CommandBarTextPrimaryColor: titles of deselected rows.
    static let textPrimary = dynamic(light: gray(0, 0.8), dark: gray(1, 0.8))
    /// CommandBarTextSecondaryColor: subtitles and trailing labels of deselected rows.
    static let textSecondary = dynamic(light: gray(0, 0.33), dark: gray(1, 0.33))
    /// CommandBarAccessoryForegroundColor: deselected arrow glyph and type-travel icon/pill text.
    static let accessoryForeground = dynamic(light: gray(0, 0.5), dark: gray(1, 0.66))
    /// CommandBarAccessoryBackgroundColor: deselected arrow and type-travel pill backgrounds.
    static let accessoryBackground = dynamic(light: gray(0, 0.05), dark: gray(1, 0.05))
    /// CommandBarHairlineDividerColor: the line between the input and the results.
    static let hairlineDivider = dynamic(light: gray(0, 0.1), dark: gray(1, 0.1))
    /// CommandBarRowHoverBackgroundColor: CommandBarSuggestionRowView.Theme.hoveredColor.
    static let rowHoverBackground = dynamic(light: gray(0, 0.05), dark: gray(1, 0.05))

    // MARK: Shared ARCUI / BaseAssets colours

    /// ARCUI PopoverInputText (Display P3): the typed text.
    static let inputText = dynamic(
        light: NSColor(displayP3Red: 0.055, green: 0.059, blue: 0.063, alpha: 0.8),
        dark: NSColor(displayP3Red: 0.98, green: 0.984, blue: 1, alpha: 0.9))
    /// BaseAssets BasePrimary: the search glyph.
    static let basePrimary = dynamic(light: .black, dark: .white)

    // MARK: Selected row palette

    /// Selected title, selected trailing label, selected arrow background and
    /// selected favicon tile all use NSColor.whiteColor.
    static let selectedForeground = NSColor.white
    /// Selected subtitle: whiteColor with alpha 0.5.
    static let selectedSecondary = NSColor.white.withAlphaComponent(0.5)
    /// Folder pill selected background: whiteColor with alpha 0.12.
    static let selectedPillBackground = NSColor.white.withAlphaComponent(0.12)

    // MARK: Space and folder suggestion metrics

    /// The shared 13 pt system font taken through NSFontManager weight 7, which
    /// AppKit resolves to the Medium face.
    static let typeTravelFont = Font.system(size: 13, weight: .medium)
    /// Icon tile: 24 x 24.
    static let typeTravelIconSide: CGFloat = 24
    /// Icon tile and capsule: radius 4, continuous.
    static let typeTravelCornerRadius: CGFloat = 4
    /// Row stack and title stack spacing: 8 (NSStackView default).
    static let typeTravelSpacing: CGFloat = 8
    /// Capsule height constraint: 24.
    static let pillHeight: CGFloat = 24
    /// Capsule leading (without an icon) and trailing insets: 8.
    static let pillHorizontalInset: CGFloat = 8
    /// Custom spacing after the prefix label: 4.
    static let pillPrefixSpacing: CGFloat = 4

    // MARK: Popover background (translucent style, decorative border)

    /// Material: (.popover, .followsWindowActiveState, .withinWindow, false).
    static let material: NSVisualEffectView.Material = .popover
    /// Wash layer: whiteColor or RGB 0.065 at wash alpha 0.7.
    static let wash = dynamic(light: NSColor.white.withAlphaComponent(0.7),
                              dark: NSColor(red: 0.065, green: 0.065, blue: 0.065, alpha: 0.7))
    /// Decorative outer border, one device pixel wide.
    static let outerBorder = dynamic(light: NSColor.black.withAlphaComponent(0.34),
                                     dark: NSColor.black.withAlphaComponent(0.9))
    /// Decorative inner border, 1 pt, inset by the outer width.
    static let innerBorder = dynamic(light: .clear, dark: NSColor.white.withAlphaComponent(0.23))

    // MARK: Command bar shadow

    static let shadowOpacity: Float = 0.5
    static let shadowRadius: CGFloat = 48
    /// Arc's (0, 24) is in its shadow view's flipped space: 24 pt downward.
    static let shadowDownwardOffset: CGFloat = 24

    /// Crack adaptation: the bar is a separate child panel, so the panel grows
    /// by a transparent margin to hold the in-panel layer shadow. A CALayer
    /// shadowRadius acts as the Gaussian sigma: Arc's shadow fades to the page
    /// colour ~140 pt below, ~100 pt above and ~120 pt beside the bar, matching
    /// sigma 48 shifted 24 pt down. The margin covers 3 sigma so the panel edge
    /// never cuts the shadow (a 56/80 pt margin left a hard rectangle).
    static let shadowExtent: CGFloat = 3 * shadowRadius
    static let shadowOutsets = NSEdgeInsets(
        top: shadowExtent - shadowDownwardOffset,
        left: shadowExtent,
        bottom: shadowExtent + shadowDownwardOffset,
        right: shadowExtent)

    /// Arc's ShadowView lives inside the browser window, so the window bounds
    /// clip the shadow. Crack clips the panel's margin to the same bounds; this
    /// also keeps the transparent margin off neighbouring apps' windows.
    static func outsets(_ outsets: NSEdgeInsets, for bar: NSRect, clippedTo clip: NSRect) -> NSEdgeInsets {
        NSEdgeInsets(top: max(0, min(outsets.top, clip.maxY - bar.maxY)),
                     left: max(0, min(outsets.left, bar.minX - clip.minX)),
                     bottom: max(0, min(outsets.bottom, bar.minY - clip.minY)),
                     right: max(0, min(outsets.right, clip.maxX - bar.maxX)))
    }
}

/// The command bar's shadow: a black layer shadow around the bar's rounded
/// rect. A translucent background has no opaque fill, so Arc masks the shadow
/// out of the bar's interior.
struct CommandBarShadow: NSViewRepresentable {
    let outsets: NSEdgeInsets
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> CommandBarShadowView { CommandBarShadowView() }

    func updateNSView(_ view: CommandBarShadowView, context: Context) {
        view.outsets = outsets
        view.cornerRadius = cornerRadius
        view.needsLayout = true
    }
}

final class CommandBarShadowView: NSView {
    var outsets = NSEdgeInsets()
    var cornerRadius: CGFloat = 12
    private let shadowLayer = CALayer()
    private let mask = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = CommandBarStyle.shadowOpacity
        shadowLayer.shadowRadius = CommandBarStyle.shadowRadius
        // This view is not flipped: a negative y offset moves the shadow down.
        shadowLayer.shadowOffset = CGSize(width: 0, height: -CommandBarStyle.shadowDownwardOffset)
        mask.fillRule = .evenOdd
        shadowLayer.mask = mask
        layer?.addSublayer(shadowLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowLayer.frame = bounds
        let bar = NSRect(x: outsets.left, y: outsets.bottom,
                         width: max(0, bounds.width - outsets.left - outsets.right),
                         height: max(0, bounds.height - outsets.top - outsets.bottom))
        let barPath = CGPath(roundedRect: bar, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        shadowLayer.shadowPath = barPath
        let cutout = CGMutablePath()
        cutout.addRect(bounds)
        cutout.addPath(barPath)
        mask.frame = bounds
        mask.path = cutout
        CATransaction.commit()
    }
}
