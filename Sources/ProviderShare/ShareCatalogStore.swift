import Foundation
import SQLite3
import CoreModels
import CoreNetworking
import MetadataKit
import MediaTransportCore

struct ShareScanResumeCheckpoint: Sendable, Equatable {
    let scanGeneration: UUID
    let scanID: Int64
    let frontierJSON: String
    let savedAt: TimeInterval
    let resumeStateJSON: String?

    init(
        scanGeneration: UUID,
        scanID: Int64,
        frontierJSON: String,
        savedAt: TimeInterval,
        resumeStateJSON: String? = nil
    ) {
        self.scanGeneration = scanGeneration
        self.scanID = scanID
        self.frontierJSON = frontierJSON
        self.savedAt = savedAt
        self.resumeStateJSON = resumeStateJSON
    }
}

actor ShareCatalogStore {
    struct ArtworkAssociationMaterializationStats: Sendable, Equatable {
        var passes: Int
        var assetRowsLoaded: Int
        var maximumRowsPerPass: Int
    }

    private let url: URL
    private let enrichmentSaveFailurePoint: EnrichmentSaveFailurePoint?
    private let metadataConfig: @Sendable () -> MetadataEnrichmentConfig
    private let connection: CatalogConnection
    private var db: OpaquePointer? {
        guard !isSuspended else { return nil }
        return connection.db
    }
    private var reconciler: ShareSeriesReconciler { ShareSeriesReconciler(connection: connection) }
    private var scanWriter: ScanCatalogWriter { ScanCatalogWriter(connection: connection) }
    private var localRepo: LocalMetadataRepository { LocalMetadataRepository(connection: connection) }
    private var artworkRepo: LocalArtworkRepository { LocalArtworkRepository(connection: connection) }
    private var enrichmentRepo: EnrichmentRepository { EnrichmentRepository(connection: connection) }
    private var extraRepo: ShareExtraRepository { ShareExtraRepository(connection: connection) }
    private var readQueries: CatalogReadQueries {
        CatalogReadQueries(
            connection: connection,
            normalizedMetadataReady: normalizedMetadataReady,
            metadataConfig: metadataConfig(),
            localMetadataPresence: localMetadataPresence
        )
    }
    private var normalizedMetadataReady = false
    private var lifecycleRevision: UInt64 = 0
    private var isSuspended = false
    private var suspendedCheckpointGeneration: UUID?
    private var suspendedCheckpointValues: [String: String] = [:]
    private var suspendedReadWaiters: [
        UUID: CheckedContinuation<Bool, Never>
    ] = [:]
    private var didEmitCatalogDiagnostics = false
    private let localMetadataPresence = LocalMetadataPresence()
    private var studioFacetCache = ShareStudioFacetCache()
    private var activeScanGeneration: UUID?
    private var pendingMergedSeriesLocalRepairs = Set<String>()
    private var artworkReferenceContext: (accountID: String, credentialRevision: CredentialRevision)?
    private let personalArtwork = PersonalVideoArtwork()
    private let unlistedCoverFolders: NSCache<NSString, NSString> = {
        let paths = NSCache<NSString, NSString>()
        paths.countLimit = 8_192
        return paths
    }()
    private var unlistedCoverCheck = (revision: UUID(), startedAt: Date())
    static let unlistedCoverLifetime: TimeInterval = 5 * 60
    private static let artworkReferenceContextMetaKey = "artwork_reference_context_v3"
    private var artworkReferenceContextPreparationCount = 0
    static let libraryAnimeContextMetaKey = "library_anime_context"
    private var artworkAssociationMaterializationStats = ArtworkAssociationMaterializationStats(
        passes: 0,
        assetRowsLoaded: 0,
        maximumRowsPerPass: 0
    )
    private let writeChunkBoundary: (@Sendable () async -> Void)?

    private static let writeChunkSize = 200
    init(
        accountKey: String,
        directory: URL? = nil,
        enrichmentSaveFailurePoint: EnrichmentSaveFailurePoint? = nil,
        metadataConfig: @escaping @Sendable () -> MetadataEnrichmentConfig = {
            MetadataEnrichmentConfig()
        },
        writeChunkBoundary: (@Sendable () async -> Void)? = nil
    ) {
        let base = directory ?? Self.defaultDirectory()
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let fileURL = base.appendingPathComponent("share-catalog-\(Self.sanitize(accountKey)).sqlite")
        self.url = fileURL
        self.connection = CatalogConnection(url: fileURL)
        self.enrichmentSaveFailurePoint = enrichmentSaveFailurePoint
        self.metadataConfig = metadataConfig
        self.writeChunkBoundary = writeChunkBoundary
    }

    // MARK: - Open / schema

    private func ensureOpen() {
        guard !isSuspended else { return }
        if connection.isClosed { studioFacetCache = ShareStudioFacetCache() }
        let becameReady = connection.ensureOpen(legacyMetadataMigration: { conn in
            let migration = EnrichmentRepository(connection: conn)
            guard !migration.metadataMigrationComplete() else { return true }
            guard migration.migrateLegacyEnrichmentMetadata(),
                  conn.exec("""
                      INSERT INTO meta(key, value) VALUES('metadata_values_migrated_v1', '1')
                      ON CONFLICT(key) DO UPDATE SET value=excluded.value;
                      """)
            else { return false }
            return true
        })
        if becameReady {
            normalizedMetadataReady = true
            repairAllLocalMetadataProjections()
            if !connection.hasMetaFlag(CatalogConnection.filenameProjection) {
                repairFilenameProviderIDs()
            }
        }
        emitCatalogDiagnosticsOnce()
    }

    /// Reopening SQLite to flush a checkpoint can leave a lock held during suspension. Keep the
    /// checkpoint in memory until resume.
    @discardableResult
    func prepareForSuspension(
        revision: UInt64,
        checkpoint: ShareScanResumeCheckpoint? = nil
    ) -> Bool {
        guard revision >= lifecycleRevision else { return false }
        lifecycleRevision = revision
        if !isSuspended {
            suspendedCheckpointGeneration = nil
            suspendedCheckpointValues.removeAll()
        }
        if let checkpoint {
            let expectedGeneration = activeScanGeneration ?? suspendedCheckpointGeneration
            if checkpoint.scanGeneration == expectedGeneration,
               checkpoint.scanID > 0,
               !checkpoint.frontierJSON.isEmpty,
               checkpoint.savedAt.isFinite {
                suspendedCheckpointGeneration = checkpoint.scanGeneration
                suspendedCheckpointValues = [
                    "resume_scan_id": String(checkpoint.scanID),
                    "resume_frontier": checkpoint.frontierJSON,
                    "resume_saved_at": String(checkpoint.savedAt)
                ]
                if let resumeStateJSON = checkpoint.resumeStateJSON,
                   !resumeStateJSON.isEmpty {
                    suspendedCheckpointValues["resume_checkpoint"] = resumeStateJSON
                }
            } else {
                PlozzLog.boot("share.catalog rejected suspension checkpoint")
            }
        }
        isSuspended = true
        activeScanGeneration = nil
        connection.setAccessSuspended(true)
        return connection.closeForSuspension()
    }

    @discardableResult
    func resumeAfterSuspension(revision: UInt64) -> Bool {
        guard revision >= lifecycleRevision else { return false }
        lifecycleRevision = revision
        guard isSuspended else { return true }
        guard connection.isClosed else { return false }
        isSuspended = false
        connection.setAccessSuspended(false)
        guard flushSuspendedCheckpoint() else {
            isSuspended = true
            connection.setAccessSuspended(true)
            _ = connection.closeForSuspension()
            return false
        }
        suspendedCheckpointGeneration = nil
        let waiters = Array(suspendedReadWaiters.values)
        suspendedReadWaiters.removeAll()
        waiters.forEach { $0.resume(returning: true) }
        return true
    }

    func isSuspendedForTesting() -> Bool { isSuspended }
    func suspendedReadWaiterCountForTesting() -> Int {
        suspendedReadWaiters.count
    }
    func schemaMigrationAttemptCountForTesting() -> Int {
        connection.schemaMigrationAttemptCount
    }
    func artworkReferenceContextPreparationCountForTesting() -> Int {
        artworkReferenceContextPreparationCount
    }

    private func flushSuspendedCheckpoint() -> Bool {
        guard !suspendedCheckpointValues.isEmpty else { return true }
        ensureOpen()
        guard db != nil else { return false }
        let values = suspendedCheckpointValues
        let committed = connection.withImmediateTransaction {
            for (key, value) in values {
                guard connection.runUpdate(
                    """
                    INSERT INTO meta(key,value) VALUES(?,?)
                    ON CONFLICT(key) DO UPDATE SET value=excluded.value;
                    """,
                    bind: {
                        CatalogConnection.bindText($0, 1, key)
                        CatalogConnection.bindText($0, 2, value)
                    }
                ) else { return false }
            }
            return true
        }
        if committed {
            suspendedCheckpointValues.removeAll()
        }
        return committed
    }

    private func waitUntilResumed() async -> Bool {
        while isSuspended {
            guard !Task.isCancelled else { return false }
            let id = UUID()
            let resumed = await withTaskCancellationHandler(operation: {
                await withCheckedContinuation(isolation: self) { continuation in
                    if Task.isCancelled {
                        continuation.resume(returning: false)
                    } else if !isSuspended {
                        continuation.resume(returning: true)
                    } else {
                        suspendedReadWaiters[id] = continuation
                    }
                }
            }, onCancel: {
                Task { await self.cancelSuspendedReadWaiter(id) }
            }, isolation: self)
            guard resumed else { return false }
        }
        return !Task.isCancelled
    }

    private func cancelSuspendedReadWaiter(_ id: UUID) {
        suspendedReadWaiters.removeValue(forKey: id)?.resume(returning: false)
    }

    private func withCatalogRead<T: Sendable>(
        unavailable: T,
        _ body: () -> T
    ) async -> T {
        guard await waitUntilResumed() else { return unavailable }
        ensureOpen()
        guard db != nil else { return unavailable }
        return body()
    }

    private func yieldAtWriteChunkBoundary() async {
        if let writeChunkBoundary {
            await writeChunkBoundary()
        } else {
            await Task.yield()
        }
    }

    private func emitCatalogDiagnosticsOnce() {
        guard FanoutDiagnostics.isEnabled, !didEmitCatalogDiagnostics else { return }
        didEmitCatalogDiagnostics = true
        FanoutDiagnostics.emit("SHARECAT " + readQueries.catalogSummary())
        let needles = (ProcessInfo.processInfo.environment["PLZXCATPROBE"] ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        for row in readQueries.pathProbe(needles) {
            FanoutDiagnostics.emit("SHARECAT " + row)
        }
        for row in readQueries.seriesKeySummary() {
            FanoutDiagnostics.emit("SHARECAT series " + row)
        }
    }

    // MARK: - Scan write path

    func activateScanGeneration(_ generation: UUID) {
        guard !isSuspended else { return }
        activeScanGeneration = generation
    }

    private func clearScanGeneration() {
        activeScanGeneration = nil
        suspendedCheckpointGeneration = nil
        suspendedCheckpointValues.removeAll()
    }

    @discardableResult
    func invalidateScanGeneration(
        revision expectedRevision: UInt64,
        scanGeneration: UUID? = nil
    ) -> Bool {
        guard expectedRevision == lifecycleRevision else { return false }
        if let scanGeneration, activeScanGeneration != scanGeneration { return false }
        clearScanGeneration()
        return true
    }

    func nextScanID(for generation: UUID) -> Int64? {
        guard admits(generation) else { return nil }
        let current = Int64(meta("scan_counter") ?? "0") ?? 0
        let next = current + 1
        return setMeta("scan_counter", String(next), scanGeneration: generation)
            ? next
            : nil
    }

    @discardableResult
    func upsert(
        _ assets: [CatalogAsset],
        scanID: Int64,
        now: Date = Date(),
        scanGeneration: UUID? = nil,
        directory: (path: String, modifiedAt: Date?, listing: String?, playablePaths: [String])? = nil
    ) async -> Bool {
        ensureOpen()
        let operationRevision = lifecycleRevision
        guard admits(scanGeneration, lifecycleRevision: operationRevision),
              db != nil, !assets.isEmpty else { return false }
        let started = Date()
        var slowestChunkMs = 0
        let sql = """
        INSERT INTO assets
          (rel_path, basename, size, modified_at, first_seen_at, last_scan,
           kind, library, title, sort_title, year, series_title, series_key, season, episode,
           movie_key, movie_title_key, metadata_root, explicit_ids_json)
        VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(rel_path) DO UPDATE SET
          basename=excluded.basename, size=excluded.size, modified_at=excluded.modified_at,
          last_scan=excluded.last_scan, kind=excluded.kind, library=excluded.library,
          title=excluded.title, sort_title=excluded.sort_title, year=excluded.year,
          series_title=excluded.series_title, series_key=excluded.series_key,
          season=excluded.season, episode=excluded.episode, movie_key=excluded.movie_key,
          movie_title_key=excluded.movie_title_key, metadata_root=excluded.metadata_root,
          explicit_ids_json=excluded.explicit_ids_json,
          movie_group_key=CASE
            WHEN assets.movie_key=excluded.movie_key
             AND assets.movie_title_key=excluded.movie_title_key
            THEN assets.movie_group_key
            ELSE NULL
          END;
        """
        let seriesAliases = reconciler.seriesMergeMap()

        var index = 0
        while index < assets.count {
            guard admits(
                scanGeneration,
                lifecycleRevision: operationRevision
            ) else { return false }
            let end = min(index + Self.writeChunkSize, assets.count)
            let chunkStarted = Date()
            let committed = connection.withImmediateTransaction {
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    return false
                }
                defer { sqlite3_finalize(stmt) }
                for a in assets[index..<end] {
                    guard !Task.isCancelled else { return false }
                    sqlite3_reset(stmt)
                    bindText(stmt, 1, a.relPath)
                    bindText(stmt, 2, a.basename)
                    sqlite3_bind_int64(stmt, 3, a.size)
                    sqlite3_bind_double(stmt, 4, a.modifiedAt.timeIntervalSince1970)
                    sqlite3_bind_double(stmt, 5, now.timeIntervalSince1970)
                    sqlite3_bind_int64(stmt, 6, scanID)
                    bindText(stmt, 7, a.kind.rawValue)
                    bindText(stmt, 8, a.library.rawValue)
                    bindText(stmt, 9, a.title)
                    let libraryTitle = a.kind == .episode ? (a.seriesTitle ?? a.title) : a.title
                    bindText(stmt, 10, ShareCatalogID.sortTitle(from: libraryTitle))
                    bindOptInt(stmt, 11, a.year)
                    bindOptText(stmt, 12, a.seriesTitle)
                    bindOptText(
                        stmt,
                        13,
                        a.seriesKey.map {
                            ShareSeriesReconciler.resolveAlias($0, in: seriesAliases)
                        }
                    )
                    bindOptInt(stmt, 14, a.season)
                    bindOptInt(stmt, 15, a.episode)
                    bindOptText(stmt, 16, a.movieKey)
                    bindOptText(stmt, 17, a.movieTitleKey)
                    bindOptText(stmt, 18, a.metadataRoot)
                    bindOptText(
                        stmt,
                        19,
                        a.explicitProviderIDs.isEmpty ? nil : encodeJSON(a.explicitProviderIDs)
                    )
                    guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
                }
                if let directory {
                    guard end == assets.count else { return true }
                    return writePlayablePaths(directory.playablePaths, scanID: scanID)
                        && recordDirectory(
                            relPath: directory.path, modifiedAt: directory.modifiedAt,
                            listing: directory.listing, scanID: scanID, scanGeneration: scanGeneration
                        )
                }
                return writePlayablePaths(assets[index..<end].map(\.relPath), scanID: scanID)
            }
            guard committed else {
                PlozzLog.boot("share.catalog asset upsert rolled back count=\(end - index)")
                return false
            }
            slowestChunkMs = max(slowestChunkMs, Int(Date().timeIntervalSince(chunkStarted) * 1_000))
            index = end
            if index < assets.count { await yieldAtWriteChunkBoundary() }
        }
        reassociateArtwork(afterUpserting: assets)
        if slowestChunkMs >= 20 {
            PlozzLog.boot(
                "share.catalog slow upsert files=\(assets.count) total=\(Int(Date().timeIntervalSince(started) * 1_000))ms maxChunk=\(slowestChunkMs)ms"
            )
        }
        return true
    }

    @discardableResult
    func upsertExtras(
        _ extras: [CatalogExtraCandidate],
        scanID: Int64,
        scanGeneration: UUID? = nil,
        recordPlayableInventory: Bool = true
    ) -> Bool {
        ensureOpen()
        guard admits(scanGeneration), db != nil, !extras.isEmpty else { return false }
        guard extraRepo.upsert(extras, scanID: scanID) else {
            PlozzLog.boot("share.catalog extras upsert failed count=\(extras.count)")
            return false
        }
        if recordPlayableInventory {
            _ = upsertPlayablePaths(
                extras.map(\.relPath),
                scanID: scanID,
                scanGeneration: scanGeneration
            )
        }
        return true
    }

    func resolveExtraOwners(scanGeneration: UUID? = nil) {
        ensureOpen()
        guard admits(scanGeneration), db != nil else { return }
        guard extraRepo.resolveOwners(deleteUnresolved: false),
              extraRepo.removeResolvedAssetRows() else {
            PlozzLog.boot("share.catalog extras partial reconciliation failed")
            return
        }
    }

    func rebuildMovieGroups(scanGeneration: UUID? = nil) async {
        ensureOpen()
        let operationRevision = lifecycleRevision
        guard admits(scanGeneration, lifecycleRevision: operationRevision),
              db != nil else { return }
        let started = Date()

        var rows: [ScanCatalogWriter.MovieGroupingRow] = []
        query("""
        SELECT rel_path, movie_key, movie_title_key, year, movie_group_key
        FROM assets
        WHERE library='movies' AND kind='movie'
          AND movie_key IS NOT NULL AND movie_title_key IS NOT NULL;
        """) { stmt in
            guard let relPath = self.columnText(stmt, 0),
                  let movieKey = self.columnText(stmt, 1),
                  let titleKey = self.columnText(stmt, 2) else { return }
            rows.append(ScanCatalogWriter.MovieGroupingRow(
                relPath: relPath,
                movieKey: movieKey,
                titleKey: titleKey,
                year: self.columnOptInt(stmt, 3),
                existingGroup: self.columnText(stmt, 4)
            ))
        }

        let computeStarted = Date()
        let plan: ScanCatalogWriter.MovieGroupingPlan = await Task.detached(priority: .utility) {
            ScanCatalogWriter.movieGroupingPlan(rows: rows)
        }.value
        guard admits(
            scanGeneration,
            lifecycleRevision: operationRevision
        ) else { return }
        let computeMs = Int(Date().timeIntervalSince(computeStarted) * 1_000)

        await persistMovieAliases(
            plan.aliases,
            scanGeneration: scanGeneration,
            lifecycleRevision: operationRevision
        )
        guard admits(
            scanGeneration,
            lifecycleRevision: operationRevision
        ) else { return }

        guard !plan.assignments.isEmpty else {
            PlozzLog.boot(
                "share.catalog regroup rows=\(rows.count) changed=0 compute=\(computeMs)ms total=\(Int(Date().timeIntervalSince(started) * 1_000))ms"
            )
            return
        }
        var index = 0
        var slowestChunkMs = 0
        while index < plan.assignments.count {
            guard admits(
                scanGeneration,
                lifecycleRevision: operationRevision
            ) else { return }
            let end = min(index + Self.writeChunkSize, plan.assignments.count)
            let chunkStarted = Date()
            let committed = connection.withImmediateTransaction {
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(
                    db,
                    "UPDATE assets SET movie_group_key=? WHERE rel_path=?;",
                    -1,
                    &stmt,
                    nil
                ) == SQLITE_OK else { return false }
                defer { sqlite3_finalize(stmt) }
                for assignment in plan.assignments[index..<end] {
                    guard !Task.isCancelled else { return false }
                    sqlite3_reset(stmt)
                    bindText(stmt, 1, assignment.group)
                    bindText(stmt, 2, assignment.relPath)
                    guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
                }
                return true
            }
            guard committed else {
                PlozzLog.boot(
                    "share.catalog movie regroup rolled back count=\(end - index)"
                )
                return
            }
            slowestChunkMs = max(slowestChunkMs, Int(Date().timeIntervalSince(chunkStarted) * 1_000))
            index = end
            if index < plan.assignments.count {
                await yieldAtWriteChunkBoundary()
            }
        }
        PlozzLog.boot(
            "share.catalog regroup rows=\(rows.count) changed=\(plan.assignments.count) compute=\(computeMs)ms total=\(Int(Date().timeIntervalSince(started) * 1_000))ms maxChunk=\(slowestChunkMs)ms"
        )
    }

    private func persistMovieAliases(
        _ aliases: [ScanCatalogWriter.MovieAlias],
        scanGeneration: UUID?,
        lifecycleRevision operationRevision: UInt64
    ) async {
        guard admits(scanGeneration, lifecycleRevision: operationRevision),
              !aliases.isEmpty else { return }
        var index = 0
        while index < aliases.count {
            guard admits(
                scanGeneration,
                lifecycleRevision: operationRevision
            ) else { return }
            let end = min(index + Self.writeChunkSize, aliases.count)
            let committed = connection.withImmediateTransaction {
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(
                    db,
                    """
                    INSERT INTO movie_alias(alias_id, group_key) VALUES(?,?)
                    ON CONFLICT(alias_id) DO UPDATE SET group_key=excluded.group_key;
                    """,
                    -1,
                    &stmt,
                    nil
                ) == SQLITE_OK else { return false }
                defer { sqlite3_finalize(stmt) }
                for alias in aliases[index..<end] {
                    guard !Task.isCancelled else { return false }
                    sqlite3_reset(stmt)
                    bindText(stmt, 1, alias.id)
                    bindText(stmt, 2, alias.group)
                    guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
                }
                return true
            }
            guard committed else { return }
            index = end
            if index < aliases.count { await yieldAtWriteChunkBoundary() }
        }
    }

    /// Only a complete, successful scan proves absence. Pruning after a partial walk deletes
    /// unvisited content.
    func pruneNotSeen(inScan scanID: Int64, scanGeneration: UUID? = nil) {
        ensureOpen()
        guard admits(scanGeneration), db != nil else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM assets WHERE last_scan <> ?;", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, scanID)
        _ = sqlite3_step(stmt)
    }

    @discardableResult
    func setMeta(_ key: String, _ value: String, scanGeneration: UUID? = nil) -> Bool {
        guard !isSuspended else { return false }
        ensureOpen()
        guard admits(scanGeneration), db != nil else { return false }
        let saved = connection.runUpdate(
            """
            INSERT INTO meta(key,value) VALUES(?,?)
            ON CONFLICT(key) DO UPDATE SET value=excluded.value;
            """,
            bind: {
                CatalogConnection.bindText($0, 1, key)
                CatalogConnection.bindText($0, 2, value)
            }
        )
        if !saved {
            PlozzLog.boot("share.catalog metadata write failed key=\(key)")
        }
        return saved
    }

    func meta(_ key: String) -> String? {  // l10n:content — SQL query text embedded in the function body, not user-facing prose
        ensureOpen()
        guard db != nil else { return nil }
        var value: String?
        connection.query(
            "SELECT value FROM meta WHERE key=?;",
            bind: { CatalogConnection.bindText($0, 1, key) }
        ) {
            value = CatalogConnection.columnText($0, 0)
        }
        return value
    }

    func setLibraryAnimeContext(
        _ isAnime: Bool,
        scanGeneration: UUID? = nil
    ) {
        setMeta(
            Self.libraryAnimeContextMetaKey,
            isAnime ? "1" : "0",
            scanGeneration: scanGeneration
        )
    }

    func libraryAnimeContext() async -> Bool {
        await withCatalogRead(unavailable: false) { currentLibraryAnimeContext() }
    }

    func currentLibraryAnimeContext() -> Bool {
        meta(Self.libraryAnimeContextMetaKey) == "1"
    }

    @discardableResult
    func resetExternalEnrichment(scanGeneration: UUID? = nil) -> Bool {
        ensureOpen()
        guard admits(scanGeneration), db != nil, exec("BEGIN IMMEDIATE;") else {
            return false
        }
        let succeeded =
            exec("DELETE FROM enrichment;")
            && exec("""
                DELETE FROM metadata_values
                WHERE source NOT IN ('localNFO','filename','localArtwork');
                """)
            && exec("""
                DELETE FROM metadata_enrichment_state
                WHERE local_version IS NULL;
                """)
            && exec("""
                UPDATE metadata_enrichment_state
                SET external_version=NULL, external_attempts=0;
                """)
        guard succeeded, exec("COMMIT;") else {
            _ = exec("ROLLBACK;")
            return false
        }
        return true
    }

    private func admits(
        _ scanGeneration: UUID?,
        lifecycleRevision expectedRevision: UInt64? = nil
    ) -> Bool {
        guard !isSuspended,
              expectedRevision == nil || expectedRevision == lifecycleRevision else {
            return false
        }
        guard let scanGeneration else { return true }
        return activeScanGeneration == scanGeneration
    }

    func configureArtworkReferenceContext(accountID: String, credentialRevision: CredentialRevision) {
        artworkReferenceContext = (accountID, credentialRevision)
        ensureOpen()
        guard db != nil else { return }
        let marker = opaqueArtworkRevision(
            accountID: accountID,
            path: Self.artworkReferenceContextMetaKey,
            fingerprint: credentialRevision.rawValue.uuidString
        )
        guard meta(Self.artworkReferenceContextMetaKey) != marker else { return }

        artworkReferenceContextPreparationCount += 1
        _ = connection.withImmediateTransaction {
            guard artworkRepo.ensureCatalogArtworkIDs(),
                  reassociateAllArtworkInTransaction() else { return false }
            return setMeta(Self.artworkReferenceContextMetaKey, marker)
        }
    }

    func artworkLocator(for reference: NetworkArtworkReference) async -> NetworkFileLocator? {
        if let context = artworkReferenceContext, context.accountID == reference.accountID,
           context.credentialRevision == reference.credentialRevision,
           let locator = personalArtwork.locator(for: reference) { return locator }
        return await withCatalogRead(unavailable: nil) {
            guard let context = artworkReferenceContext,
                context.accountID == reference.accountID,
                context.credentialRevision == reference.credentialRevision,
                let resolved = artworkRepo.resolve(
                  catalogArtworkID: reference.catalogArtworkID
                ),
                let representation = artworkRepresentation(
                    size: resolved.size, stableID: resolved.stableFileID,
                    etag: resolved.strongETag, modifiedAt: resolved.modifiedAt
                )
            else { return nil }
            return try? NetworkFileLocator(
                accountID: reference.accountID,
                sourceID: reference.accountID,
                credentialRevision: reference.credentialRevision,
                relativePath: resolved.relPath,
                representation: representation,
                formatHint: MediaFormatHint(
                  container: (resolved.relPath as NSString).pathExtension,
                  mimeType: reference.contentType
                )
            )
        }
    }

    // MARK: - Local artwork inventory (Step 4)

    static let maxArtworkProbeAttempts = 3

    func pendingArtworkProbes(limit: Int) -> [PendingLocalArtworkFile] {
        ensureOpen()
        return artworkRepo.pendingArtworkFiles(limit: limit, maxAttempts: Self.maxArtworkProbeAttempts)
    }

    func recordArtworkProbeTransientFailure(_ file: PendingLocalArtworkFile) {
        ensureOpen()
        guard db != nil else { return }
        let terminal = file.attempts + 1 >= Self.maxArtworkProbeAttempts
        guard terminal else {
            _ = artworkRepo.updateProbe(
                relPath: file.relPath,
                fingerprint: file.fingerprint,
                status: "pending",
                probeVersion: nil,
                width: nil,
                height: nil,
                contentType: nil,
                incrementAttempts: true,
                now: Date()
            )
            return
        }
        let affected = artworkAssociatedItemIDs(paths: [file.relPath])
        _ = connection.withImmediateTransaction {
            guard artworkRepo.updateProbe(
                relPath: file.relPath,
                fingerprint: file.fingerprint,
                status: "transientExhausted",
                probeVersion: nil,
                width: nil,
                height: nil,
                contentType: nil,
                incrementAttempts: true,
                now: Date()
            ) else { return false }
            for itemID in affected.sorted() {
                guard !Task.isCancelled,
                      materializeArtworkSelectionsInTransaction(
                        itemID: itemID
                      ) else { return false }
            }
            return true
        }
    }

    func resetArtworkProbeTransientFailures() {
        ensureOpen()
        guard db != nil else { return }
        var affected = Set<String>()
        query("""
        SELECT DISTINCT a.item_id
        FROM local_artwork_associations a
        JOIN local_artwork_files f ON f.rel_path=a.artwork_rel_path
        WHERE f.probe_status='transientExhausted';
        """) { stmt in
            if let itemID = self.columnText(stmt, 0) { affected.insert(itemID) }
        }
        _ = connection.withImmediateTransaction {
            guard artworkRepo.resetTransientProbeFailures() else { return false }
            for itemID in affected.sorted() {
                guard !Task.isCancelled,
                      materializeArtworkSelectionsInTransaction(
                        itemID: itemID
                      ) else { return false }
            }
            return true
        }
    }

    func setArtworkProbeResult(
        _ file: PendingLocalArtworkFile,
        result: ShareArtworkHeaderInspection
    ) {
        ensureOpen()
        guard db != nil else { return }
        let affected = artworkAssociatedItemIDs(paths: [file.relPath])
        let update: (status: String, version: Int?, width: Int?, height: Int?, type: String?)
        switch result {
        case .validated(let width, let height, let contentType):
            update = ("validated", ShareLocalArtworkProbeWorker.version, width, height, contentType)
        case .incomplete:
            update = ("unvalidated", ShareLocalArtworkProbeWorker.version, nil, nil, nil)
        case .empty:
            update = ("empty", ShareLocalArtworkProbeWorker.version, nil, nil, nil)
        case .unsupported:
            update = ("unsupported", ShareLocalArtworkProbeWorker.version, nil, nil, nil)
        case .malformed:
            update = ("malformed", ShareLocalArtworkProbeWorker.version, nil, nil, nil)
        case .tooLarge:
            update = ("rejected", ShareLocalArtworkProbeWorker.version, nil, nil, nil)
        }
        _ = connection.withImmediateTransaction {
            guard artworkRepo.updateProbe(
                relPath: file.relPath,
                fingerprint: file.fingerprint,
                status: update.status,
                probeVersion: update.version,
                width: update.width,
                height: update.height,
                contentType: update.type,
                incrementAttempts: false,
                now: Date()
            ) else { return false }
            for itemID in affected.sorted() {
                guard !Task.isCancelled,
                      materializeArtworkSelectionsInTransaction(
                        itemID: itemID
                      ) else { return false }
            }
            return true
        }
    }

    @discardableResult
    func upsertArtwork(
        _ artwork: [LocalArtworkCandidate],
        scanID: Int64,
        now: Date = Date(),
        scanGeneration: UUID? = nil
    ) async -> Bool {
        ensureOpen()
        guard admits(scanGeneration), db != nil, !artwork.isEmpty else { return false }
        let priorItems = artworkAssociatedItemIDs(paths: artwork.map(\.relPath))
        return connection.withImmediateTransaction {
            guard artworkRepo.upsert(
                artwork,
                scanID: scanID,
                now: now
              ),
                  associateArtworkInTransaction(artwork) else { return false }
            let currentItems = artworkAssociatedItemIDs(paths: artwork.map(\.relPath))
            for itemID in priorItems.union(currentItems).sorted() {
                guard !Task.isCancelled,
                      materializeArtworkSelectionsInTransaction(
                        itemID: itemID
                      ) else { return false }
            }
            return true
        }
    }

    private func finalizeArtworkInTransaction(scanID: Int64) -> Bool {
        let previous = allArtworkAssociatedItemIDs()
        guard artworkRepo.deleteStale(inScan: scanID) else { return false }
        let candidates = storedArtworkCandidates()
        let associations = artworkAssociations(for: candidates)
        BrowseDiagnostics.event(
            "artwork-finalize candidates=\(candidates.count) associations=\(associations.count)"
        )
        guard artworkRepo.replaceAllAssociations(associations) else { return false }
        let current = artworkAssociatedItemIDs(paths: candidates.map(\.relPath))
        for itemID in previous.union(current).sorted() {
            guard !Task.isCancelled,
                  materializeArtworkSelectionsInTransaction(itemID: itemID) else { return false }
        }
        return true
    }

    private func associateArtworkInTransaction(_ artwork: [LocalArtworkCandidate]) -> Bool {
        return artworkRepo.replaceAssociations(
            forArtworkPaths: artwork.map(\.relPath),
            values: artworkAssociations(for: artwork)
        )
    }

    private func reassociateArtwork(afterUpserting assets: [CatalogAsset]) {
        var directories = Set(assets.map { ShareBluRayFolder.metadataDirectory($0.relPath) })
        directories.formUnion(assets.compactMap(\.metadataRoot))
        let directArtworkDirectories = directories.flatMap {
            $0.isEmpty
                ? ["", "backdrops", "extrafanart"]
                : [$0, "\($0)/backdrops", "\($0)/extrafanart"]
        }
        let candidates = storedArtworkCandidates(inDirectories: Set(directArtworkDirectories))
        guard !candidates.isEmpty else { return }
        let prior = artworkAssociatedItemIDs(paths: candidates.map(\.relPath))
        _ = connection.withImmediateTransaction {
            guard associateArtworkInTransaction(candidates) else { return false }
            let current = artworkAssociatedItemIDs(paths: candidates.map(\.relPath))
            for itemID in prior.union(current).sorted() {
                guard !Task.isCancelled,
                      materializeArtworkSelectionsInTransaction(
                        itemID: itemID
                      ) else { return false }
            }
            return true
        }
    }

    private func reassociateAllArtworkInTransaction() -> Bool {
        let previous = allArtworkAssociatedItemIDs()
        let candidates = storedArtworkCandidates()
        guard artworkRepo.replaceAllAssociations(artworkAssociations(for: candidates)) else {
            return false
        }
        let current = artworkAssociatedItemIDs(paths: candidates.map(\.relPath))
        for itemID in previous.union(current).sorted() {
            guard !Task.isCancelled,
                  materializeArtworkSelectionsInTransaction(itemID: itemID) else { return false }
        }
        return true
    }

    private func artworkAssociations(
        for candidates: [LocalArtworkCandidate]
    ) -> [ShareArtworkAssociation] {
        let candidatesByDirectory = Dictionary(grouping: candidates, by: artworkOwnerDirectory)
        return candidatesByDirectory.keys.sorted().reduce(into: []) { result, directory in
            guard let scopedCandidates = candidatesByDirectory[directory] else { return }
            let assets = artworkCatalogAssets(relevantTo: scopedCandidates)
            let index = ShareArtworkAssetIndex(assets: assets)
            let scopedAssociations = autoreleasepool {
                scopedCandidates.flatMap {
                    ShareArtworkAssociationPolicy.associations(candidate: $0, index: index)
                }
            }
            result.append(contentsOf: scopedAssociations)
        }
    }

    private func artworkOwnerDirectory(_ candidate: LocalArtworkCandidate) -> String {
        candidate.isBackdropFolder
            ? (candidate.parentDir as NSString).deletingLastPathComponent
            : candidate.parentDir
    }

    private func artworkCatalogAssets(
        relevantTo candidates: [LocalArtworkCandidate]
    ) -> [ShareArtworkCatalogAsset] {
        struct Row {
            var relPath: String
            var kind: CatalogAssetKind
            var group: String?
            var seriesKey: String?
            var season: Int?
            var metadataRoot: String?
        }
        var rows: [Row] = []
        let directParents = Set(candidates.map(artworkOwnerDirectory))
        guard !directParents.isEmpty else { return [] }
        var sql = """
        SELECT rel_path, kind, COALESCE(movie_group_key,movie_key), series_key, season, metadata_root
        FROM assets
        """
        let orderedParents = Array(directParents).sorted()
        let rootSeasons = Set(
            candidates
                .filter { artworkOwnerDirectory($0).isEmpty }
                .compactMap(\.facts.season)
        ).sorted()
        if orderedParents == [""] {
            sql += " WHERE metadata_root='' OR instr(rel_path,'/')=0"
            if !rootSeasons.isEmpty {
                let placeholders = Array(repeating: "?", count: rootSeasons.count).joined(separator: ",")
                sql += " OR season IN (\(placeholders))"
            }
        } else {
            sql += " WHERE " + orderedParents.map { _ in
                CatalogArtworkDirectoryScope.predicate
            }.joined(separator: " OR ")
        }
        sql += ";"
        query(sql, bind: { stmt in
            var offset: Int32 = 1
            if orderedParents == [""] {
                for season in rootSeasons {
                    sqlite3_bind_int64(stmt, offset, Int64(season))
                    offset += 1
                }
            } else {
                for parent in orderedParents {
                    for value in CatalogArtworkDirectoryScope(directory: parent).bindings {
                        self.bindText(stmt, offset, value)
                        offset += 1
                    }
                }
            }
        }) { stmt in
            guard let path = self.columnText(stmt, 0),
                  let kind = CatalogAssetKind(rawValue: self.columnText(stmt, 1) ?? "") else { return }
            rows.append(.init(relPath: path, kind: kind, group: self.columnText(stmt, 2),
                              seriesKey: self.columnText(stmt, 3), season: self.columnOptInt(stmt, 4),
                              metadataRoot: self.columnText(stmt, 5)))
        }
        artworkAssociationMaterializationStats.passes += 1
        artworkAssociationMaterializationStats.assetRowsLoaded += rows.count
        artworkAssociationMaterializationStats.maximumRowsPerPass = max(
            artworkAssociationMaterializationStats.maximumRowsPerPass,
            rows.count
        )
        ShareBackgroundActivity.artworkAssociationMaterialized(assetRows: rows.count)
        let groups = Set(rows.filter { $0.kind == .movie }.compactMap(\.group))
        let reps = artworkMovieRepresentatives(groups: groups)
        return rows.map {
            .init(
                relPath: $0.relPath, kind: $0.kind,
                movieOwnerID: $0.group.flatMap { reps[$0] }.map(ShareCatalogID.file),
                seriesKey: $0.seriesKey, season: $0.season, metadataRoot: $0.metadataRoot
            )
        }
    }

    private func artworkMovieRepresentatives(groups: Set<String>) -> [String: String] {
        guard !groups.isEmpty else { return [:] }
        let ordered = Array(groups).sorted()
        var result: [String: String] = [:]
        var start = 0
        while start < ordered.count {
            let end = min(start + 500, ordered.count)
            let chunk = Array(ordered[start..<end])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            query("""
            SELECT COALESCE(movie_group_key,movie_key), MIN(rel_path)
            FROM assets
            WHERE kind='movie' AND COALESCE(movie_group_key,movie_key) IN (\(placeholders))
            GROUP BY COALESCE(movie_group_key,movie_key);
            """, bind: { stmt in
                for (offset, group) in chunk.enumerated() {
                    self.bindText(stmt, Int32(offset + 1), group)
                }
            }) { stmt in
                guard let group = self.columnText(stmt, 0),
                      let relPath = self.columnText(stmt, 1) else { return }
                result[group] = relPath
            }
            start = end
        }
        return result
    }

    func resetArtworkAssociationMaterializationStats() {
        artworkAssociationMaterializationStats = .init(
            passes: 0,
            assetRowsLoaded: 0,
            maximumRowsPerPass: 0
        )
    }

    func currentArtworkAssociationMaterializationStats() -> ArtworkAssociationMaterializationStats {
        artworkAssociationMaterializationStats
    }

    private func storedArtworkCandidates(
        inDirectories directories: Set<String>? = nil
    ) -> [LocalArtworkCandidate] {
        var output: [LocalArtworkCandidate] = []
        var sql = """
        SELECT rel_path,parent_dir,basename,name_stem,name_role,explicit_media_stem,
               numbered_alternative,language,season,is_specials,folder_kind,size,modified_at,
               stable_file_id,strong_etag,change_token
        FROM local_artwork_files
        """
        let orderedDirectories = directories.map { Array($0).sorted() } ?? []
        if !orderedDirectories.isEmpty {
            sql += " WHERE parent_dir IN (\(Array(repeating: "?", count: orderedDirectories.count).joined(separator: ",")))"
        }
        sql += " ORDER BY rel_path;"
        query(sql, bind: { stmt in
            for (offset, directory) in orderedDirectories.enumerated() {
                self.bindText(stmt, Int32(offset + 1), directory)
            }
        }) { stmt in
            guard let relPath = self.columnText(stmt, 0),
                  let parentDir = self.columnText(stmt, 1),
                  let basename = self.columnText(stmt, 2),
                  let stem = self.columnText(stmt, 3) else { return }
            output.append(.init(
                relPath: relPath, parentDir: parentDir, basename: basename,
                facts: .init(
                    stem: stem, role: self.columnText(stmt, 4).flatMap(ShareArtworkRole.init(rawValue:)),
                    explicitMediaStem: self.columnText(stmt, 5),
                    numberedAlternative: self.columnOptInt(stmt, 6),
                    language: self.columnText(stmt, 7), season: self.columnOptInt(stmt, 8),
                    isSpecialsSeason: sqlite3_column_int64(stmt, 9) != 0
                ),
                size: sqlite3_column_int64(stmt, 11),
                modifiedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 12)),
                stableFileID: self.columnText(stmt, 13), strongETag: self.columnText(stmt, 14),
                changeToken: self.columnText(stmt, 15), isBackdropFolder: self.columnText(stmt, 10) == "backdropFolder"
            ))
        }
        return output
    }

    private func artworkAssociatedItemIDs(paths: [String]) -> Set<String> {
        guard !paths.isEmpty else { return [] }
        let placeholders = Array(repeating: "?", count: paths.count).joined(separator: ",")
        var result = Set<String>()
        query("SELECT DISTINCT item_id FROM local_artwork_associations WHERE artwork_rel_path IN (\(placeholders));",
              bind: { stmt in
            for (offset, path) in paths.enumerated() { self.bindText(stmt, Int32(offset + 1), path) }
        }) { stmt in
            if let id = self.columnText(stmt, 0) { result.insert(id) }
        }
        return result
    }

    private func allArtworkAssociatedItemIDs() -> Set<String> {
        var result = Set<String>()
        query("SELECT DISTINCT item_id FROM local_artwork_associations;") { stmt in
            if let id = self.columnText(stmt, 0) { result.insert(id) }
        }
        return result
    }

    func rejectArtworkReference(_ reference: NetworkArtworkReference) {
        ensureOpen()
        guard let context = artworkReferenceContext,
              context.accountID == reference.accountID,
              context.credentialRevision == reference.credentialRevision,
              let resolved = artworkRepo.resolve(
                catalogArtworkID: reference.catalogArtworkID
              )
        else { return }
        guard reference.sourceRevision == opaqueArtworkRevision(
                accountID: context.accountID,
                path: resolved.relPath,
                fingerprint: artworkSourceFingerprint(
                    fingerprint: resolved.fingerprint,
                    scanGenerationBound: resolved.scanGenerationBound,
                    lastScan: resolved.lastScan
                )
              ) else { return }
        let affected = artworkAssociatedItemIDs(paths: [resolved.relPath])
        _ = connection.withImmediateTransaction {
            guard connection.runUpdate("""
            UPDATE local_artwork_files
            SET probe_status='rejected', probe_version=\(ShareLocalArtworkProbeWorker.version),
                processed_fingerprint=fingerprint,
                probe_attempts=probe_attempts+1,
                updated_at=?
            WHERE rel_path=? AND fingerprint=?;
            """, bind: {
                sqlite3_bind_double($0, 1, Date().timeIntervalSince1970)
                self.bindText($0, 2, resolved.relPath)
                self.bindText($0, 3, resolved.fingerprint)
            }) else { return false }
            for itemID in affected.sorted() {
                guard !Task.isCancelled,
                      materializeArtworkSelectionsInTransaction(
                        itemID: itemID
                      ) else { return false }
            }
            return true
        }
    }

    private struct ArtworkRow {
        var placement: ArtworkPlacement
        var path: String
        var catalogArtworkID: String
        var size: Int64
        var modifiedAt: Date
        var stableID: String?
        var etag: String?
        var fingerprint: String
        var contentType: String?
        var width: Int?
        var height: Int?
        var rank: Int
        var scanGenerationBound: Bool
        var lastScan: Int64
    }

    private func artworkRow(_ stmt: OpaquePointer?) -> ArtworkRow? {
        guard let placement = columnText(stmt, 0).map(ArtworkPlacement.init(rawValue:)),
              let path = columnText(stmt, 1),
              let catalogArtworkID = columnText(stmt, 2),
              let fingerprint = columnText(stmt, 7) else { return nil }
        return .init(
            placement: placement, path: path, catalogArtworkID: catalogArtworkID,
            size: sqlite3_column_int64(stmt, 3),
            modifiedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
            stableID: columnText(stmt, 5), etag: columnText(stmt, 6),
            fingerprint: fingerprint, contentType: columnText(stmt, 8),
            width: columnOptInt(stmt, 9), height: columnOptInt(stmt, 10),
            rank: Int(sqlite3_column_int64(stmt, 11)),
            scanGenerationBound: sqlite3_column_int64(stmt, 12) != 0,
            lastScan: sqlite3_column_int64(stmt, 13)
        )
    }

    private func networkArtworkReference(
        _ row: ArtworkRow,
        context: (accountID: String, credentialRevision: CredentialRevision)
    ) -> NetworkArtworkReference? {
        guard let representation = artworkRepresentation(
            size: row.size, stableID: row.stableID, etag: row.etag, modifiedAt: row.modifiedAt
        ) else { return nil }
        return try? NetworkArtworkReference(
            accountID: context.accountID, credentialRevision: context.credentialRevision,
            catalogArtworkID: row.catalogArtworkID, representation: representation,
            sourceRevision: opaqueArtworkRevision(
                accountID: context.accountID,
                path: row.path,
                fingerprint: artworkSourceFingerprint(
                    fingerprint: row.fingerprint,
                    scanGenerationBound: row.scanGenerationBound,
                    lastScan: row.lastScan
                )
            ),
            contentType: row.contentType,
            dimensions: dimensions(width: row.width, height: row.height)
        )
    }

    func personalVideoPreviews(_ items: [MediaItem], entries: [RemoteFileEntry]) async -> [MediaItem] {
        guard let context = artworkReferenceContext else { return items }
        return personalArtwork.attach(to: items, entries: entries,
                                      accountID: context.accountID, revision: context.credentialRevision)
    }

    // MARK: - Folder covers

    func foldersWithCovers(_ items: [MediaItem], usingInventory: Bool) async -> [MediaItem] {
        await foldersWithCovers(items, usingInventory: usingInventory, now: Date())
    }

    func foldersWithCovers(_ items: [MediaItem], usingInventory: Bool, now: Date) async -> [MediaItem] {
        await withCatalogRead(unavailable: items) {
            guard let context = artworkReferenceContext else { return items }
            let paths = items.map { item in
                item.artworkLookupSubject == nil && item.artworkSelections.isEmpty && item.posterURL == nil
                    ? ShareCatalogBrowseProjection.folderPath(item) : nil
            }
            let inventoried = usingInventory
                ? inventoriedFolderCovers(paths.compactMap { $0 }, context: context) : [:]
            if now.timeIntervalSince(unlistedCoverCheck.startedAt) >= Self.unlistedCoverLifetime {
                unlistedCoverCheck = (UUID(), now)
            }
            return zip(items, paths).map { item, path in
                guard let path,
                      let covers = inventoried[path]
                          ?? unlistedFolderCover(path, context: context).map({ [$0] }),
                      !covers.isEmpty else { return item }
                var item = item
                item.artworkSelections = [.init(placement: .poster, references: covers.map { .networkFile($0) })]
                return item
            }
        }
    }

    private func inventoriedFolderCovers(
        _ paths: [String],
        context: (accountID: String, credentialRevision: CredentialRevision)
    ) -> [String: [NetworkArtworkReference]] {
        var covers: [String: [NetworkArtworkReference]] = [:]
        let paths = paths.filter { ShareExtraDiscoveryPolicy.folderKind(($0 as NSString).lastPathComponent) == nil }
        for start in stride(from: 0, to: paths.count, by: 150) {
            let chunk = Array(paths[start..<min(start + 150, paths.count)])
            query("SELECT rel_path FROM dir_state WHERE rel_path IN (\(placeholders(chunk.count)));", bind: { stmt in
                for (offset, path) in chunk.enumerated() { self.bindText(stmt, Int32(offset + 1), path) }
            }) { stmt in
                if let path = self.columnText(stmt, 0) { covers[path] = [] }
            }
            let ranked = Dictionary(grouping: storedArtworkCandidates(inDirectories: Set(chunk)), by: \.parentDir)
                .filter { covers[$0.key] != nil }
                .mapValues { ShareFolderCoverPolicy.covers(in: $0).map(\.relPath) }
            let files = ranked.values.flatMap { $0 }
            guard !files.isEmpty else { continue }
            var references: [String: NetworkArtworkReference] = [:]
            query("""
            SELECT 'poster',f.rel_path,f.catalog_artwork_id,f.size,f.modified_at,f.stable_file_id,f.strong_etag,
                   f.fingerprint,f.content_type,f.width,f.height,0,
                   f.scan_generation_bound,f.last_scan
            FROM local_artwork_files f
            WHERE f.probe_status IN ('pending','unvalidated','validated')
              AND f.rel_path IN (\(placeholders(files.count)));
            """, bind: { stmt in
                for (offset, path) in files.enumerated() { self.bindText(stmt, Int32(offset + 1), path) }
            }) { stmt in
                guard let row = self.artworkRow(stmt) else { return }
                references[row.path] = self.networkArtworkReference(row, context: context)
            }
            for (folder, files) in ranked { covers[folder] = files.compactMap { references[$0] } }
        }
        return covers
    }

    /// A cover reference can persist with its item, but the folder path must remain local.
    private func unlistedFolderCover(
        _ path: String,
        context: (accountID: String, credentialRevision: CredentialRevision)
    ) -> NetworkArtworkReference? {
        let id = NetworkArtworkReference.folderCoverPrefix + opaqueArtworkRevision(accountID: context.accountID, path: path, fingerprint: "cover")
        let revision = opaqueArtworkRevision(
            accountID: context.accountID, path: path, fingerprint: unlistedCoverCheck.revision.uuidString
        )
        guard let identity = try? RemoteFileIdentity(kind: .snapshot, value: revision),
              let representation = try? RemoteFileRepresentation(
                size: 0, identity: identity, consistency: .changeDetecting
              ),
              let reference = try? NetworkArtworkReference(
                accountID: context.accountID, credentialRevision: context.credentialRevision,
                catalogArtworkID: id, representation: representation,
                sourceRevision: revision
              ) else { return nil }
        unlistedCoverFolders.setObject(path as NSString, forKey: id as NSString)
        return reference
    }

    func unlistedCoverFolder(for reference: NetworkArtworkReference) -> String? {
        guard let context = artworkReferenceContext,
              context.accountID == reference.accountID,
              context.credentialRevision == reference.credentialRevision else { return nil }
        return unlistedCoverFolders.object(forKey: reference.catalogArtworkID as NSString) as String?
    }

    private func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }

    @discardableResult
    private func materializeArtworkSelectionsInTransaction(itemID: String) -> Bool {
        guard let context = artworkReferenceContext else {
            return artworkRepo.replaceSelections(itemID: itemID, fields: [], now: Date())
        }
        var rows: [ArtworkRow] = []
        query("""
        SELECT a.placement,f.rel_path,f.catalog_artwork_id,f.size,f.modified_at,f.stable_file_id,f.strong_etag,
               f.fingerprint,f.content_type,f.width,f.height,a.rank,
               f.scan_generation_bound,f.last_scan
        FROM local_artwork_associations a
        JOIN local_artwork_files f ON f.rel_path=a.artwork_rel_path
        WHERE a.item_id=? AND f.probe_status IN ('pending','unvalidated','validated')
          AND (
            a.placement NOT IN ('homeHero','detailBackdrop','landscapeCard')
            OR (
              f.probe_status='validated'
              AND f.width <= 3 * f.height
              AND (a.placement <> 'landscapeCard' OR 3 * f.width >= 4 * f.height)
            )
          )
        ORDER BY a.placement,a.rank,f.rel_path;
        """, bind: { self.bindText($0, 1, itemID) }) { stmt in
            if let row = self.artworkRow(stmt) { rows.append(row) }
        }
        let byPlacement = Dictionary(grouping: rows, by: \.placement)
        var detailOrder: [ShareArtworkRankedCandidate]?
        if let home = byPlacement[.homeHero], let detail = byPlacement[.detailBackdrop] {
            let homeRanked = ShareArtworkRankingPolicy.ordered(home.map {
                ShareArtworkRankedCandidate(relPath: $0.path, rank: $0.rank)
            }, placement: .homeHero)
            let detailRanked = ShareArtworkRankingPolicy.distinctDetail(
                home: homeRanked,
                detail: ShareArtworkRankingPolicy.ordered(detail.map {
                    ShareArtworkRankedCandidate(relPath: $0.path, rank: $0.rank)
                }, placement: .detailBackdrop)
            )
            detailOrder = detailRanked
        }
        let fields = byPlacement.keys.sorted { $0.rawValue < $1.rawValue }.compactMap { placement -> (String, String, String)? in
            let ranked = ShareArtworkRankingPolicy.ordered(
                (byPlacement[placement] ?? []).map {
                    ShareArtworkRankedCandidate(relPath: $0.path, rank: $0.rank)
                },
                placement: placement
            )
            let ordered = placement == .detailBackdrop ? (detailOrder ?? ranked) : ranked
            let references = ordered.compactMap { ranked -> ArtworkReference? in
                guard let row = (byPlacement[placement] ?? []).first(where: { $0.path == ranked.relPath }),
                      let reference = networkArtworkReference(row, context: context) else { return nil }
                return .networkFile(reference)
            }
            guard !references.isEmpty,
                  let json = encodeJSON(ArtworkSelection(placement: placement, references: references)) else { return nil }
            let revisions = references.compactMap { reference -> String? in
                guard case .networkFile(let network) = reference else { return nil }
                return network.sourceRevision
            }.joined(separator: ",")
            return ("artwork.\(placement.rawValue)", json, opaqueArtworkRevision(
                accountID: context.accountID, path: itemID, fingerprint: revisions
            ))
        }
        return artworkRepo.replaceSelections(itemID: itemID, fields: fields, now: Date())
    }

    private func artworkSourceFingerprint(
        fingerprint: String,
        scanGenerationBound: Bool,
        lastScan: Int64
    ) -> String {
        scanGenerationBound ? "\(fingerprint)|scan:\(lastScan)" : fingerprint
    }

    private func artworkRepresentation(
        size: Int64, stableID: String?, etag: String?, modifiedAt: Date
    ) -> RemoteFileRepresentation? {
        artworkIdentity(stableID: stableID, etag: etag, modifiedAt: modifiedAt).flatMap {
            try? RemoteFileRepresentation(size: size, identity: $0, consistency: .changeDetecting)
        }
    }

    private func artworkIdentity(stableID: String?, etag: String?, modifiedAt: Date) -> RemoteFileIdentity? {
        if let etag, let identity = try? RemoteFileIdentity(kind: .strongETag, value: etag) { return identity }
        if let stableID, let identity = try? RemoteFileIdentity(kind: .fileIdentifier, value: stableID) { return identity }
        return try? RemoteFileIdentity(kind: .modificationTime, modifiedAt: modifiedAt)
    }

    private func dimensions(width: Int?, height: Int?) -> ArtworkDimensions? {
        guard let width, let height else { return nil }
        return try? ArtworkDimensions(width: width, height: height)
    }

    nonisolated func opaqueArtworkRevision(accountID: String, path: String, fingerprint: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in "\(accountID)|\(path)|\(fingerprint)|artwork-v1".utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        return "la-\(String(hash, radix: 16))"
    }

    // MARK: - Local NFO / explicit-id sidecar inventory (Step 3)

    static let maxLocalAttempts = 3

    @discardableResult
    func upsertSidecars(
        _ sidecars: [LocalSidecarCandidate],
        scanID: Int64,
        rereadingWeak: Bool = true,
        now: Date = Date(),
        scanGeneration: UUID? = nil
    ) async -> Bool {
        ensureOpen()
        let operationRevision = lifecycleRevision
        guard admits(scanGeneration, lifecycleRevision: operationRevision),
              db != nil, !sidecars.isEmpty else { return false }
        let sql = """
        INSERT INTO local_metadata_files(
          rel_path, parent_dir, basename, kind, size, modified_at,
          stable_file_id, strong_etag, change_token, associated_video_rel_path,
          last_scan, fingerprint, scan_generation_bound, processed_fingerprint,
          status, local_attempts, updated_at
        ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,NULL,'pending',0,?)
        ON CONFLICT(rel_path) DO UPDATE SET
          parent_dir=excluded.parent_dir, basename=excluded.basename, kind=excluded.kind,
          size=excluded.size, modified_at=excluded.modified_at,
          stable_file_id=excluded.stable_file_id, strong_etag=excluded.strong_etag,
          change_token=excluded.change_token,
          associated_video_rel_path=excluded.associated_video_rel_path,
          last_scan=excluded.last_scan, fingerprint=excluded.fingerprint,
          scan_generation_bound=excluded.scan_generation_bound,
          status=CASE
            WHEN excluded.scan_generation_bound=1 AND ?15 THEN 'pending'
            WHEN local_metadata_files.fingerprint IS NOT excluded.fingerprint THEN 'pending'
            ELSE local_metadata_files.status
          END,
          processed_fingerprint=CASE
            WHEN excluded.scan_generation_bound=1 AND ?15 THEN NULL
            WHEN local_metadata_files.fingerprint IS NOT excluded.fingerprint THEN NULL
            ELSE local_metadata_files.processed_fingerprint
          END,
          local_attempts=CASE
            WHEN excluded.scan_generation_bound=1 AND ?15 THEN 0
            WHEN local_metadata_files.fingerprint IS NOT excluded.fingerprint THEN 0
            ELSE local_metadata_files.local_attempts
          END,
          updated_at=excluded.updated_at;
        """
        var index = 0
        while index < sidecars.count {
            guard admits(
                scanGeneration,
                lifecycleRevision: operationRevision
            ) else { return false }
            let end = min(index + Self.writeChunkSize, sidecars.count)
            var affectedItemIDs = Set<String>()
            let committed = connection.withImmediateTransaction {
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    return false
                }
                defer { sqlite3_finalize(stmt) }
                for sidecar in sidecars[index..<end] {
                    guard !Task.isCancelled else { return false }
                    let fingerprintEvaluation = ShareSidecarFingerprintPolicy.evaluate(
                        strongETag: sidecar.strongETag, changeToken: sidecar.changeToken,
                        stableFileID: sidecar.stableFileID, modifiedAt: sidecar.modifiedAt,
                        size: sidecar.size
                    )
                    let fingerprint = fingerprintEvaluation.fingerprint
                    let weakTransport = fingerprintEvaluation.scanGenerationBound
                    var hadPriorRow = false
                    var priorFingerprint: String?
                    var priorItemID: String?
                    query(
                        """
                        SELECT fingerprint, associated_item_id
                        FROM local_metadata_files WHERE rel_path=?;
                        """,
                        bind: { self.bindText($0, 1, sidecar.relPath) }
                    ) { existing in
                        hadPriorRow = true
                        priorFingerprint = self.columnText(existing, 0)
                        priorItemID = self.columnText(existing, 1)
                    }
                    if hadPriorRow, (weakTransport && rereadingWeak) || priorFingerprint != fingerprint {
                        if let priorItemID { affectedItemIDs.insert(priorItemID) }
                    }
                    sqlite3_reset(stmt)
                    bindText(stmt, 1, sidecar.relPath)
                    bindText(stmt, 2, sidecar.parentDir)
                    bindText(stmt, 3, sidecar.basename)
                    bindText(stmt, 4, sidecar.kind.rawValue)
                    sqlite3_bind_int64(stmt, 5, sidecar.size)
                    sqlite3_bind_double(stmt, 6, sidecar.modifiedAt.timeIntervalSince1970)
                    bindOptText(stmt, 7, sidecar.stableFileID)
                    bindOptText(stmt, 8, sidecar.strongETag)
                    bindOptText(stmt, 9, sidecar.changeToken)
                    bindOptText(stmt, 10, sidecar.associatedVideoRelPath)
                    sqlite3_bind_int64(stmt, 11, scanID)
                    bindOptText(stmt, 12, fingerprint)
                    sqlite3_bind_int64(stmt, 13, weakTransport ? 1 : 0)
                    sqlite3_bind_double(stmt, 14, now.timeIntervalSince1970)
                    sqlite3_bind_int64(stmt, 15, rereadingWeak ? 1 : 0)
                    guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
                }
                return true
            }
            guard committed else {
                PlozzLog.boot("share.catalog sidecar upsert rolled back count=\(end - index)")
                return false
            }
            for itemID in affectedItemIDs {
                _ = materializeCachedLocalMetadata(itemID: itemID)
            }
            index = end
            if index < sidecars.count { await yieldAtWriteChunkBoundary() }
        }
        return true
    }

    // MARK: - Atomic clean-scan finalization (Batch 5)

    /// Equal counts can hide a simultaneous addition and deletion. Check every scan table for
    /// stale rows, since removing artwork or a sidecar leaves asset counts unchanged.
    func isMateriallyUnchanged(
        inScan scanID: Int64,
        priorAssetCount: Int,
        priorExtraCount: Int
    ) -> Bool {
        ensureOpen()
        guard db != nil else { return false }
        for table in ["assets", "extras", "local_metadata_files", "local_artwork_files", "dir_state"] {
            var stale = 0
            query(
                "SELECT COUNT(*) FROM \(table) WHERE last_scan <> ?;",
                bind: { sqlite3_bind_int64($0, 1, scanID) }
            ) { stmt in
                stale = Int(sqlite3_column_int64(stmt, 0))
            }
            guard stale == 0 else { return false }
        }
        var total = 0
        query("SELECT COUNT(*) FROM assets;") { stmt in
            total = Int(sqlite3_column_int64(stmt, 0))
        }
        return total == priorAssetCount && extraRepo.count() == priorExtraCount
    }

    func finalizeCleanScan(
        inScan scanID: Int64,
        scanGeneration: UUID? = nil,
        failurePoint: CleanScanFailurePoint? = nil
    ) -> Bool {
        ensureOpen()
        guard admits(scanGeneration), db != nil, normalizedMetadataReady else { return false }
        return connection.withImmediateTransaction {
            func stillCurrent() -> Bool {
                !Task.isCancelled
            }

            guard stillCurrent(),
                  scanWriter.preserveMovieAliasesInTransaction() else { return false }

            guard stillCurrent(),
                  scanWriter.deleteWhereStale(table: "assets", scanID: scanID),
                  failurePoint != .afterAssetDelete else { return false }

            guard stillCurrent(),
                  scanWriter.regroupMoviesInTransaction(),
                  failurePoint != .afterMovieRegroup else { return false }

            guard stillCurrent(),
                  extraRepo.finalizeCleanScan(scanID: scanID) else { return false }

            guard stillCurrent(),
                  enrichmentRepo.deleteOrphanMetadataInTransaction(),
                  failurePoint != .afterOrphanMetadataCleanup else { return false }

            let orphanedSidecarItemIDs =
                scanWriter.staleSidecarAssociatedItemIDs(scanID: scanID)
            guard stillCurrent(),
                  scanWriter.deleteWhereStale(
                    table: "local_metadata_files",
                    scanID: scanID
                  ),
                  exec("""
                      DELETE FROM local_metadata_file_values
                      WHERE NOT EXISTS(
                        SELECT 1 FROM local_metadata_files f
                        WHERE f.rel_path = local_metadata_file_values.rel_path
                      );
                      """),
                  failurePoint != .afterSidecarCleanup else { return false }

            guard stillCurrent(),
                  finalizeArtworkInTransaction(scanID: scanID) else { return false }

            guard stillCurrent(),
                  scanWriter.cleanDeadAliasesInTransaction(),
                  failurePoint != .afterAliasCleanup else { return false }

            let association = recomputeSidecarAssociationsInTransaction()
            guard stillCurrent(), association.ok,
                  failurePoint != .afterAssociationRecompute else { return false }

            for itemID in association.affectedItemIDs
                .union(orphanedSidecarItemIDs)
                .sorted() {
                guard stillCurrent(),
                      materializeCachedLocalMetadataInTransaction(
                        itemID: itemID
                      ) else { return false }
            }
            guard failurePoint != .afterWinnerRematerialize else { return false }

            return stillCurrent()
                && repairFilenameProviderIDsInTransaction()
                && failurePoint != .afterFilenameProjection
        }
    }

    private func recomputeSidecarAssociationsInTransaction() -> (ok: Bool, affectedItemIDs: Set<String>) {
        var files: [PendingLocalMetadataFile] = []
        query("SELECT \(LocalMetadataRepository.pendingLocalMetadataFileColumns) FROM local_metadata_files ORDER BY rel_path;") { stmt in
            if let file = self.localRepo.materializePendingLocalMetadataFile(stmt) { files.append(file) }
        }
        var affected = Set<String>()
        for file in files {
            let facts = localMetadataAssociationFacts(for: file)
            let desiredItemID = ShareLocalMetadataAssociationPolicy.itemID(
                for: file.kind,
                associatedVideoRelPath: file.associatedVideoRelPath,
                facts: facts
            )
            let cache = sidecarValueCache(relPath: file.relPath)
            guard let plan = ShareLocalMetadataAssociationPolicy.reassociationPlan(
                priorItemID: file.processedItemID,
                desiredItemID: desiredItemID,
                priorStatus: file.status,
                cacheIsEmpty: cache.isEmpty
            ) else { continue }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, """
                UPDATE local_metadata_files
                SET associated_item_id=?, status=?,
                    processed_fingerprint=CASE WHEN ?=1 THEN NULL ELSE processed_fingerprint END
                WHERE rel_path=?;
                """, -1, &stmt, nil) == SQLITE_OK else { return (false, affected) }
            bindOptText(stmt, 1, desiredItemID)
            bindText(stmt, 2, plan.status)
            sqlite3_bind_int64(stmt, 3, plan.clearProcessedFingerprint ? 1 : 0)
            bindText(stmt, 4, file.relPath)
            let stepped = sqlite3_step(stmt) == SQLITE_DONE
            sqlite3_finalize(stmt)
            guard stepped else { return (false, affected) }
            for itemID in Set([file.processedItemID, desiredItemID].compactMap { $0 }) {
                affected.insert(itemID)
            }
        }
        return (true, affected)
    }

    @discardableResult
    private func materializeCachedLocalMetadataInTransaction(itemID: String) -> Bool {
        guard db != nil, normalizedMetadataReady else { return false }
        let sidecars = candidateSidecars(forItemID: itemID)
            .filter { $0.status == "parsed" }
            .map { file in
                ShareLocalMetadataSidecarValues(
                    relPath: file.relPath,
                    kind: file.kind,
                    status: file.status,
                    fingerprint: file.fingerprint,
                    values: sidecarValueCache(relPath: file.relPath)
                )
            }
        return replaceLocalNFOMetadataInTransaction(
            itemID: itemID,
            candidates: ShareLocalMetadataWinnerResolver.resolve(sidecars)
        )
    }

    func pendingLocalMetadataFiles(limit: Int) -> [PendingLocalMetadataFile] {
        ensureOpen()
        guard db != nil else { return [] }
        return localRepo.pendingLocalMetadataFiles(limit: limit, maxAttempts: Self.maxLocalAttempts)
    }

    func pendingLocalMetadataFile(forItemID itemID: String) -> PendingLocalMetadataFile? {
        candidateSidecars(forItemID: itemID).first {
            $0.attempts < Self.maxLocalAttempts
                && $0.status == "pending"
        }
    }

    func sidecarStatus(relPath: String) -> String? {
        ensureOpen()
        return localRepo.sidecarStatus(relPath: relPath)
    }

    func candidateSidecars(forItemID itemID: String) -> [PendingLocalMetadataFile] {
        ensureOpen()
        guard db != nil else { return [] }
        var out: [PendingLocalMetadataFile] = []
        var members: [ShareLocalMetadataMember] = []
        if let relPath = ShareCatalogID.relPath(forFileID: itemID) {
            var isMovie = false
            query("SELECT kind FROM assets WHERE rel_path=?;", bind: { self.bindText($0, 1, relPath) }) { stmt in
                isMovie = self.columnText(stmt, 0) == "movie"
            }
            let parentDir = ShareBluRayFolder.metadataDirectory(relPath)
            members = [.init(
                relPath: relPath,
                isMovie: isMovie,
                genericRepresentativeRelPath: isMovie
                    ? unambiguousMovieGroupRepresentative(inDirectory: parentDir)
                    : nil
            )]
        } else if let mkey = ShareCatalogID.movieKey(forMovieID: itemID) {
            let groupKey = readQueries.resolvedMovieGroupKey(mkey)
            query("""
            SELECT rel_path FROM assets
            WHERE COALESCE(movie_group_key, movie_key)=? AND library='movies' AND kind='movie';
            """, bind: { self.bindText($0, 1, groupKey) }) { stmt in
                guard let relPath = self.columnText(stmt, 0) else { return }
                let parentDir = ShareBluRayFolder.metadataDirectory(relPath)
                members.append(.init(
                    relPath: relPath,
                    isMovie: true,
                    genericRepresentativeRelPath: self.unambiguousMovieGroupRepresentative(
                        inDirectory: parentDir
                    )
                ))
            }
        }

        var roots: Set<String> = []
        if ShareCatalogID.isSeries(itemID), let key = ShareCatalogID.seriesKey(forSeriesID: itemID) {
            query("SELECT DISTINCT metadata_root FROM assets WHERE series_key=? AND metadata_root IS NOT NULL;",
                  bind: { self.bindText($0, 1, key) }) { stmt in
                if let r = self.columnText(stmt, 0) { roots.insert(r) }
            }
        }
        for lookup in ShareLocalMetadataAssociationPolicy.lookups(
            members: members,
            seriesRoots: roots
        ) {
            let predicate: String
            let value: String
            switch lookup {
            case .exactVideo(let relPath):
                predicate = "associated_video_rel_path=? AND kind IN ('movieStem','episodeStem')"
                value = relPath
            case .genericMovie(let parentDir):
                predicate = "parent_dir=? AND kind='movieGeneric'"
                value = parentDir
            case .series(let parentDir):
                predicate = "parent_dir=? AND kind='series'"
                value = parentDir
            }
            query("""
            SELECT \(LocalMetadataRepository.pendingLocalMetadataFileColumns)
            FROM local_metadata_files WHERE \(predicate);
            """, bind: { self.bindText($0, 1, value) }) { stmt in
                if let file = self.localRepo.materializePendingLocalMetadataFile(stmt) {
                    out.append(file)
                }
            }
        }

        var seen = Set<String>()
        return out.filter { seen.insert($0.relPath).inserted }
    }

    func unambiguousMovieGroupRepresentative(inDirectory dir: String) -> String? {  // l10n:content — SQL query text embedded in the function body, not user-facing prose
        ensureOpen()
        guard db != nil else { return nil }
        var repsByGroup: [String: String] = [:]
        query("""
        SELECT rel_path, movie_key, movie_group_key FROM assets
        WHERE +library='movies' AND +kind='movie'
          AND ((rel_path > ? AND rel_path < ?) OR metadata_root=?);
        """, bind: {
            self.bindText($0, 1, dir.isEmpty ? "" : "\(dir)/")
            self.bindText($0, 2, dir.isEmpty ? "\u{10FFFF}" : "\(dir)0")
            self.bindText($0, 3, dir)
        }) { stmt in
            guard let relPath = self.columnText(stmt, 0),
                  ShareBluRayFolder.metadataDirectory(relPath) == dir else { return }
            let key = self.columnText(stmt, 2) ?? self.columnText(stmt, 1) ?? relPath
            if let existing = repsByGroup[key], relPath >= existing { return }
            repsByGroup[key] = relPath
        }
        guard repsByGroup.count == 1 else { return nil }
        return repsByGroup.values.first
    }

    func movieGroupRepresentativeRelPath(forMemberRelPath relPath: String) -> String {  // l10n:content — SQL query text embedded in the function body, not user-facing prose
        ensureOpen()
        guard db != nil else { return relPath }
        var groupKey: String?
        query("SELECT COALESCE(movie_group_key, movie_key) FROM assets WHERE rel_path=? AND library='movies' AND kind='movie';",
              bind: { self.bindText($0, 1, relPath) }) { stmt in groupKey = self.columnText(stmt, 0) }
        guard let groupKey else { return relPath }
        var rep: String?
        query("""
        SELECT MIN(rel_path) FROM assets
        WHERE COALESCE(movie_group_key, movie_key)=? AND library='movies' AND kind='movie';
        """, bind: { self.bindText($0, 1, groupKey) }) { stmt in rep = self.columnText(stmt, 0) }
        return rep ?? relPath
    }

    func seriesKey(forMetadataRoot root: String) -> String? {  // l10n:content — SQL query text embedded in the function body, not user-facing prose
        ensureOpen()
        guard db != nil else { return nil }
        var key: String?
        query("SELECT series_key FROM assets WHERE metadata_root=? AND series_key IS NOT NULL LIMIT 1;",
              bind: { self.bindText($0, 1, root) }) { stmt in key = self.columnText(stmt, 0) }
        return key
    }

    func reconcileSidecarAssociations(scanGeneration: UUID? = nil) async {
        ensureOpen()
        let operationRevision = lifecycleRevision
        guard admits(scanGeneration, lifecycleRevision: operationRevision),
              db != nil else { return }
        var files: [PendingLocalMetadataFile] = []
        query("SELECT \(LocalMetadataRepository.pendingLocalMetadataFileColumns) FROM local_metadata_files ORDER BY rel_path;") { stmt in
            if let file = self.localRepo.materializePendingLocalMetadataFile(stmt) {
                files.append(file)
            }
        }
        for file in files {
            guard admits(
                scanGeneration,
                lifecycleRevision: operationRevision
            ) else { return }
            let facts = localMetadataAssociationFacts(for: file)
            let desiredItemID = ShareLocalMetadataAssociationPolicy.itemID(
                for: file.kind,
                associatedVideoRelPath: file.associatedVideoRelPath,
                facts: facts
            )
            let cache = sidecarValueCache(relPath: file.relPath)
            guard let plan = ShareLocalMetadataAssociationPolicy.reassociationPlan(
                priorItemID: file.processedItemID,
                desiredItemID: desiredItemID,
                priorStatus: file.status,
                cacheIsEmpty: cache.isEmpty
            ) else { continue }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, """
                UPDATE local_metadata_files
                SET associated_item_id=?, status=?,
                    processed_fingerprint=CASE WHEN ?=1 THEN NULL ELSE processed_fingerprint END
                WHERE rel_path=?;
                """, -1, &stmt, nil) == SQLITE_OK {
                bindOptText(stmt, 1, desiredItemID)
                bindText(stmt, 2, plan.status)
                sqlite3_bind_int64(stmt, 3, plan.clearProcessedFingerprint ? 1 : 0)
                bindText(stmt, 4, file.relPath)
                _ = sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
            for itemID in Set([file.processedItemID, desiredItemID].compactMap { $0 }) {
                _ = materializeCachedLocalMetadata(itemID: itemID)
            }
            await yieldAtWriteChunkBoundary()
        }
    }

    func localMetadataAssociationFacts(
        for file: PendingLocalMetadataFile
    ) -> ShareLocalMetadataAssociationFacts {
        ensureOpen()
        guard db != nil else { return .init() }
        var facts = ShareLocalMetadataAssociationFacts()
        if let relPath = file.associatedVideoRelPath {
            var kind: String?
            query("SELECT kind FROM assets WHERE rel_path=? LIMIT 1;",
                  bind: { self.bindText($0, 1, relPath) }) { stmt in
                kind = self.columnText(stmt, 0)
            }
            facts.associatedVideoExists = switch file.kind {
            case .episodeStem:
                kind == "episode"
            default:
                kind != nil
            }
            if kind == "movie" {
                facts.movieRepresentativeRelPath = movieGroupRepresentativeRelPath(
                    forMemberRelPath: relPath
                )
            }
        }
        facts.genericRepresentativeRelPath = unambiguousMovieGroupRepresentative(
            inDirectory: file.parentDir
        )
        facts.seriesKey = seriesKey(forMetadataRoot: file.parentDir)
        return facts
    }

    func writeSidecarValueCache(relPath: String, fields: [MetadataField: String]) -> Bool {
        ensureOpen()
        guard db != nil else { return false }
        return connection.withImmediateTransaction {
            localRepo.replaceSidecarValueCache(
                relPath: relPath,
                fields: fields
            )
        }
    }

    @discardableResult
    func clearSidecarValueCache(relPath: String) -> Bool {
        ensureOpen()
        guard db != nil else { return false }
        return localRepo.clearSidecarValueCache(relPath: relPath)
    }

    func sidecarValueCache(relPath: String) -> [MetadataField: String] {
        ensureOpen()
        guard db != nil else { return [:] }
        return localRepo.sidecarValueCache(relPath: relPath)
    }

    @discardableResult
    func materializeCachedLocalMetadata(itemID: String) -> Bool {
        ensureOpen()
        guard db != nil, normalizedMetadataReady else { return false }
        let sidecars = candidateSidecars(forItemID: itemID)
            .filter { $0.status == "parsed" }
            .map { file in
            ShareLocalMetadataSidecarValues(
                relPath: file.relPath,
                kind: file.kind,
                status: file.status,
                fingerprint: file.fingerprint,
                values: sidecarValueCache(relPath: file.relPath)
            )
        }
        return replaceLocalNFOMetadata(
            itemID: itemID,
            candidates: ShareLocalMetadataWinnerResolver.resolve(sidecars)
        )
    }

    private func repairAllLocalMetadataProjections() {
        guard db != nil, normalizedMetadataReady else { return }
        var parsedSidecars: [ShareLocalMetadataParsedSidecar] = []
        query("""
        SELECT rel_path, fingerprint, associated_item_id
        FROM local_metadata_files
        WHERE status='parsed';
        """) { stmt in
            guard let relPath = self.columnText(stmt, 0) else { return }
            parsedSidecars.append(.init(
                sourceRevision: ShareLocalMetadataWinnerResolver.sourceRevision(
                    relPath: relPath,
                    fingerprint: self.columnText(stmt, 1)
                ),
                itemID: self.columnText(stmt, 2)
            ))
        }
        var storedValues: [ShareLocalMetadataStoredValue] = []
        query("""
        SELECT item_id, source_revision FROM metadata_values
        WHERE source='localNFO';
        """) { stmt in
            guard let itemID = self.columnText(stmt, 0) else { return }
            storedValues.append(.init(
                itemID: itemID,
                sourceRevision: self.columnText(stmt, 1)
            ))
        }
        guard !parsedSidecars.isEmpty || !storedValues.isEmpty else { return }
        var currentLocalVersions: [String: Int] = [:]
        query("""
        SELECT item_id, local_version FROM metadata_enrichment_state
        WHERE local_version IS NOT NULL;
        """) { stmt in
            guard let itemID = self.columnText(stmt, 0) else { return }
            currentLocalVersions[itemID] = Int(sqlite3_column_int64(stmt, 1))
        }
        let itemIDs = ShareLocalMetadataRepairPlanner.itemIDsToRepair(
            parsedSidecars: parsedSidecars,
            storedValues: storedValues,
            localVersions: currentLocalVersions,
            currentVersion: ShareLocalMetadataEnricher.version
        )
        for itemID in itemIDs {
            if materializeCachedLocalMetadata(itemID: itemID) {
                _ = writeLocalEnrichmentState(
                    itemID: itemID,
                    version: ShareLocalMetadataEnricher.version,
                    attempts: 0
                )
            }
        }
    }

    @discardableResult
    func markSidecarProcessed(
        relPath: String,
        status: String,
        fingerprint: String?,
        associatedItemID: String?,
        parserVersion: Int = ShareNFOParser.parserVersion,
        now: Date = Date()
    ) -> Bool {
        ensureOpen()
        guard db != nil else { return false }
        return localRepo.markSidecarProcessed(
            relPath: relPath, status: status, fingerprint: fingerprint,
            associatedItemID: associatedItemID, parserVersion: parserVersion, now: now
        )
    }

    @discardableResult
    func markSidecarsPendingForParserUpgrade(to version: Int = ShareNFOParser.parserVersion) -> Int {
        ensureOpen()
        guard db != nil else { return 0 }
        return localRepo.markSidecarsPendingForParserUpgrade(to: version)
    }

    @discardableResult
    func markSidecarTransientFailure(relPath: String) -> Bool {
        ensureOpen()
        guard db != nil else { return false }
        return localRepo.markSidecarTransientFailure(relPath: relPath)
    }

    func resetPendingLocalMetadataAttempts() {
        ensureOpen()
        guard db != nil else { return }
        localRepo.resetPendingLocalMetadataAttempts()
    }

    private func replaceLocalNFOMetadata(
        itemID: String,
        candidates: [ShareLocalMetadataFieldCandidate],
        now: Date = Date()
    ) -> Bool {
        guard db != nil, normalizedMetadataReady else { return false }
        return connection.withImmediateTransaction {
            replaceLocalNFOMetadataInTransaction(
                itemID: itemID,
                candidates: candidates,
                now: now
            )
        }
    }

    @discardableResult
    private func replaceLocalNFOMetadataInTransaction(
        itemID: String,
        candidates: [ShareLocalMetadataFieldCandidate],
        now: Date = Date()
    ) -> Bool {
        guard db != nil, normalizedMetadataReady else { return false }
        guard enrichmentRepo.replaceLocalNFOMetadataValues(
            itemID: itemID,
            candidates: candidates,
            now: now
        ) else { return false }
        localMetadataPresence.cached = nil
        return true
    }

    @discardableResult
    func writeLocalEnrichmentState(itemID: String, version: Int, attempts: Int) -> Bool {
        ensureOpen()
        guard db != nil else { return false }
        return enrichmentRepo.writeLocalEnrichmentState(itemID: itemID, version: version, attempts: attempts)
    }

    func localEnrichmentState(itemID: String) -> (version: Int, attempts: Int)? {
        ensureOpen()
        guard db != nil else { return nil }
        return enrichmentRepo.localEnrichmentState(itemID: itemID)
    }

    func rematerializeLocalMetadataIfNeeded(itemID: String, version: Int) -> Bool {
        ensureOpen()
        guard db != nil else { return false }
        let state = localEnrichmentState(itemID: itemID)
        guard state?.version != version else { return false }
        var hasParsedSidecar = false
        query("""
        SELECT 1 FROM local_metadata_files
        WHERE associated_item_id=? AND status='parsed' LIMIT 1;
        """, bind: { self.bindText($0, 1, itemID) }) { _ in hasParsedSidecar = true }
        guard hasParsedSidecar,
              materializeCachedLocalMetadata(itemID: itemID),
              writeLocalEnrichmentState(itemID: itemID, version: version, attempts: 0) else {
            return false
        }
        return true
    }

    func rematerializeOutdatedLocalMetadata(version: Int, limit: Int) -> Int {
        ensureOpen()
        guard db != nil, limit > 0 else { return 0 }
        var itemIDs: [String] = []
        query("""
        SELECT DISTINCT f.associated_item_id
        FROM local_metadata_files f
        LEFT JOIN metadata_enrichment_state s ON s.item_id=f.associated_item_id
        WHERE f.associated_item_id IS NOT NULL AND f.status='parsed'
          AND (s.local_version IS NULL OR s.local_version<>?)
        ORDER BY f.associated_item_id
        LIMIT ?;
        """, bind: {
            sqlite3_bind_int64($0, 1, Int64(version))
            sqlite3_bind_int64($0, 2, Int64(limit))
        }) { stmt in
            if let itemID = self.columnText(stmt, 0) { itemIDs.append(itemID) }
        }
        var rematerialized = 0
        for itemID in itemIDs where rematerializeLocalMetadataIfNeeded(
            itemID: itemID,
            version: version
        ) {
            rematerialized += 1
        }
        return rematerialized
    }

    func explicitProviderIDs(relPath: String) -> [String: String] {
        ensureOpen()
        guard db != nil else { return [:] }
        return enrichmentRepo.explicitProviderIDs(relPath: relPath)
    }

    func localProviderIDs(forItemID itemID: String) -> [String: String] {
        ensureOpen()
        guard db != nil else { return [:] }
        return enrichmentRepo.localProviderIDs(forItemID: itemID)
    }

    func materializeFilenameProviderIDs(scanGeneration: UUID? = nil) async {
        ensureOpen()
        guard admits(scanGeneration), db != nil else { return }
        repairFilenameProviderIDs()
    }

    private func repairFilenameProviderIDs() {
        guard db != nil, normalizedMetadataReady else { return }
        _ = connection.withImmediateTransaction {
            repairFilenameProviderIDsInTransaction()
        }
    }

    @discardableResult
    private func repairFilenameProviderIDsInTransaction() -> Bool {
        guard db != nil, normalizedMetadataReady else { return false }
        var materialized: [String: [String: String]] = [:]
        struct MovieRow { var relPath: String; var groupKey: String; var explicitJSON: String? }
        var movieRows: [MovieRow] = []
        guard connection.cancellableRead("""
        SELECT rel_path, COALESCE(movie_group_key, movie_key, rel_path), explicit_ids_json
        FROM assets WHERE library='movies' AND kind='movie' AND explicit_ids_json IS NOT NULL;
        """, bind: { _ in }, continueAfterRow: { stmt in
            guard let relPath = self.columnText(stmt, 0), let group = self.columnText(stmt, 1) else { return true }
            movieRows.append(MovieRow(relPath: relPath, groupKey: group, explicitJSON: self.columnText(stmt, 2)))
            return true
        }) else { return false }
        let movieRowsByGroup = Dictionary(grouping: movieRows, by: \.groupKey)
        var representatives: [String: String] = [:]
        if !movieRows.isEmpty {
            guard connection.cancellableRead("""
            SELECT COALESCE(movie_group_key, movie_key), MIN(rel_path) FROM assets
            WHERE library='movies' AND kind='movie'
            GROUP BY COALESCE(movie_group_key, movie_key);
            """, bind: { _ in }, continueAfterRow: { stmt in
                guard let group = self.columnText(stmt, 0),
                      let path = self.columnText(stmt, 1) else { return true }
                representatives[group] = path
                return true
            }) else { return false }
        }
        for (groupKey, rows) in movieRowsByGroup {
            let ids = ShareExplicitIDPolicy.unambiguous(
                rows.compactMap { decodeJSON([String: String].self, $0.explicitJSON) }
            )
            guard !ids.isEmpty else { continue }
            let fallbackPath = rows.map(\.relPath).min() ?? groupKey
            materialized[ShareCatalogID.file(representatives[groupKey] ?? fallbackPath)] = ids
        }

        struct SeriesRow { var seriesKey: String; var explicitJSON: String? }
        var seriesRows: [SeriesRow] = []
        guard connection.cancellableRead("""
        SELECT series_key, explicit_ids_json FROM assets
        WHERE kind='episode' AND series_key IS NOT NULL AND explicit_ids_json IS NOT NULL;
        """, bind: { _ in }, continueAfterRow: { stmt in
            guard let key = self.columnText(stmt, 0) else { return true }
            seriesRows.append(SeriesRow(seriesKey: key, explicitJSON: self.columnText(stmt, 1)))
            return true
        }) else { return false }
        for (seriesKey, rows) in Dictionary(grouping: seriesRows, by: \.seriesKey) {
            let ids = ShareExplicitIDPolicy.unambiguous(
                rows.compactMap { decodeJSON([String: String].self, $0.explicitJSON) }
            )
            guard !ids.isEmpty else { continue }
            materialized[ShareCatalogID.series(seriesKey)] = ids
        }

        var ok = exec("DELETE FROM metadata_values WHERE source='filename';")
        var stmt: OpaquePointer?
        if ok {
            ok = sqlite3_prepare_v2(db, """
                INSERT INTO metadata_values(
                  item_id, field, source, value_json, source_url,
                  source_revision, refreshed_at, expires_at
                ) VALUES(?,?,'filename',?,NULL,NULL,?,NULL);
                """, -1, &stmt, nil) == SQLITE_OK
        }
        if ok {
            let refreshedAt = Date().timeIntervalSince1970
            for itemID in materialized.keys.sorted() {
                for (namespace, value) in (materialized[itemID] ?? [:])
                    .sorted(by: { $0.key < $1.key }) {
                    guard let valueJSON = encodeJSON(value) else {
                        ok = false
                        break
                    }
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    bindText(stmt, 1, itemID)
                    bindText(stmt, 2, MetadataField.providerID(namespace).rawValue)
                    bindText(stmt, 3, valueJSON)
                    sqlite3_bind_double(stmt, 4, refreshedAt)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        ok = false
                        break
                    }
                }
                if !ok { break }
            }
        }
        sqlite3_finalize(stmt)
        guard ok else { return false }
        localMetadataPresence.cached = nil
        return exec("INSERT OR REPLACE INTO meta(key,value) VALUES('\(CatalogConnection.filenameProjection)','1');")
    }

    // MARK: - Enrichment (scan-time metadata resolution, persisted)

    func pendingEnrichment(
        version: Int,
        limit: Int,
        passStartedAt: Date? = nil
    ) -> [PendingEnrichment] {
        ensureOpen()
        guard db != nil else { return [] }
        return enrichmentRepo.pendingEnrichment(version: version, limit: limit, passStartedAt: passStartedAt)
    }

    func pendingEnrichmentCount(
        version: Int,
        discoveredBefore: Date? = nil
    ) -> Int {
        ensureOpen()
        guard db != nil else { return 0 }
        return enrichmentRepo.pendingEnrichmentCount(version: version, discoveredBefore: discoveredBefore)
    }

    func pendingEnrichment(forItemID id: String, version: Int) -> PendingEnrichment? {
        ensureOpen()
        return readQueries.pendingEnrichment(forItemID: id, version: version)
    }

    func fastTrackEnrichmentIsCoolingDown(itemID id: String, version: Int, now: Date = Date()) -> Bool {
        ensureOpen()
        guard let pending = readQueries.pendingEnrichment(forItemID: id, version: version) else {
            return false
        }
        return enrichmentRepo.unusableAttemptIsRecent(
            itemID: pending.itemID,
            version: version,
            now: now
        )
    }

    @discardableResult
    func saveEnrichment(
        itemID: String,
        _ record: EnrichmentRecord,
        version: Int,
        now: Date = Date(),
        countsTowardRetryBudget: Bool = true,
        matching expected: (pending: PendingEnrichment, request: ShareEnrichRequest)? = nil
    ) -> Bool {
        ensureOpen()
        guard db != nil, normalizedMetadataReady else { return false }
        if let expected, readQueries.enrichmentCandidate(forItemID: itemID) != expected.pending
            || enrichmentRequest(for: expected.pending) != expected.request {
            PlozzLog.boot("share.catalog discarded superseded metadata lookup")
            return false
        }
        var record = record
        record.inferLegacyProvenanceForMissingFields()

        // An incompatible resolver version can correct a wrong match. Merging across
        // versions can preserve the wrong title’s artwork or IDs.
        let prior = enrichmentRepo.enrichmentVersionAndAttempts(itemID: itemID)
        let compatibleVersions = EnrichmentRepository.compatibleVersions(for: version)
        let compatiblePrior = prior.flatMap { compatibleVersions.contains($0.version) ? $0 : nil }
        let isReResolveAfterBump = prior != nil && compatiblePrior == nil && record.isUsable
        let merged = isReResolveAfterBump
            ? record
            : EnrichmentRepository.merged(existing: readQueries.enrichmentRow(itemID: itemID), new: record)
        let priorAttempts = compatiblePrior?.attempts ?? 0
        // Browsing can trigger fast-track lookups, so charging them to the backlog can
        // exhaust retries before background enrichment runs.
        let attempts: Int
        if merged.isUsable {
            attempts = 0
        } else if countsTowardRetryBudget {
            attempts = priorAttempts + 1
        } else {
            attempts = priorAttempts
        }

        let hasCastColumn = connection.hasColumn(table: "enrichment", column: "cast_json")
        let castColumns = hasCastColumn ? ", cast_json" : ""
        let castPlaceholder = hasCastColumn ? ",?" : ""
        let castAssignment = hasCastColumn ? ", cast_json=excluded.cast_json" : ""
        let sql = """
        INSERT INTO enrichment
          (item_id, provider_ids_json, overview, genres_json, runtime, poster_url, backdrop_url, logo_url, enriched_at, enrich_version, attempts, title\(castColumns))
        VALUES (?,?,?,?,?,?,?,?,?,?,?,?\(castPlaceholder))
        ON CONFLICT(item_id) DO UPDATE SET
          provider_ids_json=excluded.provider_ids_json, overview=excluded.overview,
          genres_json=excluded.genres_json, runtime=excluded.runtime,
          poster_url=excluded.poster_url, backdrop_url=excluded.backdrop_url,
          logo_url=excluded.logo_url, enriched_at=excluded.enriched_at,
          enrich_version=excluded.enrich_version, attempts=excluded.attempts,
          title=excluded.title\(castAssignment);
        """
        let ok = connection.withImmediateTransaction {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                return false
            }
            bindText(stmt, 1, itemID)
            bindOptText(
                stmt,
                2,
                encodeJSON(merged.providerIDs.isEmpty ? nil : merged.providerIDs)
            )
            bindOptText(stmt, 3, merged.overview)
            bindOptText(
                stmt,
                4,
                encodeJSON(merged.genres.isEmpty ? nil : merged.genres)
            )
            if let runtime = merged.runtime {
                sqlite3_bind_double(stmt, 5, runtime)
            } else {
                sqlite3_bind_null(stmt, 5)
            }
            bindOptText(stmt, 6, merged.posterURL?.absoluteString)
            bindOptText(stmt, 7, merged.backdropURL?.absoluteString)
            bindOptText(stmt, 8, merged.logoURL?.absoluteString)
            sqlite3_bind_double(stmt, 9, now.timeIntervalSince1970)
            sqlite3_bind_int64(stmt, 10, Int64(version))
            sqlite3_bind_int64(stmt, 11, Int64(attempts))
            bindOptText(stmt, 12, merged.title)
            if hasCastColumn {
                bindOptText(
                    stmt,
                    13,
                    encodeJSON(merged.cast.isEmpty ? nil : merged.cast)
                )
            }
            let projectionWritten = sqlite3_step(stmt) == SQLITE_DONE
            sqlite3_finalize(stmt)
            let normalizedWritten = projectionWritten
                && enrichmentRepo.writeMetadataValues(
                    itemID: itemID,
                    record: merged,
                    refreshedAt: now,
                    replaceExisting: true
                )
            let stateWritten = normalizedWritten
                && enrichmentRepo.writeEnrichmentState(
                    itemID: itemID,
                    version: version,
                    attempts: attempts,
                    replaceExisting: true
                )
            var derivedCatalogWritten = stateWritten
            if derivedCatalogWritten,
               ShareCatalogID.isSeries(itemID),
               let key = ShareCatalogID.seriesKey(forSeriesID: itemID) {
                if merged.providerIDs.keys.contains(where: {
                    ["anilist", "mal", "myanimelist"].contains($0.lowercased())
                }) {
                    derivedCatalogWritten = reclassifySeriesToAnime(seriesKey: key)
                }
                if derivedCatalogWritten {
                    let outcome = reconciler.reconcileSeriesByStrongID(
                        key: key,
                        ids: merged.providerIDs,
                        resolvedTitle: merged.title
                    )
                    derivedCatalogWritten = outcome.ok
                    pendingMergedSeriesLocalRepairs.formUnion(
                        outcome.mergedCanonicalIDs
                    )
                }
                if derivedCatalogWritten,
                   enrichmentSaveFailurePoint == .afterDerivedCatalogMutations {
                    derivedCatalogWritten = false
                }
            }
            if derivedCatalogWritten, !pendingMergedSeriesLocalRepairs.isEmpty {
                derivedCatalogWritten = reassociateAllArtworkInTransaction()
            }
            return derivedCatalogWritten
        }
        if ok {
            let repairItemIDs = pendingMergedSeriesLocalRepairs
            pendingMergedSeriesLocalRepairs.removeAll()
            for repairItemID in repairItemIDs {
                _ = materializeCachedLocalMetadata(itemID: repairItemID)
            }
            if !repairItemIDs.isEmpty {
                repairFilenameProviderIDs()
            }
        } else {
            pendingMergedSeriesLocalRepairs.removeAll()
        }
        return ok
    }

    private func reclassifySeriesToAnime(seriesKey: String) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "UPDATE assets SET library='anime' WHERE series_key=? AND kind='episode' AND library<>'anime';", -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, seriesKey)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func encodeJSON<T: Encodable>(_ value: T?) -> String? {
        CatalogJSON.encode(value)
    }
    private func decodeJSON<T: Decodable>(_ type: T.Type, _ json: String?) -> T? {
        CatalogJSON.decode(type, json)
    }

    // MARK: - Read path (build MediaItems)

    func isEmpty() async -> Bool {
        await withCatalogRead(unavailable: true) { readQueries.isEmpty() }
    }

    func libraryCounts() async -> (movies: Int, tvSeries: Int, animeSeries: Int) {
        await withCatalogRead(unavailable: (0, 0, 0)) {
            readQueries.libraryCounts()
        }
    }

    func populatedLibraries() async -> Set<CatalogLibrary> {
        await withCatalogRead(unavailable: []) { readQueries.populatedLibraries() }
    }

    func metadataCountPerSource() async -> [MetadataSource: Int] {
        await withCatalogRead(unavailable: [:]) {
            readQueries.metadataCountPerSource()
        }
    }

    func latest(limit: Int) async -> [MediaItem] {
        await withCatalogRead(unavailable: []) { readQueries.latest(limit: limit) }
    }

    func latestSnapshot(in libraries: Set<CatalogLibrary>) async throws -> [MediaItem] {
        guard await waitUntilResumed() else { throw CancellationError() }
        ensureOpen()
        guard db != nil else { throw AppError.invalidResponse }
        return readQueries.latest(limit: .max, libraries: libraries)
    }

    func search(query q: String, limit: Int) async -> [MediaItem] {
        await search(query: q, limit: limit, in: CatalogLibrary.allCases)
    }

    func search(query q: String, limit: Int, in libraries: [CatalogLibrary]) async -> [MediaItem] {
        await withCatalogRead(unavailable: []) {
            readQueries.search(query: q, limit: limit, libraries: libraries)
        }
    }

    func movies(offset: Int, limit: Int) async -> [MediaItem] {
        await withCatalogRead(unavailable: []) {
            readQueries.movies(offset: offset, limit: limit)
        }
    }

    func movies(
        offset: Int,
        limit: Int,
        sort: CoreModels.SortDescriptor
    ) async -> [MediaItem] {
        await withCatalogRead(unavailable: []) {
            readQueries.movies(offset: offset, limit: limit, sort: sort)
        }
    }

    func series(in library: CatalogLibrary, offset: Int, limit: Int) async -> [MediaItem] {
        await withCatalogRead(unavailable: []) {
            readQueries.series(in: library, offset: offset, limit: limit)
        }
    }

    func series(
        in library: CatalogLibrary,
        offset: Int,
        limit: Int,
        sort: CoreModels.SortDescriptor
    ) async -> [MediaItem] {
        await withCatalogRead(unavailable: []) {
            readQueries.series(in: library, offset: offset, limit: limit, sort: sort)
        }
    }

    func movieCount() async -> Int {
        await withCatalogRead(unavailable: 0) { readQueries.movieCount() }
    }

    func seriesCount(in library: CatalogLibrary) async -> Int {
        await withCatalogRead(unavailable: 0) {
            readQueries.seriesCount(in: library)
        }
    }

    func seasons(seriesKey: String) async -> [MediaItem] {
        await withCatalogRead(unavailable: []) {
            readQueries.seasons(seriesKey: seriesKey)
        }
    }

    func episodeWatchIdentities(seriesKey: String) async -> [(season: Int, logicalKey: String, fileID: String)] {
        await withCatalogRead(unavailable: []) {
            readQueries.episodeWatchIdentities(seriesKey: seriesKey)
        }
    }

    func seriesKeys(containingFiles ids: [String]) async -> Set<String> {
        await withCatalogRead(unavailable: []) { readQueries.seriesKeys(containingFiles: ids) }
    }

    func libraryQueryFacets(in library: CatalogLibrary) async throws -> LibraryQueryFacets {
        guard await waitUntilResumed() else { throw CancellationError() }
        ensureOpen()
        guard db != nil else { throw AppError.invalidResponse }
        return readQueries.libraryQueryFacets(in: library)
    }

    func movieStudios(matching query: String) async throws -> [LibraryStudio] {
        guard await waitUntilResumed() else { throw CancellationError() }
        ensureOpen()
        guard db != nil else { throw AppError.invalidResponse }
        return try readQueries.movieStudios(matching: query, cache: studioFacetCache)
    }

    func studioMovies(_ studio: LibraryStudio, page: PageRequest) async throws -> MediaPage {
        guard await waitUntilResumed() else { throw CancellationError() }
        ensureOpen()
        guard db != nil else { throw AppError.invalidResponse }
        return try readQueries.studioMovies(studio, page: page)
    }

    func libraryQueryEpisodes(in library: CatalogLibrary, offset: Int, limit: Int) async throws -> MediaPage {
        guard await waitUntilResumed() else { throw CancellationError() }
        ensureOpen()
        guard db != nil else { throw AppError.invalidResponse }
        return readQueries.libraryQueryEpisodes(in: library, offset: offset, limit: limit)
    }

    func episodeTitleHints(seriesKey: String, limit: Int = 12) -> [(season: Int, episode: Int, title: String)] {
        ensureOpen()
        guard db != nil else { return [] }
        return readQueries.episodeTitleHints(seriesKey: seriesKey, limit: limit)
    }

    func seriesSearchTitleAlternates(seriesKey: String, storedTitle: String, sampleLimit: Int = 24) -> [String] {
        ensureOpen()
        guard db != nil else { return [] }
        return readQueries.seriesSearchTitleAlternates(
            seriesKey: seriesKey,
            storedTitle: storedTitle,
            sampleLimit: sampleLimit
        )
    }

    func seriesEmbeddedTVDBID(seriesKey: String) -> String? {
        ensureOpen()
        guard db != nil else { return nil }
        return readQueries.seriesEmbeddedTVDBID(seriesKey: seriesKey)
    }

    func episodes(seriesKey: String, season: Int) async -> [MediaItem] {
        await withCatalogRead(unavailable: []) {
            readQueries.episodes(seriesKey: seriesKey, season: season)
        }
    }

    func item(id: String) async -> MediaItem? {
        await withCatalogRead(unavailable: nil) { readQueries.item(id: id) }
    }

    func itemsWithPerson(id personID: String?, name: String, limit: Int) async -> [MediaItem] {
        await withCatalogRead(unavailable: []) {
            readQueries.itemsWithPerson(id: personID, name: name, limit: limit)
        }
    }

    func searchCreditTitles(query: String, limit: Int, libraries: [CatalogLibrary]) async -> [MediaItem] {
        await withCatalogRead(unavailable: []) {
            readQueries.itemsWithPerson(id: nil, name: query, limit: limit, searchLibraries: libraries)
        }
    }

    func defaultMovieRelPath(forKey key: String) async -> String? {
        await withCatalogRead(unavailable: nil) {
            readQueries.defaultMovieRelPath(forKey: key)
        }
    }

    func canonicalItemID(_ id: String) async -> String {
        await withCatalogRead(unavailable: id) { readQueries.canonicalItemID(id) }
    }

    func canonicalItemIDs(_ ids: [String]) async -> [String: String] {
        await withCatalogRead(unavailable: [:]) { readQueries.canonicalItemIDs(ids) }
    }

    func watchStateAliases(for itemIDs: [String]) async -> [String: String] {
        await withCatalogRead(unavailable: [:]) {
            readQueries.watchStateAliases(for: itemIDs)
        }
    }

    func containsFileAsset(id: String) async -> Bool {
        await withCatalogRead(unavailable: false) {
            readQueries.containsFileAsset(id: id)
        }
    }

    func browseItems(_ items: [MediaItem]) async -> [MediaItem] {
        await withCatalogRead(unavailable: items) {
            ShareCatalogBrowseProjection(connection: connection).project(
                items,
                resolve: { readQueries.browseItems(ids: $0) }
            )
        }
    }

    func extras(ownerID: String) async -> [MediaExtra] {
        await withCatalogRead(unavailable: []) { extraRepo.extras(ownerID: ownerID) }
    }

    func extra(fileID: String) async -> MediaExtra? {
        await withCatalogRead(unavailable: nil) { extraRepo.extra(fileID: fileID) }
    }

    func extraResumeBehavior(fileID: String) async -> Bool? {
        await withCatalogRead(unavailable: nil) {
            extraRepo.extra(fileID: fileID)?.supportsResume
        }
    }

    func extraCount() -> Int {
        ensureOpen()
        guard db != nil else { return 0 }
        return extraRepo.count()
    }

    // MARK: - Small SQLite helpers

    @discardableResult
    private func exec(_ sql: String) -> Bool { connection.exec(sql) }

    private func query(_ sql: String, bind: (OpaquePointer?) -> Void = { _ in }, row: (OpaquePointer?) -> Void) {
        connection.query(sql, bind: bind, row: row)
    }

    private func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String) {
        CatalogConnection.bindText(stmt, idx, value)
    }
    private func bindOptText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String?) {
        CatalogConnection.bindOptText(stmt, idx, value)
    }
    private func bindOptInt(_ stmt: OpaquePointer?, _ idx: Int32, _ value: Int?) {
        CatalogConnection.bindOptInt(stmt, idx, value)
    }
    private func columnText(_ stmt: OpaquePointer?, _ idx: Int32) -> String? {
        CatalogConnection.columnText(stmt, idx)
    }
    private func columnOptInt(_ stmt: OpaquePointer?, _ idx: Int32) -> Int? {
        CatalogConnection.columnOptInt(stmt, idx)
    }

    // MARK: - Location / naming (mirrors ShareWatchStore)

    private static func defaultDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("Plozz", isDirectory: true)
    }

    private static func sanitize(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let mapped = String(raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in raw.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return "\(mapped.prefix(80))-\(String(hash, radix: 16))"
    }
}


// MARK: - Incremental scan support (directory state)
// A directory’s mtime says nothing about deeper changes. Even when skipping its listing, visit
// known subdirectories and stamp direct children so pruning keeps them.
extension ShareCatalogStore {

    /// An interrupted walk can record a directory before indexing its children. Without
    /// recorded files or subdirectories, it can look like an empty leaf and be skipped
    /// indefinitely.
    func directoriesWithRecordedFiles() -> Set<String> {
        ensureOpen()
        guard db != nil else { return [] }
        var out: Set<String> = []
        query("""
        SELECT DISTINCT parent_dir FROM (
          SELECT rtrim(rel_path, replace(rel_path, '/', '')) AS parent_dir FROM assets
          UNION ALL
          SELECT parent_dir FROM extras
        );
        """) { stmt in
            guard let path = self.columnText(stmt, 0) else { return }
            if path.hasSuffix("/") {
                out.insert(String(path.dropLast()))
            } else {
                out.insert(path)
            }
        }
        return out
    }

    func recordedDirectoryPaths() -> Set<String> {
        ensureOpen()
        guard db != nil,
              let completed = meta(Self.completedDirectoryStateScanKey),
              let completedScanID = Int64(completed)
        else { return [] }
        var out: Set<String> = []
        query(
            "SELECT rel_path FROM dir_state WHERE last_scan = ?;",
            bind: { sqlite3_bind_int64($0, 1, completedScanID) }
        ) { stmt in
            if let path = self.columnText(stmt, 0) { out.insert(path) }
        }
        return out
    }

    func directoryModifiedSeconds() -> [String: TimeInterval] {
        ensureOpen()
        guard db != nil,
              let completed = meta(Self.completedDirectoryStateScanKey),
              let completedScanID = Int64(completed)
        else { return [:] }
        var out: [String: TimeInterval] = [:]
        query(
            "SELECT rel_path, modified_at FROM dir_state WHERE last_scan = ?;",
            bind: { sqlite3_bind_int64($0, 1, completedScanID) }
        ) { stmt in
            guard let path = self.columnText(stmt, 0) else { return }
            let seconds = sqlite3_column_double(stmt, 1)
            guard seconds != 0 else { return }
            out[path] = seconds
        }
        return out
    }

    struct RecordedListing: Equatable {
        let signature: String
        let modifiedAt: TimeInterval
    }

    func recordedListings() -> [String: RecordedListing] {
        ensureOpen()
        guard db != nil,
              let completed = meta(Self.completedDirectoryStateScanKey),
              let completedScanID = Int64(completed)
        else { return [:] }
        var out: [String: RecordedListing] = [:]
        query(
            "SELECT rel_path, listing, modified_at FROM dir_state WHERE last_scan = ? AND listing IS NOT NULL;",
            bind: { sqlite3_bind_int64($0, 1, completedScanID) }
        ) { stmt in
            guard let path = self.columnText(stmt, 0),
                  let signature = self.columnText(stmt, 1) else { return }
            out[path] = RecordedListing(
                signature: signature, modifiedAt: sqlite3_column_double(stmt, 2)
            )
        }
        return out
    }

    static let completedDirectoryStateScanKey = "dir_state_complete_scan"
    static let completedPlayableInventoryScanKey = "playable_inventory_complete_scan"

    func hasCompletePlayableInventory() async -> Bool {
        await withCatalogRead(unavailable: false) { meta(Self.completedPlayableInventoryScanKey).flatMap(Int64.init) != nil }
    }

    func invalidateCompletedDirectoryState() {
        setMeta(Self.completedDirectoryStateScanKey, "")
        setMeta(Self.completedPlayableInventoryScanKey, "")
    }

    func markDirectoryStateComplete(scanID: Int64, scanGeneration: UUID? = nil) {
        setMeta(Self.completedDirectoryStateScanKey, String(scanID), scanGeneration: scanGeneration)
    }

    /// Include unmatched and sample files in the inventory or promoting a folder to a single
    /// title can hide other playable content.
    @discardableResult
    func upsertPlayablePaths(
        _ relPaths: [String],
        scanID: Int64,
        scanGeneration: UUID? = nil
    ) -> Bool {
        ensureOpen()
        guard admits(scanGeneration), db != nil else { return false }
        guard !relPaths.isEmpty else { return true }
        return connection.withImmediateTransaction {
            writePlayablePaths(relPaths, scanID: scanID)
        }
    }

    private func writePlayablePaths(_ relPaths: [String], scanID: Int64) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, """
        INSERT INTO playable_inventory(rel_path, parent_dir, last_scan)
        VALUES(?,?,?)
        ON CONFLICT(rel_path) DO UPDATE SET
          parent_dir=excluded.parent_dir,
          last_scan=excluded.last_scan;
        """, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }

        for relPath in Set(relPaths) {
            guard !Task.isCancelled else { return false }
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            bindText(stmt, 1, relPath)
            let parentDir = relPath.lastIndex(of: "/").map {
                String(relPath[..<$0])
            } ?? ""
            bindText(stmt, 2, parentDir)
            sqlite3_bind_int64(stmt, 3, scanID)
            guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
        }
        return true
    }

    @discardableResult
    func finalizePlayableInventory(
        inScan scanID: Int64,
        scanGeneration: UUID? = nil
    ) -> Bool {
        ensureOpen()
        guard admits(scanGeneration), db != nil, exec("BEGIN IMMEDIATE;") else {
            return false
        }
        var prune: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "DELETE FROM playable_inventory WHERE last_scan <> ?;",
            -1,
            &prune,
            nil
        ) == SQLITE_OK, let prune else {
            _ = exec("ROLLBACK;")
            return false
        }
        sqlite3_bind_int64(prune, 1, scanID)
        let pruned = sqlite3_step(prune) == SQLITE_DONE
        sqlite3_finalize(prune)

        var marker: OpaquePointer?
        guard pruned,
              sqlite3_prepare_v2(db, """
              INSERT INTO meta(key,value) VALUES(?,?)
              ON CONFLICT(key) DO UPDATE SET value=excluded.value;
              """, -1, &marker, nil) == SQLITE_OK,
              let marker
        else {
            _ = exec("ROLLBACK;")
            return false
        }
        bindText(marker, 1, Self.completedPlayableInventoryScanKey)
        bindText(marker, 2, String(scanID))
        let marked = sqlite3_step(marker) == SQLITE_DONE
        sqlite3_finalize(marker)

        guard marked, exec("COMMIT;") else {
            _ = exec("ROLLBACK;")
            return false
        }
        return true
    }

    func recordedSubdirectories(of relPath: String) -> [String] {
        ensureOpen()
        guard db != nil else { return [] }
        var out: [String] = []
        let sql: String
        if relPath.isEmpty {
            sql = "SELECT rel_path FROM dir_state WHERE rel_path <> '' AND instr(rel_path, '/') = 0;"
        } else {
            sql = """
            SELECT rel_path FROM dir_state
            WHERE rel_path LIKE ? AND instr(substr(rel_path, ?), '/') = 0;
            """
        }
        query(sql, bind: { stmt in
            guard !relPath.isEmpty else { return }
            self.bindText(stmt, 1, "\(relPath)/%")
            sqlite3_bind_int(stmt, 2, Int32(relPath.utf8.count + 2))
        }) { stmt in
            if let path = self.columnText(stmt, 0) { out.append(path) }
        }
        return out
    }

    @discardableResult
    func recordDirectory(
        relPath: String,
        modifiedAt: Date?,
        listing: String? = nil,
        scanID: Int64,
        scanGeneration: UUID? = nil
    ) -> Bool {
        ensureOpen()
        guard admits(scanGeneration), db != nil else { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, """
        INSERT INTO dir_state(rel_path, modified_at, last_scan, listing) VALUES(?,?,?,?)
        ON CONFLICT(rel_path) DO UPDATE SET
            modified_at=excluded.modified_at, last_scan=excluded.last_scan,
            listing=excluded.listing;
        """, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, relPath)
        // Zero means the server supplied no mtime and must never qualify a directory for
        // skipping.
        sqlite3_bind_double(stmt, 2, modifiedAt?.timeIntervalSince1970 ?? 0)
        sqlite3_bind_int64(stmt, 3, scanID)
        bindOptText(stmt, 4, listing)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    @discardableResult
    func touchDirectoryContents(
        relPaths: [String],
        scanID: Int64,
        scanGeneration: UUID? = nil
    ) -> Bool {
        ensureOpen()
        guard admits(scanGeneration), db != nil else { return false }
        guard !relPaths.isEmpty else { return true }

        guard exec("CREATE TEMP TABLE IF NOT EXISTS skipped_dirs(rel_path TEXT PRIMARY KEY);")
        else {
            PlozzLog.boot("share.catalog skipped-directory stamp failed count=\(relPaths.count)")
            return false
        }
        let succeeded = connection.withImmediateTransaction {
            guard exec("DELETE FROM skipped_dirs;") else { return false }
            var insert: OpaquePointer?
            guard sqlite3_prepare_v2(
                db,
                "INSERT OR IGNORE INTO skipped_dirs(rel_path) VALUES(?);",
                -1,
                &insert,
                nil
            ) == SQLITE_OK, let insert else { return false }
            defer { sqlite3_finalize(insert) }
            for path in Set(relPaths) {
                guard !Task.isCancelled, admits(scanGeneration) else { return false }
                sqlite3_reset(insert)
                sqlite3_clear_bindings(insert)
                bindText(insert, 1, path)
                guard sqlite3_step(insert) == SQLITE_DONE else { return false }
            }

            guard stampScan(
                """
                UPDATE assets SET last_scan=?
                WHERE substr(
                  rel_path, 1, length(rel_path) - length(basename) - 1
                ) IN (SELECT rel_path FROM skipped_dirs);
                """,
                scanID: scanID
            ) else { return false }
            for table in [
                "extras",
                "local_metadata_files",
                "local_artwork_files",
                "playable_inventory",
            ] {
                guard stampScan(
                    """
                    UPDATE \(table) SET last_scan=?
                    WHERE parent_dir IN (SELECT rel_path FROM skipped_dirs);
                    """,
                    scanID: scanID
                ) else { return false }
            }
            return stampScan(
                """
                UPDATE dir_state SET last_scan=?
                WHERE rel_path IN (SELECT rel_path FROM skipped_dirs);
                """,
                scanID: scanID
            ) && exec("DELETE FROM skipped_dirs;")
        }
        if !succeeded {
            PlozzLog.boot("share.catalog skipped-directory stamp failed count=\(relPaths.count)")
        }
        return succeeded
    }

    func assetDiscoveryStats(newerThan seconds: TimeInterval) -> (total: Int, recent: Int) {
        ensureOpen()
        guard db != nil else { return (0, 0) }
        var total = 0
        var recent = 0
        let cutoff = Date().timeIntervalSince1970 - seconds
        query("SELECT COUNT(*) FROM assets;") { stmt in
            total = Int(sqlite3_column_int64(stmt, 0))
        }
        query(
            "SELECT COUNT(*) FROM assets WHERE first_seen_at >= ?;",
            bind: { sqlite3_bind_double($0, 1, cutoff) }
        ) { stmt in
            recent = Int(sqlite3_column_int64(stmt, 0))
        }
        return (total, recent)
    }

    func keepUnreadableDirectory(_ relPath: String, scanID: Int64, scanGeneration: UUID? = nil) -> Bool {
        guard recordDirectory(relPath: relPath, modifiedAt: nil, scanID: scanID, scanGeneration: scanGeneration)
        else { return false }
        return connection.withImmediateTransaction {
            [
                "assets", "extras", "local_metadata_files", "local_artwork_files",
                "playable_inventory", "dir_state",
            ].allSatisfy { table in
                connection.runUpdate(
                    "UPDATE \(table) SET last_scan=? WHERE rel_path > ? AND rel_path < ?;"
                ) {
                    sqlite3_bind_int64($0, 1, scanID)
                    bindText($0, 2, "\(relPath)/")
                    bindText($0, 3, "\(relPath)0")
                }
            }
        }
    }

    private func stampScan(_ sql: String, scanID: Int64) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, scanID)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    func touchDirectoryContents(
        relPath: String,
        scanID: Int64,
        scanGeneration: UUID? = nil
    ) {
        ensureOpen()
        guard admits(scanGeneration), db != nil else { return }
        for table in ["assets", "extras", "local_metadata_files", "local_artwork_files", "playable_inventory"] {
            touchDirectChildren(table: table, relPath: relPath, scanID: scanID)
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db, "UPDATE dir_state SET last_scan=? WHERE rel_path=?;", -1, &stmt, nil
        ) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, scanID)
        bindText(stmt, 2, relPath)
        _ = sqlite3_step(stmt)
    }

    private func touchDirectChildren(table: String, relPath: String, scanID: Int64) {
        var stmt: OpaquePointer?
        let sql: String
        if relPath.isEmpty {
            sql = "UPDATE \(table) SET last_scan=? WHERE instr(rel_path, '/') = 0;"
        } else {
            sql = """
            UPDATE \(table) SET last_scan=?
            WHERE rel_path LIKE ? AND instr(substr(rel_path, ?), '/') = 0;
            """
        }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, scanID)
        if !relPath.isEmpty {
            bindText(stmt, 2, "\(relPath)/%")
            sqlite3_bind_int(stmt, 3, Int32(relPath.utf8.count + 2))
        }
        _ = sqlite3_step(stmt)
    }

    func pruneDirectoryStateNotSeen(inScan scanID: Int64, scanGeneration: UUID? = nil) {
        ensureOpen()
        guard admits(scanGeneration), db != nil else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db, "DELETE FROM dir_state WHERE last_scan <> ?;", -1, &stmt, nil
        ) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, scanID)
        _ = sqlite3_step(stmt)
    }
}
