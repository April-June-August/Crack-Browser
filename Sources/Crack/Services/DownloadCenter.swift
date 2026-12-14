import AppKit
import CrackCEF
import Observation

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
    private var access: DownloadFolderAccess
    /// The part of `access` whose folders have been read. Only this is saved: a
    /// permission dialog left unanswered must not return at the next launch.
    private var grantedAccess: DownloadFolderAccess
    @ObservationIgnored private let accessStore: JSONStore<DownloadFolderAccess>
    @ObservationIgnored private var profileFolders: [URL: UUID] = [:]
    @ObservationIgnored private var captureProfile = BrowserProfile.defaultID
    /// Explains why Crack wants a folder and reports the user's choice, or nil when
    /// the question could not be shown or its window closed. macOS is asked only
    /// after a yes.
    @ObservationIgnored var askUser: ((DownloadFolderQuestion, @escaping @MainActor (Bool?) -> Void) -> Void)?
    /// The questions waiting for an answer.
    private var openQuestions: Set<DownloadFolderQuestion.Purpose> = []
    /// Folders outside the Profiles' download folders that the user agreed to
    /// look into while this process was running.
    private var previewFolders: Set<String> = []
    /// Previews that open once macOS has allowed their folder.
    @ObservationIgnored private var waitingPreviews: [String: @MainActor () -> Void] = [:]
    @ObservationIgnored var needsPermission: (URL) -> Bool = DownloadFolderAccess.needsPermission

    init(persistent: Bool) {
        history = JSONStore("downloads.json", persistent: persistent)
        accessStore = JSONStore("download-folders.json", persistent: persistent)
        let requirement = DownloadFolderAccess.currentRequirement()
        let saved = accessStore.load { .init(requirement: requirement) }.valid(for: requirement)
        access = saved
        grantedAccess = saved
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
        if entry.state == .complete { didFinishDownload(entry) }
        if shouldOpen { perform(.open, on: entry) }
        return index == nil ? entry : nil
    }

    /// Records the profiles' download folders and watches the ones this build may
    /// already read. Any other folder is left alone until the user agrees to
    /// Crack's own question, after a finished download or in Settings.
    func monitorFolders(for profiles: [BrowserProfile]) {
        let standard = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        var folders: [URL: UUID] = [:]
        for profile in profiles.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            let url = profile.downloadDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? standard
            if let url { folders[url.standardizedFileURL] = profile.id }
        }
        profileFolders = folders
        captureProfile = profiles.first?.id ?? BrowserProfile.defaultID
        updateFolderMonitors()
    }

    /// Whether files that other apps save in the download folders appear with the
    /// recent files. Turning it on explains the access first; a refusal by the
    /// user or macOS turns it off again.
    var showsDownloadFolders: Bool {
        get { openQuestions.contains(.downloads) || !access.downloads.isEmpty }
        set {
            if newValue {
                askForDownloads(profileFolders.keys.sorted { $0.path < $1.path }, fromSettings: true)
            } else {
                changeAccess { $0.downloads = []; $0.downloadsDeclined = true }
            }
        }
    }

    /// The same for new screenshots and screen recordings. A build with another
    /// code signature starts with it off.
    var showsCaptures: Bool {
        get {
            openQuestions.contains(.captures)
                || access.captures != nil && access.captures == DownloadFolderQuery.captureDirectory()?.path
        }
        set {
            guard newValue else { changeAccess { $0.captures = nil }; return }
            guard let folder = DownloadFolderQuery.captureDirectory() else { return }
            guard needsPermission(folder) else { changeAccess { $0.captures = folder.path }; return }
            ask(.init(purpose: .captures, folders: [folder], fromSettings: true)) { center, agreed in
                if agreed == true { center.changeAccess { $0.captures = folder.path } }
            }
        }
    }

    private func askForDownloads(_ folders: [URL], fromSettings: Bool) {
        let answer: @MainActor (DownloadCenter, Bool?) -> Void = { center, agreed in
            if agreed != true { folders.forEach { center.waitingPreviews[$0.path] = nil } }
            guard let agreed else { return }
            center.changeAccess {
                if agreed { $0.downloads.formUnion(folders.map(\.path)) }
                $0.downloadsDeclined = !agreed
            }
        }
        let asking = folders.filter(needsPermission)
        if asking.isEmpty {
            answer(self, true)
        } else {
            ask(.init(purpose: .downloads, folders: asking, fromSettings: fromSettings), answer: answer)
        }
    }

    private func ask(_ question: DownloadFolderQuestion, answer: @escaping @MainActor (DownloadCenter, Bool?) -> Void) {
        guard let askUser, !question.folders.isEmpty, openQuestions.insert(question.purpose).inserted else { return }
        askUser(question) { [weak self] agreed in
            guard let self, self.openQuestions.remove(question.purpose) != nil else { return }
            answer(self, agreed)
        }
    }

    /// Whether this file can be read without macOS asking for its folder. Even a
    /// thumbnail of a file that Crack just saved reads the folder around it.
    func canReadWithoutAsking(_ entry: DownloadEntry) -> Bool {
        guard let folder = entry.fileURL?.deletingLastPathComponent().standardizedFileURL else { return false }
        return entry.isFolderItem || grantedAccess.downloads.contains(folder.path)
            || previewFolders.contains(folder.path) || !needsPermission(folder)
    }

    /// Runs `action`, which reads the file, now or once the user and macOS have
    /// allowed its folder.
    func whenReadable(_ entry: DownloadEntry, _ action: @escaping @MainActor () -> Void) {
        guard let folder = entry.fileURL?.deletingLastPathComponent().standardizedFileURL else { return }
        if canReadWithoutAsking(entry) {
            action()
        } else if profileFolders[folder] == nil {
            ask(.init(purpose: .preview, folders: [folder], fromSettings: false)) { center, agreed in
                guard agreed == true else { return }
                center.previewFolders.insert(folder.path)
                action()
            }
        } else {
            waitingPreviews[folder.path] = action
            if !access.downloads.contains(folder.path) { askForDownloads([folder], fromSettings: false) }
        }
    }

    private func didFinishDownload(_ entry: DownloadEntry) {
        guard let folder = entry.fileURL?.deletingLastPathComponent().standardizedFileURL,
              profileFolders[folder] != nil, !access.downloads.contains(folder.path),
              !access.downloadsDeclined else { return }
        askForDownloads([folder], fromSettings: false)
    }

    private func changeAccess(_ change: (inout DownloadFolderAccess) -> Void) {
        var changed = access
        change(&changed)
        guard changed != access else { return }
        access = changed
        saveGrantedAccess(grantedAccess.limited(to: changed))
        updateFolderMonitors()
    }

    private func saveGrantedAccess(_ granted: DownloadFolderAccess) {
        guard granted != grantedAccess else { return }
        grantedAccess = granted
        accessStore.save(granted)
    }

    private func updateFolderMonitors() {
        // Arc's Screenshots and Screen Recordings source resolves the system
        // screencapture location, then filters this folder by capture metadata.
        let queries = access.queries(profileFolders: profileFolders,
                                     captureFolder: DownloadFolderQuery.captureDirectory(),
                                     captureProfile: captureProfile)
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
                                                            capturesOnly: query.capturesOnly) { [weak self] update in
                guard let self, self.folderMonitors[folder]?.token == token else { return }
                self.receive(update, from: folder, query: query)
            }
        }
    }

    private func receive(_ update: DownloadFolderMonitor.Update, from folder: URL, query: DownloadFolderQuery) {
        switch update {
        case .files(let files):
            let previous = Dictionary(uniqueKeysWithValues: (filesByFolder[folder] ?? []).map { ($0.path, $0) })
            filesByFolder[folder] = files.map { file in
                DownloadEntry(id: previous[file.url.path]?.id ?? UUID(), profileID: query.profileID,
                              startedAt: file.date, url: "", path: file.url.path,
                              name: file.url.lastPathComponent, state: .complete,
                              percent: 100, fileExists: true, isFolderItem: true)
            }
            publishFolderEntries()
            var granted = grantedAccess
            if access.downloads.contains(folder.path) { granted.downloads.insert(folder.path) }
            if access.captures == folder.path { granted.captures = folder.path }
            saveGrantedAccess(granted)
            if granted.downloads.contains(folder.path) { waitingPreviews.removeValue(forKey: folder.path)?() }
        case .denied:
            waitingPreviews[folder.path] = nil
            changeAccess { $0.forget(folder, capturesOnly: query.capturesOnly) }
        case .unavailable:
            // The next refresh opens the folder again, if it is back.
            folderMonitors.removeValue(forKey: folder)
            filesByFolder.removeValue(forKey: folder)
            publishFolderEntries()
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

    func flush() {
        history.saveNow(savedEntries)
        accessStore.saveNow(grantedAccess)
    }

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
