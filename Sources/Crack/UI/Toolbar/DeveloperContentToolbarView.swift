import AppKit
import CoreText
import SwiftUI

/// Arc's developer toolbar, distinct from the ordinary navigation toolbar.
struct DeveloperContentToolbarView: View {
    let url: String
    var paneTabID: UUID?
    @Environment(SidebarStore.self) private var store
    @Environment(SidebarUIState.self) private var ui
    @Environment(KeyBindingRegistry.self) private var bindings
    @Environment(\.sidebarActions) private var actions
    /// ContentPanelContainerView owns one spring manager per panel.
    @State private var springManager = DeveloperToolbarSpringManager()
    /// Written by the text view's focus callback without an animation.
    @State private var isFocused = false
    // The content panel inherits WindowTheme.windowAppearance or the app
    // appearance, independently from contentOverBackgroundAppearance used by
    // the sidebar. Crack's full-size window uses the latter for its chrome.
    private var colorScheme: ColorScheme {
        _ = ApplicationAppearanceInvalidation.shared.revision
        return store.focusedSpace.theme.windowIsDark ? .dark : .light
    }

    private var palette: SpacePalette {
        store.focusedSpace.theme.palette(dark: colorScheme == .dark)
    }

    private func send(_ action: String) { actions.paneToolbarAction(paneTabID, action) }
    private var secure: Bool {
        let scheme = URL(string: url)?.scheme?.lowercased()
        return scheme == "https" || scheme == "chrome" || scheme == "chrome-extension"
    }
    private var foreground: Color { palette.maxContrast }

    var body: some View {
        HStack(spacing: 0) {
            button(secure ? "lock.fill" : "info", label: "Site Settings", weight: .semibold) { send("siteSettings") }
            Spacer().frame(width: 5)
            // ContentPanelTextViewContainer(height: 40), then OffsetEffect(0,
            // springManager.offset). Arc also declares spring(0.35, 0.4) keyed
            // to the offset, but its rendered URL follows the per-frame Motion
            // values (RMS 1.0 px over eight recorded bounces). SwiftUI did not
            // reposition Crack's hosted NSTextField for an offset-only change,
            // so the representable applies the same offset to its field.
            DeveloperToolbarURL(url: url, color: NSColor(foreground), height: ContentToolbarVisibility.developerHeight,
                                verticalOffset: springManager.offset,
                                firstResponderChange: { isFocused = $0 },
                                focus: { actions.focusDeveloperURL(paneTabID, $0, $1) },
                                change: { actions.editDeveloperURL(paneTabID, $0, $1, false) },
                                submit: { actions.editDeveloperURL(paneTabID, $0, $1, true) },
                                cancel: { send("focusPage") })
            .frame(maxWidth: .infinity)
            button("link", label: "Copy Link", shortcutID: "copyURL") { send("copyURL") }
            // Native's Copy/Capture tuple receives the shared 28pt frame on
            // each child, including this divider's already padded content.
            divider.frame(width: 28, height: 28)
            buttonImage("window-screenshot-icon", label: "Capture Window", bundle: "ARC_SiteControlCenter") { send("captureWindow") }
                .background(CaptureWindowAnchor(paneTabID: paneTabID))
            button("camera", label: "Capture", shortcutID: "capturePage") { send("capture") }
            divider
            button("terminal", label: "Toggle Console", shortcutID: "jsConsole") { send("toggleConsole") }
            button("network", label: "Toggle Network Panel") { send("toggleNetwork") }
            button("scope", label: "Inspect Element", shortcutID: "inspectElement") { send("inspectElement") }
            divider
            pinnedExtensions
            buttonImage("ExtensionsIcon", label: "Extensions Menu", bundle: "ARC_ContentPanel") { send("extensions") }
                .background(DeveloperExtensionsAnchor(paneTabID: paneTabID))
            button("square.split.2x1", label: "Split View Menu") { send("splitView") }
            if let paneTabID, ui.splitPaneIDs.count > 1 {
                button("xmark", label: "Close this Split Pane") { actions.closePane(paneTabID) }
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .frame(height: ContentToolbarVisibility.developerHeight)
        .disabled(!(paneTabID.flatMap { ui.paneContentCommands[$0] } ?? ui.contentCommands).canOperatePage)
        // The 40pt control row (frame, leading 8, trailing 5) receives
        // `.background(isFocused ? Color(focusColor) : EmptyView())` before the
        // panel's own background.
        .background { if isFocused { Color(nsColor: focusColor) } }
        .foregroundStyle(foreground)
        .background {
            DeveloperToolbarStripes(background: colorScheme == .dark ? palette.commandHighlight : palette.tooltipBackground.opacity(0.35),
                                    stripe: .white.opacity(colorScheme == .dark ? 0.02 : 0.3))
                // Arc's translucent ContentPanel sits over the web blueprint's
                // FullOpacityBackgroundPrimary, not the webpage theme color.
                // Put that same named asset under this separately hosted bar.
                .background(contentBackground)
        }
        // ContentPanel's ZStack is bottom-aligned and ends with an unstyled
        // SwiftUI.Divider over its 40pt background and control row.
        .overlay(alignment: .bottom) { Divider() }
        // The full-size-content NSWindow otherwise donates its title-bar safe
        // area to this fixed-height host and pushes its controls below center.
        .ignoresSafeArea()
        .environment(\.colorScheme, colorScheme)
        // The container bounces only for a refresh reported less than one second
        // ago (CACurrentMediaTime() − time < 1).
        .onChange(of: ui.lastRefreshedTime) { _, time in
            guard CACurrentMediaTime() - time < 1 else { return }
            if DeveloperToolbarSpringTrace.enabled { NSLog("CRACK_DEVTOOLBAR_SPRING_TRACE bounce t=%.4f", CACurrentMediaTime()) }
            springManager.bounce()
        }
    }

    /// The palette's primary foreground rebuilt through its HSBA components with
    /// alpha replaced by 0.1.
    private var focusColor: NSColor {
        let base = NSColor(palette.foregroundPrimary)
        let color = NSColor(cgColor: base.cgColor) ?? base
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        switch color.colorSpace.colorSpaceModel {
        case .rgb: color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        case .gray: color.getWhite(&brightness, alpha: &alpha)
        default: break
        }
        return NSColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 0.1)
    }

    private var contentBackground: Color {
        let bundle = Bundle(url: CrackIconResources.root.appendingPathComponent("ARCClients_BaseAssets.bundle"))
        return Color("FullOpacityBackgroundPrimary", bundle: bundle)
    }

    private var divider: some View {
        // The divider is overlaid with the palette's hover color, then framed.
        Divider().overlay(dividerColor)
            .frame(width: 1.5, height: 20)
            .padding(.horizontal, 7.5)
    }

    private var dividerColor: Color {
        let theme = store.focusedSpace.theme
        let dark = colorScheme == .dark
        if let colors = theme.sidebarColors,
           let hover = (dark ? colors.dark : colors.light).hover { return Color(nsColor: hover.nsColor) }
        let primary: ThemeRGBA
        if theme.usesArcDefaultTheme {
            primary = NSColor(displayP3Red: 49 / 255, green: 57 / 255, blue: 251 / 255, alpha: 1).themeRGBA
        } else {
            primary = ThemeRGBA(hex: theme.editor?.primaryColor ?? theme.accent ?? theme.colors.first ?? "#DDDDDD")
        }
        return ThemeSemanticPalette.make(primary, dark: dark).hover.color
    }

    private var pinnedExtensions: some View {
        let extensions = ExtensionStore.forProfile(store.focusedProfile.id)
        return ForEach(extensions.pinnedIDs, id: \.self) { id in
            if let entry = extensions.entries.first(where: { $0.extensionID == id }) {
                DeveloperToolbarButton(label: entry.name, action: {
                    send("extension:" + id)
                }) {
                    // Arc's ToolbarActionImageView for this pane's page.
                    ToolbarActionImageView(fallbackIcon: entry.icon,
                                           key: ToolbarActionKey(extensionID: id, page: paneTabID ?? store.selectedTabID) {
                                               [actions, paneTabID] in actions.pageBrowser(paneTabID)
                                           })
                        .scaledToFit().frame(width: 18, height: 18)
                }
                .arcTooltip(entry.name, palette: palette)
            }
        }
    }

    private func button(_ symbol: String, label: String, shortcutID: String? = nil, weight: Font.Weight = .regular,
                        color: Color? = nil, action: @escaping () -> Void) -> some View {
        DeveloperToolbarButton(label: label, action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: weight)).foregroundStyle(color ?? foreground)
        }
        .arcTooltip(label, palette: palette, shortcut: shortcutID.flatMap { bindings.validShortcut(for: $0) })
    }

    private func buttonImage(_ name: String, label: String, bundle: String? = nil,
                             action: @escaping () -> Void) -> some View {
        DeveloperToolbarButton(label: label, action: action) {
            if let image = CrackIconResources.asset(name, bundle: bundle) {
                Image(nsImage: image).renderingMode(.template)
            }
        }
        .arcTooltip(label, palette: palette)
    }
}

private struct DeveloperToolbarButton<Label: View>: View {
    let label: String
    let action: () -> Void
    @ViewBuilder let content: () -> Label
    @State private var hovered = false

    var body: some View {
        Button(action: action) { content().frame(width: 28, height: 28).contentShape(Rectangle()) }
            .buttonStyle(DeveloperToolbarButtonStyle(hovered: hovered)).focusable(false)
            .onHover { hovered = $0 }
            .accessibilityLabel(label)
    }
}

private struct DeveloperToolbarButtonStyle: ButtonStyle {
    let hovered: Bool
    func makeBody(configuration: Configuration) -> some View {
        let fill = ManagedSpaceProfileControl.assetColor(configuration.isPressed ? "GrayA5" : "GrayA4", bundle: "ARCUI_ARCUI")
        return configuration.label.background {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(fill.opacity(configuration.isPressed || hovered ? 1 : 0))
        }
    }
}

private struct DeveloperToolbarStripes: View {
    let background: Color
    let stripe: Color

    var body: some View {
        GeometryReader { proxy in
            // ContentPanel.Stripes rotates each 15-point bar independently.
            // Its HStack spacing is twice the 15-point spaceWidth.
            HStack(spacing: 30) {
                ForEach(1..<max(1, Int(proxy.size.width * 2 / 30)), id: \.self) { _ in
                    stripe.frame(width: 15, height: proxy.size.height * 2)
                        .rotationEffect(.degrees(-45))
                }
            }
            .frame(maxWidth: .infinity)
            .offset(x: -7.5, y: -proxy.size.height * 0.5)
            .background(background)
        }
        .clipped()
        .allowsHitTesting(false)
    }
}

/// Arc's developer URL view: an NSView whose text field is pinned to all four
/// edges with a height constraint of the panel height (priority 750). The
/// field's vertically aligned cell centres the text inside that full-height
/// frame.
final class DeveloperToolbarTextView: NSView {
    let field = DeveloperToolbarTextField()
    private var top: NSLayoutConstraint!
    private var bottom: NSLayoutConstraint!
    /// Reports focus from the window's `firstResponder` (KVO), mapped to "the
    /// field, or a view inside it such as its field editor".
    var onFocusChange: ((Bool) -> Void)?
    private var responderObservation: NSKeyValueObservation?
    private var hasFocus = false

    /// SwiftUI OffsetEffect(x: 0, y: offset) on the container's content.
    var verticalOffset: CGFloat = 0 {
        didSet {
            guard verticalOffset != oldValue else { return }
            top.constant = verticalOffset
            bottom.constant = verticalOffset
            DeveloperToolbarSpringTrace.record(verticalOffset)
        }
    }

    init(height: CGFloat) {
        super.init(frame: .zero)
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        let fieldHeight = field.heightAnchor.constraint(equalToConstant: height)
        fieldHeight.priority = .defaultHigh
        top = field.topAnchor.constraint(equalTo: topAnchor)
        bottom = field.bottomAnchor.constraint(equalTo: bottomAnchor)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor),
            field.trailingAnchor.constraint(equalTo: trailingAnchor),
            top, bottom, fieldHeight
        ])
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
        field.drawsBackground = false
        field.isBordered = false
        field.focusRingType = .none
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        responderObservation = window?.observe(\.firstResponder, options: [.initial, .new]) { [weak self] window, _ in
            MainActor.assumeIsolated { self?.updateFocus(window.firstResponder) }
        }
        if window == nil { updateFocus(nil) }
    }

    private func updateFocus(_ responder: NSResponder?) {
        let view = responder as? NSView
        let focused = view.map { $0 === field || $0.isDescendant(of: field) } ?? false
        guard focused != hasFocus else { return }
        hasFocus = focused
        onFocusChange?(focused)
    }
}

final class DeveloperToolbarTextField: NSTextField {
    override class var cellClass: AnyClass? {
        get { DeveloperToolbarVerticallyAlignedCell.self }
        set { super.cellClass = newValue }
    }

    /// When super accepts, select the whole URL on the next main-queue turn,
    /// after the click's own caret placement.
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            DispatchQueue.main.async { [weak self] in self?.currentEditor()?.selectAll(nil) }
        }
        return became
    }
}

/// ContentPanel.VerticallyAlignedTextFieldCell: drawing, editing, selection
/// and interior drawing all use the title rect moved down by half of
/// `titleRect.height − cellSize.height`, with the cell's own height.
final class DeveloperToolbarVerticallyAlignedCell: NSTextFieldCell {
    private func centered(_ rect: NSRect) -> NSRect {
        let title = super.titleRect(forBounds: rect)
        let size = cellSize(forBounds: rect)
        return NSRect(x: title.minX, y: title.minY + (title.height - size.height) * 0.5,
                      width: title.width, height: size.height)
    }

    /// Unlike edit/select/drawInterior, which centre the title rect of the frame
    /// they receive, drawingRect centres the title rect of super's drawing rect,
    /// sized by cellSize(forBounds: drawing).
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        let drawing = super.drawingRect(forBounds: rect)
        let title = super.titleRect(forBounds: drawing)
        let size = cellSize(forBounds: drawing)
        return NSRect(x: title.minX, y: title.minY + (title.height - size.height) * 0.5,
                      width: title.width, height: size.height)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText,
                       delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: centered(rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText,
                         delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: centered(rect), in: controlView, editor: textObj, delegate: delegate,
                     start: selStart, length: selLength)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: centered(cellFrame), in: controlView)
    }
}

/// Native text-field typography stays crisp and does not inherit SwiftUI's
/// inactive-window text attenuation. Focusing it enters the shared URL editor.
private struct DeveloperToolbarURL: NSViewRepresentable {
    let url: String
    let color: NSColor
    let height: CGFloat
    var verticalOffset: CGFloat = 0
    let firstResponderChange: (Bool) -> Void
    let focus: (UUID, Bool) -> Void
    let change: (String, NSRange) -> Void
    let submit: (String, NSRange) -> Void
    let cancel: () -> Void

    func makeNSView(context: Context) -> DeveloperToolbarTextView {
        let view = DeveloperToolbarTextView(height: height)
        let field = view.field
        field.stringValue = DeveloperToolbarURLFormatting.string(for: url)
        field.isEditable = true
        field.isSelectable = true
        field.font = Self.font
        // Only maximumNumberOfLines 1, tail truncation, no background/border/focus
        // ring are configured. Single-line/scrollable cell modes move the drawn title
        // off the field editor's centred line.
        field.setAccessibilityIdentifier("contentPanelTextField")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.field = field
        field.delegate = context.coordinator
        return view
    }
    func updateNSView(_ view: DeveloperToolbarTextView, context: Context) {
        view.verticalOffset = verticalOffset
        view.onFocusChange = firstResponderChange
        let field = view.field
        let coordinator = context.coordinator
        coordinator.owner = self
        if field.delegate !== coordinator { field.delegate = coordinator }
        // Arc keeps its local text binding after Escape; a real URL change
        // replaces it. A store refresh must not erase an in-flight edit.
        if coordinator.sourceURL != url {
            coordinator.sourceURL = url
            field.stringValue = DeveloperToolbarURLFormatting.string(for: url)
        }
        // Re-applying an unchanged colour while editing resets the field
        // editor's selection (Arc's becomeFirstResponder select-all).
        if field.textColor != color {
            field.textColor = color
            field.currentEditor()?.textColor = color
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }
    static func dismantleNSView(_ view: DeveloperToolbarTextView, coordinator: Coordinator) {
        coordinator.finishEditing()
        view.field.delegate = nil
        view.onFocusChange = nil
    }
    private static let font: NSFont = {
        let url = CrackIconResources.root.appendingPathComponent("Fonts/Inconsolata-Medium.ttf")
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        return NSFont(name: "Inconsolata-Medium", size: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .medium)
    }()
    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var owner: DeveloperToolbarURL
        weak var field: NSTextField?
        var sourceURL: String?
        private let sessionID = UUID()
        private var editing = false
        private var handedOff = false

        init(owner: DeveloperToolbarURL) {
            self.owner = owner
            sourceURL = owner.url
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            guard !editing else { return }
            editing = true
            handedOff = false
            owner.focus(sessionID, true)
        }

        func controlTextDidEndEditing(_ notification: Notification) { finishEditing() }

        func finishEditing() {
            guard editing else { return }
            editing = false
            owner.focus(sessionID, false)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard !handedOff, let field else { return }
            let editor = field.currentEditor() as? NSTextView
            // Keep marked text in its originating Cocoa field editor. Moving
            // it into another window mid-composition would cancel the IME.
            guard editor?.hasMarkedText() != true else { return }
            let text = editor?.string ?? field.stringValue
            let selection = editor?.selectedRange ?? NSRange(location: (text as NSString).length, length: 0)
            handedOff = true
            owner.change(text, selection)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                finishEditing()
                owner.cancel()
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                guard !handedOff else { return true }
                handedOff = true
                owner.submit(textView.string, textView.selectedRange)
                return true
            }
            return false
        }
    }
}

/// Opt-in isolated-build trace of applied URL offsets; records numbers only.
enum DeveloperToolbarSpringTrace {
    static let enabled = ProcessInfo.processInfo.environment["CRACK_DEVTOOLBAR_SPRING_TRACE"] == "1"
    static func record(_ offset: CGFloat) {
        guard enabled else { return }
        NSLog("CRACK_DEVTOOLBAR_SPRING_TRACE t=%.4f offset=%.3f", CACurrentMediaTime(), offset)
    }
}
