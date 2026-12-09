import AppKit
import QuartzCore

/// Arc's link status view. The owning controller supplies visibility and
/// position; this view never participates in hit testing.
@MainActor
final class LinkHoverStatusView: NSView {
    enum Style { case compact, expanded }

    static let font = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let compactWidth: CGFloat = 400
    static let minimumHeight: CGFloat = 24

    private let backgroundView = LinkHoverStatusBackgroundView()
    private let stack = NSStackView()
    private(set) var textField = NSTextField(labelWithAttributedString: NSAttributedString())
    private(set) var iconView = NSImageView()
    private var originalText = NSAttributedString()
    private var preferredLineBreakMode: NSLineBreakMode?

    var style: Style = .compact {
        didSet {
            guard oldValue != style else { return }
            applyText()
            invalidateIntrinsicContentSize()
        }
    }

    /// Arc resolves optional AppearanceBasedConfiguration.palette.background
    /// separately from the underlying popover visual effect.
    var overlayColor: NSColor? {
        get { backgroundView.overlayColor }
        set { backgroundView.overlayColor = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        addSubview(backgroundView)
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        textField.font = Self.font
        textField.usesSingleLineMode = true
        textField.maximumNumberOfLines = 1
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(textField)
        iconView.isHidden = true
        addSubview(stack)
        NSLayoutConstraint.activate([
            backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundView.topAnchor.constraint(equalTo: topAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumHeight)
        ])
        refreshAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setContent(_ attributedText: NSAttributedString, image: NSImage? = nil,
                    preferredLineBreakMode: NSLineBreakMode? = nil) {
        originalText = attributedText.copy() as! NSAttributedString
        self.preferredLineBreakMode = preferredLineBreakMode
        iconView.image = image
        iconView.isHidden = image == nil
        applyText()
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private func applyText() {
        let text = NSMutableAttributedString(attributedString: originalText)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = preferredLineBreakMode
            ?? (style == .compact ? .byTruncatingMiddle : .byTruncatingTail)
        text.addAttribute(.paragraphStyle, value: paragraph,
                          range: NSRange(location: 0, length: text.length))
        textField.attributedStringValue = text
        textField.lineBreakMode = paragraph.lineBreakMode
    }

    override var intrinsicContentSize: NSSize {
        let text = textField.intrinsicContentSize
        let icon = iconView.isHidden ? NSSize.zero : iconView.intrinsicContentSize
        let width = text.width + 18 + (iconView.isHidden ? 0 : icon.width + 6)
        return NSSize(width: style == .compact ? min(Self.compactWidth, width) : width,
                      height: max(Self.minimumHeight, max(text.height, icon.height)))
    }

    override var fittingSize: NSSize { intrinsicContentSize }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    private func refreshAppearance() {
        iconView.contentTintColor = LinkHoverStatusColors.baseSecondary
        backgroundView.needsDisplay = true
    }
}

/// Exact BaseAssets renditions used by StatusText. They remain dynamic native
/// colors so attributed text and image tint follow the view's appearance.
extension LinkHoverStatusColors {
    static let floatingScrimBorder = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor(srgbRed: dark ? 1 : 0, green: dark ? 1 : 0,
                       blue: dark ? 1 : 0, alpha: CGFloat(dark ? Float(0.2) : Float(0.1)))
    }
}

@MainActor
private final class LinkHoverStatusBackgroundView: NSView {
    private let effect = NSVisualEffectView()
    private let overlay = CALayer()
    var overlayColor: NSColor? {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        effect.material = .popover
        effect.blendingMode = .withinWindow
        effect.wantsLayer = true
        addSubview(effect)
        overlay.zPosition = 3
        layer?.addSublayer(overlay)
    }

    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }

    override func layout() {
        super.layout()
        let radius = bounds.height * 0.5
        effect.frame = bounds
        effect.layer?.cornerRadius = radius
        effect.layer?.masksToBounds = true
        // Arc wraps its independently owned overlay layer in a disabled-action
        // CATransaction. AppKit's backing layers already follow native layout;
        // an ordinary CALayer otherwise adds implicit resize animations.
        withoutImplicitLayerActions {
            overlay.frame = bounds
            overlay.cornerRadius = radius
        }
        layer?.cornerRadius = radius
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius,
                                   cornerHeight: radius, transform: nil)
    }

    override func updateLayer() {
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.12
        layer?.shadowRadius = 5
        layer?.shadowOffset = .zero
        layer?.borderColor = LinkHoverStatusColors.floatingScrimBorder.cgColor
        layer?.borderWidth = 1
        layer?.masksToBounds = false
        withoutImplicitLayerActions {
            overlay.backgroundColor = overlayColor?.cgColor
        }
    }
}

@MainActor
private func withoutImplicitLayerActions(_ updates: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    updates()
}
