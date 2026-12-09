import AppKit
import CrackCEF
import SwiftUI

/// Arc's profile list/detail layout. A profile can serve several spaces.
struct ProfilesPane: View {
    let actions: SettingsActions
    @Environment(SidebarStore.self) private var store
    @State private var selection: UUID?
    @State private var hostWindow = HostWindowBox()
    @State private var renaming = false
    @State private var deleting = false
    @State private var deletionProfile: BrowserProfile?
    @State private var newName = ""

    private var selected: BrowserProfile? { store.profile(selection ?? store.focusedProfile.id) }

    var body: some View {
        SettingsPaneContainer {
            SettingsProfilesLayout {
                Text("Profiles help keep your data separate across Spaces — like history, logins, cookies, and extensions. You can use any Profile across one or more Spaces.")
                    .fixedSize(horizontal: false, vertical: true)
                profileList
                if let profile = selected { profileDetails(profile) }
            }
            .font(.system(size: 13))
            .padding(.horizontal, SettingsMetrics.paneInset)
            .padding(.vertical, SettingsMetrics.paneTop)
            .frame(width: SettingsMetrics.paneWidth, alignment: .leading)
        }
        .background(HostWindowReader(box: hostWindow))
        .alert("Rename Profile", isPresented: $renaming) {
            TextField("Profile name", text: $newName)
            Button("Cancel", role: .cancel) {}.focusable(false)
            Button("Save") { if let id = selected?.id { store.renameProfile(id, to: newName) } }.focusable(false)
        }
        .alert("Delete \"\(deletionProfile?.name ?? "Profile")\"?", isPresented: $deleting) {
            Button("Cancel", role: .cancel) { deletionProfile = nil }.focusable(false)
            Button("Delete Profile", role: .destructive) {
                if let id = deletionProfile?.id, store.deleteProfile(id) { selection = store.orderedProfiles.first?.id }
                deletionProfile = nil
            }.focusable(false)
        } message: {
            Text("This removes the Profile, its favorites and browsing history from Crack. Its website data remains on this Mac. Profiles assigned to a Space cannot be deleted." + archivedSpacesNote)
        }
    }

    /// Crack-specific: archived Spaces do not block deleting their Profile.
    private var archivedSpacesNote: String {
        let count = deletionProfile.map { store.archivedSpaceCount(usingProfile: $0.id) } ?? 0
        guard count > 0 else { return "" }
        return count == 1 ? "\n\n1 archived Space uses this Profile. It will ask for another Profile when you restore it."
            : "\n\n\(count) archived Spaces use this Profile. They will ask for another Profile when you restore them."
    }

    /// Creating a Profile from Settings: the two-step sheet with no Space
    /// preselected.
    private func createProfile() {
        ProfileCreationSheet.present(on: hostWindow.window, store: store, behavior: .createAndSelect,
                                     selectedSpaces: []) { profile, _ in selection = profile.id }
    }

    private var profileList: some View {
        VStack(spacing: 0) {
            List {
                Section("Your Profiles") {
                    ForEach(store.orderedProfiles) { profile in
                        Button { selection = profile.id } label: {
                            HStack {
                                Text(profile.name).lineLimit(1)
                                Spacer(minLength: 0)
                                let count = store.orderedSpaces.filter { $0.profileID == profile.id }.count
                                Text("\(count) \(count == 1 ? "Space" : "Spaces")")
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected?.id == profile.id ? Color.accentColor.opacity(0.1) : .clear))
                        }.focusable(false).buttonStyle(.plain)
                    }
                }
            }
            Divider()
            HStack {
                Button { createProfile() } label: { Image(systemName: "plus") }.focusable(false).arcTooltip("Create Profile")
                Divider()
                Button {
                    deletionProfile = selected
                    deleting = deletionProfile != nil
                } label: { Image(systemName: "minus") }.focusable(false)
                    .disabled(selected == nil || BrowserProfile.defaultID == selected?.id || store.orderedSpaces.contains { $0.profileID == selected?.id })
                    .arcTooltip("Only an unused, non-default Profile can be removed")
                Divider()
                Button { newName = selected?.name ?? ""; renaming = true } label: {
                    Image(systemName: "rectangle.and.pencil.and.ellipsis")
                }.focusable(false).arcTooltip("Rename Profile")
                Spacer(minLength: 0)
            }
            .buttonStyle(.borderless)
            .fixedSize(horizontal: false, vertical: true)
            .padding(8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(Color(nsColor: ShortcutRecorderPalette.gray7), lineWidth: 1))
    }

    private func profileDetails(_ profile: BrowserProfile) -> some View {
        VStack(alignment: .leading) {
            SettingsCard {
                SettingsCardRow {
                    Text("Search engine")
                } trailing: {
                    Picker("Search engine", selection: Binding(get: { store.profile(profile.id)?.searchEngine ?? .google }, set: { value in
                        guard var p = store.profile(profile.id) else { return }
                        p.searchEngine = value; store.updateProfile(p)
                    })) { ForEach(SearchEngine.allCases) { Text($0.label).tag($0) } }.focusable(false)
                        .labelsHidden().fixedSize()
                }
            }
            SettingsCard {
                SettingsCardRow {
                    Text("Download location")
                } trailing: {
                    SettingsButton(profile.downloadDirectory.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Downloads") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true; panel.canChooseFiles = false
                        panel.allowsMultipleSelection = false
                        panel.directoryURL = profile.downloadDirectory.map { URL(fileURLWithPath: $0) }
                        if panel.runModal() == .OK, let url = panel.url, var p = store.profile(profile.id) {
                            p.downloadDirectory = url.path; store.updateProfile(p)
                        }
                    }.arcTooltip(profile.downloadDirectory ?? "Default Downloads folder")
                }
            }
            if !store.isEphemeral {
                ProfileNotificationsCard(profileID: profile.id, manage: actions.openProfileNotifications)
                    .id(profile.id)
            }
            SettingsHeader("Spaces using this Profile")
            SettingsCard {
                ForEach(store.orderedSpaces.filter { $0.profileID == profile.id }) { space in
                    SettingsCardRow {
                        HStack { SidebarCustomIconView(icon: space.displayIcon); Text(space.title) }
                    } trailing: { Image(systemName: "checkmark").foregroundStyle(.blue) }
                }
                if !store.orderedSpaces.contains(where: { $0.profileID == profile.id }) {
                    SettingsCardRow {
                        Text("Choose this Profile in a Space's settings.").foregroundStyle(.secondary)
                    } trailing: { EmptyView() }
                }
            }
            SettingsFootnote("Favorites are shared by these Spaces. Website data stays separate from other Profiles.")
            if profile.id != BrowserProfile.defaultID && !store.orderedSpaces.contains(where: { $0.profileID == profile.id }) {
                SettingsFootnote("Removing an unused Profile deletes its favorites and history from Crack. Its website data remains on this Mac.")
            }
        }
    }

}

private struct ProfileNotificationsCard: View {
    let profileID: UUID
    let manage: (UUID) -> Void
    @State private var enabled: Bool?
    @State private var writing = false

    private var path: String { AppPaths.chromiumCache(for: profileID).path }

    var body: some View {
        SettingsCard {
            SettingsCardRow {
                Text("Allow sites to ask to send notifications")
            } trailing: {
                Toggle("Allow sites to ask to send notifications", isOn: Binding(
                    get: { enabled ?? false }, set: update
                ))
                .labelsHidden()
                .disabled(enabled == nil || writing)
            }
            SettingsCardDivider()
            SettingsCardRow {
                Text("Website notifications")
            } trailing: {
                SettingsButton("Manage…") { manage(profileID) }
            }
        }
        .onAppear {
            CrackCEFRuntime.readNotificationRequests(for: path) { setting in
                if !writing { enabled = setting?.boolValue }
            }
        }
    }

    private func update(_ value: Bool) {
        guard enabled != nil, !writing else { return }
        writing = true
        CrackCEFRuntime.setNotificationRequestsEnabled(value, for: path) { setting in
            enabled = setting?.boolValue
            writing = false
        }
    }
}
