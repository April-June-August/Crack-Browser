import SwiftUI

/// Arc keeps automatic Peek and Shift-click Peek as independent link controls.
struct LinksPane: View {
    @Environment(SidebarStore.self) private var store
    @Bindable var state: LinksPaneState

    var body: some View {
        @Bindable var store = store
        SettingsCardPane {
            SettingsCard {
                SettingsCardRow {
                    SettingsSwitch(title: "Links from other apps open in Little Crack",
                                   isOn: $store.settings.openExternalLinksInLittleWindow)
                } trailing: { EmptyView() }
                SettingsCardDivider()
                // Arc shows no route count here. Arc's info button after the
                // text is left out.
                SettingsCardRow {
                    Text("Choose where links open inside Crack.")
                } trailing: {
                    SettingsButton("Air Traffic Control…") { state.showsAirTrafficControl = true }
                }
            }
            SettingsHeader("Peek")
            SettingsCard {
                SettingsCardRow {
                    VStack(alignment: .leading) {
                        SettingsSwitch(title: "Open a Peek window when clicking on links to other sites",
                                       isOn: $store.settings.modalEnabled)
                        SettingsFootnote("Note: This only affects Favorites and Pinned tabs")
                    }
                } trailing: { EmptyView() }
                SettingsCardDivider()
                SettingsCardRow {
                    SettingsSwitch(title: "Open a Peek window when clicking on links with Shift held",
                                   isOn: Binding(
                                    get: { !store.settings.disableShiftClickToOpenLinksInModal },
                                    set: { store.settings.disableShiftClickToOpenLinksInModal = !$0 }))
                } trailing: { EmptyView() }
            }
        }
        .sheet(isPresented: $state.showsAirTrafficControl) {
            // The editor loads the committed routes each time it opens.
            AirTrafficControlView(initialDraft: LinkRoutingEditorDraft(settings: store.settings)).environment(store)
        }
    }
}

/// Lets the settings window open the Air Traffic Control sheet, as the
/// command bar's Air Traffic Control command does.
@Observable @MainActor
final class LinksPaneState {
    var showsAirTrafficControl = false
}
