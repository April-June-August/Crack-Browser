import AppKit
import Combine
import SwiftUI

// Arc's "Create a new Profile" sheet views, window and presenter. The model is
// in CreateProfileDialogModel.swift.

/// The Create Profile dialog body.
struct CreateProfileDialog: View {
    @ObservedObject var context: CreateProfileDialogContext

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                // DialogIconView(.imageIcon(icon-archie-add, hasShadow false,
                // imageHeight 62, offset .zero, background NSColor.clearColor)).
                if let image = CrackIconResources.asset("icon-archie-add", bundle: "ARC_ProfilesUI") {
                    BrowserDialogPictureIcon(picture: BrowserDialogPicture(image: image, hasShadow: false, imageHeight: 62))
                }
            }
            .padding(.top, 38)
            .padding(.horizontal, 38)
            if context.currentStep == .selectSpaces {
                SpaceSelectionDialogView(context: context)
            } else {
                CreateProfileView(context: context).padding(.horizontal, 38)
            }
            // Back on the Spaces step, otherwise Cancel; Next while a two-step dialog is
            // on its name step, otherwise Create Profile.
            HStack(alignment: .center) {
                Spacer()
                BrowserDialogActionButton(title: context.currentStep == .selectSpaces ? "Back" : "Cancel",
                                          response: .cancel, isValid: true) { context.cancelOrBack() }
                    .accessibilityIdentifier("crack-create-profile-cancel")
                BrowserDialogActionButton(title: primaryTitle, response: .primary, isValid: primaryEnabled) {
                    context.primaryAction()
                }
                .accessibilityIdentifier("crack-create-profile-primary")
            }
            .padding(.vertical, 28)
            .padding(.horizontal, 38)
        }
        .background(BrowserDialogPalette.color("PopoverBackground"))
        .frame(minWidth: 450)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("crack-create-profile-dialog")
    }

    private var primaryTitle: String {
        context.behavior == .createAndSelect && context.currentStep == .createProfile ? "Next" : "Create Profile"
    }

    private var primaryEnabled: Bool {
        context.currentStep == .selectSpaces ? context.isSelectSpacesStepValid : context.isCreateProfileStepValid
    }
}

struct CreateProfileView: View {
    @ObservedObject var context: CreateProfileDialogContext

    var body: some View {
        VStack(alignment: .leading) {
            BrowserDialogTitle(text: "Create a new Profile", size: 18)
            BrowserDialogDetailLabel(text: "Profiles make your Spaces truly separate — with their own history, saved passwords, extensions, and other browsing data. No more flipping between work and personal accounts!\n\nWhat do you want to call this Profile?",
                                     lineSpacing: 1)
            ProfileNameTextBox(input: $context.inputState, cornerRadius: 6,
                               onReturn: { context.submitName() }, onEscape: { context.cancelOrBack() },
                               focusToken: UUID().uuidString)
            // The HStack's spacing is an explicit 0.
            HStack(alignment: .center, spacing: 0) {
                Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                    .font(.system(size: 11, weight: .bold))
                    .padding(.trailing, 2)
                Group {
                    Text("Profiles are ") + Text("not synced").fontWeight(.bold) + Text(" between computers.")
                }
                .font(.system(size: 11))
            }
            .foregroundStyle(BrowserDialogPalette.color("PopoverMessage"))
            .opacity(0.75)
            .padding(.leading, 2)
        }
    }
}

struct ProfileNameTextBox: View {
    @Binding var input: ProfileNameInputState
    let cornerRadius: CGFloat
    let onReturn: () -> Void
    let onEscape: () -> Void
    let focusToken: String

    private static let font = NSFont.systemFont(ofSize: 14, weight: .regular)

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            SpaceCreationTextField(text: Binding(get: { input.profileNameRawValue },
                                                 set: { input.profileNameRawValue = $0 ?? "" }),
                                   placeholder: "Personal", font: Self.font, focusToken: focusToken,
                                   onCommand: { command in
                                       // Return and escape only.
                                       switch command {
                                       case .return: onReturn()
                                       case .escape: onEscape()
                                       default: break
                                       }
                                   })
                .accessibilityIdentifier("crack-create-profile-name")
                .padding(.horizontal, 12)
                .padding(.vertical, 16)
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(strokeColor, style: StrokeStyle(lineWidth: 1)))
            Text(input.validationMessage)
                .font(.system(size: 11))
                .foregroundStyle(Color(nsColor: .red))
                .fixedSize()
                .offset(x: 12, y: 0)
                .transition(.opacity.animation(.linear(duration: 0.1)))
                .accessibilityIdentifier("crack-create-profile-error")
        }
    }

    /// ARCUI GrayA3 while the trimmed name is empty or valid, BaseAssets
    /// BrandBlue when a typed name is rejected.
    private var strokeColor: Color {
        if input.profileName.isEmpty || input.isValid { return BrowserDialogPalette.color("GrayA3") }
        return ManagedSpaceProfileControl.assetColor("BrandBlue", bundle: "ARCClients_BaseAssets")
    }
}

struct SpaceSelectionDialogView: View {
    let context: CreateProfileDialogContext

    /// Gradient(stops: [clear @ 0.05, white @ 1]).
    private static let maskGradient = Gradient(stops: [.init(color: .clear, location: 0.05), .init(color: .white, location: 1)])

    var body: some View {
        VStack(alignment: .leading) {
            Group {
                BrowserDialogTitle(text: "Which Spaces should use this Profile?", size: 18)
                BrowserDialogDetailLabel(text: "These Spaces will start fresh in your brand new Profile —\u{00A0}so you’ll have to log back in to websites, re-save your passwords, add extensions, etc. You can always switch back to your previous Profile though if you forgot something!",
                                         lineSpacing: 1)
            }
            .padding(.horizontal, 38)
            SpaceSelectionHorizontalView(
                state: SpaceSelectionState(spaces: context.spaces, selected: context.selectedSpaces),
                horizontalPadding: 38, maskGradient: Self.maskGradient) { ids in context.selectedSpaces = ids }
        }
    }
}

@MainActor
final class SpaceSelectionState: ObservableObject {
    struct Item: Identifiable, Equatable {
        let id: UUID
        let title: String
        var isSelected: Bool
        let background: AnyView

        static func == (lhs: Item, rhs: Item) -> Bool { lhs.id == rhs.id && lhs.isSelected == rhs.isSelected }
    }

    @Published var items: [Item]

    init(spaces: [CreateProfileDialogSpaceInfo], selected: [UUID]) {
        items = spaces.map { Item(id: $0.id, title: $0.title, isSelected: selected.contains($0.id), background: $0.background) }
    }
}

struct SpaceSelectionHorizontalView: View {
    @StateObject var state: SpaceSelectionState
    let horizontalPadding: CGFloat
    let maskGradient: Gradient
    let onToggle: ([UUID]) -> Void

    init(state: @autoclosure @escaping () -> SpaceSelectionState, horizontalPadding: CGFloat, maskGradient: Gradient,
         onToggle: @escaping ([UUID]) -> Void) {
        _state = StateObject(wrappedValue: state())
        self.horizontalPadding = horizontalPadding
        self.maskGradient = maskGradient
        self.onToggle = onToggle
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .center, spacing: 12) {
                ForEach($state.items) { $item in
                    Toggle(isOn: $item.isSelected) { EmptyView() }
                        .toggleStyle(SpaceSelectionCheckboxToggleStyle(item: item))
                }
            }
            .onChange(of: state.items) { _, items in onToggle(items.filter(\.isSelected).map(\.id)) }
            .padding(.horizontal, horizontalPadding)
        }
        .frame(height: 165)
        .mask {
            HStack(alignment: .center, spacing: 0) {
                LinearGradient(gradient: maskGradient, startPoint: .leading, endPoint: .trailing).frame(width: 32)
                Color.white
                LinearGradient(gradient: maskGradient, startPoint: .trailing, endPoint: .leading).frame(width: 32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

struct SpaceSelectionCheckboxToggleStyle: ToggleStyle {
    let item: SpaceSelectionState.Item

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            VStack(alignment: .center, spacing: 12) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Self.tertiary, lineWidth: 1)
                    .frame(width: 64, height: 96)
                    .background(item.background
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)))
                    // Arc's WindowBackgroundThemeView is a SwiftUI ZStack that takes
                    // the click for the Button; Crack's theme renderer opts out of hit
                    // testing, so the card face is declared as the hit area.
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                    .imageScale(.large)
                    .foregroundStyle(configuration.isOn
                        ? ManagedSpaceProfileControl.assetColor("BrandGreen", bundle: "ARCClients_BaseAssets")
                        : Self.tertiary)
                Text(item.title)
                    .font(.system(size: 12))
                    .foregroundStyle(BrowserDialogPalette.color("PopoverMessage"))
                    .frame(width: 64)
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityIdentifier("crack-create-profile-space-\(item.id.uuidString)")
    }

    private static var tertiary: Color {
        ManagedSpaceProfileControl.assetColor("ForegroundTertiary", bundle: "ARCClients_BaseAssets")
    }
}

/// The Create Profile sheet window.
@MainActor
final class ProfileCreationSheetWindow: NSWindow {
    private(set) var context: CreateProfileDialogContext?
    private var subscriptions = Set<AnyCancellable>()

    init(context: CreateProfileDialogContext, onComplete: @escaping (String, [UUID]) -> Void,
         onDismiss: @escaping () -> Void) {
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
            case .complete(let name, let ids): onComplete(name, ids)
            }
        }.store(in: &subscriptions)
        // Arc starts from a zero content rect and lets the hosting controller's
        // minimum size (450 wide from `.frame(minWidth: 450)`) size the sheet; the
        // fitting size would be the unwrapped message's width.
        contentViewController = NSHostingController(rootView: CreateProfileDialog(context: context))
        setAccessibilityIdentifier("crack-create-profile-sheet")
    }

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func cancelOperation(_ sender: Any?) { context?.cancelOrBack() }
    override func insertNewline(_ sender: Any?) { context?.primaryAction() }
}

/// The presenter: every Space of the window in order, the names of the
/// existing Profiles, and the caller's behaviour and preselection.
@MainActor
enum ProfileCreationSheet {
    private static var active: [ObjectIdentifier: ProfileCreationSheetWindow] = [:]

    @discardableResult
    static func present(on parent: NSWindow?, store: SidebarStore, behavior: CreateProfileDialogBehavior,
                        selectedSpaces: [UUID], onCreate: @escaping (BrowserProfile, [UUID]) -> Void,
                        onDismiss: @escaping () -> Void = {}) -> ProfileCreationSheetWindow? {
        // A floating sidebar or other child panel hands the sheet to its top-level window.
        var parent = parent
        while let owner = parent?.parent { parent = owner }
        guard let parent else { onDismiss(); return nil }
        let spaces = store.orderedSpaces.map {
            // Arc draws WindowBackground.WindowBackgroundThemeView; Crack uses its
            // Manage-card theme renderer for the same theme.
            CreateProfileDialogSpaceInfo(id: $0.id, title: $0.title, background: AnyView($0.theme.managedSpaceBackground))
        }
        let context = CreateProfileDialogContext(spaces: spaces,
                                                 existingProfileNames: Set(store.orderedProfiles.map(\.name)),
                                                 selectedSpaces: selectedSpaces, behavior: behavior)
        var key: ObjectIdentifier?
        let sheet = ProfileCreationSheetWindow(context: context, onComplete: { [weak store] name, ids in
            if let key { active[key] = nil }
            guard let store else { return }
            // Arc creates the Profile, then sends createProfileForSpaceIDs(ids, profile, entrypoint).
            let profile = store.createProfile(name: name)
            for id in ids where store.spaces[id] != nil { store.assignProfile(profile.id, toSpace: id) }
            onCreate(profile, ids)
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

/// Hands a SwiftUI view's hosting window to an AppKit sheet presenter.
final class HostWindowBox {
    weak var window: NSWindow?
}

struct HostWindowReader: NSViewRepresentable {
    let box: HostWindowBox

    func makeNSView(context: Context) -> NSView { Probe(box: box) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        let box: HostWindowBox
        init(box: HostWindowBox) { self.box = box; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { box.window = window }
        }
    }
}
