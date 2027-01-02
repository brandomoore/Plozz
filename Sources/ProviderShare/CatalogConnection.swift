import Foundation
import SQLite3
import CoreModels
import CoreNetworking

final class CatalogConnection {
    enum ImmediateTransactionResult: Sendable, Equatable {
        case committed
        case couldNotBegin
        case cancelled
        case commitFailed
        case nestedTransaction
        case rolledBack
    }

    private let url: URL
    private var handle: OpaquePointer?
    private var needsClose = false
    private var accessSuspended = false
    var db: OpaquePointer? {
        accessSuspended || needsClose ? nil : handle
    }
    private var schemaReadyForLifetime = false
    private(set) var schemaMigrationAttemptCount = 0

    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    static let searchMovieID = "COALESCE('movie:' || COALESCE(movie_group_key, movie_key), 'f:' || rel_path)"
    static let filenameProjection = "filename_provider_ids_v1"

    init(url: URL) {
        self.url = url
    }

    deinit {
        if let handle {
            let result = sqlite3_close_v2(handle)
            if result != SQLITE_OK {
                PlozzLog.boot(
                    "share.catalog DEINIT CLOSE FAILED file=\(url.lastPathComponent) code=\(result)"
                )
            }
        }
    }

    // MARK: - Open / schema

    func ensureOpen(legacyMetadataMigration: (CatalogConnection) -> Bool) -> Bool {
        guard !Task.isCancelled, !accessSuspended else { return false }
        if needsClose, !closeIfIdle() { return false }
        guard handle == nil else { return false }
        let pending = CatalogConnection(url: url)
        guard pending.open(flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX) else {
            return false
        }
        _ = pending.exec("PRAGMA journal_mode=WAL;")
        _ = pending.exec("PRAGMA synchronous=NORMAL;")
        if schemaReadyForLifetime, pending.schemaIsCurrent() {
            adopt(pending)
            return false
        }
        schemaReadyForLifetime = false
        schemaMigrationAttemptCount += 1
        let result = pending.migrate(legacyMetadataMigration: legacyMetadataMigration)
        adopt(pending)
        guard result == .committed else {
            PlozzLog.boot("share.catalog MIGRATION FAILED result=\(String(describing: result))")
            if result != .rolledBack || isInTransaction {
                needsClose = true
                _ = closeIfIdle()
            }
            return false
        }
        schemaReadyForLifetime = true
        return true
    }

    private func adopt(_ pending: CatalogConnection) {
        handle = pending.handle
        pending.handle = nil
    }

    private func migrate(legacyMetadataMigration: (CatalogConnection) -> Bool) -> ImmediateTransactionResult {
        var migrationSucceeded = true
        return immediateTransaction {
            func apply(_ sql: String) {
                if !exec(sql) { migrationSucceeded = false }
            }
            // Bump this key for schema changes; SQLite's cookie detects external edits.
            let schemaKey = "catalog_schema_v4_1"
            var current = false
            query("""
            SELECT 1 FROM meta
            WHERE key='\(schemaKey)' AND value=CAST((SELECT schema_version FROM pragma_schema_version) AS TEXT)
              AND (SELECT user_version FROM pragma_user_version)=4
              AND EXISTS(SELECT 1 FROM meta WHERE key='leading_sort_apostrophes_v1')
              AND EXISTS(SELECT 1 FROM meta WHERE key='enrichment_attempts_repaired_v1');
            """) { _ in current = true }
            if current { return legacyMetadataMigration(self) }

            apply("""
        CREATE TABLE IF NOT EXISTS assets(
            rel_path    TEXT PRIMARY KEY,
            basename    TEXT NOT NULL,
            size        INTEGER NOT NULL,
            modified_at REAL NOT NULL,
            first_seen_at REAL NOT NULL,
            last_scan   INTEGER NOT NULL,
            kind        TEXT NOT NULL,
            library     TEXT NOT NULL,
            title       TEXT NOT NULL,
            sort_title  TEXT NOT NULL,
            year        INTEGER,
            series_title TEXT,
            series_key  TEXT,
            season      INTEGER,
            episode     INTEGER,
            movie_key   TEXT,
            movie_title_key TEXT,
            movie_group_key TEXT
        );
        """)
        apply("CREATE INDEX IF NOT EXISTS idx_assets_lib ON assets(library, kind);")
        apply("CREATE INDEX IF NOT EXISTS idx_assets_series ON assets(series_key, season, episode);")
        apply("CREATE INDEX IF NOT EXISTS idx_assets_added ON assets(first_seen_at DESC);")
        apply("CREATE INDEX IF NOT EXISTS idx_assets_movies_sort ON assets(library, kind, sort_title);")
        apply("""
        CREATE TABLE IF NOT EXISTS dir_state(
            rel_path    TEXT PRIMARY KEY,
            modified_at REAL NOT NULL,
            last_scan   INTEGER NOT NULL
        );
        """)
        apply("CREATE INDEX IF NOT EXISTS idx_dir_state_scan ON dir_state(last_scan);")
        if !hasColumn(table: "dir_state", column: "listing") {
            apply("ALTER TABLE dir_state ADD COLUMN listing TEXT;")
        }
        apply("CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT);")
        apply("""
        CREATE TABLE IF NOT EXISTS enrichment(
            item_id     TEXT PRIMARY KEY,
            provider_ids_json TEXT,
            overview    TEXT,
            genres_json TEXT,
            runtime     REAL,
            poster_url  TEXT,
            backdrop_url TEXT,
            logo_url    TEXT,
            enriched_at REAL NOT NULL,
            enrich_version INTEGER NOT NULL,
            attempts INTEGER NOT NULL DEFAULT 0,
            title TEXT,
            cast_json TEXT
        );
        """)
        if !hasColumn(table: "enrichment", column: "attempts") {
            apply("ALTER TABLE enrichment ADD COLUMN attempts INTEGER NOT NULL DEFAULT 0;")
        }
        if !hasColumn(table: "enrichment", column: "cast_json") {
            apply("ALTER TABLE enrichment ADD COLUMN cast_json TEXT;")
        }
        if !hasColumn(table: "enrichment", column: "title") {
            apply("ALTER TABLE enrichment ADD COLUMN title TEXT;")
        }
        apply("""
        CREATE TABLE IF NOT EXISTS metadata_values(
            item_id TEXT NOT NULL,
            field TEXT NOT NULL,
            source TEXT NOT NULL,
            value_json TEXT NOT NULL,
            source_url TEXT,
            source_revision TEXT,
            refreshed_at REAL,
            expires_at REAL,
            PRIMARY KEY(item_id, field, source)
        );
        """)
        apply("CREATE INDEX IF NOT EXISTS idx_metadata_values_item ON metadata_values(item_id);")
        apply("""
        CREATE INDEX IF NOT EXISTS idx_local_nfo_revisions ON metadata_values(item_id, source_revision)
        WHERE source='localNFO';
        """)
        apply("""
        CREATE INDEX IF NOT EXISTS idx_movie_studio_candidates ON metadata_values(item_id)
        WHERE field='studios' AND source IN ('localNFO','filename');
        """)
        apply("""
        CREATE TABLE IF NOT EXISTS metadata_enrichment_state(
            item_id TEXT PRIMARY KEY,
            local_version INTEGER,
            external_version INTEGER,
            local_attempts INTEGER NOT NULL DEFAULT 0,
            external_attempts INTEGER NOT NULL DEFAULT 0
        );
        """)
        if !hasColumn(table: "assets", column: "movie_key") {
            apply("ALTER TABLE assets ADD COLUMN movie_key TEXT;")
        }
        if !hasColumn(table: "assets", column: "movie_title_key") {
            apply("ALTER TABLE assets ADD COLUMN movie_title_key TEXT;")
        }
        if !hasColumn(table: "assets", column: "movie_group_key") {
            apply("ALTER TABLE assets ADD COLUMN movie_group_key TEXT;")
        }
        apply("CREATE INDEX IF NOT EXISTS idx_assets_movie_key ON assets(library, kind, movie_key);")
        apply("CREATE INDEX IF NOT EXISTS idx_assets_movie_group ON assets(library, kind, movie_group_key);")
        apply("CREATE INDEX IF NOT EXISTS idx_assets_movie_key_direct ON assets(movie_key);")
        apply("CREATE INDEX IF NOT EXISTS idx_assets_movie_group_direct ON assets(movie_group_key);")
        // SQLite only uses this expression index when the query spells the COALESCE
        // expression with the same arguments in the same order.
        apply("""
        CREATE INDEX IF NOT EXISTS idx_assets_movie_group_resolved
        ON assets(COALESCE(movie_group_key, movie_key));
        """)
        apply("""
        CREATE INDEX IF NOT EXISTS idx_assets_movie_parent
        ON assets(library,kind,substr(rel_path,1,length(rel_path)-length(basename)-1));
        """)
        apply("""
        CREATE TABLE IF NOT EXISTS movie_alias(
            alias_id  TEXT PRIMARY KEY,
            group_key TEXT NOT NULL
        );
        """)
        apply("CREATE INDEX IF NOT EXISTS idx_movie_alias_group ON movie_alias(group_key);")
        apply("""
        CREATE TABLE IF NOT EXISTS series_merge(
            alias_key     TEXT PRIMARY KEY,
            canonical_key TEXT NOT NULL
        );
        """)
        apply("CREATE INDEX IF NOT EXISTS idx_series_merge_canonical ON series_merge(canonical_key);")
        apply("""
        CREATE INDEX IF NOT EXISTS idx_assets_movie_logical_sort
        ON assets(
          library, kind,
          COALESCE(movie_group_key, movie_key, rel_path),
          sort_title
        );
        """)
        apply("""
        CREATE INDEX IF NOT EXISTS idx_assets_recent_movies ON assets(
          CAST(first_seen_at / \(CatalogReadQueries.discoveryBucketSeconds) AS INTEGER) DESC,
          modified_at DESC, \(Self.searchMovieID)
        ) WHERE library='movies' AND kind='movie';
        """)
        apply("""
        CREATE INDEX IF NOT EXISTS idx_assets_search_movies
        ON assets(library, title COLLATE NOCASE, \(Self.searchMovieID), year)
        WHERE library='movies' AND kind='movie';
        """)
        apply("""
        CREATE INDEX IF NOT EXISTS idx_assets_search_series
        ON assets(library, series_title COLLATE NOCASE, series_key, year)
        WHERE kind='episode' AND series_key IS NOT NULL;
        """)
        if migrationSucceeded, !legacyMetadataMigration(self) {
            migrationSucceeded = false
        }

        // MARK: Step 3 — NFO / explicit-id schema (v2)
        apply("""
        CREATE TABLE IF NOT EXISTS local_metadata_files(
            rel_path TEXT PRIMARY KEY,
            parent_dir TEXT NOT NULL,
            basename TEXT NOT NULL,
            kind TEXT NOT NULL,
            size INTEGER NOT NULL,
            modified_at REAL NOT NULL,
            stable_file_id TEXT,
            strong_etag TEXT,
            change_token TEXT,
            associated_video_rel_path TEXT,
            last_scan INTEGER NOT NULL,
            fingerprint TEXT,
            scan_generation_bound INTEGER NOT NULL DEFAULT 0,
            processed_fingerprint TEXT,
            status TEXT NOT NULL DEFAULT 'pending',
            local_attempts INTEGER NOT NULL DEFAULT 0,
            parser_version INTEGER,
            associated_item_id TEXT,
            updated_at REAL
        );
        """)
        apply("CREATE INDEX IF NOT EXISTS idx_local_metadata_files_status ON local_metadata_files(status);")
        apply("CREATE INDEX IF NOT EXISTS idx_local_metadata_files_parent ON local_metadata_files(parent_dir);")
        apply("CREATE INDEX IF NOT EXISTS idx_local_metadata_files_item ON local_metadata_files(associated_item_id);")
        apply("""
        CREATE TABLE IF NOT EXISTS local_metadata_file_values(
            rel_path TEXT NOT NULL,
            field TEXT NOT NULL,
            value_json TEXT NOT NULL,
            PRIMARY KEY(rel_path, field)
        );
        """)
        if !hasColumn(table: "assets", column: "metadata_root") {
            apply("ALTER TABLE assets ADD COLUMN metadata_root TEXT;")
        }
        apply("CREATE INDEX IF NOT EXISTS idx_assets_metadata_root ON assets(metadata_root);")
        if !hasColumn(table: "assets", column: "explicit_ids_json") {
            apply("ALTER TABLE assets ADD COLUMN explicit_ids_json TEXT;")
        }
        for (name, event) in [
            ("insert", "INSERT"),
            ("delete", "DELETE"),
            ("update", "UPDATE OF rel_path,kind,library,movie_key,movie_group_key,series_key,explicit_ids_json")
        ] {
            apply("""
            CREATE TRIGGER IF NOT EXISTS invalidate_filename_ids_\(name) AFTER \(event) ON assets
            BEGIN
              DELETE FROM meta WHERE key='\(Self.filenameProjection)';
            END;
            """)
        }
        // MARK: Step 4 — local artwork inventory / associations (v3)
        apply("""
        CREATE TABLE IF NOT EXISTS local_artwork_files(
            rel_path TEXT PRIMARY KEY,
            catalog_artwork_id TEXT,
            parent_dir TEXT NOT NULL,
            basename TEXT NOT NULL,
            extension TEXT NOT NULL,
            name_stem TEXT NOT NULL,
            name_role TEXT,
            explicit_media_stem TEXT,
            numbered_alternative INTEGER,
            language TEXT,
            season INTEGER,
            is_specials INTEGER NOT NULL DEFAULT 0,
            folder_kind TEXT NOT NULL,
            size INTEGER NOT NULL,
            modified_at REAL NOT NULL,
            stable_file_id TEXT,
            strong_etag TEXT,
            change_token TEXT,
            fingerprint TEXT NOT NULL,
            scan_generation_bound INTEGER NOT NULL DEFAULT 0,
            last_scan INTEGER NOT NULL,
            probe_status TEXT NOT NULL DEFAULT 'pending',
            probe_version INTEGER,
            processed_fingerprint TEXT,
            width INTEGER,
            height INTEGER,
            content_type TEXT,
            probe_attempts INTEGER NOT NULL DEFAULT 0,
            updated_at REAL
        );
        """)
        if !hasColumn(table: "local_artwork_files", column: "catalog_artwork_id") {
            apply("ALTER TABLE local_artwork_files ADD COLUMN catalog_artwork_id TEXT;")
        }
        apply("CREATE UNIQUE INDEX IF NOT EXISTS idx_local_artwork_files_catalog_id ON local_artwork_files(catalog_artwork_id);")
        apply("CREATE INDEX IF NOT EXISTS idx_local_artwork_files_status ON local_artwork_files(probe_status, last_scan);")
        apply("CREATE INDEX IF NOT EXISTS idx_local_artwork_files_parent ON local_artwork_files(parent_dir);")
        apply("CREATE INDEX IF NOT EXISTS idx_local_artwork_files_scan ON local_artwork_files(last_scan);")
        apply("""
        CREATE TABLE IF NOT EXISTS local_artwork_associations(
            item_id TEXT NOT NULL,
            placement TEXT NOT NULL,
            artwork_rel_path TEXT NOT NULL,
            rank INTEGER NOT NULL,
            selected_order INTEGER NOT NULL,
            PRIMARY KEY(item_id, placement, artwork_rel_path)
        );
        """)
        apply("CREATE INDEX IF NOT EXISTS idx_local_artwork_associations_item ON local_artwork_associations(item_id, placement, selected_order);")
        apply("CREATE INDEX IF NOT EXISTS idx_local_artwork_associations_path ON local_artwork_associations(artwork_rel_path);")
        apply("""
        CREATE TABLE IF NOT EXISTS extras(
            canonical_path TEXT PRIMARY KEY,
            rel_path TEXT NOT NULL,
            parent_dir TEXT NOT NULL,
            basename TEXT NOT NULL,
            size INTEGER NOT NULL,
            modified_at REAL NOT NULL,
            last_scan INTEGER NOT NULL,
            kind TEXT NOT NULL,
            title TEXT NOT NULL,
            supports_resume INTEGER NOT NULL,
            owner_path TEXT NOT NULL,
            owner_file_rel_path TEXT,
            owner_id TEXT,
            owner_kind TEXT,
            owner_title TEXT
        );
        """)
        apply("CREATE UNIQUE INDEX IF NOT EXISTS idx_extras_rel_path ON extras(rel_path);")
        apply("CREATE INDEX IF NOT EXISTS idx_extras_owner ON extras(owner_id, kind);")
        apply("CREATE INDEX IF NOT EXISTS idx_extras_parent ON extras(parent_dir);")
        apply("CREATE INDEX IF NOT EXISTS idx_extras_scan ON extras(last_scan);")
        apply("""
        CREATE TABLE IF NOT EXISTS playable_inventory(
            rel_path TEXT PRIMARY KEY,
            parent_dir TEXT NOT NULL,
            last_scan INTEGER NOT NULL
        );
        """)
        apply("CREATE INDEX IF NOT EXISTS idx_playable_inventory_parent ON playable_inventory(parent_dir);")
        apply("""
        CREATE INDEX IF NOT EXISTS idx_playable_inventory_scan_path
        ON playable_inventory(last_scan,rel_path);
        """)
        apply("DROP INDEX IF EXISTS idx_playable_inventory_scan;")
        // Use the old identity so a series left behind by a split also loses its ambiguous
        // match.
        let oldItem = "(CASE OLD.kind WHEN 'movie' THEN 'f:' || OLD.rel_path ELSE 'series:' || OLD.series_key END)"
        apply("DROP TRIGGER IF EXISTS invalidate_reclassified_match;")
        apply("""
        CREATE TRIGGER IF NOT EXISTS invalidate_reclassified_match_v2 AFTER UPDATE OF title ON assets
        WHEN OLD.kind IS NOT NEW.kind OR OLD.year IS NOT NEW.year OR OLD.title IS NOT NEW.title
          OR OLD.series_key IS NOT NEW.series_key OR OLD.series_title IS NOT NEW.series_title
          OR OLD.season IS NOT NEW.season OR OLD.episode IS NOT NEW.episode
        BEGIN
          DELETE FROM enrichment WHERE item_id=\(oldItem);
          DELETE FROM metadata_values WHERE item_id=\(oldItem) AND source NOT IN ('localNFO','filename','localArtwork');
          UPDATE metadata_enrichment_state SET external_version=NULL, external_attempts=0 WHERE item_id=\(oldItem);
        END;
        """)
        apply("PRAGMA user_version=4;")
        if !hasMetaFlag("leading_sort_apostrophes_v1") {
            guard runUpdate("""
                UPDATE assets SET sort_title=ltrim(sort_title, ?1)
                WHERE ltrim(sort_title, ?1) NOT IN ('', sort_title);
                """, bind: { Self.bindText($0, 1, MediaItemSortOrder.leadingApostrophes) })
            else { return false }
            apply("INSERT INTO meta(key, value) VALUES('leading_sort_apostrophes_v1', '1');")
        }
        if !hasMetaFlag("enrichment_attempts_repaired_v1") {
            apply("""
            UPDATE enrichment SET attempts = 0
            WHERE attempts > 0
              AND provider_ids_json IS NULL AND overview IS NULL AND poster_url IS NULL
              AND backdrop_url IS NULL AND logo_url IS NULL;
            """)
            apply("""
            INSERT OR REPLACE INTO meta(key, value)
            VALUES('enrichment_attempts_repaired_v1', '1');
            """)
        }
        apply("""
        INSERT OR REPLACE INTO meta(key, value)
        SELECT '\(schemaKey)', CAST(schema_version AS TEXT) FROM pragma_schema_version;
        """)
        return migrationSucceeded
        }
    }

    // MARK: - Small SQLite helpers

    private func schemaIsCurrent() -> Bool {
        var userVersion: Int32?
        query("PRAGMA user_version;") {
            userVersion = sqlite3_column_int($0, 0)
        }
        guard userVersion == 4 else { return false }

        let requiredTables: Set<String> = [
            "assets",
            "dir_state",
            "meta",
            "enrichment",
            "metadata_values",
            "metadata_enrichment_state",
            "movie_alias",
            "series_merge",
            "local_metadata_files",
            "local_metadata_file_values",
            "local_artwork_files",
            "local_artwork_associations",
            "extras"
        ]
        var presentTables = Set<String>()
        var hasMatchTrigger = false
        query("SELECT name, type FROM sqlite_master WHERE type='table' OR (type='trigger' AND name='invalidate_reclassified_match_v2');") {
            if let name = Self.columnText($0, 0) {
                if Self.columnText($0, 1) == "table" { presentTables.insert(name) }
                else { hasMatchTrigger = true }
            }
        }
        guard hasMatchTrigger, requiredTables.isSubset(of: presentTables) else { return false }
        return hasColumn(table: "assets", column: "movie_group_key")
            && hasColumn(table: "local_artwork_files", column: "catalog_artwork_id")
            && hasMetaFlag("leading_sort_apostrophes_v1")
    }

    private func open(flags: Int32) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            PlozzLog.boot("share.catalog DIRECTORY UNAVAILABLE file=\(url.lastPathComponent)")
            return false
        }
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard result == SQLITE_OK, let handle else {
            PlozzLog.boot(
                "share.catalog OPEN FAILED file=\(url.lastPathComponent) code=\(result)"
            )
            if let handle { sqlite3_close(handle) }
            return false
        }
        self.handle = handle
        return true
    }

    func setAccessSuspended(_ suspended: Bool) {
        accessSuspended = suspended
    }

    var isClosed: Bool { handle == nil }

    var isInTransaction: Bool {
        guard let handle else { return false }
        return sqlite3_get_autocommit(handle) == 0
    }

    @discardableResult
    func withImmediateTransaction(_ body: () -> Bool) -> Bool {
        let result = immediateTransaction(body)
        if result != .committed {
            PlozzLog.boot(
                "share.catalog TRANSACTION FAILED result=\(String(describing: result))"
            )
        }
        return result == .committed
    }

    @discardableResult
    func immediateTransaction(_ body: () -> Bool) -> ImmediateTransactionResult {
        guard !Task.isCancelled else { return .cancelled }
        guard !isInTransaction else { return .nestedTransaction }
        guard exec("BEGIN IMMEDIATE;") else { return .couldNotBegin }
        if let db {
            sqlite3_progress_handler(db, 1_000, { _ in
                withUnsafeCurrentTask { task in
                    task?.isCancelled == true
                } ? 1 : 0
            }, nil)
        }
        var committed = false
        defer {
            if let db {
                sqlite3_progress_handler(db, 0, nil, nil)
            }
            if !committed, !exec("ROLLBACK;") {
                let code = db.map { sqlite3_errcode($0) } ?? SQLITE_MISUSE
                let activeTransaction = isInTransaction ? 1 : 0
                PlozzLog.boot(
                    "share.catalog ROLLBACK FAILED code=\(code) activeTransaction=\(activeTransaction)"
                )
            }
        }
        guard body() else {
            return Task.isCancelled ? .cancelled : .rolledBack
        }
        guard !Task.isCancelled else { return .cancelled }
        committed = exec("COMMIT;")
        if committed { return .committed }
        return Task.isCancelled ? .cancelled : .commitFailed
    }

    @discardableResult
    func closeForSuspension() -> Bool {
        closeIfIdle()
    }

    private func closeIfIdle() -> Bool {
        guard let handle else {
            return true
        }
        guard !isInTransaction else {
            PlozzLog.boot(
                "share.catalog CLOSE BLOCKED transaction file=\(url.lastPathComponent)"
            )
            return false
        }
        // Suspension requires a definite close. `sqlite3_close` reports outstanding
        // statements as busy instead of deferring teardown.
        let result = sqlite3_close(handle)
        guard result == SQLITE_OK else {
            PlozzLog.boot(
                "share.catalog CLOSE FAILED file=\(url.lastPathComponent) code=\(result)"
            )
            return false
        }
        self.handle = nil
        needsClose = false
        return true
    }

    @discardableResult
    func exec(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    func hasColumn(table: String, column: String) -> Bool {
        var found = false
        query("PRAGMA table_info(\(table));") { stmt in
            if CatalogConnection.columnText(stmt, 1) == column { found = true }
        }
        return found
    }

    func hasMetaFlag(_ key: String) -> Bool {
        var found = false
        query("SELECT 1 FROM meta WHERE key=? LIMIT 1;", bind: { stmt in
            CatalogConnection.bindText(stmt, 1, key)
        }) { _ in found = true }
        return found
    }

    func query(_ sql: String, bind: (OpaquePointer?) -> Void = { _ in }, row: (OpaquePointer?) -> Void) {
        guard let db else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        while sqlite3_step(stmt) == SQLITE_ROW { row(stmt) }
    }

    func cancellableRead(
        _ sql: String, bind: (OpaquePointer) -> Void, continueAfterRow: (OpaquePointer) -> Bool
    ) -> Bool {
        guard !Task.isCancelled, let db else { return false }
        let ownsHandler = !isInTransaction // Transactions already own their cancellation handler.
        if ownsHandler {
            sqlite3_progress_handler(db, 1_000, { _ in
                withUnsafeCurrentTask { $0?.isCancelled == true } ? 1 : 0
            }, nil)
        }
        defer { if ownsHandler { sqlite3_progress_handler(db, 0, nil, nil) } }
        var stmt: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepared == SQLITE_OK, let stmt else {
            PlozzLog.networking.error("Share title search prepare failed (SQLite \(prepared)).")
            return false
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        while !Task.isCancelled {
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { return true }
            guard status == SQLITE_ROW else {
                if !Task.isCancelled { PlozzLog.networking.error("Share title search read failed (SQLite \(status)).") }
                return false
            }
            if !continueAfterRow(stmt) { return !Task.isCancelled }
        }
        return false
    }

    func runUpdate(_ sql: String, bind: (OpaquePointer) -> Void) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    static func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String) {
        sqlite3_bind_text(stmt, idx, value, -1, transient)
    }
    static func bindOptText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String?) {
        if let value { bindText(stmt, idx, value) } else { sqlite3_bind_null(stmt, idx) }
    }
    static func bindOptInt(_ stmt: OpaquePointer?, _ idx: Int32, _ value: Int?) {
        if let value { sqlite3_bind_int64(stmt, idx, Int64(value)) } else { sqlite3_bind_null(stmt, idx) }
    }
    static func columnText(_ stmt: OpaquePointer?, _ idx: Int32) -> String? {
        guard sqlite3_column_type(stmt, idx) != SQLITE_NULL, let c = sqlite3_column_text(stmt, idx) else { return nil }
        return String(cString: c)
    }
    static func columnDouble(_ stmt: OpaquePointer?, _ idx: Int32) -> Double {
        sqlite3_column_double(stmt, idx)
    }
    static func columnOptInt(_ stmt: OpaquePointer?, _ idx: Int32) -> Int? {
        sqlite3_column_type(stmt, idx) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, idx))
    }
}
