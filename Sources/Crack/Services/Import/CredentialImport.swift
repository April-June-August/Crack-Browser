import CommonCrypto
import CryptoKit
import Foundation
import Security
import SQLite3

// Passwords and cookies from other browsers (Dia's "Unlock your data for import"
// and ImportPasswordsAndCookiesResultView). Sources decrypt with their own key;
// rows are re-encrypted for Crack's Chromium profile and staged in a file, then
// written into Cookies / Login Data on the next launch before Chromium opens
// them (Chromium keeps both databases locked while it runs).

struct ImportedCookie: Codable {
    var host: String            // host_key: ".example.com" for domain cookies
    var name: String
    var value: String
    var path: String
    /// Chromium time (µs since 1601); 0 for a session cookie.
    var expires: Int64
    var created: Int64
    var lastAccess: Int64
    var secure: Bool
    var httpOnly: Bool
    /// Chromium CookieSameSite: -1 unspecified, 0 none, 1 lax, 2 strict.
    var sameSite: Int
}

struct ImportedLogin: Codable {
    var originURL: String
    var actionURL: String = ""
    var usernameElement: String = ""
    var username: String
    var passwordElement: String = ""
    var password: String
    var signonRealm: String
    var created: Int64

    /// A login from a CSV or Firefox: the realm is the page's origin.
    init?(url: String, username: String, password: String, created: Int64 = ChromiumTime.now) {
        guard let u = URL(string: url), let scheme = u.scheme, let host = u.host, !password.isEmpty else { return nil }
        let origin = "\(scheme)://\(host)\(u.port.map { ":\($0)" } ?? "")"
        originURL = origin + "/"
        signonRealm = origin + "/"
        self.username = username
        self.password = password
        self.created = created
    }

    init(originURL: String, actionURL: String, usernameElement: String, username: String, passwordElement: String,
         password: String, signonRealm: String, created: Int64) {
        self.originURL = originURL; self.actionURL = actionURL; self.usernameElement = usernameElement
        self.username = username; self.passwordElement = passwordElement; self.password = password
        self.signonRealm = signonRealm; self.created = created
    }
}

struct ImportedCredentialProfile {
    var sourceKey: String
    var cookies: [ImportedCookie] = []
    var logins: [ImportedLogin] = []
}

struct ImportedCredentials {
    var cookies: [ImportedCookie] = []
    var logins: [ImportedLogin] = []
    /// Aggregate arrays provide preview counts only when batches are present.
    /// Each batch is staged separately; it is never flattened into one cookie jar.
    var profileBatches: [ImportedCredentialProfile] = []
    var isEmpty: Bool { cookies.isEmpty && logins.isEmpty && profileBatches.allSatisfy { $0.cookies.isEmpty && $0.logins.isEmpty } }
}

enum CredentialImportError: LocalizedError {
    case keychainDenied(String)
    case unreadable(String)
    case primaryPassword(String)
    var errorDescription: String? {
        switch self {
        case .keychainDenied(let s): return "macOS did not unlock \(s)'s data."
        case .unreadable(let s): return "Could not read \(s)'s passwords and cookies."
        case .primaryPassword(let s): return "\(s) is protected by a primary password; turn it off in \(s) to import passwords."
        }
    }
}

enum ChromiumTime {
    /// Seconds between 1601-01-01 and 1970-01-01.
    static let epochDelta: Int64 = 11_644_473_600
    static var now: Int64 { from(Date()) }
    static func from(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 + Double(epochDelta)) * 1_000_000) }
    static func fromUnix(seconds s: Double) -> Int64 { Int64((s + Double(epochDelta)) * 1_000_000) }
}

// MARK: - Chromium crypto (macOS: v10 = AES-128-CBC, key PBKDF2-SHA1 of the Keychain secret)

enum ChromiumCrypto {
    static func key(fromSecret secret: String) -> Data {
        var key = Data(count: kCCKeySizeAES128)
        let salt = Array("saltysalt".utf8)
        _ = key.withUnsafeMutableBytes { k in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret, secret.utf8.count, salt, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                 k.bindMemory(to: UInt8.self).baseAddress, kCCKeySizeAES128)
        }
        return key
    }

    /// Installed only after startup has unlocked Keychain and completed the
    /// offline migration. Never fall back to the historical public test key.
    static var crackKey: Data {
        guard let key = CredentialProtection.currentKey else {
            preconditionFailure("Credential protection must initialize before import")
        }
        return key
    }

    private static let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)

    static func decrypt(_ blob: Data, key: Data) -> Data? {
        guard blob.count > 3, blob.prefix(3) == Data("v10".utf8) else { return nil }
        return crypt(CCOperation(kCCDecrypt), Data(blob.dropFirst(3)), key: key)
    }

    static func encrypt(_ plain: Data, key: Data = crackKey) -> Data {
        precondition(key.count == kCCKeySizeAES128)
        guard let encrypted = crypt(CCOperation(kCCEncrypt), plain, key: key) else {
            preconditionFailure("Chromium encryption failed")
        }
        return Data("v10".utf8) + encrypted
    }

    private static func crypt(_ op: CCOperation, _ input: Data, key: Data) -> Data? {
        var out = Data(count: input.count + kCCBlockSizeAES128)
        var moved = 0
        let status = out.withUnsafeMutableBytes { o in input.withUnsafeBytes { i in key.withUnsafeBytes { k in
            CCCrypt(op, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), k.baseAddress, key.count, iv,
                    i.baseAddress, input.count, o.baseAddress, o.count, &moved)
        } } }
        return status == kCCSuccess ? out.prefix(moved) : nil
    }

    /// Cookies databases from version 24 prefix the value with SHA-256 of the host.
    static func hostDigest(_ host: String) -> Data { Data(SHA256.hash(data: Data(host.utf8))) }

    /// The browser's "<Name> Safe Storage" secret. macOS asks for the login
    /// password (Dia: "macOS will ask for your computer password"), so call
    /// this off the main thread.
    static func keychainSecret(service: String, account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - SQLite

/// A read-only snapshot of a database another app may hold open: the file and
/// its -wal/-shm are copied to a temporary folder first, so the read never
/// touches (or waits on) the original.
final class SQLiteSnapshot {
    private var db: OpaquePointer?
    private let dir: URL

    init?(copying url: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        dir = fm.temporaryDirectory.appendingPathComponent("crack-import-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for suffix in ["", "-wal", "-shm", "-journal"] where fm.fileExists(atPath: url.path + suffix) {
                try fm.copyItem(atPath: url.path + suffix, toPath: dir.appendingPathComponent(url.lastPathComponent + suffix).path)
            }
        } catch {
            try? fm.removeItem(at: dir)
            return nil
        }
        guard sqlite3_open_v2(dir.appendingPathComponent(url.lastPathComponent).path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            try? fm.removeItem(at: dir)
            return nil
        }
    }

    deinit {
        sqlite3_close(db)
        try? FileManager.default.removeItem(at: dir)
    }

    func columns(of table: String) -> Set<String> {
        Set(rows("SELECT name FROM pragma_table_info('\(table)')").compactMap { $0["name"] as? String })
    }

    func scalar(_ sql: String) -> Any? { rows(sql).first?.values.first }

    /// Rows as [column: Int64 | Double | String | Data].
    func rows(_ sql: String) -> [[String: Any]] { SQLite.rows(db, sql) }
}

enum SQLite {
    static func rows(_ db: OpaquePointer?, _ sql: String) -> [[String: Any]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [[String: Any]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            var row: [String: Any] = [:]
            for i in 0..<sqlite3_column_count(stmt) {
                let name = String(cString: sqlite3_column_name(stmt, i))
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: row[name] = sqlite3_column_int64(stmt, i)
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(stmt, i)
                case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(stmt, i))
                case SQLITE_BLOB:
                    let n = Int(sqlite3_column_bytes(stmt, i))
                    row[name] = n > 0 ? Data(bytes: sqlite3_column_blob(stmt, i), count: n) : Data()
                default: break
                }
            }
            out.append(row)
        }
        return out
    }

    /// Binds Int64, Int, Bool, Double, String and Data; anything else is NULL.
    static func bind(_ stmt: OpaquePointer?, _ values: [Any?]) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, v) in values.enumerated() {
            let idx = Int32(i + 1)
            switch v {
            case let x as Int64: sqlite3_bind_int64(stmt, idx, x)
            case let x as Int: sqlite3_bind_int64(stmt, idx, Int64(x))
            case let x as Bool: sqlite3_bind_int64(stmt, idx, x ? 1 : 0)
            case let x as Double: sqlite3_bind_double(stmt, idx, x)
            case let x as String: sqlite3_bind_text(stmt, idx, x, -1, transient)
            case let x as Data: _ = x.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32(x.count), transient) }
            default: sqlite3_bind_null(stmt, idx)
            }
        }
    }
}

// MARK: - Staging and applying

enum CredentialImport {
    /// Staged rows, already encrypted for Crack's profile, so the file is no
    /// easier to read than the databases it feeds.
    private struct Pending: Codable {
        struct Cookie: Codable { var c: ImportedCookie; var encrypted: Data }
        struct Login: Codable { var l: ImportedLogin; var encrypted: Data }
        var cookies: [Cookie] = []
        var logins: [Login] = []
    }

    private static func decodePending(_ data: Data, key: Data) throws -> Pending {
        guard data.starts(with: CredentialProtection.pendingHeader) else {
            throw CredentialProtection.Failure.unavailable("Imported credentials require startup migration.")
        }
        let plain = try CredentialProtection.unseal(Data(data.dropFirst(CredentialProtection.pendingHeader.count)),
                                                   key: key, purpose: "pending credentials")
        return try JSONDecoder().decode(Pending.self, from: plain)
    }

    private static func encodePending(_ pending: Pending, key: Data) throws -> Data {
        CredentialProtection.pendingHeader + (try CredentialProtection.seal(JSONEncoder().encode(pending),
                                                                              key: key, purpose: "pending credentials"))
    }

    /// Used only by the journalled startup migration, before CEF opens profiles.
    static func migratePending(_ data: Data, from oldKey: Data, to newKey: Data) throws -> Data {
        if data.starts(with: CredentialProtection.pendingHeader) {
            _ = try decodePending(data, key: newKey)
            return data
        }
        var pending = try JSONDecoder().decode(Pending.self, from: data)
        for index in pending.cookies.indices {
            guard let plain = ChromiumCrypto.decrypt(pending.cookies[index].encrypted, key: oldKey) else {
                throw CredentialProtection.Failure.unavailable("A pending cookie could not be decrypted; the import file was retained.")
            }
            pending.cookies[index].encrypted = ChromiumCrypto.encrypt(plain, key: newKey)
            pending.cookies[index].c.value = ""
        }
        for index in pending.logins.indices {
            guard let plain = ChromiumCrypto.decrypt(pending.logins[index].encrypted, key: oldKey) else {
                throw CredentialProtection.Failure.unavailable("A pending password could not be decrypted; the import file was retained.")
            }
            pending.logins[index].encrypted = ChromiumCrypto.encrypt(plain, key: newKey)
            pending.logins[index].l.password = ""
        }
        return try encodePending(pending, key: newKey)
    }

    static var pendingFile: URL { pendingFile(for: BrowserProfile.defaultID) }
    static func pendingFile(for profileID: UUID) -> URL {
        AppPaths.file(profileID == BrowserProfile.defaultID ? "pending-credentials.json" : "pending-credentials-\(profileID.uuidString).json")
    }
    static var hasPending: Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: AppPaths.supportDir.path)) ?? [])
            .contains { $0.hasPrefix("pending-credentials") && $0.hasSuffix(".json") }
    }

    /// Adds to whatever is already staged; returns false when nothing could be written.
    @discardableResult
    static func stage(_ creds: ImportedCredentials, targetProfileID: UUID = BrowserProfile.defaultID,
                      sourceProfileIDs: [String: UUID] = [:]) -> Bool {
        guard !creds.isEmpty else { return true }
        if !creds.profileBatches.isEmpty {
            // Resolve all destinations before writing any file. Unknown source
            // identity is an error, never a reason to combine login sessions.
            guard creds.profileBatches.allSatisfy({ sourceProfileIDs[$0.sourceKey] != nil }) else { return false }
            var success = true
            for batch in creds.profileBatches {
                let isolated = ImportedCredentials(cookies: batch.cookies, logins: batch.logins)
                if !stage(isolated, targetProfileID: sourceProfileIDs[batch.sourceKey]!) { success = false }
            }
            return success
        }
        let pendingFile = pendingFile(for: targetProfileID)
        guard let key = CredentialProtection.currentKey else { return false }
        var pending = Pending()
        if FileManager.default.fileExists(atPath: pendingFile.path) {
            guard let data = try? Data(contentsOf: pendingFile), let decoded = try? decodePending(data, key: key) else { return false }
            pending = decoded
        }
        for var c in creds.cookies {
            let encrypted = ChromiumCrypto.encrypt(Data(c.value.utf8))
            c.value = ""
            pending.cookies.append(.init(c: c, encrypted: encrypted))
        }
        for var l in creds.logins {
            let encrypted = ChromiumCrypto.encrypt(Data(l.password.utf8))
            l.password = ""
            pending.logins.append(.init(l: l, encrypted: encrypted))
        }
        guard let data = try? encodePending(pending, key: key) else { return false }
        do {
            // Class A writes fail with EPERM on macOS 27; see CredentialProtection.write.
            try data.write(to: pendingFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pendingFile.path)
            return true
        } catch {
            return false
        }
    }

    /// Called before Chromium starts. New profiles use the current engine's
    /// Default database schema, without copying any of its browsing data.
    /// Failed or busy imports retain their staging file for the next launch.
    static func applyPending(profileDir: URL, profileID: UUID = BrowserProfile.defaultID,
                             templateProfileDir: URL? = nil) {
        let pendingFile = pendingFile(for: profileID)
        guard let key = CredentialProtection.currentKey,
              let data = try? Data(contentsOf: pendingFile),
              let pending = try? decodePending(data, key: key) else { return }
        let template = templateProfileDir ?? AppPaths.chromiumProfileDirectory(for: BrowserProfile.defaultID)
        if !pending.cookies.isEmpty {
            prepareEmptyDatabase(profileDir.appendingPathComponent("Cookies"), from: template.appendingPathComponent("Cookies"), table: "cookies")
        }
        if !pending.logins.isEmpty {
            prepareEmptyDatabase(profileDir.appendingPathComponent("Login Data"), from: template.appendingPathComponent("Login Data"), table: "logins")
        }
        let cookiesOK = pending.cookies.isEmpty || insertCookies(pending.cookies, into: profileDir.appendingPathComponent("Cookies"))
        let loginsOK = pending.logins.isEmpty || insertLogins(pending.logins, into: profileDir.appendingPathComponent("Login Data"))
        if cookiesOK && loginsOK {
            try? FileManager.default.removeItem(at: pendingFile)
        } else {
            NSLog("Crack: imported passwords/cookies stay pending (cookies \(cookiesOK), logins \(loginsOK))")
        }
    }

    /// Chromium creates these databases lazily. During onboarding a secondary
    /// profile has never opened a page, so waiting for an existing database
    /// would silently postpone its credentials until another manual restart.
    private static func prepareEmptyDatabase(_ destination: URL, from template: URL, table: String) {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path), template != destination,
              fm.fileExists(atPath: template.path) else { return }
        var source: OpaquePointer?
        guard sqlite3_open_v2(template.path, &source, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(source); return
        }
        defer { sqlite3_close(source) }
        let schema = SQLite.rows(source, "SELECT type, name, sql FROM sqlite_master WHERE sql IS NOT NULL AND type IN ('table','index') AND name NOT LIKE 'sqlite_%' ORDER BY CASE type WHEN 'table' THEN 0 ELSE 1 END")
        guard schema.contains(where: { $0["name"] as? String == table }),
              schema.contains(where: { $0["name"] as? String == "meta" }) else { return }
        let metadata = SQLite.rows(source, "SELECT key, value FROM meta")
        guard metadata.contains(where: { $0["key"] as? String == "version" }) else { return }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".credential-schema-\(UUID().uuidString)")
        do { try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true) }
        catch { return }
        defer { try? fm.removeItem(at: temporary) }
        var target: OpaquePointer?
        guard sqlite3_open_v2(temporary.path, &target, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            sqlite3_close(target); return
        }
        let ok = transaction(target) {
            for entry in schema {
                guard let sql = entry["sql"] as? String,
                      sqlite3_exec(target, sql, nil, nil, nil) == SQLITE_OK else { return false }
            }
            // Only schema version metadata is copied. Cookies, saved passwords,
            // sync metadata and every other table start empty.
            return metadata.allSatisfy { insert(target, table: "meta", values: $0, orIgnore: false) }
        }
        sqlite3_close(target)
        guard ok else { return }
        do {
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            try fm.moveItem(at: temporary, to: destination)
        } catch { NSLog("Crack: could not prepare imported profile database") }
    }

    private static func open(_ url: URL) -> OpaquePointer? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { sqlite3_close(db); return nil }
        sqlite3_busy_timeout(db, 500)
        return db
    }

    /// Fills every NOT NULL column the row does not name with 0 or "", so the
    /// insert keeps working across Chromium schema versions.
    private static func insert(_ db: OpaquePointer?, table: String, values: [String: Any], orIgnore: Bool) -> Bool {
        var row = values
        for col in SQLite.rows(db, "SELECT name, type, \"notnull\" AS nn, dflt_value FROM pragma_table_info('\(table)')") {
            guard let name = col["name"] as? String, row[name] == nil, (col["nn"] as? Int64) == 1, col["dflt_value"] == nil else { continue }
            let type = (col["type"] as? String ?? "").uppercased()
            row[name] = type.contains("INT") ? Int64(0) : (type.contains("BLOB") ? Data() : "")
        }
        let known = Set(SQLite.rows(db, "SELECT name FROM pragma_table_info('\(table)')").compactMap { $0["name"] as? String })
        let cols = row.keys.filter(known.contains).sorted()
        let sql = "INSERT \(orIgnore ? "OR IGNORE " : "")INTO \(table) (\(cols.joined(separator: ","))) VALUES (\(cols.map { _ in "?" }.joined(separator: ",")))"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        SQLite.bind(stmt, cols.map { row[$0] })
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private static func transaction(_ db: OpaquePointer?, _ body: () -> Bool) -> Bool {
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return false }
        if body() { return sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK }
        sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
        return false
    }

    private static func insertCookies(_ cookies: [Pending.Cookie], into url: URL) -> Bool {
        guard let db = open(url) else { return false }
        defer { sqlite3_close(db) }
        let version = Int(SQLite.rows(db, "SELECT value FROM meta WHERE key = 'version'").first?["value"] as? String ?? "") ?? 0
        return transaction(db) {
            for p in cookies {
                let c = p.c
                var encrypted = p.encrypted
                if version >= 24, let plain = ChromiumCrypto.decrypt(encrypted, key: ChromiumCrypto.crackKey) {
                    encrypted = ChromiumCrypto.encrypt(ChromiumCrypto.hostDigest(c.host) + plain)
                }
                let ok = insert(db, table: "cookies", values: [
                    "creation_utc": c.created, "host_key": c.host, "top_frame_site_key": "", "name": c.name, "value": "",
                    "encrypted_value": encrypted, "path": c.path, "expires_utc": c.expires, "is_secure": c.secure,
                    "is_httponly": c.httpOnly, "last_access_utc": c.lastAccess, "has_expires": c.expires > 0,
                    "is_persistent": c.expires > 0, "priority": Int64(1), "samesite": Int64(c.sameSite),
                    "source_scheme": Int64(c.secure ? 2 : 1), "source_port": Int64(c.secure ? 443 : 80),
                    // Chromium stores every unpartitioned cookie with has_cross_site_ancestor = 1 and
                    // matches on it when it updates or deletes one; see repairImportedCookies.
                    "last_update_utc": c.lastAccess, "source_type": Int64(0), "has_cross_site_ancestor": true,
                ], orIgnore: true)
                if !ok { return false }
            }
            return true
        }
    }

    /// Earlier imports wrote unpartitioned cookies with has_cross_site_ancestor = 0.
    /// Chromium's UPDATE and DELETE never match those rows, so a fresh sign-in sat next
    /// to the stale imported cookie, and at the next launch Chromium dropped the stale
    /// duplicate with a DELETE that hit the fresh row instead: signed out after every
    /// restart. Drops imported rows Chromium has since replaced and fixes the rest.
    /// Called from main.swift before Chromium starts.
    static func repairImportedCookies(profileDir: URL) {
        guard let db = open(profileDir.appendingPathComponent("Cookies")) else { return }
        defer { sqlite3_close(db) }
        guard !SQLite.rows(db, "SELECT 1 FROM cookies WHERE top_frame_site_key = '' AND has_cross_site_ancestor = 0 LIMIT 1").isEmpty else { return }
        let ok = transaction(db) {
            sqlite3_exec(db, """
                DELETE FROM cookies WHERE top_frame_site_key = '' AND has_cross_site_ancestor = 0 AND EXISTS (
                    SELECT 1 FROM cookies c WHERE c.top_frame_site_key = '' AND c.has_cross_site_ancestor = 1
                    AND c.host_key = cookies.host_key AND c.name = cookies.name AND c.path = cookies.path
                    AND c.source_scheme = cookies.source_scheme AND c.source_port = cookies.source_port);
                UPDATE cookies SET has_cross_site_ancestor = 1 WHERE top_frame_site_key = '' AND has_cross_site_ancestor = 0;
                """, nil, nil, nil) == SQLITE_OK
        }
        if !ok { NSLog("Crack: could not repair imported cookies") }
    }

    private static func insertLogins(_ logins: [Pending.Login], into url: URL) -> Bool {
        guard let db = open(url) else { return false }
        defer { sqlite3_close(db) }
        return transaction(db) {
            for p in logins {
                let l = p.l
                // A login already saved in Crack for the same site and user wins.
                let exists = SQLite.rows(db, "SELECT 1 FROM logins WHERE signon_realm = '\(l.signonRealm.replacingOccurrences(of: "'", with: "''"))' AND username_value = '\(l.username.replacingOccurrences(of: "'", with: "''"))' LIMIT 1")
                if !exists.isEmpty { continue }
                let ok = insert(db, table: "logins", values: [
                    "origin_url": l.originURL, "action_url": l.actionURL, "username_element": l.usernameElement,
                    "username_value": l.username, "password_element": l.passwordElement, "password_value": p.encrypted,
                    "submit_element": "", "signon_realm": l.signonRealm, "date_created": l.created,
                    "blacklisted_by_user": false, "scheme": Int64(0), "password_type": Int64(0), "times_used": Int64(0),
                    "date_password_modified": l.created, "date_last_used": Int64(0),
                ], orIgnore: true)
                if !ok { return false }
            }
            return true
        }
    }
}
