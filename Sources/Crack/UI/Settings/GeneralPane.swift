import SwiftUI

/// Crack's existing system integration, presented with Arc's settings components.
struct GeneralPane: View {
    private let system = SystemIntegration.shared

    var body: some View {
        SettingsCardPane {
            SettingsHeader("System")
            SettingsCard {
                SettingsCardRow {
                    Text("Default browser").font(.system(size: 13))
                } trailing: {
                    if system.isDefaultBrowser {
                        Label("Crack", systemImage: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(.secondary)
                    } else {
                        if let name = system.defaultBrowserName { Text(name).font(.system(size: 13)).foregroundStyle(.secondary) }
                        SettingsButton(system.isPromptingDefault ? "Confirm in the Dialog…" : "Set Crack as Default") {
                            Task { await system.makeDefaultBrowser() }
                        }
                        .disabled(system.isPromptingDefault)
                    }
                }
                SettingsCardDivider()
                SettingsCardRow {
                    Text("Dock").font(.system(size: 13))
                } trailing: {
                    if system.isInDock {
                        Label("Crack is in the Dock", systemImage: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(.secondary)
                    } else {
                        SettingsButton("Add Crack to Dock") { if !system.addToDock() { error = "Crack could not be added to the Dock." } }
                    }
                }
                SettingsCardDivider()
                SettingsCardRow {
                    Text("Open Crack at login").font(.system(size: 13))
                } trailing: {
                    SettingsSwitch(title: "Open Crack at login", isOn: Binding(get: { system.launchesAtLogin },
                                                               set: { error = system.setLaunchAtLogin($0) }))
                        .labelsHidden()
                }
            }
            if !system.isDefaultBrowser {
                SettingsFootnote("Crack works best as your default browser.")
            }
            if let error { SettingsFootnote(error).foregroundStyle(.red) }
        }
        .onAppear { system.refresh() }
    }

    @State private var error: String?
}
