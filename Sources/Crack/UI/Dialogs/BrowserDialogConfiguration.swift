import AppKit

/// Arc's dialog response roles. These are UI actions, not engine result
/// integers: the transport must map them to each request's own callback contract.
enum BrowserDialogResponse: Int, Equatable {
    case primary = 0
    /// The primary button was clicked with the suppression checkbox ticked.
    case alwaysConfirm = 1
    case cancel = 2
    case auxiliary = 3
}

enum BrowserDialogContent: Equatable {
    case standard
    /// Arc retains the optional permission list, including nil versus [].
    case extensionInstall(permissions: [String]?)
    /// One line of text under the title, prefilled and selected. The primary
    /// action stays enabled while `isValidWhenEmpty || !text.isEmpty` (the raw
    /// text, not trimmed).
    case textInput(initial: String, placeholder: String? = nil, isValidWhenEmpty: Bool = true)
}

enum BrowserDialogSymbolStyle {
    case button
    case graphic
}

/// A dialog picture: a 62 pt continuous 13 pt rounded tile filled with
/// `background`, shadowed with PopoverLogoShadow (radius 3, y 1) when
/// `hasShadow`, under the resizable image framed to `imageHeight`.
struct BrowserDialogPicture {
    var image: NSImage
    var hasShadow = true
    var imageHeight: CGFloat = BrowserDialogMetrics.pictureDimension
    var background: NSColor = .clear
}

struct BrowserDialogConfiguration {
    var title: String
    var message: String?
    var icon: NSImage?
    var picture: BrowserDialogPicture?
    var symbolName: String?
    var symbolStyle: BrowserDialogSymbolStyle
    var content: BrowserDialogContent
    var primaryTitle: String
    var cancelTitle: String?
    var auxiliaryTitle: String?
    /// Dialogs.SuppressionCheckbox label, shown at the leading edge of the footer.
    var suppressionTitle: String?
    var isDestructive: Bool
    var isValid: Bool
    /// Dialogs.DialogDisplayOptions.dialogWidth; Arc's default is 450.
    var width: CGFloat

    init(title: String, message: String? = nil, icon: NSImage? = nil, picture: BrowserDialogPicture? = nil,
         symbolName: String? = nil, symbolStyle: BrowserDialogSymbolStyle = .button,
         content: BrowserDialogContent = .standard,
         primaryTitle: String, cancelTitle: String? = "Cancel",
         auxiliaryTitle: String? = nil, suppressionTitle: String? = nil, isDestructive: Bool = false,
         isValid: Bool = true, width: CGFloat = BrowserDialogMetrics.width) {
        self.title = title
        self.message = message
        self.icon = icon
        self.picture = picture
        self.symbolName = symbolName
        self.symbolStyle = symbolStyle
        self.content = content
        self.primaryTitle = primaryTitle
        self.cancelTitle = cancelTitle
        self.auxiliaryTitle = auxiliaryTitle
        self.suppressionTitle = suppressionTitle
        self.isDestructive = isDestructive
        self.isValid = isValid
        self.width = width
    }

    static func extensionInstallation(name: String, permissions: [String]?, icon: NSImage?) -> Self {
        Self(title: "Add the “\(name)” extension to Crack?", icon: icon,
             symbolName: "puzzlepiece.extension.fill", symbolStyle: .graphic,
             content: .extensionInstall(permissions: permissions), primaryTitle: "Add Extension")
    }

    /// Crack presentation, not Arc behavior: the install prompt's extension
    /// picture, title and buttons. Standard content, because the install prompt's
    /// permission area would state "requires no special permissions", which does
    /// not apply to removal.
    static func extensionUninstallation(name: String, icon: NSImage? = nil) -> Self {
        Self(title: "Remove “\(name)” extension from Crack?", icon: icon,
             symbolName: "puzzlepiece.extension.fill", symbolStyle: .graphic,
             primaryTitle: "Remove Extension")
    }

    static func extensionPermissions(name: String, permissions: [String]?, icon: NSImage?) -> Self {
        Self(title: "The extension \(name) has requested additional permissions", icon: icon,
             symbolName: "puzzlepiece.extension.fill", symbolStyle: .graphic,
             content: .extensionInstall(permissions: permissions), primaryTitle: "Allow", cancelTitle: "Deny")
    }

    static func savePassword(title: String = "Save this password?", icon: NSImage? = nil) -> Self {
        Self(title: title, message: "That way, it’ll be auto-filled next time", icon: icon,
             symbolName: "key.fill",
             primaryTitle: "Save", cancelTitle: "No", auxiliaryTitle: "Never on this site")
    }

    static func saveCreditCard(icon: NSImage? = nil) -> Self {
        Self(title: "Save this card?", message: "That way, it can be auto-filled next time", icon: icon,
             symbolName: "creditcard.fill",
             primaryTitle: "Save", cancelTitle: "Not Now")
    }

    static func saveAddress(icon: NSImage? = nil) -> Self {
        Self(title: "Save Address?", message: "Saved addresses will appear in auto-fill next time you order something.",
             icon: icon, symbolName: "house.fill", primaryTitle: "Save", cancelTitle: "No Thanks")
    }

    static func devTools(title: String, message: String) -> Self {
        Self(title: title, message: message, symbolName: "wrench.and.screwdriver",
             primaryTitle: "Allow", cancelTitle: "Deny")
    }

    /// "Edit Pinned URL" text input, 393 pt wide, with the tab's favicon (62 pt,
    /// shadowed, clear tile) when there is one.
    static func editPinnedURL(_ url: String, favicon: NSImage?) -> Self {
        Self(title: "Edit Pinned URL", message: "This is what opens first when you click this tab or its favicon.",
             picture: favicon.map { BrowserDialogPicture(image: $0) },
             content: .textInput(initial: url, placeholder: "Enter a URL…", isValidWhenEmpty: false),
             primaryTitle: "Save", width: 393)
    }

    /// The default app picture, a destructive Delete and Cancel.
    static func deleteSpace(named title: String, appPicture: NSImage?) -> Self {
        Self(title: "Delete your “\(title)” Space?", message: "This will archive all the tabs and folders inside it.",
             picture: appPicture.map { BrowserDialogPicture(image: $0) },
             primaryTitle: "Delete", isDestructive: true)
    }

    /// Crack-specific (Arc has no Space archive), on the same Dialogs sheet and
    /// app picture as Delete Space. Archive is not destructive: the Space comes
    /// back from the Library as it was.
    static func archiveSpace(named title: String, appPicture: NSImage?) -> Self {
        Self(title: "Archive your “\(title)” Space?",
             message: "It leaves Crack until you restore it from the Library. Its tabs and folders are kept, and Favorites stay with the Profile.",
             picture: appPicture.map { BrowserDialogPicture(image: $0) },
             primaryTitle: "Archive")
    }

    /// Crack-specific: permanently deletes an archived Space from the Library.
    /// Unlike Delete Space, nothing goes to Archived Tabs.
    static func deleteArchivedSpace(named title: String, appPicture: NSImage?) -> Self {
        Self(title: "Permanently delete your “\(title)” Space?",
             message: "Its tabs and folders are deleted with it and won’t appear in Archived Tabs. This can’t be undone.",
             picture: appPicture.map { BrowserDialogPicture(image: $0) },
             primaryTitle: "Delete Permanently", isDestructive: true)
    }

    /// Crack-specific: an archived Space could not be put back. Nothing was
    /// changed, so there is only a button to dismiss.
    static func archivedSpaceRestoreFailed(named title: String, reason: String, appPicture: NSImage?) -> Self {
        Self(title: "Can’t restore your “\(title)” Space", message: reason,
             picture: appPicture.map { BrowserDialogPicture(image: $0) },
             primaryTitle: "OK", cancelTitle: nil)
    }

    /// No icon, the current name prefilled, and an empty name still confirms.
    static func renameSpace(named title: String) -> Self {
        Self(title: "Rename “\(title)”", content: .textInput(initial: title, isValidWhenEmpty: true),
             primaryTitle: "Rename")
    }

    /// "Quit <app>?" with the app's icon and no message. "Quit, and don’t ask
    /// again" is the auxiliary button; there is no suppression checkbox. Arc's
    /// dialog shows that leading button.
    static func quit(appName: String, appIcon: NSImage?) -> Self {
        Self(title: "Quit \(appName)?", picture: appIcon.map { BrowserDialogPicture(image: $0) },
             primaryTitle: "Quit", auxiliaryTitle: "Quit, and don’t ask again")
    }

    /// Shown when a page's location request was allowed but macOS has refused
    /// the app's location permission: the app picture, a button that opens
    /// the system's location settings, and "Never Mind".
    static func locationPermissionNeeded(appName: String, appIcon: NSImage?) -> Self {
        Self(title: "\(appName) Needs Location Permission",
             message: "You need to open System Preferences to give \(appName) permission to use your location.",
             picture: appIcon.map { BrowserDialogPicture(image: $0) },
             primaryTitle: "Open System Preferences", cancelTitle: "Never Mind")
    }

    /// The folder's name when exactly one folder with pages is being deleted,
    /// otherwise "Are you sure?"; the default app picture, a destructive
    /// "Delete Folder" and Cancel.
    static func deleteFolder(named title: String?, appPicture: NSImage?) -> Self {
        Self(title: title.map { "Delete your “\($0)” folder?" } ?? "Are you sure?",
             message: "Deleting this folder will archive the tabs inside it.",
             picture: appPicture.map { BrowserDialogPicture(image: $0) },
             primaryTitle: "Delete Folder", isDestructive: true)
    }

    /// Shown when quitting while a download is in progress. Crack uses its own
    /// download glyph.
    static func downloadsInProgress(appName: String) -> Self {
        Self(title: "Downloads in progress",
             message: "There are downloads in progress. Closing the application will cancel them.",
             symbolName: "arrow.down.circle.fill", primaryTitle: "Close \(appName)", cancelTitle: "Keep browsing")
    }

    /// Favorite ▸ Rename and the command bar's Rename Tab: no icon, the tab's
    /// title prefilled, and an empty name cannot be confirmed.
    static func renameTab(_ title: String) -> Self {
        Self(title: "Rename Tab…",
             content: .textInput(initial: title, placeholder: "Keep it short and sweet!", isValidWhenEmpty: false),
             primaryTitle: "Rename")
    }

    /// New Folder and Move to New Folder: no icon, an empty field, and an empty
    /// name cannot be confirmed.
    static func newFolder() -> Self {
        Self(title: "New Folder…",
             content: .textInput(initial: "", placeholder: "What are you organizing?", isValidWhenEmpty: false),
             primaryTitle: "Create")
    }
}

/// Arc's dialog metrics.
enum BrowserDialogMetrics {
    static let width: CGFloat = 450
    static let contentPadding: CGFloat = 38
    static let footerPadding: CGFloat = 28
    static let titleSize: CGFloat = 18
    static let titleTopPadding: CGFloat = 17
    static let titleBottomPadding: CGFloat = 8
    static let pictureDimension: CGFloat = 62
    static let pictureCornerRadius: CGFloat = 13
    static let extensionTitleSize: CGFloat = 18
    static let extensionBottomPadding: CGFloat = 8
    static let standardBottomPadding: CGFloat = 22
    static let buttonHorizontalPadding: CGFloat = 12
    static let buttonVerticalPadding: CGFloat = 10
    static let buttonHeight: CGFloat = 36
    static let buttonCornerRadius: CGFloat = 6
    static let keyHintSize: CGFloat = 11
    static let keyHintHorizontalPadding: CGFloat = 6
    static let keyHintVerticalPadding: CGFloat = 3
    static let keyHintCornerRadius: CGFloat = 4
    /// The footer's leading inset grows by 10 when the suppression checkbox exists.
    static let suppressionLeadingPadding: CGFloat = 10
    static let suppressionFontSize: CGFloat = 14
    static let pictureShadowRadius: CGFloat = 3
    static let pictureShadowY: CGFloat = 1
}
