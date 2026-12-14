import AppKit

extension BrowserDialogConfiguration {
    /// Crack-specific: explains a folder permission before macOS asks for it.
    /// Cancel means macOS is not asked.
    static func folderAccess(_ question: DownloadFolderQuestion, appName: String, appIcon: NSImage?) -> Self {
        let names = question.folders.map { "“\($0.lastPathComponent)”" }
        let list = names.count < 2 ? names.joined()
            : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        let title: String, purpose: String
        var next = " You can change this in Settings under General."
        switch question.purpose {
        case .downloads:
            title = "Show new files from \(list)?"
            purpose = "\(appName) can list new files there next to your recent downloads, at the Library button, and show previews of them. Downloading works either way."
        case .captures:
            title = "Show new screenshots?"
            purpose = "macOS saves them in \(list). \(appName) can show new ones next to your recent downloads, at the Library button."
        case .preview:
            title = "Preview files in \(list)?"
            purpose = "\(appName) has to read the folder to show what is in its files."
            next = ""
        }
        return Self(title: title,
                    message: purpose + " Nothing leaves your Mac.\n\nIf you continue, macOS asks you to allow access to the folder." + next,
                    picture: appIcon.map { BrowserDialogPicture(image: $0) },
                    primaryTitle: "Continue", cancelTitle: "No Thanks")
    }
}
