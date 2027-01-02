import Foundation
import XCTest
import CoreModels
import MediaTransportCore
@testable import ProviderShare
@testable import TestSupportPerformance

private struct RowFact {
    let id: String
    let title: String
    let kind: MediaItemKind
    let added: Int
    var year: Int?
    var runtime: Int?
    var played = false
    var started = false

    func precedes(_ rhs: Self, by sort: CoreModels.SortDescriptor, watchlist: Bool) -> Bool {
        func rank(_ f: Self) -> Int? {
            switch sort.field {
            case .dateAdded: return watchlist ? -f.added : f.added
            case .releaseDate: return f.year
            case .runtime: return f.runtime
            default: return nil
            }
        }
        if rank(self) != rank(rhs) {
            guard let a = rank(self) else { return false }
            guard let b = rank(rhs) else { return true }
            return sort.direction == .ascending ? a < b : a > b
        }
        if watchlist && sort.field == .dateAdded { return false }
        return sort.field == .name && sort.direction == .descending ? title > rhs.title : title < rhs.title
    }
}

private actor PageCounter {
    private(set) var count = 0
    func attempted() { count += 1 }
}

extension ShareProviderWatchTests {
    private typealias Row = (name: String, sources: [HomeContentSource], facts: [RowFact])
    private typealias Matrix = (rows: [Row], accounts: [ResolvedAccount], fs: CapabilityFakeFileSystem,
                                snapshot: [MediaItem])

    @MainActor
    func testPerformanceShareHomeRelaunch() async throws {
        try PerformanceProbe.requireEnabled()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let session = makeSession()
        let durable = try makeDurableStore()
        let account = session.server.id
        let seed = ShareCatalogStore(accountKey: account, directory: directory)
        let assets = (1...10_000).map { index in
            let name = "Film \(index) [tmdb-\(index)].mkv"
            return CatalogAsset(relPath: "Movies/\(name)", basename: name, size: 100,
                modifiedAt: Date(timeIntervalSince1970: Double(index)), kind: .movie, library: .movies,
                title: "Film \(index)", movieKey: "film\(index)", movieTitleKey: "film\(index)",
                explicitProviderIDs: ["tmdb": String(index)])
        }
        let inserted = await seed.upsert(assets, scanID: 1)
        XCTAssertTrue(inserted)
        await seed.materializeFilenameProviderIDs()
        let closed = await seed.prepareForSuspension(revision: .max)
        XCTAssertTrue(closed)
        let watch = ShareWatchStore(localMediaContext: .init(accountID: account,
            profileID: ProfileStore.defaultProfileID, profileNamespace: nil), durableStore: durable)
        await watch.setResume(180, itemID: "movie:film1", capturedAt: .now)

        try await PerformanceProbe.measure(self, scenario: "share-home-relaunch") {
            let start = ContinuousClock.now
            let catalog = ShareCatalogStore(accountKey: account, directory: directory)
            let provider = ShareProvider(session: session, durableLocalStateStore: durable, catalogStore: catalog)
            let libraries = try await provider.libraries()
            let librariesUs = microseconds(since: start)
            let historyStart = ContinuousClock.now
            let history = try await provider.homeContinueWatching(limit: 20, inLibraries: nil, separateNextUp: false)
            let historyUs = microseconds(since: historyStart)
            let latestStart = ContinuousClock.now
            let latest = try await provider.latest(limit: 20)
            let latestUs = microseconds(since: latestStart)
            XCTAssertEqual(libraries.map(\.id), [ShareCatalogID.moviesLibrary, ShareLibraryStore.rootLibraryID])
            XCTAssertEqual(history.map(\.id), ["movie:film1"])
            XCTAssertEqual(history.first?.resumePosition, 180)
            XCTAssertEqual(latest.map { $0.providerIDs["Tmdb"] }, (9981...10_000).reversed().map { String($0) })
            return ["librariesUs": librariesUs, "continueWatchingUs": historyUs, "latestUs": latestUs,
                    "cards": latest.count + history.count]
        }
    }

    @MainActor
    func testPerformanceShareHomeRowFilters() async throws {
        try PerformanceProbe.requireEnabled()
        let fixture = try await makeFilterMatrix()
        try await PerformanceProbe.measure(self, scenario: "share-home-row-filters") {
            try await self.checkFilterMatrix(fixture)
        }
    }

    @MainActor
    func testShareHomeRowFilterMembershipAndReadBudgets() async throws {
        _ = try await checkFilterMatrix(makeFilterMatrix())
    }

    private func makeFilterMatrix() async throws -> Matrix {
        let catalog = try makeCatalog()
        let session = makeSession()
        let durable = try makeDurableStore()
        let watch = ShareWatchStore(localMediaContext: .init(accountID: session.server.id,
            profileID: ProfileStore.defaultProfileID, profileNamespace: nil), durableStore: durable)
        var movies = [RowFact](), tv = [RowFact](), anime = [RowFact]()
        var nextTV = [RowFact](), nextAnime = [RowFact]()
        var raw = [RowFact](), personal = [RowFact](), entries = [RemoteFileEntry]()
        let epoch = 1_700_000_000
        var completed = [String]()
        for i in 0..<221 {
            let n = String(format: "%03d", i)
            let added = epoch + (i * 19) % 221
            let date = Date(timeIntervalSince1970: Double(added))
            let year = 1980 + i % 31
            let title = "Film \(n)", file = "\(title).mkv"
            let film = RowFact(id: "f:\(file)", title: title, kind: .movie, added: added,
                               year: year, runtime: i < 4 ? 1_000 - i : nil, played: i % 3 == 0, started: i % 3 == 1)
            movies.append(film)
            var assets = [CatalogAsset(relPath: file, basename: file, size: 12, modifiedAt: date,
                                       kind: .movie, library: .movies, title: title, year: year)]
            if film.played { completed.append(film.id) }
            if film.started { await watch.setResume(120, itemID: film.id, capturedAt: date) }
            if i < 80 {
                let library: CatalogLibrary = i < 70 ? .tv : .anime
                let show = "Series \(n)", key = "show\(n)"
                let finished = i == 67, partial = i == 68, untouched = i == 69
                let fact = RowFact(id: ShareCatalogID.series(key), title: show, kind: .series,
                                   added: added, year: year, played: finished, started: !finished && !untouched)
                if library == .tv { tv.append(fact) } else { anime.append(fact) }
                for episode in 1...2 {
                    let name = "Episode \(n)-\(episode)", path = "\(key)/S01E0\(episode).mkv"
                    assets.append(CatalogAsset(relPath: path, basename: "S01E0\(episode).mkv", size: 12,
                        modifiedAt: date, kind: .episode, library: library, title: name, year: year,
                        seriesTitle: show, seriesKey: key, season: 1, episode: episode))
                    if finished || (episode == 1 && !partial && !untouched) { completed.append("f:\(path)") }
                    if partial && episode == 1 { await watch.setResume(120, itemID: "f:\(path)", capturedAt: date) }
                    if episode == 2 && !finished && !partial && !untouched {
                        let next = RowFact(id: "f:\(path)", title: name, kind: .episode, added: added)
                        if library == .tv { nextTV.append(next) } else { nextAnime.append(next) }
                    }
                }
            }
            await catalog.upsert(assets, scanID: 1, now: date)
            if let runtime = film.runtime {
                _ = await catalog.saveEnrichment(itemID: film.id,
                    .init(overview: "Fixture", runtime: Double(runtime)), version: 1)
            }
            let name = "Clip \(n)", path = "\(name).mkv"
            entries.append(try RemoteFileEntry(relativePath: path, kind: .file, modifiedAt: date))
            raw.append(.init(id: "f:\(path)", title: name, kind: .movie, added: added))
            personal.append(.init(id: "f:\(path)", title: name, kind: .video, added: added))
        }
        await watch.setPlayed(true, itemIDs: completed, capturedAt: .now)
        let fs = CapabilityFakeFileSystem(entries: entries)
        func account(_ session: UserSession, id: String) -> ResolvedAccount {
            .init(account: .init(id: id, from: session), provider: ShareProvider(session: session,
                durableLocalStateStore: durable, sessionFactory: { try CapabilityFakeSession(fileSystem: fs, role: $0) },
                catalogStore: catalog))
        }
        var privateSession = session
        privateSession.server.id = "personal"
        privateSession.server.mediaShareLibraryConfiguration = .init(name: "Personal", contentType: .personalVideos)
        let accounts = [account(session, id: "catalog"), account(privateSession, id: "personal")]
        var rows = [Row]()
        func library(_ label: String, _ id: String, _ kind: MediaItemKind, _ facts: [RowFact],
                     next: [RowFact]? = nil, account: String = "catalog") {
            for (suffix, feed, expected): (String, HomeContentSource.Feed, [RowFact]) in [
                ("", .library(kind), facts), ("Recent", .recommendation(sectionID: "recentlyAdded", kind: kind), facts)
            ] + (next.map { [("Next", .recommendation(sectionID: "nextUp", kind: kind), $0)] } ?? []) {
                rows.append((label + suffix, [.init(feed: feed, accountID: account, serverUserID: session.userID,
                                                    libraryID: id, title: label)], expected))
            }
        }
        library("Movies", ShareCatalogID.moviesLibrary, .movie, movies)
        library("TV", ShareCatalogID.tvLibrary, .series, tv, next: nextTV)
        library("Anime", ShareCatalogID.animeLibrary, .series, anime, next: nextAnime)
        library("Files", ShareLibraryStore.rootLibraryID, .folder, raw)
        library("Personal", ShareLibraryStore.rootLibraryID, .folder, personal, account: "personal")
        rows.append(("Mixed", [rows[0].sources[0], rows[2].sources[0]], movies + tv))
        let curated = Array((movies.prefix(12) + tv.prefix(8)).reversed())
        let snapshot = curated.map { fact in
            var item = MediaItem(id: fact.id, title: fact.title, kind: fact.kind, productionYear: fact.year,
                runtime: fact.runtime.map(Double.init), resumePosition: fact.started ? 120 : nil, isPlayed: fact.played,
                librarySortValues: .init(dateAdded: Date(timeIntervalSince1970: Double(fact.added))))
            item.watchlistAddedAt = Date(timeIntervalSince1970: Double(-fact.added))
            return item
        }
        for kind in HomeGlobalRow.allCases {
            rows.append((kind.rawValue, [.init(home: kind)], kind == .recentlyAdded ? movies + tv + anime : curated))
        }
        return (rows, accounts, fs, snapshot)
    }

    @MainActor
    private func checkFilterMatrix(_ fixture: Matrix) async throws -> [String: Int] {
        let (rows, accounts, fs, snapshot) = fixture
        let sorts: [CoreModels.SortDescriptor?] = [nil] + HomeContentQuery.sortFields.flatMap { field in
            [SortDirection.ascending, .descending].map { .some(.init(field: field, direction: $0)) }
        }
        var metrics = ["wrongQueries": 0, "warmReads": 0, "indexedListings": 0]
        for row in rows {
            let reads = PageCounter()
            let before = await fs.listingCount
            func pager(expand: Bool) -> HomeContentPager {
                let loader = HomeContentPageLoader.Session(accounts: accounts, visibility: .default,
                                                           expandsRecentlyAdded: expand) { _ in snapshot }
                return HomeContentPager(sources: row.sources) { source, start, limit in
                    await reads.attempted()
                    return try await loader.load(source, start: start, limit: limit)
                }
            }
            var start = ContinuousClock.now
            let bounded = try await pager(expand: false).load(limit: 20, query: .init())
            metrics[row.name + "DefaultUs"] = microseconds(since: start)
            XCTAssertTrue(bounded.failures.isEmpty)
            let defaultIDs = Set(row.name == "recentlyAdded" ? snapshot.map(\.id) : row.facts.map(\.id))
            if bounded.items.count != min(20, defaultIDs.count) || !bounded.items.allSatisfy({ defaultIDs.contains($0.id) }) {
                metrics["wrongQueries", default: 0] += 1
            }
            let afterDefault = await fs.listingCount
            let full = pager(expand: true)
            start = .now
            let cold = try await full.load(limit: 20, query: .init(sort: .init(field: .name, direction: .descending)))
            metrics[row.name + "ColdUs"] = microseconds(since: start)
            XCTAssertTrue(cold.failures.isEmpty)
            let afterCold = await fs.listingCount
            if row.name.hasPrefix("Files") || row.name.hasPrefix("Personal") {
                metrics[row.name + "Listings"] = afterCold - afterDefault
                XCTAssertEqual(afterDefault - before, 1, row.name)
                XCTAssertEqual(afterCold - afterDefault, 1, row.name)
            } else { metrics["indexedListings", default: 0] += afterCold - before }
            let nativeIDs = HomeContentPager.interleave(row.sources.map { cold.groups[$0, default: []].map(\.id) })
            if row.name != "recentlyAdded" {
                XCTAssertEqual(bounded.items.map(\.id), Array(nativeIDs.prefix(20)), row.name)
            }
            for media in [WatchlistMediaFilter.all, .movies, .shows] {
                for status in [LibraryFilter.all, .unwatched, .inProgress] {
                    let expected = row.facts.filter {
                        (media == .all || (media == .movies ? $0.kind == .movie : [.series, .episode].contains($0.kind)))
                            && (status == .all || (status == .unwatched ? !$0.played : $0.started))
                    }
                    let filterKey = "\(media.rawValue)-\(status.rawValue)"
                    let filter = HomeContentQuery(media: media, filters: .init(filter: status))
                    let coldFilterUs: Int
                    if filter.isDefault {
                        coldFilterUs = try XCTUnwrap(metrics[row.name + "DefaultUs"])
                    } else {
                        let beforeFilter = await fs.listingCount
                        let begin = ContinuousClock.now
                        let fresh = try await pager(expand: true).load(limit: 20, query: filter)
                        coldFilterUs = microseconds(since: begin)
                        XCTAssertTrue(fresh.failures.isEmpty, row.name)
                        let ids = Set(expected.map(\.id))
                        XCTAssertEqual(fresh.items.map(\.id), nativeIDs.filter(ids.contains), "\(row.name) \(filterKey)")
                        let afterFilter = await fs.listingCount
                        XCTAssertEqual(afterFilter - beforeFilter, afterCold - afterDefault, row.name)
                    }
                    metrics[filterKey + "ColdMaxUs"] = max(metrics[filterKey + "ColdMaxUs"] ?? 0, coldFilterUs)
                    let readsBeforeWarm = await reads.count
                    for sort in sorts {
                        let query = HomeContentQuery(sort: sort, media: media, filters: .init(filter: status))
                        start = .now
                        let result = try await full.load(limit: 20, query: query, watchlistDates: row.name == "watchlist")
                        let us = microseconds(since: start)
                        let key = filterKey + "MaxUs"
                        metrics[key] = max(metrics[key] ?? 0, us)
                        let ids = result.items.map(\.id)
                        var correct = result.failures.isEmpty && ids.count == expected.count && Set(ids) == Set(expected.map(\.id))
                        if let sort {
                            let watchlist = row.name == "watchlist"
                            let ordered = expected.sorted { $0.precedes($1, by: sort, watchlist: watchlist) }
                            correct = correct && ids == ordered.map(\.id)
                        } else {
                            let admitted = Set(expected.map(\.id))
                            correct = correct && ids == nativeIDs.filter(admitted.contains)
                        }
                        if !correct {
                            metrics["wrongQueries", default: 0] += 1
                            if metrics[row.name + "Wrong"] == nil {
                                XCTFail("Incorrect \(row.name) \(media) \(status) \(String(describing: sort)): \(ids.count)/\(expected.count) titles")
                            }
                            metrics[row.name + "Wrong", default: 0] += 1
                        }
                    }
                    let readsAfterWarm = await reads.count
                    metrics["warmReads", default: 0] += readsAfterWarm - readsBeforeWarm
                }
            }
            metrics[row.name + "Wrong", default: 0] += 0
        }
        XCTAssertEqual(metrics["wrongQueries"], 0)
        XCTAssertEqual(metrics["warmReads"], 0)
        XCTAssertEqual(metrics["indexedListings"], 0)
        return metrics
    }
}

private func microseconds(since start: ContinuousClock.Instant) -> Int {
    let d = start.duration(to: .now).components
    return Int(d.seconds) * 1_000_000 + Int(d.attoseconds / 1_000_000_000_000)
}
