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
    var guideLanguage: String?
    var channelNumber: Int?
    var isLive = false
    var listingStamp: String?
    var listingName: String?
    var replay: IPTVReplaySource?
}

struct IPTVListingFingerprint {
    private(set) var count = 0
    private var sum: UInt64 = 0

    mutating func add(_ record: IPTVRecord) {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in record.item.id.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        hash = (hash ^ 0x1f) &* 0x100_0000_01b3
        for byte in (record.listingStamp ?? "").utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        sum = sum &+ hash
        count += 1
    }

    var text: String { "\(count):\(String(sum, radix: 16))" }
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

final class IPTVCatalog {
    enum Table: String { case entries, incoming }
    private(set) var db: OpaquePointer?
    private(set) var instanceID = UUID()
    private let key: SymmetricKey
    private let sealer: RepeatableSealer
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()
    var importCacheKilobytes = 32_768
    private static let cacheKilobytes = 4_096
    static let maximumRetainedJournalBytes = 4 * 1_024 * 1_024
    static let maximumLineupBytes = 64 * 1_024 * 1_024
    private let url: URL
    private let storageLifecycle: ApplicationStorageLifecycle?
    private let isReadOnly: Bool
    private var knownTables: Set<String> = []
    private var importID: UUID?
    private var importNeedsCleanup = false
    private var importLibraryWasEmpty = false
    private var hasIncomingKeep = false
    private var hasIncomingRefresh = false
    private var writeStatements: [String: OpaquePointer] = [:]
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
        sealer = RepeatableSealer(key: self.key)
        self.storageLifecycle = storageLifecycle
        self.isReadOnly = false
        if storageLifecycle == nil { try open() }
    }

    private init(
        url: URL, key: Data, storageLifecycle: ApplicationStorageLifecycle?, readOnlyHandle: OpaquePointer
    ) {
        self.url = url
        self.key = SymmetricKey(data: key)
        sealer = RepeatableSealer(key: self.key)
        self.storageLifecycle = storageLifecycle
        self.isReadOnly = true
        self.db = readOnlyHandle
    }

    static func openReadOnly(
        url: URL, key: Data, storageLifecycle: ApplicationStorageLifecycle? = nil
    ) throws -> IPTVCatalog? {
        try storageLifecycle?.checkAccess()
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        IPTVCatalogStorage.retain(url)
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(
            url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil
        )
        guard status == SQLITE_OK, let handle else {
            let code = handle.map { sqlite3_extended_errcode($0) } ?? status
            if let handle { Self.retire(handle, url: url) }
            else { IPTVCatalogStorage.release(url) }
            if !FileManager.default.fileExists(atPath: url.path) { return nil }
            throw Self.databaseError(code)
        }
        let catalog = IPTVCatalog(url: url, key: key, storageLifecycle: storageLifecycle, readOnlyHandle: handle)
        do {
            try catalog.execute("PRAGMA busy_timeout=5000")
            try catalog.execute("PRAGMA query_only=ON")
            try catalog.execute("PRAGMA cache_size=-\(Self.cacheKilobytes)")
            guard try catalog.hasCoreTables() else { return nil }
            return catalog
        } catch {
            throw error
        }
    }

    private func hasCoreTables() throws -> Bool {
        let statement = try prepare("""
            SELECT name FROM sqlite_master
            WHERE type = 'table'
              AND name IN ('entries', 'state', 'lineup', 'details_state', 'played_facts', 'title_matches')
            """)
        defer { sqlite3_finalize(statement) }
        var present: Set<String> = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else {
                throw Self.databaseError(sqlite3_extended_errcode(db))
            }
            if let raw = sqlite3_column_text(statement, 0) {
                present.insert(String(cString: raw))
            }
        }
        knownTables = present
        return present.isSuperset(of: ["entries", "state", "lineup"])
    }

    private func hasTable(_ name: String) throws -> Bool {
        if !isReadOnly || knownTables.contains(name) { return true }
        let statement = try prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?")
        defer { sqlite3_finalize(statement) }
        try bind([name], to: statement)
        switch sqlite3_step(statement) {
        case SQLITE_ROW:
            knownTables.insert(name)
            return true
        case SQLITE_DONE:
            return false
        default:
            throw Self.databaseError(sqlite3_extended_errcode(db))
        }
    }

    private func hasCompleteSchema() throws -> Bool {
        let indexNames = Self.indexes.map { "'\($0.0)'" }.joined(separator: ", ")
        let statement = try prepare("""
            SELECT COUNT(*) FROM sqlite_master
            WHERE (type = 'table' AND name IN ('entries', 'state', 'details_state', 'lineup', 'played_facts', 'title_matches'))
               OR (type = 'index' AND name IN (\(indexNames)))
            """)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw Self.databaseError(sqlite3_extended_errcode(db))
        }
        return Int(sqlite3_column_int(statement, 0)) == 6 + Self.indexes.count
    }

    private func open() throws {
        if isReadOnly {
            guard db != nil else { throw IPTVError.storage }
            return
        }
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
        instanceID = UUID()
        do {
            try execute("PRAGMA busy_timeout=15000")
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA journal_size_limit=\(Self.maximumRetainedJournalBytes)")
            try execute("PRAGMA synchronous=NORMAL")
            try execute("PRAGMA cache_size=-\(Self.cacheKilobytes)")
            try execute("PRAGMA temp_store=FILE")
            if try !hasCompleteSchema() {
                try execute("BEGIN IMMEDIATE")
                do {
                    try execute("""
                        CREATE TABLE IF NOT EXISTS entries (
                            id TEXT PRIMARY KEY, kind TEXT NOT NULL, library TEXT NOT NULL,
                            parent TEXT, title TEXT NOT NULL, year INTEGER NOT NULL, added REAL NOT NULL,
                            ordinal INTEGER NOT NULL, live INTEGER NOT NULL, payload BLOB NOT NULL
                        );
                        CREATE TABLE IF NOT EXISTS state (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                        CREATE TABLE IF NOT EXISTS details_state (
                            id TEXT PRIMARY KEY, library TEXT NOT NULL, stamp TEXT NOT NULL
                        );
                        CREATE TABLE IF NOT EXISTS lineup (
                            key TEXT PRIMARY KEY, token TEXT NOT NULL, payload BLOB NOT NULL
                        );
                        CREATE TABLE IF NOT EXISTS played_facts (
                            id TEXT PRIMARY KEY, revision TEXT NOT NULL, payload TEXT NOT NULL
                        );
                        CREATE TABLE IF NOT EXISTS title_matches (
                            id TEXT PRIMARY KEY, query TEXT NOT NULL, tmdb TEXT, checked REAL NOT NULL
                        );
                        """)
                    try createIndexes()
                    try execute("COMMIT")
                } catch {
                    try? execute("ROLLBACK")
                    throw error
                }
            }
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
        let changesLive = try table == .entries && (record.isLive
            || count(where: "id = ? AND live = 1", values: [record.item.id]) > 0)
        try insert(record, sealed: seal(record), overwrite: overwrite, into: table)
        if changesLive { try invalidateLineup() }
    }

    private func insert(_ record: IPTVRecord, sealed: Data, overwrite: Bool, into table: Table) throws {
        let item = record.item
        if overwrite, table == .entries, try updatePayload(record, sealed: sealed) { return }
        let sql = """
            INSERT OR \(overwrite ? "REPLACE" : "IGNORE") INTO \(table.rawValue)
            (id,kind,library,parent,title,year,added,ordinal,live,payload) VALUES(?,?,?,?,?,?,?,?,?,?)
            """
        let statement = try writeStatement(sql)
        defer { resetWriteStatement(statement) }
        try bindEntry(record, sealed: sealed, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw Self.databaseError(sqlite3_extended_errcode(db))
        }
    }

    private func updatePayload(_ record: IPTVRecord, sealed: Data) throws -> Bool {
        let statement = try writeStatement("""
            UPDATE entries SET payload = ?10 WHERE id = ?1 AND kind = ?2 AND library = ?3 AND parent IS ?4
            AND title = ?5 AND year = ?6 AND added = ?7 AND ordinal = ?8 AND live = ?9
            """)
        defer { resetWriteStatement(statement) }
        try bindEntry(record, sealed: sealed, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw Self.databaseError(sqlite3_extended_errcode(db))
        }
        return sqlite3_changes(db) == 1
    }

    private func bindEntry(_ record: IPTVRecord, sealed: Data, to statement: OpaquePointer) throws {
        let item = record.item
        try bind([item.id, item.kind.rawValue, item.libraryID ?? "", record.parentID, item.title], to: statement)
        guard sqlite3_bind_int64(statement, 6, Int64(item.productionYear ?? 0)) == SQLITE_OK,
              sqlite3_bind_double(statement, 7, item.librarySortValues?.dateAdded?.timeIntervalSince1970 ?? 0) == SQLITE_OK,
              sqlite3_bind_int64(statement, 8, Int64(item.episodeNumber ?? item.seasonNumber ?? 0)) == SQLITE_OK,
              sqlite3_bind_int64(statement, 9, record.isLive ? 1 : 0) == SQLITE_OK else {
            throw Self.databaseError(sqlite3_extended_errcode(db))
        }
        let status = sealed.withUnsafeBytes {
            sqlite3_bind_blob(statement, 10, $0.baseAddress, Int32($0.count), Self.transient)
        }
        guard status == SQLITE_OK else {
            throw Self.databaseError(status)
        }
    }

    func stage(_ record: IPTVRecord) throws {
        try storageLifecycle?.checkAccess()
        let id = record.item.id
        let sealed = try seal(record)
        if hasIncomingRefresh { try deleteRow(id, from: "incoming_refresh") }
        if !importLibraryWasEmpty, try savedIdentity(id) == sealed.prefix(RepeatableSealer.identityLength) {
            try deleteRow(id, from: "incoming")
            try keepForImport(id)
        } else {
            if hasIncomingKeep { try deleteRow(id, from: "incoming_keep") }
            try insert(record, sealed: sealed, overwrite: true, into: .incoming)
        }
    }

    private func seal(_ record: IPTVRecord) throws -> Data {
        try sealer.seal(encoder.encode(record))
    }

    private func savedIdentity(_ id: String) throws -> Data? {
        let statement = try writeStatement(
            "SELECT substr(payload,1,\(RepeatableSealer.identityLength)) FROM entries WHERE id = ?"
        )
        defer { resetWriteStatement(statement) }
        try bind([id], to: statement)
        switch sqlite3_step(statement) {
        case SQLITE_DONE: return nil
        case SQLITE_ROW:
            guard let bytes = sqlite3_column_blob(statement, 0) else { return nil }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
        default: throw Self.databaseError(sqlite3_extended_errcode(db))
        }
    }

    private func deleteRow(_ id: String, from table: String) throws {
        let statement = try writeStatement("DELETE FROM \(table) WHERE id = ?")
        defer { resetWriteStatement(statement) }
        try bind([id], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    func insertPlaylistLive(
        _ record: IPTVRecord,
        secrets: Set<String>,
        collidedIDs: inout Set<String>,
        onStaged: (_ stored: IPTVRecord, _ renamedPrevious: (oldID: String, record: IPTVRecord)?) -> Void = { _, _ in }
    ) throws {
        guard let url = record.streamURL else { throw IPTVError.malformed }
        let legacyID = record.item.id
        let fingerprint = IPTVMapping.playlistEndpointFingerprint(url, secrets: secrets)
        func collidedID(_ fingerprint: String) throws -> String {
            if let saved = try records(where: "id = ?", values: [legacyID], limit: 1).first?.streamURL,
               IPTVMapping.playlistEndpointFingerprint(saved, secrets: secrets) == fingerprint { return legacyID }
            return legacyID + "-" + fingerprint.prefix(24)
        }
        var incoming = record
        var renamedPrevious: (oldID: String, record: IPTVRecord)?
        if !collidedIDs.contains(legacyID), try contains(legacyID, in: .incoming),
           var previous = try records(where: "id = ?", values: [legacyID], limit: 1, in: .incoming).first,
           let previousURL = previous.streamURL {
            let previousFingerprint = IPTVMapping.playlistEndpointFingerprint(previousURL, secrets: secrets)
            if previousFingerprint != fingerprint {
                collidedIDs.insert(legacyID)
                previous.item.id = try collidedID(previousFingerprint)
                if previous.item.id != legacyID {
                    try insert(previous, into: .incoming)
                    try dropFromImport(legacyID)
                    renamedPrevious = (legacyID, previous)
                }
            }
        }
        if collidedIDs.contains(legacyID) { incoming.item.id = try collidedID(fingerprint) }
        try insert(incoming, into: .incoming)
        onStaged(incoming, renamedPrevious)
    }

    func dataVersion() throws -> Int64 {
        let statement = try prepare("PRAGMA data_version")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        return sqlite3_column_int64(statement, 0)
    }

    func lineup(token: String, includePosterURLs: Bool = true) throws -> [IPTVLineupEntry]? {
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
        return IPTVLineupEntry.decode(opened, includePosterURLs: includePosterURLs)
    }

    func liveLineupEntries() throws -> [IPTVLineupEntry] {
        let statement = try prepare("SELECT payload FROM entries WHERE live = 1 ORDER BY title COLLATE NOCASE, id")
        defer { sqlite3_finalize(statement) }
        let decoder = JSONDecoder()
        var entries: [IPTVLineupEntry] = []
        var rowCount = 0
        while true {
            if rowCount & 255 == 0 { try Task.checkCancellation() }
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return entries }
            guard status == SQLITE_ROW else {
                throw Self.databaseError(sqlite3_extended_errcode(db))
            }
            guard let bytes = sqlite3_column_blob(statement, 0) else { throw IPTVError.storage }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            let decoded = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
            entries.append(IPTVLineupEntry(try decoder.decode(IPTVRecord.self, from: decoded)))
            rowCount += 1
        }
    }

    private func orderedLiveLineupEntries(
        stagedLiveEntries: [String: IPTVLineupEntry]
    ) throws -> [IPTVLineupEntry] {
        let statement = try prepare("SELECT id FROM entries WHERE live = 1 ORDER BY title COLLATE NOCASE, id")
        defer { sqlite3_finalize(statement) }
        var ordered: [IPTVLineupEntry] = []
        ordered.reserveCapacity(stagedLiveEntries.count)
        var rowCount = 0
        while true {
            if rowCount & 255 == 0 { try Task.checkCancellation() }
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return ordered }
            guard status == SQLITE_ROW else {
                throw Self.databaseError(sqlite3_extended_errcode(db))
            }
            guard let rawID = sqlite3_column_text(statement, 0) else { throw IPTVError.storage }
            let id = String(cString: rawID)
            if let entry = stagedLiveEntries[id] {
                ordered.append(entry)
            } else {
                ordered.append(IPTVLineupEntry(try record(id)))
            }
            rowCount += 1
        }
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

    private func invalidateLineup() throws {
        try setState("live-revision", UUID().uuidString)
        try execute("DELETE FROM lineup")
    }

    func record(_ id: String) throws -> IPTVRecord {
        let statement = try writeStatement("SELECT payload FROM entries WHERE id = ?")
        defer { resetWriteStatement(statement) }
        try bind([id], to: statement)
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { throw AppError.notFound }
        guard result == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        guard let bytes = sqlite3_column_blob(statement, 0) else { throw IPTVError.storage }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
        let decoded = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
        return try JSONDecoder().decode(IPTVRecord.self, from: decoded)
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
        let statement = try prepare(
            "SELECT payload FROM \(table.rawValue) WHERE \(predicate) ORDER BY \(order) LIMIT ? OFFSET ?"
        )
        defer { sqlite3_finalize(statement) }
        try bind(values + [String(min(limit, 2_000)), String(start)], to: statement)
        var records: [IPTVRecord] = []
        while true {
            try Task.checkCancellation()
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return records }
            guard status == SQLITE_ROW else {
                throw Self.databaseError(sqlite3_extended_errcode(db))
            }
            guard let bytes = sqlite3_column_blob(statement, 0) else { throw IPTVError.storage }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            let decoded = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
            records.append(try JSONDecoder().decode(IPTVRecord.self, from: decoded))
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
        let statement = try writeStatement("SELECT value FROM state WHERE key = ?")
        defer { resetWriteStatement(statement) }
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

    func detailsStamp(_ id: String) throws -> String? {
        if isReadOnly, try !hasTable("details_state") { return nil }
        let statement = try writeStatement("SELECT stamp FROM details_state WHERE id = ?")
        defer { resetWriteStatement(statement) }
        try bind([id], to: statement)
        switch sqlite3_step(statement) {
        case SQLITE_DONE: return nil
        case SQLITE_ROW: return sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? ""
        default: throw Self.databaseError(sqlite3_extended_errcode(db))
        }
    }

    func detailsFetched(_ id: String) throws -> Bool { try detailsStamp(id) != nil }

    func markDetailsFetched(_ id: String, library: String, stamp: String) throws {
        let statement = try writeStatement("INSERT OR REPLACE INTO details_state(id,library,stamp) VALUES(?,?,?)")
        defer { resetWriteStatement(statement) }
        try bind([id, library, stamp], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    func clearDetailsState() throws {
        try execute("DELETE FROM details_state")
        try execute("DELETE FROM state WHERE key LIKE '%-listing'")
    }

    func keepForImport(_ id: String) throws {
        hasIncomingKeep = true
        let statement = try writeStatement("INSERT OR IGNORE INTO incoming_keep(id) VALUES(?)")
        defer { resetWriteStatement(statement) }
        try bind([id], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    func refreshForImport(_ record: IPTVRecord, stamp: String) throws {
        try stage(record)
        try keepForImport(record.item.id)
        hasIncomingRefresh = true
        let statement = try writeStatement("INSERT OR REPLACE INTO incoming_refresh(id,stamp) VALUES(?,?)")
        defer { resetWriteStatement(statement) }
        try bind([record.item.id, stamp], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    static let maximumPlayedFacts = 8_192

    func storePlayedFacts(_ payload: String, id: String, revision: String, limit: Int = maximumPlayedFacts) throws {
        let statement = try writeStatement("INSERT OR REPLACE INTO played_facts(id,revision,payload) VALUES(?,?,?)")
        defer { resetWriteStatement(statement) }
        try bind([id, revision, payload], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        try execute("""
            DELETE FROM played_facts WHERE rowid IN (
                SELECT rowid FROM played_facts ORDER BY rowid DESC LIMIT -1 OFFSET \(max(limit, 0))
            )
            """)
    }

    func storeTitleMatch(id: String, query: String, tmdb: String?, checked: Date) throws {
        let statement = try writeStatement("INSERT OR REPLACE INTO title_matches(id,query,tmdb,checked) VALUES(?,?,?,?)")
        defer { resetWriteStatement(statement) }
        try bind([id, query, tmdb, String(checked.timeIntervalSince1970)], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    func titleMatches() throws -> [String: (query: String, tmdb: String?, checked: Date)] {
        if isReadOnly, try !hasTable("title_matches") { return [:] }
        let statement = try prepare("SELECT id, query, tmdb, checked FROM title_matches")
        defer { sqlite3_finalize(statement) }
        var result: [String: (query: String, tmdb: String?, checked: Date)] = [:]
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return result }
            guard status == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
            guard let id = sqlite3_column_text(statement, 0), let query = sqlite3_column_text(statement, 1) else {
                throw IPTVError.storage
            }
            result[String(cString: id)] = (
                String(cString: query), sqlite3_column_text(statement, 2).map { String(cString: $0) },
                Date(timeIntervalSince1970: sqlite3_column_double(statement, 3))
            )
        }
    }

    func matchedTMDBIDs(ids: [String]) throws -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        if isReadOnly, try !hasTable("title_matches") { return [:] }
        var result: [String: String] = [:]
        var start = 0
        while start < ids.count {
            let batch = Array(ids[start..<min(start + 500, ids.count)])
            start += batch.count
            let statement = try prepare(
                "SELECT id, tmdb FROM title_matches WHERE tmdb IS NOT NULL AND id IN (\(repeatElement("?", count: batch.count).joined(separator: ",")))"
            )
            defer { sqlite3_finalize(statement) }
            try bind(batch, to: statement)
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
                guard let id = sqlite3_column_text(statement, 0), let tmdb = sqlite3_column_text(statement, 1) else {
                    throw IPTVError.storage
                }
                result[String(cString: id)] = String(cString: tmdb)
            }
        }
        return result
    }

    func playedFacts(ids: [String]) throws -> [String: (revision: String, payload: String)] {
        guard !ids.isEmpty else { return [:] }
        if isReadOnly, try !hasTable("played_facts") { return [:] }
        var result: [String: (revision: String, payload: String)] = [:]
        var start = 0
        while start < ids.count {
            let batch = Array(ids[start..<min(start + 500, ids.count)])
            start += batch.count
            let statement = try prepare(
                "SELECT id, revision, payload FROM played_facts WHERE id IN (\(repeatElement("?", count: batch.count).joined(separator: ",")))"
            )
            defer { sqlite3_finalize(statement) }
            try bind(batch, to: statement)
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
                guard let id = sqlite3_column_text(statement, 0), let revision = sqlite3_column_text(statement, 1),
                      let payload = sqlite3_column_text(statement, 2) else { throw IPTVError.storage }
                result[String(cString: id)] = (String(cString: revision), String(cString: payload))
            }
        }
        return result
    }

    func dropFromImport(_ id: String) throws {
        for table in Self.importTables { try deleteRow(id, from: table) }
    }

    func restartImport() throws {
        for table in Self.importTables { try execute("DELETE FROM \(table)") }
        hasIncomingKeep = false
        hasIncomingRefresh = false
    }

    private static let importTables = ["incoming", "incoming_keep", "incoming_refresh"]

    func withStagingBatch(_ body: () throws -> Void) throws {
        try open()
        guard let db, sqlite3_get_autocommit(db) != 0 else {
            try body()
            return
        }
        try execute("BEGIN")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            if let db = self.db, sqlite3_get_autocommit(db) == 0 {
                try? execute("ROLLBACK")
            }
            throw error
        }
    }

    private func isLibraryEmpty(_ library: String?) throws -> Bool {
        let statement: OpaquePointer
        if let library {
            statement = try prepare("SELECT 1 FROM entries WHERE library = ? LIMIT 1")
            try bind([library], to: statement)
        } else {
            statement = try prepare("SELECT 1 FROM entries LIMIT 1")
        }
        defer { sqlite3_finalize(statement) }
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return true }
        if status == SQLITE_ROW { return false }
        throw Self.databaseError(sqlite3_extended_errcode(db))
    }

    func remove(library: String) throws {
        let statement = try prepare("DELETE FROM entries WHERE library = ?")
        defer { sqlite3_finalize(statement) }
        try bind([library], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    @discardableResult
    func beginImport(library: String? = nil) throws -> UUID {
        if importNeedsCleanup, importID == nil { try removeImportTable() }
        try execute("PRAGMA temp.cache_size=-\(importCacheKilobytes)")
        do {
            try execute("""
                CREATE TEMP TABLE incoming (
                    id TEXT PRIMARY KEY, kind TEXT NOT NULL, library TEXT NOT NULL,
                    parent TEXT, title TEXT NOT NULL, year INTEGER NOT NULL, added REAL NOT NULL,
                    ordinal INTEGER NOT NULL, live INTEGER NOT NULL, payload BLOB NOT NULL
                )
                """)
            try execute("CREATE TEMP TABLE incoming_keep (id TEXT PRIMARY KEY)")
            try execute("CREATE TEMP TABLE incoming_refresh (id TEXT PRIMARY KEY, stamp TEXT NOT NULL)")
            importLibraryWasEmpty = try isLibraryEmpty(library)
            hasIncomingKeep = false
            hasIncomingRefresh = false
            let id = UUID()
            importID = id
            importNeedsCleanup = true
            return id
        } catch {
            try? execute("PRAGMA cache_size=-\(Self.cacheKilobytes)")
            throw error
        }
    }

    func checkImport(_ id: UUID) throws {
        guard importID == id else { throw CancellationError() }
        try storageLifecycle?.checkAccess()
        try Task.checkCancellation()
    }

    func discardImport(_ id: UUID? = nil) {
        if let id, id != importID { return }
        importID = nil
        hasIncomingKeep = false
        hasIncomingRefresh = false
        importLibraryWasEmpty = false
        guard db != nil else { return }
        do {
            if storageLifecycle?.isActive == false { try closeForSuspension() }
            else {
                try removeImportTable()
                try execute("PRAGMA cache_size=-\(Self.cacheKilobytes)")
                reclaimJournal()
            }
        } catch { PlozzLog.networking.error("IPTV temporary catalogue could not be removed") }
    }

    private func removeImportTable() throws {
        for statement in writeStatements.values { sqlite3_finalize(statement) }
        writeStatements.removeAll()
        for table in Self.importTables { try execute("DROP TABLE IF EXISTS \(table)") }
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
        knownTables.removeAll()
        importNeedsCleanup = false
        IPTVCatalogStorage.release(url)
    }

    @discardableResult
    func commitImport(
        library: String?, scope: String, listingFingerprint: String? = nil,
        stagedLiveEntries: [String: IPTVLineupEntry]? = nil,
        progress: (Int) throws -> Void = { _ in }
    ) throws -> Bool {
        let performance = PerformanceDiagnostics.shared.begin(.playlistCommit, provider: .iptv)
        var outcome = PerformanceDiagnostics.Outcome.failed
        var copied = 0
        defer {
            performance?.finish(Task.isCancelled ? .cancelled : outcome, metrics: .init(rows: copied))
        }
        try Task.checkCancellation()
        try progress(0)
        try execute("PRAGMA cache_size=-\(importCacheKilobytes)")
        defer {
            do {
                try execute("PRAGMA cache_size=-\(Self.cacheKilobytes)")
                try execute("PRAGMA temp.cache_size=-\(Self.cacheKilobytes)")
            } catch { PlozzLog.networking.error("IPTV catalogue cache size could not be restored") }
        }
        try execute("BEGIN IMMEDIATE")
        do {
            let replacesLive = try library.map {
                try count(where: "library = ? AND live = 1", values: [$0]) > 0
            } ?? true
            let liveChanged = try replacesLive || count(where: "live = 1", in: .incoming) > 0
            if liveChanged { try invalidateLineup() }
            try keepUnchangedEntries()
            let changed = try count(where: "id NOT IN (SELECT id FROM incoming_keep)", in: .incoming)
            let rebuildsIndexes = try changed * 4 >= count(where: "1 = 1")
            if rebuildsIndexes { for (name, _) in Self.indexes { try execute("DROP INDEX \(name)") } }
            if let library { try removeReplacedEntries(library: library) }
            else { try execute("DELETE FROM entries WHERE id NOT IN (SELECT id FROM incoming_keep)") }
            var lastRowID: Int64 = 0
            while let nextRowID = try lastImportRow(after: lastRowID) {
                try Task.checkCancellation()
                try storageLifecycle?.checkAccess()
                try execute("""
                    INSERT INTO entries SELECT * FROM incoming
                    WHERE rowid > \(lastRowID) AND rowid <= \(nextRowID)
                    AND id NOT IN (SELECT id FROM incoming_keep)
                    """)
                copied += Int(sqlite3_changes(db))
                lastRowID = nextRowID
                try progress(copied)
            }
            try execute("""
                INSERT OR REPLACE INTO entries SELECT * FROM incoming WHERE id IN (SELECT id FROM incoming_refresh);
                UPDATE details_state SET stamp = (SELECT stamp FROM incoming_refresh WHERE id = details_state.id)
                WHERE id IN (SELECT id FROM incoming_refresh)
                """)
            if rebuildsIndexes { try createIndexes() }
            try Task.checkCancellation()
            try storageLifecycle?.checkAccess()
            if let library { try forgetDetailsOfReplacedEntries(library: library) }
            if let listingFingerprint { try setState("\(scope)-listing", listingFingerprint) }
            try setState(scope, String(Date().timeIntervalSince1970))
            try setState("\(scope)-revision", UUID().uuidString)
            var wroteLineup = false
            if liveChanged, let stagedLiveEntries, !stagedLiveEntries.isEmpty {
                let orderedEntries = try orderedLiveLineupEntries(stagedLiveEntries: stagedLiveEntries)
                let token = try IPTVCatalogReader.liveLineupToken(using: self)
                try saveLineup(orderedEntries, token: token)
                wroteLineup = true
            }
            try execute("COMMIT")
            outcome = .succeeded
            reclaimJournal()
            return wroteLineup
        } catch {
            outcome = IPTVPerformanceMetrics.outcome(for: error)
            if sqlite3_get_autocommit(db) == 0 {
                do { try execute("ROLLBACK") }
                catch { PlozzLog.networking.error("IPTV catalogue rollback failed") }
            }
            throw error
        }
    }

    private func removeReplacedEntries(library: String) throws {
        for kind in ["season", "episode"] {
            let statement = try prepare("""
                INSERT OR IGNORE INTO incoming_keep(id)
                SELECT id FROM entries WHERE library = ? AND kind = '\(kind)'
                AND parent IN (SELECT id FROM incoming_keep)
                """)
            defer { sqlite3_finalize(statement) }
            try bind([library], to: statement)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        }
        let statement = try prepare("DELETE FROM entries WHERE library = ? AND id NOT IN (SELECT id FROM incoming_keep)")
        defer { sqlite3_finalize(statement) }
        try bind([library], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    private func keepUnchangedEntries() throws {
        try execute("""
            INSERT OR IGNORE INTO incoming_keep(id)
            SELECT incoming.id FROM incoming JOIN entries ON entries.id = incoming.id
            WHERE substr(entries.payload,1,\(RepeatableSealer.identityLength))
                = substr(incoming.payload,1,\(RepeatableSealer.identityLength))
            """)
    }

    private func forgetDetailsOfReplacedEntries(library: String) throws {
        let statement = try prepare("DELETE FROM details_state WHERE library = ? AND id NOT IN (SELECT id FROM incoming_keep)")
        defer { sqlite3_finalize(statement) }
        try bind([library], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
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

    private func contains(_ id: String, in table: Table) throws -> Bool {
        let statement = try writeStatement("SELECT 1 FROM \(table.rawValue) WHERE id = ?")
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
