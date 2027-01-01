import XCTest
@testable import ProviderShare
import CoreModels
import MediaTransportCore

final class ShareScannerTests: XCTestCase {
    private final class ReachabilityRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [Bool] = []
        func record(_ offline: Bool) { lock.withLock { events.append(offline) } }
        var values: [Bool] { lock.withLock { events } }
    }

    func testRootTransportFailuresReportOfflineButAuthenticationAndChildErrorsDoNot() async {
        let errors: [MediaTransportError] = [
            .timeout, .transport(code: Int(ECONNREFUSED)), .transport(code: NSURLErrorCannotConnectToHost),
            .authentication(reason: "test"), .permissionDenied, .cancelled, .protocolViolation(reason: "test")
        ]
        for error in errors {
            let recorder = ReachabilityRecorder()
            var reporter = ShareScanReporter.noop
            reporter.reachability = { _, offline in recorder.record(offline) }
            let store = ShareCatalogStore(accountKey: "reachability", directory: tempDir())
            let scanner = ShareScanner(store: store, shareID: "share", reporter: reporter, makeLister: {
                .init(list: { _ in throw error }, close: {})
            })
            await scanner.scan()
            let isOffline = error == .timeout
                || error == .transport(code: Int(ECONNREFUSED))
                || error == .transport(code: NSURLErrorCannotConnectToHost)
            XCTAssertEqual(recorder.values, isOffline ? [true] : [])
        }
        let recorder = ReachabilityRecorder()
        var reporter = ShareScanReporter.noop
        reporter.reachability = { _, offline in recorder.record(offline) }
        let store = ShareCatalogStore(accountKey: "reachable-root", directory: tempDir())
        let fake = FakeShare(standardTree())
        let scanner = ShareScanner(store: store, shareID: "share", reporter: reporter, makeLister: {
            .init(list: { path in
                if !path.isEmpty { throw MediaTransportError.timeout }
                return await fake.list(path)
            }, close: {})
        })
        await scanner.scan()
        XCTAssertEqual(recorder.values, [false])
    }

    private final class AsyncCloseGate: @unchecked Sendable {
        private let lock = NSLock()
        private var started = false
        private var opened = false
        private var startWaiters: [CheckedContinuation<Void, Never>] = []
        private var openWaiters: [CheckedContinuation<Void, Never>] = []

        func close() async {
            let startWaiters = lock.withLock {
                started = true
                let waiters = self.startWaiters
                self.startWaiters.removeAll()
                return waiters
            }
            startWaiters.forEach { $0.resume() }
            await withCheckedContinuation { continuation in
                let isOpen = lock.withLock {
                    guard !opened else { return true }
                    openWaiters.append(continuation)
                    return false
                }
                if isOpen {
                    continuation.resume()
                }
            }
        }

        func waitUntilStarted() async {
            await withCheckedContinuation { continuation in
                let hasStarted = lock.withLock {
                    guard !started else { return true }
                    startWaiters.append(continuation)
                    return false
                }
                if hasStarted {
                    continuation.resume()
                }
            }
        }

        func open() {
            let waiters = lock.withLock {
                opened = true
                let waiters = openWaiters
                openWaiters.removeAll()
                return waiters
            }
            waiters.forEach { $0.resume() }
        }
    }

    private final class CompletionFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        var isSet: Bool { lock.withLock { value } }

        func set() {
            lock.withLock { value = true }
        }
    }

    private final class BlockingListGate: @unchecked Sendable {
        private let lock = NSLock()
        private var started = false
        private var opened = false
        private var startWaiters: [CheckedContinuation<Void, Never>] = []
        private var openWaiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            let starts = lock.withLock {
                started = true
                let waiters = startWaiters
                startWaiters.removeAll()
                return waiters
            }
            starts.forEach { $0.resume() }
            await withCheckedContinuation { continuation in
                let shouldResume = lock.withLock {
                    guard !opened else { return true }
                    openWaiters.append(continuation)
                    return false
                }
                if shouldResume {
                    continuation.resume()
                }
            }
        }

        func waitUntilStarted() async {
            await withCheckedContinuation { continuation in
                let shouldResume = lock.withLock {
                    guard !started else { return true }
                    startWaiters.append(continuation)
                    return false
                }
                if shouldResume {
                    continuation.resume()
                }
            }
        }

        func open() {
            let waiters = lock.withLock {
                opened = true
                let waiters = openWaiters
                openWaiters.removeAll()
                return waiters
            }
            waiters.forEach { $0.resume() }
        }
    }

    private final class ShutdownCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        var count: Int { lock.withLock { value } }

        func increment() {
            lock.withLock { value += 1 }
        }
    }

    private final class BlockingListFileSystem: MediaTransportFileSystem, @unchecked Sendable {
        private let gate: BlockingListGate

        init(gate: BlockingListGate) {
            self.gate = gate
        }

        func validate() async throws {}

        func probe() async throws -> MediaTransportProbe {
            MediaTransportProbe(
                capabilities: try MediaTransportCapabilities(
                    supportsList: true,
                    supportsStat: true,
                    supportsBoundedWholeFileRead: false,
                    byteRangeBehavior: .unsupported,
                    maximumBoundedWholeFileReadBytes: nil,
                    consistency: .changeDetecting
                )
            )
        }

        func list(relativePath: String) async throws -> [RemoteFileEntry] {
            await gate.wait()
            return []
        }

        func stat(relativePath: String) async throws -> RemoteFileEntry {
            throw MediaTransportError.unsupportedCapability("stat")
        }

        func readSmallFile(relativePath: String, maximumBytes: Int) async throws -> Data {
            throw MediaTransportError.unsupportedCapability("bounded read")
        }

        func openSource(for locator: NetworkFileLocator) async throws -> MediaTransportSourceLease {
            throw MediaTransportError.unsupportedCapability("source")
        }
    }

    private final class BlockingListSession: MediaTransportSession, @unchecked Sendable {
        let key: MediaTransportSessionKey
        let fileSystem: any MediaTransportFileSystem
        private let gate: BlockingListGate
        private let shutdownCounter: ShutdownCounter

        init(
            key: MediaTransportSessionKey,
            gate: BlockingListGate,
            shutdownCounter: ShutdownCounter
        ) {
            self.key = key
            self.gate = gate
            self.shutdownCounter = shutdownCounter
            fileSystem = BlockingListFileSystem(gate: gate)
        }

        func shutdown() async {
            shutdownCounter.increment()
            gate.open()
        }
        func isHealthy() async -> Bool { true }
}

    private struct ImmediateTimeoutDeadline: MediaIODrainDeadline {
        func waitForDrain(
            of resource: any MediaIOScannerResource,
            timeout: Duration
        ) async -> Bool {
            false
        }
    }

    private actor FakeShare {
        private let tree: [String: [RemoteFileEntry]]
        private(set) var listedPaths: [String] = []
        init(_ tree: [String: [RemoteFileEntry]]) { self.tree = tree }
        func list(_ path: String) -> [RemoteFileEntry] {
            listedPaths.append(path)
            return tree[path] ?? []
        }
        var listCount: Int { listedPaths.count }
    }

    private func dir(_ name: String) -> RemoteFileEntry {
        try! RemoteFileEntry(relativePath: name, kind: .directory, modifiedAt: Date())
    }
    private func file(_ name: String) -> RemoteFileEntry {
        try! RemoteFileEntry(
            relativePath: name,
            kind: .file,
            size: 1_000,
            modifiedAt: Date()
        )
    }
    private func tempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("plozz-share-scan-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func standardTree() -> [String: [RemoteFileEntry]] {
        [
            "": [dir("Movies"), dir("TV Shows"), dir("Anime"), dir("Extras")],
            "Movies": [file("Inception (2010).mkv"), file("sample.mkv")],
            "TV Shows": [dir("Breaking Bad")],
            "TV Shows/Breaking Bad": [dir("Season 01")],
            "TV Shows/Breaking Bad/Season 01": [
                file("Breaking Bad - S01E01 - Pilot.mkv"),
                file("Breaking Bad - S01E02.mkv"),
            ],
            "Anime": [dir("Naruto")],
            "Anime/Naruto": [file("Naruto - S01E05.mkv")],
            "Extras": [file("blooper.mkv")],
        ]
    }

    private func makeScanner(
        store: ShareCatalogStore,
        fake: FakeShare,
        concurrency: Int = 4,
        pacer: ShareScanPacer = ShareScanPacer(),
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) -> ShareScanner {
        ShareScanner(
            store: store,
            concurrency: concurrency,
            pacer: pacer,
            libraryConfiguration: libraryConfiguration,
            makeLister: {
                ShareScanner.ScanLister(list: { await fake.list($0) }, close: {})
            }
        )
    }

    func testScanWaitsForEveryListerToClose() async {
        let store = ShareCatalogStore(accountKey: "close-drain", directory: tempDir())
        let closeGate = AsyncCloseGate()
        let completed = CompletionFlag()
        let scanner = ShareScanner(store: store, concurrency: 1, makeLister: {
            ShareScanner.ScanLister(
                list: { _ in [] },
                close: { await closeGate.close() }
            )
        })
        let scan = Task {
            await scanner.scan()
            completed.set()
        }

        await closeGate.waitUntilStarted()
        XCTAssertFalse(completed.isSet)
        closeGate.open()
        await scan.value
        XCTAssertTrue(completed.isSet)
    }

    func testConcurrentListerCloseWaitsForSameTeardown() async {
        let closeGate = AsyncCloseGate()
        let firstCompleted = CompletionFlag()
        let secondCompleted = CompletionFlag()
        let lister = ShareScanner.ScanLister(
            list: { _ in [] },
            close: { await closeGate.close() }
        )
        let first = Task {
            await lister.close()
            firstCompleted.set()
        }

        await closeGate.waitUntilStarted()
        let second = Task {
            await lister.close()
            secondCompleted.set()
        }
        await Task.yield()
        XCTAssertFalse(firstCompleted.isSet)
        XCTAssertFalse(secondCompleted.isSet)

        closeGate.open()
        await first.value
        await second.value
        XCTAssertTrue(firstCompleted.isSet)
        XCTAssertTrue(secondCompleted.isSet)
    }

    func testRetiredResourceCannotCloseReplacementScanInSameLifecycleRevision() async throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ShareCatalogStore(accountKey: "generation-close", directory: directory)
        let gate = BlockingListGate()
        let closes = ShutdownCounter()
        let scanner = ShareScanner(store: store, concurrency: 1) {
            ShareScanner.ScanLister(
                list: { _ in await gate.wait(); return [] },
                close: { closes.increment(); gate.open() }
            )
        }
        let retired = ShareScannerResource(
            scanner: scanner, store: store, lifecycleRevision: 0, scanGeneration: UUID()
        )
        let replacementGeneration = UUID()
        let replacement = Task { await scanner.scan(scanGeneration: replacementGeneration) }
        await gate.waitUntilStarted()

        await retired.cancel()
        try await retired.forceClose()
        XCTAssertEqual(closes.count, 0)
        let replacementStillOwnsStore = await store.setMeta(
            "replacement_probe", "1", scanGeneration: replacementGeneration
        )
        XCTAssertTrue(replacementStillOwnsStore)

        replacement.cancel()
        await scanner.forceCloseActiveListers(scanGeneration: replacementGeneration)
        _ = await replacement.value
        XCTAssertEqual(closes.count, 1)
    }

    func testScanBuildsIndexedLibraries() async {
        let store = ShareCatalogStore(accountKey: "a", directory: tempDir())
        let fake = FakeShare(standardTree())
        let scanner = makeScanner(store: store, fake: fake)
        await scanner.scan()

        let counts = await store.libraryCounts()
        XCTAssertEqual(counts.movies, 1, "Inception indexed; sample.mkv skipped")
        XCTAssertEqual(counts.tvSeries, 1)
        XCTAssertEqual(counts.animeSeries, 1)

        let movies = await store.movies(offset: 0, limit: 10)
        XCTAssertEqual(movies.map(\.title), ["Inception"])
        XCTAssertEqual(movies.first?.productionYear, 2010)
    }

    func testDatedNamesakesKeepSeparateSeriesEpisodesAndEnrichmentRequests() async throws {
        let store = ShareCatalogStore(accountKey: "namesakes", directory: tempDir())
        let shows = [("Dark Matter", 2015), ("Dark Matter", 2024), ("Scrubs", 2001), ("Scrubs", 2026)]
        var tree: [String: [RemoteFileEntry]] = ["": [dir("TV Shows")]]
        var oldAssets: [CatalogAsset] = []
        for (title, year) in shows {
            let folder = "\(title) (\(year))"
            tree["TV Shows", default: []].append(dir(folder))
            tree["TV Shows/\(folder)"] = [dir("Season 01")]
            let entry = file("\(title).S01E01.mkv")
            tree["TV Shows/\(folder)/Season 01"] = [entry]
            var old = ShareScanner.asset(relPath: "TV Shows/\(folder)/Season 01/\(entry.name)", entry: entry)
            old.seriesKey = ShareCatalogID.seriesKey(fromTitle: title)
            oldAssets.append(old)
        }
        await store.upsert(oldAssets, scanID: 1)
        let legacyID = ShareCatalogID.series("dark-matter")
        _ = await store.saveEnrichment(itemID: legacyID, .init(posterURL: URL(string: "https://art.test/old.jpg")), version: 18)
        await store.setMeta("parser_version", "18")
        await makeScanner(store: store, fake: FakeShare(tree)).scanIfStale()
        let series = await store.series(in: .tv, offset: 0, limit: 10)
        XCTAssertEqual(series.count, shows.count)
        for (title, year) in shows {
            let item = try XCTUnwrap(series.first { $0.title == title && $0.productionYear == year })
            XCTAssertNil(item.posterURL, "Neither new series should inherit the ambiguous old poster")
            let key = try XCTUnwrap(ShareCatalogID.seriesKey(forSeriesID: item.id))
            let episodes = await store.episodes(seriesKey: key, season: 1)
            XCTAssertEqual(episodes.map(\.id), [ShareCatalogID.file("TV Shows/\(title) (\(year))/Season 01/\(title).S01E01.mkv")])
            let pending = await store.pendingEnrichment(forItemID: item.id, version: ShareEnricher.version)
            XCTAssertEqual(pending?.year, year)
            _ = await store.saveEnrichment(itemID: item.id, .init(providerIDs: ["Tvdb": "123"], title: title),
                                           version: ShareEnricher.version)
        }
        let count = await store.seriesCount(in: .tv)
        XCTAssertEqual(count, shows.count)
    }

    func testNamesakeSplitDropsTheSurvivingUndatedMatchButKeepsAnUnrelatedSeries() async throws {
        let store = ShareCatalogStore(accountKey: "split-cache", directory: tempDir())
        let folders = ["Dark Matter", "Dark Matter (2024)", "Severance", "Scrubs"]
        var tree: [String: [RemoteFileEntry]] = ["": [dir("TV")], "TV": folders.map(dir)]
        for folder in folders {
            let title = folder == "Dark Matter (2024)" ? "Dark Matter" : folder
            let entry = file(folder == "Scrubs" ? "Scrubs.S09E01.2009.mkv" : "\(title) S01E01.mkv")
            let path = "TV/\(folder)"
            tree[path] = [entry]
            var old = ShareScanner.asset(relPath: "\(path)/\(entry.name)", entry: entry)
            old.seriesKey = ShareCatalogID.seriesKey(fromTitle: title)
            await store.upsert([old], scanID: 1)
        }
        let poster = try XCTUnwrap(URL(string: "https://art.test/v18.jpg"))
        let oldScrubs = await store.pendingEnrichment(forItemID: "series:scrubs", version: 18)
        XCTAssertNil(try XCTUnwrap(oldScrubs).year, "An episode air year is not a series premiere year")
        let backlog = await store.pendingEnrichment(version: 18, limit: 10)
        XCTAssertNil(try XCTUnwrap(backlog.first { $0.itemID == "series:scrubs" }).year)
        for title in ["Dark Matter", "Severance", "Scrubs"] {
            let id = ShareCatalogID.series(ShareCatalogID.seriesKey(fromTitle: title))
            _ = await store.saveEnrichment(itemID: id, .init(posterURL: poster), version: 18)
        }
        await store.setMeta("parser_version", "18")
        let scanner = makeScanner(store: store, fake: FakeShare(tree))
        let result = await scanner.scanIfStale()
        XCTAssertEqual(result, .completedClean)
        let pending = await store.pendingEnrichment(version: ShareEnricher.version, limit: 10)
        XCTAssertEqual(Set(pending.map(\.itemID)), ["series:dark-matter", "series:dark-matter@2024"])
        let scrubs = await store.item(id: "series:scrubs")
        XCTAssertEqual(scrubs?.posterURL, poster)
        let surviving = await store.item(id: "series:dark-matter")
        let unrelated = await store.item(id: "series:severance")
        XCTAssertNil(surviving?.posterURL)
        XCTAssertEqual(unrelated?.posterURL, poster)

        for item in pending {
            _ = await store.saveEnrichment(itemID: item.itemID, .init(overview: "Corrected"), version: ShareEnricher.version)
        }
        _ = await scanner.scan()
        let next = await store.pendingEnrichmentCount(version: ShareEnricher.version)
        XCTAssertEqual(next, 0)
    }

    func testFoldersTaggedWithDifferentIDsStaySeparateWhenALookupSharesAnotherID() async throws {
        let shows = [
            (folder: "One Piece (1999) {tmdb-37854}", ids: ["Tvdb": "81797"]),
            (folder: "One Piece (2023) {tmdb-111110}", ids: ["Tvdb": "81797"])
        ]
        for order in [[0, 1], [1, 0]] {
            let groups = try await seriesGroups(shows, enrichedIn: order)
            XCTAssertEqual(groups, [[0], [1]], "enriched in order \(order)")
        }
    }

    func testFoldersTaggedByDifferentProvidersMergeOnASharedID() async throws {
        let shows = [
            (folder: "One Piece {tmdb-37854}", ids: ["Tvdb": "81797"]),
            (folder: "One Piece {tvdb-81797}", ids: ["Tvdb": "81797", "Tmdb": "37854"])
        ]
        for order in [[0, 1], [1, 0]] {
            let groups = try await seriesGroups(shows, enrichedIn: order)
            XCTAssertEqual(groups, [[0, 1]], "enriched in order \(order)")
        }
    }

    func testSeasonScopedAnimeTagDoesNotKeepCopiesApart() async throws {
        let shows = [
            (folder: "One Piece {anilist-21}", ids: ["Tvdb": "81797"]),
            (folder: "One Piece", ids: ["Tvdb": "81797", "AniList": "22"])
        ]
        let groups = try await seriesGroups(shows, enrichedIn: [0, 1])
        XCTAssertEqual(groups, [[0, 1]])
    }

    func testThirdFolderJoinsOnlyTheNamesakeWhoseTagItMatches() async throws {
        for third in ["One Piece", "One Piece {tvdb-81797}"] {
            let shows = [
                (folder: "One Piece (1999) {tmdb-37854}", ids: ["Tvdb": "81797"]),
                (folder: "One Piece (2023) {tmdb-111110}", ids: ["Tvdb": "81797"]),
                (folder: third, ids: ["Tvdb": "81797", "Tmdb": "37854"])
            ]
            for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
                let groups = try await seriesGroups(shows, enrichedIn: order)
                XCTAssertEqual(groups, [[0, 2], [1]], "\(third) enriched in order \(order)")
            }
        }
    }

    func testUntaggedFolderStaysAloneWhenItFitsBothKnownNamesakes() async throws {
        let shows = [
            (folder: "One Piece (1999) {tmdb-37854}", ids: ["Tvdb": "81797"]),
            (folder: "One Piece (2023) {tmdb-111110}", ids: ["Tvdb": "81797"]),
            (folder: "One Piece", ids: ["Tvdb": "81797"])
        ]
        for order in [[0, 1, 2], [1, 0, 2], [0, 1, 2, 0], [0, 1, 2, 1]] {
            let groups = try await seriesGroups(shows, enrichedIn: order)
            XCTAssertEqual(groups, [[0], [1], [2]], "enriched in order \(order)")
        }
    }

    func testUntaggedCopiesStillMergeBesideConflictingNamesakes() async throws {
        let shows = [
            (folder: "One Piece (1999) {tmdb-37854}", ids: ["Tvdb": "81797"]),
            (folder: "One Piece (2023) {tmdb-111110}", ids: ["Tvdb": "81797"]),
            (folder: "One Piece", ids: ["Tvdb": "81797"]),
            (folder: "One Pieces", ids: ["Tvdb": "81797"])
        ]
        for order in [[0, 1, 2, 3], [1, 0, 3, 2], [0, 1, 2, 3, 0]] {
            let groups = try await seriesGroups(shows, enrichedIn: order)
            XCTAssertEqual(groups, [[0], [1], [2, 3]], "enriched in order \(order)")
        }
    }

    func testLookupSavesBesideFoldersWhoseNamesDifferOnlyInUnicodeForm() async throws {
        let store = ShareCatalogStore(accountKey: "unicode-forms", directory: tempDir())
        let title = "오징어게임오징어게임"
        let folders = [
            title.precomposedStringWithCanonicalMapping, title.decomposedStringWithCanonicalMapping,
            "\(title) {tmdb-93405}"
        ]
        let assets = folders.map { folder in
            let entry = file("\(folder.replacingOccurrences(of: " {tmdb-93405}", with: "")) S01E01.mkv")
            return ShareScanner.asset(relPath: "TV/\(folder)/\(entry.name)", entry: entry)
        }
        await store.upsert(assets, scanID: 1)
        for asset in assets {
            let saved = await store.saveEnrichment(
                itemID: ShareCatalogID.series(try XCTUnwrap(asset.seriesKey)),
                .init(providerIDs: ["Tvdb": "383275"], title: title), version: ShareEnricher.version
            )
            XCTAssertTrue(saved)
        }
    }

    /// Scans one-episode show folders, saves their lookups in the given order and rescans.
    /// Returns which folders share a series.
    private func seriesGroups(
        _ shows: [(folder: String, ids: [String: String])], enrichedIn order: [Int]
    ) async throws -> [[Int]] {
        let store = ShareCatalogStore(accountKey: "tagged-namesakes", directory: tempDir())
        var tree: [String: [RemoteFileEntry]] = ["": [dir("TV")], "TV": shows.map { dir($0.folder) }]
        for index in shows.indices { tree["TV/\(shows[index].folder)"] = [file("One Piece S01E0\(index + 1).mkv")] }
        let scanner = makeScanner(store: store, fake: FakeShare(tree))
        await scanner.scan()
        let scanned = try await seriesByFolder(shows.map(\.folder), in: store)
        XCTAssertEqual(Set(scanned).count, shows.count, "Every folder starts as its own series")
        for index in order {
            let saved = await store.saveEnrichment(
                itemID: scanned[index], .init(providerIDs: shows[index].ids, title: "One Piece"),
                version: ShareEnricher.version
            )
            XCTAssertTrue(saved)
        }
        await scanner.scan()
        let final = try await seriesByFolder(shows.map(\.folder), in: store)
        return Dictionary(grouping: final.indices, by: { final[$0] }).values.map { $0.sorted() }.sorted { $0[0] < $1[0] }
    }

    private func seriesByFolder(_ folders: [String], in store: ShareCatalogStore) async throws -> [String] {
        var owners: [String: String] = [:]
        for series in await store.series(in: .tv, offset: 0, limit: 10) {
            let key = try XCTUnwrap(ShareCatalogID.seriesKey(forSeriesID: series.id))
            for episode in await store.episodes(seriesKey: key, season: 1) { owners[episode.id] = series.id }
        }
        return try folders.indices.map { index in
            try XCTUnwrap(owners[ShareCatalogID.file("TV/\(folders[index])/One Piece S01E0\(index + 1).mkv")])
        }
    }

    func testBluRayFolderIsOneMovieAndStandaloneTransportStreamsRemainPlayable() async {
        let store = ShareCatalogStore(accountKey: "bdmv", directory: tempDir())
        let fake = FakeShare([
            "": [dir("Test Pattern (2026)"), file("Standalone (2025).m2ts")],
            "Test Pattern (2026)": [dir("bDmV")],
            "Test Pattern (2026)/bDmV": [file("INDEX.bdmv"), dir("PLAYLIST"), dir("STREAM")],
            "Test Pattern (2026)/bDmV/PLAYLIST": [file("00001.mpls")],
            "Test Pattern (2026)/bDmV/STREAM": [file("00001.m2ts"), file("00002.m2ts")]
        ])
        await makeScanner(store: store, fake: fake).scan()
        let movies = await store.movies(offset: 0, limit: 10)
        XCTAssertEqual(Set(movies.map(\.title)), ["Test Pattern", "Standalone"])
        let disc = movies.first { $0.title == "Test Pattern" }
        XCTAssertEqual(disc?.productionYear, 2026)
        if let disc {
            let detail = await store.item(id: disc.id)
            XCTAssertEqual(detail?.versions.map(\.id), ["Test Pattern (2026)/bDmV/INDEX.bdmv"])
        } else {
            XCTFail("The logical disc movie is missing")
        }
        let paths = await fake.listedPaths
        XCTAssertFalse(paths.contains("Test Pattern (2026)/bDmV/STREAM"))
    }

    func testFolderNamedBDMVWithoutDiscStructureDoesNotHideOrdinaryVideos() async {
        let store = ShareCatalogStore(accountKey: "not-bdmv", directory: tempDir())
        let fake = FakeShare([
            "": [dir("BDMV"), dir(".@__thumb")],
            ".@__thumb": [file("s800Home Movie (2026).m2ts")],
            "BDMV": [file("Home Movie (2026).m2ts")]
        ])
        await makeScanner(store: store, fake: fake).scan()
        let movies = await store.movies(offset: 0, limit: 10)
        XCTAssertEqual(movies.map(\.title), ["Home Movie"])
    }

    func testScanDiscoversNFOSidecarsWithoutReading() async {
        let store = ShareCatalogStore(accountKey: "nfo", directory: tempDir())
        var tree = standardTree()
        tree["Movies"]?.append(file("Inception (2010).nfo"))
        tree["TV Shows/Breaking Bad"]?.append(file("tvshow.nfo"))
        tree["TV Shows/Breaking Bad/Season 01"]?.append(file("Breaking Bad - S01E01 - Pilot.nfo"))
        let fake = FakeShare(tree)
        let scanner = makeScanner(store: store, fake: fake)
        await scanner.scan()

        let pending = await store.pendingLocalMetadataFiles(limit: 10)
        let kinds = Set(pending.map(\.kind.rawValue))
        XCTAssertTrue(kinds.contains(LocalSidecarKind.movieStem.rawValue), "Inception (2010).nfo should match the movie's exact stem")
        XCTAssertTrue(kinds.contains(LocalSidecarKind.series.rawValue), "tvshow.nfo should be discovered in the show folder")
        XCTAssertTrue(kinds.contains(LocalSidecarKind.episodeStem.rawValue), "the episode-stem nfo should be discovered")
    }

    func testUnsupportedNFONameIsIgnored() async {
        let store = ShareCatalogStore(accountKey: "nfo-ignore", directory: tempDir())
        var tree = standardTree()
        tree["Movies"]?.append(file("random-notes.nfo"))
        let fake = FakeShare(tree)
        let scanner = makeScanner(store: store, fake: fake)
        await scanner.scan()

        let pending = await store.pendingLocalMetadataFiles(limit: 10)
        XCTAssertFalse(pending.contains { $0.relPath == "Movies/random-notes.nfo" })
    }

    func testEpisodesGroupUnderSeriesInOrder() async {
        let store = ShareCatalogStore(accountKey: "a", directory: tempDir())
        let fake = FakeShare(standardTree())
        let scanner = makeScanner(store: store, fake: fake)
        await scanner.scan()

        let key = ShareCatalogID.seriesKey(fromTitle: "Breaking Bad")
        let seasons = await store.seasons(seriesKey: key)
        XCTAssertEqual(seasons.map(\.seasonNumber), [1])
        let eps = await store.episodes(seriesKey: key, season: 1)
        XCTAssertEqual(eps.map(\.episodeNumber), [1, 2])
    }

    func testAnimeFolderClassifiedAsAnime() async {
        let store = ShareCatalogStore(accountKey: "a", directory: tempDir())
        let fake = FakeShare(standardTree())
        let scanner = makeScanner(store: store, fake: fake)
        await scanner.scan()

        let anime = await store.series(in: .anime, offset: 0, limit: 10)
        XCTAssertEqual(anime.map(\.title), ["Naruto"])
        let tv = await store.series(in: .tv, offset: 0, limit: 10)
        XCTAssertFalse(tv.contains { $0.title == "Naruto" })
    }

    func testExplicitTVConfigurationOverridesAnimeFolderHeuristic() async {
        let store = ShareCatalogStore(accountKey: "configured-tv-anime-folder", directory: tempDir())
        let scanner = makeScanner(
            store: store,
            fake: FakeShare(standardTree()),
            libraryConfiguration: MediaShareLibraryConfiguration(
                name: "TV Shows",
                contentType: .tvShows,
                isAnime: false
            )
        )

        await scanner.scan()

        let tv = await store.series(in: .tv, offset: 0, limit: 100)
        let anime = await store.series(in: .anime, offset: 0, limit: 100)
        XCTAssertTrue(tv.contains { $0.title == "Naruto" })
        XCTAssertTrue(anime.isEmpty)
    }

    func testConfiguredAnimeRootKeepsContextAfterPathBecomesRelative() async {
        let store = ShareCatalogStore(accountKey: "configured-anime", directory: tempDir())
        let tree: [String: [RemoteFileEntry]] = [
            "": [dir("Sword Art Online II")],
            "Sword Art Online II": [file("Sword Art Online II - 18.mkv")],
        ]
        let scanner = makeScanner(
            store: store,
            fake: FakeShare(tree),
            libraryConfiguration: MediaShareLibraryConfiguration(
                name: "Anime",
                contentType: .automatic,
                isAnime: true
            )
        )

        await scanner.scan()

        let counts = await store.libraryCounts()
        XCTAssertEqual(counts.movies, 0)
        XCTAssertEqual(counts.animeSeries, 1)
    }

    func testConfiguredAnimeMoviesRemainMovies() async {
        let store = ShareCatalogStore(accountKey: "configured-anime-films", directory: tempDir())
        let tree: [String: [RemoteFileEntry]] = [
            "": [file("Frieren S01E01.mkv")],
        ]
        let scanner = makeScanner(
            store: store,
            fake: FakeShare(tree),
            libraryConfiguration: MediaShareLibraryConfiguration(
                name: "Anime Films",
                contentType: .movies,
                isAnime: true
            )
        )

        await scanner.scan()

        let counts = await store.libraryCounts()
        XCTAssertEqual(counts.movies, 1)
        XCTAssertEqual(counts.tvSeries, 0)
        XCTAssertEqual(counts.animeSeries, 0)
    }

    func testAnimeContentTypeIndexesFilmsAndBareNumberedEpisodesTogether() async {
        let store = ShareCatalogStore(accountKey: "anime-content-choice", directory: tempDir())
        let scanner = makeScanner(
            store: store,
            fake: FakeShare([
                "": [dir("Sword Art Online II"), dir("Movies")],
                "Sword Art Online II": [file("Sword Art Online II - 18.mkv")],
                "Movies": [file("Your Name (2016).mkv"), file("Ghost in the Shell 2 (2004).mkv")],
            ]),
            libraryConfiguration: .init(name: "Anime", contentType: .anime)
        )
        await scanner.scan()
        let counts = await store.libraryCounts()
        XCTAssertEqual(counts.movies, 2)
        XCTAssertEqual(counts.animeSeries, 1)
        XCTAssertEqual(counts.tvSeries, 0)
        let animeContext = await store.libraryAnimeContext()
        XCTAssertTrue(animeContext, "Films as well as series must receive anime metadata context.")
        XCTAssertEqual(
            ShareScanner.seriesMetadataRoot(
                relPath: "Sword Art Online II/Sword Art Online II - 18.mkv",
                libraryConfiguration: .init(name: "Anime", contentType: .anime)
            ),
            "Sword Art Online II"
        )
    }

    func testExplicitMixedContentKeepsMoviesTVAndAnimeSeparate() async {
        let store = ShareCatalogStore(accountKey: "mixed-content-choice", directory: tempDir())
        let scanner = makeScanner(
            store: store, fake: FakeShare(standardTree()),
            libraryConfiguration: .init(name: "Media", contentType: .automatic)
        )
        await scanner.scan()
        let counts = await store.libraryCounts()
        XCTAssertEqual(counts.movies, 1)
        XCTAssertEqual(counts.tvSeries, 1)
        XCTAssertEqual(counts.animeSeries, 1)
        let animeContext = await store.libraryAnimeContext()
        XCTAssertFalse(animeContext, "A mixed root must not mark unrelated movies and TV as anime.")
    }

    func testSwitchingAnimeToMixedReclassifiesWithoutChangingFileIdentity() async {
        let store = ShareCatalogStore(accountKey: "anime-to-mixed", directory: tempDir())
        let fake = FakeShare(standardTree())
        await makeScanner(
            store: store, fake: fake,
            libraryConfiguration: .init(name: "Media", contentType: .anime)
        ).scan()
        let before = await store.item(id: ShareCatalogID.file("Movies/Inception (2010).mkv"))
        await makeScanner(
            store: store, fake: fake,
            libraryConfiguration: .init(name: "Media", contentType: .automatic)
        ).scanIfStale(minInterval: 600)
        let after = await store.item(id: ShareCatalogID.file("Movies/Inception (2010).mkv"))
        XCTAssertNotNil(before)
        XCTAssertEqual(after?.id, before?.id)
        let context = await store.libraryAnimeContext()
        XCTAssertFalse(context)
        let counts = await store.libraryCounts()
        XCTAssertEqual(counts.movies, 1)
        XCTAssertEqual(counts.tvSeries, 1)
        XCTAssertEqual(counts.animeSeries, 1)
    }

    func testConfiguredTVRootIndexesOnlyFilesWithEpisodeEvidence() async {
        let store = ShareCatalogStore(accountKey: "configured-tv", directory: tempDir())
        let tree: [String: [RemoteFileEntry]] = [
            "": [
                file("Show Name S01E02.mkv"),
                file("Unmatched Home Video.mkv"),
            ],
        ]
        let scanner = makeScanner(
            store: store,
            fake: FakeShare(tree),
            libraryConfiguration: MediaShareLibraryConfiguration(
                name: "Television",
                contentType: .tvShows
            )
        )

        await scanner.scan()

        let counts = await store.libraryCounts()
        XCTAssertEqual(counts.movies, 0)
        XCTAssertEqual(counts.tvSeries, 1)
    }

    func testConfiguredTVInventoryPreventsFolderPromotionFromHidingUnmatchedVideo() async {
        let store = ShareCatalogStore(
            accountKey: "configured-tv-unmatched-inventory",
            directory: tempDir()
        )
        let scanner = makeScanner(
            store: store,
            fake: FakeShare([
                "": [dir("Show")],
                "Show": [
                    file("Show S01E02.mkv"),
                    file("Unmatched Home Video.mkv"),
                ],
            ]),
            libraryConfiguration: MediaShareLibraryConfiguration(
                name: "Television",
                contentType: .tvShows
            )
        )

        await scanner.scan()
        let projected = await store.browseItems([
            MediaItem(id: "d:Show", title: "Show", kind: .folder),
        ])

        XCTAssertEqual(projected.map(\.id), ["d:Show"])
    }

    func testPersonalVideosStayOutOfMatchedCatalog() async {
        let store = ShareCatalogStore(accountKey: "personal-videos", directory: tempDir())
        let tree: [String: [RemoteFileEntry]] = [
            "": [file("Birthday 2026.mkv"), file("Trip S01E02.mp4")],
        ]
        let scanner = makeScanner(
            store: store,
            fake: FakeShare(tree),
            libraryConfiguration: MediaShareLibraryConfiguration(
                name: "Family Videos",
                contentType: .personalVideos
            )
        )

        await scanner.scan()

        let counts = await store.libraryCounts()
        XCTAssertEqual(counts.movies, 0)
        XCTAssertEqual(counts.tvSeries, 0)
        XCTAssertEqual(counts.animeSeries, 0)
    }

    func testChangingToPersonalVideosRetainsOnlyInternalWatchAliasesWithoutRewalking() async {
        let store = ShareCatalogStore(accountKey: "personal-video-watch-aliases", directory: tempDir())
        let fake = FakeShare([
            "": [file("Birthday (2026).mkv")],
        ])
        await makeScanner(store: store, fake: fake).scan()
        let initialCounts = await store.libraryCounts()
        XCTAssertEqual(initialCounts.movies, 1)
        let listingsBeforeReconfiguration = await fake.listCount

        let personalScanner = makeScanner(
            store: store,
            fake: fake,
            libraryConfiguration: MediaShareLibraryConfiguration(
                name: "Family Videos",
                contentType: .personalVideos
            )
        )
        await personalScanner.scan()

        let listingsAfterReconfiguration = await fake.listCount
        let retainedCounts = await store.libraryCounts()
        let storedConfiguration = await store.meta("library_configuration")
        XCTAssertEqual(listingsAfterReconfiguration, listingsBeforeReconfiguration)
        XCTAssertEqual(retainedCounts.movies, 1)
        XCTAssertEqual(storedConfiguration, "personalVideos:standard")
    }

    func testConfigurationChangeForcesRewalkAndPersistsAnimeContext() async {
        let store = ShareCatalogStore(accountKey: "configuration-change", directory: tempDir())
        let fake = FakeShare([
            "": [file("Your Name (2016).mkv")],
        ])
        let initial = makeScanner(
            store: store,
            fake: fake,
            libraryConfiguration: MediaShareLibraryConfiguration(
                name: "Anime",
                contentType: .automatic
            )
        )
        await initial.scan()
        let afterInitial = await fake.listCount

        let updated = makeScanner(
            store: store,
            fake: fake,
            libraryConfiguration: MediaShareLibraryConfiguration(
                name: "Anime",
                contentType: .automatic,
                isAnime: true
            )
        )
        await updated.scanIfStale(minInterval: 600)

        let afterUpdate = await fake.listCount
        let fingerprint = await store.meta("library_configuration")
        let animeContext = await store.libraryAnimeContext()
        XCTAssertGreaterThan(afterUpdate, afterInitial)
        XCTAssertEqual(fingerprint, "automatic:anime")
        XCTAssertTrue(animeContext)
        let counts = await store.libraryCounts()
        XCTAssertEqual(counts.movies, 1, "anime metadata context must not turn a film into a series")
    }

    func testBareNumberedAnimeGroupsAsSeriesNotMovies() async {
        let store = ShareCatalogStore(accountKey: "a", directory: tempDir())
        let tree: [String: [RemoteFileEntry]] = [
            "": [dir("Anime")],
            "Anime": [dir("Sword Art Online II")],
            "Anime/Sword Art Online II": [
                file("Sword Art Online II - 18.mkv"),
                file("Sword Art Online II - 19.mkv"),
                file("Sword Art Online II - 20.mkv"),
            ],
        ]
        let scanner = makeScanner(store: store, fake: FakeShare(tree))
        await scanner.scan()

        let counts = await store.libraryCounts()
        XCTAssertEqual(counts.movies, 0, "bare-numbered anime must not land in Movies")
        XCTAssertEqual(counts.animeSeries, 1)

        let key = ShareCatalogID.seriesKey(fromTitle: "Sword Art Online II")
        let eps = await store.episodes(seriesKey: key, season: 1)
        XCTAssertEqual(eps.map(\.episodeNumber), [18, 19, 20])
    }

    func testClassifierBumpForcesReparse() async {
        let store = ShareCatalogStore(accountKey: "a", directory: tempDir())
        let fake = FakeShare(standardTree())
        let scanner = makeScanner(store: store, fake: fake)
        await scanner.scan()
        let afterFirst = await fake.listCount
        XCTAssertGreaterThan(afterFirst, 0)

        await scanner.scanIfStale()
        let afterThrottled = await fake.listCount
        XCTAssertEqual(afterThrottled, afterFirst, "throttled when parser_version matches")

        await store.setMeta("parser_version", "0")
        await scanner.scanIfStale()
        let afterBump = await fake.listCount
        XCTAssertGreaterThan(afterBump, afterFirst, "a classifier bump re-walks despite the throttle")
    }

    func testExcludedDirsAndSampleFilesSkipped() async {
        let store = ShareCatalogStore(accountKey: "a", directory: tempDir())
        let fake = FakeShare(standardTree())
        let scanner = makeScanner(store: store, fake: fake)
        await scanner.scan()

        let blooper = await store.item(id: ShareCatalogID.file("Extras/blooper.mkv"))
        XCTAssertNil(blooper)
        let sample = await store.item(id: ShareCatalogID.file("Movies/sample.mkv"))
        XCTAssertNil(sample)
    }

    func testRescanPrunesRemovedContent() async {
        let store = ShareCatalogStore(accountKey: "a", directory: tempDir())
        let fake1 = FakeShare(standardTree())
        await makeScanner(store: store, fake: fake1).scan()
        let before = await store.libraryCounts()
        XCTAssertEqual(before.movies, 1)

        var shrunk = standardTree()
        shrunk["Movies"] = []
        let fake2 = FakeShare(shrunk)
        await makeScanner(store: store, fake: fake2).scan()

        let after = await store.libraryCounts()
        XCTAssertEqual(after.movies, 0, "a file removed from the share is pruned on the next full scan")
        XCTAssertEqual(after.tvSeries, 1, "still-present content is retained")
    }

    func testPartialScanFailureDoesNotPrune() async {
        struct ListError: Error {}
        let store = ShareCatalogStore(accountKey: "a", directory: tempDir())

        await makeScanner(store: store, fake: FakeShare(standardTree())).scan()
        let before = await store.libraryCounts()
        XCTAssertEqual(before.movies, 1)
        XCTAssertEqual(before.tvSeries, 1)
        await store.setMeta("last_full_scan_at", "0")

        let fake = FakeShare(standardTree())
        let scanner = ShareScanner(store: store, concurrency: 4, makeLister: {
            ShareScanner.ScanLister(
                list: { path in
                    if path == "Movies" { throw ListError() }
                    return await fake.list(path)
                },
                close: {}
            )
        })
        await scanner.scan()

        let after = await store.libraryCounts()
        XCTAssertEqual(after.movies, 1, "a transient listing failure must not prune still-present content")
        XCTAssertEqual(after.tvSeries, 1)
        let afterPartial = await fake.listCount
        let completedAt = await store.meta("last_full_scan_at")
        XCTAssertNotEqual(
            completedAt,
            "0",
            "a completed partial pass retains the deliberate persistent throttle"
        )

        await scanner.scanIfStale(minInterval: 600)
        let afterThrottled = await fake.listCount
        XCTAssertEqual(
            afterThrottled,
            afterPartial,
            "completed partial scans are currently throttled to avoid inaccessible-folder scan storms"
        )
    }

    func testFailedConnectionIsRecycledAndWalkStillCompletes() async {
        struct ListError: Error {}
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var fired = false
            func takeFirst() -> Bool { lock.lock(); defer { lock.unlock() }
                if fired { return false }; fired = true; return true }
        }
        actor Counter { var made = 0; func madeOne() { made += 1 } }
        let counter = Counter()
        let decoyFails = Flag()
        let store = ShareCatalogStore(accountKey: "a", directory: tempDir())

        var tree = standardTree()
        tree[""] = [dir("Movies"), dir("TV Shows"), dir("Anime"), dir("Decoy")]
        tree["Decoy"] = [dir("Empty")]
        tree["Decoy/Empty"] = []
        let fake = FakeShare(tree)

        let scanner = ShareScanner(store: store, concurrency: 4, makeLister: {
            Task { await counter.madeOne() }
            return ShareScanner.ScanLister(
                list: { path in
                    if path == "Decoy" && decoyFails.takeFirst() { throw ListError() }
                    return await fake.list(path)
                },
                close: {}
            )
        })
        await scanner.scan()

        let counts = await store.libraryCounts()
        XCTAssertEqual(counts.movies, 1, "walk completes and indexes movies despite a recycle")
        XCTAssertEqual(counts.tvSeries, 1)
        XCTAssertEqual(counts.animeSeries, 1)
        let made = await counter.made
        XCTAssertGreaterThan(made, 4, "a failed connection was replaced by a fresh one (beyond the initial pool of 4)")
    }

    func testScanIfStaleThrottlesRepeatWalks() async {
        let store = ShareCatalogStore(accountKey: "a", directory: tempDir())
        let fake = FakeShare(standardTree())
        let scanner = makeScanner(store: store, fake: fake)

        await scanner.scanIfStale(minInterval: 600)
        let afterFirst = await fake.listCount
        XCTAssertGreaterThan(afterFirst, 0, "first call walks the tree")

        await scanner.scanIfStale(minInterval: 600)
        let afterSecond = await fake.listCount
        XCTAssertEqual(afterSecond, afterFirst, "a fresh scan just ran — the second call is throttled to a no-op")
    }

    private func wideTree(shows: Int, seasonsPerShow: Int, episodesPerSeason: Int, movies: Int) -> [String: [RemoteFileEntry]] {
        var tree: [String: [RemoteFileEntry]] = [:]
        tree[""] = [dir("Movies"), dir("TV Shows")]
        tree["Movies"] = (0..<movies).map { file("Movie \($0) (20\(String(format: "%02d", $0 % 100))).mkv") }
        tree["TV Shows"] = (0..<shows).map { dir("Show \($0)") }
        for s in 0..<shows {
            let showPath = "TV Shows/Show \(s)"
            tree[showPath] = (1...seasonsPerShow).map { dir("Season \(String(format: "%02d", $0))") }
            for season in 1...seasonsPerShow {
                let seasonPath = "\(showPath)/Season \(String(format: "%02d", season))"
                tree[seasonPath] = (1...episodesPerSeason).map {
                    file("Show \(s) - S\(String(format: "%02d", season))E\(String(format: "%02d", $0)).mkv")
                }
            }
        }
        return tree
    }

    func testParallelAndSerialWalksProduceIdenticalCatalogs() async {
        let tree = wideTree(shows: 8, seasonsPerShow: 3, episodesPerSeason: 10, movies: 25)

        let serialStore = ShareCatalogStore(accountKey: "serial", directory: tempDir())
        await makeScanner(store: serialStore, fake: FakeShare(tree), concurrency: 1).scan()
        let serialCounts = await serialStore.libraryCounts()

        let parallelStore = ShareCatalogStore(accountKey: "parallel", directory: tempDir())
        await makeScanner(store: parallelStore, fake: FakeShare(tree), concurrency: 6).scan()
        let parallelCounts = await parallelStore.libraryCounts()

        XCTAssertEqual(serialCounts.movies, 25)
        XCTAssertEqual(serialCounts.tvSeries, 8)
        XCTAssertEqual(parallelCounts.movies, serialCounts.movies, "parallel walk must index the same movies")
        XCTAssertEqual(parallelCounts.tvSeries, serialCounts.tvSeries, "parallel walk must index the same series")

        let key = ShareCatalogID.seriesKey(fromTitle: "Show 3")
        let s2Serial = await serialStore.episodes(seriesKey: key, season: 2)
        let s2Parallel = await parallelStore.episodes(seriesKey: key, season: 2)
        XCTAssertEqual(s2Serial.count, 10)
        XCTAssertEqual(s2Parallel.map(\.episodeNumber), s2Serial.map(\.episodeNumber))
    }

    func testScanKeepsProgressingDuringContinuousInteractiveActivity() async {
        let store = ShareCatalogStore(accountKey: "paced", directory: tempDir())
        let tree = wideTree(shows: 12, seasonsPerShow: 2, episodesPerSeason: 8, movies: 100)
        let pacer = ShareScanPacer(activeWindow: .seconds(10), activeDelay: .milliseconds(2))
        let scanner = makeScanner(
            store: store,
            fake: FakeShare(tree),
            concurrency: 4,
            pacer: pacer
        )
        let activity = Task {
            while !Task.isCancelled {
                await pacer.noteInteractiveActivity()
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        await scanner.scan()
        activity.cancel()

        let counts = await store.libraryCounts()
        XCTAssertEqual(counts.movies, 100)
        XCTAssertEqual(counts.tvSeries, 12,
                       "bounded pacing must slow admission, never wait for idle/starve")
    }

    func testSupersededScanGenerationCannotWriteOrPruneCatalog() async throws {
        let store = ShareCatalogStore(accountKey: "generation", directory: tempDir())
        let oldGeneration = UUID()
        await store.activateScanGeneration(oldGeneration)
        let generatedScanID = await store.nextScanID(for: oldGeneration)
        let oldScanID = try XCTUnwrap(generatedScanID)
        let retainedPath = "Movies/Arrival (2016).mkv"
        await store.upsert(
            [ShareScanner.asset(relPath: retainedPath, entry: file("Arrival (2016).mkv"))],
            scanID: oldScanID,
            scanGeneration: oldGeneration
        )

        let replacementGeneration = UUID()
        await store.activateScanGeneration(replacementGeneration)
        let stalePath = "Movies/Stale (2020).mkv"
        await store.upsert(
            [ShareScanner.asset(relPath: stalePath, entry: file("Stale (2020).mkv"))],
            scanID: oldScanID + 1,
            scanGeneration: oldGeneration
        )
        await store.pruneNotSeen(
            inScan: oldScanID + 1,
            scanGeneration: oldGeneration
        )

        let retained = await store.item(id: ShareCatalogID.file(retainedPath))
        let stale = await store.item(id: ShareCatalogID.file(stalePath))
        XCTAssertNotNil(retained)
        XCTAssertNil(stale)
    }

    func testPacerEngagesOnlyForRecentActivityAndIndependentInstancesStayIsolated() async {
        let firstShare = ShareScanPacer(
            activeWindow: .milliseconds(15),
            activeDelay: .milliseconds(1)
        )
        let secondShare = ShareScanPacer(
            activeWindow: .seconds(1),
            activeDelay: .milliseconds(1)
        )

        let idle = await firstShare.paceIfBrowsing()
        XCTAssertFalse(idle)

        await firstShare.noteInteractiveActivity()
        let active = await firstShare.paceIfBrowsing()
        let unrelated = await secondShare.paceIfBrowsing()
        XCTAssertTrue(active, "recent activity must engage bounded pacing")
        XCTAssertFalse(unrelated, "separate coordinators must not share pacing state")

        try? await Task.sleep(for: .milliseconds(20))
        let expired = await firstShare.paceIfBrowsing()
        XCTAssertFalse(expired, "full throughput resumes after the activity window")
    }

    func testCoordinatorForceClosesBlockedScanBeforePlaybackAdmission() async throws {
        let accountID = "coordinator-\(UUID().uuidString)"
        let revision = CredentialRevision()
        let endpoint = try MediaTransportEndpointIdentity(
            transportIdentifier: "smb",
            host: "nas.local",
            rootPath: "/Media"
        )
        let gate = BlockingListGate()
        let shutdownCounter = ShutdownCounter()
        let coordinator = ShareCatalogCoordinator { accountID in
            MediaIOArbiter(
                accountID: accountID,
                deadline: ImmediateTimeoutDeadline(),
                drainTimeout: .milliseconds(100)
            )
        }
        let sessionFactory: ShareTransportSessionFactory = { role in
            BlockingListSession(
                key: MediaTransportSessionKey(
                    accountID: accountID,
                    credentialRevision: revision,
                    endpoint: endpoint,
                    trustRevision: UUID(
                        uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
                    ),
                    role: role
                ),
                gate: gate,
                shutdownCounter: shutdownCounter
            )
        }

        _ = await coordinator.store(
            accountKey: accountID,
            displayName: "NAS",
            credentialRevision: revision,
            sessionFactory: sessionFactory
        )
        await gate.waitUntilStarted()

        let playback = try await coordinator.acquirePlayback(accountKey: accountID)
        XCTAssertGreaterThanOrEqual(shutdownCounter.count, 1)
        await playback.releaseAndWait()
        await coordinator.invalidate(accountKey: accountID)
    }

    func testRepeatedStoreAccessCoalescesToOneScan() async throws {
        let accountID = "coalesce-\(UUID().uuidString)"
        let revision = CredentialRevision()
        let endpoint = try MediaTransportEndpointIdentity(
            transportIdentifier: "http",
            host: "nas.local",
            port: 8384,
            rootPath: "/"
        )
        let rootLists = CountingBox()
        let coordinator = ShareCatalogCoordinator { accountID in
            MediaIOArbiter(
                accountID: accountID,
                deadline: ImmediateTimeoutDeadline(),
                drainTimeout: .zero
            )
        }
        let sessionFactory: ShareTransportSessionFactory = { role in
            CountingListSession(
                key: MediaTransportSessionKey(
                    accountID: accountID,
                    credentialRevision: revision,
                    endpoint: endpoint,
                    trustRevision: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)),
                    role: role
                ),
                rootLists: rootLists
            )
        }

        for _ in 0..<8 {
            _ = await coordinator.store(
                accountKey: accountID,
                displayName: "NAS",
                credentialRevision: revision,
                sessionFactory: sessionFactory
            )
            try? await Task.sleep(nanoseconds: 40_000_000) // 40ms between accesses
        }
        try? await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertEqual(rootLists.count, 1, "repeated catalog access must coalesce to one scan, not thrash")
        await coordinator.invalidate(accountKey: accountID)
    }
}

private final class CountingBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func increment() { lock.withLock { value += 1 } }
}

private final class CountingListSession: MediaTransportSession, @unchecked Sendable {
    let key: MediaTransportSessionKey
    let fileSystem: any MediaTransportFileSystem
    init(key: MediaTransportSessionKey, rootLists: CountingBox) {
        self.key = key
        self.fileSystem = CountingListFileSystem(rootLists: rootLists)
    }
    func shutdown() async {}
    func isHealthy() async -> Bool { true }
}

private final class CountingListFileSystem: MediaTransportFileSystem, @unchecked Sendable {
    private let rootLists: CountingBox
    init(rootLists: CountingBox) { self.rootLists = rootLists }

    func validate() async throws {}
    func probe() async throws -> MediaTransportProbe {
        MediaTransportProbe(
            capabilities: try MediaTransportCapabilities(
                supportsList: true,
                supportsStat: true,
                supportsBoundedWholeFileRead: false,
                byteRangeBehavior: .unsupported,
                maximumBoundedWholeFileReadBytes: nil,
                consistency: .changeDetecting
            )
        )
    }
    func list(relativePath: String) async throws -> [RemoteFileEntry] {
        if relativePath.isEmpty { rootLists.increment() }
        return []
    }
    func stat(relativePath: String) async throws -> RemoteFileEntry {
        throw MediaTransportError.unsupportedCapability("stat")
    }
    func readSmallFile(relativePath: String, maximumBytes: Int) async throws -> Data {
        throw MediaTransportError.unsupportedCapability("bounded read")
    }
    func openSource(for locator: NetworkFileLocator) async throws -> MediaTransportSourceLease {
        throw MediaTransportError.unsupportedCapability("source")
    }
}
