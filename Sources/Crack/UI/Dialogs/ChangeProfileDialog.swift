import AppKit
import Combine
import SwiftUI

// Arc's "Change Profile" sheet views and window. The model is in
// ChangeProfileDialogModel.swift. Not reproduced: the menu's "New Profile"
// row, and the themed Space badge Arc composes onto the icon.

/// The sheet's root: the same frame as the Create Profile sheet.
struct ChangeProfileDialog: View {
    @ObservedObject var context: ChangeProfileDialogContext

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                // Arc shows icon-archie-question at 62 pt.
                if let image = CrackIconResources.asset("icon-archie-question", bundle: "ARC_ProfilesUI") {
                    BrowserDialogPictureIcon(picture: BrowserDialogPicture(image: image, hasShadow: false, imageHeight: 62))
                }
            }
            .padding(.top, 38)
            .padding(.horizontal, 38)
            ChangeProfileView(context: context).padding(.horizontal, 38)
            // Cancel, then the always-enabled primary action.
            HStack(alignment: .center) {
                Spacer()
                BrowserDialogActionButton(title: "Cancel", response: .cancel, isValid: true) { context.cancel() }
                    .accessibilityIdentifier("crack-change-profile-cancel")
                BrowserDialogActionButton(title: context.text.primaryTitle, response: .primary, isValid: true) {
                    context.primaryAction()
                }
                .accessibilityIdentifier("crack-change-profile-primary")
            }
            .padding(.vertical, 28)
            .padding(.horizontal, 38)
        }
        .background(BrowserDialogPalette.color("PopoverBackground"))
        .frame(minWidth: 450)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("crack-change-profile-dialog")
    }
}

/// The sheet's content: title, detail, picker row.
struct ChangeProfileView: View {
    @ObservedObject var context: ChangeProfileDialogContext

    var body: some View {
        VStack(alignment: .leading) {
            Group {
                Text(context.text.titleLead).fontWeight(.regular)
                    + Text(context.text.titleSubject).bold()
                    + Text(context.text.titleTail).fontWeight(.regular)
            }
            .font(.system(size: 18))
            .foregroundColor(BrowserDialogPalette.color("PopoverTitle"))
            .padding(.top, 17)
            .padding(.bottom, 8)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .lineSpacing(4)
            BrowserDialogDetailLabel(text: context.text.message, lineSpacing: 1)
            HStack(alignment: .center, spacing: 5) {
                Group { Text(context.text.pickerSubject).bold() + Text(" Profile") }
                Label(context.selection.name, systemImage: "chevron.down.circle.fill")
                    .labelStyle(ChangeProfilePickerLabelStyle())
                    .overlay {
                        Menu("") {
                            // Arc adds a Divider and "New Profile" here.
                            ForEach(context.profiles) { option in
                                Button(option.name) { context.select(option) }
                            }
                        }
                        .accessibilityIdentifier("spacePicker")
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                    }
                Spacer()
            }
        }
    }
}

/// The picker's label style.
struct ChangeProfilePickerLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .bottom, spacing: 4) {
            configuration.icon
            configuration.title
        }
        .font(.system(size: 14))
        .foregroundColor(BrowserDialogPalette.color("PopoverMessage"))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
            .foregroundColor(ManagedSpaceProfileControl.assetColor("ProfilePicker", bundle: "ARC_ProfilesUI")))
    }
}

/// The Change Profile sheet window.
@MainActor
final class ProfileChangeSheetWindow: NSWindow {
    private(set) var context: ChangeProfileDialogContext?
    private var subscriptions = Set<AnyCancellable>()

    init(context: ChangeProfileDialogContext, onComplete: @escaping (UUID) -> Void, onDismiss: @escaping () -> Void) {
        self.context = context
        super.init(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        isOpaque = false
        // Arc sets releasedWhenClosed; Crack's Swift ownership keeps the window alive itself.
        isReleasedWhenClosed = false
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        collectionBehavior = .fullScreenAuxiliary
        center()
        // End the sheet, then report the decision.
        context.$dialogAction.sink { [weak self] action in
            guard let self, let action else { return }
            self.sheetParent?.endSheet(self)
            switch action {
            case .dismiss: onDismiss()
            case .complete(let id): onComplete(id)
            }
        }.store(in: &subscriptions)
        contentViewController = NSHostingController(rootView: ChangeProfileDialog(context: context))
        setAccessibilityIdentifier("crack-change-profile-sheet")
    }

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func cancelOperation(_ sender: Any?) { context?.cancel() }
    override func insertNewline(_ sender: Any?) { context?.primaryAction() }
}

@MainActor
enum ProfileChangeSheet {
    private static var active: [ObjectIdentifier: ProfileChangeSheetWindow] = [:]

    /// Presents the sheet on `parent`'s top-level window. Returns nil, after
    /// calling `onDismiss`, when there is no window or no Profile to choose.
    @discardableResult
    static func present(on parent: NSWindow?, profiles: [ChangeProfileDialogOption], selected: UUID?,
                        text: ChangeProfileDialogText, onComplete: @escaping (UUID) -> Void,
                        onDismiss: @escaping () -> Void = {}) -> ProfileChangeSheetWindow? {
        var parent = parent
        while let owner = parent?.parent { parent = owner }
        guard let parent, let context = ChangeProfileDialogContext(profiles: profiles, selected: selected, text: text) else {
            onDismiss()
            return nil
        }
        var key: ObjectIdentifier?
        let sheet = ProfileChangeSheetWindow(context: context, onComplete: { id in
            if let key { active[key] = nil }
            onComplete(id)
        }, onDismiss: {
            if let key { active[key] = nil }
            onDismiss()
        })
        key = ObjectIdentifier(sheet)
        active[ObjectIdentifier(sheet)] = sheet
        parent.beginSheet(sheet)
        return sheet
    }
}
