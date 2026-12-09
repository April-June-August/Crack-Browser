import AppKit

/// Arc's content-drag placeholder. Its owner decides the outer frame,
/// transform and lifetime; this view only lays out the card.
@MainActor
final class ContentDragPlaceholderView: NSView {
    private let iconView: NSImageView
    private let titleView: ContentDragPlaceholderTitleField
    private let stackView: NSStackView

    init(title: String, icon: NSImage, appearance: NSAppearance? = nil) {
        iconView = NSImageView(image: icon)
        titleView = ContentDragPlaceholderTitleField(labelWithString: title)
        stackView = NSStackView(views: [iconView, titleView])
        super.init(frame: .zero)
        self.appearance = appearance
        wantsLayer = true

        // Arc converts its shared 13-point label font to the bold trait.
        titleView.font = NSFontManager.shared.convert(.systemFont(ofSize: 13), toHaveTrait: .boldFontMask)
        titleView.alignment = .center
        titleView.maximumNumberOfLines = 3
        titleView.lineBreakMode = .byWordWrapping
        titleView.cell?.truncatesLastVisibleLine = true

        stackView.orientation = .vertical
        stackView.alignment = .centerX
        stackView.spacing = 24
        stackView.translatesAutoresizingMaskIntoConstraints = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stackView)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
            stackView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            stackView.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            stackView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            stackView.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),
            stackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, icon: NSImage, appearance: NSAppearance? = nil) {
        titleView.stringValue = title
        iconView.image = icon
        self.appearance = appearance
        needsLayout = true
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            // Use the original dynamic asset. The fallback values are its exact
            // light/DarkAqua values, not sampled theme colors.
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            layer?.backgroundColor = (Self.backgroundColor ?? (dark ? NSColor.black : .white)).cgColor
        }
        layer?.cornerRadius = 20
        layer?.cornerCurve = .continuous
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func layout() {
        let width = max(0, bounds.width - 16)
        if titleView.preferredMaxLayoutWidth != width {
            titleView.preferredMaxLayoutWidth = width
        }
        super.layout()
    }

    private static let backgroundColor: NSColor? = {
        let bundle = Bundle(url: CrackIconResources.root.appendingPathComponent("ARCClients_BaseAssets.bundle"))
        return NSColor(named: "FullOpacityBackgroundPrimary", bundle: bundle)
    }()
}

@MainActor
private final class ContentDragPlaceholderTitleField: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
