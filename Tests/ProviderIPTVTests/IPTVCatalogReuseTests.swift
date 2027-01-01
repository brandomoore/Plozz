import CoreModels
import Foundation
import SQLite3
import XCTest
@testable import ProviderIPTV

final class IPTVCatalogReuseTests: XCTestCase {
    func testCancellationInterruptsSQLiteWorkWithoutInterruptingSubsequentCleanup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        try await Task.detached {
            let catalog = try IPTVCatalog(url: root.appendingPathComponent("catalog.sqlite"), key: Data(repeating: 3, count: 32))
            withUnsafeCurrentTask { $0?.cancel() }
            XCTAssertThrowsError(try catalog.execute("""
                WITH RECURSIVE numbers(n) AS (
                    VALUES(0) UNION ALL SELECT n + 1 FROM numbers WHERE n < 100000
                ) SELECT sum(n) FROM numbers
                """, cancellable: true)) { XCTAssertTrue($0 is CancellationError) }
            try catalog.execute("CREATE TABLE cleanup (value INTEGER)")
            try catalog.execute("INSERT INTO cleanup VALUES(1)")
            try catalog.execute("DROP TABLE cleanup")
        }.value
    }

    func testWriteFailuresRestoreRowsIndexesAndFreshnessAndRetainOnlyTheSQLiteCode() throws {
        for diskFull in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            addTeardownBlock { try FileManager.default.removeItem(at: root) }
            let catalog = try IPTVCatalog(url: root.appendingPathComponent("catalog.sqlite"), key: Data(repeating: 3, count: 32))
            try catalog.insert(IPTVRecord(item: MediaItem(id: "old", title: "Original", kind: .movie, libraryID: "movies")))
            try catalog.setState("playlist", "old")
            try catalog.beginImport()
            defer { catalog.discardImport() }
            for index in 0..<1_005 {
                try catalog.insert(IPTVRecord(
                    item: MediaItem(id: "movie:\(index)", title: "Movie \(index)", kind: .movie, libraryID: "movies")
                ), into: .incoming)
            }
            if diskFull {
                try catalog.execute("PRAGMA main.max_page_count=20")
            } else {
                try catalog.execute("""
                    CREATE TRIGGER fail_import BEFORE INSERT ON entries WHEN NEW.id = 'movie:900'
                    BEGIN SELECT RAISE(ABORT, 'Private provider value'); END
                    """)
            }
            XCTAssertThrowsError(try catalog.commitImport(library: nil, scope: "playlist")) { error in
                guard case IPTVError.database(let code) = error else {
                    return XCTFail("Expected a typed SQLite failure.")
                }
                XCTAssertEqual(code, diskFull ? SQLITE_FULL : SQLITE_CONSTRAINT | (7 << 8))
                XCTAssertEqual((error as? IPTVError)?.setupFailure.sqliteCode, Int(code))
                XCTAssertFalse(error.localizedDescription.contains("Private provider value"))
                XCTAssertEqual(
                    error.localizedDescription,
                    diskFull
                        ? String(localized: "The IPTV catalogue could not be saved. Check the available device storage.")
                        : String(localized: "The IPTV catalogue could not be saved. Please try again.")
                )
            }
            XCTAssertEqual(try catalog.record("old").item.title, "Original")
            XCTAssertEqual(try catalog.state("playlist"), "old")
            XCTAssertEqual(try catalog.count(where: "1 = 1"), 1)
            for name in [
                "catalogue_browse", "catalogue_parent", "catalogue_recent", "catalogue_name",
                "catalogue_year", "catalogue_added", "catalogue_live"
            ] {
                try catalog.execute("SELECT id FROM entries INDEXED BY \(name)")
            }
            if diskFull { try catalog.execute("PRAGMA main.max_page_count=1000000") }
            else { try catalog.execute("DROP TRIGGER fail_import") }
            try catalog.commitImport(library: nil, scope: "playlist")
            XCTAssertEqual(try catalog.count(where: "1 = 1"), 1_005)
        }
    }

    func testRepeatedImportsPreserveFirstParentAndClearPriorBindings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = Data(repeating: 3, count: 32)
        let url = root.appendingPathComponent("catalog.sqlite")
        do {
            let catalog = try IPTVCatalog(url: url, key: key)
            for generation in 0..<3 {
                try catalog.beginImport()
                let original = IPTVRecord(
                    item: MediaItem(id: "series:one", title: "Original \(generation)", kind: .series, libraryID: "series"),
                    streamURL: URL(string: "https://provider.test/first")
                )
                var duplicate = original
                duplicate.item.title = "Ignored"
                try catalog.insert(original, overwrite: false, into: .incoming)
                for _ in 0..<20 { try catalog.insert(duplicate, overwrite: false, into: .incoming) }
                try catalog.insert(IPTVRecord(
                    item: MediaItem(id: "live:one", title: "Old", kind: .video, libraryID: "live"),
                    parentID: "old-parent", streamURL: URL(string: "https://provider.test/old"), isLive: true
                ), into: .incoming)
                try catalog.insert(IPTVRecord(
                    item: MediaItem(id: "live:one", title: "New", kind: .video, libraryID: "live"), isLive: true
                ), into: .incoming)
                try catalog.commitImport(library: nil, scope: "playlist")
                catalog.discardImport()
                XCTAssertEqual(try catalog.count(where: "1 = 1"), 2)
                XCTAssertEqual(try catalog.record("series:one").item.title, "Original \(generation)")
                let live = try catalog.record("live:one")
                XCTAssertEqual(live.item.title, "New")
                XCTAssertNil(live.parentID)
                XCTAssertNil(live.streamURL)
            }
        }
        let reopened = try IPTVCatalog(url: url, key: key)
        XCTAssertEqual(try reopened.count(where: "1 = 1"), 2)
        XCTAssertEqual(try reopened.record("series:one").item.title, "Original 2")
    }
}

final class IPTVCatalogDetailsRetentionTests: XCTestCase {
    func testRefreshKeepsRowsWithUnchangedStampsAndDropsChangedOnes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let catalog = try IPTVCatalog(url: root.appendingPathComponent("catalog.sqlite"), key: Data(repeating: 3, count: 32))
        func series(_ id: String, stamp: String, title: String) -> IPTVRecord {
            var record = IPTVRecord(item: MediaItem(id: id, title: title, kind: .series, libraryID: "series"))
            record.listingStamp = stamp
            return record
        }
        func children(of seriesID: String) -> [IPTVRecord] {
            let season = IPTVRecord(item: MediaItem(id: "season:\(seriesID):1", title: "S1", kind: .season, libraryID: "series"), parentID: seriesID)
            let episode = IPTVRecord(item: MediaItem(id: "episode:\(seriesID):1", title: "E1", kind: .episode, libraryID: "series"),
                                     parentID: season.item.id)
            return [season, episode]
        }
        try catalog.beginImport()
        try catalog.insert(series("series:1", stamp: "a", title: "One"), into: .incoming)
        try catalog.insert(series("series:2", stamp: "a", title: "Two"), into: .incoming)
        try catalog.commitImport(library: "series", scope: "series")
        catalog.discardImport()
        for id in ["series:1", "series:2"] {
            for record in children(of: id) { try catalog.insert(record) }
            try catalog.markDetailsFetched(id, library: "series", stamp: "a")
        }

        try catalog.beginImport()
        try catalog.insert(series("series:1", stamp: "a", title: "One"), into: .incoming)
        try catalog.insert(series("series:2", stamp: "b", title: "Two changed"), into: .incoming)
        for id in ["series:1", "series:2"] where try catalog.detailsStamp(id) == (id == "series:1" ? "a" : "b") {
            try catalog.keepForImport(id)
        }
        try catalog.commitImport(library: "series", scope: "series", listingFingerprint: "2:x")
        catalog.discardImport()

        XCTAssertEqual(try catalog.state("series-listing"), "2:x")
        XCTAssertTrue(try catalog.detailsFetched("series:1"))
        XCTAssertFalse(try catalog.detailsFetched("series:2"))
        XCTAssertEqual(try catalog.count(where: "id = 'episode:series:1:1'"), 1)
        XCTAssertEqual(try catalog.count(where: "id = 'episode:series:2:1'"), 0)
        XCTAssertEqual(try catalog.count(where: "id = 'season:series:2:1'"), 0)
        XCTAssertEqual(try catalog.record("series:2").item.title, "Two changed")
    }
}

/// Triggers log every row an import inserts or deletes.
final class IPTVCatalogUnchangedRowTests: XCTestCase {
    private var url: URL!
    private var catalog: IPTVCatalog!

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        url = root.appendingPathComponent("catalog.sqlite")
        catalog = try IPTVCatalog(url: url, key: Data(repeating: 3, count: 32))
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
    }

    override func tearDown() {
        catalog = nil
        super.tearDown()
    }

    private func movie(_ id: Int, title: String? = nil) -> IPTVRecord {
        var record = IPTVRecord(item: MediaItem(
            id: "movie:\(id)", title: title ?? "Movie \(id)", kind: .movie, libraryID: "movies"
        ))
        record.item.providerIDs = ["tmdb": "\(id)", "imdb": "tt\(id)", "tvdb": "\(id)"]
        record.headers = ["User-Agent": "Fixture", "Referer": "https://provider.test", "Accept": "*/*"]
        return record
    }

    private func refresh(_ records: [IPTVRecord]) throws {
        try catalog.beginImport()
        for record in records { try catalog.stage(record) }
        try catalog.commitImport(library: "movies", scope: "movies")
        catalog.discardImport()
    }

    private func logWrites() throws {
        try catalog.execute("CREATE TABLE write_log(change TEXT)")
        for (change, row) in [("INSERT", "NEW"), ("DELETE", "OLD"), ("UPDATE", "NEW")] {
            try catalog.execute("""
                CREATE TRIGGER log_\(change) AFTER \(change) ON entries
                BEGIN INSERT INTO write_log VALUES('\(change) ' || \(row).id); END
                """)
        }
    }

    private func takeWrites() throws -> [String] {
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(catalog.db, "SELECT change FROM write_log ORDER BY change", -1, &statement, nil), SQLITE_OK)
        var result: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW { result.append(String(cString: sqlite3_column_text(statement, 0))) }
        sqlite3_finalize(statement)
        try catalog.execute("DELETE FROM write_log")
        return result
    }

    func testRefreshRewritesOnlyChangedRows() throws {
        try refresh((0..<100).map { movie($0) })
        try logWrites()
        try refresh((0..<100).map { movie($0) })
        XCTAssertEqual(try takeWrites(), [], "An unchanged listing rewrites no row.")

        // One entry changed, one disappeared, one is new.
        try refresh((0..<99).map { movie($0, title: $0 == 7 ? "Renamed" : nil) } + [movie(100)])
        XCTAssertEqual(try takeWrites(), ["DELETE movie:7", "DELETE movie:99", "INSERT movie:100", "INSERT movie:7"])
        XCTAssertEqual(try catalog.record("movie:7").item.title, "Renamed")
        XCTAssertEqual(try catalog.count(where: "1 = 1"), 100)
    }

    func testPlaylistReplacementRewritesOnlyChangedRows() throws {
        func replace(_ records: [IPTVRecord]) throws {
            try catalog.beginImport()
            for record in records { try catalog.insert(record, into: .incoming) }
            try catalog.commitImport(library: nil, scope: "playlist")
            catalog.discardImport()
        }
        try replace((0..<100).map { movie($0) })
        try logWrites()
        try replace((1..<100).map { movie($0, title: $0 == 7 ? "Renamed" : nil) })
        XCTAssertEqual(try takeWrites(), ["DELETE movie:0", "DELETE movie:7", "INSERT movie:7"])
        // A mostly different playlist takes the path that rebuilds the indexes.
        try replace((50..<400).map { movie($0) })
        XCTAssertEqual(try catalog.count(where: "1 = 1"), 350)
        try catalog.execute("SELECT id FROM entries INDEXED BY catalogue_browse")
        XCTAssertEqual(try catalog.record("movie:399").item.title, "Movie 399")
    }

    func testRowWithDetailsButNoMarkerReturnsToItsListing() throws {
        try refresh((0..<20).map { movie($0) })
        try catalog.insert(movie(3, title: "With details"))
        try refresh((0..<20).map { movie($0) })
        XCTAssertEqual(try catalog.record("movie:3").item.title, "Movie 3")
    }

    func testLastOfRepeatedEntriesWins() throws {
        try refresh((0..<20).map { movie($0) })
        try refresh((0..<20).map { movie($0) } + [movie(3, title: "Second")])
        XCTAssertEqual(try catalog.record("movie:3").item.title, "Second")
        try refresh((0..<20).map { movie($0) } + [movie(4, title: "First"), movie(4)])
        XCTAssertEqual(try catalog.record("movie:3").item.title, "Movie 3")
        XCTAssertEqual(try catalog.record("movie:4").item.title, "Movie 4")
        XCTAssertEqual(try catalog.count(where: "1 = 1"), 20)
    }

    func testRestartedImportForgetsStagedEntries() throws {
        try refresh((0..<20).map { movie($0) })
        try catalog.beginImport()
        for id in 0..<20 { try catalog.stage(movie(id)) }
        try catalog.restartImport()
        for id in 0..<5 { try catalog.stage(movie(id)) }
        try catalog.commitImport(library: "movies", scope: "movies")
        catalog.discardImport()
        XCTAssertEqual(try catalog.count(where: "1 = 1"), 5)
    }
}

extension IPTVCatalog {
    /// Bytes this connection wrote since the last call, staging tables and journal included. Copying the
    /// journal back into the database is not counted; it adds at most the same amount again.
    func takeBytesWritten() throws -> Int {
        var pages: Int32 = 0, highest: Int32 = 0
        XCTAssertEqual(sqlite3_db_status(db, SQLITE_DBSTATUS_CACHE_WRITE, &pages, &highest, 1), SQLITE_OK)
        return Int(pages) * 4_096
    }
}

/// Flash wears out by bytes written, so refreshes have a budget relative to the size of the catalogue.
/// A failure here means an import went back to rewriting data that did not change.
final class IPTVCatalogWriteBudgetTests: XCTestCase {
    private static let count = 4_000

    private func movie(_ id: Int, revision: Int = 0) -> IPTVRecord {
        // Scattered titles, as on a real panel: neighbouring rows are far apart in every index.
        let scattered = String(UInt64(id) &* 0x9E37_79B9_7F4A_7C15, radix: 36)
        var record = IPTVRecord(item: MediaItem(
            id: "movie:\(scattered)", title: "\(scattered) \(revision)", kind: .movie,
            overview: String(repeating: scattered, count: 60), libraryID: "movies"
        ))
        record.listingStamp = "\(revision)"
        return record
    }

    func testRefreshesStayWithinTheirWriteBudget() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("catalog.sqlite")
        let catalog = try IPTVCatalog(url: url, key: Data(repeating: 3, count: 32))
        // Far smaller than the catalogue, as the real cache is against a large panel.
        try catalog.execute("PRAGMA cache_size=-256")
        catalog.importCacheKilobytes = 256
        func refresh(_ record: (Int) -> IPTVRecord) throws -> Int {
            _ = try catalog.takeBytesWritten()
            try catalog.beginImport()
            for id in 0..<Self.count { try catalog.stage(record(id)) }
            try catalog.commitImport(library: "movies", scope: "movies")
            catalog.discardImport()
            return try catalog.takeBytesWritten()
        }
        _ = try refresh { movie($0) }
        catalog.reclaimJournal()
        let size = try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize)

        let unchanged = try refresh { movie($0) }
        let few = try refresh { movie($0, revision: $0 % 100 == 0 ? 1 : 0) }
        let all = try refresh { movie($0, revision: 2) }
        print("IPTV_WRITE_BUDGET size=\(size) unchanged=\(unchanged) few=\(few) all=\(all)")
        XCTAssertLessThan(unchanged, size / 10, "An unchanged listing rewrites almost nothing.")
        XCTAssertLessThan(few, size / 2, "One percent changed costs a fraction of the catalogue.")
        XCTAssertLessThan(all, size * 5, "A full replacement rebuilds the indexes once.")
        XCTAssertGreaterThan(all, size / 2, "The meter sees a full replacement.")
    }

    /// Details arrive one title at a time, for every title without a listed id: tens of thousands on a large panel.
    func testStoringDetailsLeavesTheIndexesAlone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let catalog = try IPTVCatalog(url: root.appendingPathComponent("catalog.sqlite"), key: Data(repeating: 3, count: 32))
        try catalog.beginImport()
        for id in 0..<Self.count { try catalog.stage(movie(id)) }
        try catalog.commitImport(library: "movies", scope: "movies")
        catalog.discardImport()
        func perTitle(_ change: (inout IPTVRecord) -> Void) throws -> Int {
            _ = try catalog.takeBytesWritten()
            for id in 0..<400 {
                var record = movie(id * 7)
                change(&record)
                try catalog.insert(record)
            }
            return try catalog.takeBytesWritten() / 400
        }
        let details = try perTitle { $0.item.overview = String(repeating: "d", count: 900) }
        let renamed = try perTitle { $0.item.title = "Renamed " + $0.item.title }
        print("IPTV_DETAILS_BUDGET details=\(details) renamed=\(renamed)")
        XCTAssertLessThan(details, renamed / 2, "Details are stored in the title's own row.")
        XCTAssertEqual(try catalog.record(movie(7).item.id).item.title, "Renamed " + movie(7).item.title)
        XCTAssertEqual(try catalog.count(where: "library = ?", values: ["movies"]), Self.count)
    }
}
