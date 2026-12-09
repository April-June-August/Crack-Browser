import CryptoKit
import Darwin
import Foundation
import Security
import SQLite3

/// CEF's public Keychain identity and the importer must use the same secret.
/// The old public test secret is accepted only by the offline migration.
enum CredentialProtection {
    struct Identity {
        let service: String
        let account: String
    }

    enum Failure: LocalizedError {
        case unavailable(String)
        var errorDescription: String? {
            switch self { case .unavailable(let reason): return reason }
        }
    }

    private(set) static var currentKey: Data?
    static let legacyKey = ChromiumCrypto.key(fromSecret: "mock_password")
    static let pendingHeader = Data("CrackCredentials-v1\0".utf8)
    private static let journalName = ".credential-protection-migration"
    private static let markerName = "credential-protection-v1.json"
    private static let fm = FileManager.default

    final class StartupLease {
        fileprivate let root: URL
        private var descriptor: Int32
        fileprivate init(root: URL) throws {
            self.root = root.standardizedFileURL
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            guard self.root.resolvingSymlinksInPath() == self.root else { throw fail("A symbolic link in Crack's data path must be resolved before migration.") }
            descriptor = open(root.appendingPathComponent(".credential-protection.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else { throw fail("Could not lock browser startup.") }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                close(descriptor); descriptor = -1
                throw fail("Another Crack launch is preparing this profile. Wait for it to finish, then try again.")
            }
        }
        func release() { if descriptor >= 0 { flock(descriptor, LOCK_UN); close(descriptor); descriptor = -1 } }
        fileprivate var isHeld: Bool { descriptor >= 0 }
        deinit { release() }
    }

    static func acquireStartupLease(root: URL) throws -> StartupLease { try StartupLease(root: root) }

    static func identity(root: URL, isolated: Bool) -> Identity {
        if !isolated { return Identity(service: "Crack Safe Storage", account: "Crack") }
        let digest = hash(Data(root.standardizedFileURL.path.utf8)).prefix(24)
        let account = "Crack Isolated \(digest)"
        return Identity(service: account + " Safe Storage", account: account)
    }

    /// Tests inject synthetic keys through this Swift API, never an environment
    /// switch that could make the shipping browser silently use a public key.
    static func activate(key: Data) { precondition(key.count == 16); currentKey = key }

    static func prepare(root: URL, identity: Identity, startupLease: StartupLease? = nil) throws {
        let requiresExisting = fm.fileExists(atPath: root.appendingPathComponent(markerName).path)
            || fm.fileExists(atPath: root.appendingPathComponent(journalName).appendingPathComponent("journal").path)
        let secret = try keychainSecret(identity, create: !requiresExisting)
        let key = ChromiumCrypto.key(fromSecret: secret)
        try migrate(root: root, destinationKey: key, startupLease: startupLease)
        activate(key: key)
    }

    static func isProtected(root: URL) -> Bool {
        fm.fileExists(atPath: root.appendingPathComponent(markerName).path)
    }

    static func chromiumIsRunning(root: URL) throws -> Bool {
        let lock = root.appendingPathComponent("Chromium/SingletonLock")
        var info = stat()
        if lstat(lock.path, &info) != 0 {
            guard errno == ENOENT else { throw fail("Could not inspect Chromium's profile lock.") }
            return false
        }
        guard let target = try? fm.destinationOfSymbolicLink(atPath: lock.path),
              let separator = target.lastIndex(of: "-"), separator != target.startIndex,
              let pid = Int32(target[target.index(after: separator)...]), pid > 0 else {
            throw fail("Chromium's profile lock is unreadable or has an unsupported format. Close all Crack processes and resolve the lock before retrying.")
        }
        if kill(pid, 0) == 0 || errno == EPERM { return true }
        guard errno == ESRCH else { throw fail("Could not determine whether Chromium's profile lock is active.") }
        return false
    }

    private static func keychainSecret(_ identity: Identity, create: Bool) throws -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: identity.service, kSecAttrAccount as String: identity.account,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let bytes = result as? Data,
           let secret = String(data: bytes, encoding: .utf8), !secret.isEmpty { return secret }
        guard status == errSecItemNotFound, create else {
            throw Failure.unavailable("macOS could not unlock Crack Safe Storage (\(status)). Your browser data has been retained. Unlock the login Keychain and try again; do not reset or delete the Keychain item.")
        }
        var random = Data(count: 16)
        guard random.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }) == errSecSuccess else {
            throw Failure.unavailable("macOS could not generate Crack's encryption key. Your browser data has been retained.")
        }
        let secret = random.base64EncodedString()
        let attributes: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: identity.service, kSecAttrAccount as String: identity.account,
            kSecValueData as String: Data(secret.utf8)]
        let added = SecItemAdd(attributes as CFDictionary, nil)
        // Another launch may have won creation. Never overwrite an existing key.
        if added == errSecDuplicateItem { return try keychainSecret(identity, create: false) }
        guard added == errSecSuccess else {
            throw Failure.unavailable("macOS could not save Crack Safe Storage (\(added)). Your browser data has been retained.")
        }
        return secret
    }

    static func seal(_ data: Data, key: Data, purpose: String) throws -> Data {
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key),
            salt: Data("Crack credential protection v1".utf8), info: Data(purpose.utf8), outputByteCount: 32)
        guard let combined = try AES.GCM.seal(data, using: derived).combined else {
            throw Failure.unavailable("Crack could not protect imported data.")
        }
        return combined
    }

    static func unseal(_ data: Data, key: Data, purpose: String) throws -> Data {
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key),
            salt: Data("Crack credential protection v1".utf8), info: Data(purpose.utf8), outputByteCount: 32)
        return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: derived)
    }

    private struct Marker: Codable { var version = 1; let keyDigest: String }
    private struct Part: Codable, Equatable { let suffix: String; let digest: String; let mode: Int; let contents: Data }
    private struct Entry: Codable { let path: String; let before: [Part]; let afterDigest: String; let candidate: String }
    private struct Journal: Codable { var version = 1; let keyDigest: String; let entries: [Entry] }

    /// This is a transport migration for Crack's historical mock-keychain use,
    /// not a claim that Arc or Dia performs this migration.
    static func migrate(root: URL, destinationKey: Data, startupLease: StartupLease? = nil,
                        afterSidecarsRemoved: ((Int) throws -> Void)? = nil,
                        afterCommit: ((Int) throws -> Void)? = nil) throws {
        let root = root.standardizedFileURL
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        guard root.resolvingSymlinksInPath() == root else { throw fail("A symbolic link in Crack's data path must be resolved before migration.") }
        let lease = try startupLease ?? acquireStartupLease(root: root)
        guard lease.root == root, lease.isHeld else { throw fail("Invalid browser startup lock.") }
        defer { withExtendedLifetime(lease) {} }
        let journalDir = root.appendingPathComponent(journalName, isDirectory: true)
        let journalFile = journalDir.appendingPathComponent("journal")
        let markerFile = root.appendingPathComponent(markerName)
        if fm.fileExists(atPath: markerFile.path) {
            let marker = try JSONDecoder().decode(Marker.self, from: Data(contentsOf: markerFile))
            guard marker.version == 1, marker.keyDigest == hash(destinationKey) else { throw fail("Crack Safe Storage does not match the protected profile.") }
            if !fm.fileExists(atPath: journalFile.path) { return }
        }
        try ensureChromiumStopped(root.appendingPathComponent("Chromium"))
        let journal: Journal
        if fm.fileExists(atPath: journalFile.path) {
            journal = try JSONDecoder().decode(Journal.self, from: unseal(Data(contentsOf: journalFile), key: destinationKey, purpose: "migration journal"))
            guard journal.version == 1, journal.keyDigest == hash(destinationKey) else { throw fail("The credential recovery journal uses another key.") }
        } else {
            if fm.fileExists(atPath: journalDir.path) { try fm.removeItem(at: journalDir) }
            try fm.createDirectory(at: journalDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            // Nothing in the actual profile is written during preflight. Every
            // conversion and unsupported-format check finishes before journal commit.
            var entries: [Entry] = []
            for file in try protectedFiles(root: root) {
                guard file.path.hasPrefix(root.path + "/") else { throw fail("Could not resolve a protected file relative to Crack's data directory.") }
                let relative = String(file.path.dropFirst(root.path.count + 1))
                let before = try parts(file)
                let candidateName = "candidate-\(entries.count)"
                let candidate = journalDir.appendingPathComponent(candidateName)
                let changed: Bool
                if file.lastPathComponent.hasPrefix("pending-credentials") {
                    let source = try Data(contentsOf: file)
                    let converted = try CredentialImport.migratePending(source, from: legacyKey, to: destinationKey)
                    try write(converted, to: candidate)
                    changed = true
                } else if try isSQLite(file) {
                    changed = try migrateDatabase(file, candidate: candidate, key: destinationKey)
                } else {
                    let source = try Data(contentsOf: file)
                    let object = try JSONSerialization.jsonObject(with: source, options: [.fragmentsAllowed])
                    var changes = 0
                    let converted = try migrateJSON(object, path: [], key: destinationKey, changes: &changes)
                    changed = changes > 0
                    if changed { try write(JSONSerialization.data(withJSONObject: converted, options: [.sortedKeys, .fragmentsAllowed]), to: candidate) }
                }
                guard before == (try parts(file)) else { throw fail("A browser database changed during preparation. Quit all Crack processes and retry.") }
                if changed {
                    entries.append(Entry(path: relative, before: before, afterDigest: hash(try Data(contentsOf: candidate)), candidate: candidateName))
                } else { try? fm.removeItem(at: candidate) }
            }
            journal = Journal(keyDigest: hash(destinationKey), entries: entries)
            try write(seal(JSONEncoder().encode(journal), key: destinationKey, purpose: "migration journal"), to: journalFile)
        }
        // Validate every destination before the first replacement, including a
        // resumed run. An unrelated edit never gets silently overwritten.
        for entry in journal.entries { try validate(entry, root: root, directory: journalDir) }
        for (index, entry) in journal.entries.enumerated() {
            let file = try destination(entry.path, root: root)
            let candidate = journalDir.appendingPathComponent(entry.candidate)
            for suffix in ["-wal", "-shm", "-journal"] where fm.fileExists(atPath: file.path + suffix) {
                try fm.removeItem(atPath: file.path + suffix)
            }
            try afterSidecarsRemoved?(index)
            try write(Data(contentsOf: candidate), to: file)
            try fm.setAttributes([.posixPermissions: entry.before.first?.mode ?? 0o600], ofItemAtPath: file.path)
            try afterCommit?(index)
        }
        try write(JSONEncoder().encode(Marker(keyDigest: hash(destinationKey))), to: markerFile)
        // The only rollback copy contains authenticated ciphertext under the
        // new Keychain key. Never leave a readable mock-key backup behind.
        let backup = root.appendingPathComponent("credential-protection-recovery-v1.enc")
        try write(Data(contentsOf: journalFile), to: backup)
        try fm.removeItem(at: journalDir)
    }

    private static func fail(_ reason: String) -> Failure {
        .unavailable(reason + " Crack has not opened Chromium. Existing data and any recovery journal have been retained.")
    }

    private static func ensureChromiumStopped(_ chromium: URL) throws {
        if try chromiumIsRunning(root: chromium.deletingLastPathComponent()) {
            throw fail("Another process is using Crack's Chromium profile. Close it before retrying.")
        }
    }

    private static func protectedFiles(root: URL) throws -> [URL] {
        var result: [URL] = []
        let chromium = root.appendingPathComponent("Chromium")
        guard chromium.resolvingSymlinksInPath() == chromium.standardizedFileURL else { throw fail("Chromium's data directory must not be a symbolic link.") }
        let ignored: Set<String> = ["Cache", "Code Cache", "GPUCache", "DawnCache", "GrShaderCache", "GraphiteDawnCache", "ShaderCache", "blob_storage", "Service Worker", "Extensions", "Extension State", "Extension Rules", "Extension Scripts", "Local Storage", "Session Storage", "IndexedDB", "File System", "WebStorage"]
        let opaqueEncrypted: Set<String> = ["GCM Store", "Device Bound Sessions"]
        var enumerationFailure: Error?
        if fm.fileExists(atPath: chromium.path) {
            guard let iterator = fm.enumerator(at: chromium, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey], options: [], errorHandler: { _, error in enumerationFailure = error; return false }) else {
                throw fail("Could not enumerate every Chromium profile.")
            }
            for case let file as URL in iterator {
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
                let name = file.lastPathComponent
                if values.isSymbolicLink == true {
                    if name.hasPrefix("Singleton") { continue }
                    throw fail("A symbolic link was found in Chromium's protected data.")
                }
                if values.isDirectory == true {
                    if opaqueEncrypted.contains(name), !(try fm.contentsOfDirectory(atPath: file.path)).isEmpty { throw fail("Unsupported encrypted store: \(name).") }
                    if ignored.contains(name) { iterator.skipDescendants() }
                    continue
                }
                guard values.isRegularFile == true else { continue }
                let sqlite = try isSQLite(file)
                if ["Cookies", "Login Data", "Login Data For Account", "Web Data", "Account Web Data"].contains(name), !sqlite {
                    throw fail("A credential database has an unsupported or damaged file header: \(name).")
                }
                if ["Preferences", "Secure Preferences", "Local State"].contains(name) || sqlite { result.append(file) }
            }
            if enumerationFailure != nil { throw fail("Could not read every Chromium profile. Check its file permissions before retrying.") }
        }
        for file in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])
            where file.lastPathComponent.hasPrefix("pending-credentials") && file.pathExtension == "json" {
            guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw fail("Imported credentials must not be symbolic links.") }
            result.append(file)
        }
        return result.map(\.standardizedFileURL).sorted { $0.path < $1.path }
    }

    private static func isSQLite(_ file: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
        return try handle.read(upToCount: 16) == Data("SQLite format 3\0".utf8)
    }

    private static func parts(_ file: URL) throws -> [Part] {
        try ["", "-wal", "-shm", "-journal"].compactMap { suffix in
            let path = file.path + suffix
            guard fm.fileExists(atPath: path) else { return nil }
            let attributes = try fm.attributesOfItem(atPath: path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw fail("A protected database is not a regular file.") }
            let contents = try Data(contentsOf: URL(fileURLWithPath: path))
            return Part(suffix: suffix, digest: hash(contents), mode: (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o600, contents: contents)
        }
    }

    private static func destination(_ path: String, root: URL) throws -> URL {
        let url = root.appendingPathComponent(path).standardizedFileURL
        guard !path.hasPrefix("/"), !path.split(separator: "/").contains(".."), url.path.hasPrefix(root.path + "/"),
              url.resolvingSymlinksInPath() == url else { throw fail("Invalid path in the credential recovery journal.") }
        return url
    }

    private static func validate(_ entry: Entry, root: URL, directory: URL) throws {
        guard !entry.candidate.contains("/"), entry.candidate.hasPrefix("candidate-") else { throw fail("Invalid migration candidate.") }
        let file = try destination(entry.path, root: root)
        guard hash(try Data(contentsOf: directory.appendingPathComponent(entry.candidate))) == entry.afterDigest else { throw fail("A prepared credential database is damaged.") }
        let actual = try parts(file)
        guard let base = actual.first, base.suffix == "", base.digest == entry.before.first?.digest || base.digest == entry.afterDigest else { throw fail("A credential database changed outside the migration: \(entry.path).") }
        for sidecar in actual.dropFirst() {
            guard entry.before.contains(where: { $0.suffix == sidecar.suffix && $0.digest == sidecar.digest }) else { throw fail("A credential database journal changed outside the migration.") }
        }
    }

    private static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func write(_ data: Data, to url: URL) throws {
        // macOS 27 rejects Complete (class A) writes from this process with
        // EPERM, which blocked every first launch. The contents are already
        // sealed with the Keychain key; keep protection until first unlock.
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw fail("Could not synchronize protected data.") }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw fail("Could not synchronize protected data.") }
        let parentFD = open(url.deletingLastPathComponent().path, O_RDONLY)
        if parentFD >= 0 { defer { close(parentFD) }; guard fsync(parentFD) == 0 else { throw fail("Could not synchronize the protected data directory.") } }
    }

    private static func migrateJSON(_ value: Any, path: [String], key: Data, changes: inout Int) throws -> Any {
        if let object = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (name, child) in object { result[name] = try migrateJSON(child, path: path + [name], key: key, changes: &changes) }
            return result
        }
        if let array = value as? [Any] { return try array.enumerated().map { try migrateJSON($0.element, path: path + [String($0.offset)], key: key, changes: &changes) } }
        guard let string = value as? String, let blob = Data(base64Encoded: string), blob.count >= 3,
              blob[0] == 0x76, (0x30...0x39).contains(blob[1]), (0x30...0x39).contains(blob[2]) else { return value }
        let allowed = path.contains("password_hash_data_list") || path.contains("local_password_hash_data_list")
            || path.contains("encrypted_macs") || path.contains("encrypted_hash")
            || path.contains("cdhash_hmac_key") || path.contains("encrypted_hmac_key")
            || path.contains("app_shims_cdhash_hmac_key")
        guard allowed else { throw fail("An unsupported encrypted preference requires migration support: \(path.joined(separator: ".")).") }
        changes += 1
        return try reencrypt(blob, key: key).base64EncodedString()
    }

    private static func reencrypt(_ blob: Data, key: Data) throws -> Data {
        guard let plain = ChromiumCrypto.decrypt(blob, key: legacyKey) else { throw fail("A legacy encrypted value could not be decrypted. It was not discarded.") }
        return ChromiumCrypto.encrypt(plain, key: key)
    }

    private static func migrateDatabase(_ source: URL, candidate: URL, key: Data) throws -> Bool {
        // Work only on a byte-for-byte copy including WAL. SQLite may recover
        // that copy; it must never recover or rewrite the original in preflight.
        let copyDir = candidate.appendingPathExtension("copy")
        try fm.createDirectory(at: copyDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: copyDir) }
        let copy = copyDir.appendingPathComponent("database")
        for part in try parts(source) { try write(part.contents, to: URL(fileURLWithPath: copy.path + part.suffix)) }
        var db: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { sqlite3_close(db); throw fail("Could not inspect a credential database.") }
        defer { sqlite3_close(db) }
        try checkDatabase(db)
        guard try query(db, "PRAGMA secure_delete=ON").first?["secure_delete"] as? Int64 == 1 else {
            throw fail("Could not securely replace the legacy encrypted database values.")
        }
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { throw fail("A credential database is damaged or busy.") }
        var changed = false
        let allowed: [String: Set<String>] = [
            "cookies": ["encrypted_value"], "logins": ["password_value"], "password_notes": ["value"],
            "credit_cards": ["card_number_encrypted"], "unmasked_credit_cards": ["card_number_encrypted"],
            "ibans": ["value_encrypted"], "local_ibans": ["value_encrypted"],
            "local_stored_cvc": ["value_encrypted"], "server_stored_cvc": ["value_encrypted"],
            "generic_payment_instruments": ["serialized_value_encrypted"],
            "payment_instrument_creation_options": ["serialized_value_encrypted"],
            "autofill_ai_attributes": ["value_encrypted"],
            "token_service": ["encrypted_token"]]
        let tables = try query(db, "SELECT name,sql FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")
        var counts: [String: Int64] = [:]
        for table in tables {
            guard let name = table["name"] as? String else { throw fail("Invalid SQLite schema.") }
            guard let count = try query(db, "SELECT count(*) AS n FROM \(quoted(name))").first?["n"] as? Int64 else { throw fail("Could not count database rows.") }
            counts[name] = count
            let columns = try query(db, "PRAGMA table_info(\(quoted(name)))")
            for column in columns {
                guard let col = column["name"] as? String else { throw fail("Invalid SQLite column.") }
                // Preserve SQLite storage type: entity attributes can contain
                // arbitrary encrypted bytes stored with SQLITE_TEXT affinity.
                let known = allowed[name]?.contains(col) == true
                let predicate = known ? "length(CAST(\(quoted(col)) AS BLOB))>0"
                    : "substr(CAST(\(quoted(col)) AS BLOB),1,1)=x'76' AND substr(CAST(\(quoted(col)) AS BLOB),2,2) BETWEEN x'3030' AND x'3939' AND length(CAST(\(quoted(col)) AS BLOB))>=19 AND (length(CAST(\(quoted(col)) AS BLOB))-3)%16=0"
                let sql = "SELECT rowid AS _crack_row, CAST(\(quoted(col)) AS BLOB) AS _crack_value, typeof(\(quoted(col))) AS _crack_type FROM \(quoted(name)) WHERE \(predicate)"
                let present = try query(db, "SELECT 1 FROM \(quoted(name)) WHERE \(predicate) LIMIT 1")
                if present.isEmpty { continue }
                guard known else { throw fail("Unsupported encrypted database column: \(source.lastPathComponent)/\(name).\(col).") }
                let rows = try query(db, sql)
                if !rows.isEmpty, allowed[name]?.contains(col) != true { throw fail("Unsupported encrypted database column: \(source.lastPathComponent)/\(name).\(col).") }
                for row in rows {
                    guard let blob = row["_crack_value"] as? Data, let rowID = row["_crack_row"] as? Int64 else { throw fail("Invalid encrypted row.") }
                    guard let plain = ChromiumCrypto.decrypt(blob, key: legacyKey) else { throw fail("A legacy encrypted value could not be decrypted. It was not discarded.") }
                    if name == "cookies" {
                        let versionRows = try query(db, "SELECT CAST(value AS INTEGER) AS n FROM meta WHERE key='version'")
                        guard let version = versionRows.first?["n"] as? Int64,
                              let host = try query(db, "SELECT host_key FROM cookies WHERE rowid=\(rowID)").first?["host_key"] as? String else { throw fail("Could not verify an encrypted cookie's schema and host.") }
                        if version >= 24, !plain.starts(with: ChromiumCrypto.hostDigest(host)) { throw fail("A cookie's encrypted host digest does not match. It was not discarded.") }
                    }
                    if ["logins", "password_notes", "credit_cards", "local_ibans", "ibans", "local_stored_cvc", "server_stored_cvc", "token_service", "autofill_ai_attributes"].contains(name),
                       String(data: plain, encoding: .utf8) == nil { throw fail("An encrypted text value has an unsupported encoding.") }
                    let converted = ChromiumCrypto.encrypt(plain, key: key)
                    guard ChromiumCrypto.decrypt(converted, key: key) == plain else { throw fail("An encrypted value did not pass round-trip verification.") }
                    var stmt: OpaquePointer?
                    guard sqlite3_prepare_v2(db, "UPDATE \(quoted(name)) SET \(quoted(col))=? WHERE rowid=?", -1, &stmt, nil) == SQLITE_OK else { throw fail("Could not prepare encrypted row migration.") }
                    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                    let bound = converted.withUnsafeBytes { bytes in
                        row["_crack_type"] as? String == "text"
                            ? sqlite3_bind_text(stmt, 1, bytes.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(bytes.count), transient)
                            : sqlite3_bind_blob(stmt, 1, bytes.baseAddress, Int32(bytes.count), transient)
                    }
                    sqlite3_bind_int64(stmt, 2, rowID)
                    let status = bound == SQLITE_OK ? sqlite3_step(stmt) : SQLITE_ERROR
                    sqlite3_finalize(stmt)
                    guard status == SQLITE_DONE else { throw fail("Could not migrate an encrypted row.") }
                    changed = true
                }
            }
        }
        guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw fail("Could not commit the prepared database.") }
        if !changed { return false }
        var records: [String: [String]] = [:]
        for table in counts.keys { records[table] = try recordHashes(db, table: table) }
        // SQLite UPDATE alone can retain the publicly decryptable old bytes in
        // free pages or cell slack. Rebuild the staged database before backup.
        guard sqlite3_exec(db, "VACUUM", nil, nil, nil) == SQLITE_OK else { throw fail("Could not remove obsolete legacy ciphertext from the prepared database.") }
        var target: OpaquePointer?
        guard sqlite3_open_v2(candidate.path, &target, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else { sqlite3_close(target); throw fail("Could not create a protected database.") }
        defer { sqlite3_close(target) }
        guard let backup = sqlite3_backup_init(target, "main", db, "main") else { throw fail("Could not snapshot the prepared database.") }
        let copied = sqlite3_backup_step(backup, -1)
        let finished = sqlite3_backup_finish(backup)
        guard copied == SQLITE_DONE, finished == SQLITE_OK else { throw fail("Could not finish the protected database snapshot.") }
        // A replacement must be self-contained. The backup API preserves WAL
        // mode in the database header even when its pages are fully checkpointed;
        // some read-only SQLite consumers cannot open that image without -shm.
        // Chromium may enable WAL again when it opens the new database.
        guard try query(target, "PRAGMA journal_mode=DELETE").first?["journal_mode"] as? String == "delete" else {
            throw fail("Could not make the protected database snapshot self-contained.")
        }
        try checkDatabase(target)
        for (table, count) in counts {
            guard try query(target, "SELECT count(*) AS n FROM \(quoted(table))").first?["n"] as? Int64 == count else { throw fail("A database row count changed during migration.") }
        }
        for (table, expected) in records {
            guard try recordHashes(target, table: table) == expected else { throw fail("A database record changed during the protected snapshot.") }
        }
        return true
    }

    private static func checkDatabase(_ db: OpaquePointer?) throws {
        let rows = try query(db, "PRAGMA quick_check")
        guard rows.count == 1, rows.first?["quick_check"] as? String == "ok" else { throw fail("SQLite reported a damaged credential database.") }
    }

    /// Verify every stored column, including opaque bytes in SQLITE_TEXT, after
    /// SQLite's rebuild. VACUUM may renumber implicit rowids; declared keys and
    /// all stored values must survive byte-for-byte. Fingerprints are never logged.
    private static func recordHashes(_ db: OpaquePointer?, table: String) throws -> [String] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT * FROM \(quoted(table))", -1, &stmt, nil) == SQLITE_OK else { throw fail("Could not verify database records.") }
        defer { sqlite3_finalize(stmt) }
        var result: [String] = []
        while true {
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { return result.sorted() }
            guard status == SQLITE_ROW else { throw fail("Could not verify every database record.") }
            var record = Data()
            for column in 0..<sqlite3_column_count(stmt) {
                let type = sqlite3_column_type(stmt, column)
                record.append(UInt8(type))
                switch type {
                case SQLITE_INTEGER:
                    var value = sqlite3_column_int64(stmt, column).littleEndian
                    withUnsafeBytes(of: &value) { record.append(contentsOf: $0) }
                case SQLITE_FLOAT:
                    var value = sqlite3_column_double(stmt, column).bitPattern.littleEndian
                    withUnsafeBytes(of: &value) { record.append(contentsOf: $0) }
                case SQLITE_TEXT, SQLITE_BLOB:
                    let size = Int(sqlite3_column_bytes(stmt, column)); var count = UInt64(size).littleEndian
                    withUnsafeBytes(of: &count) { record.append(contentsOf: $0) }
                    if size > 0 { record.append(Data(bytes: sqlite3_column_blob(stmt, column), count: size)) }
                default: break
                }
            }
            result.append(hash(record))
        }
    }

    private static func quoted(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    private static func query(_ db: OpaquePointer?, _ sql: String) throws -> [[String: Any]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw fail("Unsupported or damaged SQLite schema.") }
        defer { sqlite3_finalize(stmt) }
        var rows: [[String: Any]] = []
        while true {
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { return rows }
            guard status == SQLITE_ROW else { throw fail("Could not read all encrypted rows.") }
            var row: [String: Any] = [:]
            for i in 0..<sqlite3_column_count(stmt) {
                let name = String(cString: sqlite3_column_name(stmt, i))
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: row[name] = sqlite3_column_int64(stmt, i)
                case SQLITE_BLOB:
                    let size = Int(sqlite3_column_bytes(stmt, i))
                    row[name] = size == 0 ? Data() : Data(bytes: sqlite3_column_blob(stmt, i), count: size)
                case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(stmt, i))
                default: break
                }
            }
            rows.append(row)
        }
    }
}
