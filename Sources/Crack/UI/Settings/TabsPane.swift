import SwiftUI

/// Existing Crack tab and link preferences, using Arc's grouped rows and native controls.
struct TabsPane: View {
    @Environment(SidebarStore.self) private var store

    var body: some View {
        @Bindable var store = store
        SettingsCardPane {
            SettingsCard {
                SettingsCardRow {
                    SettingsSwitch(title: "Haptic feedback when reordering tabs", isOn: $store.settings.hapticFeedbackOnReorder)
                } trailing: { EmptyView() }
                SettingsCardDivider()
                SettingsCardRow {
                    SettingsSwitch(title: "Show toolbar above the page", isOn: $store.settings.showToolbar)
                } trailing: { EmptyView() }
                SettingsCardDivider()
                SettingsCardRow {
                    SettingsSwitch(title: "Enable Picture in Picture when you leave a video tab", isOn: $store.settings.autoPictureInPicture)
                } trailing: { EmptyView() }
            }
            SettingsHeader("Tab Cleanup")
            SettingsCard {
                SettingsCardRow {
                    // The threshold sits right after its sentence; the switch stays trailing.
                    HStack(spacing: 6) {
                        Text("Archive tabs I haven’t used in:")
                        Picker("Archive tabs after", selection: $store.settings.autoArchive) {
                            ForEach(AutoArchiveThreshold.allCases) { Text($0.label).tag($0) }
                        }.focusable(false)
                        .labelsHidden().fixedSize()
                        .disabled(!store.settings.autoArchiveEnabled)
                    }
                } trailing: {
                    Toggle("Archive tabs I haven’t used in:", isOn: $store.settings.autoArchiveEnabled)
                        .labelsHidden().focusable(false)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                }
            }
        }
    }
}
