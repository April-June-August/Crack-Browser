import AppKit
import Observation

/// Installed Chrome extensions from each profile's native registry. Imported
/// folders are staged separately; file presence does not mean an extension is active.
@MainActor
@Observable
final class ExtensionStore {
    struct Entry: Identifiable, Hashable {
        let id: String          // Chromium extension ID
        let name: String
        let version: String
        let description: String
        let url: URL
        /// Chromium's extension ID (from the manifest key, else the folder path).
        var extensionID: String = ""
        /// Manifest icon for menus (16 px preferred).
        var icon: NSImage?
        /// action / browser_action / page_action default_popup, relative to the folder.
        var popupPath: String?
        /// options_ui.page or options_page, relative to the folder.
        var optionsPath: String?
    }

    /// Legacy default-profile entry point. Each window's UI uses forProfile instead.
    static let shared = ExtensionStore(profileID: BrowserProfile.defaultID)
    private static var profileStores: [UUID: ExtensionStore] = [:]
    static func forProfile(_ id: UUID) -> ExtensionStore {
        if id == BrowserProfile.defaultID { return shared }
        if let existing = profileStores[id] { return existing }
        let store = ExtensionStore(profileID: id)
        profileStores[id] = store
        return store
    }
    static var knownEntries: [Entry] { shared.entries + profileStores.values.flatMap(\.entries) }

    let profileID: UUID
    nonisolated static var directory: URL { directory(for: BrowserProfile.defaultID) }
    nonisolated static func directory(for profileID: UUID) -> URL {
        if profileID == BrowserProfile.defaultID { return AppPaths.supportDir.appendingPathComponent("Extensions", isDirectory: true) }
        return AppPaths.supportDir.appendingPathComponent("Profiles/\(profileID.uuidString)/Extensions", isDirectory: true)
    }

    /// Copies an extension imported from Arc or Dia in as Extensions/<id>,
    /// replacing an older copy of the same extension.
    nonisolated static func importExtension(_ ext: ImportableExtension, profileID: UUID = BrowserProfile.defaultID) throws {
        let directory = directory(for: profileID)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let dest = directory.appendingPathComponent(ext.id, isDirectory: true)
        let staging = directory.appendingPathComponent(".\(ext.id).importing", isDirectory: true)
        try? fm.removeItem(at: staging)
        try fm.copyItem(at: ext.folder, to: staging)
        // Web Store verification hashes (_metadata) do not apply to an unpacked copy.
        try? fm.removeItem(at: staging.appendingPathComponent("_metadata"))
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: staging, to: dest)
    }

    private(set) var entries: [Entry] = []

    init(profileID: UUID = BrowserProfile.defaultID) {
        self.profileID = profileID
        pinnedIDs = Self.loadPinned(profileID: profileID)
        reload()
    }

    func reload() {
        // Chromium is authoritative for every profile, including Default. A
        // staged folder must not resurrect a disabled or uninstalled menu entry.
        var list: [Entry] = []
        for e in ExtensionImporter.extensions(inProfile: AppPaths.chromiumProfileDirectory(for: profileID)) where e.isEnabled {
            guard let entry = Self.entry(id: e.id, folder: e.folder) else { continue }
            list.append(entry)
        }
        entries = list
        pinnedIDs.removeAll { id in !entries.contains { $0.extensionID == id } }
    }

    private static func entry(id: String, folder dir: URL) -> Entry? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
              let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func str(_ k: String) -> String { (m[k] as? String) ?? "" }
        var title = ExtensionImporter.localized(str("name"), manifest: m, folder: dir)
        if title.hasPrefix("__MSG_") { title = id }
        let action = (m["action"] ?? m["browser_action"] ?? m["page_action"]) as? [String: Any]
        let options = (m["options_ui"] as? [String: Any])?["page"] as? String ?? m["options_page"] as? String
        return Entry(id: id, name: title.isEmpty ? id : title, version: str("version"), description: str("description"), url: dir,
                     extensionID: id,
                     icon: ExtensionImporter.icon(manifest: m, folder: dir, minPixels: 16),
                     popupPath: (action?["default_popup"] as? String).flatMap { $0.isEmpty ? nil : $0 }, optionsPath: options)
    }

    // MARK: Pinned extensions (Dia's Extensions ▸ Pin Extensions…; toolbar buttons)

    private static func pinnedFile(for profileID: UUID) -> URL {
        if profileID == BrowserProfile.defaultID { return AppPaths.file("pinned-extensions.json") }
        return AppPaths.supportDir.appendingPathComponent("Profiles/\(profileID.uuidString)/pinned-extensions.json")
    }

    /// Chromium extension IDs in toolbar order, scoped to their browser profile.
    private(set) var pinnedIDs: [String] = []

    private static func loadPinned(profileID: UUID) -> [String] {
        if let data = try? Data(contentsOf: pinnedFile(for: profileID)) {
            return (try? JSONDecoder().decode([String].self, from: data)) ?? []
        }
        let prefs = AppPaths.chromiumProfileDirectory(for: profileID).appendingPathComponent("Preferences")
        guard let data = try? Data(contentsOf: prefs),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return (json["extensions"] as? [String: Any])?["pinned_extensions"] as? [String] ?? []
    }

    func isPinned(_ id: String) -> Bool { pinnedIDs.contains(id) }

    func setPinned(_ id: String, _ pinned: Bool) {
        guard pinned != isPinned(id) else { return }
        if pinned { pinnedIDs.append(id) } else { pinnedIDs.removeAll { $0 == id } }
        savePinned()
    }

    func movePinned(_ id: String, to index: Int) {
        guard let from = pinnedIDs.firstIndex(of: id) else { return }
        pinnedIDs.remove(at: from)
        pinnedIDs.insert(id, at: min(max(0, index), pinnedIDs.count))
        savePinned()
    }

    private func savePinned() {
        let file = Self.pinnedFile(for: profileID)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(pinnedIDs).write(to: file, options: .atomic)
        NotificationCenter.default.post(name: .crackPinnedExtensionsChanged, object: self)
    }

}

extension Notification.Name {
    static let crackPinnedExtensionsChanged = Notification.Name("crackPinnedExtensionsChanged")
}
