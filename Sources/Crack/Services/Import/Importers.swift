import AppKit
import CryptoKit
import Foundation

// Importers read Arc's and Dia's on-disk stores into a neutral ImportPlan
// that the store applies.

struct ImportedItem {
    var customTitle: String?
    var pageTitle: String = ""
    var url: String?
    var isFolder = false
    var children: [ImportedItem] = []
    var createdAt = Date()
    /// Cached favicon file in the source browser, if any.
    var faviconPath: String?
    var lastActiveAt: Date? = nil
    var customIcon: SidebarCustomIcon? = nil
    /// Source sidebar identity is needed to translate Arc's window-local MRU.
    var sourceID: String? = nil
    var referrerSourceID: String? = nil
    var activeTabBeforeCreationSourceID: String? = nil
    var nativeHasLiveItemID = false
}

struct ImportedProfile {
    var sourceKey: String
    var name: String
    var directory: String? = nil
    var favorites: [ImportedItem] = []
    var isDefault = false
}

struct ImportedSpace {
    var title: String
    var emoji: String
    var theme: SpaceTheme?
    /// The space's own favorites (Arc: the top apps of the space's profile).
    var favorites: [ImportedItem] = []
    var pinned: [ImportedItem] = []
    var today: [ImportedItem] = []
    var profileKey: String? = nil
    var sourceKey: String? = nil
    var customIcon: SidebarCustomIcon? = nil
}

struct ImportedArchiveEntry {
    var customTitle: String?
    var pageTitle: String
    var url: String
    var archivedAt: Date
    var reason: ArchiveReason
    var spaceTitle: String?
    var sourceSpaceKey: String? = nil
    var fromLittleWindow: Bool? = nil
}

/// Preserve native Space/Profile identities until the complete import is mapped.
enum ImportedLinkDestination {
    case mostRecentSpace
    case space(sourceID: String)
    case profile(sourceKey: String)
    case littleWindow
    case littleWindowInSpace(sourceID: String)
    case littleWindowInProfile(sourceKey: String)
}

struct ImportedLinkRoute {
    var sourceID: String?
    var sourceComponents: [LinkRouteComponent]
    var destination: ImportedLinkDestination
}

/// A present wrapper can explicitly clear an old override; no wrapper means
/// that this source did not supply an application-appearance preference.
struct ImportedApplicationAppearance {
    var name: String?
}

struct ImportedSettings {
    var applicationAppearance: ImportedApplicationAppearance?
    var autoArchive: AutoArchiveThreshold?
    var sidebarWidth: Double?
    var showToolbar: Bool?
    var toolbarShowFullURLsEnabled: Bool?
    var optionCommandClickLittleArcEntryPointEnabled: Bool?
    var modalEnabled: Bool?
    var disableShiftClickToOpenLinksInModal: Bool?
    var dragToCaptureDisabled: Bool?
    var developerHosts: Set<String>?
    var developerDisabledDefaultHosts: Set<String>?
    var devModeReloadState: DeveloperReloadMode?
    var linkRoutes: [ImportedLinkRoute] = []
    var hasLinkRoutingDocument = false
    var domainToProfileDirectoryPreferences: [String: String]?
    var defaultLinkDestination: ImportedLinkDestination?
    /// Preserve Arc's versioned key-binding document for the registry to validate.
    var arcKeyBindingsData: Data?
    var pictureInPicturePosition: Data?
    var autoPictureInPicture: Bool?
    var favoritesGuideDismissedProfileKeys: Set<String> = []

    var isEmpty: Bool {
        applicationAppearance == nil && autoArchive == nil && sidebarWidth == nil && showToolbar == nil
            && toolbarShowFullURLsEnabled == nil
            && optionCommandClickLittleArcEntryPointEnabled == nil && disableShiftClickToOpenLinksInModal == nil
            && modalEnabled == nil
            && dragToCaptureDisabled == nil
            && developerHosts == nil && developerDisabledDefaultHosts == nil && devModeReloadState == nil
            && linkRoutes.isEmpty && !hasLinkRoutingDocument && domainToProfileDirectoryPreferences == nil
            && defaultLinkDestination == nil && arcKeyBindingsData == nil
            && pictureInPicturePosition == nil
            && autoPictureInPicture == nil && favoritesGuideDismissedProfileKeys.isEmpty
    }
}

struct ImportPlan {
    var source: String
    var spaces: [ImportedSpace] = []
    /// Favorites that belong to no imported space; they go to the focused space.
    var favorites: [ImportedItem] = []
    var archive: [ImportedArchiveEntry] = []
    var settings = ImportedSettings()
    var profiles: [ImportedProfile] = []

    var tabCount: Int {
        func count(_ items: [ImportedItem]) -> Int { items.reduce(0) { $0 + ($1.isFolder ? count($1.children) : 1) } }
        return spaces.reduce(count(favorites) + profiles.reduce(0) { $0 + count($1.favorites) }) { $0 + count($1.favorites) + count($1.pinned) + count($1.today) }
    }
    var folderCount: Int {
        func count(_ items: [ImportedItem]) -> Int { items.reduce(0) { $0 + ($1.isFolder ? 1 + count($1.children) : 0) } }
        return spaces.reduce(count(favorites) + profiles.reduce(0) { $0 + count($1.favorites) }) { $0 + count($1.favorites) + count($1.pinned) + count($1.today) }
    }
}

enum ImportError: LocalizedError {
    case notFound(String)
    case unreadable(String)
    var errorDescription: String? {
        switch self {
        case .notFound(let s): return "\(s) data was not found on this Mac."
        case .unreadable(let s): return "Could not read \(s)."
        }
    }
}

private func refDate(_ v: Any?) -> Date {
    if let d = v as? Double { return Date(timeIntervalSinceReferenceDate: d) }
    return Date()
}

/// Arc stores `[id, object, id, object…]` for ordered dictionaries.
private func pairs(_ list: Any?) -> [(String, [String: Any])] {
    guard let arr = list as? [Any] else { return [] }
    var out: [(String, [String: Any])] = []
    var i = 0
    while i + 1 < arr.count {
        if let id = arr[i] as? String, let obj = arr[i + 1] as? [String: Any] { out.append((id, obj)); i += 2 }
        else { i += 1 }
    }
    return out
}

// MARK: - Arc

enum ArcImporter {
    /// Current Arc SidebarTab.CodingKeys names this optional value explicitly.
    /// Its payload can be opaque: the native drag predicate tests presence.
    static func hasNativeLiveItemID(in tab: [String: Any]) -> Bool {
        guard let value = tab["liveItemID"] else { return false }
        return !(value is NSNull)
    }

    static let supportDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Arc", isDirectory: true)

    static var isAvailable: Bool { FileManager.default.fileExists(atPath: supportDir.appendingPathComponent("StorableSidebar.json").path) }

    /// Arc's View ▸ Show Toolbar (topBarURLEnabled, off by default); nil when Arc never stored it.
    static var showsToolbar: Bool? {
        UserDefaults(suiteName: "company.thebrowser.Browser")?.object(forKey: "topBarURLEnabled") as? Bool
    }

    /// Arc reads local Chromium directory names and binds custom names to
    /// the machine. "Default" and the old boolean both denote the initial
    /// Profile; a same-named directory from another machine is a different key.
    static func favoritesGuideProfileKeys(directories: [String], initialDismissed: Bool,
                                          machineID: String?) -> Set<String> {
        var keys = Set(directories.compactMap { directory -> String? in
            if directory == "Default" { return "Arc:Default" }
            guard !directory.isEmpty, let machineID, !machineID.isEmpty else { return nil }
            return "Arc:\(machineID):\(directory)"
        })
        if initialDismissed { keys.insert("Arc:Default") }
        return keys
    }

    static func plan(supportDir: URL = ArcImporter.supportDir) throws -> ImportPlan {
        let url = supportDir.appendingPathComponent("StorableSidebar.json")
        guard let data = try? Data(contentsOf: url) else { throw ImportError.notFound("Arc") }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sidebar = root["sidebar"] as? [String: Any],
              let containers = sidebar["containers"] as? [[String: Any]] else { throw ImportError.unreadable("Arc's sidebar") }
        var plan = ImportPlan(source: "Arc")
        plan.settings.arcKeyBindingsData = try? Data(contentsOf: supportDir.appendingPathComponent("StorableKeyBindings.json"))
        if let developerData = try? Data(contentsOf: supportDir.appendingPathComponent("StorableDeveloperModeState.json")),
           let developerRoot = try? JSONSerialization.jsonObject(with: developerData) as? [String: Any],
           let state = developerRoot["state"] as? [String: Any] {
            if let hosts = state["enabledHosts"] as? [String] { plan.settings.developerHosts = Set(hosts) }
            if let hosts = state["disabledDefaultHosts"] as? [String] { plan.settings.developerDisabledDefaultHosts = Set(hosts) }
        }
        guard let main = containers.first(where: { $0["spaces"] != nil }) else { return plan }
        let items = Dictionary(uniqueKeysWithValues: pairs(main["items"]).map { ($0.0, $0.1) })
        var spaceTitleByID: [String: String] = [:]

        func convert(_ id: String, allowsFolders: Bool = true, ancestors: Set<String> = []) -> [ImportedItem] {
            guard !ancestors.contains(id), let it = items[id], let dataDict = it["data"] as? [String: Any] else { return [] }
            let ancestors = ancestors.union([id])
            let custom = it["title"] as? String
            let created = refDate(it["createdAt"])
            let childIDs = it["childrenIds"] as? [String] ?? []
            if let tab = dataDict["tab"] as? [String: Any] {
                guard let u = tab["savedURL"] as? String, !u.isEmpty else { return [] }
                return [ImportedItem(customTitle: custom, pageTitle: tab["savedTitle"] as? String ?? "", url: u, createdAt: created,
                                    faviconPath: faviconFile(forItemID: id, supportDir: supportDir),
                                    lastActiveAt: tab["timeLastActiveAt"].map { refDate($0) },
                                    customIcon: SidebarCustomIcon.fromArc(tab["customInfo"] as? [String: Any]), sourceID: id,
                                    referrerSourceID: tab["referrerID"] as? String,
                                    activeTabBeforeCreationSourceID: tab["activeTabBeforeCreationID"] as? String,
                                    nativeHasLiveItemID: hasNativeLiveItemID(in: tab))]
            }
            if dataDict["list"] != nil {
                let children = childIDs.flatMap { convert($0, allowsFolders: allowsFolders, ancestors: ancestors) }
                guard allowsFolders else { return children }
                return [ImportedItem(customTitle: custom, pageTitle: custom ?? "Folder", url: nil, isFolder: true,
                                     children: children, createdAt: created,
                                     customIcon: SidebarCustomIcon.fromArc((dataDict["list"] as? [String: Any])?["customInfo"] as? [String: Any]))]
            }
            if dataDict["splitView"] != nil || dataDict["tabGroup"] != nil {
                // Import policy: replace a group by its panes at the same position,
                // retaining the surrounding real folder.
                return childIDs.flatMap { convert($0, allowsFolders: allowsFolders, ancestors: ancestors) }
            }
            return []
        }

        var profileNames: [String: String] = [:]
        if let local = try? Data(contentsOf: supportDir.appendingPathComponent("User Data/Local State")),
           let state = try? JSONSerialization.jsonObject(with: local) as? [String: Any],
           let info = (state["profile"] as? [String: Any])?["info_cache"] as? [String: [String: Any]] {
            for (directory, value) in info { profileNames[directory] = value["name"] as? String }
        }
        // Arc's enum payload is a dictionary: key order has no identity meaning.
        // Preserve machine identity for remote profiles even when directory names
        // happen to match. An absent/unknown profile never inherits all top apps.
        func profileKey(_ value: Any?) -> (key: String, directory: String?, isDefault: Bool) {
            guard let value = value as? [String: Any] else { return ("Arc:Default", "Default", true) }
            if value["default"] != nil { return ("Arc:Default", "Default", true) }
            if let custom = value["custom"] as? [String: Any], let payload = custom["_0"] as? [String: Any],
               let directory = payload["directoryBasename"] as? String {
                let machine = payload["machineID"] as? String ?? "local"
                return ("Arc:\(machine):\(directory)", directory, false)
            }
            let data = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data()
            return ("Arc:unknown:" + data.base64EncodedString(), nil, false)
        }
        @discardableResult func ensureProfile(_ value: Any?) -> String {
            let info = profileKey(value)
            if !plan.profiles.contains(where: { $0.sourceKey == info.key }) {
                plan.profiles.append(ImportedProfile(sourceKey: info.key,
                    // Arc's default identity is displayed as “Default” even
                    // when Chromium's Local State names it “Your Arc”.
                    name: info.isDefault ? "Default" : (info.directory.flatMap { profileNames[$0] } ?? info.directory ?? "Imported Profile"),
                    directory: info.directory, isDefault: info.isDefault))
            }
            return info.key
        }
        // Top apps are imported exactly once into their owning profile.
        for (_, it) in items.sorted(by: { $0.key < $1.key }) {
            guard let d = it["data"] as? [String: Any], let c = d["itemContainer"] as? [String: Any],
                  let type = c["containerType"] as? [String: Any], let top = type["topApps"] as? [String: Any] else { continue }
            let key = ensureProfile(top["_0"])
            let index = plan.profiles.firstIndex { $0.sourceKey == key }!
            plan.profiles[index].favorites += (it["childrenIds"] as? [String] ?? []).flatMap { convert($0) }
        }

        for (sid, space) in pairs(main["spaces"]) {
            let title = space["title"] as? String ?? "Space"
            spaceTitleByID[sid] = title
            var emoji = ""
            if let info = space["customInfo"] as? [String: Any], let icon = info["iconType"] as? [String: Any] {
                if let e = icon["emoji_v2"] as? String { emoji = e }
                else if let code = icon["emoji"] as? Int, let scalar = UnicodeScalar(code) { emoji = String(Character(scalar)) }
            }
            var pinnedID: String?, todayID: String?
            if let ids = space["containerIDs"] as? [Any] {
                var i = 0
                while i + 1 < ids.count {
                    if let k = ids[i] as? String, let v = ids[i + 1] as? String {
                        if k == "pinned" { pinnedID = v } else if k == "unpinned" { todayID = v }
                    }
                    i += 2
                }
            }
            var sp = ImportedSpace(title: title, emoji: emoji, theme: theme(from: space))
            sp.customIcon = SidebarCustomIcon.fromArc(space["customInfo"] as? [String: Any])
            sp.profileKey = ensureProfile(space["profile"])
            sp.sourceKey = "Arc:space:" + sid
            if let p = pinnedID, let c = items[p] { sp.pinned = (c["childrenIds"] as? [String] ?? []).flatMap { convert($0) } }
            if let t = todayID, let c = items[t] { sp.today = (c["childrenIds"] as? [String] ?? []).flatMap { convert($0, allowsFolders: false) } }
            plan.spaces.append(sp)
        }

        // Archive
        if let adata = try? Data(contentsOf: supportDir.appendingPathComponent("StorableArchiveItems.json")),
           let aroot = try? JSONSerialization.jsonObject(with: adata) as? [String: Any],
           let aitems = aroot["items"] as? [Any] {
            for case let e as [String: Any] in aitems {
                guard let si = e["sidebarItem"] as? [String: Any], let d = si["data"] as? [String: Any],
                      let tab = d["tab"] as? [String: Any], let u = tab["savedURL"] as? String, !u.isEmpty else { continue }
                let reason = (e["reason"] as? String) == "auto" ? ArchiveReason.auto : .manual
                let source = e["source"] as? [String: Any]
                let sourceSpace = (source?["space"] as? [String: Any])?["_0"] as? String
                plan.archive.append(ImportedArchiveEntry(customTitle: si["title"] as? String, pageTitle: tab["savedTitle"] as? String ?? "",
                    url: u, archivedAt: refDate(e["archivedAt"]), reason: reason,
                    spaceTitle: sourceSpace.flatMap { spaceTitleByID[$0] },
                    sourceSpaceKey: sourceSpace.map { "Arc:space:" + $0 },
                    fromLittleWindow: source?["littleArc"] == nil ? nil : true))
            }
            plan.archive.sort { $0.archivedAt > $1.archivedAt }
            if plan.archive.count > 1500 { plan.archive.removeLast(plan.archive.count - 1500) }
        }

        // Settings
        if let wdata = try? Data(contentsOf: supportDir.appendingPathComponent("StorableWindows.json")),
           let wroot = try? JSONSerialization.jsonObject(with: wdata) as? [String: Any] {
            if let prefs = wroot["sidebarViewPreferences"] as? [String: Any], let w = prefs["sidebarWidth"] as? Double {
                plan.settings.sidebarWidth = w
            }
        }
        if let threshold = UserDefaults(suiteName: "company.thebrowser.Browser")?.string(forKey: "autoArchiveTimeThreshold") {
            plan.settings.autoArchive = AutoArchiveThreshold(rawValue: threshold)
        }
        plan.settings.showToolbar = showsToolbar
        if let defaults = UserDefaults(suiteName: "company.thebrowser.Browser") {
            plan.settings.toolbarShowFullURLsEnabled = defaults.object(forKey: "toolbarShowFullURLsEnabledPreference") as? Bool
            plan.settings.applicationAppearance = ImportedApplicationAppearance(name: defaults.string(forKey: "appearance"))
            plan.settings.favoritesGuideDismissedProfileKeys = favoritesGuideProfileKeys(
                directories: defaults.stringArray(forKey: "topAppsEmptyStateDismissedForProfiles") ?? [],
                initialDismissed: defaults.bool(forKey: "topAppsEmptyStateDismissed"),
                machineID: defaults.string(forKey: "machineID"))
            plan.settings.devModeReloadState = defaults.string(forKey: "devModeReloadState").flatMap(DeveloperReloadMode.init(rawValue:))
            plan.settings.pictureInPicturePosition = defaults.data(forKey: "LastPiPPosition")
            if let disabled = defaults.object(forKey: "autoPipGloballyDisabled") as? Bool {
                plan.settings.autoPictureInPicture = !disabled
            }
            plan.settings.optionCommandClickLittleArcEntryPointEnabled = defaults.object(forKey: "optionCommandClickLittleArcEntryPointEnabled") as? Bool
            plan.settings.modalEnabled = defaults.object(forKey: "modalEnabled") as? Bool
            plan.settings.disableShiftClickToOpenLinksInModal = defaults.object(forKey: "disableShiftClickToOpenLinksInModal") as? Bool
            plan.settings.dragToCaptureDisabled = defaults.object(forKey: "dragToCaptureDisabled") as? Bool
            if let values = defaults.dictionary(forKey: "domainToProfilePreferences") {
                plan.settings.domainToProfileDirectoryPreferences = values.compactMapValues { $0 as? String }
            }
        }
        if let ldata = try? Data(contentsOf: supportDir.appendingPathComponent("StorableLinkRouting.json")),
           let lroot = try? JSONSerialization.jsonObject(with: ldata) as? [String: Any] {
            let destination = linkDestination(lroot["defaultDestination"], profileSourceKey: ensureProfile)
            let routes = (lroot["rules"] as? [[String: Any]] ?? []).compactMap { linkRoute($0, profileSourceKey: ensureProfile) }
            plan.settings.defaultLinkDestination = destination
            plan.settings.linkRoutes = routes
            plan.settings.hasLinkRoutingDocument = true
        }
        return plan
    }

    /// Every native source component participates in the rule's AND predicate.
    /// `componentType.urlMatch` is
    /// `{_0: {contains: {}} | {matches: {}}, _1: text}`.
    private static func linkRoute(_ rule: [String: Any], profileSourceKey: (Any?) -> String) -> ImportedLinkRoute? {
        guard let dest = linkDestination(rule["destination"], profileSourceKey: profileSourceKey),
              let source = rule["sourceComponents"] as? [[String: Any]] else { return nil }
        var components: [LinkRouteComponent] = []
        for component in source {
            guard let type = component["componentType"] as? [String: Any],
                  let urlMatch = type["urlMatch"] as? [String: Any],
                  let text = urlMatch["_1"] as? String,
                  let style = urlMatch["_0"] as? [String: Any],
                  style["matches"] != nil || style["contains"] != nil else { return nil }
            components.append(LinkRouteComponent(match: style["matches"] != nil ? .equals : .contains,
                text: text, sourceID: component["id"] as? String))
        }
        return ImportedLinkRoute(sourceID: rule["id"] as? String, sourceComponents: components, destination: dest)
    }

    /// LinkDestination's outer kind and nested ProfileDestination are separate
    /// enums. In particular a Profile is not a Space with the same display name.
    private static func linkDestination(_ value: Any?, profileSourceKey: (Any?) -> String) -> ImportedLinkDestination? {
        guard let d = value as? [String: Any] else { return nil }
        let little = d["littleArc"] != nil
        guard let outer = (little ? d["littleArc"] : d["space"]) as? [String: Any],
              let destination = outer["_0"] as? [String: Any] else { return nil }
        if destination["mostRecent"] != nil { return little ? .littleWindow : .mostRecentSpace }
        if let space = destination["space"] as? [String: Any], let id = space["_0"] as? String {
            return little ? .littleWindowInSpace(sourceID: id) : .space(sourceID: id)
        }
        if let profile = destination["profile"] as? [String: Any], let payload = profile["_0"] {
            let key = profileSourceKey(payload)
            return little ? .littleWindowInProfile(sourceKey: key) : .profile(sourceKey: key)
        }
        return nil
    }

    /// Arc caches sidebar favicons as 32x32 PNGs named md5(item id).
    static func faviconFile(forItemID id: String, supportDir: URL = ArcImporter.supportDir) -> String? {
        let digest = Insecure.MD5.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        let path = supportDir.appendingPathComponent("SidebarItemsFaviconCache/\(digest)").path
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    /// Add only the palette omitted by older imports. Exact theme equality
    /// prevents replacing a Space theme the user has subsequently edited.
    static func sidebarColorUpgrades(for spaces: [Space], supportDir: URL = ArcImporter.supportDir) -> [UUID: SidebarThemeColors] {
        guard spaces.contains(where: { $0.theme.sidebarColors == nil }),
              let data = try? Data(contentsOf: supportDir.appendingPathComponent("StorableSidebar.json")),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sidebar = root["sidebar"] as? [String: Any],
              let containers = sidebar["containers"] as? [[String: Any]],
              let main = containers.first(where: { $0["spaces"] != nil }) else { return [:] }
        let candidates = Dictionary(pairs(main["spaces"]).compactMap { id, value -> (String, SpaceTheme)? in
            theme(from: value).map { ("Arc:space:" + id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        var updates: [UUID: SidebarThemeColors] = [:]
        for space in spaces where space.theme.sidebarColors == nil {
            guard let key = space.sourceKey, var candidate = candidates[key] else { continue }
            let colors = candidate.sidebarColors
            candidate.sidebarColors = nil
            if candidate == space.theme, let colors { updates[space.id] = colors }
        }
        return updates
    }

    /// Arc's blendedGradient → SpaceTheme. Prefers the dark variant when one exists.
    private static func theme(from space: [String: Any]) -> SpaceTheme? {
        // Arc's absent CustomInfo.windowTheme is the appearance-based default,
        // also used by a new Space's empty style editor.
        guard let info = space["customInfo"] as? [String: Any], info["windowTheme"] != nil,
              !(info["windowTheme"] is NSNull) else { return SpaceCreationDefaults.theme() }
        guard let wt = info["windowTheme"] as? [String: Any],
              let bg = wt["background"] as? [String: Any] else { return nil }
        var variant: [String: Any]?
        var appearance = "auto"
        func contentAppearance(_ background: [String: Any]?) -> ThemeContentAppearance? {
            (background?["contentOverBackgroundAppearance"] as? String).flatMap(ThemeContentAppearance.init(rawValue:))
        }
        let backgroundContentAppearance: ThemeAppearanceConfiguration
        if let ab = bg["appearanceBased"] as? [String: Any] {
            let light = ab["light"] as? [String: Any]
            let dark = ab["dark"] as? [String: Any]
            variant = dark ?? light
            backgroundContentAppearance = .appearanceBased(light: contentAppearance(light), dark: contentAppearance(dark))
            appearance = ab["dark"] != nil ? "dark" : "light"
        } else if let single = bg["single"] as? [String: Any] {
            variant = single["_0"] as? [String: Any]
            backgroundContentAppearance = .single(contentAppearance(variant))
        } else { return nil }
        guard let v = variant else { return nil }
        if let a = v["contentOverBackgroundAppearance"] as? String { appearance = a }
        let vibrant = v["isVibrant"] as? Bool ?? false
        guard let style = v["style"] as? [String: Any], let color = style["color"] as? [String: Any],
              let c0 = color["_0"] as? [String: Any] else { return nil }
        var g: [String: Any]
        let backgroundStyle: ThemeBackgroundStyle
        if let gradient = c0["blendedGradient"] as? [String: Any], let payload = gradient["_0"] as? [String: Any] {
            g = payload
            backgroundStyle = .blendedGradient
        } else if let single = c0["blendedSingleColor"] as? [String: Any],
                  let payload = single["_0"] as? [String: Any], let baseColor = payload["color"] as? [String: Any] {
            g = payload
            g["baseColors"] = [baseColor, baseColor]
            backgroundStyle = .blendedSingleColor
        } else if let basic = c0["basicColor"] as? [String: Any],
                  let payload = basic["_0"] as? [String: Any], let baseColor = payload["color"] as? [String: Any] {
            g = payload
            g["baseColors"] = [baseColor]
            backgroundStyle = .basicColor
        } else { return nil }
        guard let base = g["baseColors"] as? [[String: Any]], !base.isEmpty else { return nil }
        let overlays = g["overlayColors"] as? [[String: Any]] ?? []
        func comp(_ c: [String: Any], _ k: String) -> Double { max(0, min(1, c[k] as? Double ?? 0)) }
        // Keep both source layers and their colour spaces. Flattening these into
        // two vertical RGB stops discarded the wheel's third colour and diagonal.
        func rgba(_ raw: [String: Any]) -> SidebarThemeColors.RGBA? {
            guard let data = try? JSONSerialization.data(withJSONObject: raw) else { return nil }
            return try? JSONDecoder().decode(SidebarThemeColors.RGBA.self, from: data)
        }
        func hex(_ raw: [String: Any]) -> String {
            let sourceSpace: NSColorSpace = raw["colorSpace"] as? String == "displayP3" ? .displayP3 : .extendedSRGB
            let components = ["red","green","blue"].map { raw[$0] as? Double ?? 0 } + [raw["alpha"] as? Double ?? 1]
            let c = NSColor(colorSpace: sourceSpace, components: components.map { CGFloat($0) }, count: 4).usingColorSpace(.sRGB) ?? NSColor.gray
            return String(format: "#%02X%02X%02X", Int((min(1,max(0,c.redComponent))*255).rounded()),
                Int((min(1,max(0,c.greenComponent))*255).rounded()), Int((min(1,max(0,c.blueComponent))*255).rounded()))
        }
        let mods = g["modifiers"] as? [String: Any]
        let accent = hex(base[0])
        var result = SpaceTheme(colors: base.map(hex) + overlays.filter { comp($0,"alpha") > 0 }.map(hex),
            intensity: mods?["intensityFactor"] as? Double ?? 0.5,
            noise: mods?["noiseFactor"] as? Double ?? 0.15,
            appearance: appearance, vibrant: vibrant, accent: accent)
        result.translucencyStyle = g["translucencyStyle"] as? String
        result.gradientSource = ThemeGradientSource(base: base.compactMap(rgba), overlay: overlays.compactMap(rgba))
        result.backgroundStyle = backgroundStyle
        result.backgroundContentAppearance = backgroundContentAppearance
        if let semantic = wt["semanticColorPalette"] as? [String: Any],
           let appearances = semantic["appearanceBased"],
           let data = try? JSONSerialization.data(withJSONObject: appearances) {
            result.sidebarColors = try? JSONDecoder().decode(SidebarThemeColors.self, from: data)
        }
        // Preserve the source editor state separately from the rendering layers. Otherwise a single-color theme reopens as two colors, and a
        // third overlay color / analogous wheel is lost when opening the editor.
        let r = comp(base[0], "red"), green = comp(base[0], "green"), b = comp(base[0], "blue")
        let largest = max(r, green, b), smallest = min(r, green, b)
        let lightness = (largest + smallest) / 2
        let delta = largest - smallest
        let saturation = delta > 0.000001 ? delta / (1 - abs(2 * lightness - 1)) : 0
        let count = c0["blendedSingleColor"] != nil ? 1 : min(3, base.count + overlays.filter { comp($0, "alpha") > 0 }.count)
        let wheelObject = g["wheel"] as? [String: Any]
        let wheel = (g["wheel"] as? String) ?? (wheelObject?["analogous"] != nil ? "analogous" : "complimentary")
        let appearanceObject = wt["windowAppearance"] as? [String: Any]
        let forcedAppearance = (appearanceObject?["single"] as? [String: Any])?["_0"] as? String
        if let forcedAppearance {
            result.windowAppearance = .single(ThemeContentAppearance(rawValue: forcedAppearance))
        } else if let variants = appearanceObject?["appearanceBased"] as? [String: Any] {
            result.windowAppearance = .appearanceBased(
                light: (variants["light"] as? String).flatMap(ThemeContentAppearance.init(rawValue:)),
                dark: (variants["dark"] as? String).flatMap(ThemeContentAppearance.init(rawValue:)))
        }
        result.editor = ThemeColorEditorState(primaryColor: accent, numberOfColors: count, wheel: wheel,
            lightnessLower: max(0.01, lightness - 0.25), lightnessUpper: min(0.97, lightness + 0.25),
            saturation: saturation)
        result.noiseStyle = mods?["overlay"] as? String ?? "grain"
        return result
    }
}

// MARK: - Dia

enum DiaImporter {
    static let supportDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Dia", isDirectory: true)

    static var isAvailable: Bool { FileManager.default.fileExists(atPath: supportDir.appendingPathComponent("StorableProfileContainers.json").path) }

    static func plan() throws -> ImportPlan {
        guard isAvailable else { throw ImportError.notFound("Dia") }
        var plan = ImportPlan(source: "Dia")

        // Open tabs and the favorites container.
        if let data = try? Data(contentsOf: supportDir.appendingPathComponent("StorableProfileContainers.json")),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let containers = root["containers"] as? [[String: Any]] {
            var openTabs: [ImportedItem] = []
            for c in containers {
                let idInfo = c["id"] as? [String: Any]
                let kind = idInfo?["container"] as? [String: Any]
                let isFavorites = kind?["favorites"] != nil
                for tab in c["tabs"] as? [[String: Any]] ?? [] {
                    guard let contents = tab["contents"] as? [[String: Any]] else { continue }
                    for content in contents {
                        guard let variant = content["variant"] as? [String: Any], let web = variant["webContent"] as? [String: Any],
                              let w = web["_0"] as? [String: Any], let url = w["url"] as? String else { continue }
                        let item = ImportedItem(pageTitle: w["title"] as? String ?? "", url: url, createdAt: refDate(tab["creationDate"]))
                        if isFavorites { plan.favorites.append(item) } else { openTabs.append(item) }
                    }
                }
            }
            if !openTabs.isEmpty { plan.spaces.append(ImportedSpace(title: "Dia", emoji: "🌀", theme: nil, today: openTabs)) }
        }

        // Bookmarks: Dia keeps imported Arc spaces as folders on the bookmarks bar.
        let profiles = (try? FileManager.default.contentsOfDirectory(atPath: supportDir.appendingPathComponent("User Data").path)) ?? []
        for prof in profiles where prof == "Default" || prof.hasPrefix("Profile ") {
            let bm = supportDir.appendingPathComponent("User Data/\(prof)/Bookmarks")
            guard let data = try? Data(contentsOf: bm), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let roots = root["roots"] as? [String: Any], let bar = roots["bookmark_bar"] as? [String: Any] else { continue }
            func convert(_ node: [String: Any]) -> ImportedItem? {
                let name = node["name"] as? String ?? ""
                if node["type"] as? String == "url", let u = node["url"] as? String {
                    return ImportedItem(customTitle: name.isEmpty ? nil : name, pageTitle: name, url: u)
                }
                if node["type"] as? String == "folder" {
                    let kids = (node["children"] as? [[String: Any]] ?? []).compactMap(convert)
                    return ImportedItem(customTitle: name, pageTitle: name, url: nil, isFolder: true, children: kids)
                }
                return nil
            }
            for child in bar["children"] as? [[String: Any]] ?? [] {
                guard let item = convert(child) else { continue }
                if item.isFolder {
                    if item.pageTitle.lowercased() == "favorites" { plan.favorites.append(contentsOf: item.children.filter { !$0.isFolder }) }
                    else if !item.children.isEmpty {
                        if let i = plan.spaces.firstIndex(where: { $0.title == item.pageTitle }) { plan.spaces[i].pinned.append(contentsOf: item.children) }
                        else { plan.spaces.append(ImportedSpace(title: item.pageTitle, emoji: "📁", theme: nil, pinned: item.children)) }
                    }
                } else {
                    plan.favorites.append(item)
                }
            }
            if let other = roots["other"] as? [String: Any], let kids = (other["children"] as? [[String: Any]])?.compactMap(convert), !kids.isEmpty {
                plan.spaces.append(ImportedSpace(title: "Other Bookmarks", emoji: "🔖", theme: nil, pinned: kids))
            }
        }

        // Auto-archive store (best effort; shape varies between Dia versions).
        if let data = try? Data(contentsOf: supportDir.appendingPathComponent("StorableAutoArchive.json")),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let containers = root["containers"] as? [[String: Any]] {
            for c in containers {
                for t in c["archivedTabs"] as? [[String: Any]] ?? [] {
                    if let (url, title) = firstURL(in: t) {
                        plan.archive.append(ImportedArchiveEntry(customTitle: nil, pageTitle: title, url: url,
                                                                 archivedAt: refDate(t["archivedAt"] ?? t["archiveDate"] ?? t["date"]), reason: .auto, spaceTitle: "Dia"))
                    }
                }
            }
        }
        return plan
    }

    private static func firstURL(in obj: Any) -> (String, String)? {
        if let d = obj as? [String: Any] {
            if let u = d["url"] as? String, u.hasPrefix("http") { return (u, d["title"] as? String ?? "") }
            for v in d.values { if let r = firstURL(in: v) { return r } }
        } else if let a = obj as? [Any] {
            for v in a { if let r = firstURL(in: v) { return r } }
        }
        return nil
    }
}

// MARK: - Applying

extension SidebarStore {
    struct ImportResult {
        var spaces = 0; var tabs = 0; var folders = 0; var archived = 0
        /// Crack-specific: source Spaces left alone because their Space is archived.
        var skippedArchivedSpaces = 0
        /// Both canonical profile keys and unambiguous browser:directory keys.
        var profileIDs: [String: UUID] = [:]
        var itemIDs: [String: UUID] = [:]
    }

    /// Merge a plan into the sidebar. Reuse pre-existing direct children by
    /// occurrence, so fresh imports retain repeated URLs and same-name folders.
    @discardableResult
    func apply(_ plan: ImportPlan, includeArchive: Bool, includeSettings: Bool) -> ImportResult {
        withDeferredSidebarPersistence {
            applyImportPlan(plan, includeArchive: includeArchive, includeSettings: includeSettings)
        }
    }

    private func applyImportPlan(_ plan: ImportPlan, includeArchive: Bool, includeSettings: Bool) -> ImportResult {
        var result = ImportResult()
        var importedLineage: [(id: UUID, referrer: String?, activeBefore: String?)] = []

        // Favicons first, for every item (also ones skipped as duplicates).
        func copyFavicons(_ items: [ImportedItem]) {
            for it in items {
                if it.isFolder { copyFavicons(it.children); continue }
                guard let src = it.faviconPath, let url = it.url, let key = FaviconCache.key(for: url) else { continue }
                let dst = AppPaths.favicons.appendingPathComponent(FaviconCache.fileName(key))
                if !FileManager.default.fileExists(atPath: dst.path) {
                    try? FileManager.default.copyItem(atPath: src, toPath: dst.path)
                }
            }
        }
        copyFavicons(plan.favorites)
        for profile in plan.profiles { copyFavicons(profile.favorites) }
        for sp in plan.spaces { copyFavicons(sp.favorites); copyFavicons(sp.pinned); copyFavicons(sp.today) }

        func insert(_ importedItems: [ImportedItem], into parent: UUID, pinned: Bool) {
            // Snapshot before insertion: newly imported siblings must never
            // consume one another merely because their names/URLs are equal.
            var reusable = children(of: parent)
            func takeExisting(_ matches: (SidebarItem) -> Bool) -> SidebarItem? {
                guard let index = reusable.firstIndex(where: matches) else { return nil }
                return reusable.remove(at: index)
            }
            func flattenFolders(_ values: [ImportedItem]) -> [ImportedItem] {
                values.flatMap { $0.isFolder ? flattenFolders($0.children) : [$0] }
            }
            // All import sources obey Today's invariant, not only Arc plans.
            let items = pinned ? importedItems : flattenFolders(importedItems)
            for it in items {
                if it.isFolder {
                    let name = it.customTitle ?? it.pageTitle
                    // Re-importing must not duplicate folders: reuse one with the same name.
                    let folder: SidebarItem
                    if let existing = takeExisting({ $0.isFolder && ($0.title ?? "") == name }) {
                        folder = existing
                    } else {
                        folder = createFolder(named: name, in: parent)
                        setExpanded(folder.id, false)
                        result.folders += 1
                    }
                    if let icon = it.customIcon { setFolderCustomIcon(icon, for: folder.id) }
                    insert(it.children, into: folder.id, pinned: pinned)
                } else if let url = it.url,
                          let existing = takeExisting({ $0.isTab && ($0.tab?.url == url || $0.tab?.savedURL == url) }) {
                    if let icon = it.customIcon { setTabCustomIcon(icon, for: existing.id) }
                    setNativeLiveItemIDPresence(it.nativeHasLiveItemID, for: existing.id)
                    if let sourceID = it.sourceID {
                        result.itemIDs[sourceID] = existing.id
                        importedLineage.append((existing.id, it.referrerSourceID, it.activeTabBeforeCreationSourceID))
                    }
                } else if let url = it.url {
                    var tab = SidebarItem.tab(url, title: it.pageTitle, parent: parent)
                    tab.title = it.customTitle
                    tab.customIcon = it.customIcon
                    tab.createdAt = it.createdAt
                    if var t = tab.tab {
                        t.timeLastActiveAt = it.lastActiveAt ?? Date()
                        t.nativeHasLiveItemID = it.nativeHasLiveItemID
                        // Arc caches the saved image by sidebar item ID, so
                        // two pins on one host can retain different images.
                        // Keep the source image as an immutable page value;
                        // the host fallback above serves only uncached pages.
                        if let source = it.faviconPath {
                            let key = "site-" + UUID().uuidString.lowercased()
                            let destination = AppPaths.favicons.appendingPathComponent(FaviconCache.fileName(key))
                            if (try? FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: destination)) != nil {
                                t.faviconKey = key
                                t.pinnedFaviconKey = key
                            }
                        }
                        tab.data = .tab(t)
                    }
                    insertItem(tab, into: parent, at: nil)
                    if let sourceID = it.sourceID {
                        result.itemIDs[sourceID] = tab.id
                        importedLineage.append((tab.id, it.referrerSourceID, it.activeTabBeforeCreationSourceID))
                    }
                    result.tabs += 1
                }
            }
        }

        for imported in plan.profiles {
            var p: BrowserProfile
            if let existing = orderedProfiles.first(where: { $0.sourceKey == imported.sourceKey }) {
                p = existing
            } else if imported.isDefault, let existing = profile(BrowserProfile.defaultID), existing.sourceKey == nil {
                p = existing; p.sourceKey = imported.sourceKey; p.name = imported.name; updateProfile(p)
            } else {
                p = createProfile(name: imported.name, sourceKey: imported.sourceKey)
            }
            result.profileIDs[imported.sourceKey] = p.id
            if let dir = imported.directory,
               plan.profiles.filter({ $0.directory == dir }).count == 1 {
                result.profileIDs[plan.source + ":" + dir] = p.id
            }
            insert(imported.favorites, into: p.favoritesContainerID, pinned: true)
        }

        let current = focusedSpace.favoritesContainerID
        insert(plan.favorites, into: current, pinned: true)

        var importedSpaceIDs: [String: UUID] = [:]
        // Crack-specific: a Space the user archived stays archived. Importing
        // its source again would bring it back as a second, live copy.
        let archivedSourceKeys = Set(archivedSpaces.compactMap(\.space.sourceKey))
        for sp in plan.spaces {
            if let key = sp.sourceKey, archivedSourceKeys.contains(key) { result.skippedArchivedSpaces += 1; continue }
            let pid = sp.profileKey.flatMap { result.profileIDs[$0] } ?? focusedProfileID
            let space: Space
            // Source identity survives renamed spaces and duplicate display names.
            // A title-only legacy match is safe only if its profile also matches.
            if var existing = orderedSpaces.first(where: {
                if let key = sp.sourceKey { return $0.sourceKey == key || ($0.sourceKey == nil && $0.profileID == pid && $0.title.caseInsensitiveCompare(sp.title) == .orderedSame) }
                return $0.profileID == pid && $0.title.caseInsensitiveCompare(sp.title) == .orderedSame
            }) {
                if let t = sp.theme { existing.theme = t }
                existing.profileID = pid; existing.sourceKey = sp.sourceKey
                existing.customIcon = sp.customIcon; existing.emoji = sp.emoji
                updateSpace(existing)
                space = self.space(existing.id)!
            } else {
                var created = createSpace(title: sp.title, emoji: sp.emoji, theme: sp.theme, focus: false, profileID: pid)
                created.sourceKey = sp.sourceKey; created.customIcon = sp.customIcon; updateSpace(created)
                space = created; result.spaces += 1
            }
            importedSpaceIDs[sp.title] = space.id
            insert(sp.favorites, into: space.favoritesContainerID, pinned: true)
            insert(sp.pinned, into: space.pinnedContainerID, pinned: true)
            insert(sp.today, into: space.todayContainerID, pinned: false)
        }

        // Resolve after every Space/Profile has been inserted: saved links
        // can point forward in the import or across Space boundaries. A
        // missing source keeps its UUID as a dangling identity, like Arc.
        func mappedSourceID(_ value: String?) -> UUID? {
            value.flatMap { result.itemIDs[$0] ?? UUID(uuidString: $0) }
        }
        for lineage in importedLineage {
            setTabCreationLineage(lineage.id, referrerID: mappedSourceID(lineage.referrer),
                                  activeTabBeforeCreationID: mappedSourceID(lineage.activeBefore))
        }

        if includeArchive {
            let known = Set(archive.compactMap { $0.item.tab?.url })
            for e in plan.archive where !known.contains(e.url) {
                var item = SidebarItem.tab(e.url, title: e.pageTitle, parent: nil)
                item.title = e.customTitle
                let sid = if let sourceKey = e.sourceSpaceKey {
                    orderedSpaces.first { $0.sourceKey == sourceKey }?.id
                } else {
                    e.spaceTitle.flatMap { importedSpaceIDs[$0] } ?? orderedSpaces.first { $0.title == e.spaceTitle }?.id
                }
                appendArchived(ArchivedItem(archivedAt: e.archivedAt, reason: e.reason, sourceSpaceID: sid,
                                            item: item, fromLittleWindow: e.fromLittleWindow))
                result.archived += 1
            }
        }

        if includeSettings {
            let dismissedFavoritesProfiles = Set(plan.settings.favoritesGuideDismissedProfileKeys.compactMap { key in
                result.profileIDs[key] ?? (key == "Arc:Default" ? BrowserProfile.defaultID : nil)
            })
            if !dismissedFavoritesProfiles.isSubset(of: settings.favoritesGuideDismissedProfileIDs) {
                settings.favoritesGuideDismissedProfileIDs.formUnion(dismissedFavoritesProfiles)
            }
            if let appearance = plan.settings.applicationAppearance {
                settings.applicationAppearance = appearance.name
            }
            if let position = plan.settings.pictureInPicturePosition {
                settings.pictureInPicturePosition = position
            }
            if let enabled = plan.settings.autoPictureInPicture { settings.autoPictureInPicture = enabled }
            if let a = plan.settings.autoArchive { settings.autoArchive = a }
            if let w = plan.settings.sidebarWidth { prefs.sidebarWidth = min(max(w, 220), 520) }
            if let t = plan.settings.showToolbar { settings.showToolbar = t }
            if let enabled = plan.settings.toolbarShowFullURLsEnabled { settings.toolbarShowFullURLsEnabled = enabled }
            if let value = plan.settings.optionCommandClickLittleArcEntryPointEnabled {
                settings.optionCommandClickLittleArcEntryPointEnabled = value
            }
            if let value = plan.settings.modalEnabled { settings.modalEnabled = value }
            if let value = plan.settings.dragToCaptureDisabled { settings.dragToCaptureDisabled = value }
            if let value = plan.settings.disableShiftClickToOpenLinksInModal {
                settings.disableShiftClickToOpenLinksInModal = value
            }
            if let hosts = plan.settings.developerHosts { settings.developerHosts = hosts }
            if let hosts = plan.settings.developerDisabledDefaultHosts { settings.developerDisabledDefaultHosts = hosts }
            if let mode = plan.settings.devModeReloadState { settings.devModeReloadState = mode }
            // Map only exact source identities. Deleted native Spaces retain a
            // dangling UUID instead of being redirected to a same-named Space.
            func spaceID(_ source: String) -> UUID? {
                orderedSpaces.first { $0.sourceKey == "Arc:space:" + source }?.id ?? UUID(uuidString: source)
            }
            func destination(_ d: ImportedLinkDestination) -> LinkDestination? {
                switch d {
                case .mostRecentSpace: return .mostRecentSpace
                case .littleWindow: return .littleWindow
                case .space(let source): return spaceID(source).map { .space($0) }
                case .profile(let key): return result.profileIDs[key].map { .profile($0) }
                case .littleWindowInSpace(let source): return spaceID(source).map { .littleWindowInSpace($0) }
                case .littleWindowInProfile(let key): return result.profileIDs[key].map { .littleWindowInProfile($0) }
                }
            }
            if let d = plan.settings.defaultLinkDestination.flatMap(destination) { settings.defaultLinkDestination = d }
            if plan.settings.hasLinkRoutingDocument {
                settings.linkRoutes = plan.settings.linkRoutes.compactMap { rule in
                    destination(rule.destination).map {
                        LinkRoute(id: rule.sourceID.flatMap(UUID.init(uuidString:)) ?? UUID(), sourceID: rule.sourceID,
                            sourceComponents: rule.sourceComponents, destination: $0)
                    }
                }
            }
            if let values = plan.settings.domainToProfileDirectoryPreferences {
                settings.domainToProfilePreferences = values.compactMapValues { directory in
                    guard let profile = plan.profiles.first(where: { ($0.isDefault ? "Default" : $0.directory) == directory }) else { return nil }
                    return result.profileIDs[profile.sourceKey]
                }
            }
        }
        touchAfterImport()
        return result
    }
}

extension ArcImporter {
    struct SidebarIconUpgrade { let spaceID: UUID; let icon: SidebarCustomIcon? }
    /// Repairs only the unmistakable placeholder written by older Crack imports.
    /// A renamed Space is matched by source ID; any user-picked icon is kept.
    static func sidebarIconUpgrades(for spaces: [Space], supportDir: URL = supportDir) -> [SidebarIconUpgrade] {
        let candidates = spaces.filter { $0.customIcon == nil && $0.emoji == "🗂️" && $0.sourceKey?.hasPrefix("Arc:space:") == true }
        guard !candidates.isEmpty,
              let data = try? Data(contentsOf: supportDir.appendingPathComponent("StorableSidebar.json")),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sidebar = root["sidebar"] as? [String: Any],
              let containers = sidebar["containers"] as? [[String: Any]],
              let main = containers.first(where: { $0["spaces"] != nil }) else { return [] }
        let original = Dictionary(pairs(main["spaces"]), uniquingKeysWith: { _, b in b })
        return candidates.compactMap { space in
            guard let key = space.sourceKey, let source = original[String(key.dropFirst("Arc:space:".count))] else { return nil }
            return SidebarIconUpgrade(spaceID: space.id, icon: SidebarCustomIcon.fromArc(source["customInfo"] as? [String: Any]))
        }
    }
}
