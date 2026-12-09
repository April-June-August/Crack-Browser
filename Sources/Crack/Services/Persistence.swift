import Foundation

enum AppPaths {
    static let supportDir: URL = {
        // CRACK_DATA_DIR runs a second, independent Crack (testing next to the installed one).
        let base = ProcessInfo.processInfo.environment["CRACK_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            // The standalone lab bundle sets this key so Finder launches are
            // isolated too, even without the accompanying launcher script.
            ?? (Bundle.main.object(forInfoDictionaryKey: "CRACKIsolatedDataSubdirectory") as? String).map {
                Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent($0, isDirectory: true)
            }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Crack", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()
    static var chromiumCache: URL { supportDir.appendingPathComponent("Chromium", isDirectory: true) }
    static func chromiumCache(for profileID: UUID) -> URL {
        profileID == BrowserProfile.defaultID ? chromiumCache
            : chromiumCache.appendingPathComponent("Profile-\(profileID.uuidString)", isDirectory: true)
    }
    /// CEF Chrome runtime requires custom profile paths to be direct children
    /// of root_cache_path. A nested path silently becomes off the record.
    static func chromiumProfileDirectory(for profileID: UUID) -> URL {
        profileID == BrowserProfile.defaultID ? chromiumCache.appendingPathComponent("Default", isDirectory: true)
            : chromiumCache(for: profileID)
    }
    static var favicons: URL {
        let u = supportDir.appendingPathComponent("Favicons", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var log: URL { supportDir.appendingPathComponent("chromium.log") }
    static func file(_ name: String) -> URL { supportDir.appendingPathComponent(name) }
}

/// One JSON file, loaded once, saved with a short debounce. Writes are atomic
/// and the previous version is kept as `<name>.bak`, which is what Arc does
/// with its timestamped Storable*.json copies, minus the pile-up.
final class JSONStore<T: Codable> {
    let url: URL
    private var pending: DispatchWorkItem?
    private var pendingValue: T?
    private let persistent: Bool
    /// Encoding and the atomic write run here, in submission order. An
    /// 18,000-tab sidebar.json is ~12 MB; encoding it on the main thread after
    /// every title/URL callback blocked input for 100 ms or more.
    private let ioQueue: DispatchQueue
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init(_ name: String, persistent: Bool = true) {
        url = persistent ? AppPaths.file(name) : URL(fileURLWithPath: "/dev/null"); self.persistent = persistent
        ioQueue = DispatchQueue(label: "crack.persistence." + name, qos: .utility)
    }

    func load(or fallback: () -> T) -> T {
        guard persistent else { return fallback() }
        guard let data = try? Data(contentsOf: url) else { return fallback() }
        if let v = try? decoder.decode(T.self, from: data) { return v }
        // Corrupt file: keep it aside for forensics and start fresh.
        try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("corrupt"))
        return fallback()
    }

    func save(_ value: T, delay: TimeInterval = 0.4) {
        guard persistent else { return }
        pending?.cancel()
        // Cancelling does not release a queued work item's captures until its
        // queue drains. Keep only the latest value here, rather than retaining
        // every historical document during a synchronous import/model action.
        pendingValue = value
        let item = DispatchWorkItem { [weak self] in
            guard let self, let value = self.pendingValue else { return }
            self.pending = nil
            self.pendingValue = nil
            // Value-type snapshot; the queue serializes it after earlier writes.
            let box = UncheckedSendableBox(value)
            self.ioQueue.async { self.write(box.value) }
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Synchronous: waits for queued background writes, then writes `value`,
    /// so a termination save is never overtaken by an older document.
    func saveNow(_ value: T) {
        guard persistent else { return }
        pending?.cancel()
        pending = nil
        pendingValue = nil
        let box = UncheckedSendableBox(value)
        ioQueue.sync { write(box.value) }
    }

    private func write(_ value: T) {
        let encoded = try? encoder.encode(value)
        guard let data = encoded else { return }
        let fm = FileManager.default
        let bak = url.appendingPathExtension("bak")
        if fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: bak)
            try? fm.copyItem(at: url, to: bak)
        }
        try? data.write(to: url, options: .atomic)
    }
}

/// One JSON file per key in a subdirectory of the data directory. Reads and
/// writes are synchronous and report failure: the caller decides what may
/// happen to the live model once a value is, or is not, safely on disk. A
/// non-persistent store keeps its values in memory for the process lifetime.
final class JSONDirectoryStore<Value: Codable> {
    private let directory: URL?
    private var memory: [String: Value] = [:]
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init(_ name: String, persistent: Bool = true) {
        directory = persistent ? AppPaths.supportDir.appendingPathComponent(name, isDirectory: true) : nil
    }

    private func fileURL(_ key: String) -> URL? { directory?.appendingPathComponent(key + ".json") }

    @discardableResult
    func write(_ value: Value, for key: String) -> Bool {
        guard let directory, let file = fileURL(key) else { memory[key] = value; return true }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(value).write(to: file, options: .atomic)
            return true
        } catch { return false }
    }

    func read(_ key: String) -> Value? {
        guard let file = fileURL(key) else { return memory[key] }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? decoder.decode(Value.self, from: data)
    }

    func remove(_ key: String) {
        guard let file = fileURL(key) else { memory[key] = nil; return }
        try? FileManager.default.removeItem(at: file)
    }
}

/// Moves a value-type snapshot to the persistence queue.
private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
