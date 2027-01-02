import CoreModels
import CoreNetworking
import CryptoKit
import Foundation
import SQLite3

struct IPTVRecord: Codable, Sendable {
    var item: MediaItem
    var parentID: String?
    var streamURL: URL?
    var headers: [String: String] = [:]
    var streamID: String?
    var container: String?
    var guideID: String?
    var guideName: String?
    var guideCountry: String?
    var channelNumber: Int?
    var isLive = false
    var replay: IPTVReplaySource?
}

enum IPTVReplaySource: Codable, Sendable {
    case xtream(LiveTVReplayAvailability, hls: Bool)
    case playlist(M3UReplayTemplate)

    var availability: LiveTVReplayAvailability {
        switch self {
        case .xtream(let availability, _): availability
        case .playlist(let template): template.availability
        }
    }
}

struct IPTVRecordSealer {
    private let key: SymmetricKey
    private let nonceKey: SymmetricKey

    init(key: SymmetricKey) {
        self.key = key
        nonceKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: key, info: Data("com.plozz.iptv.catalogue-record-nonce.v1".utf8), outputByteCount: 32
        )
    }

    // A keyed digest of the whole record as nonce: equal records seal alike, different ones never share it.
    func seal(_ record: Data) throws -> Data {
        let digest = HMAC<SHA256>.authenticationCode(for: record, using: nonceKey)
        let nonce = try AES.GCM.Nonce(data: Data(digest).prefix(12))
        guard let sealed = try AES.GCM.seal(record, using: key, nonce: nonce).combined else { throw IPTVError.storage }
        return sealed
    }
}

final class IPTVCatalog {
    enum Table: String { case entries, incoming, lineup }
    private(set) var db: OpaquePointer?
    private let key: SymmetricKey
    private let sealer: IPTVRecordSealer
    static let maximumRetainedJournalBytes = 4 * 1_024 * 1_024
    static let maximumLineupBytes = 64 * 1_024 * 1_024
    private let url: URL
    private let storageLifecycle: ApplicationStorageLifecycle?
    private var importID: UUID?
    private var importNeedsCleanup = false
    private var writeStatements: [String: OpaquePointer] = [:]
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()
    private let decoder = JSONDecoder()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let teardownQueue = DispatchQueue(label: "com.plozz.iptv.catalog-teardown", qos: .utility)
    private static let indexes = [
        ("catalogue_browse", "library,kind,title,id"),
        ("catalogue_parent", "parent,ordinal,id"),
        ("catalogue_recent", "library,added DESC"),
        ("catalogue_name", "library,kind,title COLLATE NOCASE,id"),
        ("catalogue_year", "library,kind,year,id"),
        ("catalogue_added", "library,kind,added,id"),
        ("catalogue_live", "live,title COLLATE NOCASE,id")
    ]

    init(url: URL, key: Data, storageLifecycle: ApplicationStorageLifecycle? = nil) throws {
        self.url = url
        self.key = SymmetricKey(data: key)
        sealer = IPTVRecordSealer(key: self.key)
        self.storageLifecycle = storageLifecycle
        if storageLifecycle == nil { try open() }
    }

    private func open() throws {
        if let db, sqlite3_get_autocommit(db) == 0 { return }
        try storageLifecycle?.checkAccess()
        guard db == nil else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        IPTVCatalogStorage.retain(url)
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
                == SQLITE_OK, let handle else {
            let error = Self.databaseError(sqlite3_extended_errcode(handle))
            if let handle { Self.retire(handle, url: url) }
            else { IPTVCatalogStorage.release(url) }
            throw error
        }
        db = handle
        do {
            try execute("PRAGMA busy_timeout=15000")
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA journal_size_limit=\(Self.maximumRetainedJournalBytes)")
            try execute("PRAGMA synchronous=NORMAL")
            try execute("PRAGMA cache_size=-4096")
            try execute("PRAGMA temp_store=FILE")
            try execute("""
                CREATE TABLE IF NOT EXISTS entries (
                    id TEXT PRIMARY KEY, kind TEXT NOT NULL, library TEXT NOT NULL,
                    parent TEXT, title TEXT NOT NULL, year INTEGER NOT NULL, added REAL NOT NULL,
                    ordinal INTEGER NOT NULL, live INTEGER NOT NULL, payload BLOB NOT NULL
                );
                CREATE TABLE IF NOT EXISTS state (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS lineup (
                    key TEXT PRIMARY KEY, token TEXT NOT NULL, payload BLOB NOT NULL
                );
                """)
            try createIndexes()
        } catch {
            db = nil
            Self.retire(handle, url: url)
            throw error
        }
    }

    deinit {
        if let db { Self.retire(db, url: url, statements: Array(writeStatements.values)) }
    }

    private static func retire(_ db: OpaquePointer, url: URL, statements: [OpaquePointer] = []) {
        let teardown = ConnectionTeardown(db: db, url: url, statements: statements)
        if Thread.isMainThread {
            teardownQueue.async { teardown.close() }
        } else {
            teardown.close()
        }
    }

    // SQLite close can checkpoint the WAL. Transfer handles only after their last use and keep
    // that disk work off view teardown.
    private struct ConnectionTeardown: @unchecked Sendable {
        let db: OpaquePointer
        let url: URL
        let statements: [OpaquePointer]

        func close() {
            for statement in statements { sqlite3_finalize(statement) }
            let status = sqlite3_close(db)
            if status != SQLITE_OK {
                PlozzLog.networking.error("IPTV catalogue close failed sqlite=\(status)")
            } else {
                IPTVCatalogStorage.release(url)
            }
        }
    }

    func execute(_ sql: String, cancellable: Bool = false) throws {
        try open()
        if cancellable {
            let context = storageLifecycle.map { Unmanaged.passUnretained($0).toOpaque() }
            sqlite3_progress_handler(db, 1_000, { context in
                if Task.isCancelled { return 1 }
                guard let context else { return 0 }
                return Unmanaged<ApplicationStorageLifecycle>.fromOpaque(context).takeUnretainedValue().isActive ? 0 : 1
            }, context)
        }
        defer { if cancellable { sqlite3_progress_handler(db, 0, nil, nil) } }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            let code = sqlite3_extended_errcode(db)
            if code & 0xff == SQLITE_INTERRUPT {
                try Task.checkCancellation()
                try storageLifecycle?.checkAccess()
            }
            throw Self.databaseError(code)
        }
    }

    @discardableResult
    func reclaimJournal() -> Bool {
        guard db != nil, storageLifecycle?.isActive != false else { return false }
        sqlite3_busy_timeout(db, 0)
        defer { sqlite3_busy_timeout(db, 15_000) }
        return IPTVCatalogStorage.reclaimJournal(db: db, url: url)
    }

    func insert(_ record: IPTVRecord, overwrite: Bool = true, into table: Table = .entries) throws {
        try storageLifecycle?.checkAccess()
        if !overwrite, try contains(record.item.id, in: table) { return }
        let changesLive = try table == .entries && (record.isLive || contains(record.item.id, in: table, live: true))
        let sealed = try sealer.seal(encoder.encode(record))
        let item = record.item
        let sql = """
            INSERT OR \(overwrite ? "REPLACE" : "IGNORE") INTO \(table.rawValue)
            (id,kind,library,parent,title,year,added,ordinal,live,payload) VALUES(?,?,?,?,?,?,?,?,?,?)
            """
        let statement = try writeStatement(sql)
        defer { resetWriteStatement(statement) }
        try bind([item.id, item.kind.rawValue, item.libraryID ?? "", record.parentID, item.title,
                  String(item.productionYear ?? 0), String(item.librarySortValues?.dateAdded?.timeIntervalSince1970 ?? 0),
                  String(item.episodeNumber ?? item.seasonNumber ?? 0),
                  record.isLive ? "1" : "0"], to: statement)
        let status = sealed.withUnsafeBytes {
            sqlite3_bind_blob(statement, 10, $0.baseAddress, Int32($0.count), Self.transient)
        }
        guard status == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else {
            throw Self.databaseError(sqlite3_extended_errcode(db))
        }
        if changesLive { try invalidateLineup() }
    }

    func stagePlaylistChannel(_ record: IPTVRecord, secrets: Set<String>) throws {
        guard let url = record.streamURL else { throw IPTVError.malformed }
        let legacyID = record.item.id
        func channelID(_ endpoint: URL) -> String {
            legacyID + "-" + IPTVMapping.playlistEndpointID(endpoint, secrets: secrets).prefix(24)
        }
        var incoming = record
        if try hasChannelVariants(legacyID) {
            let endpointID = channelID(url)
            if try contains(endpointID, in: .entries) {
                incoming.item.id = endpointID
            }
        }
        if incoming.item.id == legacyID, try contains(legacyID, in: .incoming) {
            var previous = try self.record(legacyID, in: .incoming)
            guard let previousURL = previous.streamURL else { throw IPTVError.malformed }
            let previousID = channelID(previousURL)
            let endpointID = channelID(url)
            if previousID != endpointID {
                let saved = try records(where: "id = ?", values: [legacyID], limit: 1).first?.streamURL.map(channelID)
                if saved == endpointID || (saved == nil && endpointID < previousID) {
                    previous.item.id = previousID
                    try insert(previous, into: .incoming)
                } else {
                    incoming.item.id = endpointID
                }
            }
        }
        try insert(incoming, into: .incoming)
    }

    private func hasChannelVariants(_ id: String) throws -> Bool {
        let statement = try writeStatement("SELECT 1 FROM entries WHERE id BETWEEN ? AND ? LIMIT 1")
        defer { resetWriteStatement(statement) }
        try bind([id + "-", id + "-\u{10FFFF}"], to: statement)
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw Self.databaseError(sqlite3_extended_errcode(db))
        }
    }

    enum TransactionMode: String { case deferred = "DEFERRED", immediate = "IMMEDIATE" }

    func transaction<T>(_ mode: TransactionMode = .deferred, _ body: () throws -> T) throws -> T {
        try execute("BEGIN \(mode.rawValue)")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            if sqlite3_get_autocommit(db) == 0 { try? execute("ROLLBACK") }
            throw error
        }
    }

    func liveRevision() throws -> String? { try state("live-revision") }

    func lineup(token: String) throws -> [IPTVLineupEntry]? {
        let statement = try prepare("SELECT payload FROM lineup WHERE key = 'live' AND token = ?")
        defer { sqlite3_finalize(statement) }
        try bind([token], to: statement)
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        guard let bytes = sqlite3_column_blob(statement, 0) else { return nil }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
        guard let box = try? AES.GCM.SealedBox(combined: data),
              let opened = try? AES.GCM.open(box, using: key) else { return nil }
        return IPTVLineupEntry.decode(opened)
    }

    func saveLineup(_ entries: [IPTVLineupEntry], token: String) throws {
        try storageLifecycle?.checkAccess()
        guard let encoded = IPTVLineupEntry.encode(entries), encoded.count <= Self.maximumLineupBytes,
              let sealed = try AES.GCM.seal(encoded, using: key).combined else { return }
        let statement = try prepare("INSERT OR REPLACE INTO lineup(key,token,payload) VALUES('live',?,?)")
        defer { sqlite3_finalize(statement) }
        try bind([token], to: statement)
        let status = sealed.withUnsafeBytes {
            sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), Self.transient)
        }
        guard status == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else {
            throw Self.databaseError(sqlite3_extended_errcode(db))
        }
    }

    func saveMissingLineup() throws {
        guard let revision = try liveRevision(),
              try count(where: "token = ?", values: [revision], in: .lineup) == 0 else { return }
        try saveLineup(liveLineup(), token: revision)
    }

    private func invalidateLineup() throws {
        try setState("live-revision", UUID().uuidString)
        try execute("DELETE FROM lineup")
    }

    func record(_ id: String, in table: Table = .entries) throws -> IPTVRecord {
        guard let result = try records(where: "id = ?", values: [id], limit: 1, in: table).first else {
            throw AppError.notFound
        }
        return result
    }

    func searchVOD(_ query: String, libraries: [String], limit: Int) throws -> [MediaItem] {
        let scopes = libraries.compactMap { library -> [String]? in
            switch library {
            case "movies": [library, MediaItemKind.movie.rawValue]
            case "series": [library, MediaItemKind.series.rawValue]
            default: nil
            }
        }
        let budget = min(limit, 2_000)
        guard budget > 0, !scopes.isEmpty, !query.isEmpty else { return [] }

        func matches(_ predicate: String, value: String, count: Int) throws -> [MediaItem] {
            let branch = "SELECT id, title COLLATE NOCASE AS name FROM entries WHERE library = ? AND kind = ? AND \(predicate)"
            let branches = Array(repeating: branch, count: scopes.count).joined(separator: " UNION ALL ")
            return try records(
                where: "id IN (SELECT id FROM (\(branches) ORDER BY name, id LIMIT ?))",
                values: scopes.flatMap { $0 + [value] } + [String(count)], limit: count
            ).map(\.item)
        }

        let prefix = query.replacingOccurrences(of: "!", with: "!!")
            .replacingOccurrences(of: "%", with: "!%").replacingOccurrences(of: "_", with: "!_") + "%"
        var items = try matches("title LIKE ? ESCAPE '!'", value: prefix, count: budget)
        if items.count < budget {
            items += try matches("instr(lower(title), lower(?)) > 1", value: query, count: budget - items.count)
        }
        return items
    }

    func records(
        where predicate: String, values: [String], order: String = "title COLLATE NOCASE, id",
        start: Int = 0, limit: Int = 200, in table: Table = .entries
    ) throws -> [IPTVRecord] {
        guard start >= 0, limit > 0 else { throw AppError.invalidResponse }
        var records: [IPTVRecord] = []
        try forEachRecord(
            "WHERE \(predicate) ORDER BY \(order) LIMIT ? OFFSET ?",
            values: values + [String(min(limit, 2_000)), String(start)], in: table
        ) { records.append($0) }
        return records
    }

    func liveLineup() throws -> [IPTVLineupEntry] {
        var entries: [IPTVLineupEntry] = []
        try forEachRecord("WHERE live = 1 ORDER BY title COLLATE NOCASE, id") { entries.append(IPTVLineupEntry($0)) }
        return entries
    }

    private func forEachRecord(_ clause: String, values: [String] = [], in table: Table = .entries,
                               _ body: (IPTVRecord) -> Void) throws {
        let statement = try prepare("SELECT payload FROM \(table.rawValue) \(clause)")
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)
        while true {
            try Task.checkCancellation()
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return }
            guard status == SQLITE_ROW else {
                throw Self.databaseError(sqlite3_extended_errcode(db))
            }
            guard let bytes = sqlite3_column_blob(statement, 0) else { throw IPTVError.storage }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            let decoded = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
            body(try decoder.decode(IPTVRecord.self, from: decoded))
        }
    }

    func count(where predicate: String, values: [String] = [], in table: Table = .entries) throws -> Int {
        let statement = try prepare("SELECT COUNT(*) FROM \(table.rawValue) WHERE \(predicate)")
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        return Int(sqlite3_column_int64(statement, 0))
    }

    func state(_ name: String) throws -> String? {
        let statement = try prepare("SELECT value FROM state WHERE key = ?")
        defer { sqlite3_finalize(statement) }
        try bind([name], to: statement)
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        guard let value = sqlite3_column_text(statement, 0) else { throw IPTVError.storage }
        return String(cString: value)
    }

    func setState(_ name: String, _ value: String) throws {
        let statement = try prepare("INSERT OR REPLACE INTO state(key,value) VALUES(?,?)")
        defer { sqlite3_finalize(statement) }
        try bind([name, value], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    func removeState(_ name: String) throws {
        let statement = try prepare("DELETE FROM state WHERE key = ?")
        defer { sqlite3_finalize(statement) }
        try bind([name], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    @discardableResult
    func beginImport() throws -> UUID {
        if importNeedsCleanup, importID == nil { try removeImportTable() }
        try execute("""
            CREATE TEMP TABLE incoming (
                id TEXT PRIMARY KEY, kind TEXT NOT NULL, library TEXT NOT NULL,
                parent TEXT, title TEXT NOT NULL, year INTEGER NOT NULL, added REAL NOT NULL,
                ordinal INTEGER NOT NULL, live INTEGER NOT NULL, payload BLOB NOT NULL
            )
            """)
        let id = UUID()
        importID = id
        importNeedsCleanup = true
        return id
    }

    func checkImport(_ id: UUID) throws {
        guard importID == id else { throw CancellationError() }
        try storageLifecycle?.checkAccess()
        try Task.checkCancellation()
    }

    func discardImport(_ id: UUID? = nil) {
        if let id, id != importID { return }
        importID = nil
        guard db != nil else { return }
        do {
            if storageLifecycle?.isActive == false { try closeForSuspension() }
            else {
                try removeImportTable()
                reclaimJournal()
            }
        } catch { PlozzLog.networking.error("IPTV temporary catalogue could not be removed") }
    }

    private func removeImportTable() throws {
        for statement in writeStatements.values { sqlite3_finalize(statement) }
        writeStatements.removeAll()
        try execute("DROP TABLE IF EXISTS incoming")
        importNeedsCleanup = false
    }

    func closeForSuspension() throws {
        guard let db else { return }
        importID = nil
        if sqlite3_get_autocommit(db) == 0 {
            guard sqlite3_exec(db, "ROLLBACK", nil, nil, nil) == SQLITE_OK else {
                throw Self.databaseError(sqlite3_extended_errcode(db))
            }
        }
        for statement in writeStatements.values { sqlite3_finalize(statement) }
        writeStatements.removeAll()
        let result = sqlite3_close(db)
        guard result == SQLITE_OK else { throw Self.databaseError(result) }
        self.db = nil
        importNeedsCleanup = false
        IPTVCatalogStorage.release(url)
    }

    func commitImport(
        library: String?, scope: String, progress: (Int) throws -> Void = { _ in }
    ) throws {
        let performance = PerformanceDiagnostics.shared.begin(.playlistCommit, provider: .iptv)
        var outcome = PerformanceDiagnostics.Outcome.failed
        var copied = 0
        defer {
            performance?.finish(Task.isCancelled ? .cancelled : outcome, metrics: .init(rows: copied))
        }
        try Task.checkCancellation()
        try progress(0)
        try execute("BEGIN IMMEDIATE")
        do {
            let unchanged = "incoming.id = entries.id AND incoming.payload = entries.payload"
            let stale = (library == nil ? "" : "library = ? AND ") + "NOT EXISTS (SELECT 1 FROM incoming WHERE \(unchanged))"
            let added = "NOT EXISTS (SELECT 1 FROM entries WHERE \(unchanged))"
            let scopeValues = library.map { [$0] } ?? []
            let removals = try tally(where: stale, values: scopeValues, in: .entries)
            let additions = try tally(where: added, in: .incoming)
            let changesLive = try removals.live + additions.live > 0 || liveRevision() == nil
            if changesLive { try invalidateLineup() }
            let changes = removals.rows + additions.rows
            let rebuildsIndexes = try changes > 0 && changes * 4 >= count(where: "1 = 1")
            if rebuildsIndexes { for (name, _) in Self.indexes { try execute("DROP INDEX \(name)") } }
            if removals.rows > 0 {
                let statement = try prepare("DELETE FROM entries WHERE \(stale)")
                defer { sqlite3_finalize(statement) }
                try bind(scopeValues, to: statement)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
            }
            var lastRowID: Int64 = 0
            while additions.rows > 0, let nextRowID = try lastImportRow(after: lastRowID) {
                try Task.checkCancellation()
                try storageLifecycle?.checkAccess()
                try execute("""
                    INSERT INTO entries SELECT * FROM incoming
                    WHERE rowid > \(lastRowID) AND rowid <= \(nextRowID) AND \(added)
                    """)
                copied += Int(sqlite3_changes(db))
                lastRowID = nextRowID
                try progress(copied)
            }
            if rebuildsIndexes { try createIndexes() }
            if changesLive { try saveMissingLineup() }
            try Task.checkCancellation()
            try storageLifecycle?.checkAccess()
            try setState(scope, String(Date().timeIntervalSince1970))
            // "live-revision" identifies the lineup, which only changes with its rows.
            if library != "live" { try setState("\(scope)-revision", UUID().uuidString) }
            try execute("COMMIT")
            outcome = .succeeded
            reclaimJournal()
        } catch {
            outcome = IPTVPerformanceMetrics.outcome(for: error)
            if sqlite3_get_autocommit(db) == 0 {
                do { try execute("ROLLBACK") }
                catch { PlozzLog.networking.error("IPTV catalogue rollback failed") }
            }
            throw error
        }
    }

    private func tally(where predicate: String, values: [String] = [], in table: Table) throws -> (rows: Int, live: Int) {
        let statement = try prepare("SELECT COUNT(*), TOTAL(live) FROM \(table.rawValue) WHERE \(predicate)")
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        return (Int(sqlite3_column_int64(statement, 0)), Int(sqlite3_column_int64(statement, 1)))
    }

    private func createIndexes() throws {
        for (name, columns) in Self.indexes {
            try Task.checkCancellation()
            try execute("CREATE INDEX IF NOT EXISTS \(name) ON entries(\(columns))", cancellable: true)
        }
    }

    private func lastImportRow(after rowID: Int64) throws -> Int64? {
        let statement = try prepare("""
            SELECT MAX(rowid) FROM (
                SELECT rowid FROM incoming WHERE rowid > ? ORDER BY rowid LIMIT 500
            )
            """)
        defer { sqlite3_finalize(statement) }
        try bind([String(rowID)], to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        guard sqlite3_column_type(statement, 0) != SQLITE_NULL else { return nil }
        return sqlite3_column_int64(statement, 0)
    }

    private func contains(_ id: String, in table: Table, live: Bool = false) throws -> Bool {
        let statement = try writeStatement("SELECT 1 FROM \(table.rawValue) WHERE id = ?\(live ? " AND live = 1" : "")")
        defer { resetWriteStatement(statement) }
        try bind([id], to: statement)
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw Self.databaseError(sqlite3_extended_errcode(db))
        }
    }

    private func writeStatement(_ sql: String) throws -> OpaquePointer {
        try open()
        if let statement = writeStatements[sql] { return statement }
        let statement = try prepare(sql)
        writeStatements[sql] = statement
        return statement
    }

    private func resetWriteStatement(_ statement: OpaquePointer) {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        try open()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Self.databaseError(sqlite3_extended_errcode(db))
        }
        return statement
    }

    private func bind(_ values: [String?], to statement: OpaquePointer) throws {
        for (index, value) in values.enumerated() {
            let status: Int32
            if let value { status = sqlite3_bind_text(statement, Int32(index + 1), value, -1, Self.transient) }
            else { status = sqlite3_bind_null(statement, Int32(index + 1)) }
            guard status == SQLITE_OK else { throw Self.databaseError(status) }
        }
    }

    private static func databaseError(_ code: Int32) -> IPTVError {
        // SQLite error text can contain provider-supplied values, so log only the numeric
        // code.
        PlozzLog.networking.error("IPTV catalogue SQLite failure code=\(code)")
        HandoffDiagnostics.emit("IPTV catalogue SQLite failure code=\(code)")
        return .database(code)
    }
}

public enum IPTVError: Error, LocalizedError, Sendable, Equatable {
    case invalidAddress, authentication, expired, unsupported, malformed, storage, oversizedRecord, empty, fileUnavailable
    case database(Int32)
    case httpStatus(Int)

    public var setupFailure: IPTVSetupDiagnostic.Failure {
        switch self {
        case .invalidAddress: .init(.invalidInput)
        case .authentication: .init(.authentication)
        case .expired: .init(.expired)
        case .unsupported: .init(.unsupported)
        case .malformed: .init(.malformed)
        case .storage: .init(.storage)
        case .database(let code): .init(.storage, sqliteCode: Int(code))
        case .httpStatus: .init(.invalidResponse)
        case .oversizedRecord: .init(.tooLarge)
        case .empty: .init(.empty)
        case .fileUnavailable: .init(.fileUnavailable)
        }
    }

    public var errorDescription: String? {
        String(localized: userDescription) // l10n:content - LocalizedError requires resolved text; recomputed on each access.
    }

    public var userDescription: LocalizedStringResource {
        switch self {
        case .invalidAddress: "Enter a complete HTTP or HTTPS provider address."
        case .authentication: "The IPTV provider rejected these credentials."
        case .expired: "This IPTV subscription is expired or disabled. Contact your provider."
        case .unsupported: "This provider did not return a supported IPTV catalogue."
        case .malformed: "The IPTV provider returned an incomplete or invalid catalogue."
        case .database(let code) where code & 0xff == SQLITE_FULL:
            "The IPTV catalogue could not be saved. Check the available device storage."
        case .storage, .database: "The IPTV catalogue could not be saved. Please try again."
        case .httpStatus(451):
            "Your IPTV provider has blocked access to this playlist. Check that your trial or subscription is still active, or contact your provider."
        case .httpStatus:
            "Your IPTV provider couldn't send the playlist. Try again later or contact your provider."
        case .oversizedRecord: "An individual IPTV catalogue entry exceeds the supported size."
        case .empty: "This IPTV source contains no supported channels, movies, or series."
        case .fileUnavailable: "Import this playlist file on this device to use its channels and library."
        }
    }
}
