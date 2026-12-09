import AppKit
import Observation
import SwiftUI

/// Shared by the cached settings pane and the native window controller so an
/// external Edit Shortcut action can select a row without replacing the pane.
@Observable @MainActor
final class ShortcutsPaneState {
    var query = ""
    var selectedID: String?
    var systemShortcuts: [Shortcut] = []
    private(set) var navigationRequest = 0

    func selectAction(_ actionID: String) {
        // Crack navigation adaptation: reveal an externally requested row even
        // when the currently retained search would exclude it.
        query = ""
        selectedID = actionID
        navigationRequest += 1
    }
}

/// PreferencesFeature.ShortcutsPane: native list, source groups, inline recording,
/// interactive keycap preview, and binding-level priority/reset controls.
struct ShortcutsPane: View {
    @Environment(KeyBindingRegistry.self) private var bindings
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var state: ShortcutsPaneState
    @State private var interactiveShortcut: Shortcut?
    @State private var keyCapAnchor = ShortcutKeyCapAnchor()
    var openURL: (String) -> Void = { _ in }

    var body: some View {
        // The Shortcuts pane is wrapped in the same pane container as General.
        SettingsPaneContainer {
        HStack(alignment: .top, spacing: 16) {
            list
            detail.frame(width: 200)
        }
        .padding(.horizontal, 64)
        .padding(.vertical, 20)
        .frame(width: 684)
        .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    private var searchIconColor: Color {
        Color(.sRGB, white: colorScheme == .dark ? 0.4390000104904175 : 0.5609999895095825, opacity: 1)
    }

    private var visible: [KeyAction] {
        ShortcutSearch.presentationResults(bindings.actions, query: state.query)
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(searchIconColor)
                HStack {
                    TextField("Type a feature name or shortcut (like “Command E”)", text: $state.query)
                        .textFieldStyle(.plain)
                    if !state.query.isEmpty {
                        ShortcutSearchClearButton { state.query = "" }
                    }
                }
                .frame(height: 24)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()
            ScrollViewReader { proxy in
                List {
                    ForEach([KeyBindingSource.userDefined, .default], id: \.rawValue) { source in
                        let actions = visible.filter { bindings.source(for: $0.id) == source }
                        if !actions.isEmpty {
                            Section(source == .userDefined ? "Customized Shortcuts" : "Default Shortcuts") {
                                ForEach(actions) { action in
                                    row(action, proxy: proxy).id(action.id)
                                }
                            }
                        }
                    }
                }
                .onChange(of: state.navigationRequest) { _, _ in
                    if let id = state.selectedID { proxy.scrollTo(id, anchor: .center) }
                }
                .onAppear {
                    if state.navigationRequest > 0, let id = state.selectedID { proxy.scrollTo(id, anchor: .center) }
                }
            }
            .onChange(of: state.selectedID) { _, _ in interactiveShortcut = nil }
        }
        .frame(minHeight: 449)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
    }

    private func row(_ action: KeyAction, proxy: ScrollViewProxy) -> some View {
        let conflict = bindings.conflictPresentation(for: action.id)
        return HStack {
            Text(action.name)
                .font(.system(size: 13))
                .frame(maxWidth: 200, alignment: .leading)
                .lineLimit(1)
                .arcTooltip(action.name)
            Spacer()
            HStack(spacing: 8) {
                if let conflict {
                    Button {
                        proxy.scrollTo(conflict.targetID, anchor: .center)
                    } label: {
                        Image(systemName: "exclamationmark.circle.fill")
                            .frame(width: 16, height: 16)
                            .foregroundStyle(Color(nsColor: .systemRed))
                    }.focusable(false)
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show conflicting shortcut")
                } else if let shortcut = action.primary, state.systemShortcuts.contains(shortcut) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .frame(width: 16, height: 16)
                        .foregroundStyle(Color(nsColor: .systemOrange))
                        .arcTooltip("System shortcuts may take priority over this shortcut",
                                    anchor: .top, delay: 0, requiresNoModifiers: true)
                        .accessibilityHint("System shortcuts may take priority over this shortcut")
                }
                CrackShortcutRecorder(actionID: action.id, shortcut: action.primary,
                                    selected: state.selectedID == action.id,
                                    conflicting: conflict != nil,
                                    onSelect: { state.selectedID = action.id },
                                    onPreview: { interactiveShortcut = $0 },
                                    onCommit: { shortcut in
                    bindings.setShortcuts(shortcut.map { [$0] } ?? [], for: action.id)
                })
                .frame(width: 64, alignment: .trailing)
            }
            .arcTooltip(conflict?.message ?? "", anchor: .top, delay: 0, requiresNoModifiers: true)
            .accessibilityHint(conflict?.message ?? "")
        }
        .padding(8)
        .frame(height: 40)
        .frame(maxWidth: .infinity)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .background {
            if state.selectedID == action.id {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(conflict == nil
                          ? Color.accentColor.opacity(0.1)
                          : Color(nsColor: .systemRed).opacity(0.2))
            }
        }
        .onTapGesture { state.selectedID = action.id }
        .contextMenu {
            Button("Remove Shortcut") {
                if state.selectedID == action.id { keyCapAnchor.showRemovalEffect() }
                bindings.setShortcuts([], for: action.id)
            }
            .disabled(action.primary == nil)
            Button("Reset Shortcut to Default") { bindings.resetShortcuts(for: action.id) }
                .disabled(!bindings.isOverridden(action.id))
            let conflicts = bindings.conflicts(for: action.id)
            if !conflicts.isEmpty {
                Divider()
                Button(conflicts.count == 1 ? "Remove Conflicting Shortcut" : "Remove Conflicting Shortcuts") {
                    for conflict in conflicts { bindings.setShortcuts([], for: conflict.id) }
                }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let action = state.selectedID.flatMap({ bindings.action($0) }) {
            VStack(alignment: .leading, spacing: 0) {
                CrackShortcutKeyCaps(shortcut: interactiveShortcut ?? action.primary,
                                   conflicting: !bindings.conflicts(for: action.id).isEmpty,
                                   maxDimension: 64)
                    .background(ShortcutKeyCapFrameReader(anchor: keyCapAnchor))
                    .padding(.bottom, 24)
                Text(action.name)
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.bottom, 8)
                if !ShortcutDescriptions.text(for: action).isEmpty {
                    Text(ShortcutDescriptions.text(for: action))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 24)
                }
                if action.primary != nil {
                Divider().padding(.bottom, 16)
                Picker("When shortcuts conflict", selection: Binding(
                    get: { bindings.priority(for: action.id) ?? .low },
                    set: { bindings.setPriority($0, for: action.id) }
                )) {
                    ForEach(KeyBindingPriority.allCases, id: \.rawValue) { priority in
                        Text(priority.title).tag(priority)
                    }
                }.focusable(false)
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .padding(.bottom, 12)
                Text(action.priority.explanation)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                HStack {
                    Button("Reset Shortcut to Default") { bindings.resetShortcuts(for: action.id) }.focusable(false)
                        .disabled(!bindings.isOverridden(action.id))
                    Menu {
                        Button("Remove Shortcut") {
                            keyCapAnchor.showRemovalEffect()
                            bindings.setShortcuts([], for: action.id)
                        }
                            .disabled(action.primary == nil)
                        Divider()
                        let conflicts = bindings.conflicts(for: action.id)
                        if !conflicts.isEmpty {
                            Button(conflicts.count == 1 ? "Remove Conflicting Shortcut" : "Remove Conflicting Shortcuts") {
                                for conflict in conflicts { bindings.setShortcuts([], for: conflict.id) }
                            }
                        }
                        Button("Reset All Shortcuts") { bindings.resetOverrides() }
                            .disabled(!bindings.actions.contains { bindings.isOverridden($0.id) })
                        Divider()
                        Button("Extension Shortcuts…") {
                            // Arc's ChromiumSettings URL uses arc://. Crack's
                            // Chrome runtime exposes the same built-in page.
                            openURL("chrome://extensions/shortcuts")
                        }
                    } label: { Image(systemName: "ellipsis") }.focusable(false)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            .frame(minHeight: 449, alignment: .topLeading)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                CrackShortcutKeyCaps(shortcut: nil, conflicting: false, maxDimension: 64, showsWelcome: true)
                    .padding(.bottom, 24)
                Text("Custom Shortcuts")
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.bottom, 8)
                Text("Change shortcuts for your favorite actions, and even choose whether Crack or a website takes priority.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Reset All Shortcuts") { bindings.resetOverrides() }.focusable(false)
                    .disabled(!bindings.actions.contains { bindings.isOverridden($0.id) })
            }.frame(minHeight: 449)
        }
    }
}

/// PreferencesFeature.TextFieldClearButton: visible for nonempty text, native
/// borderless button, Gray9 glyph, and an opacity spring on appearance/hover.
private struct ShortcutSearchClearButton: View {
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var opacity: Double = 0

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(Color(.sRGB,
                    white: colorScheme == .dark ? 0.4390000104904175 : 0.5609999895095825,
                    opacity: 1))
        }.focusable(false)
        .buttonStyle(.borderless)
        .opacity(opacity)
        .animation(.spring(response: 0.28, dampingFraction: 0.63, blendDuration: 0), value: opacity)
        .onAppear { opacity = 1 }
        .onDisappear { opacity = 0 }
        .onHover { opacity = $0 ? 0.3 : 1 }
        .accessibilityLabel("Clear Search")
    }
}

/// Arc converts the last shortcut key cap frame to screen coordinates, then
/// shows the poof effect at its center and size. The AppKit anchor supplies
/// the same screen rectangle without SwiftUI's flipped-window conversion; it
/// does not retain a stale frame after relayout.
@MainActor
private final class ShortcutKeyCapAnchor {
    weak var view: NSView?
    func showRemovalEffect() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let view, let window = view.window else { return }
        let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
        NSAnimationEffect.poof.show(centeredAt: NSPoint(x: rect.midX, y: rect.midY), size: rect.size) {}
    }
}

private struct ShortcutKeyCapFrameReader: NSViewRepresentable {
    let anchor: ShortcutKeyCapAnchor
    func makeNSView(context: Context) -> NSView {
        let view = PassThroughView()
        anchor.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
    private final class PassThroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Native search editing and focus behavior shared by settings panes.
struct SettingsSearchField: NSViewRepresentable {
    @Binding var text: String

    func makeNSView(context: Context) -> NSSearchField {
        let f = NSSearchField()
        f.placeholderString = "Search"
        f.delegate = context.coordinator
        f.controlSize = .regular
        f.font = .systemFont(ofSize: 13)
        return f
    }

    func updateNSView(_ v: NSSearchField, context: Context) {
        if v.stringValue != text { v.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? NSSearchField else { return }
            text.wrappedValue = f.stringValue
        }
    }
}


/// Arc's shortcut descriptions, keyed by real registration IDs. Aliases map
/// Crack commands to the corresponding Arc action. Descriptions of
/// unavailable Easels/Notes are omitted rather than promising those features.
enum ShortcutDescriptions {
    static func text(for action: KeyAction) -> String { table[action.id] ?? "" }
    private static let table: [String: String] = [
        "addSplitView": "Adds a new page to your current Split View.",
        "addressBar": "Opens the Command Bar to search the web, navigate to recent tabs, launch an extension, and more.",
        "archiveTab": "Closes the tab or window that’s in focus.",
        "captureFullPage": "Capture full page.",
        "capturePage": "Capture a part of the page.",
        "capturePrettyScreenshot": "Capture in Portrait Mode.",
        "cast": "Casts your current tab to an external screen.",
        "clearArchive": "Clears all tabs in the Archive.",
        "clearCookies": "Clear cookies and refresh the current page.",
        "clearExplore": "Moves all your unpinned tabs to the Archive.",
        "closeSplitPane": "Closes the Split View page that’s currently in focus.",
        "closeTab": "Closes the tab or window that’s in focus.",
        "closeWindow": "Closes the tab or window that’s in focus.",
        "collapseAllFolders": "Collapse all folders in your current space.",
        "copyCurrentURL": "Copies the current URL to your clipboard without any trackers.",
        "copyCurrentURLAsQuote": "Copies the current URL to your clipboard without any trackers as a quote with the current selected text.",
        "copyCurrentURLMarkdown": "Copies the current URL to your clipboard without any trackers as a markdown string.\ni.e. [Page Title](www.example.com).",
        "copyURL": "Copies the current URL to your clipboard without any trackers.",
        "copyURLMarkdown": "Copies the current URL to your clipboard without any trackers as a markdown string.\ni.e. [Page Title](www.example.com).",
        "cycleNextTab": "Opens the tab switcher, where you can cycle through recent tabs — like Command+Tab on your computer!",
        "cyclePreviousTab": "Cycles backwards through your most recent tabs for quick access, like how Command+Tab works on your computer!",
        "cycleTabBackward": "Cycle backwards through tabs you've previously visited.",
        "cycleTabForward": "Cycle forwards through tabs you've previously visited.",
        "devTools": "Opens the developer tools window.",
        "developerTools": "Opens the developer tools window.",
        "developerTools_Alternate": "Opens the developer tools window.",
        "duplicate": "Duplicates selected tabs.",
        "duplicateTab": "Duplicates selected tabs.",
        "editURL": "Opens the Command Bar to search the web, navigate to recent tabs, launch an extension, and more.",
        "exit": "Exit the current context. Such as closing a Peek window or exiting fullscreen.",
        "expandAllFolders": "Expand all folders in your current space.",
        "find": "Opens a search box to find words on the current page.",
        "findAndReplace": "Finds text on a page with the option to replace it.",
        "findNext": "Jumps to the next time your search query appears on the page.",
        "findPrevious": "Jumps to the previous time your search query appears on the page.",
        "focusNextSpace": "Slides to the next Space in your Sidebar.",
        "focusPreviousSpace": "Slides to the previous Space in your Sidebar.",
        "focusSidebar": "Reveals the current tab in your Sidebar.",
        "forceReloadPage": "Refreshes the page and clears any local caching.",
        "fullscreen": "Makes your current Crack window fill the entire screen.",
        "goBack": "Goes back to the last page you visited in this tab.",
        "goBack_Alternate": "Goes back to the last page you visited in this tab.",
        "goForward": "Goes forward to page you had previously visited in this tab.",
        "goForward_Alternate": "Goes forward to page you had previously visited in this tab.",
        "gptMessage": "Compose a ChatGPT message in the Command Bar.",
        "hardReload": "Refreshes the page and clears any local caching.",
        "hideApp": "Quickly minimize all Crack windows.",
        "hideArc": "Quickly minimize all Crack windows.",
        "hideOthers": "Quickly minimize all windows from other apps.",
        "inspectElement": "Opens the element inspector.",
        "inspectElements": "Opens the element inspector.",
        "javaScriptConsole": "Opens the JavaScript console.",
        "joinLiveMeeting": "Open meeting link for your next event.",
        "jsConsole": "Opens the JavaScript console.",
        "jumpToSelection": "Jumps to the thing you searched for on a page.",
        "archiveSpace": "Takes the current Space out of Crack until you restore it from the Library.",
        "viewArchivedSpaces": "Opens the Library’s Archived Spaces, where you can restore or permanently delete them.",
        "manageSpaces": "Opens the Space Manager, where you can rearrange your Spaces, folders, tabs, and more.",
        "minimize": "Minimizes the current window.",
        "minimizeWindow": "Minimizes the current window.",
        "networkInspector": "Opens the network inspector developer tool.",
        "newEasel": "Creates a new Easel – your scrapbook for the web. Capture, create, and share stuff you find on websites in Crack.",
        "newFolder": "Creates a new folder for your tabs.",
        "newIncognitoWindow": "Creates a new incognito window.",
        "newLittleWindow": "Open Little Crack window for quick searches.",
        "newNote": "Creates a new note. Document types can be set in the Profiles tab.",
        "newNoteInSplitView": "Creates a new Note beside your current page.",
        "newSpace": "Creates a new Space — for your work tabs, personal tabs, or otherwise.",
        "newTab": "Creates a new tab.",
        // Crack has no Blank Window, so its mention is dropped from Arc's text.
        "newWindow": "Creates a new window or incognito window.",
        "nextSpace": "Slides to the next Space in your Sidebar.",
        "nextSplitPane": "Jumps to the next Split View page in your current window.",
        "nextTab": "Jumps to the next tab in your Sidebar.",
        "openExtensionsPicker": "Open pinned extensions picker.",
        "openLibrary": "Opens your Library.",
        "openSpaceManager": "Opens the Space Manager, where you can rearrange your Spaces, folders, tabs, and more.",
        "openTabIn": "Opens your current Little Crack tab in the Space of your choosing.",
        "pasteAndMatchStyle": "Pastes the selected text and matches the current text styling.",
        "pinTab": "Adds or removes the current tab from the pinned section of your Sidebar.",
        "previousSpace": "Slides to the previous Space in your Sidebar.",
        "previousSplitPane": "Jumps to the previous Split View page in your current window.",
        "previousTab": "Jumps to the previous tab in your Sidebar.",
        "print": "Prints the current page, or save it as a PDF.",
        "printPage": "Prints the current page, or save it as a PDF.",
        "quitApp": "Closes the app.",
        "quitArc": "Closes the app.",
        "recentTab": "Opens the tab switcher, where you can cycle through recent tabs — like Command+Tab on your computer!",
        "recentTabBackward": "Cycles backwards through your most recent tabs for quick access, like how Command+Tab works on your computer!",
        "reload": "Refreshes the current page.",
        "reloadPage": "Refreshes the current page.",
        "removeSplitView": "Closes the Split View page that’s currently in focus.",
        "rename": "Rename the current tab.",
        "renameTab": "Rename the current tab.",
        "reopenClosedTab": "Reopens the most recently closed tab.",
        "reopenLastClosedTab": "Reopens the most recently closed tab.",
        "resetSpace": "Resets all your pinned tabs in the current Space.",
        "resetTab": "Reset tab to original URL.",
        "resetZoom": "Zoom to actual page size.",
        "revealTabInSidebar": "Reveals the current tab in your Sidebar.",
        "savePageAs": "Save the current page’s HTML, CSS, images, etc.",
        "selectNextTab": "Jumps to the next tab in your Sidebar.",
        "selectPreviousTab": "Jumps to the previous tab in your Sidebar.",
        "separateFromSplit": "Separate Page from Split View.",
        "separateTabFromSplitView": "Separate Page from Split View.",
        "settings": "Opens Crack preferences, where you can dial your experience down to the last check box.",
        "share": "Share the URL of the current page.",
        "showLittleArc": "Open Little Crack window for quick searches.",
        "showLittleArcOpenInMenu": "Presents the Little Crack “Open In” Menu",
        "showSidebar": "Shows or hides your Sidebar from the left edge of your window.",
        "stop": "Stops loading the current page.",
        "stopLoading": "Stops loading the current page.",
        "switchToNextWindowPane": "Jumps to the next Split View page in your current window.",
        "switchToPreviousWindowPane": "Jumps to the previous Split View page in your current window.",
        "toggleDeveloperMode": "Toggles developer mode on or off for the current site.",
        "toggleSidebar": "Shows or hides your Sidebar from the left edge of your window.",
        "toggleToolbar": "Shows or hides the toolbar at the top of your window.",
        "typeTravel": "Opens the Command Bar to search the web, navigate to recent tabs, launch an extension, and more.",
        "useSelectionForFind": "Opens a search box to find the words you’ve highlighted on the current page.",
        "viewArchive": "Opens the Archive, where all your closed tabs live.",
        "viewDownloads": "Opens the Downloads section of your Library.",
        "viewHistory": "Opens your History in a new Today tab.",
        "viewLibrary": "Opens your Library, which is like your Camera Roll within Crack. Screenshots, Captures, Downloads, and more can appear here.",
        "viewPreferences": "Opens Crack preferences, where you can dial your experience down to the last check box.",
        "viewSource": "Opens the page’s source in a new tab.",
        "zoomIn": "Increases the magnification of the current website.",
        "zoomOut": "Decreases the magnification of the current website.",
    ]
}
