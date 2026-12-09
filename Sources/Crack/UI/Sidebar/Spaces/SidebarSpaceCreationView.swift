import AppKit
import SwiftUI

/// The ephemeral Space creation page and Arc's Space creation layout/control
/// styling (see SidebarSpaceCreationControls.swift). The icon picker, theme
/// editor and new profile sheet contents remain Crack editor transports.
struct SidebarSpaceCreationView: View {
    @Bindable var session: SpaceCreationSession
    let onCreate: () -> Void
    let onCancel: () -> Void
    @Environment(SidebarStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hostWindow = HostWindowBox()
    @State private var headerOpacity = 1.0
    @State private var splashColorIsVisible = false
    @State private var splashBlurRadius = 0.0
    // SpaceCreationView's inline/anchored submit measurements (global space).
    @State private var inlineSubmitButtonMaxY: CGFloat?
    @State private var anchoredSubmitButtonMinY: CGFloat?
    @State private var profileMenu = SpaceCreationProfileMenu()

    private var leaving: Bool { session.phase != .editing }
    private var creationAnimationIsRunning: Bool { session.phase == .animating && !session.isCancelled }
    private var palette: SpacePalette { session.theme.palette }
    private var visibleSubmitButton: SpaceCreationSubmitPlacement {
        .resolve(inlineMaxY: inlineSubmitButtonMaxY, anchoredMinY: anchoredSubmitButtonMinY)
    }

    var body: some View {
        // SpaceCreationView body: GeometryReader { ZStack { ScrollView, VStack { Spacer, anchored footer } } }.
        GeometryReader { geometry in
        let width = geometry.size.width
        ZStack {
            ScrollView(.vertical) {
                // VStack(alignment: .center, spacing: 8).padding(.all, 14).padding(.top, 0).
                VStack(alignment: .center, spacing: 8) {
                    SidebarSpaceCreationArtwork(selectedIcon: session.icon, leaving: leaving,
                                                containerHeight: geometry.size.height, opacity: headerOpacity,
                                                splashColor: palette.maxContrast, splashColorIsVisible: splashColorIsVisible,
                                                splashBlurRadius: splashBlurRadius)
                    Text("Create a Space")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(height: 26)
                        .padding(.top, 8)
                        .modifier(CreationExitMotion(leaving: leaving, delay: 0.15))
                    Text(width > 190
                         ? "Separate your tabs for life,\nwork, projects, and more."
                         : "Separate your tabs for life, work, projects, and more.")
                        .font(.system(size: width > 227 ? 14 : 12))
                        .multilineTextAlignment(.center)
                        .opacity(0.9)
                        .padding(.bottom, 24)
                        .padding(.horizontal, 4)
                        .modifier(CreationExitMotion(leaving: leaving, delay: 0.12))
                    SpaceCreationNameField(title: $session.title, icon: $session.icon, width: width)
                        .modifier(CreationExitMotion(leaving: leaving, delay: 0.09))
                    SpaceCreationProfileCard(profileName: session.profileID.flatMap { store.profile($0)?.name } ?? "Default",
                                             width: width, menu: makeProfileMenu)
                        .modifier(CreationExitMotion(leaving: leaving, delay: 0.06))
                    SpaceCreationThemeCard(width: width) {
                        SpaceThemeEditorView(theme: $session.theme)
                            .environment(\.colorScheme, palette.isDark ? .dark : .light)
                    }
                    .modifier(CreationExitMotion(leaving: leaving, delay: 0.03))
                    submitButtons
                        .opacity(visibleSubmitButton == .inlineWithScrollView ? 1 : 0)
                        .background(GeometryReader { proxy in
                            Color.clear.preference(key: SpaceCreationInlineSubmitMaxY.self,
                                                   value: proxy.frame(in: .global).maxY)
                        })
                }
                .padding(14)
            }
            VStack {
                Spacer()
                // VStack(spacing: 12).opacity(anchored ? 1 : 0).padding(.all, 14).padding(.bottom, 0).
                submitButtons
                    .opacity(visibleSubmitButton == .anchoredToBottom ? 1 : 0)
                    .padding(14)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: SpaceCreationAnchoredSubmitMinY.self,
                                               value: proxy.frame(in: .global).minY)
                    })
            }
        }
        .onPreferenceChange(SpaceCreationInlineSubmitMaxY.self) { inlineSubmitButtonMaxY = $0 }
        .onPreferenceChange(SpaceCreationAnchoredSubmitMinY.self) { anchoredSubmitButtonMinY = $0 }
        }
        .foregroundStyle(palette.textPrimary)
        .environment(\.colorScheme, palette.isDark ? .dark : .light)
        .disabled(leaving)
        // Arc.SpaceCreationHostingViewController's keyDown monitor owns
        // Return/Escape for the page's lifetime (see SpaceCreationKeyMonitor).
        .background(SpaceCreationKeyMonitorAnchor(title: { session.title }, send: { action in
            switch action {
            case .create: create()
            case .cancel: cancel()
            }
        }))
        .background(HostWindowReader(box: hostWindow))
        .accessibilityIdentifier("sidebar-space-creation")
    }

    private func create() {
        guard session.beginCreation(reduceMotion: reduceMotion) else { return }
        if reduceMotion {
            if session.completeCreation() { onCreate() }
        } else {
            // Arc's queued phase callbacks outlive temporary page visibility.
            // An unstructured task also survives Home overriding this page;
            // the session's phase/cancel guards own its remaining validity.
            Task { @MainActor in await runCreationAnimation() }
        }
    }

    /// One transport task preserves Arc's independent source phases: Splash
    /// starts at 1.2s, header fade at 1.6s, and completion follows that fade by
    /// 0.4s. Explicit session resolution invalidates the delayed callbacks.
    private func runCreationAnimation() async {
        guard creationAnimationIsRunning else { return }
        let clock = ContinuousClock()
        let phaseStart = clock.now
        do {
            try await clock.sleep(until: phaseStart.advanced(by: .seconds(1.2)))
            guard creationAnimationIsRunning else { return }
            splashColorIsVisible = true
            try await Task.sleep(for: .seconds(0.01))
            guard creationAnimationIsRunning else { return }
            splashBlurRadius = 45
            try await clock.sleep(until: phaseStart.advanced(by: .seconds(1.6)))
            guard creationAnimationIsRunning else { return }
            withAnimation(.easeInOut(duration: 0.4)) { headerOpacity = 0 }
            try await Task.sleep(for: .seconds(0.4))
            guard creationAnimationIsRunning else { return }
            if session.completeCreation() { onCreate() }
        } catch {
            // A cancelled wait must never deliver the creation delegate.
        }
    }

    private func cancel() {
        onCancel()
    }

    /// VStack(spacing: 12) of the Create Space button (disabled until the trimmed
    /// name is nonempty) and Cancel with 4pt horizontal padding. Arc attaches no
    /// default/cancel keyboard shortcut to either copy; Return and Escape are
    /// routed by the hosting controller's key monitor.
    private var submitButtons: some View {
        VStack(alignment: .center, spacing: 12) {
            Button(action: create) {
                HStack(alignment: .center) { Text("Create Space") }
            }
            .buttonStyle(SpaceCreationCreateButtonStyle(palette: palette))
            .disabled(!session.canSubmit)
            .focusable(false)
            Button(action: cancel) {
                Text("Cancel").padding(.horizontal, 4)
            }
            .buttonStyle(SpaceCreationCancelButtonStyle())
            .focusable(false)
        }
    }

    /// One item per profile, a separator and "New Profile…".
    private func makeProfileMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        profileMenu.select = { id in session.profileID = id }
        // Creating a Profile from Space creation uses the one-step sheet.
        profileMenu.create = {
            ProfileCreationSheet.present(on: hostWindow.window, store: store, behavior: .createOnly,
                                         selectedSpaces: []) { profile, _ in session.profileID = profile.id }
        }
        for profile in store.orderedProfiles {
            let item = NSMenuItem(title: profile.name, action: #selector(SpaceCreationProfileMenu.selectProfile(_:)),
                                  keyEquivalent: "")
            item.target = profileMenu
            item.representedObject = profile.id
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let create = NSMenuItem(title: "New Profile\u{2026}",
                                action: #selector(SpaceCreationProfileMenu.createProfile(_:)), keyEquivalent: "")
        create.target = profileMenu
        menu.addItem(create)
        return menu
    }
}

@MainActor
final class SpaceCreationProfileMenu: NSObject {
    var select: ((UUID) -> Void)?
    var create: (() -> Void)?
    @objc func selectProfile(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { select?(id) }
    }
    @objc func createProfile(_ sender: NSMenuItem) { create?() }
}

private struct SpaceCreationInlineSubmitMaxY: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

private struct SpaceCreationAnchoredSubmitMinY: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

private struct CreationExitMotion: ViewModifier {
    let leaving: Bool
    let delay: Double
    func body(content: Content) -> some View {
        content
            .offset(y: leaving ? 80 : 0)
            .animation(.spring(response: 0.8, dampingFraction: 0.5).delay(delay), value: leaving)
            .opacity(leaving ? 0 : 1)
            .animation(.easeInOut(duration: 0.2).delay(delay), value: leaving)
    }
}
