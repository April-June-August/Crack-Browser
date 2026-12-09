import AppKit
import CrackCEF
import Observation
import UniformTypeIdentifiers

struct DownloadEntry: Codable, Identifiable, Equatable {
    enum State: Codable {
        case inProgress, complete, cancelled, interrupted
    }

    enum Action {
        case pause, resume, cancel, remove, open, reveal, copy, trash, openWhenFinished
    }

    let id: UUID
    let profileID: UUID
    let startedAt: Date
    var url: String
    var sourceURL = ""
    var mimeType = ""
    var path: String
    var name: String
    var state: State
    var receivedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var percent = -1
    var speed: Int64 = 0
    var isPaused = false
    var canResume = false
    var openWhenFinished = false
    var fileExists = false
    var isFolderItem = false
    /// Arc keeps incognito downloads in the same download list, marked as
    /// incognito. Crack keeps them in memory only.
    var isIncognito = false

    var fileURL: URL? { path.isEmpty ? nil : URL(fileURLWithPath: path) }

    private enum CodingKeys: String, CodingKey {
        case id, profileID, startedAt, url, sourceURL, mimeType, path, name, state, receivedBytes, totalBytes,
             percent, speed, isPaused, canResume, openWhenFinished, fileExists, isFolderItem
    }
}

/// Every browser window shares one download center. Incognito downloads are
/// listed with the others but never saved.
@MainActor
@Observable
final class DownloadCenter {
    private struct RuntimeID: Hashable {
        let profileID: UUID
        let sourceBrowserID: Int32
        let identifier: UInt32
    }

    private(set) var entries: [DownloadEntry]
    private(set) var folderEntries: [DownloadEntry] = []
    @ObservationIgnored private let history: JSONStore<[DownloadEntry]>
    @ObservationIgnored private var ids: [RuntimeID: UUID] = [:]
    @ObservationIgnored private var controls: [UUID: CrackDownloadInfo] = [:]
    @ObservationIgnored private var transferObservations: [UUID: CrackDownloadObservation] = [:]
    @ObservationIgnored private var folderMonitors: [URL: DownloadFolderMonitor] = [:]
    @ObservationIgnored private var filesByFolder: [URL: [DownloadEntry]] = [:]
    @ObservationIgnored private var folderQueries: [URL: DownloadFolderQuery] = [:]

    init(persistent: Bool) {
        history = JSONStore("downloads.json", persistent: persistent)
        entries = history.load { [] }.map { entry in
            var entry = entry
            // CEF callbacks are process-local. There is no live control to
            // attach to a transfer left running when this process exited.
            if entry.state == .inProgress { entry.state = .interrupted }
            entry.isPaused = false
            entry.canResume = false
            entry.openWhenFinished = false
            return entry
        }.sorted { $0.startedAt > $1.startedAt }
    }

    @discardableResult
    func update(_ download: CrackDownloadInfo, profileID: UUID, isIncognito: Bool = false) -> DownloadEntry? {
        let runtimeID = RuntimeID(profileID: profileID, sourceBrowserID: download.sourceBrowserID,
                                  identifier: download.identifier)
        let id = ids[runtimeID] ?? UUID()
        let index = entries.firstIndex { $0.id == id }
        // A late update must not recreate a transfer that was removed.
        if ids[runtimeID] != nil, index == nil { return nil }
        ids[runtimeID] = id

        var entry = index.map { entries[$0] }
            ?? DownloadEntry(id: id, profileID: profileID, startedAt: download.startDate ?? Date(),
                             url: download.url, path: "", name: "", state: .inProgress, isIncognito: isIncognito)
        entry.url = download.url
        if let source = download.pageURL ?? download.sourceURL { entry.sourceURL = source }
        if let mime = download.mimeType { entry.mimeType = mime }
        if !download.fullPath.isEmpty { entry.path = download.fullPath }
        // During a transfer, the full path can be a temporary Chromium file.
        if download.state == .complete, let file = entry.fileURL {
            entry.name = file.lastPathComponent
        } else if !download.suggestedName.isEmpty {
            entry.name = download.suggestedName
        }
        entry.receivedBytes = download.receivedBytes
        entry.totalBytes = download.totalBytes
        entry.percent = download.percent
        entry.speed = download.currentSpeed
        entry.isPaused = download.isPaused
        entry.canResume = download.canResume
        switch download.state {
        case .inProgress: entry.state = .inProgress
        case .complete: entry.state = .complete
        case .cancelled: entry.state = .cancelled
        default: entry.state = .interrupted
        }
        entry.fileExists = entry.state == .complete && entry.fileURL != nil
        if entry.state == .inProgress || entry.canResume {
            controls[id] = download
            if transferObservations[id] == nil, CrackCEFRuntime.hasDetachedDownloadTransport() {
                transferObservations[id] = download.observeTransferUpdates { [weak self] snapshot in
                    guard let self else { return }
                    if let snapshot {
                        self.update(snapshot, profileID: profileID)
                    } else {
                        self.transferObservations[id] = nil
                        self.controls[id] = nil
                    }
                }
            }
        } else {
            controls[id] = nil
            if entry.state != .interrupted { transferObservations[id] = nil }
        }
        let shouldOpen = entry.state == .complete && entry.openWhenFinished
        if entry.state != .inProgress { entry.openWhenFinished = false }
        guard index.map({ entries[$0] != entry }) ?? true else { return nil }
        if let index { entries[index] = entry }
        else { entries.insert(entry, at: 0) }
        if entry.state != .inProgress || index == nil { history.save(savedEntries) }
        if shouldOpen { perform(.open, on: entry) }
        return index == nil ? entry : nil
    }

    func monitorFolders(for profiles: [BrowserProfile]) {
        let standard = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        var queries: [URL: DownloadFolderQuery] = [:]
        for profile in profiles.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            let url = profile.downloadDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? standard
            if let url { queries[url.standardizedFileURL] = .init(profileID: profile.id, capturesOnly: false) }
        }
        // Arc's Screenshots and Screen Recordings source resolves the system
        // screencapture location, then filters this folder by capture metadata.
        if let captures = DownloadFolderQuery.captureDirectory(), queries[captures] == nil {
            queries[captures] = .init(profileID: profiles.first?.id ?? BrowserProfile.defaultID,
                                     capturesOnly: true)
        }
        let obsolete = folderMonitors.keys.filter { folderQueries[$0] != queries[$0] }
        for folder in obsolete {
            folderMonitors.removeValue(forKey: folder)
            filesByFolder.removeValue(forKey: folder)
        }
        folderQueries = queries
        if !obsolete.isEmpty { publishFolderEntries() }
        for (folder, query) in queries where folderMonitors[folder] == nil {
            let token = UUID()
            folderMonitors[folder] = DownloadFolderMonitor(folder: folder, token: token,
                                                            capturesOnly: query.capturesOnly) { [weak self] files, invalidated in
                guard let self, self.folderMonitors[folder]?.token == token else { return }
                if invalidated { self.folderMonitors.removeValue(forKey: folder) }
                let previous = Dictionary(uniqueKeysWithValues: (self.filesByFolder[folder] ?? []).map { ($0.path, $0) })
                self.filesByFolder[folder] = files.map { file in
                    DownloadEntry(id: previous[file.url.path]?.id ?? UUID(), profileID: query.profileID,
                                  startedAt: file.date, url: "", path: file.url.path,
                                  name: file.url.lastPathComponent, state: .complete,
                                  percent: 100, fileExists: true, isFolderItem: true)
                }
                self.publishFolderEntries()
            }
        }
    }

    private func publishFolderEntries() {
        let files = filesByFolder.values.flatMap { $0 }.sorted { $0.startedAt > $1.startedAt }
        if files != folderEntries { folderEntries = files }
    }

    func refreshFileAvailability() {
        var updated = entries
        for index in updated.indices where updated[index].state == .complete {
            let entry = updated[index]
            updated[index].fileExists = !entry.path.isEmpty && FileManager.default.fileExists(atPath: entry.path)
        }
        if updated != entries { entries = updated }
    }

    func flush() { history.saveNow(savedEntries) }

    private var savedEntries: [DownloadEntry] { entries.filter { !$0.isIncognito } }

    /// Asks the download list whether any transfer is still running (paused
    /// transfers included) before quitting.
    var hasDownloadsInProgress: Bool { entries.contains { $0.state == .inProgress } }

    func perform(_ action: DownloadEntry.Action, on item: DownloadEntry) {
        let index = entries.firstIndex { $0.id == item.id }
        let entry = index.map { entries[$0] } ?? item
        switch action {
        case .pause: controls[entry.id]?.pause()
        case .resume: controls[entry.id]?.resume()
        case .cancel: controls[entry.id]?.cancel()
        case .remove:
            guard let index, entry.state != .inProgress else { return }
            entries.remove(at: index)
            controls[entry.id] = nil
            transferObservations[entry.id] = nil
            history.save(savedEntries)
        case .openWhenFinished:
            guard let index, entry.state == .inProgress else { return }
            entries[index].openWhenFinished.toggle()
        case .open, .reveal, .copy, .trash:
            guard entry.state == .complete, let file = entry.fileURL,
                  FileManager.default.fileExists(atPath: file.path) else {
                refreshFileAvailability()
                return
            }
            switch action {
            case .open: NSWorkspace.shared.open(file)
            case .reveal: NSWorkspace.shared.activateFileViewerSelecting([file])
            case .copy:
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([file as NSURL])
            case .trash:
                NSWorkspace.shared.recycle([file]) { [weak self] _, _ in
                    Task { @MainActor in self?.refreshFileAvailability() }
                }
            default: break
            }
        }
    }
}

private struct DownloadFolderQuery: Equatable {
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

private final class DownloadFolderMonitor {
    struct File: Sendable {
        let url: URL
        let date: Date
    }

    let token: UUID
    private let source: DispatchSourceFileSystemObject
    private static let queue = DispatchQueue(label: "com.mayjunejuly.crack.download-folders", qos: .utility)

    init?(folder: URL, token: UUID, capturesOnly: Bool, receive: @escaping @MainActor ([File], Bool) -> Void) {
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        self.token = token
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                                                               eventMask: [.write, .delete, .rename],
                                                               queue: Self.queue)
        self.source = source
        source.setCancelHandler { close(fd) }
        let scan: (Bool) -> Void = { invalidated in
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isPackageKey]
            let urls = invalidated ? [] : (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
            let files = urls.compactMap { url -> File? in
                guard !["crdownload", "download"].contains(url.pathExtension.lowercased()),
                      let values = try? url.resourceValues(forKeys: keys),
                      values.isRegularFile == true || values.isPackage == true,
                      let date = values.contentModificationDate else { return nil }
                if capturesOnly && !Self.isSystemCapture(url) { return nil }
                return File(url: url, date: date)
            }
            DispatchQueue.main.async { receive(files, invalidated) }
        }
        source.setEventHandler { [weak self] in
            guard let self else { return }
            scan(!self.source.data.intersection([.delete, .rename]).isEmpty)
        }
        source.resume()
        Self.queue.async { scan(false) }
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

    deinit { source.cancel() }
}
