#if canImport(UIKit)
import Foundation
import ImageIO
import CoreNetworking
import SQLite3
import UIKit

public actor LocalArtworkDerivedCache {
    public static let hardByteCap = 64 * 1024 * 1024
    public static let memoryWarningByteCap = 48 * 1024 * 1024
    public static let maximumAge: TimeInterval = 30 * 24 * 60 * 60

    private let directory: URL
    private let databaseURL: URL
    private var byteCap: Int
    private let warningByteCap: Int
    private let maximumEntryAge: TimeInterval
    private let now: @Sendable () -> Date
    private var db: OpaquePointer?
    private var preferredAccounts = Set<String>()
    private var preferenceRevision: UInt64 = 0
    private var lifecycleRevision: UInt64?
    private var backgroundWorkAllowed = true
    private struct PurgeScope: Hashable {
        let accountID: String
        let credentialRevision: String?
    }
    private var pendingPurges = Set<PurgeScope>()
    private var pendingClear = false
    private var pendingTrimCap: Int?

    public init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(
            for: .cachesDirectory,
            in: .userDomainMask
        ).first!.appendingPathComponent("plozz-local-artwork-derived", isDirectory: true)
        self.directory = base
        self.databaseURL = base.appendingPathComponent("manifest.sqlite", isDirectory: false)
        self.byteCap = Self.hardByteCap
        self.warningByteCap = Self.memoryWarningByteCap
        self.maximumEntryAge = Self.maximumAge
        self.now = Date.init
    }

    init(
        directory: URL,
        byteCap: Int,
        warningByteCap: Int,
        maximumAge: TimeInterval,
        now: @escaping @Sendable () -> Date
    ) {
        self.directory = directory
        self.databaseURL = directory.appendingPathComponent("manifest.sqlite", isDirectory: false)
        self.byteCap = byteCap
        self.warningByteCap = warningByteCap
        self.maximumEntryAge = maximumAge
        self.now = now
    }

    deinit {
        if let db { sqlite3_close_v2(db) }
    }

    public func setPreferredAccounts(_ accounts: Set<String>, revision: UInt64) {
        guard revision >= preferenceRevision else { return }
        preferenceRevision = revision
        preferredAccounts = accounts
    }

    func preferredAccountsForTesting() -> Set<String> {
        preferredAccounts
    }

    /// A late image decode can leave SQLite holding a lock at suspension unless the manifest
    /// closes while inactive.
    public func setBackgroundWorkAllowed(_ allowed: Bool, revision: UInt64) {
        if let lifecycleRevision, revision <= lifecycleRevision { return }
        lifecycleRevision = revision
        backgroundWorkAllowed = allowed
        guard !allowed, let db else { return }
        if sqlite3_get_autocommit(db) == 0 {
            let result = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            if result != SQLITE_OK {
                PlozzLog.boot("artwork manifest suspension rollback failed: \(result)")
            }
        }
        let closeResult = sqlite3_close(db)
        if closeResult == SQLITE_OK {
            self.db = nil
        } else {
            PlozzLog.boot("artwork manifest suspension close failed: \(closeResult)")
        }
    }

    func backgroundWorkAllowedForTesting() -> Bool {
        backgroundWorkAllowed
    }

    func manifestIsOpenForTesting() -> Bool {
        db != nil
    }

    public func data(
        for key: String,
        accountID: String,
        credentialRevision: String,
        sourceFingerprint: String,
        markUsed: Bool = true
    ) -> Data? {
        guard open(), let entry = entry(for: key),
              entry.accountID == accountID,
              entry.credentialRevision == credentialRevision,
              entry.sourceFingerprint == sourceFingerprint
        else { return nil }
        let url = directory.appendingPathComponent(entry.filename, isDirectory: false)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            delete(key: key)
            return nil
        }
        if markUsed { touch(key: key) }
        return data
    }

    public func store(
        _ image: UIImage,
        key: String,
        accountID: String,
        credentialRevision: String,
        sourceFingerprint: String,
        variant: ArtworkImageVariant
    ) {
        guard open(), let encoded = Self.encode(image: image, variant: variant) else { return }
        let filename = Self.digest(key) + (Self.hasAlpha(image) ? ".png" : ".jpg")
        let target = directory.appendingPathComponent(filename, isDirectory: false)
        let temporary = directory.appendingPathComponent("." + filename + ".writing", isDirectory: false)
        do {
            try encoded.write(to: temporary, options: .atomic)
            if FileManager.default.fileExists(atPath: target.path) {
                _ = try FileManager.default.replaceItemAt(target, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: target)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            return
        }
        upsert(
            Entry(
                key: key,
                filename: filename,
                byteCount: encoded.count,
                lastUse: now().timeIntervalSince1970,
                accountID: accountID,
                credentialRevision: credentialRevision,
                sourceFingerprint: sourceFingerprint,
                variant: variant.rawValue
            )
        )
        trim(to: byteCap)
    }

    public func purge(accountID: String) {
        pendingPurges.insert(PurgeScope(accountID: accountID, credentialRevision: nil))
        _ = open()
    }

    public func purge(accountID: String, credentialRevision: String) {
        pendingPurges.insert(PurgeScope(accountID: accountID, credentialRevision: credentialRevision))
        _ = open()
    }

    public func trimForMemoryWarning() {
        trim(to: warningByteCap)
    }

    public func usageBytes() -> Int {
        guard open() else { return 0 }
        return Int(queryInt64("SELECT COALESCE(SUM(byte_count), 0) FROM entries;"))
    }

    public func currentByteSize() -> Int { usageBytes() }

    public func setByteCap(_ bytes: Int) {
        byteCap = max(0, bytes)
        trim(to: byteCap)
    }

    public func clear() {
        pendingClear = true
        pendingPurges.removeAll()
        _ = open()
    }

    public func trim(to byteCap: Int) {
        guard open() else {
            pendingTrimCap = min(pendingTrimCap ?? byteCap, byteCap)
            return
        }
        let expired = now().addingTimeInterval(-maximumEntryAge).timeIntervalSince1970
        delete(where: "last_use < ?", bind: { sqlite3_bind_double($0, 1, expired) })
        var total = usageBytes()
        guard total > byteCap else { return }
        let inactive = entries(ordering: "CASE WHEN account_id IN (\(preferredPlaceholders)) THEN 1 ELSE 0 END, last_use ASC")
        for entry in inactive where total > byteCap {
            delete(key: entry.key)
            total -= entry.byteCount
        }
    }

    private func applyPendingMaintenance() -> Bool {
        if pendingClear {
            guard purge(where: "1", bind: { _ in }) else { return false }
            pendingClear = false
        }
        let purges = pendingPurges
        for scope in purges {
            let succeeded: Bool
            if let revision = scope.credentialRevision {
                succeeded = purge(where: "account_id=? AND credential_revision=?", bind: {
                    sqlite3_bind_text($0, 1, scope.accountID, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text($0, 2, revision, -1, SQLITE_TRANSIENT)
                })
            } else {
                succeeded = purge(where: "account_id=?", bind: {
                    sqlite3_bind_text($0, 1, scope.accountID, -1, SQLITE_TRANSIENT)
                })
            }
            guard succeeded else { return false }
            pendingPurges.remove(scope)
        }
        if let cap = pendingTrimCap {
            pendingTrimCap = nil
            trim(to: cap)
        }
        return true
    }

    private var preferredPlaceholders: String {
        preferredAccounts.isEmpty ? "''" : preferredAccounts.map { _ in "?" }.joined(separator: ",")
    }

    private struct Entry {
        let key: String
        let filename: String
        let byteCount: Int
        let lastUse: TimeInterval
        let accountID: String
        let credentialRevision: String
        let sourceFingerprint: String
        let variant: String
    }

    private func open() -> Bool {
        guard backgroundWorkAllowed else { return false }
        if db != nil { return applyPendingMaintenance() }
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { return false }
        let result = openManifest()
        if result != SQLITE_OK {
            // A busy manifest after suspension is not evidence of corruption. Deleting
            // it on an ordinary reopen failure loses valid data.
            guard result == SQLITE_CORRUPT || result == SQLITE_NOTADB else {
                PlozzLog.boot("artwork manifest open failed: \(result)")
                return false
            }
            guard recreateManifest() else { return false }
        }
        repairOrphans()
        return applyPendingMaintenance()
    }

    private func openManifest() -> Int32 {
        var handle: OpaquePointer?
        let openResult = sqlite3_open_v2(
            databaseURL.path,
            &handle,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        guard openResult == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return openResult
        }
        let schemaResult = sqlite3_exec(handle, """
        CREATE TABLE IF NOT EXISTS entries(
          cache_key TEXT PRIMARY KEY,
          filename TEXT NOT NULL,
          byte_count INTEGER NOT NULL,
          last_use REAL NOT NULL,
          account_id TEXT NOT NULL,
          credential_revision TEXT NOT NULL,
          source_fingerprint TEXT NOT NULL,
          variant TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS entries_lru ON entries(last_use);
        """, nil, nil, nil)
        guard schemaResult == SQLITE_OK else {
            sqlite3_close(handle)
            return schemaResult
        }
        db = handle
        return SQLITE_OK
    }

    private func recreateManifest() -> Bool {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(
                at: URL(fileURLWithPath: databaseURL.path + suffix)
            )
        }
        return openManifest() == SQLITE_OK
    }

    private func entry(for key: String) -> Entry? {
        var result: Entry?
        query("SELECT cache_key,filename,byte_count,last_use,account_id,credential_revision,source_fingerprint,variant FROM entries WHERE cache_key=?;", bind: {
            sqlite3_bind_text($0, 1, key, -1, SQLITE_TRANSIENT)
        }) { statement in
            result = Self.entry(statement)
        }
        return result
    }

    private func entries(ordering: String) -> [Entry] {
        var values: [Entry] = []
        query("SELECT cache_key,filename,byte_count,last_use,account_id,credential_revision,source_fingerprint,variant FROM entries ORDER BY \(ordering);", bind: {
            for (index, account) in preferredAccounts.sorted().enumerated() {
                sqlite3_bind_text($0, Int32(index + 1), account, -1, SQLITE_TRANSIENT)
            }
        }) { values.append(Self.entry($0)) }
        return values
    }

    private func upsert(_ entry: Entry) {
        execute("""
        INSERT OR REPLACE INTO entries(cache_key,filename,byte_count,last_use,account_id,credential_revision,source_fingerprint,variant)
        VALUES(?,?,?,?,?,?,?,?);
        """) {
            sqlite3_bind_text($0, 1, entry.key, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text($0, 2, entry.filename, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int64($0, 3, Int64(entry.byteCount))
            sqlite3_bind_double($0, 4, entry.lastUse)
            sqlite3_bind_text($0, 5, entry.accountID, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text($0, 6, entry.credentialRevision, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text($0, 7, entry.sourceFingerprint, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text($0, 8, entry.variant, -1, SQLITE_TRANSIENT)
        }
    }

    private func touch(key: String) {
        execute("UPDATE entries SET last_use=? WHERE cache_key=?;") {
            sqlite3_bind_double($0, 1, now().timeIntervalSince1970)
            sqlite3_bind_text($0, 2, key, -1, SQLITE_TRANSIENT)
        }
    }

    private func delete(key: String) {
        guard let entry = entry(for: key) else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(entry.filename, isDirectory: false))
        execute("DELETE FROM entries WHERE cache_key=?;") {
            sqlite3_bind_text($0, 1, key, -1, SQLITE_TRANSIENT)
        }
    }

    private func purge(where clause: String, bind: (OpaquePointer?) -> Void) -> Bool {
        var filenames: [String] = []
        guard query("SELECT filename FROM entries WHERE \(clause);", bind: bind, row: {
            if let value = sqlite3_column_text($0, 0) { filenames.append(String(cString: value)) }
        }), execute("DELETE FROM entries WHERE \(clause);", bind: bind) else { return false }
        for filename in filenames {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename))
        }
        return true
    }

    private func delete(where clause: String, bind: (OpaquePointer?) -> Void) {
        var keys: [String] = []
        query("SELECT cache_key FROM entries WHERE \(clause);", bind: bind) {
            if let value = sqlite3_column_text($0, 0) { keys.append(String(cString: value)) }
        }
        keys.forEach(delete)
    }

    private func repairOrphans() {
        var known = Set<String>()
        guard query("SELECT filename FROM entries;", bind: { _ in }, row: {
            if let value = sqlite3_column_text($0, 0) { known.insert(String(cString: value)) }
        }) else { return }
        let manifestFiles = Set(["", "-wal", "-shm", "-journal"].map {
            databaseURL.lastPathComponent + $0
        })
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files where !manifestFiles.contains(file.lastPathComponent) && !known.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func queryInt64(_ sql: String) -> Int64 {
        var value: Int64 = 0
        query(sql, bind: { _ in }) { value = sqlite3_column_int64($0, 0) }
        return value
    }

    @discardableResult
    private func query(_ sql: String, bind: (OpaquePointer?) -> Void, row: (OpaquePointer?) -> Void) -> Bool {
        guard let db else { return false }
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK else {
            PlozzLog.boot("artwork manifest query prepare failed: \(prepared)")
            return false
        }
        defer { sqlite3_finalize(statement) }
        bind(statement)
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            row(statement)
            result = sqlite3_step(statement)
        }
        if result != SQLITE_DONE {
            PlozzLog.boot("artwork manifest query failed: \(result)")
        }
        return result == SQLITE_DONE
    }

    @discardableResult
    private func execute(_ sql: String, bind: (OpaquePointer?) -> Void) -> Bool {
        guard let db else { return false }
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK else {
            PlozzLog.boot("artwork manifest write prepare failed: \(prepared)")
            return false
        }
        defer { sqlite3_finalize(statement) }
        bind(statement)
        let result = sqlite3_step(statement)
        if result != SQLITE_DONE {
            PlozzLog.boot("artwork manifest write failed: \(result)")
        }
        return result == SQLITE_DONE
    }

    private static func entry(_ statement: OpaquePointer?) -> Entry {
        Entry(
            key: String(cString: sqlite3_column_text(statement, 0)),
            filename: String(cString: sqlite3_column_text(statement, 1)),
            byteCount: Int(sqlite3_column_int64(statement, 2)),
            lastUse: sqlite3_column_double(statement, 3),
            accountID: String(cString: sqlite3_column_text(statement, 4)),
            credentialRevision: String(cString: sqlite3_column_text(statement, 5)),
            sourceFingerprint: String(cString: sqlite3_column_text(statement, 6)),
            variant: String(cString: sqlite3_column_text(statement, 7))
        )
    }

    private static func hasAlpha(_ image: UIImage) -> Bool {
        guard let alpha = image.cgImage?.alphaInfo else { return false }
        return alpha == .first || alpha == .last || alpha == .premultipliedFirst || alpha == .premultipliedLast
    }

    private static func encode(image: UIImage, variant: ArtworkImageVariant) -> Data? {
        guard let cgImage = image.cgImage else { return nil }
        let data = NSMutableData()
        let type = hasAlpha(image) ? "public.png" as CFString : "public.jpeg" as CFString
        guard let destination = CGImageDestinationCreateWithData(data, type, 1, nil) else { return nil }
        let options: [CFString: Any] = type == "public.jpeg" as CFString
            ? [kCGImageDestinationLossyCompressionQuality: 0.92]
            : [:]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func digest(_ value: String) -> String {
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
#endif
