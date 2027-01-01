import CoreModels
import CryptoKit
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

final class IPTVCatalogUnchangedRowTests: XCTestCase {
    private let key = Data(repeating: 3, count: 32)
    private var url: URL!
    private var catalog: IPTVCatalog!

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        url = root.appendingPathComponent("catalog.sqlite")
        catalog = try IPTVCatalog(url: url, key: key)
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

    private func refresh(_ records: [IPTVRecord], library: String? = "movies") throws {
        try catalog.beginImport()
        defer { catalog.discardImport() }
        for record in records { try catalog.insert(record, into: .incoming) }
        try catalog.commitImport(library: library, scope: library ?? "playlist")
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
        for library in ["movies", nil] {
            try refresh((0..<100).map { movie($0) }, library: library)
            if library != nil { try logWrites() } else { _ = try takeWrites() }
            try refresh((0..<100).map { movie($0) }, library: library)
            XCTAssertEqual(try takeWrites(), [], "An unchanged listing rewrites no row.")
            try refresh((0..<99).map { movie($0, title: $0 == 7 ? "Renamed" : nil) } + [movie(100)], library: library)
            XCTAssertEqual(try takeWrites(), ["DELETE movie:7", "DELETE movie:99", "INSERT movie:100", "INSERT movie:7"])
            XCTAssertEqual(try catalog.record("movie:7").item.title, "Renamed")
            XCTAssertEqual(try catalog.count(where: "1 = 1"), 100)
        }
    }

    func testMostlyDifferentListingReplacesRowsAndKeepsEveryIndex() throws {
        try refresh((0..<100).map { movie($0) })
        try refresh((50..<400).map { movie($0) })
        XCTAssertEqual(try catalog.count(where: "1 = 1"), 350)
        for name in [
            "catalogue_browse", "catalogue_parent", "catalogue_recent", "catalogue_name",
            "catalogue_year", "catalogue_added", "catalogue_live"
        ] {
            try catalog.execute("SELECT id FROM entries INDEXED BY \(name)")
        }
        XCTAssertThrowsError(try catalog.record("movie:49"))
        XCTAssertEqual(try catalog.record("movie:399").item.title, "Movie 399")
    }

    func testRefreshRestoresListingRowsAndRemovesOnlyItsOwnLibrary() throws {
        try refresh((0..<20).map { movie($0) })
        try catalog.insert(IPTVRecord(item: .init(id: "live:1", title: "News", kind: .video, libraryID: "live"), isLive: true))
        try catalog.insert(movie(3, title: "With details"))
        try refresh((0..<20).map { movie($0) } + [movie(4, title: "First"), movie(4)])
        XCTAssertEqual(try catalog.record("movie:3").item.title, "Movie 3")
        XCTAssertEqual(try catalog.record("movie:4").item.title, "Movie 4")
        try refresh([])
        XCTAssertEqual(try catalog.count(where: "1 = 1"), 1)
        XCTAssertEqual(try catalog.record("live:1").item.title, "News")
    }

    func testRowsSavedByEarlierVersionsStayReadableAndAreNotDuplicated() throws {
        try refresh((0..<20).map { movie($0) })
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(catalog.db, "UPDATE entries SET payload = ? WHERE id = ?", -1, &statement, nil), SQLITE_OK)
        for id in 0..<20 {
            let sealed = try XCTUnwrap(AES.GCM.seal(JSONEncoder().encode(movie(id)), using: SymmetricKey(data: key)).combined)
            _ = sealed.withUnsafeBytes { sqlite3_bind_blob(statement, 1, $0.baseAddress, Int32($0.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            sqlite3_bind_text(statement, 2, "movie:\(id)", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
            sqlite3_reset(statement)
        }
        sqlite3_finalize(statement)
        XCTAssertEqual(try catalog.record("movie:7").item.providerIDs, movie(7).item.providerIDs)
        try refresh((0..<20).map { movie($0) })
        XCTAssertEqual(try catalog.count(where: "1 = 1"), 20)
        XCTAssertEqual(try catalog.record("movie:7").headers, movie(7).headers)
    }

    func testRefreshesStayWithinTheirWriteBudget() throws {
        func scattered(_ id: Int, revision: Int = 0) -> IPTVRecord {
            let name = String(UInt64(id) &* 0x9E37_79B9_7F4A_7C15, radix: 36)
            return IPTVRecord(item: MediaItem(
                id: "movie:\(name)", title: "\(name) \(revision)", kind: .movie,
                overview: String(repeating: name, count: 60), libraryID: "movies"
            ))
        }
        let count = 600
        try refresh((0..<count).map { scattered($0) })
        try catalog.execute("PRAGMA wal_autocheckpoint=0")
        func journalBytes(after records: [IPTVRecord]) throws -> Int {
            XCTAssertEqual(sqlite3_wal_checkpoint_v2(catalog.db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil), SQLITE_OK)
            try refresh(records)
            return try URL(fileURLWithPath: url.path + "-wal").resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        }
        let unchanged = try journalBytes(after: (0..<count).map { scattered($0) })
        let few = try journalBytes(after: (0..<count).map { scattered($0, revision: $0 % 100 == 0 ? 1 : 0) })
        let size = try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let all = try journalBytes(after: (0..<count).map { scattered($0, revision: 2) })
        print("IPTV_WRITE_BUDGET size=\(size) unchanged=\(unchanged) few=\(few) all=\(all)")
        XCTAssertGreaterThan(all, size / 2, "The journal measures a full replacement.")
        XCTAssertLessThan(unchanged, size / 10, "An unchanged listing rewrites almost nothing.")
        XCTAssertLessThan(few, size / 2, "One percent changed costs a fraction of the catalogue.")
    }
}
