import Foundation

// Crack's sidebar model. Shape follows what Arc persists in StorableSidebar.json:
// spaces own pinned and today lists, while profiles own shared favorites and
// browsing identity. Tabs/folders are items in a tree keyed by id with explicit
// child ordering.

typealias ItemID = UUID

enum SidebarTabCloseAction: Equatable {
    case closeAndKeepPinned
    case archive
}

enum ContainerKind: Codable, Equatable, Hashable {
    case favorites(spaceID: UUID)
    case pinned(spaceID: UUID)
    case today(spaceID: UUID)

    var spaceID: UUID {
        switch self {
        case .favorites(let id), .pinned(let id), .today(let id): return id
        }
    }

    /// Legacy favorites payload spelling retained on disk. For version 2
    /// favorites containers, this UUID identifies the owning profile.
    static let sharedFavoritesSpaceID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    private enum CodingKeys: String, CodingKey { case favorites, pinned, today }
    private enum SpaceKeys: String, CodingKey { case spaceID }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let key = c.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "No container kind"))
        }
        let s = try c.nestedContainer(keyedBy: SpaceKeys.self, forKey: key)
        switch key {
        case .favorites: self = .favorites(spaceID: try s.decodeIfPresent(UUID.self, forKey: .spaceID) ?? Self.sharedFavoritesSpaceID)
        case .pinned: self = .pinned(spaceID: try s.decode(UUID.self, forKey: .spaceID))
        case .today: self = .today(spaceID: try s.decode(UUID.self, forKey: .spaceID))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let key: CodingKeys
        switch self {
        case .favorites: key = .favorites
        case .pinned: key = .pinned
        case .today: key = .today
        }
        var s = c.nestedContainer(keyedBy: SpaceKeys.self, forKey: key)
        try s.encode(spaceID, forKey: .spaceID)
    }
}

/// Values captured from an existing page, never an unloaded sidebar record.
/// Arc's replace writer accepts an optional live title/image and requires URL.
struct PinnedPageSnapshot: Equatable {
    let url: String
    let title: String?
    let faviconKey: String?

    init?(url: String?, title: String?, faviconKey: String?) {
        guard let url, !url.isEmpty else { return nil }
        self.url = url
        self.title = title
        self.faviconKey = faviconKey
    }
}

/// A bound WebContent's title inputs. Presence is independent of selection,
/// loading and whether the first page URL/title has arrived.
struct SidebarPageTitleSource: Equatable {
    let title: String?
    let url: String?
}

struct TabData: Codable, Equatable {
    /// Where the tab currently is. Restored on relaunch.
    var url: String
    /// The "home" of the tab. For pinned tabs this is what reset returns to;
    /// Today tabs follow their current URL; only pinned tabs have a reset target.
    var savedURL: String
    /// Last known page title.
    var savedTitle: String
    /// Title captured for the pinned reset target, independent of navigation.
    var pinnedTitle: String?
    var muted: Bool = false
    var timeLastActiveAt: Date?
    /// Arc's saved link-source identity, independent of the sidebar parent.
    var referrerID: UUID?
    var activeTabBeforeCreationID: UUID?
    /// Image of the live page; imported/uncached pages initially use a host key.
    var faviconKey: String?
    /// Immutable image captured for the saved page (Arc: savedFavicon).
    /// The live page may replace faviconKey while this pin keeps its image.
    var pinnedFaviconKey: String?
    /// FaviconCache key of an image the user picked; wins over the site's favicon.
    var customIconKey: String?
    /// Favorite tile background as "#RRGGBB". nil is the theme's tile fill.
    var tileColor: String?
    /// Presence of Arc's optional SidebarTab.liveItemID. This is a native
    /// source capability, independent of Favorites/Pinned ancestry.
    var nativeHasLiveItemID: Bool = false

    var iconKey: String? { customIconKey ?? faviconKey }
    /// A host lookup is a fallback, rather than an image owned by this page.
    var siteFaviconSnapshotKey: String? {
        faviconKey.flatMap { $0.hasPrefix("site-") ? $0 : nil }
    }

    var hasNavigatedFromSavedURL: Bool {
        !savedURL.isEmpty && Self.sidebarComparisonURL(url) != Self.sidebarComparisonURL(savedURL)
    }

    /// A pinned tab at this URL offers Back to Pinned / reset
    /// (SidebarStore.canResetPinnedTab with the tab's own current URL).
    var canResetToSavedURL: Bool { !url.isEmpty && hasNavigatedFromSavedURL }

    /// A first favicon is permitted on a same-host redirect. Once a saved favicon
    /// and back history exist, the full normalized URL must match. The current
    /// page's image is always independent of this.
    func canUpdateSavedFavicon(canGoBack: Bool, hasSavedFavicon: Bool) -> Bool {
        guard !savedURL.isEmpty else { return false }
        if canGoBack && hasSavedFavicon { return !hasNavigatedFromSavedURL }
        let current = URL(string: Self.sidebarComparisonURL(url))?.host
        let saved = URL(string: Self.sidebarComparisonURL(savedURL))?.host
        return current == saved
    }

    /// Preserve the saved page's title through loading, errors and
    /// navigation-generated address placeholders.
    func canUpdateSavedTitle(to title: String, canGoBack: Bool,
                             isLoading: Bool, navigationSucceeded: Bool?) -> Bool {
        if pinnedTitle != nil && (isLoading || navigationSucceeded != true) { return false }
        guard !title.isEmpty, !savedURL.isEmpty, !hasNavigatedFromSavedURL else { return false }
        guard let previous = pinnedTitle else { return true }
        if let url = URL(string: savedURL), let host = url.host,
           (host == "figma.com" || host.hasSuffix(".figma.com")),
           url.pathComponents.count >= 2, title == "Figma" { return false }
        if Self.isAddressTitle(title), !Self.isAddressTitle(previous), canGoBack { return false }
        return true
    }

    /// Arc's six exact address patterns. Arc lowercases the title and uses Swift
    /// Regex.wholeMatch, not a URL parser or a substring match.
    static func isAddressTitle(_ title: String) -> Bool {
        let patterns = [
            #"^(http(s)?:\/\/)?(localhost|127\.0\.0\.1)(:[0-9]{1,5})?((\?|\/|#).*)?"#,
            #"^(http(s)?:\/\/)?(([0-9]{1,3})\.){3}([0-9]{1,3})(:[0-9]{1,5})?((\?|\/|#).*)?"#,
            #"^(http(s)?:\/\/)?(([a-z0-9\-]+)\.)+[a-z]{2,}(:[0-9]{1,5})?((\?|\/|#).*)?"#,
            #"^(chrome:\/\/)(.*)"#,
            #"^(arc:\/\/)(.*)"#,
            #"^(file:\/\/)(.*)"#
        ]
        let value = title.lowercased()
        return patterns.contains { pattern in
            guard let regex = try? Regex(pattern) else { return false }
            return (try? regex.wholeMatch(in: value)) != nil
        }
    }

    /// Arc's live-title fallback applies these literal suffix/prefix transforms
    /// before lowercasing the whole value.
    static func sidebarDisplayURL(_ url: String) -> String {
        var value = url
        if value.hasSuffix("?") { value.removeLast() }
        if value.hasSuffix("/") { value.removeLast() }
        if value.hasPrefix("https://") { value.removeFirst(8) }
        else if value.hasPrefix("http://") { value.removeFirst(7) }
        if value.hasPrefix("www.") { value.removeFirst(4) }
        return value.lowercased()
    }

    /// Arc's reset-tab check compares both URLs after this normalization. These
    /// transforms are for the indicator only; neither persisted URL nor the address
    /// loaded into Chromium is rewritten.
    static func sidebarComparisonURL(_ value: String) -> String {
        guard var components = URLComponents(string: value.lowercased()) else { return value }
        if components.scheme == nil || components.scheme == "http" { components.scheme = "https" }
        if let host = components.host, host.hasPrefix("www.") { components.host = String(host.dropFirst(4)) }
        if let fragment = components.fragment, fragment.hasPrefix("!") {
            if fragment.hasSuffix("/") { components.fragment = String(fragment.dropLast()) }
        } else {
            components.fragment = nil
            if components.path.hasSuffix("/") { components.path.removeLast() }
        }
        if let query = components.queryItems {
            let filtered = query.filter { !($0.value ?? "").isEmpty && !$0.name.hasPrefix("utm_") }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        return components.url?.absoluteString ?? value
    }

    init(url: String, title: String = "") {
        self.url = url
        self.savedURL = url
        self.savedTitle = title
        self.pinnedTitle = title.isEmpty ? nil : title
        self.faviconKey = URL(string: url)?.host
        self.pinnedFaviconKey = nil
    }
}

/// Arc's SidebarSplitViewData: a split is a sidebar item whose children are
/// the pane tabs (in pane order). Widths are stored as factors per child.
struct SplitData: Codable, Equatable {
    var widthFactors: [UUID: Double] = [:]
    var orientation: SplitOrientation = .horizontal
    /// The pane that has keyboard focus (Arc: focusItemID).
    var focusTabID: UUID?
    var timeLastActiveAt: Date?

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        widthFactors = try c.decodeIfPresent([UUID: Double].self, forKey: .widthFactors) ?? [:]
        orientation = try c.decodeIfPresent(SplitOrientation.self, forKey: .orientation) ?? .horizontal
        focusTabID = try c.decodeIfPresent(UUID.self, forKey: .focusTabID)
        timeLastActiveAt = try c.decodeIfPresent(Date.self, forKey: .timeLastActiveAt)
    }
}

enum SplitOrientation: String, Codable {
    /// Panes side by side (Arc's default).
    case horizontal
    /// Panes stacked top to bottom.
    case vertical
}

/// A fixed folder glyph colour, for when the theme's own doesn't read well.
enum FolderIconStyle: String, Codable, CaseIterable {
    case white, black
}

enum ItemData: Codable, Equatable {
    case tab(TabData)
    case folder
    case container(ContainerKind)
    case split(SplitData)
}

struct SidebarItem: Identifiable, Codable, Equatable {
    var id: UUID
    var parentID: UUID?
    /// Custom title set by renaming. nil means "use the page title".
    var title: String?
    var children: [UUID]
    var isUnread: Bool
    var createdAt: Date
    var data: ItemData
    /// A folder's glyph colour; nil is Auto (it follows the theme).
    var folderIcon: FolderIconStyle? = nil
    /// Arc's SidebarIconType for tabs, folders and split rows. Tab glyphs are
    /// independent of the website favicon; folder tint remains separate.
    var customIcon: SidebarCustomIcon? = nil

    var tab: TabData? {
        if case .tab(let t) = data { return t }
        return nil
    }
    var isTab: Bool { tab != nil }
    var isFolder: Bool { if case .folder = data { return true }; return false }
    var split: SplitData? {
        if case .split(let s) = data { return s }
        return nil
    }
    var isSplit: Bool { split != nil }
    /// A tab with no page yet: Arc's empty split pane ("Search or Enter URL…").
    var isEmptyTab: Bool { tab.map { $0.url.isEmpty || $0.url == "about:blank" } ?? false }
    var container: ContainerKind? {
        if case .container(let c) = data { return c }
        return nil
    }

    /// Last mirrored page title for live-oriented consumers such as history
    /// and copying. Sidebar rows use sidebarDisplayTitle(livePage:) so an
    /// unloaded pin does not display a stale WebContent mirror.
    var displayTitle: String {
        if let t = title, !t.isEmpty { return t }
        if let tab {
            if isEmptyTab { return "New Tab" }
            if !tab.savedTitle.isEmpty { return tab.savedTitle }
            return TabData.sidebarDisplayURL(tab.url)
        }
        if isSplit { return "Split View" }
        return "Untitled"
    }

    /// The normal sidebar prefers live page values. With no live content/URL it
    /// falls back to the retained sidebar page. Custom title is independent of
    /// both sources and always takes priority.
    func sidebarDisplayTitle(livePage: SidebarPageTitleSource?) -> String {
        if let title, !title.isEmpty { return title }
        guard let tab else { return displayTitle }
        if let livePage {
            // Preserve Crack's empty-pane label until its bound content has
            // an actual destination. A first real navigation can precede the
            // corresponding sidebar URL mirror update.
            let liveURL = livePage.url ?? ""
            if isEmptyTab && (liveURL.isEmpty || liveURL == "about:blank") { return "New Tab" }
            if let title = livePage.title, !title.isEmpty { return title }
            if !liveURL.isEmpty { return TabData.sidebarDisplayURL(liveURL) }
        }
        if let title = tab.pinnedTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        let url = tab.savedURL
        if url.isEmpty || url == "about:blank" { return "New Tab" }
        // The saved-URL fallback has a search.arc.net query branch distinct
        // from the live URL formatter.
        if let components = URLComponents(string: url), components.host == "search.arc.net",
           let query = components.queryItems?.first(where: { $0.name == "q" })?.value {
            return query
        }
        return TabData.sidebarDisplayURL(url)
    }

    static func split(parent: UUID?) -> SidebarItem {
        SidebarItem(id: UUID(), parentID: parent, title: nil, children: [], isUnread: false,
                    createdAt: Date(), data: .split(SplitData()))
    }

    static func tab(_ url: String, title: String = "", parent: UUID?) -> SidebarItem {
        SidebarItem(id: UUID(), parentID: parent, title: nil, children: [], isUnread: false,
                    createdAt: Date(), data: .tab(TabData(url: url, title: title)))
    }

    static func folder(_ name: String?, parent: UUID?) -> SidebarItem {
        SidebarItem(id: UUID(), parentID: parent, title: name, children: [], isUnread: false,
                    createdAt: Date(), data: .folder)
    }

    static func container(_ kind: ContainerKind, id: UUID = UUID()) -> SidebarItem {
        SidebarItem(id: id, parentID: nil, title: nil, children: [], isUnread: false,
                    createdAt: Date(), data: .container(kind))
    }
}

struct SidebarThemeColors: Codable, Equatable {
    struct RGBA: Codable, Equatable {
        var red: Double
        var green: Double
        var blue: Double
        var alpha: Double
        var colorSpace: String
    }
    struct Appearance: Codable, Equatable {
        var title: RGBA
        var background: RGBA
        var subtitle: RGBA? = nil
        var foregroundPrimary: RGBA? = nil
        var foregroundSecondary: RGBA? = nil
        var foregroundTertiary: RGBA? = nil
        var maxContrastColor: RGBA? = nil
        var minContrastColor: RGBA? = nil
        var backgroundExtra: RGBA? = nil
        var focus: RGBA? = nil
        var hover: RGBA? = nil
        var cutoutColor: RGBA? = nil
    }
    var light: Appearance
    var dark: Appearance
}

struct ThemeGradientSource: Codable, Equatable {
    var base: [SidebarThemeColors.RGBA]
    var overlay: [SidebarThemeColors.RGBA]
}

/// Arc's Background.Style.ColorType is a rendering choice, independent of
/// whether two stored colors happen to have equal components.
enum ThemeBackgroundStyle: String, Codable {
    case basicColor, blendedSingleColor, blendedGradient
}

enum ThemeContentAppearance: String, Codable {
    case light, dark
}

enum ThemeAppearanceConfiguration: Codable, Equatable {
    case single(ThemeContentAppearance?)
    case appearanceBased(light: ThemeContentAppearance?, dark: ThemeContentAppearance?)
}

struct SpaceTheme: Codable, Equatable {
    /// One or two hex colors blended into a gradient (Arc: blendedGradient.baseColors).
    var colors: [String]
    /// 0...1, how saturated the gradient is rendered (Arc: intensityFactor).
    var intensity: Double
    /// 0...1 grain overlay (Arc: noiseFactor).
    var noise: Double
    /// "auto" | "light" | "dark" (Arc: contentOverBackgroundAppearance).
    var appearance: String
    /// Arc's isVibrant: the gradient is laid over the blurred desktop at
    /// `intensity` opacity instead of being painted opaque.
    var vibrant: Bool = false
    /// Arc keeps the blur material independent from the foreground appearance.
    var translucencyStyle: String? = nil
    /// The theme's raw first colour (Arc's base colour); drives the toolbar band.
    var accent: String? = nil
    /// Retain the editor's source colour instead of trying to recover it from
    /// the already blended display gradient. Arc also keeps a primary colour,
    /// colour count, wheel, saturation and lightness range in its editor state.
    var editor: ThemeColorEditorState? = nil
    var noiseStyle: String = "grain"
    /// Arc's persisted semantic palette retains extended-gamut components.
    /// Capturing these avoids approximating the text ink from an 8-bit accent.
    var sidebarColors: SidebarThemeColors? = nil
    /// Unbaked Arc base/overlay colours, including alpha and colour space.
    var gradientSource: ThemeGradientSource? = nil
    var backgroundStyle: ThemeBackgroundStyle = .blendedGradient
    /// The raw WindowTheme.background appearance values, including inherited
    /// appearance for a variant whose contentOverBackgroundAppearance is nil.
    var backgroundContentAppearance: ThemeAppearanceConfiguration?
    /// The independent WindowTheme.windowAppearance override.
    var windowAppearance: ThemeAppearanceConfiguration?
    /// Arc's nil CustomInfo.windowTheme resolves the appearance-based default
    /// at render time. Keep that state distinct from a user-selected colour.
    var usesArcDefaultTheme: Bool = false

    init(colors: [String], intensity: Double, noise: Double, appearance: String, vibrant: Bool = false, accent: String? = nil) {
        self.colors = colors
        self.intensity = intensity
        self.noise = noise
        self.appearance = appearance
        self.vibrant = vibrant
        self.accent = accent
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let storedColors = try c.decodeIfPresent([String].self, forKey: .colors)
        colors = storedColors ?? []
        intensity = try c.decodeIfPresent(Double.self, forKey: .intensity) ?? 0.8
        noise = try c.decodeIfPresent(Double.self, forKey: .noise) ?? 0.15
        appearance = try c.decodeIfPresent(String.self, forKey: .appearance) ?? "auto"
        vibrant = try c.decodeIfPresent(Bool.self, forKey: .vibrant) ?? false
        translucencyStyle = try c.decodeIfPresent(String.self, forKey: .translucencyStyle)
        accent = try c.decodeIfPresent(String.self, forKey: .accent)
        editor = try c.decodeIfPresent(ThemeColorEditorState.self, forKey: .editor)
        noiseStyle = try c.decodeIfPresent(String.self, forKey: .noiseStyle) ?? "grain"
        sidebarColors = try c.decodeIfPresent(SidebarThemeColors.self, forKey: .sidebarColors)
        gradientSource = try c.decodeIfPresent(ThemeGradientSource.self, forKey: .gradientSource)
        backgroundStyle = try c.decodeIfPresent(ThemeBackgroundStyle.self, forKey: .backgroundStyle) ?? .blendedGradient
        backgroundContentAppearance = try c.decodeIfPresent(ThemeAppearanceConfiguration.self, forKey: .backgroundContentAppearance)
        windowAppearance = try c.decodeIfPresent(ThemeAppearanceConfiguration.self, forKey: .windowAppearance)
        // A theme stored without colours is the default theme.
        usesArcDefaultTheme = try c.decodeIfPresent(Bool.self, forKey: .usesArcDefaultTheme) ?? (storedColors == nil)
    }

    /// The appearance of content drawn over this theme's background. It comes
    /// from the theme's own colours, never from the application's light or
    /// dark appearance, which every Space shares.
    var isDark: Bool {
        if let editor {
            return ThemeSemanticPalette.prefersDark(ThemeRGBA(hex: editor.primaryColor))
        }
        if appearance == "dark" { return true }
        if appearance == "light" { return false }
        return ThemeSemanticPalette.prefersDark(ThemeRGBA(hex: accent ?? colors.first ?? "#DDDDDD"))
    }
}

enum SpaceCreationDefaults {
    /// SpaceCreation.State starts with icon:nil / windowTheme:nil. The actual
    /// default background is resolved by AppKit in Theme.swift, not snapshotted.
    static func theme() -> SpaceTheme {
        var theme = SpaceTheme(colors: [], intensity: 0.8, noise: 0, appearance: "auto")
        theme.usesArcDefaultTheme = true
        return theme
    }
}

struct ThemeColorEditorState: Codable, Equatable {
    var primaryColor: String
    var numberOfColors: Int
    var wheel: String = "complimentary"
    var lightnessLower: Double
    var lightnessUpper: Double
    var saturation: Double
}

enum HexColor {
    static func components(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return (Double((v >> 16) & 0xff) / 255, Double((v >> 8) & 0xff) / 255, Double(v & 0xff) / 255)
    }
    static func luminance(_ hex: String) -> Double? {
        guard let c = components(hex) else { return nil }
        return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
    }
}

/// A browsing identity. Spaces are views of this identity; website data and
/// favorites belong to the profile, never to an individual window or space.
struct BrowserProfile: Identifiable, Codable, Equatable {
    static let defaultID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    var id: UUID
    var name: String
    var favoritesContainerID: UUID
    var searchEngine: SearchEngine = .google
    var downloadDirectory: String? = nil
    /// Stable source browser/directory identity, used for idempotent imports.
    var sourceKey: String? = nil
}

/// Retains Arc's enum/asset names, including `colorPallete`'s original spelling.
enum SidebarCustomIcon: Codable, Equatable, Hashable {
    case icon(String)
    case emoji(String)
    case symbol(String)

    static func fromArc(_ info: [String: Any]?) -> Self? {
        guard let type = info?["iconType"] as? [String: Any] else { return nil }
        if let value = type["icon"] as? String { return .icon(value) }
        if let value = type["symbol"] as? String { return .symbol(value) }
        if let value = type["emoji_v2"] as? String { return .emoji(value) }
        if let value = type["emoji"] as? String { return .emoji(value) }
        if let value = type["emoji"] as? Int, let scalar = UnicodeScalar(value) { return .emoji(String(scalar)) }
        return nil
    }
}

struct Space: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var emoji: String
    var theme: SpaceTheme
    var favoritesContainerID: UUID
    var pinnedContainerID: UUID
    var todayContainerID: UUID
    var createdAt: Date
    var profileID: UUID = BrowserProfile.defaultID
    var sourceKey: String? = nil
    var customIcon: SidebarCustomIcon? = nil

    var displayIcon: SidebarCustomIcon? {
        if let customIcon { return customIcon }
        // Earlier Crack imports replaced Arc's nil/icon cases with this placeholder.
        if emoji.isEmpty || (sourceKey?.hasPrefix("Arc:space:") == true && emoji == "🗂️") { return nil }
        return .emoji(emoji)
    }

    mutating func setIcon(_ icon: SidebarCustomIcon?) {
        customIcon = icon
        if case .emoji(let value) = icon { emoji = value } else { emoji = "" }
    }

    enum CodingKeys: String, CodingKey {
        case id, title, emoji, theme, favoritesContainerID, pinnedContainerID, todayContainerID, createdAt, profileID, sourceKey, customIcon
    }
    init(id: UUID, title: String, emoji: String, theme: SpaceTheme, favoritesContainerID: UUID,
         pinnedContainerID: UUID, todayContainerID: UUID, createdAt: Date,
         profileID: UUID = BrowserProfile.defaultID, sourceKey: String? = nil) {
        self.id = id; self.title = title; self.emoji = emoji; self.theme = theme
        self.favoritesContainerID = favoritesContainerID; self.pinnedContainerID = pinnedContainerID
        self.todayContainerID = todayContainerID; self.createdAt = createdAt; self.profileID = profileID; self.sourceKey = sourceKey
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); title = try c.decode(String.self, forKey: .title)
        emoji = try c.decode(String.self, forKey: .emoji); theme = try c.decode(SpaceTheme.self, forKey: .theme)
        favoritesContainerID = try c.decodeIfPresent(UUID.self, forKey: .favoritesContainerID) ?? UUID()
        pinnedContainerID = try c.decode(UUID.self, forKey: .pinnedContainerID)
        todayContainerID = try c.decode(UUID.self, forKey: .todayContainerID)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        profileID = try c.decodeIfPresent(UUID.self, forKey: .profileID) ?? BrowserProfile.defaultID
        sourceKey = try c.decodeIfPresent(String.self, forKey: .sourceKey)
        customIcon = try c.decodeIfPresent(SidebarCustomIcon.self, forKey: .customIcon)
    }
}

struct SidebarDocument: Codable {
    var version: Int = 2
    var spaceOrder: [UUID]
    var spaces: [Space]
    /// Version zero's single favorites container; migrated without copying tabs.
    var favoritesContainerID: UUID?
    var items: [SidebarItem]
    var profiles: [BrowserProfile]? = nil

    static func fresh() -> SidebarDocument {
        let spaceID = UUID()
        let fav = SidebarItem.container(.favorites(spaceID: BrowserProfile.defaultID))
        let pinned = SidebarItem.container(.pinned(spaceID: spaceID))
        let today = SidebarItem.container(.today(spaceID: spaceID))
        let space = Space(id: spaceID, title: "Personal", emoji: "🌱", theme: SpaceCreationDefaults.theme(), favoritesContainerID: fav.id,
                          pinnedContainerID: pinned.id, todayContainerID: today.id, createdAt: Date())
        let profile = BrowserProfile(id: BrowserProfile.defaultID, name: "Default", favoritesContainerID: fav.id)
        return SidebarDocument(spaceOrder: [spaceID], spaces: [space], items: [fav, pinned, today], profiles: [profile])
    }
}

enum ArchiveReason: String, Codable {
    case manual, auto, clear, spaceDeleted
}

struct ArchivedItem: Codable, Identifiable, Equatable {
    var id: UUID { item.id }
    var archivedAt: Date
    var reason: ArchiveReason
    var sourceSpaceID: UUID?
    var item: SidebarItem
    /// Closed from a Little Crack (Arc: archive source `littleArc`); never
    /// had a place in the sidebar, so restoring puts it in the focused space.
    var fromLittleWindow: Bool? = nil
}

/// Crack-specific; Arc has no such feature. A whole Space taken out of the
/// live sidebar until it is restored: this index record is all the app keeps
/// loaded, and the Space's two item trees are in a file of their own
/// (`ArchivedSpaceContent`). Favorites are not part of it; they stay with
/// the Profile.
struct ArchivedSpace: Codable, Identifiable, Equatable {
    var id: UUID { space.id }
    /// The Space as it was, including its container IDs and Profile.
    var space: Space
    var archivedAt: Date
    /// Its position among the Spaces when it was archived.
    var originalIndex: Int
    /// The Profile's name at that time, for when the Profile is gone.
    var profileName: String
    /// Pages only: empty split panes are not counted.
    var pinnedTabCount: Int
    var todayTabCount: Int
    /// Window-local state of the window that archived it, limited to this
    /// Space's own items. A selected Favorite is not kept.
    var selectedTabID: UUID? = nil
    var expandedItems: [UUID: SidebarItemExpansionState] = [:]
    var pinnedCollapsed: Bool = false
}

/// Every item of an archived Space's Pinned and Today trees, with the IDs,
/// parents and child order they had: folders, nested folders, split views and
/// their panes.
struct ArchivedSpaceContent: Codable, Equatable {
    var spaceID: UUID
    var items: [SidebarItem]
}

enum SpaceRestoreOutcome: Equatable {
    case restored
    case notFound
    /// The Space's Profile no longer exists (or the given one does not);
    /// the caller has to pass an existing Profile.
    case profileRequired
    /// The item file is missing, unreadable or lacks the Space's containers.
    case contentUnavailable
    /// A live Space or item already has one of the archived identities.
    case identityConflict
}

enum AutoArchiveThreshold: String, Codable, CaseIterable, Identifiable {
    case twelveHours, twentyFourHours, sevenDays, thirtyDays
    var id: String { rawValue }
    var seconds: TimeInterval {
        switch self {
        case .twelveHours: return 12 * 3600
        case .twentyFourHours: return 24 * 3600
        case .sevenDays: return 7 * 86400
        case .thirtyDays: return 30 * 86400
        }
    }
    var label: String {
        switch self {
        case .twelveHours: return "12 hours"
        case .twentyFourHours: return "24 hours"
        case .sevenDays: return "7 days"
        case .thirtyDays: return "30 days"
        }
    }
}

enum SearchEngine: String, Codable, CaseIterable, Identifiable {
    case google, duckduckgo, bing, kagi
    var id: String { rawValue }
    var label: String {
        switch self {
        case .google: return "Google"
        case .duckduckgo: return "DuckDuckGo"
        case .bing: return "Bing"
        case .kagi: return "Kagi"
        }
    }
    func searchURL(_ query: String) -> String {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)?
            .replacingOccurrences(of: "&", with: "%26") ?? query
        switch self {
        case .google: return "https://www.google.com/search?q=\(q)"
        case .duckduckgo: return "https://duckduckgo.com/?q=\(q)"
        case .bing: return "https://www.bing.com/search?q=\(q)"
        case .kagi: return "https://kagi.com/search?q=\(q)"
        }
    }
}

/// Arc stores this application-wide as NSUserDefaults.devModeReloadState.
enum DeveloperReloadMode: String, Codable, Equatable {
    case reload
    case forceReload
}

/// Arc's per-Profile record of an executed TypeTravel action: a Space or
/// folder command chosen in the command bar.
struct TypeTravelUsage: Codable, Equatable {
    /// At most this many executions are kept.
    static let executedCapacity = 15
    /// Pruning drops executions older than this.
    static let recentUseWindow: TimeInterval = 604_800

    /// ARCFoundationBase.CappedStack<Date>, oldest first.
    var executed: [Date] = []
    var frequency = 0

    /// Drop the oldest entry of a full stack, append the time, add one to the
    /// frequency.
    func recording(_ date: Date) -> TypeTravelUsage {
        var usage = self
        if usage.executed.count >= Self.executedCapacity {
            usage.executed.removeFirst(usage.executed.count - Self.executedCapacity + 1)
        }
        usage.executed.append(date)
        usage.frequency += 1
        return usage
    }

    /// Remove executions, oldest first, that are further than the window from now.
    func pruned(now: Date) -> TypeTravelUsage {
        var usage = self
        while let oldest = usage.executed.first, abs(oldest.timeIntervalSince(now)) > Self.recentUseWindow {
            usage.executed.removeFirst()
        }
        return usage
    }
}

struct AppSettings: Codable, Equatable {
    /// These native UserDefaults preferences are application-wide, including
    /// private and Little owners. A private sidebar does not fork their state.
    mutating func copyLinkNavigationPreferences(from source: AppSettings) {
        modalEnabled = source.modalEnabled
        disableShiftClickToOpenLinksInModal = source.disableShiftClickToOpenLinksInModal
        dragToCaptureDisabled = source.dragToCaptureDisabled
        optionCommandClickLittleArcEntryPointEnabled = source.optionCommandClickLittleArcEntryPointEnabled
        defaultLinkDestination = source.defaultLinkDestination
        linkRoutes = source.linkRoutes
        domainToProfilePreferences = source.domainToProfilePreferences
    }
    /// Arc's application-level NSAppearance name; nil follows the system.
    /// This is independent of each Space's WindowTheme.
    var applicationAppearance: String? = nil
    /// Arc's app-wide auto-archive threshold. Edited only in Settings ▸ Tabs;
    /// Profiles no longer carry their own threshold.
    var autoArchive: AutoArchiveThreshold = .twelveHours
    var searchEngine: SearchEngine = .google
    var showStatusBar: Bool = true
    var optionCommandClickLittleArcEntryPointEnabled: Bool = true
    /// Arc's independent automatic Peek preference, registered true at startup.
    var modalEnabled: Bool = true
    var disableShiftClickToOpenLinksInModal: Bool = false
    var dragToCaptureDisabled: Bool = false
    /// Arc's toolbar above the page (URL, copy link, DevTools). ⇧⌘D toggles. Off by
    /// default like Arc, which keeps the URL at the top of the sidebar.
    var showToolbar: Bool = false
    var toolbarShowFullURLsEnabled: Bool = false
    /// Crack 0.1.0 saved `showToolbar` as on for everyone; settings without this mark
    /// take the toolbar from Arc's own preference once (off without Arc).
    var toolbarDefaultMigrated: Bool = true
    var hasSeenImportPrompt: Bool = false
    /// Set when the sidebar is first hidden by dragging its edge; the toast
    /// naming the Show/Hide Sidebar shortcut is shown only that once.
    var hasHiddenSidebarWithGesture: Bool = false
    /// AppTray education is dismissed per browser Profile across its Spaces and windows.
    var favoritesGuideDismissedProfileIDs: Set<UUID> = []
    /// Arc's per-site Developer Mode (⌃D): the toolbar shows the full URL in
    /// monospace with the developer icons, and the nav buttons move to the sidebar.
    var developerHosts: Set<String> = []
    /// Arc keeps opt-outs for its default development hosts separately from
    /// explicitly enabled sites (DeveloperModeState.disabledDefaultHosts).
    var developerDisabledDefaultHosts: Set<String> = []
    var devModeReloadState: DeveloperReloadMode? = nil
    /// Air Traffic Control's "Default": where links from other apps open when no route
    /// matches. Arc's "Links from other apps open in Little Arc" switch is this set to
    /// Little Crack (on) or the most recent space (off).
    var defaultLinkDestination: LinkDestination = .littleWindow
    /// Air Traffic Control routes, checked in order (LinkRouting.swift). Starts with Arc's
    /// Google Meet route.
    var linkRoutes: [LinkRoute] = [.googleMeet]
    /// Arc domainToProfilePreferences, remapped from profile directories to
    /// imported profile identity. Used for external Little destinations.
    var domainToProfilePreferences: [String: UUID] = [:]
    /// Arc: "Enable Picture in Picture when you leave a video tab".
    var autoPictureInPicture: Bool = true
    /// Arc's JSON-encoded Picture in Picture window position (`LastPiPPosition`).
    var pictureInPicturePosition: Data? = nil
    /// Arc's Advanced ▸ "Enable Boosts on websites you visit". Off: no Boost reaches a page,
    /// and the Site Control Center drops its Boosts section and New Boost button.
    var boostsEnabled: Bool = true
    /// Dia's Tabs ▸ "Haptic feedback when reordering tabs" (tabReorderingHapticsEnabled).
    var hapticFeedbackOnReorder: Bool = true
    /// Dia's Advanced ▸ "Warn before quitting" (shouldWarnBeforeQuitting, off by default).
    var warnBeforeQuitting: Bool = false
    /// Dia's Tabs ▸ "Clean up tabs I haven't used in:" checkbox; `autoArchive` keeps the
    /// threshold while this is off.
    var autoArchiveEnabled: Bool = false

    init() {}

    static func siteKey(for url: String) -> String? {
        URL(string: url)?.host?.lowercased().replacingOccurrences(of: "www.", with: "")
    }
    /// Arc's "Links from other apps open in Little Arc" (URLs handed over by other apps
    /// open in a small disposable window instead of a sidebar tab).
    var openExternalLinksInLittleWindow: Bool {
        get { defaultLinkDestination.isLittleWindow }
        set { defaultLinkDestination = newValue ? .littleWindow : .mostRecentSpace }
    }
    /// The exact lowercased URL host is the state key. In particular, `www.` is
    /// not removed here: Arc's DeveloperModeState uses URL.host.lowercased().
    static func developerModeHost(for url: String) -> String? {
        URL(string: url)?.host?.lowercased()
    }
    /// Arc's default developer hosts, not a private-network/loopback heuristic.
    static func isDefaultDeveloperHost(_ host: String) -> Bool {
        ["localhost", "127.0.0.1"].contains { host == $0 || host.hasSuffix("." + $0) }
    }
    /// TabCellState's developer subtitle uses host and explicit port, rather
    /// than the friendly URL/path shown by the page address control.
    static func developerModeSubtitle(for url: String) -> String? {
        guard let url = URL(string: url), var host = url.host else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if host.contains(":"), !host.hasPrefix("[") { host = "[" + host + "]" }
        return host + (url.port.map { ":\($0)" } ?? "")
    }
    func isDeveloperMode(url: String) -> Bool {
        guard let host = Self.developerModeHost(for: url) else { return false }
        if developerHosts.contains(host) { return true }
        return Self.isDefaultDeveloperHost(host) && !developerDisabledDefaultHosts.contains(host)
    }
    mutating func setDeveloperMode(_ enabled: Bool, url: String) {
        guard let host = Self.developerModeHost(for: url) else { return }
        if Self.isDefaultDeveloperHost(host) {
            // Arc's default branch mutates this set only. Even an imported
            // overlapping enabledHosts entry remains authoritative in its query.
            if enabled { developerDisabledDefaultHosts.remove(host) }
            else { developerDisabledDefaultHosts.insert(host) }
        } else {
            if enabled { developerHosts.insert(host) }
            else { developerHosts.remove(host) }
        }
    }
    mutating func toggleDeveloperMode(url: String) {
        setDeveloperMode(!isDeveloperMode(url: url), url: url)
    }
}

/// Arc keeps partial folder reveals separately from a full expansion. A peek's
/// ordered IDs are displayed directly below that folder, even for deep descendants.
enum SidebarItemExpansionState: Codable, Equatable {
    case peeked([UUID])
    case expanded
}

struct SidebarScrollToItemRequest: Equatable {
    let id = UUID()
    let itemID: UUID
    let spaceID: UUID
    let date = Date()
}

struct SidebarItemAttentionRequest: Equatable {
    let id = UUID()
    let itemID: UUID
    let spaceID: UUID
}

struct WindowPrefs: Codable, Equatable {
    var sidebarWidth: Double = 328
    var sidebarVisible: Bool = true
    var focusedSpaceID: UUID?
    var expandedItems: [UUID: SidebarItemExpansionState] = [:]
    var collapsedPinnedSpaces: Set<UUID> = []
    /// Tabs a collapsed pinned section shows besides the selected one, until
    /// the section is expanded or collapsed again. Not saved.
    var peekedPinnedItems: [UUID: [UUID]] = [:]
    /// The tab this window shows in its focused Space, and for every other
    /// Space the tab it showed when it last left that Space. Only the focused
    /// Space's entry is saved: like Arc, a saved window keeps what it shows,
    /// while what it remembers for other Spaces lasts only as long as the
    /// window.
    var selectedTabPerSpace: [UUID: UUID] = [:]
    /// Window-local group of related tab selections (Arc: referrerPool).
    /// It lasts only as long as the window and is not saved.
    var referrerPool: Set<UUID> = []
    var windowFrame: String?
    /// Last Little Crack size (Arc: LittleBrowserWindow_size).
    var littleWindowSize: String?

    enum CodingKeys: String, CodingKey {
        case sidebarWidth, sidebarVisible, focusedSpaceID, expandedItems, collapsedPinnedSpaces
        case selectedTabPerSpace, windowFrame, littleWindowSize
    }
}

/// Arc keeps these defaults on WindowsState, separately from each WindowState.
/// A new window resolves its Space from lastFocusedSpaceID; session restoration
/// uses that window's saved state instead.
struct BrowserWindowPreferences: Codable, Equatable {
    var lastFocusedSpaceID: UUID?
    var sidebarWidth: Double = WindowPrefs().sidebarWidth
    var sidebarVisible: Bool = WindowPrefs().sidebarVisible
    var collapsedPinnedSpaces: Set<UUID> = []
}

struct HistoryEntry: Codable, Equatable {
    var url: String
    var title: String
    var lastVisit: Date
}

// Tolerant decoding so new preference keys never reset the file.
extension AppSettings {
    /// Keys earlier versions wrote; read once and replaced.
    private enum LegacyKeys: String, CodingKey { case openExternalLinksInLittleWindow }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        applicationAppearance = try c.decodeIfPresent(String.self, forKey: .applicationAppearance)
        autoArchive = try c.decodeIfPresent(AutoArchiveThreshold.self, forKey: .autoArchive) ?? .twelveHours
        searchEngine = try c.decodeIfPresent(SearchEngine.self, forKey: .searchEngine) ?? .google
        showStatusBar = try c.decodeIfPresent(Bool.self, forKey: .showStatusBar) ?? true
        optionCommandClickLittleArcEntryPointEnabled = try c.decodeIfPresent(Bool.self, forKey: .optionCommandClickLittleArcEntryPointEnabled) ?? true
        modalEnabled = try c.decodeIfPresent(Bool.self, forKey: .modalEnabled) ?? true
        disableShiftClickToOpenLinksInModal = try c.decodeIfPresent(Bool.self, forKey: .disableShiftClickToOpenLinksInModal) ?? false
        dragToCaptureDisabled = try c.decodeIfPresent(Bool.self, forKey: .dragToCaptureDisabled) ?? false
        if try c.decodeIfPresent(Bool.self, forKey: .toolbarDefaultMigrated) == true {
            showToolbar = try c.decodeIfPresent(Bool.self, forKey: .showToolbar) ?? false
        } else {
            showToolbar = ArcImporter.showsToolbar ?? false
        }
        toolbarShowFullURLsEnabled = try c.decodeIfPresent(Bool.self, forKey: .toolbarShowFullURLsEnabled) ?? false
        hasSeenImportPrompt = try c.decodeIfPresent(Bool.self, forKey: .hasSeenImportPrompt) ?? false
        hasHiddenSidebarWithGesture = try c.decodeIfPresent(Bool.self, forKey: .hasHiddenSidebarWithGesture) ?? false
        favoritesGuideDismissedProfileIDs = try c.decodeIfPresent(Set<UUID>.self, forKey: .favoritesGuideDismissedProfileIDs) ?? []
        developerHosts = try c.decodeIfPresent(Set<String>.self, forKey: .developerHosts) ?? []
        developerDisabledDefaultHosts = try c.decodeIfPresent(Set<String>.self, forKey: .developerDisabledDefaultHosts) ?? []
        devModeReloadState = try c.decodeIfPresent(String.self, forKey: .devModeReloadState).flatMap(DeveloperReloadMode.init(rawValue:))
        autoPictureInPicture = try c.decodeIfPresent(Bool.self, forKey: .autoPictureInPicture) ?? true
        pictureInPicturePosition = try c.decodeIfPresent(Data.self, forKey: .pictureInPicturePosition)
        boostsEnabled = try c.decodeIfPresent(Bool.self, forKey: .boostsEnabled) ?? true
        if let d = try? c.decodeIfPresent(LinkDestination.self, forKey: .defaultLinkDestination) {
            defaultLinkDestination = d
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            openExternalLinksInLittleWindow = try legacy.decodeIfPresent(Bool.self, forKey: .openExternalLinksInLittleWindow) ?? true
        }
        // Settings from before Air Traffic Control get Arc's Google Meet route once.
        linkRoutes = c.contains(.linkRoutes) ? (try? c.decode([LinkRoute].self, forKey: .linkRoutes)) ?? [] : [.googleMeet]
        domainToProfilePreferences = try c.decodeIfPresent([String: UUID].self, forKey: .domainToProfilePreferences) ?? [:]
        hapticFeedbackOnReorder = try c.decodeIfPresent(Bool.self, forKey: .hapticFeedbackOnReorder) ?? true
        warnBeforeQuitting = try c.decodeIfPresent(Bool.self, forKey: .warnBeforeQuitting) ?? false
        autoArchiveEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoArchiveEnabled) ?? false
    }
}

extension WindowPrefs {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sidebarWidth = try c.decodeIfPresent(Double.self, forKey: .sidebarWidth) ?? 328
        sidebarVisible = try c.decodeIfPresent(Bool.self, forKey: .sidebarVisible) ?? true
        focusedSpaceID = try c.decodeIfPresent(UUID.self, forKey: .focusedSpaceID)
        expandedItems = try c.decodeIfPresent([UUID: SidebarItemExpansionState].self, forKey: .expandedItems) ?? [:]
        collapsedPinnedSpaces = try c.decodeIfPresent(Set<UUID>.self, forKey: .collapsedPinnedSpaces) ?? []
        let saved = try c.decodeIfPresent([UUID: UUID].self, forKey: .selectedTabPerSpace) ?? [:]
        selectedTabPerSpace = Self.savedSelection(saved, focusedSpaceID: focusedSpaceID)
        windowFrame = try c.decodeIfPresent(String.self, forKey: .windowFrame)
        littleWindowSize = try c.decodeIfPresent(String.self, forKey: .littleWindowSize)
    }

    /// A restored window shows the tab it showed when it was saved and starts
    /// with no remembered tab for any other Space and no related-tab group.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sidebarWidth, forKey: .sidebarWidth)
        try c.encode(sidebarVisible, forKey: .sidebarVisible)
        try c.encodeIfPresent(focusedSpaceID, forKey: .focusedSpaceID)
        try c.encode(expandedItems, forKey: .expandedItems)
        try c.encode(collapsedPinnedSpaces, forKey: .collapsedPinnedSpaces)
        try c.encode(Self.savedSelection(selectedTabPerSpace, focusedSpaceID: focusedSpaceID), forKey: .selectedTabPerSpace)
        try c.encodeIfPresent(windowFrame, forKey: .windowFrame)
        try c.encodeIfPresent(littleWindowSize, forKey: .littleWindowSize)
    }

    private static func savedSelection(_ selection: [UUID: UUID], focusedSpaceID: UUID?) -> [UUID: UUID] {
        guard let focusedSpaceID, let id = selection[focusedSpaceID] else { return [:] }
        return [focusedSpaceID: id]
    }
}


extension TabData {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        savedURL = try c.decodeIfPresent(String.self, forKey: .savedURL) ?? url
        savedTitle = try c.decodeIfPresent(String.self, forKey: .savedTitle) ?? ""
        pinnedTitle = try c.decodeIfPresent(String.self, forKey: .pinnedTitle)
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        timeLastActiveAt = try c.decodeIfPresent(Date.self, forKey: .timeLastActiveAt)
        referrerID = try c.decodeIfPresent(UUID.self, forKey: .referrerID)
        activeTabBeforeCreationID = try c.decodeIfPresent(UUID.self, forKey: .activeTabBeforeCreationID)
        faviconKey = try c.decodeIfPresent(String.self, forKey: .faviconKey) ?? URL(string: url)?.host
        pinnedFaviconKey = try c.decodeIfPresent(String.self, forKey: .pinnedFaviconKey)
        customIconKey = try c.decodeIfPresent(String.self, forKey: .customIconKey)
        tileColor = try c.decodeIfPresent(String.self, forKey: .tileColor)
        nativeHasLiveItemID = try c.decodeIfPresent(Bool.self, forKey: .nativeHasLiveItemID) ?? false
    }
}
