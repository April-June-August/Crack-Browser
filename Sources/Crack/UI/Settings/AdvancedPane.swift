import CrackCEF
import SwiftUI

/// Crack-specific options retain their existing bindings and actions inside Arc-style groups.
struct AdvancedPane: View {
    let actions: SettingsActions
    @Environment(SidebarStore.self) private var store

    var body: some View {
        @Bindable var store = store
        SettingsCardPane {
            SettingsCard {
                SettingsCardRow {
                    SettingsSwitch(title: "Warn before quitting", isOn: $store.settings.warnBeforeQuitting)
                } trailing: { EmptyView() }
            }
            // Arc's Advanced pane: "Enable Boosts on websites you visit".
            SettingsCard {
                SettingsCardRow {
                    SettingsSwitch(title: "Enable Boosts on websites you visit", isOn: Binding(
                        get: { store.settings.boostsEnabled },
                        set: { store.settings.boostsEnabled = $0; BoostRegistrar.shared.isEnabled = $0 }))
                } trailing: { EmptyView() }
            }
            SettingsCard {
                SettingsCardRow {
                    Text("Import browser data")
                } trailing: {
                    SettingsButton("Import from Another Browser…") { actions.importData() }
                }
            }
            let names = ImportSource.allCases.filter { $0.kind != .safari && $0.isAvailable }.map(\.name)
            SettingsFootnote(names.isEmpty
                ? "Bring bookmarks, open tabs, passwords and sign-ins over from Safari."
                : "Bring spaces, tabs, folders, favorites, passwords, sign-ins and extensions over from \(names.joined(separator: ", ")), Safari and more.")
            SettingsHeader("About")
            SettingsCard {
                SettingsCardRow {
                    VStack(alignment: .leading) {
                        Text("Crack \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")")
                        SettingsFootnote("Chromium \(CrackCEFRuntime.chromiumVersion()) · CEF \(CrackCEFRuntime.cefVersion())")
                        Text(AppPaths.supportDir.path).font(.system(size: 11)).foregroundStyle(.secondary)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                } trailing: { EmptyView() }
            }
        }
    }
}
