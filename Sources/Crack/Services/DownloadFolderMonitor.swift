import Foundation
import Security
import UniformTypeIdentifiers

/// The folders this build may watch without macOS asking first. macOS ties
/// folder access to the app's code-signing requirement, so a record made by a
/// differently signed build counts as empty: reading such a folder while the
/// app launches would put a permission dialog in front of the first window.
struct DownloadFolderAccess: Codable, Equatable {
    var requirement: String
    /// Profile download folders that received a finished download.
    var downloads: Set<String> = []
    /// The screenshot folder, recorded when the user turns screenshots on.
    var captures: String?
    /// The user or macOS refused the download folders. Finished downloads stop
    /// asking, in later builds too; the setting asks again.
    var downloadsDeclined = false

    /// The record as it applies to the running build.
    func valid(for requirement: String) -> DownloadFolderAccess {
        !requirement.isEmpty && self.requirement == requirement ? self
            : .init(requirement: requirement, downloadsDeclined: downloadsDeclined)
    }

    /// The folders to watch. A download folder lists every file, so screenshots
    /// saved there need no second query.
    func queries(profileFolders: [URL: UUID], captureFolder: URL?,
                 captureProfile: UUID) -> [URL: DownloadFolderQuery] {
        var queries: [URL: DownloadFolderQuery] = [:]
        for (folder, profileID) in profileFolders where downloads.contains(folder.path) {
            queries[folder] = .init(profileID: profileID, capturesOnly: false)
        }
        if let captureFolder, captures == captureFolder.path, queries[captureFolder] == nil {
            queries[captureFolder] = .init(profileID: captureProfile, capturesOnly: true)
        }
        return queries
    }

    /// The folders that `access` still contains.
    func limited(to access: DownloadFolderAccess) -> DownloadFolderAccess {
        .init(requirement: access.requirement, downloads: downloads.intersection(access.downloads),
              captures: captures == access.captures ? captures : nil,
              downloadsDeclined: access.downloadsDeclined)
    }

    /// Forgets a folder after macOS refused it.
    mutating func forget(_ folder: URL, capturesOnly: Bool) {
        if capturesOnly {
            captures = nil
        } else {
            downloads.remove(folder.path)
            downloadsDeclined = true
        }
    }

    /// Whether macOS asks the user before an app reads `folder`: the Desktop,
    /// Documents and Downloads folders, cloud storage and other volumes.
    static func needsPermission(_ folder: URL) -> Bool {
        let path = folder.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        let roots = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage"]
            .map { home + "/" + $0 } + ["/Volumes"]
        return roots.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// The running app's designated requirement. An ad-hoc signature's
    /// requirement is its code hash, which differs in every build; a signing
    /// certificate's requirement is shared by every build signed with it.
    static func currentRequirement() -> String {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return "" }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return "" }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess,
              let requirement else { return "" }
        var text: CFString?
        guard SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text else { return "" }
        return text as String
    }
}

/// What Crack explains to the user before macOS asks for a folder.
struct DownloadFolderQuestion: Equatable {
    enum Purpose {
        case downloads, captures
        /// Looking into a file in a folder that is not a Profile's download folder.
        case preview
    }
    let purpose: Purpose
    let folders: [URL]
    /// Asked by a switch in Settings rather than by a finished download.
    let fromSettings: Bool
}

struct DownloadFolderQuery: Equatable {
    let profileID: UUID
    let capturesOnly: Bool

    static func captureDirectory() -> URL? {
        if ProcessInfo.processInfo.environment["CRACK_DATA_DIR"] != nil
            || Bundle.main.object(forInfoDictionaryKey: "CRACKIsolatedDataSubdirectory") != nil {
            return AppPaths.supportDir.appendingPathComponent("FixtureCaptures", isDirectory: true)
        }
        let location = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
            ?? "~/Desktop"
        return URL(fileURLWithPath: (location as NSString).expandingTildeInPath,
                   isDirectory: true).standardizedFileURL
    }
}

/// Reports a folder's files now and after every change. The folder is opened on
/// the monitor's own queue: macOS holds that call while its permission dialog is
/// open, and neither the main thread nor another monitor may wait for it.
final class DownloadFolderMonitor: @unchecked Sendable {
    struct File: Sendable {
        let url: URL
        let date: Date
    }

    enum Update: Sendable {
        case files([File])
        /// macOS or the folder's permissions refused access.
        case denied
        /// The folder is missing, or was moved or deleted.
        case unavailable
    }

    let token: UUID
    private let folder: URL
    private let capturesOnly: Bool
    private let receive: @MainActor (Update) -> Void
    private let queue = DispatchQueue(label: "com.mayjunejuly.crack.download-folder", qos: .utility)
    /// Set on `queue`.
    private var source: DispatchSourceFileSystemObject?

    init(folder: URL, token: UUID, capturesOnly: Bool, receive: @escaping @MainActor (Update) -> Void) {
        self.folder = folder
        self.token = token
        self.capturesOnly = capturesOnly
        self.receive = receive
        queue.async { [weak self] in self?.start() }
    }

    private func start() {
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else {
            report(errno == EPERM || errno == EACCES ? .denied : .unavailable)
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                                                               eventMask: [.write, .delete, .rename],
                                                               queue: queue)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in
            guard let self, let source = self.source else { return }
            if source.data.intersection([.delete, .rename]).isEmpty { self.scan() }
            else { self.stop(.unavailable) }
        }
        self.source = source
        source.resume()
        scan()
    }

    private func scan() {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isPackageKey]
        let urls: [URL]
        do {
            // The listing refuses a folder that is itself a symbolic link.
            urls = try FileManager.default.contentsOfDirectory(
                at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        } catch {
            stop((error as? CocoaError)?.code == .fileReadNoPermission ? .denied : .unavailable)
            return
        }
        report(.files(urls.compactMap { url -> File? in
            guard !["crdownload", "download"].contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true || values.isPackage == true,
                  let date = values.contentModificationDate else { return nil }
            if capturesOnly && !Self.isSystemCapture(url) { return nil }
            return File(url: url, date: date)
        }))
    }

    private func stop(_ update: Update) {
        source?.cancel()
        source = nil
        report(update)
    }

    private func report(_ update: Update) {
        let receive = receive
        DispatchQueue.main.async { receive(update) }
    }

    private static func isSystemCapture(_ url: URL) -> Bool {
        // Arc tests membership of this key in NSFileExtendedAttributes; it
        // does not classify screenshots using localized filenames.
        guard listxattr(url.path, nil, 0, 0) >= 0 else { return false }
        if getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) >= 0 {
            return true
        }
        // Arc's companion recording flag accepts a movie only when it has
        // no download-origin metadata.
        guard getxattr(url.path, "com.apple.metadata:kMDItemWhereFroms", nil, 0, 0, 0) < 0 else {
            return false
        }
        // Fall back to an extension-derived data type when resource values do not
        // supply a type, as Arc's URL type helper does.
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension, conformingTo: .data)
        return type?.conforms(to: .movie) == true
    }

    deinit { source?.cancel() }
}
