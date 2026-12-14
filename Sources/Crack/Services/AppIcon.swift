import AppKit
import Observation

/// The app icons Crack can switch between, as Arc's App Icon settings do.
///
/// Arc's icons are flat pictures. Crack's are layered Icon Composer icons that
/// the system draws in the current icon style (default, dark, clear, tinted),
/// and macOS has no way to hand it a different layered icon for a running app
/// or a signed bundle. Each icon is therefore shipped as a small bundle that
/// holds only a compiled icon catalog; asking the system for that bundle's icon
/// gives the layered artwork drawn in the current style, and that picture is
/// what gets applied.
enum CrackAppIcon: String, CaseIterable, Identifiable {
    /// The icon the app bundle ships with.
    case original

    var id: String { rawValue }

    /// The stored name: a product prefix and the case name.
    var storedName: String { "crack." + rawValue }

    init?(storedName: String) {
        guard storedName.hasPrefix("crack.") else { return nil }
        self.init(rawValue: String(storedName.dropFirst("crack.".count)))
    }

    var displayName: String {
        switch self {
        case .original: return "The Original Crack"
        }
    }

    /// The bundle whose icon is this icon. The default icon's bundle shares the
    /// app's own catalog; the others live in the Dock tile plug-in, which draws
    /// them while Crack is not running.
    private var iconBundleURL: URL? {
        let name = rawValue.prefix(1).uppercased() + rawValue.dropFirst() + ".xpc"
        let directory = self == .original
            ? Bundle.main.resourceURL?.appendingPathComponent("AppIcons")
            : Bundle.main.builtInPlugInsURL?
                .appendingPathComponent("CrackDockTilePlugIn.plugin/Contents/Resources/AppIcons")
        guard let url = directory?.appendingPathComponent(name),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// The icon drawn in the system's current icon style, or nil when this
    /// build does not ship it. The result is a finished bitmap: the system's
    /// own icon image is drawn later when a view shows it for the first time,
    /// which leaves a Dock tile, drawn once, empty.
    func image(pointSize: CGFloat) -> NSImage? {
        guard let url = iconBundleURL else { return nil }
        var rect = NSRect(x: 0, y: 0, width: pointSize * 2, height: pointSize * 2)
        guard let picture = NSWorkspace.shared.icon(forFile: url.path)
            .cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return NSImage(cgImage: picture, size: NSSize(width: pointSize, height: pointSize))
    }

    /// The picture for the settings list.
    func previewImage(pointSize: CGFloat) -> NSImage? {
        image(pointSize: pointSize) ?? (self == .original ? Bundle.main.image(forResource: "AppIcon") : nil)
    }
}

/// The chosen app icon. It belongs to the app identity rather than to the
/// browser data, so it lives in the app's defaults as Arc's does.
@MainActor
@Observable
final class AppIconStore {
    static let shared = AppIconStore()

    private static let defaultsKey = "currentAppIconName"

    private(set) var current: CrackAppIcon

    private init() {
        current = UserDefaults.standard.string(forKey: Self.defaultsKey)
            .flatMap(CrackAppIcon.init(storedName:)) ?? .original
    }

    /// Changes when the system icon style changes, so views showing icons draw
    /// them again.
    private(set) var styleRevision = 0

    private var styleObservers: [NSObjectProtocol] = []
    private var appearanceObservation: NSKeyValueObservation?

    /// Applies the icon, then stores the choice. Choosing the current icon
    /// again does nothing.
    func select(_ icon: CrackAppIcon) {
        guard icon != current else { return }
        AppIconApplier.apply(icon)
        UserDefaults.standard.set(icon.storedName, forKey: Self.defaultsKey)
        current = icon
    }

    /// Arc applies the stored icon again when it starts, which restores it
    /// after the app bundle has been replaced. The bundle's own icon needs
    /// nothing applied. Crack's applied picture is a drawing in one icon
    /// style, so it is also applied again whenever that style changes.
    func applyAtLaunch() {
        observeIconStyle()
        guard current != .original else { return }
        AppIconApplier.apply(current)
    }

    private func observeIconStyle() {
        guard styleObservers.isEmpty else { return }
        // AppKit posts this when the icon style or its tint changes. The name is
        // not in the SDK headers, so both centers are observed by name.
        let name = Notification.Name("NSWorkspaceIconAppearanceConfigurationDidChangeNotification")
        for center in [NSWorkspace.shared.notificationCenter, NotificationCenter.default] {
            styleObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.iconStyleDidChange() }
            })
        }
        // The automatic style follows the light or dark appearance.
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.iconStyleDidChange() }
        }
    }

    private func iconStyleDidChange() {
        styleRevision += 1
        guard current != .original else { return }
        AppIconApplier.apply(current)
    }
}

/// Puts an icon on the Dock tile, in the Dock tile plug-in and on the app bundle.
@MainActor
enum AppIconApplier {
    /// Arc applies a flat picture for its original icon too. While running,
    /// Crack applies nothing for the default icon, which leaves the Dock and
    /// Finder drawing the bundle's own layered icon.
    static func apply(_ icon: CrackAppIcon) {
        let image = icon == .original ? nil : icon.image(pointSize: 512)
        // The running app's Dock tile.
        let tile = NSApp.dockTile
        if let image {
            let view = NSImageView(image: image)
            view.frame = NSRect(origin: .zero, size: image.size)
            view.wantsLayer = true
            view.imageScaling = .scaleProportionallyUpOrDown
            tile.contentView = view
        } else {
            tile.contentView = nil
        }
        tile.display()

        // The Dock tile plug-in in the bundle, which shows the icon in the Dock
        // while Crack is not running. It draws the default icon too: left alone,
        // the Dock shows the icon it cached for the app, which can still be the
        // alternate icon just removed. The name carries the bundle identifier so
        // that a development copy of the app does not change another copy's tile.
        if let identifier = Bundle.main.bundleIdentifier {
            DistributedNotificationCenter.default().post(
                name: Notification.Name(identifier + ".toDockTilePlugIn"), object: nil,
                userInfo: ["appIcon": icon.rawValue])
        }

        // The bundle's custom icon, which Finder and Launchpad show. It is a
        // flat copy of the drawing in the current icon style.
        if !NSWorkspace.shared.setIcon(image, forFile: Bundle.main.bundleURL.path, options: []) {
            NSLog("Crack app icon could not be set: %@", icon.rawValue)
        }
    }
}
