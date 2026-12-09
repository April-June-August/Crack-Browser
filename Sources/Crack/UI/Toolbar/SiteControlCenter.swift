import AppKit
import CrackCEF
import SwiftUI

/// Arc's Site Control Center: the sliders button at the end of the toolbar and
/// of the sidebar's URL pill. A 236 pt column, a row of four 48×32 action
/// buttons, "Extensions" with a 4-column grid of 48×32 tiles (pinned first,
/// then by name, then "+"), "Settings" rows of 208×33 and a footer with the
/// connection state and a More menu. Extension tiles follow Arc
/// (SkeuSecondaryButtonStyle, the engine's per-page icon with its badge, and
/// the 14 pt SiteControlCenterExtensionPinButton; see
/// SiteControlCenterExtensionButton).
struct SiteControlCenterActions {
    var share: () -> Void = {}
    var copyURL: () -> Void = {}
    /// Always starts a new Boost for the page's host, whether or not one is enabled.
    var newBoost: () -> Void = {}
    var setBoostActive: (UUID, Bool) -> Void = { _, _ in }
    var editBoost: (UUID) -> Void = { _ in }
    var manageBoosts: () -> Void = {}
    var capture: () -> Void = {}
    var captureFullPage: () -> Void = {}
    var runExtension: (String) -> Void = { _ in }
    var addExtension: () -> Void = {}
    var manageExtensions: () -> Void = {}
    var clearCache: () -> Void = {}
    var clearCookies: () -> Void = {}
    var siteSettings: () -> Void = {}
    var readSiteRules: () -> [CrackSiteSetting] = { [] }
    var setSiteRule: (CrackSiteSetting) -> Void = { _ in }
    /// The page's content setting 0x1d (automatic picture-in-picture).
    var readAutoPictureInPictureBlocked: () -> Bool = { false }
    var canSetAutoPictureInPicture: () -> Bool = { false }
    var setAutoPictureInPicture: (CrackSiteSettingValue) -> Void = { _ in }
    var isEnabled: (String) -> Bool = { _ in true }
}

enum SiteControlCenterMetrics {
    static let width: CGFloat = 236
    static let inset: CGFloat = 10
    static let tile = CGSize(width: 48, height: 32)
    static let gap: CGFloat = 8
}

struct SiteControlCenterView: View {
    let url: String
    let dark: Bool
    /// The host Boosts are listed for; nil when Boosts are off for this window or the page takes none.
    /// With Boosts enabled Arc picks the second action button, shows the Boosts
    /// section when the host has any, and adds two items to the More menu.
    var boostHost: String? = nil
    var boostsEnabled = false
    /// The page the extension icons are read for (Arc's ToolbarAction.Key browser).
    weak var actionBrowser: CrackBrowser? = nil
    let actions: SiteControlCenterActions
    private let boosts = BoostStore.shared
    @Environment(SidebarStore.self) private var store
    @Environment(KeyBindingRegistry.self) private var bindings
    @State private var siteRules: [CrackSiteSetting] = []
    @State private var autoPictureInPictureSiteBlocked = false
    private var extensions: ExtensionStore { .forProfile(store.focusedProfile.id) }

    private var colors: SiteControlCenterColors { SiteControlCenterColors(dark: dark, palette: store.focusedSpace.theme.palette) }

    /// Arc: pinned extensions in toolbar order, then the rest by name.
    private var orderedExtensions: [ExtensionStore.Entry] {
        let entries = extensions.entries
        let pinned = extensions.pinnedIDs.compactMap { id in entries.first { $0.extensionID == id } }
        let rest = entries.filter { !extensions.isPinned($0.extensionID) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return pinned + rest
    }

    private var isSecure: Bool { url.hasPrefix("https://") || url.hasPrefix("chrome://") || url.hasPrefix("chrome-extension://") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            actionRow
                .padding(.bottom, 11)
            SiteControlCenterSection(title: "Extensions", hoverText: "Manage", colors: colors, onHeaderClick: actions.manageExtensions) {
                extensionGrid
            }
            .padding(.bottom, 15)
            let siteBoosts = boostsEnabled ? boostHost.map { boosts.boosts(forHost: $0) } ?? [] : []
            if !siteBoosts.isEmpty {
                SiteControlCenterSection(title: "Boosts", hoverText: "Manage", colors: colors, onHeaderClick: actions.manageBoosts) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(siteBoosts) { boost in
                            SiteControlCenterBoostRow(boost: boost, colors: colors, canEdit: actions.isEnabled("editBoostInSiteControlCenter"),
                                                      toggle: { actions.setBoostActive(boost.id, !boost.isActive) },
                                                      edit: { actions.editBoost(boost.id) })
                        }
                    }
                }
                .padding(.bottom, 15)
            }
            SiteControlCenterSection(title: "Settings", hoverText: "Manage", colors: colors, onHeaderClick: actions.siteSettings) {
                settings
            }
            Rectangle().fill(colors.divider).frame(height: 1)
                .padding(.top, 13).padding(.bottom, 12)
            footer
        }
        .padding(.top, 9)
        .padding([.horizontal, .bottom], SiteControlCenterMetrics.inset)
        .frame(width: SiteControlCenterMetrics.width)
        .onAppear {
            siteRules = actions.readSiteRules()
            autoPictureInPictureSiteBlocked = actions.readAutoPictureInPictureBlocked()
        }
    }

    private var actionRow: some View {
        HStack(spacing: SiteControlCenterMetrics.gap) {
            actionButton("square.and.arrow.up", title: "Share", action: actions.share)
            if boostsEnabled {
                actionButton("paintbrush", asset: "boost.sparkle", title: "New Boost",
                             enableID: "newBoostInSiteControlCenter", action: actions.newBoost)
            } else {
                actionButton("link", title: "Copy URL", shortcutID: "copyURL", action: actions.copyURL)
            }
            actionButton("camera", title: "Capture this page", shortcutID: "capturePage", action: actions.capture)
            actionButton("text.viewfinder", title: "Capture the full page", shortcutID: "captureFullPage", action: actions.captureFullPage)
        }
    }

    private func actionButton(_ symbol: String, asset: String? = nil, title: String, shortcutID: String? = nil,
                              enableID: String? = nil, action: @escaping () -> Void) -> some View {
        SiteControlCenterActionButton(symbol: symbol, asset: asset, colors: colors, action: action)
            .disabled(!actions.isEnabled(enableID ?? shortcutID ?? "copyURL"))
            .accessibilityLabel(title)
            .arcTooltip(title, palette: store.focusedSpace.theme.palette,
                        shortcut: shortcutID.flatMap { bindings.validShortcut(for: $0) })
    }

    private var extensionGrid: some View {
        let columns = Array(repeating: GridItem(.fixed(SiteControlCenterMetrics.tile.width), spacing: SiteControlCenterMetrics.gap), count: 4)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: SiteControlCenterMetrics.gap) {
            ForEach(orderedExtensions) { e in
                SiteControlCenterExtensionButton(entry: e, pinned: extensions.isPinned(e.extensionID), colors: colors,
                                                 key: ToolbarActionKey(extensionID: e.extensionID, page: nil, fixed: actionBrowser),
                                                 run: { actions.runExtension(e.extensionID) },
                                                 togglePin: { extensions.setPinned(e.extensionID, !extensions.isPinned(e.extensionID)) })
                    .disabled(!actions.isEnabled("runExtension"))
            }
            SiteControlCenterAddExtensionButton(action: actions.addExtension)
                .disabled(!actions.isEnabled("addExtension"))
        }
    }

    private var settings: some View {
        let developer = store.settings.isDeveloperMode(url: url)
        return VStack(alignment: .leading, spacing: 10) {
            SiteControlCenterSettingRow(symbol: "hammer.fill", title: "Developer Mode", subtitle: developer ? "On" : "Off",
                                        active: developer, colors: colors) { store.settings.toggleDeveloperMode(url: url) }
                .disabled(!actions.isEnabled("toggleDeveloperMode"))
            // Automatic Picture in Picture is blocked when the site blocks it, otherwise
            // when it is globally disabled. The click first clears that global switch,
            // then toggles the site setting allow <-> block. This is how a PiP "Turn off"
            // is re-enabled.
            let pictureInPictureAllowed = !autoPictureInPictureSiteBlocked && store.settings.autoPictureInPicture
            SiteControlCenterSettingRow(symbol: "gearshape.fill", title: "Automatic Picture-In-Picture",
                                        subtitle: pictureInPictureAllowed ? "Allowed" : "Disabled",
                                        active: pictureInPictureAllowed, colors: colors) {
                if !store.settings.autoPictureInPicture { store.settings.autoPictureInPicture = true }
                actions.setAutoPictureInPicture(pictureInPictureAllowed ? .block : .allow)
                autoPictureInPictureSiteBlocked = actions.readAutoPictureInPictureBlocked()
            }
            .disabled(!actions.canSetAutoPictureInPicture() && store.settings.autoPictureInPicture)
            ForEach(siteRules, id: \.type) { rule in
                if let display = SitePermissionSettingDisplay.forOrdinal(rule.type) {
                    SiteControlCenterSettingRow(symbol: display.symbol, title: display.title,
                                                subtitle: rule.value == .allow ? "Allowed" : "Disabled",
                                                active: rule.value == .allow, colors: colors) {
                        actions.setSiteRule(rule)
                        siteRules = actions.readSiteRules()
                    }
                    .disabled(!rule.isEditable)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: isSecure ? "lock.fill" : "lock.open.fill").font(.system(size: 12, weight: .semibold))
                Text(isSecure ? "Secure" : "Not Secure").font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(colors.text)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(colors.footerFill))
            .arcTooltip(isSecure ? "Your connection to this site is secure" : "Your connection to this site is not secure")
            Spacer(minLength: 0)
            SiteControlCenterMoreButton(colors: colors, actions: actions, boostsEnabled: boostsEnabled)
        }
    }
}

/// Arc's site control center palette (dark values sampled from Arc; light ones mirror them).
struct SiteControlCenterColors {
    let dark: Bool
    var palette: SpacePalette? = nil
    var background: Color { palette?.tooltipBackground ?? (dark ? Color(hex: "#272728") : Color(hex: "#F4F4F5")) }
    var text: Color { palette?.textPrimary ?? (dark ? Color(hex: "#DCDCDC") : Color(hex: "#232325")) }
    var header: Color { palette?.textPrimary ?? (dark ? Color(hex: "#D4D4D5") : Color(hex: "#2A2A2C")) }
    var secondary: Color { palette?.textSecondary ?? (dark ? Color(hex: "#979798") : Color(hex: "#6E6E73")) }
    var divider: Color { dark ? .white.opacity(0.1) : .black.opacity(0.1) }
    var footerFill: Color { dark ? Color(hex: "#363536") : .black.opacity(0.05) }
    var moreFill: Color { dark ? Color(hex: "#403F40") : .black.opacity(0.08) }
    /// Pinned badge and active setting circles.
    /// Light themes invert Arc's dark-theme pair: a near-white badge vanishes on light tiles.
    var accent: Color { dark ? Color(hex: "#F0F1FE") : Color(hex: "#232325") }
    var inactive: Color { dark ? Color(hex: "#6A6A6F") : Color(hex: "#C7C7CC") }
    var glyphOnAccent: Color { dark ? Color(hex: "#232325") : .white }
    var glyphOnInactive: Color { dark ? Color(hex: "#232325") : Color(hex: "#3A3A3C") }
    /// WindowTheme.SemanticColorPalette.maxContrastColor (the pin badge).
    var maxContrast: Color { palette?.maxContrast ?? (dark ? .white : .black) }
    func actionFill(hovered: Bool) -> [Color] {
        dark ? [Color(hex: hovered ? "#3C3C3C" : "#363636"), Color(hex: hovered ? "#272727" : "#212121")]
             : [Color(hex: hovered ? "#FFFFFF" : "#FDFDFD"), Color(hex: hovered ? "#F2F2F2" : "#EDEDED")]
    }
    var actionHighlight: Color { dark ? Color(hex: "#69696A") : .white }
    var actionOutline: Color { dark ? Color(hex: "#141115") : .black.opacity(0.14) }
}

/// A titled section; hovering it shows `hoverText` at the header's right end (Arc: "Manage").
private struct SiteControlCenterSection<Content: View>: View {
    let title: String
    let hoverText: String?
    let colors: SiteControlCenterColors
    let onHeaderClick: () -> Void
    @ViewBuilder let content: Content
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                Text(title).font(.system(size: 14, weight: .bold)).foregroundStyle(colors.header)
                Spacer(minLength: 0)
                if let hoverText, hovered {
                    Button(action: onHeaderClick) {
                        Text(hoverText).font(.system(size: 12, weight: .semibold)).foregroundStyle(colors.secondary)
                    }.focusable(false)
                    .buttonStyle(.plain)
                }
            }
            .frame(height: 17)
            content
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

private struct SiteControlCenterActionButton: View {
    let symbol: String
    /// An image of ARC_SiteControlCenter, used in place of the symbol when it loads.
    var asset: String? = nil
    let colors: SiteControlCenterColors
    let action: () -> Void

    @State private var hovered = false

    /// Arc draws these raised: a top-lit gradient, a light top edge and a dark outline.
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button(action: action) {
            Group {
                if let image = asset.flatMap({ CrackIconResources.asset($0, bundle: "ARC_SiteControlCenter") }) {
                    Image(nsImage: image).renderingMode(.template)
                } else {
                    Image(systemName: symbol).font(.system(size: 15, weight: .regular))
                }
            }
            .foregroundStyle(colors.text)
                .frame(width: SiteControlCenterMetrics.tile.width, height: SiteControlCenterMetrics.tile.height)
                .background(shape.fill(LinearGradient(colors: colors.actionFill(hovered: hovered), startPoint: .top, endPoint: .bottom)))
                .overlay(shape.inset(by: 0.5).stroke(LinearGradient(colors: [colors.actionHighlight, .clear], startPoint: .top, endPoint: .center), lineWidth: 1))
                .overlay(shape.stroke(colors.actionOutline, lineWidth: 0.5))
                .contentShape(Rectangle())
        }.focusable(false)
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// An extension tile: a SkeuSecondaryButtonStyle button whose label is a
/// 48 x 32 frame around the extension's toolbar action image, aspect-fit into
/// 16 x 16 -- the engine's icon for the page, badge included. Click runs the
/// action; the badge pins or unpins it ("Pin" / "Unpin"). Arc also layers an
/// alternate-click view (right click) and a focus ring for its keyboard
/// extension picker, neither of which Crack has.
private struct SiteControlCenterExtensionButton: View {
    let entry: ExtensionStore.Entry
    let pinned: Bool
    let colors: SiteControlCenterColors
    let key: ToolbarActionKey
    let run: () -> Void
    let togglePin: () -> Void
    /// Arc's @State the pin overlay reads; set through the delayed animation.
    @State private var hovered = false

    var body: some View {
        Button(action: run) {
            Group {
                ToolbarActionImageView(fallbackIcon: entry.icon, key: key)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 16, height: 16)
            }
            .frame(width: SiteControlCenterMetrics.tile.width, height: SiteControlCenterMetrics.tile.height)
        }.focusable(false)
        .buttonStyle(SkeuSecondaryButtonStyle())
        .arcTooltip(entry.name)
        .accessibilityLabel(entry.name)
        // The pin button overlays the tile's bottom-trailing corner, offset (3, 3),
        // for an extension (not the add tile) while the tile is hovered or the
        // extension is pinned.
        .overlay(alignment: .bottomTrailing) {
            if pinned || hovered {
                SiteControlCenterExtensionPinButton(pinned: pinned, colors: colors, action: togglePin)
                    .offset(x: 3, y: 3)
            }
        }
        // easeInOut 0.12 s, delayed 0.36 s when the pointer enters.
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12).delay(hovering ? 0.36 : 0)) { hovered = hovering }
        }
    }
}

/// The grid's last item: the same button and frame with `plus` at 13 pt
/// semibold in black (light) or white (dark) at 80 %.
private struct SiteControlCenterAddExtensionButton: View {
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Group {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(colorScheme == .dark ? .white.opacity(0.8) : .black.opacity(0.8))
            }
            .frame(width: SiteControlCenterMetrics.tile.width, height: SiteControlCenterMetrics.tile.height)
        }.focusable(false)
        .buttonStyle(SkeuSecondaryButtonStyle())
        .arcTooltip("Add Extension")
        .accessibilityLabel("Add Extension")
    }
}

/// A 14 pt circle of the palette's maxContrastColor (33 % opacity until
/// pinned) with `pin.fill` (8 pt, black weight, turned 33°) cut out of it.
private struct SiteControlCenterExtensionPinButton: View {
    let pinned: Bool
    let colors: SiteControlCenterColors
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "pin.fill")
                .font(.system(size: 8, weight: .black))
                .rotationEffect(.radians(0.5759586531581288))
                .frame(width: 14, height: 14)
                .foregroundColor(.white)
                .blendMode(.destinationOut)
                .background(pinned ? colors.maxContrast : colors.maxContrast.opacity(0.33))
                .compositingGroup()
                .clipShape(Circle())
                .contentShape(Circle())
        }.focusable(false)
        .buttonStyle(.plain)
        .accessibilityLabel(pinned ? "Unpin" : "Pin")
        .arcTooltip(pinned ? "Unpin" : "Pin")
    }
}

private struct SiteControlCenterSettingRow: View {
    let symbol: String
    let title: String
    let subtitle: String
    let active: Bool
    let colors: SiteControlCenterColors
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(active ? colors.glyphOnAccent : colors.glyphOnInactive)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(active ? colors.accent : colors.inactive))
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(colors.text)
                        .lineLimit(1).truncationMode(.tail)
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(colors.secondary)
                }
                Spacer(minLength: 0)
            }
            .frame(width: 208, height: 33, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(hovered ? 0.85 : 1)
        }.focusable(false)
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("\(title), \(subtitle)")
    }
}

/// One Boost of the page's host (Arc's SiteControlCenterBoostView, 216×33): the row toggles it and the
/// popover stays open; hovering shows a 14 pt chevron that opens its editor.
private struct SiteControlCenterBoostRow: View {
    let boost: Boost
    let colors: SiteControlCenterColors
    let canEdit: Bool
    let toggle: () -> Void
    let edit: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Group {
                        if let image = CrackIconResources.asset("boost.sparkle.fill", bundle: "ARC_SiteControlCenter") {
                            Image(nsImage: image).renderingMode(.template)
                        } else {
                            Image(systemName: "paintbrush.fill").font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .foregroundStyle(boost.isActive ? colors.glyphOnAccent : colors.glyphOnInactive)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(boost.isActive ? colors.accent : colors.inactive))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(boost.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(colors.text)
                            .lineLimit(1).truncationMode(.tail)
                        Text(boost.isActive ? "Enabled" : "Disabled").font(.system(size: 13)).foregroundStyle(colors.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: 33, alignment: .leading)
                .contentShape(Rectangle())
            }.focusable(false)
            .buttonStyle(.plain)
            .accessibilityLabel("\(boost.title), \(boost.isActive ? "Enabled" : "Disabled")")
            if hovered, canEdit {
                Button(action: edit) {
                    Image(systemName: "chevron.right").font(.system(size: 14, weight: .regular)).foregroundStyle(colors.text)
                        .frame(width: 24, height: 33)
                        .contentShape(Rectangle())
                }.focusable(false)
                .buttonStyle(.plain)
                .accessibilityLabel("Edit \(boost.title)")
            }
        }
        .frame(width: 216, height: 33, alignment: .leading)
        .onHover { hovered = $0 }
    }
}

/// Arc's footer "…": Clear Cache, Clear Cookies, the two Boost items while Boosts are on,
/// Manage Extensions, Add Extension, All Site Settings.
private struct SiteControlCenterMoreButton: View {
    let colors: SiteControlCenterColors
    let actions: SiteControlCenterActions
    var boostsEnabled = false
    @State private var hovered = false

    var body: some View {
        Button(action: showMenu) {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold)).foregroundStyle(colors.text)
                .frame(width: 32, height: 32)
                .background(Circle().fill(colors.moreFill).brightness(hovered ? 0.04 : 0))
                .contentShape(Circle())
        }.focusable(false)
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .arcTooltip("More")
        .accessibilityLabel("More")
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ id: String, _ action: @escaping () -> Void) {
            let item = BlockMenuItem(title: title) { if actions.isEnabled(id) { action() } }
            item.isEnabled = actions.isEnabled(id)
            menu.addItem(item)
        }
        add("Clear Cache", "clearCache", actions.clearCache)
        add("Clear Cookies", "clearCookies", actions.clearCookies)
        if boostsEnabled {
            menu.addItem(.separator())
            add("Manage Boosts…", "viewBoosts", actions.manageBoosts)
            add("New Boost…", "newBoostInSiteControlCenter", actions.newBoost)
        }
        menu.addItem(.separator())
        add("Manage Extensions", "manageExtensions", actions.manageExtensions)
        add("Add Extension", "addExtension", actions.addExtension)
        menu.addItem(.separator())
        add("All Site Settings…", "siteSettings", actions.siteSettings)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

private final class BlockMenuItem: NSMenuItem {
    private let block: () -> Void
    init(title: String, action: @escaping () -> Void) {
        block = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { block() }
}

/// Shows the Site Control Center in an NSPopover under a toolbar or pill button.
@MainActor
final class SiteControlCenterPopover: NSObject, NSPopoverDelegate {
    private var popover: NSPopover?

    var isShown: Bool { popover?.isShown == true }

    func show(relativeTo rect: NSRect, of view: NSView, url: String, dark: Bool, store: SidebarStore, bindings: KeyBindingRegistry,
              boostHost: String? = nil, boostsEnabled: Bool = false, browser: CrackBrowser? = nil,
              actions: SiteControlCenterActions) {
        if let popover, popover.isShown { popover.performClose(nil); return }
        let p = NSPopover()
        p.behavior = .transient
        p.animates = true
        p.delegate = self
        p.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        var acts = actions
        // Every action ends the popover, as in Arc (pinning keeps it open).
        func closing(_ f: @escaping () -> Void) -> () -> Void { { [weak p] in Self.end(p); f() } }
        acts.share = closing(actions.share)
        acts.copyURL = closing(actions.copyURL)
        acts.newBoost = closing(actions.newBoost)
        acts.manageBoosts = closing(actions.manageBoosts)
        acts.editBoost = { [weak p] id in Self.end(p); actions.editBoost(id) }
        acts.capture = closing(actions.capture)
        acts.captureFullPage = closing(actions.captureFullPage)
        acts.runExtension = { [weak p] id in Self.end(p); actions.runExtension(id) }
        acts.addExtension = closing(actions.addExtension)
        acts.manageExtensions = closing(actions.manageExtensions)
        acts.siteSettings = closing(actions.siteSettings)
        acts.clearCache = closing(actions.clearCache)
        acts.clearCookies = closing(actions.clearCookies)
        let root = SiteControlCenterView(url: url, dark: dark, boostHost: boostHost, boostsEnabled: boostsEnabled,
                                         actionBrowser: browser, actions: acts)
            .environment(store).environment(bindings)
            .background(store.focusedSpace.theme.palette.tooltipBackground)
        let host = NSHostingController(rootView: AnyView(root.focusEffectDisabled()))
        host.sizingOptions = [.preferredContentSize]
        p.contentViewController = host
        popover = p
        p.show(relativeTo: rect, of: view, preferredEdge: .minY)
    }

    func close() { Self.end(popover) }

    /// A control's arcTooltip starts fading on mouse down and is still a child
    /// window of the popover's window when the button's action runs; NSPopover
    /// does not close while it has one (for example an extension tile whose
    /// tooltip was showing), so the tooltip goes first.
    private static func end(_ popover: NSPopover?) {
        guard let popover else { return }
        if let window = popover.contentViewController?.view.window {
            for child in window.childWindows ?? [] {
                window.removeChildWindow(child)
                child.orderOut(nil)
            }
        }
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) { popover = nil }
}
