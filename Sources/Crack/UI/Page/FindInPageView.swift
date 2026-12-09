import AppKit
import CoreText

/// Arc's find bar (AppKit). The owner supplies the find state and receives
/// its actions.
@MainActor
final class FindInPageView: NSView, NSTextFieldDelegate {
    var onQueryUpdated: ((String) -> Void)?
    var onNextResult: (() -> Void)?
    var onPreviousResult: (() -> Void)?
    var onDismiss: (() -> Void)?

    private static let baseAssets = Bundle(url: CrackIconResources.root.appendingPathComponent("ARCClients_BaseAssets.bundle"))
    private static let arcUI = Bundle(url: CrackIconResources.root.appendingPathComponent("ARCUI_ARCUI.bundle"))
    static func baseColor(_ name: String) -> NSColor { NSColor(named: name, bundle: baseAssets) ?? .clear }
    static func arcUIColor(_ name: String) -> NSColor { NSColor(named: name, bundle: arcUI) ?? .clear }

    /// Arc's label font: systemFont 13.
    static let labelFont = NSFont.systemFont(ofSize: 13)
    /// Arc's small caps font: systemFont 12 with feature types 37 and 38 set to
    /// selector 1 (lower- and upper-case small caps).
    static let smallCapsFont: NSFont = {
        let base = NSFont.systemFont(ofSize: 12)
        let features: [[NSFontDescriptor.FeatureKey: Int]] = [
            [.typeIdentifier: kLowerCaseType, .selectorIdentifier: kLowerCaseSmallCapsSelector],
            [.typeIdentifier: kUpperCaseType, .selectorIdentifier: kUpperCaseSmallCapsSelector],
        ]
        let descriptor = base.fontDescriptor.addingAttributes([.featureSettings: features])
        return NSFont(descriptor: descriptor, size: 0) ?? base
    }()

    // Fixed init constants: searchIconSize 15, leftTitleMargin 32, separatorMargin 7.
    private static let searchIconSize: CGFloat = 15
    private static let leftTitleMargin: CGFloat = 32
    private static let separatorMargin: CGFloat = 7

    private let searchIcon = NSImageView()
    let textField = NSTextField()
    private let resultsContainer = FindInPageSingleViewContainer()
    private let closeButton: FindInPageButton
    private let previousButton: FindInPageButton
    private let nextButton: FindInPageButton
    private let activeMatchLabel = FindInPageView.resultLabel()
    private let slashLabel = FindInPageView.resultLabel()
    private let totalResultsLabel = FindInPageView.resultLabel()
    private lazy var resultsStack = NSStackView(views: [activeMatchLabel, slashLabel, totalResultsLabel])
    private lazy var navigationStack = NSStackView(views: [resultsStack, previousButton, nextButton])
    private let noResultsLabel = FindInPageView.resultLabel()
    private let separatorLayer = CALayer()
    /// Set by flagsChanged: (modifierFlags >> 17) & 1, the Shift bit.
    private var searchBackwards = false
    private(set) var resultType: FindInPageResultType = .empty

    override init(frame: NSRect) {
        // Feather icon glyphs: x U+EA11, arrowUp U+E914, arrowDown U+E90C,
        // search U+E9CC; 16 pt.
        closeButton = FindInPageButton(glyph: 0xEA11)
        previousButton = FindInPageButton(glyph: 0xE914)
        nextButton = FindInPageButton(glyph: 0xE90C)
        super.init(frame: frame)
        slashLabel.stringValue = "/"
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        updateShadow()

        searchIcon.image = CrackIconResources.glyph(0xE9CC, font: "icomoon", size: Self.searchIconSize)
        searchIcon.imageScaling = .scaleNone
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(searchIcon)

        textField.placeholderString = "Find in page..."
        textField.font = Self.labelFont
        textField.textColor = Self.baseColor("ForegroundPrimary")
        textField.isBezeled = false
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.usesSingleLineMode = true
        textField.cell?.isScrollable = true
        textField.cell?.wraps = false
        textField.lineBreakMode = .byClipping
        textField.delegate = self
        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(textField)

        resultsContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(resultsContainer)

        closeButton.target = self
        closeButton.action = #selector(dismiss(_:))
        previousButton.target = self
        previousButton.action = #selector(findPrevious(_:))
        nextButton.target = self
        nextButton.action = #selector(findNext(_:))
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(closeButton)

        resultsStack.orientation = .horizontal
        resultsStack.spacing = 0
        resultsStack.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 6)
        navigationStack.orientation = .horizontal
        navigationStack.spacing = 0
        navigationStack.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 3)
        for stack in [resultsStack, navigationStack] {
            stack.setHuggingPriority(.required, for: .horizontal)
            stack.setClippingResistancePriority(.required, for: .horizontal)
        }
        noResultsLabel.stringValue = "Not Found"
        noResultsLabel.textColor = Self.baseColor("FindInPageError")

        separatorLayer.borderWidth = 1
        separatorLayer.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(),
                                  "hidden": NSNull(), "borderColor": NSNull()]
        separatorLayer.isHidden = true
        layer?.addSublayer(separatorLayer)

        NSLayoutConstraint.activate([
            searchIcon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            searchIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 26),
            searchIcon.heightAnchor.constraint(equalToConstant: 26),
            textField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.leftTitleMargin),
            textField.trailingAnchor.constraint(equalTo: resultsContainer.leadingAnchor, constant: -4),
            textField.centerYAnchor.constraint(equalTo: centerYAnchor),
            textField.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            textField.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            resultsContainer.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor),
            resultsContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A text field that ignores hits: borderless, non-editable, no background,
    /// PopoverInputText, the label font then small caps.
    private static func resultLabel() -> NSTextField {
        let label = FindInPageNoHitTestTextField(labelWithString: "")
        label.isBezeled = false
        label.isBordered = false
        label.isEditable = false
        label.drawsBackground = false
        label.textColor = arcUIColor("PopoverInputText")
        label.font = labelFont
        label.font = smallCapsFont
        return label
    }

    // MARK: State

    /// The text field takes the state's text when they differ; typing sends
    /// the same text back through onQueryUpdated, so this never fights the user.
    func configure(text: String, result: FindInPageResultType) {
        if textField.stringValue != text { textField.stringValue = text }
        setResultType(result)
    }

    /// Only on a real change.
    private func setResultType(_ type: FindInPageResultType) {
        if case let .results(count, active) = type {
            activeMatchLabel.stringValue = String(active)
            totalResultsLabel.stringValue = String(count)
        }
        guard type != resultType else { return }
        let wasCase = resultType.caseIndex
        resultType = type
        guard wasCase != type.caseIndex else { return }
        switch type {
        case .empty:
            resultsContainer.set(nil, insets: NSEdgeInsetsZero)
        case .results:
            resultsContainer.set(navigationStack, insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 3))
        case .noResults:
            resultsContainer.set(noResultsLabel, insets: NSEdgeInsets(top: -1, left: 0, bottom: 0, right: 6))
        }
        needsLayout = true
    }

    var isEditing: Bool {
        guard let editor = textField.currentEditor() else { return false }
        return window?.firstResponder === editor
    }

    func focusField() {
        guard let window else { return }
        if !isEditing { window.makeFirstResponder(textField) }
    }

    /// Select All while editing.
    func selectAllText() { textField.currentEditor()?.selectAll(nil) }

    // MARK: Drawing

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        // PopoverBackground, cornerRadius 5, no border.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Self.baseColor("PopoverBackground").cgColor
            separatorLayer.borderColor = Self.baseColor("FindInPageSeparator").cgColor
        }
        layer?.cornerRadius = 5
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateShadow()
        needsDisplay = true
    }

    /// NSShadow(style: ShadowStyle(radius 5, offset (0, -3)), color: PopoverShadow).
    private func updateShadow() {
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 5
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        var color = NSColor.clear
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = NSColor(cgColor: Self.baseColor("PopoverShadow").cgColor) ?? .clear
        }
        shadow.shadowColor = color
        self.shadow = shadow
    }

    override func layout() {
        super.layout()
        // (closeButton.minX - 1.5, 7, 1, height - 14).
        separatorLayer.frame = NSRect(x: closeButton.frame.minX - 1.5, y: Self.separatorMargin,
                                      width: 1, height: bounds.height - 2 * Self.separatorMargin)
        separatorLayer.isHidden = resultsContainer.contentView == nil
    }

    // MARK: Actions

    @objc private func dismiss(_ sender: Any?) { onDismiss?() }
    @objc private func findPrevious(_ sender: Any?) { onPreviousResult?() }
    @objc private func findNext(_ sender: Any?) { onNextResult?() }

    override func flagsChanged(with event: NSEvent) {
        searchBackwards = (event.modifierFlags.rawValue >> 17) & 1 == 1
        super.flagsChanged(with: event)
    }

    func controlTextDidChange(_ obj: Notification) { onQueryUpdated?(textField.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            onDismiss?(); return true
        case #selector(NSResponder.insertNewline(_:)):
            // Only while the view is shown.
            if !isHidden { searchBackwards ? onPreviousResult?() : onNextResult?() }
            return true
        case #selector(NSResponder.moveUp(_:)):
            onPreviousResult?(); return true
        case #selector(NSResponder.moveDown(_:)):
            onNextResult?(); return true
        default:
            return false
        }
    }
}

private extension FindInPageResultType {
    var caseIndex: Int {
        switch self {
        case .empty: 0
        case .results: 1
        case .noResults: 2
        }
    }
}

/// ARCUI SingleViewContainer: one hosted view pinned at its insets; empty
/// when nothing is hosted.
@MainActor
final class FindInPageSingleViewContainer: NSView {
    private(set) var contentView: NSView?
    private var contentConstraints: [NSLayoutConstraint] = []
    private lazy var emptyWidth = widthAnchor.constraint(equalToConstant: 0)

    func set(_ view: NSView?, insets: NSEdgeInsets) {
        NSLayoutConstraint.deactivate(contentConstraints)
        contentConstraints = []
        if contentView !== view { contentView?.removeFromSuperview() }
        contentView = view
        guard let view else {
            emptyWidth.isActive = true
            return
        }
        emptyWidth.isActive = false
        view.translatesAutoresizingMaskIntoConstraints = false
        if view.superview !== self { addSubview(view) }
        contentConstraints = [
            view.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: insets.bottom),
            trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: insets.right),
        ]
        NSLayoutConstraint.activate(contentConstraints)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        emptyWidth.isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Arc's NoHitTestTextField.
private final class FindInPageNoHitTestTextField: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Arc's hoverable button as the find bar uses it: NSButtonTypeMomentaryChange,
/// borderless, contentEdgeInsets 5 on every side added to the intrinsic size,
/// clear background, GrayA4 while hovered and enabled, cornerRadius 6
/// continuous, tracking options 0x223, and PopoverInputText as the content tint.
@MainActor
final class FindInPageButton: NSButton {
    private static let contentInset: CGFloat = 5
    private var isHovered = false { didSet { if isHovered != oldValue { refreshBackground() } } }
    private var trackingArea: NSTrackingArea?

    init(glyph: UInt16) {
        super.init(frame: .zero)
        setButtonType(.momentaryChange)
        isBordered = false
        title = ""
        image = CrackIconResources.glyph(glyph, font: "icomoon", size: 16)
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        contentTintColor = FindInPageView.arcUIColor("PopoverInputText")
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        let width = size.width == NSView.noIntrinsicMetric ? 0 : size.width
        let height = size.height == NSView.noIntrinsicMetric ? 0 : size.height
        return NSSize(width: width + 2 * Self.contentInset, height: height + 2 * Self.contentInset)
    }

    override var isEnabled: Bool { didSet { refreshBackground() } }

    /// mouseEntered/mouseMoved: hovered only while the window's hit-test
    /// target at the pointer is this button or one of its descendants.
    private func updateHover() {
        guard let window, let content = window.contentView else { isHovered = false; return }
        let point = content.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard let hit = content.hitTest(point) else { isHovered = false; return }
        isHovered = hit === self || hit.isDescendant(of: self)
    }

    override func mouseEntered(with event: NSEvent) { updateHover(); super.mouseEntered(with: event) }
    override func mouseMoved(with event: NSEvent) { updateHover(); super.mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { isHovered = false; super.mouseExited(with: event) }
    override func viewDidHide() { super.viewDidHide(); isHovered = false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshBackground()
    }

    private func refreshBackground() {
        let color = isHovered && isEnabled ? FindInPageView.arcUIColor("GrayA4") : NSColor.clear
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = color.cgColor
        }
    }
}
