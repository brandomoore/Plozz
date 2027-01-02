import XCTest
import os
import CoreModels
import MediaTransportCore
@testable import ProviderShare
@testable import TestSupportPerformance

final class ShareScannerIncrementalTests: XCTestCase {

    // MARK: Which directories have children

    func testParentPathsIdentifiesDirectoriesWithChildren() {
        let recorded = [
            "Movies",
            "Movies/Arrival (2016)",
            "TV",
            "TV/Fargo",
            "TV/Fargo/Season 01"
        ]
        let parents = ShareScanner.parentPaths(of: recorded)

        XCTAssertTrue(parents.contains("Movies"))
        XCTAssertTrue(parents.contains("TV"))
        XCTAssertTrue(parents.contains("TV/Fargo"))
        XCTAssertFalse(parents.contains("Movies/Arrival (2016)"))
        XCTAssertFalse(parents.contains("TV/Fargo/Season 01"))
    }

    func testTopLevelDirectoriesMakeTheRootAParent() {
        XCTAssertTrue(ShareScanner.parentPaths(of: ["Movies"]).contains(""))
    }

    func testParentPathsIgnoresTheRootItself() {
        XCTAssertTrue(ShareScanner.parentPaths(of: [""]).isEmpty)
        XCTAssertTrue(ShareScanner.parentPaths(of: []).isEmpty)
    }

    // MARK: Racy timestamps

    func testTrustsAnMTimeComfortablyInThePast() {
        let now = Date()
        let settled = now.addingTimeInterval(-3600)
        XCTAssertEqual(ShareScanner.trustworthyMTime(settled, now: now), settled)
    }

    func testRejectsAnMTimeTooCloseToNow() {
        let now = Date()
        XCTAssertNil(ShareScanner.trustworthyMTime(now, now: now))
        XCTAssertNil(ShareScanner.trustworthyMTime(now.addingTimeInterval(-0.5), now: now))
    }

    func testRejectsAnMTimeInsideTheGranularityWindow() {
        let now = Date()
        let justInside = now.addingTimeInterval(-(ShareScanner.racyMTimeWindow - 0.1))
        XCTAssertNil(ShareScanner.trustworthyMTime(justInside, now: now))

        let justOutside = now.addingTimeInterval(-(ShareScanner.racyMTimeWindow + 0.1))
        XCTAssertEqual(ShareScanner.trustworthyMTime(justOutside, now: now), justOutside)
    }

    func testRejectsAFutureMTime() {
        let now = Date()
        XCTAssertNil(ShareScanner.trustworthyMTime(now.addingTimeInterval(60), now: now))
    }

    func testRejectsAMissingMTime() {
        XCTAssertNil(ShareScanner.trustworthyMTime(nil))
    }

    private actor ListingRecorder {
        var paths: [String] = []
        func record(_ path: String) { paths.append(path) }
    }

    @MainActor
    func testPerformanceUnchangedLibrary() async throws {
        try PerformanceProbe.requireEnabled()
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        let count = 1_000
        var tree: [String: [RemoteFileEntry]] = ["": [try directory("Movies")]]
        tree["Movies"] = try (0..<count).map { try directory("Movies/Film \($0) (2000)") }
        for index in 0..<count {
            let path = "Movies/Film \(index) (2000)"
            tree[path] = [try video("\(path)/Film \(index) (2000).mkv")]
        }
        let initial = await scanner(store, tree: tree).scan()
        XCTAssertEqual(initial, .completedClean)
        try fixture.execute("""
        CREATE TABLE performance_inventory_writes(value INTEGER NOT NULL);
        INSERT INTO performance_inventory_writes VALUES(0);
        CREATE TRIGGER performance_inventory_update AFTER UPDATE ON playable_inventory BEGIN
          UPDATE performance_inventory_writes SET value=value+1;
        END;
        """)
        try await PerformanceProbe.measure(self, scenario: "library-unchanged") {
            try fixture.execute("UPDATE performance_inventory_writes SET value=0;")
            let recorder = ListingRecorder()
            let result = await self.scanner(store, tree: tree, recorder: recorder).scan(deep: false)
            let paths = await recorder.paths
            XCTAssertEqual(result, .completedClean)
            XCTAssertEqual(paths, ["", "Movies"])
            let assets = try fixture.integer("SELECT COUNT(*) FROM assets;")
            let writes = try fixture.integer("SELECT value FROM performance_inventory_writes;")
            XCTAssertEqual(assets, count)
            XCTAssertLessThanOrEqual(writes, count, "Inventory stamping must not multiply by the whole library.")
            return ["directoryListings": paths.count, "assets": assets, "inventoryUpdates": writes]
        }
        tree["Movies"]?[0] = try directory("Movies/Film 0 (2000)", timestamp: 200)
        tree["Movies/Film 0 (2000)"]?.append(try video("Movies/Film 0 (2000)/New (2001).mkv"))
        let changed = await scanner(store, tree: tree).scan(deep: false)
        XCTAssertEqual(changed, .completedClean)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), count + 1)
    }

    private func directory(_ path: String, timestamp: TimeInterval = 100) throws -> RemoteFileEntry {
        try RemoteFileEntry(
            relativePath: path, kind: .directory,
            modifiedAt: Date(timeIntervalSince1970: timestamp)
        )
    }

    private func video(_ path: String, size: Int64 = 1_000) throws -> RemoteFileEntry {
        try RemoteFileEntry(
            relativePath: path, kind: .file, size: size,
            modifiedAt: Date(timeIntervalSince1970: 100)
        )
    }

    private func scanner(
        _ store: ShareCatalogStore,
        tree: [String: [RemoteFileEntry]],
        recorder: ListingRecorder = ListingRecorder(),
        failures: Set<String> = [],
        denied: Set<String> = [],
        gate: MetadataAsyncTestGate? = nil
    ) -> ShareScanner {
        ShareScanner(store: store, concurrency: 1, makeLister: {
            ShareScanner.ScanLister(list: { path in
                await recorder.record(path)
                if path == "B", let gate { await gate.wait() }
                if failures.contains(path) { throw URLError(.cannotConnectToHost) }
                if denied.contains(path) { throw MediaTransportError.permissionDenied }
                return tree[path] ?? []
            }, close: {})
        })
    }

    func testUnchangedLibraryListsOnlyInteriorFoldersAndWritesInventoryOnce() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        _ = await store.movies(offset: 0, limit: 1)
        try fixture.execute("""
        CREATE TABLE inventory_writes(value INTEGER NOT NULL);
        INSERT INTO inventory_writes VALUES(0);
        CREATE TRIGGER inventory_insert AFTER INSERT ON playable_inventory BEGIN
          UPDATE inventory_writes SET value=value+1;
        END;
        CREATE TRIGGER inventory_update AFTER UPDATE ON playable_inventory BEGIN
          UPDATE inventory_writes SET value=value+1;
        END;
        """)
        let count = 200
        var tree: [String: [RemoteFileEntry]] = ["": [try directory("Movies")]]
        tree["Movies"] = try (0..<count).map { try directory("Movies/Film \($0) (2000)") }
        for index in 0..<count {
            let path = "Movies/Film \(index) (2000)"
            tree[path] = [try video("\(path)/Film \(index) (2000).mkv")]
        }
        let initial = await scanner(store, tree: tree).scan()
        XCTAssertEqual(initial, .completedClean)
        XCTAssertEqual(try fixture.integer("SELECT value FROM inventory_writes;"), count,
                       "each discovered playable path should be persisted once, not once per asset plus inventory")
        try fixture.execute("UPDATE inventory_writes SET value=0;")
        let recorder = ListingRecorder()
        PerformanceDiagnostics.shared.start()
        defer { PerformanceDiagnostics.shared.stop() }
        let outcome = await scanner(store, tree: tree, recorder: recorder).scan(deep: false)
        let paths = await recorder.paths
        XCTAssertEqual(outcome, .completedClean)
        XCTAssertEqual(paths, ["", "Movies"], "unchanged media leaves must not incur network listings")
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), count)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM playable_inventory;"), count)
        XCTAssertEqual(try fixture.integer("SELECT value FROM inventory_writes;"), count)
        let snapshot = try XCTUnwrap(PerformanceDiagnostics.shared.snapshot())
        let diagnostic = try XCTUnwrap((snapshot.recent + snapshot.slow).first { $0.operation == .shareScan })
        XCTAssertEqual(diagnostic.operation, .shareScan)
        XCTAssertEqual(diagnostic.provider, .mediaShare)
        XCTAssertEqual(diagnostic.outcome, .succeeded)
        XCTAssertEqual(diagnostic.metrics.requests, 2)
        XCTAssertEqual(diagnostic.metrics.items, 0, "Retained files are not new listing results.")
        XCTAssertTrue(PerformanceDiagnostics.shared.snapshot()?.active.isEmpty == true)
    }

    func testDeepScanFindsMediaChangesEvenWhenDirectoryTimestampDoesNotMove() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        let original: [String: [RemoteFileEntry]] = [
            "": [try directory("Movies")],
            "Movies": [try video("Movies/Old (2000).mkv")]
        ]
        _ = await scanner(store, tree: original).scan()
        let changed: [String: [RemoteFileEntry]] = [
            "": [try directory("Movies")],
            "Movies": [try video("Movies/New (2001).mkv")]
        ]
        let recorder = ListingRecorder()
        let outcome = await scanner(store, tree: changed, recorder: recorder).scan(deep: true)
        let paths = await recorder.paths
        XCTAssertEqual(outcome, .completedClean)
        XCTAssertEqual(paths, ["", "Movies"])
        XCTAssertEqual(try fixture.text("SELECT rel_path FROM assets;"), "Movies/New (2001).mkv")
        XCTAssertEqual(try fixture.text("SELECT rel_path FROM playable_inventory;"), "Movies/New (2001).mkv")
    }

    func testISOUpgradeRewalksUnchangedLeavesOnceForScheduledAndManualScans() async throws {
        for scheduled in [true, false] {
            let fixture = ShareCatalogSQLiteFixture()
            defer { fixture.cleanup() }
            let store = fixture.makeStore()
            var tree: [String: [RemoteFileEntry]] = [
                "": [try directory("Movies")],
                "Movies": [try directory("Movies/Discs")],
                "Movies/Discs": [try video("Movies/Discs/Existing (2000).mkv")]
            ]
            let initial = await scanner(store, tree: tree).scan()
            XCTAssertEqual(initial, .completedClean)
            // Catalogs marked with parser version 15 can lack these files even when the
            // directory timestamps match.
            await store.setMeta("parser_version", "15")
            await store.setMeta("enrich_version", "keep-enrichment")
            tree["Movies/Discs", default: []] += [
                try video("Movies/Discs/Disc (2001).ISO", size: 31_316_770_816),
                try video("Movies/Discs/Disc (2001).iso.zip")
            ]
            let recorder = ListingRecorder()
            let upgraded = scanner(store, tree: tree, recorder: recorder)
            let outcome = scheduled
                ? await upgraded.scanIfStale(minInterval: 86_400)
                : await upgraded.scan(deep: false)
            let paths = await recorder.paths
            XCTAssertEqual(outcome, .completedClean)
            XCTAssertEqual(paths, ["", "Movies", "Movies/Discs"])
            XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), 2)
            XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM playable_inventory;"), 2)
            XCTAssertEqual(
                try fixture.integer("SELECT size FROM assets WHERE rel_path='Movies/Discs/Disc (2001).ISO';"),
                31_316_770_816
            )
            let version = await store.meta("parser_version")
            let enrichment = await store.meta("enrich_version")
            XCTAssertEqual(version, String(ShareMediaParser.classifierVersion))
            XCTAssertEqual(enrichment, "keep-enrichment")
            let repeated = await upgraded.scanIfStale(minInterval: 86_400)
            let repeatedPaths = await recorder.paths
            XCTAssertEqual(repeated, .freshNoOp)
            XCTAssertEqual(repeatedPaths, paths)
        }
    }

    func testNormalScanFindsNestedAdditionsRenamesAndDeletions() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        let original: [String: [RemoteFileEntry]] = [
            "": [try directory("TV")],
            "TV": [try directory("TV/Show")],
            "TV/Show": [try directory("TV/Show/Season 1")],
            "TV/Show/Season 1": [try video("TV/Show/Season 1/Show.S01E01.mkv")]
        ]
        _ = await scanner(store, tree: original).scan()
        var changed = original
        changed["TV/Show"] = [
            try directory("TV/Show/Season 1", timestamp: 200),
            try directory("TV/Show/Season 2")
        ]
        changed["TV/Show/Season 1"] = [try video("TV/Show/Season 1/Show.S01E02.mkv")]
        changed["TV/Show/Season 2"] = [try video("TV/Show/Season 2/Show.S02E01.mkv")]
        let outcome = await scanner(store, tree: changed).scan(deep: false)
        XCTAssertEqual(outcome, .completedClean)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), 2)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets WHERE episode=1 AND season=1;"), 0)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets WHERE season=2;"), 1)
    }

    func testUnchangedListingsAreStampedInsteadOfRewritten() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        func file(_ path: String, size: Int64 = 10, token: String? = "1") throws -> RemoteFileEntry {
            try RemoteFileEntry(relativePath: path, kind: .file, size: size,
                                modifiedAt: Date(timeIntervalSince1970: 100), changeToken: token)
        }
        var tree: [String: [RemoteFileEntry]] = [
            "": [try directory("Movies")],
            "Movies": [try directory("Movies/Film (2000)"), try video("Movies/Loose (2001).mkv")],
            "Movies/Film (2000)": [
                try directory("Movies/Film (2000)/Trailers"),
                try video("Movies/Film (2000)/Film (2000).mkv"),
                try file("Movies/Film (2000)/movie.nfo"),
                try file("Movies/Film (2000)/poster.jpg")
            ],
            "Movies/Film (2000)/Trailers": [try video("Movies/Film (2000)/Trailers/Teaser.mkv")]
        ]
        let first = await scanner(store, tree: tree).scan()
        XCTAssertEqual(first, .completedClean)
        try fixture.execute("""
        CREATE TABLE rewrites(value TEXT);
        CREATE TRIGGER asset_rewrite AFTER UPDATE OF title ON assets BEGIN INSERT INTO rewrites VALUES('asset'); END;
        CREATE TRIGGER extra_rewrite AFTER UPDATE OF title ON extras BEGIN INSERT INTO rewrites VALUES('extra'); END;
        CREATE TRIGGER nfo_rewrite AFTER UPDATE OF size ON local_metadata_files BEGIN INSERT INTO rewrites VALUES('nfo'); END;
        CREATE TRIGGER art_rewrite AFTER UPDATE OF size ON local_artwork_files BEGIN INSERT INTO rewrites VALUES('art'); END;
        """)
        func rescan(deep: Bool = false) async throws -> Int {
            try fixture.execute("DELETE FROM rewrites;")
            let outcome = await scanner(store, tree: tree).scan(deep: deep)
            XCTAssertEqual(outcome, .completedClean)
            XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), 2)
            XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM extras;"), 1)
            XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM local_metadata_files;"), 1)
            XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM local_artwork_files;"), 1)
            return try fixture.integer("SELECT COUNT(*) FROM rewrites;")
        }

        var rewrites = try await rescan()
        XCTAssertEqual(rewrites, 0)
        rewrites = try await rescan()
        XCTAssertEqual(rewrites, 0, "A stamped listing must stay usable for the next scan")

        tree["Movies/Film (2000)"]?[3] = try file("Movies/Film (2000)/poster.jpg", size: 20)
        rewrites = try await rescan()
        XCTAssertGreaterThan(rewrites, 0)
        XCTAssertEqual(try fixture.integer("SELECT size FROM local_artwork_files;"), 20)

        tree["Movies/Film (2000)"]?[2] = try file("Movies/Film (2000)/movie.nfo", token: "2")
        rewrites = try await rescan()
        XCTAssertGreaterThan(rewrites, 0)

        rewrites = try await rescan(deep: true)
        XCTAssertGreaterThanOrEqual(rewrites, 5)

        tree["Movies/Film (2000)"]?[2] = try file("Movies/Film (2000)/movie.nfo", token: nil)
        _ = try await rescan()
        rewrites = try await rescan()
        XCTAssertEqual(rewrites, 0)
    }

    func testUnchangedLibraryDoesNotAnnounceAChange() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        let tree: [String: [RemoteFileEntry]] = [
            "": [try directory("Movies"), try directory("Empty")],
            "Movies": [try video("Movies/Loose (2001).mkv")],
            "Empty": [try directory("Empty/Trailers")],
            "Empty/Trailers": [try video("Empty/Trailers/Nobody's Teaser.mkv")]
        ]
        let changes = OSAllocatedUnfairLock(initialState: 0)
        var reporter = ShareScanReporter.noop
        reporter.scanChangedCatalog = { _ in changes.withLock { $0 += 1 } }
        func scan(deep: Bool) async -> Int {
            changes.withLock { $0 = 0 }
            let outcome = await ShareScanner(store: store, reporter: reporter, concurrency: 1, makeLister: {
                ShareScanner.ScanLister(list: { tree[$0] ?? [] }, close: {})
            }).scan(deep: deep)
            XCTAssertEqual(outcome, .completedClean)
            return changes.withLock { $0 }
        }
        let first = await scan(deep: true)
        XCTAssertEqual(first, 1)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM extras;"), 0, "A trailer for nothing isn't kept")
        let second = await scan(deep: false)
        XCTAssertEqual(second, 0, "The unused trailer must not count as a change every time")
    }

    func testFailedWriteIsTriedAgain() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        let tree: [String: [RemoteFileEntry]] = [
            "": [try directory("Movies")],
            "Movies": [try video("Movies/Loose (2001).mkv"), try video("Movies/poster.jpg")]
        ]
        _ = await store.movies(offset: 0, limit: 1)
        for table in ["assets", "local_artwork_files"] {
            try fixture.execute("""
            CREATE TRIGGER blocked BEFORE INSERT ON \(table) BEGIN SELECT RAISE(ABORT, 'blocked'); END;
            """)
            let blocked = await scanner(store, tree: tree).scan()
            XCTAssertEqual(blocked, .completedPartial)
            try fixture.execute("DROP TRIGGER blocked;")
            let retried = await scanner(store, tree: tree).scan(deep: false)
            XCTAssertEqual(retried, .completedClean)
            XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM \(table);"), 1)
            try fixture.execute("DELETE FROM assets; DELETE FROM local_artwork_files;")
        }
    }

    func testUnreadableFolderDoesNotKeepTheLibraryFromFinishing() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        var tree = try cancellationTree()
        _ = await scanner(store, tree: tree).scan()
        tree["A/Kept"] = []

        let first = await scanner(store, tree: tree, denied: ["B"]).scan()
        XCTAssertEqual(first, .completedClean)
        XCTAssertEqual(try fixture.text("SELECT group_concat(title) FROM assets;"), "Pending",
                       "The removed movie goes; the one in the unreadable folder stays")
        let deepScan = await store.meta("last_deep_scan_at")
        XCTAssertNotNil(deepScan)

        let recorder = ListingRecorder()
        let second = await scanner(store, tree: tree, recorder: recorder, denied: ["B"]).scan(deep: false)
        XCTAssertEqual(second, .completedClean)
        let paths = await recorder.paths
        XCTAssertEqual(Set(paths), ["", "A", "B"], "Only the folders above a leaf, and the unreadable one, are listed")
        XCTAssertEqual(try fixture.text("SELECT group_concat(title) FROM assets;"), "Pending")

        tree["B/Pending"] = [try video("B/Pending/Readable (2003).mkv")]
        let third = await scanner(store, tree: tree).scan(deep: true)
        XCTAssertEqual(third, .completedClean)
        XCTAssertEqual(try fixture.text("SELECT group_concat(title) FROM assets;"), "Readable")
    }

    func testUnreadableShareStillReportsAnIncompleteScan() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        let tree = try cancellationTree()
        _ = await scanner(store, tree: tree).scan()
        let outcome = await scanner(store, tree: tree, denied: [""]).scan()
        XCTAssertEqual(outcome, .completedPartial)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), 2)
    }

    func testCancelledUnchangedListingIsVisitedAgain() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        var tree = try cancellationTree()
        tree["A"]?.append(try video("A/Loose (2002).mkv"))
        _ = await scanner(store, tree: tree).scan()
        let gate = MetadataAsyncTestGate()
        let interrupted = scanner(store, tree: tree, gate: gate)
        let task = Task { await interrupted.scan(deep: false) }
        await gate.waitUntilEntered()
        task.cancel()
        gate.open()
        _ = await task.value
        let outcome = await scanner(store, tree: tree).scan(deep: false)
        XCTAssertEqual(outcome, .completedClean)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), 3)
    }

    private func cancellationTree() throws -> [String: [RemoteFileEntry]] {
        [
            "": [try directory("A"), try directory("B")],
            "A": [try directory("A/Kept")],
            "A/Kept": [try video("A/Kept/Kept (2000).mkv")],
            "B": [try directory("B/Pending")],
            "B/Pending": [try video("B/Pending/Pending (2001).mkv")]
        ]
    }

    func testCancellationDoesNotLoseUnflushedSkippedDirectories() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        var tree = try cancellationTree()
        _ = await scanner(store, tree: tree).scan()
        tree["B"] = [try directory("B/Pending", timestamp: 200)]
        let gate = MetadataAsyncTestGate()
        let interrupted = scanner(store, tree: tree, gate: gate)
        PerformanceDiagnostics.shared.start()
        defer { PerformanceDiagnostics.shared.stop() }
        let task = Task { await interrupted.scan(deep: false) }
        await gate.waitUntilEntered()
        task.cancel()
        gate.open()
        _ = await task.value
        let snapshot = try XCTUnwrap(PerformanceDiagnostics.shared.snapshot())
        let diagnostic = try XCTUnwrap((snapshot.recent + snapshot.slow).first { $0.operation == .shareScan })
        XCTAssertEqual(diagnostic.outcome, .cancelled)
        XCTAssertTrue(PerformanceDiagnostics.shared.snapshot()?.active.isEmpty == true)

        let outcome = await scanner(store, tree: tree).scan(deep: false)
        XCTAssertEqual(outcome, .completedClean)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), 2,
                       "a skipped folder must be stamped before saving a cancellation checkpoint")
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM playable_inventory;"), 2)
    }

    func testCancellationAfterListingFailureCannotResumeAsCleanAndPruneMissingSubtree() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        var tree = try cancellationTree()
        _ = await scanner(store, tree: tree).scan()
        tree["B"] = [try directory("B/Pending", timestamp: 200)]
        let gate = MetadataAsyncTestGate()
        let interrupted = scanner(store, tree: tree, failures: ["A"], gate: gate)
        let task = Task { await interrupted.scan(deep: false) }
        await gate.waitUntilEntered()
        task.cancel()
        gate.open()
        _ = await task.value

        let recorder = ListingRecorder()
        let outcome = await scanner(store, tree: tree, recorder: recorder).scan(deep: false)
        let paths = await recorder.paths
        XCTAssertEqual(outcome, .completedClean)
        XCTAssertTrue(paths.contains("A"), "a failed subtree cannot disappear from resume coverage")
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), 2)
    }

    func testInventoryFailureRollsBackMovieAndAllowsRetry() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        let tree = ["": [try video("Movie (2000).mkv"), try video("sample.mkv")]]
        _ = await store.movieCount()
        try fixture.execute("""
        CREATE TRIGGER blocked BEFORE INSERT ON playable_inventory BEGIN SELECT RAISE(ABORT, 'blocked'); END;
        """)
        let blocked = await scanner(store, tree: tree).scan()
        XCTAssertEqual(blocked, .completedPartial)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), 0)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM dir_state;"), 0)
        try fixture.execute("DROP TRIGGER blocked;")
        let retried = await scanner(store, tree: tree).scan(deep: false)
        XCTAssertEqual(retried, .completedClean)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), 1)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM playable_inventory;"), 2)
    }

    func testFailedSkipStampCannotPrunePlayableInventoryOrClaimCompletion() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        let tree: [String: [RemoteFileEntry]] = [
            "": [try directory("Movies")],
            "Movies": [try video("Movies/Kept (2000).mkv")]
        ]
        _ = await scanner(store, tree: tree).scan()
        try fixture.execute("""
        CREATE TRIGGER fail_skip BEFORE UPDATE ON playable_inventory BEGIN
          SELECT RAISE(FAIL, 'injected stamp failure');
        END;
        """)
        let outcome = await scanner(store, tree: tree).scan(deep: false)
        XCTAssertEqual(outcome, .completedPartial)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), 1)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM playable_inventory;"), 1)
        let completion = await store.meta(ShareCatalogStore.completedDirectoryStateScanKey)
        XCTAssertEqual(completion, "")
    }

    func testFailedDeepPassStaysDueButHonorsNormalRetryCooldown() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        let tree = try cancellationTree()
        _ = await scanner(store, tree: tree).scan()
        await store.setMeta("last_deep_scan_at", "1")
        await store.setMeta("last_full_scan_at", "1")
        let failing = scanner(store, tree: tree, failures: ["A"])
        let outcome = await failing.scanIfStale()
        XCTAssertEqual(outcome, .completedPartial)
        let deepStamp = await store.meta("last_deep_scan_at")
        XCTAssertEqual(deepStamp, "1", "an inaccessible subtree has not been re-verified")
        let immediateRetry = await failing.scanIfStale()
        XCTAssertEqual(immediateRetry, .freshNoOp, "failed shares must not spin without a cooldown")
        await store.setMeta("last_full_scan_at", "1")
        let recorder = ListingRecorder()
        let retry = await scanner(store, tree: tree, recorder: recorder).scanIfStale()
        let paths = await recorder.paths
        XCTAssertEqual(retry, .completedClean)
        XCTAssertTrue(paths.contains("A/Kept"))
    }

    func testDeepScanCannotReuseAnIncrementalCheckpoint() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        var tree = try cancellationTree()
        _ = await scanner(store, tree: tree).scan()
        tree["B"] = [try directory("B/Pending", timestamp: 200)]
        let gate = MetadataAsyncTestGate()
        let interrupted = scanner(store, tree: tree, gate: gate)
        let task = Task { await interrupted.scan(deep: false) }
        await gate.waitUntilEntered()
        task.cancel()
        gate.open()
        _ = await task.value
        let checkpoint = await store.meta("resume_checkpoint")
        XCTAssertFalse(checkpoint?.isEmpty ?? true)

        tree["A/Kept"] = [try video("A/Kept/New (2002).mkv")]
        let recorder = ListingRecorder()
        let outcome = await scanner(store, tree: tree, recorder: recorder).scan(deep: true)
        let paths = await recorder.paths
        XCTAssertEqual(outcome, .completedClean)
        XCTAssertTrue(paths.contains("A/Kept"))
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets WHERE year=2002;"), 1)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets WHERE year=2000;"), 0)
    }

    func testResumedScanFinalizesItemsDiscoveredBeforeInterruption() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        var tree = try cancellationTree()
        _ = await scanner(store, tree: tree).scan()
        tree["A", default: []].append(try video("A/New (2002).mkv"))
        tree["B"] = [try directory("B/Pending", timestamp: 200)]
        let gate = MetadataAsyncTestGate()
        let interrupted = scanner(store, tree: tree, gate: gate)
        let task = Task { await interrupted.scan(deep: false) }
        await gate.waitUntilEntered()
        task.cancel()
        gate.open()
        _ = await task.value
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), 3)
        let outcome = await scanner(store, tree: tree).scan(deep: false)
        XCTAssertEqual(outcome, .completedClean)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets WHERE movie_group_key IS NULL;"), 0,
                       "resume-time row counts already include new files, but they still need reconciliation")
    }

    func testRestartWithoutCheckpointReconcilesInterruptedDiscoveries() async throws {
        let fixture = ShareCatalogSQLiteFixture()
        defer { fixture.cleanup() }
        let store = fixture.makeStore()
        var tree = try cancellationTree()
        _ = await scanner(store, tree: tree).scan()
        tree["A", default: []].append(try video("A/New (2002).mkv"))
        let gate = MetadataAsyncTestGate()
        let interrupted = scanner(store, tree: tree, gate: gate)
        let task = Task { await interrupted.scan(deep: false) }
        await gate.waitUntilEntered()
        task.cancel()
        gate.open()
        _ = await task.value
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), 3)
        await store.setMeta("resume_checkpoint", "")

        let outcome = await scanner(store, tree: tree).scan(deep: false)

        XCTAssertEqual(outcome, .completedClean)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), 3)
        XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets WHERE movie_group_key IS NULL;"), 0,
                       "unchanged counts do not prove an interrupted pass finished reconciliation")
    }

    func testMissingOrFutureDirectoryTimesNeverHideNewMedia() async throws {
        for timestamp in [nil, Date().addingTimeInterval(600)] as [Date?] {
            let fixture = ShareCatalogSQLiteFixture()
            defer { fixture.cleanup() }
            let store = fixture.makeStore()
            var tree: [String: [RemoteFileEntry]] = [
                "": [try RemoteFileEntry(relativePath: "Movies", kind: .directory, modifiedAt: timestamp)],
                "Movies": [try video("Movies/Old (2000).mkv")]
            ]
            _ = await scanner(store, tree: tree).scan()
            tree["Movies", default: []].append(try video("Movies/New (2001).mkv"))
            let outcome = await scanner(store, tree: tree).scan(deep: false)
            XCTAssertEqual(outcome, .completedClean)
            XCTAssertEqual(try fixture.integer("SELECT COUNT(*) FROM assets;"), 2)
        }
    }
}
