import AppKit
import SwiftUI

/// Arc's profile indicator is a capsule built from the original archie asset,
/// not an AppKit menu cell.
struct ManagedSpaceProfileControl: View {
    let spaceID: UUID
    let onCreateProfile: () -> Void
    @Environment(SidebarStore.self) private var store
    @State private var hovered = false
    @State private var pressed = false
    @State private var anchor: NSView?

    private var profileName: String {
        guard let space = store.spaces[spaceID] else { return "Default" }
        return store.profile(space.profileID)?.name ?? "Default"
    }

    var body: some View {
        HStack(spacing: 2) {
            if let image = CrackIconResources.asset("archie", bundle: "ARC_ProfilesUI") {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .frame(width: 16)
                    .rotationEffect(.radians(hovered ? .pi / 30 : 0))
                    .foregroundStyle(Self.assetColor("Gray12", bundle: "ARCUI_ARCUI"))
            }
            Text(profileName)
                .font(.system(size: 11, weight: .medium))
                .layoutPriority(1)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .modifier(ManagedSpaceProfileStyle(hovered: hovered, pressed: pressed))
        // Arc uses a one-tap gesture for the action. Its independent zero-
        // distance drag tracks press appearance; it does not invoke the menu.
        .onTapGesture(count: 1, perform: showMenu)
        .focusable(false)
        .background(SidebarPopoverAnchor { anchor = $0 })
        .background(ManagedSpaceProfileHover { value in
            withAnimation(.interpolatingSpring(mass: 0.25, stiffness: 75, damping: 35, initialVelocity: 30)) {
                hovered = value
            }
        })
        .simultaneousGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { _ in pressed = true }
                .onEnded { _ in pressed = false },
            including: .all
        )
        .accessibilityLabel("Set Profile")
    }

    private func showMenu() {
        // Arc's profile callback needs an active application event and a
        // window-bound host before presenting its menu.
        guard NSApp.currentEvent != nil, let anchor, let window = anchor.window,
              let space = store.spaces[spaceID] else { return }
        let receiver = ProfileMenuReceiver()
        let menu = NSMenu()
        menu.autoenablesItems = false
        // Arc's profile menu orders display names with Swift String.<;
        // it does not inherit the store's default-first/localized ordering.
        for profile in store.orderedProfiles.sorted(by: { $0.name < $1.name }) {
            let item = receiver.add(profile.name, to: menu) {
                store.assignProfile(profile.id, toSpace: spaceID)
            }
            item.state = space.profileID == profile.id ? .on : .off
        }
        menu.addItem(.separator())
        receiver.add("New Profile…", to: menu, action: onCreateProfile)
        withExtendedLifetime(receiver) {
            let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let anchorPoint = anchor.convert(windowPoint, from: nil)
            menu.popUp(positioning: nil, at: anchorPoint, in: anchor)
        }
    }

    static func assetColor(_ name: String, bundle: String) -> Color {
        let bundle = Bundle(url: CrackIconResources.root.appendingPathComponent(bundle + ".bundle"))
        return Color(nsColor: NSColor(named: name, bundle: bundle) ?? .clear)
    }
}

/// The profile indicator in an incognito window's sidebar header, shown when
/// more than one profile is in use: the same capsule and theme as the
/// standalone profile indicator, with Arc's incognito icon (an eye.slash
/// symbol in a 20 pt slot) and the label "Incognito". It has no action.
struct SidebarIncognitoProfileIndicator: View {
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 2) {
            Text(Image(systemName: "eye.slash"))
                .font(.system(size: 11, weight: .medium))
                .frame(width: 20)
                .foregroundStyle(ManagedSpaceProfileControl.assetColor("Gray12", bundle: "ARCUI_ARCUI"))
            Text("Incognito")
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .modifier(ManagedSpaceProfileStyle(hovered: hovered, pressed: false))
        .background(ManagedSpaceProfileHover { value in
            withAnimation(.interpolatingSpring(mass: 0.25, stiffness: 75, damping: 35, initialVelocity: 30)) {
                hovered = value
            }
        })
    }
}

private struct ManagedSpaceProfileStyle: ViewModifier {
    let hovered: Bool
    let pressed: Bool

    func body(content: Content) -> some View {
        let fill = ManagedSpaceProfileControl.assetColor("Gray2", bundle: "ARCUI_ARCUI")
        return content
            .padding(.vertical, 4)
            .padding(.leading, 5)
            .padding(.trailing, 6)
            .foregroundStyle(ManagedSpaceProfileControl.assetColor(hovered ? "ForegroundPrimary" : "ForegroundTertiary", bundle: "ARCClients_BaseAssets"))
            .background(Capsule(style: .continuous)
                .fill(fill.opacity(pressed ? 0.8 : hovered ? 1 : 0.3))
                .shadow(color: .black.opacity(hovered ? 0.1 : 0), radius: hovered ? 8 : 0, x: 0, y: 4))
            // Arc's full-size capsule retains its separate pressed-value
            // spring even though the condensed-only scale effect stays at 1.
            .animation(.interpolatingSpring(mass: 0.25, stiffness: 75, damping: 25, initialVelocity: 20),
                       value: pressed)
    }
}

@MainActor private final class ProfileMenuReceiver: NSObject {
    private var handlers: [() -> Void] = []

    @discardableResult
    func add(_ title: String, to menu: NSMenu, action: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.tag = handlers.count
        handlers.append(action)
        menu.addItem(item)
        return item
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard handlers.indices.contains(item.tag) else { return }
        let action = handlers[item.tag]
        DispatchQueue.main.async(execute: action)
    }
}
