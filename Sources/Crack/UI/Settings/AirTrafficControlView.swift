import AppKit
import SwiftUI

/// Arc's Air Traffic Control sheet (Settings ▸ Links), 508 × 500: the title,
/// "New Route" and a close button; a 342 pt content area holding either the
/// empty state or a hairline over the scrolling route list; a hairline; and the
/// Default row. Each route lists its conditions ("🔗 URL [Contains ⌃⌄] [text] ⊖")
/// and then "↳ Open in [destination ⌃⌄]"; a single-condition route is 52 pt
/// tall on a 76 pt pitch.
/// The sheet edits a draft. Settings receive it when any window becomes key,
/// when Crack resigns active and when the sheet closes (LinkRoutingEditorDraft).
struct AirTrafficControlView: View {
    @Environment(SidebarStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedRoute: UUID?
    @State private var draft: LinkRoutingEditorDraft
    /// The route New Route just added: the list scrolls to it and its text
    /// field takes focus once the row exists.
    @State private var pendingFocusRoute: UUID?

    init(initialDraft: LinkRoutingEditorDraft) {
        _draft = State(initialValue: initialDraft)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: 43)
            Group {
                if draft.routes.isEmpty { emptyState } else { routeList }
            }
            .frame(height: 342)
            Divider()
            defaultRow
                .padding(.top, 24)
                .padding(.bottom, 16)
        }
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .frame(width: 508, height: 500, alignment: .top)
        // Arc opens the sheet with nothing focused; AppKit would select the first route's text.
        .onAppear { DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) } }
        .onDisappear(perform: commit)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in commit() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in commit() }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text("Air Traffic Control").font(.system(size: 13, weight: .bold))
            Spacer(minLength: 8)
            Button { addRoute() } label: { Text("New Route").frame(width: 94) }.focusable(false)
                .controlSize(.large)
                .buttonBorderShape(.roundedRectangle(radius: 6))
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .light)).frame(width: 32, height: 32).contentShape(Rectangle())
            }.focusable(false)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .arcTooltip("Close")
            .keyboardShortcut(.cancelAction)
            .padding(.leading, 24)
        }
    }

    /// Arc's text, with the product name changed.
    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "airplane.circle")
                .resizable()
                .frame(width: 72, height: 72)
                .foregroundStyle(Color(nsColor: .gray))
            Text("Routes let you choose where specific sites open inside Crack. For example, you can route Spotify links to always open inside your Personal space.")
                .multilineTextAlignment(.center)
                .frame(width: 310)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var routeList: some View {
        VStack(spacing: 8) {
            Divider()
                .padding(.top, 16)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 24) {
                        ForEach(draft.routes) { route in
                            routeRow(route).id(route.id)
                        }
                    }
                    .padding(.top, 16)
                    .padding(.bottom, 16)
                    .padding(.leading, 32)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: pendingFocusRoute) { _, id in
                    guard let id else { return }
                    withAnimation { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
        }
    }

    private func routeRow(_ route: LinkRoute) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(route.sourceComponents.indices), id: \.self) { index in
                componentRow(route.id, index)
            }
            HStack(spacing: 9) {
                Label("Open in", systemImage: "arrow.turn.down.right")
                    .labelStyle(RouteLabelStyle())
                    .frame(width: 70, alignment: .leading)
                destinationPicker(Binding(
                    get: { draft.routes.first { $0.id == route.id }?.destination ?? .mostRecentSpace },
                    set: { draft.setDestination($0, route: route.id) }))
            }
            .padding(.leading, 21)
        }
    }

    private func componentRow(_ route: UUID, _ index: Int) -> some View {
        HStack(spacing: 8) {
            Label("URL", systemImage: "link")
                .labelStyle(RouteLabelStyle())
                .frame(width: 48, alignment: .leading)
                .accessibilityLabel("Link URL")
            Picker("Match", selection: Binding(
                get: { component(route, index)?.match ?? .contains },
                set: { draft.setMatch($0, route: route, component: index) })) {
                ForEach(LinkMatchStyle.allCases) { Text($0.label).tag($0) }
            }.focusable(false)
            .labelsHidden()
            .flexiblePopUpWidth()
            .frame(width: 110)
            TextField("URL", text: Binding(
                get: { component(route, index)?.text ?? "" },
                set: { draft.setText($0, route: route, component: index) }), prompt: Text("arc.net"))
                .textFieldStyle(.roundedBorder)
                .focused($focusedRoute, equals: route)
                // Return ends editing; it adds neither a condition nor a route.
                .onSubmit { focusedRoute = nil }
                .frame(width: 210)
                .onAppear {
                    guard pendingFocusRoute == route else { return }
                    DispatchQueue.main.async {
                        focusedRoute = route
                        pendingFocusRoute = nil
                    }
                }
            // Tab moves from a route's text field to its remove button.
            Button { removeComponent(route, index) } label: {
                Image(systemName: "minus.circle.fill").font(.system(size: 13))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.background, .secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove")
        }
    }

    private var defaultRow: some View {
        HStack(spacing: 8) {
            Text("Default").font(.system(size: 13))
            destinationPicker(Binding(get: { draft.defaultDestination },
                                      set: { draft.defaultDestination = $0 }))
            Spacer(minLength: 0)
        }
        .padding(.leading, 36)
    }

    /// Arc picks one of three menus. When the Spaces use two or more profiles
    /// it lists every Space as "Title (Profile)", then a separator, Most Recent
    /// Space and Little Arc. Otherwise, with two or more Spaces, an "Open in
    /// Space" section holds Most Recent Space and the Spaces, followed by a
    /// separator and Little Arc. With fewer Spaces it lists only Most Recent
    /// Space and Little Arc. Crack counts the profiles of its sidebar Spaces as
    /// the profiles in use, as for the incognito profile indicator.
    private func destinationPicker(_ selection: Binding<LinkDestination>) -> some View {
        let spaces = store.orderedSpaces
        let showsProfiles = Set(spaces.map(\.profileID)).count >= 2
        // A route to a deleted space opens in the most recent one; show it that way.
        let shown = Binding<LinkDestination>(
            get: {
                if case .space(let sid) = selection.wrappedValue, !spaces.contains(where: { $0.id == sid }) { return .mostRecentSpace }
                return selection.wrappedValue
            },
            set: { selection.wrappedValue = $0 })
        return Picker("Open in", selection: shown) {
            if showsProfiles {
                ForEach(spaces) { space in spaceItem(space, showsProfile: true) }
                Divider()
                Text("Most Recent Space").tag(LinkDestination.mostRecentSpace)
                Text("Little Crack").tag(LinkDestination.littleWindow)
            } else if spaces.count >= 2 {
                Section("Open in Space") {
                    Text("Most Recent Space").tag(LinkDestination.mostRecentSpace)
                    ForEach(spaces) { space in spaceItem(space, showsProfile: false) }
                }
                Divider()
                Text("Little Crack").tag(LinkDestination.littleWindow)
            } else {
                Text("Most Recent Space").tag(LinkDestination.mostRecentSpace)
                Text("Little Crack").tag(LinkDestination.littleWindow)
            }
            // Imported native ProfileDestination cases remain selectable and
            // visible without replacing them with the editor's generic option.
            switch shown.wrappedValue {
            case .profile(let id):
                Text(store.profile(id)?.name ?? "Imported Profile").tag(shown.wrappedValue)
            case .littleWindowInProfile(let id):
                Text("Little Crack · " + (store.profile(id)?.name ?? "Imported Profile")).tag(shown.wrappedValue)
            case .littleWindowInSpace(let id):
                Text("Little Crack · " + (store.space(id)?.title ?? "Imported Space")).tag(shown.wrappedValue)
            default: EmptyView()
            }
        }.focusable(false)
        .labelsHidden()
        .flexiblePopUpWidth()
        .frame(width: 270)
    }

    /// A Space item is the Space's icon, rendered at 14 points and shown at its
    /// own size, and its title; a Space without an icon shows only the title.
    /// The menu that lists profiles also pads the icon by 10 points on the
    /// leading edge. The pop-up button shows the selected item's label at its
    /// flexible width, so a resizable image there fills the free space and is
    /// stretched sideways.
    private func spaceItem(_ space: Space, showsProfile: Bool) -> some View {
        let title = showsProfile ? "\(space.title) (\(store.profile(space.profileID)?.name ?? ""))" : space.title
        let icon = CrackIconResources.nsImage(for: space.displayIcon, size: 14)
        return HStack {
            if let icon {
                if showsProfile { Image(nsImage: icon).padding(.leading, 10) } else { Image(nsImage: icon) }
            }
            Text(title)
        }
        .tag(LinkDestination.space(space.id))
    }

    private func component(_ route: UUID, _ index: Int) -> LinkRouteComponent? {
        guard let route = draft.routes.first(where: { $0.id == route }),
              route.sourceComponents.indices.contains(index) else { return nil }
        return route.sourceComponents[index]
    }

    /// The new route's text field is focused once its row exists.
    private func addRoute() {
        pendingFocusRoute = draft.addRoute()
    }

    private func removeComponent(_ route: UUID, _ index: Int) {
        draft.deleteComponent(route: route, component: index)
        if focusedRoute == route, !draft.routes.contains(where: { $0.id == route }) { focusedRoute = nil }
    }

    private func commit() {
        var settings = store.settings
        if draft.commit(to: &settings) { store.settings = settings }
    }
}

private extension View {
    /// SwiftUI on macOS 26 and later fits a pop-up button to its widest item
    /// unless the button is flexible; Arc's pickers fill their fixed width.
    @ViewBuilder func flexiblePopUpWidth() -> some View {
        if #available(macOS 26.0, *) { buttonSizing(.flexible) } else { self }
    }
}

/// Secondary 13 pt label with its symbol in front ("🔗 URL", "↳ Open in").
private struct RouteLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 12))
            configuration.title.font(.system(size: 13))
        }
        .foregroundStyle(.secondary)
    }
}
