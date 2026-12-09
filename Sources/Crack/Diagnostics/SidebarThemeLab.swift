#if CRACK_SIDEBAR_LAB
import AppKit
import SwiftUI

/// Exercises the shipping SwiftUI and native consumers in mounted, retained
/// views. A fixed grey backing prevents a changing gradient from making a
/// stale foreground pass the repaint checks. Chromium is never initialized.
@MainActor enum SidebarThemeLab {
    private enum Consumer: String, CaseIterable {
        case address, spaceHeader, newTab, library, addSpace, indicators, sidebar
    }

    private struct Fixture: View {
        let consumer: Consumer
        @Environment(SidebarStore.self) private var store
        var body: some View {
            let space = store.focusedSpace
            let palette = space.theme.palette
            Group {
                switch consumer {
                case .address: SidebarTopBar(palette: palette)
                case .spaceHeader: SpaceHeader(space: space, palette: palette)
                case .newTab: NewTabRow(palette: palette)
                // Crop the actual footer composition below, so tests also
                // exercise its caller-supplied button configuration.
                case .library, .addSpace, .indicators: SpaceDock(palette: palette)
                case .sidebar: SidebarRootView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(.sRGB, white: 0.5, opacity: 1))
        }
    }

    static func run() throws {
        guard let output = SidebarPerformanceLab.env["CRACK_SIDEBAR_LAB_OUTPUT"] else {
            fatalError("Missing CRACK_SIDEBAR_LAB_OUTPUT directory")
        }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = SidebarStore(ephemeral: true)
        store.settings.showToolbar = false
        store.settings.hasSeenImportPrompt = true
        var space = store.focusedSpace
        space.title = "Theme probe"
        space.setIcon(.symbol("globe"))
        store.updateSpace(space)
        _ = store.createTab(url: "about:blank", title: "Theme tab", pinned: true, select: false)
        for index in 1...4 {
            _ = store.createSpace(title: "Theme \(index)", emoji: "", profileID: space.profileID)
        }
        store.focusSpace(space.id)
        store.prefs.selectedTabPerSpace = [:]
        let ui = SidebarUIState(), favicons = FaviconCache(), bindings = KeyBindingRegistry(persistent: false)
        var hosts: [Consumer: NSHostingView<AnyView>] = [:]
        var windows: [NSWindow] = []
        for consumer in Consumer.allCases {
            let host = NSHostingView(rootView: AnyView(Fixture(consumer: consumer)
                .environment(store).environment(ui).environment(favicons).environment(bindings)))
            let height: CGFloat = consumer == .sidebar ? 620 : 96
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 328, height: height),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFront(nil)
            hosts[consumer] = host; windows.append(window)
        }
        defer { for window in windows { window.contentView = nil; window.close() } }

        func settle() {
            SidebarPerformanceLab.pump(0.7)
            for host in hosts.values { host.layoutSubtreeIfNeeded(); host.displayIfNeeded() }
            SidebarPerformanceLab.pump(0.1)
        }
        func capture(_ name: String) throws -> [Consumer: Data] {
            settle()
            var result: [Consumer: Data] = [:]
            for consumer in Consumer.allCases {
                let host = hosts[consumer]!
                var rect = host.bounds
                if consumer == .library || consumer == .addSpace {
                    rect = NSRect(x: consumer == .library ? 0 : host.bounds.width - 28,
                                  y: host.isFlipped ? 0 : host.bounds.height - 36, width: 28, height: 36)
                } else if consumer == .indicators {
                    rect = NSRect(x: 34, y: host.isFlipped ? 0 : host.bounds.height - 36,
                                  width: host.bounds.width - 68, height: 36)
                }
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) else { fatalError("No bitmap") }
                host.cacheDisplay(in: rect, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]) else { fatalError("No PNG") }
                try png.write(to: directory.appendingPathComponent("\(name)-\(consumer.rawValue).png"))
                result[consumer] = png
            }
            return result
        }
        func apply(_ hex: String) {
            var changed = store.spaces[space.id]!
            changed.theme = SpaceTheme(colors: [hex], intensity: 0.65, noise: 0, appearance: "auto")
            changed.theme.editor = ThemeColorEditorState(primaryColor: hex, numberOfColors: 1,
                wheel: "complimentary", lightnessLower: 0.01, lightnessUpper: 0.97, saturation: 1)
            store.updateSpace(changed)
        }
        var checks = 0
        var observations: [[String: Any]] = []
        func changed(_ before: [Consumer: Data], _ after: [Consumer: Data], _ transition: String) {
            for consumer in Consumer.allCases {
                precondition(before[consumer] != after[consumer], "Stale \(consumer.rawValue) after \(transition)")
                checks += 1
            }
            observations.append(["transition": transition, "repainted": Consumer.allCases.map(\.rawValue)])
        }
        apply("#D9A324")
        precondition(!store.focusedSpace.theme.isDark)
        let original = store.focusedSpace.theme
        let yellow = try capture("01-yellow-light")
        apply("#34BFA3")
        precondition(!store.focusedSpace.theme.isDark)
        let green = try capture("02-green-light")
        // Appearance assets stay equal on a fixed backing. The current Space
        // icon and the semantic tab title follow the changed theme palette.
        for consumer in Consumer.allCases where consumer != .sidebar && consumer != .spaceHeader {
            precondition(yellow[consumer] == green[consumer], "Appearance asset changed with hue: \(consumer.rawValue)")
            checks += 1
        }
        precondition(yellow[.sidebar] != green[.sidebar], "Semantic tab title did not change with hue")
        precondition(yellow[.spaceHeader] != green[.spaceHeader], "Current Space icon did not follow maxContrastColor")
        checks += 1
        observations.append(["transition": "same-appearance hue edit",
            "stableAppearanceAssets": Consumer.allCases.filter { $0 != .sidebar && $0 != .spaceHeader }.map(\.rawValue),
            "changedSpaceIcon": true,
            "changedSemanticSidebar": true])
        apply("#142344")
        precondition(store.focusedSpace.theme.isDark)
        let dark = try capture("03-blue-dark")
        changed(green, dark, "automatic light-to-dark")
        var restored = store.focusedSpace
        restored.theme = original
        store.updateSpace(restored)
        let reverted = try capture("04-theme-restore")
        for consumer in Consumer.allCases {
            precondition(yellow[consumer] == reverted[consumer], "Theme restore mismatch: \(consumer.rawValue)")
            checks += 1
        }
        let otherID = store.orderedSpaces.first { $0.id != space.id }!.id
        var other = store.spaces[otherID]!
        other.title = "Other theme"
        other.theme = SpaceTheme(colors: ["#142344"], intensity: 0.65, noise: 0, appearance: "dark")
        store.updateSpace(other)
        store.focusSpace(otherID)
        let switched = try capture("05-other-space")
        changed(reverted, switched, "focused Space change")
        store.focusSpace(space.id)
        let returned = try capture("06-return-space")
        for consumer in Consumer.allCases {
            precondition(yellow[consumer] == returned[consumer], "Space return mismatch: \(consumer.rawValue)")
            checks += 1
        }
        try SidebarPerformanceLab.json(["checks": checks, "transitions": observations,
            "mode": "retained production views, fixed backing, ephemeral synthetic store, Chromium excluded",
            "editorUndoGesture": "Not driven; theme restoration uses the same store update path",
            "result": "passed"], to: directory.appendingPathComponent("result.json"))
        print("PASS \(checks) production consumer repaint/restore checks; PNG output: \(directory.path)")
    }
}
#endif
