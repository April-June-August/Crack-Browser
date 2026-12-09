import AppKit
import SwiftUI

/// Arc's default dialog view. The request token is Crack's adaptation for CEF
/// ownership, not a replacement decision policy.
@MainActor
struct BrowserDialogView: View {
    @ObservedObject var token: BrowserDialogToken
    private var configuration: BrowserDialogConfiguration { token.configuration }

    /// The suppression checkbox state. Only a click on the primary button reads
    /// it; Return still sends the plain confirmation.
    @State private var suppressionToggled = false

    var body: some View {
        VStack(spacing: 0) {
            prompt
                .padding(.horizontal, BrowserDialogMetrics.contentPadding)
                .padding(.top, BrowserDialogMetrics.contentPadding)
            // Footer order: toggle, auxiliary, Spacer, cancel, primary.
            HStack {
                if let title = configuration.suppressionTitle {
                    // Checkbox toggle, system 14, PopoverMessage.
                    Toggle(title, isOn: $suppressionToggled)
                        .toggleStyle(.checkbox)
                        .font(.system(size: BrowserDialogMetrics.suppressionFontSize))
                        .foregroundStyle(BrowserDialogPalette.color("PopoverMessage"))
                        .focusable(false)
                        .accessibilityIdentifier("crack-browser-dialog-suppression")
                        .padding(.leading, BrowserDialogMetrics.suppressionLeadingPadding)
                }
                if let title = configuration.auxiliaryTitle {
                    action(title, response: .auxiliary)
                }
                Spacer()
                if let title = configuration.cancelTitle {
                    action(title, response: .cancel)
                }
                action(configuration.primaryTitle, response: .primary)
            }
            .padding(.horizontal, BrowserDialogMetrics.footerPadding)
            .padding(.bottom, BrowserDialogMetrics.footerPadding)
        }
        .frame(width: configuration.width)
        .background(BrowserDialogPalette.color("PopoverBackground"))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("crack-browser-dialog-content")
    }

    @ViewBuilder private var prompt: some View {
        switch configuration.content {
        case .extensionInstall(let permissions):
            VStack(alignment: .leading, spacing: 0) {
                HStack { picture; Spacer() }
                title
                BrowserDialogPermissions(permissions: permissions)
            }
            .padding(.bottom, BrowserDialogMetrics.extensionBottomPadding)
        case .textInput(_, let placeholder, _):
            VStack(alignment: .leading, spacing: 0) {
                HStack { picture; Spacer() }
                VStack(alignment: .leading, spacing: 8) {
                    title
                    // The text input prompt. Size, colour and spacing follow Arc's dialog (two
                    // lines 18 pt apart).
                    if let message = configuration.message {
                        Text(message)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(BrowserDialogPalette.color("PopoverMessage"))
                            .lineSpacing(1)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                BrowserDialogTextField(token: token, placeholder: placeholder)
                    .frame(height: 36)
                    .padding(.top, 15)
                    .padding(.bottom, 16)
            }
            .padding(.bottom, BrowserDialogMetrics.standardBottomPadding - 16)
        case .standard:
            VStack(alignment: .leading, spacing: 0) {
                HStack { picture; Spacer() }
                VStack(alignment: .leading, spacing: 8) {
                    title
                    if let message = configuration.message {
                        Text(message)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(BrowserDialogPalette.color("PopoverMessage"))
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.bottom, 16)
            }
            .padding(.bottom, BrowserDialogMetrics.standardBottomPadding)
        }
    }

    private var title: some View {
        BrowserDialogTitle(text: configuration.title)
    }

    @ViewBuilder private var picture: some View {
        if let picture = configuration.picture {
            BrowserDialogPictureIcon(picture: picture)
        } else if let icon = configuration.icon, icon.isTemplate {
            Image(nsImage: icon)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(BrowserDialogPalette.color("PopoverTitle"))
                .frame(width: BrowserDialogMetrics.pictureDimension, height: BrowserDialogMetrics.pictureDimension)
                .accessibilityHidden(true)
        } else if let icon = configuration.icon {
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: BrowserDialogMetrics.pictureDimension, height: BrowserDialogMetrics.pictureDimension)
                .clipShape(RoundedRectangle(cornerRadius: BrowserDialogMetrics.pictureCornerRadius, style: .continuous))
                .accessibilityHidden(true)
        } else if let symbolName = configuration.symbolName {
            Image(systemName: symbolName)
                .font(.system(size: 28))
                .foregroundStyle(BrowserDialogPalette.color(
                    configuration.symbolStyle == .graphic ? "PopoverArrowIcon" : "PopoverTitle"))
                .frame(width: BrowserDialogMetrics.pictureDimension, height: BrowserDialogMetrics.pictureDimension)
                .background(configuration.symbolStyle == .graphic ? Color.clear :
                                BrowserDialogPalette.color("PopoverIconBackground"))
                .clipShape(RoundedRectangle(cornerRadius: BrowserDialogMetrics.pictureCornerRadius, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    private func action(_ title: String, response: BrowserDialogResponse) -> some View {
        BrowserDialogActionButton(title: title, response: response, isValid: token.isValid,
                                  destructive: configuration.isDestructive) {
            // The primary button reports alwaysConfirm when the box is ticked.
            token.resolve(response == .primary && suppressionToggled ? .alwaysConfirm : response)
        }
        .accessibilityIdentifier("crack-browser-dialog-\(response)")
    }
}

/// The dialog title: medium weight at the caller's size, PopoverTitle, 17
/// above and 8 below.
struct BrowserDialogTitle: View {
    let text: String
    var size: CGFloat = BrowserDialogMetrics.titleSize

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(BrowserDialogPalette.color("PopoverTitle"))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, BrowserDialogMetrics.titleTopPadding)
            .padding(.bottom, BrowserDialogMetrics.titleBottomPadding)
    }
}

/// Dialogs.DialogDetailLabel {labelText, weight, size, foregroundColor?, underline,
/// lineSpacing}; a nil colour draws PopoverMessage, as the standard message does.
struct BrowserDialogDetailLabel: View {
    let text: String
    var weight: Font.Weight = .regular
    var size: CGFloat = 14
    var color: Color?
    var underline = false
    var lineSpacing: CGFloat

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(color ?? BrowserDialogPalette.color("PopoverMessage"))
            .underline(underline)
            .lineSpacing(lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A dialog button: label, then the ESC / return key hint (none for an
/// auxiliary action), in the dialog button style, in a centered HStack with
/// the default spacing.
struct BrowserDialogActionButton: View {
    let title: String
    let response: BrowserDialogResponse
    let isValid: Bool
    var destructive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center) {
                Text(title)
                if response != .auxiliary {
                    BrowserDialogKeyHint(response: response, isValid: isValid, destructive: destructive)
                }
            }
        }
        .buttonStyle(BrowserDialogButtonStyle(response: response, isValid: isValid, destructive: destructive))
        .disabled(response == .primary && !isValid)
        // Keyboard decisions belong to the sheet window's NSTextInput responder
        // methods; there is intentionally no parallel SwiftUI shortcut action.
        .focusable(false)
    }
}

/// The rename field: prefilled, fully selected, Return confirms and Escape cancels.
/// Frame and look follow Arc's dialog (328×32 pt).
private struct BrowserDialogTextField: NSViewRepresentable {
    let token: BrowserDialogToken
    var placeholder: String?

    func makeCoordinator() -> Coordinator { Coordinator(token: token) }

    func makeNSView(context: Context) -> Box {
        let field = NSTextField(string: token.text)
        field.placeholderString = placeholder
        field.font = .systemFont(ofSize: 14)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.textColor = BrowserDialogPalette.named("PopoverTitle")
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier("crack-browser-dialog-text")
        return Box(field: field)
    }

    func updateNSView(_ box: Box, context: Context) {}

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let token: BrowserDialogToken
        init(token: BrowserDialogToken) { self.token = token }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            MainActor.assumeIsolated { token.updateText(field.stringValue) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            MainActor.assumeIsolated {
                switch selector {
                case #selector(NSResponder.insertNewline(_:)): token.updateText(control.stringValue); token.resolve(.primary); return true
                case #selector(NSResponder.cancelOperation(_:)): token.cancel(); return true
                default: return false
                }
            }
        }
    }

    /// The rounded box around the field; hands it the keyboard once it is in the sheet.
    final class Box: NSView {
        let field: NSTextField

        init(field: NSTextField) {
            self.field = field
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 4
            layer?.borderWidth = 1
            addSubview(field)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func layout() {
            super.layout()
            let height = field.intrinsicContentSize.height
            field.frame = NSRect(x: 8, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - 16), height: height)
        }

        override func updateLayer() {
            layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.3).cgColor
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                window.makeFirstResponder(self.field)
                self.field.currentEditor()?.selectAll(nil)
            }
        }
    }
}

/// A 62 pt continuous 13 pt rounded tile in the configured background,
/// shadowed with PopoverLogoShadow at radius 3, y 1 when `hasShadow`
/// (otherwise a clear, zero shadow), under the resizable image framed to
/// `imageHeight`.
struct BrowserDialogPictureIcon: View {
    let picture: BrowserDialogPicture

    var body: some View {
        RoundedRectangle(cornerRadius: BrowserDialogMetrics.pictureCornerRadius, style: .continuous)
            .fill(Color(nsColor: picture.background))
            .frame(width: BrowserDialogMetrics.pictureDimension, height: BrowserDialogMetrics.pictureDimension)
            .shadow(color: picture.hasShadow ? BrowserDialogPalette.color("PopoverLogoShadow") : .clear,
                    radius: picture.hasShadow ? BrowserDialogMetrics.pictureShadowRadius : 0,
                    x: 0, y: picture.hasShadow ? BrowserDialogMetrics.pictureShadowY : 0)
            .overlay {
                Image(nsImage: picture.image)
                    .resizable()
                    .frame(height: picture.imageHeight)
            }
            .accessibilityHidden(true)
    }
}

/// An expanding scroll view of min(contentHeight ?? 0, maxHeight), with
/// maxHeight 113, indicators and no borders.
private struct BrowserDialogPermissions: View {
    let permissions: [String]?
    @State private var isBottomVisible = false

    var body: some View {
        if let permissions, !permissions.isEmpty {
            BrowserDialogPermissionViewport {
                // AppKit asks for the sheet's fitting size before presentation.
                // Measure the rows outside the lazy scroller, which cannot
                // realize its content when it starts with a zero-height frame.
                VStack(alignment: .leading) {
                    rows(permissions)
                    Spacer()
                }
                .hidden()
                .accessibilityHidden(true)
                ScrollView(.vertical, showsIndicators: true) {
                    // Arc's ExplainerScroll puts a Spacer after the supplied
                    // content in a leading LazyVStack with default spacing.
                    LazyVStack(alignment: .leading) {
                        rows(permissions)
                        Spacer()
                            .onAppear { isBottomVisible = true }
                            .onDisappear { isBottomVisible = false }
                    }
                }
                .overlay(alignment: .bottom) {
                    BrowserDialogScrollContinuation(isBottomVisible: isBottomVisible)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        } else {
            Text("This extension requires no special permissions.")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(BrowserDialogPalette.color("PopoverMessage"))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
        }
    }

    private func rows(_ permissions: [String]) -> some View {
        VStack(alignment: .leading) {
            Text("It can:").padding(.top, 1)
            ForEach(Array(permissions.enumerated()), id: \.offset) { _, permission in
                HStack(alignment: .top) {
                    Text("•").padding(.horizontal, 3)
                    Text(permission).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.system(size: 14, weight: .regular))
        .foregroundStyle(BrowserDialogPalette.color("PopoverMessage"))
    }
}

/// The continuation layer is a bottom fade, removed when the trailing Spacer
/// appears.
struct BrowserDialogScrollContinuation: View {
    let isBottomVisible: Bool

    var body: some View {
        if !isBottomVisible {
            Rectangle()
                .fill(LinearGradient(stops: [
                    .init(color: BrowserDialogPalette.color("PopoverBackground").opacity(0.01), location: 0),
                    .init(color: BrowserDialogPalette.color("PopoverBackground"), location: 1)
                ], startPoint: .top, endPoint: .bottom))
                .frame(height: 26)
                .opacity(isBottomVisible ? 0 : 1)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

private struct BrowserDialogPermissionViewport: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let content = subviews[0].sizeThatFits(.init(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? content.width, height: min(content.height, 113))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        subviews[1].place(at: bounds.origin, anchor: .topLeading, proposal: .init(bounds.size))
    }
}

struct BrowserDialogButtonStyle: ButtonStyle {
    let response: BrowserDialogResponse
    let isValid: Bool
    /// The primary action deletes: Arc paints it with the DestructiveButton assets.
    var destructive = false
    @State private var hovered = false

    private var primary: Bool { response == .primary }
    private var prefix: String { primary ? (destructive ? "DestructiveButton" : "PrimaryButton") : "NeutralButton" }
    private func color(_ suffix: String) -> Color { BrowserDialogPalette.color(prefix + suffix) }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, BrowserDialogMetrics.buttonHorizontalPadding)
            .padding(.vertical, BrowserDialogMetrics.buttonVerticalPadding)
            .foregroundStyle(primary && !isValid ? BrowserDialogPalette.color("PopoverArrowIcon") : color("Foreground"))
            .frame(height: BrowserDialogMetrics.buttonHeight)
            .background {
                RoundedRectangle(cornerRadius: BrowserDialogMetrics.buttonCornerRadius, style: .continuous)
                    .fill(primary && !isValid ? BrowserDialogPalette.color("Indigo4") :
                            color(configuration.isPressed ? "Pressed" : hovered ? "Hovered" : "Face"))
                    .shadow(color: primary && !isValid ? BrowserDialogPalette.color("Indigo6") : color("Shadow"),
                            radius: 0, x: 0, y: 2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: BrowserDialogMetrics.buttonCornerRadius, style: .continuous)
                    .strokeBorder(primary && !isValid ? .clear : color("Border"), lineWidth: 1)
            }
            .onHover { hovered = $0 }
    }
}

struct BrowserDialogKeyHint: View {
    let response: BrowserDialogResponse
    let isValid: Bool
    var destructive = false
    private var cancel: Bool { response == .cancel }
    private var primaryPrefix: String { destructive ? "DestructiveButton" : "PrimaryButton" }
    private var foreground: Color {
        BrowserDialogPalette.color(cancel ? "NeutralButtonIconForeground" : isValid ? primaryPrefix + "IconForeground" : "PopoverArrowIcon")
    }
    private var fill: Color {
        BrowserDialogPalette.color(cancel ? "NeutralButtonIconBackground" : isValid ? primaryPrefix + "IconBackground" : "Indigo6")
    }

    var body: some View {
        Group {
            if cancel { Text("ESC") }
            else { Image(systemName: "return") }
        }
        .font(.system(size: BrowserDialogMetrics.keyHintSize, weight: .bold, design: .rounded))
        .padding(.vertical, BrowserDialogMetrics.keyHintVerticalPadding)
        .padding(.horizontal, BrowserDialogMetrics.keyHintHorizontalPadding)
        .foregroundStyle(foreground)
        .background(RoundedRectangle(cornerRadius: BrowserDialogMetrics.keyHintCornerRadius, style: .continuous).fill(fill))
        .overlay {
            RoundedRectangle(cornerRadius: BrowserDialogMetrics.keyHintCornerRadius, style: .continuous)
                .strokeBorder(cancel || !isValid ? .clear : BrowserDialogPalette.color(primaryPrefix + "IconBorder"), lineWidth: 2)
        }
        .accessibilityLabel(cancel ? "Press Escape" : "Press Enter")
    }
}

/// Resolves Arc's original adaptive assets already included in Crack. The
/// standalone test executable supplies the same root via CRACK_ASSETS.
@MainActor
enum BrowserDialogPalette {
    static let bundle: Bundle? = {
        let root: URL
        if let override = ProcessInfo.processInfo.environment["CRACK_ASSETS"] {
            root = URL(fileURLWithPath: override)
        } else {
            root = Bundle.main.resourceURL!.appendingPathComponent("CrackAssets")
        }
        return Bundle(url: root.appendingPathComponent("ARCUI_ARCUI.bundle"))
    }()

    static func named(_ name: String) -> NSColor? { NSColor(named: name, bundle: bundle) }
    static func color(_ name: String) -> Color {
        guard let color = named(name) else { preconditionFailure("Missing dialog color asset: \(name)") }
        return Color(nsColor: color)
    }
}
