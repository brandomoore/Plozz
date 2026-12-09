import XCTest
import CoreModels
import MetadataKit
@testable import ProviderShare

/// Direct tests for the Batch-17 extraction out of `ShareCatalogStore`:
/// `CatalogReadQueries` — the pure, transaction-free read/query composition +
/// `MediaItem` building over one actor-confined `CatalogConnection`. The
/// whole-behavior net is the `ProviderShareTests` suite (the store facade forwards
/// its public read API here verbatim after `ensureOpen()`); these prove the
/// extracted read mechanics in isolation under one serialized connection, without
/// the store actor, and pin the shared `LocalMetadataPresence` memo contract.
final class CatalogReadQueriesTests: XCTestCase {
    private func openConnection() -> (CatalogConnection, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("readq-\(UUID().uuidString).sqlite")
        let conn = CatalogConnection(url: url)
        XCTAssertTrue(conn.ensureOpen(legacyMetadataMigration: { _ in true }))
        return (conn, url)
    }

    private func makeQueries(
        _ conn: CatalogConnection,
        normalizedReady: Bool = true,
        presence: LocalMetadataPresence = LocalMetadataPresence()
    ) -> CatalogReadQueries {
        CatalogReadQueries(
            connection: conn,
            normalizedMetadataReady: normalizedReady,
            metadataConfig: MetadataEnrichmentConfig(),
            localMetadataPresence: presence
        )
    }

    private func seedMovie(
        _ conn: CatalogConnection,
        relPath: String,
        title: String,
        firstSeen: Double = 1,
        year: Int? = 2020,
        movieKey: String? = nil
    ) {
        let key = movieKey ?? title.lowercased()
        let yearSQL = year.map(String.init) ?? "NULL"
        XCTAssertTrue(conn.exec("""
            INSERT INTO assets(
              rel_path, basename, size, modified_at, first_seen_at, last_scan,
              kind, library, title, sort_title, year, movie_key)
            VALUES('\(relPath)', 'base', 10, 0, \(firstSeen), 1,
              'movie', 'movies', '\(title)', '\(title.lowercased())', \(yearSQL), '\(key)');
            """))
    }

    private func seedEpisode(_ conn: CatalogConnection, relPath: String, seriesKey: String, seriesTitle: String, season: Int, episode: Int, firstSeen: Double = 1) {
        XCTAssertTrue(conn.exec("""
            INSERT INTO assets(
              rel_path, basename, size, modified_at, first_seen_at, last_scan,
              kind, library, title, sort_title, series_title, series_key, season, episode)
            VALUES('\(relPath)', 'base', 10, 0, \(firstSeen), 1,
              'episode', 'tv', 'Ep \(episode)', 'ep \(episode)', '\(seriesTitle)',
              '\(seriesKey)', \(season), \(episode));
            """))
    }

    private func seedSeries(
        _ conn: CatalogConnection,
        key: String,
        title: String,
        firstSeen: Double,
        year: Int?
    ) {
        let yearSQL = year.map(String.init) ?? "NULL"
        XCTAssertTrue(conn.exec("""
            INSERT INTO assets(
              rel_path, basename, size, modified_at, first_seen_at, last_scan,
              kind, library, title, sort_title, year, series_title, series_key, season, episode)
            VALUES('TV/\(key)/S01E01.mkv', 'base', 10, 0, \(firstSeen), 1,
              'episode', 'tv', 'Episode 1', 'episode 1', \(yearSQL), '\(title)',
              '\(key)', 1, 1);
            """))
    }

    private func seedLocalField(
        _ conn: CatalogConnection,
        itemID: String,
        field: MetadataField,
        valueJSON: String
    ) {
        let escapedID = itemID.replacingOccurrences(of: "'", with: "''")
        let escapedValue = valueJSON.replacingOccurrences(of: "'", with: "''")
        XCTAssertTrue(conn.exec("""
            INSERT INTO metadata_values(item_id, field, source, value_json)
            VALUES('\(escapedID)', '\(field.rawValue)', 'localNFO', '\(escapedValue)');
            """))
    }

    private func seedEnrichmentRuntime(
        _ conn: CatalogConnection,
        itemID: String,
        runtime: TimeInterval
    ) {
        let escapedID = itemID.replacingOccurrences(of: "'", with: "''")
        XCTAssertTrue(conn.exec("""
            INSERT INTO enrichment(item_id, runtime, enriched_at, enrich_version)
            VALUES('\(escapedID)', \(runtime), 1, 1);
            """))
    }

    func testStudioLookupAndPagesUseOnlyVisibleLogicalMovieMetadata() throws {
        let (conn, url) = openConnection()
        defer { try? FileManager.default.removeItem(at: url) }
        seedMovie(conn, relPath: "a.mkv", title: "Cars", movieKey: "cars-1080")
        seedMovie(conn, relPath: "b.mkv", title: "Cars", movieKey: "cars-2160")
        XCTAssertTrue(conn.exec("UPDATE assets SET movie_group_key='cars' WHERE title='Cars';"))
        seedMovie(conn, relPath: "u.mkv", title: "Up")
        seedMovie(conn, relPath: "l.mkv", title: "Legacy")
        XCTAssertTrue(conn.exec("UPDATE assets SET movie_key=NULL WHERE rel_path='l.mkv';"))
        seedMovie(conn, relPath: "other.mkv", title: "Other")
        seedMovie(conn, relPath: "bad.mkv", title: "Corrupt field")
        seedSeries(conn, key: "show", title: "Unrelated Show", firstSeen: 1, year: nil)

        seedLocalField(conn, itemID: "f:a.mkv", field: .studios, valueJSON: #"["Pixar","Pixar"]"#)
        seedLocalField(conn, itemID: "f:u.mkv", field: .studios, valueJSON: #"["Pixar"]"#)
        seedLocalField(conn, itemID: "f:b.mkv", field: .studios, valueJSON: #"["Hidden version"]"#)
        seedLocalField(conn, itemID: "series:show", field: .studios, valueJSON: #"["Hidden show"]"#)
        seedLocalField(conn, itemID: "f:gone.mkv", field: .studios, valueJSON: #"["Hidden orphan","Pixar"]"#)
        seedLocalField(conn, itemID: "f:other.mkv", field: .studios, valueJSON: #"["Other company"]"#)
        seedLocalField(conn, itemID: "f:bad.mkv", field: .studios, valueJSON: #"["Hidden malformed",3]"#)
        XCTAssertTrue(conn.exec("""
            INSERT INTO metadata_values (item_id, field, source, value_json) VALUES
            ('f:other.mkv','studios','filename','["Hidden fallback","Pixar"]'),
            ('f:l.mkv','studios','filename','["Pixar"]');
            """))

        let queries = makeQueries(conn)
        XCTAssertEqual(queries.search(query: "Pixar", limit: 10), [])
        let studio = LibraryStudio(id: "Pixar", name: "Pixar")
        let cache = ShareStudioFacetCache()
        XCTAssertEqual(try queries.movieStudios(matching: "PIX", cache: cache), [studio])
        XCTAssertEqual(try queries.movieStudios(matching: "Hidden", cache: cache), [])
        XCTAssertEqual(try makeQueries(conn, normalizedReady: false).movieStudios(matching: "Pix", cache: cache), [])
        let first = try queries.studioMovies(studio, page: .init(limit: 2))
        let next = try queries.studioMovies(studio, page: .init(startIndex: first.endIndex, limit: 2))
        XCTAssertEqual([first.startIndex, next.startIndex], [0, 2])
        XCTAssertEqual([first.totalCount, next.totalCount], [3, 3])
        let cards = first.items + next.items
        XCTAssertEqual(cards.map(\.id), ["movie:cars", "f:l.mkv", "movie:up"])
        XCTAssertTrue(cards.allSatisfy { $0.kind == .movie && $0.libraryID == ShareCatalogID.moviesLibrary })
        XCTAssertEqual(first.items.first?.versions.count, 2)
        XCTAssertFalse(next.hasMore)
        XCTAssertTrue(conn.exec("DELETE FROM assets WHERE title='Cars';"))
        let refreshed = try queries.studioMovies(studio, page: .init())
        XCTAssertEqual(refreshed.items.map(\.id), ["f:l.mkv", "movie:up"])
        XCTAssertTrue(conn.exec("DELETE FROM assets;"))
        XCTAssertEqual(try queries.movieStudios(matching: "Pix", cache: cache), [])
    }


    // MARK: - Recently Added ordering

    func testEpisodeDownloadChoicesHaveFileSizeWithoutChangingFileIdentity() throws {
        let (connection, url) = openConnection()
        defer { try? FileManager.default.removeItem(at: url) }
        seedEpisode(connection, relPath: "links/episode.mkv", seriesKey: "show", seriesTitle: "Show", season: 1, episode: 1)
        seedEpisode(connection, relPath: "torrents/episode.mkv", seriesKey: "show", seriesTitle: "Show", season: 1, episode: 1)
        let queries = makeQueries(connection)
        let children = queries.episodes(seriesKey: "show", season: 1)
        let library = queries.libraryQueryEpisodes(in: .tv, offset: 0, limit: 10).items
        for items in [children, library] {
            XCTAssertEqual(items.count, 2, "Catalog identities remain separate; download presentation groups choices.")
            XCTAssertTrue(items.allSatisfy { $0.mediaInfo?.fileSizeBytes == 10 })
            XCTAssertTrue(items.allSatisfy { $0.mediaInfo?.fileName == "base" })
            XCTAssertTrue(items.allSatisfy { $0.versions.isEmpty && $0.selectedVersionID == nil })
            XCTAssertEqual(Set(items.map(\.id)), Set([
                ShareCatalogID.file("links/episode.mkv"), ShareCatalogID.file("torrents/episode.mkv")
            ]))
        }
    }

    /// Seeds a movie with explicit discovery and file-modification times.
    private func seedMovieTimed(
        _ conn: CatalogConnection,
        relPath: String,
        title: String,
        firstSeen: Double,
        modified: Double
    ) {
        XCTAssertTrue(conn.exec("""
            INSERT INTO assets(
              rel_path, basename, size, modified_at, first_seen_at, last_scan,
              kind, library, title, sort_title, year, movie_key)
            VALUES('\(relPath)', 'base', 10, \(modified), \(firstSeen), 1,
              'movie', 'movies', '\(title)', '\(title.lowercased())', 2020, '\(title.lowercased())');
            """))
    }

    /// A film discovered now comes first even though its file is decades old.
    /// Recently Added means recently added to *this library*, so an old release
    /// downloaded today must still lead — the newest discovery bucket wins outright
    /// and the file's own mtime never gets a say across buckets.
    func testANewlyDiscoveredItemLeadsRegardlessOfFileAge() {
        let (conn, _) = openConnection()
        let now = Date().timeIntervalSince1970
        seedMovieTimed(conn, relPath: "M/Old.mkv", title: "Old Film",
                       firstSeen: now, modified: now - 40 * 365 * 86_400)
        seedMovieTimed(conn, relPath: "M/Recent.mkv", title: "Recent Film",
                       firstSeen: now - 7 * 86_400, modified: now - 86_400)

        let titles = makeQueries(conn).latest(limit: 10).map(\.title)
        XCTAssertEqual(titles.first, "Old Film")
    }

    /// The case that broke on device. A rebuilt catalog stamps every row with
    /// essentially the same `first_seen_at`, differing only by the milliseconds it
    /// took the walk to reach each one — which encodes directory order, not
    /// recency. Bucketing collapses that, leaving the file's own mtime to order
    /// them, so the genuinely newest files surface instead of whichever the walk
    /// happened to reach last.
    func testAfterACatalogRebuildFileTimeDecidesTheOrder() {
        let (conn, _) = openConnection()
        let rebuild = Date().timeIntervalSince1970
        // Discovered in walk order, which is unrelated to when they arrived.
        seedMovieTimed(conn, relPath: "M/A.mkv", title: "Alpha",
                       firstSeen: rebuild + 0.001, modified: rebuild - 300 * 86_400)
        seedMovieTimed(conn, relPath: "M/B.mkv", title: "Bravo",
                       firstSeen: rebuild + 0.002, modified: rebuild - 86_400)
        seedMovieTimed(conn, relPath: "M/C.mkv", title: "Charlie",
                       firstSeen: rebuild + 0.003, modified: rebuild - 100 * 86_400)

        let titles = makeQueries(conn).latest(limit: 10).map(\.title)
        XCTAssertEqual(titles, ["Bravo", "Charlie", "Alpha"])
    }

    /// Identical on every read. Ordering that depends on the order SQLite returns
    /// rows in makes Recently Added visibly reshuffle whenever Home reloads.
    func testOrderingIsStableAcrossRepeatedReads() {
        let (conn, _) = openConnection()
        let now = Date().timeIntervalSince1970
        for index in 0..<12 {
            seedMovieTimed(conn, relPath: "M/\(index).mkv", title: "Film \(index)",
                           firstSeen: now, modified: now)
        }
        let queries = makeQueries(conn)
        let first = queries.latest(limit: 12).map(\.id)
        XCTAssertEqual(first, queries.latest(limit: 12).map(\.id))
        XCTAssertEqual(first.count, 12)
    }

    /// Series are ranked the same way, and against movies, so one merged row can
    /// hold both without either kind clumping.
    func testSeriesAndMoviesInterleaveByTheSameRule() {
        let (conn, _) = openConnection()
        let now = Date().timeIntervalSince1970
        seedMovieTimed(conn, relPath: "M/Old.mkv", title: "Old Movie",
                       firstSeen: now - 30 * 86_400, modified: now - 30 * 86_400)
        XCTAssertTrue(conn.exec("""
            INSERT INTO assets(
              rel_path, basename, size, modified_at, first_seen_at, last_scan,
              kind, library, title, sort_title, series_title, series_key, season, episode)
            VALUES('TV/S/E1.mkv', 'base', 10, \(now), \(now), 1,
              'episode', 'tv', 'Ep 1', 'ep 1', 'New Show', 'new-show', 1, 1);
            """))

        let titles = makeQueries(conn).latest(limit: 10).map(\.title)
        XCTAssertEqual(titles.first, "New Show", "the newer discovery leads regardless of kind")
    }

    func testLatestCardsExposeTitleDiscoveryDatesWithoutChangingSourceOrder() {
        let (conn, url) = openConnection()
        defer { try? FileManager.default.removeItem(at: url) }
        seedMovieTimed(conn, relPath: "M/A.mkv", title: "Alpha", firstSeen: 600, modified: 600)
        seedMovieTimed(conn, relPath: "M/B.mkv", title: "Alpha", firstSeen: 1_800, modified: 1_800)
        seedEpisode(conn, relPath: "S/E1.mkv", seriesKey: "show", seriesTitle: "Zulu", season: 1, episode: 1, firstSeen: 300)
        seedEpisode(conn, relPath: "S/E2.mkv", seriesKey: "show", seriesTitle: "Zulu", season: 1, episode: 2, firstSeen: 1_200)
        let queries = makeQueries(conn)
        let items = queries.latest(limit: 10)
        XCTAssertEqual(queries.latest(limit: 1, libraries: [.movies]).map(\.title), ["Alpha"])
        XCTAssertEqual(queries.latest(limit: 1, libraries: [.tv]).map(\.title), ["Zulu"])
        XCTAssertTrue(queries.latest(limit: 1, libraries: [.anime]).isEmpty)
        XCTAssertEqual(items.map(\.title), ["Zulu", "Alpha"])
        XCTAssertEqual(items.map { $0.librarySortValues?.dateAdded?.timeIntervalSince1970 }, [300, 600])
        for direction in [SortDirection.ascending, .descending] {
            let sorted = HomeContentQuery(sort: .init(field: .dateAdded, direction: direction)).applying(to: items)
            XCTAssertEqual(sorted.map(\.title), direction == .ascending ? ["Zulu", "Alpha"] : ["Alpha", "Zulu"])
        }

        // MARK: - empty / counts
    }

    func testEmptyCatalog() {
        let (conn, _) = openConnection()
        let q = makeQueries(conn)
        XCTAssertTrue(q.isEmpty())
        XCTAssertEqual(q.movieCount(), 0)
        XCTAssertEqual(q.seriesCount(in: .tv), 0)
        let counts = q.libraryCounts()
        XCTAssertEqual(counts.movies, 0)
        XCTAssertEqual(counts.tvSeries, 0)
        XCTAssertEqual(counts.animeSeries, 0)
    }

    func testMovieAndSeriesCounts() {
        let (conn, _) = openConnection()
        seedMovie(conn, relPath: "Movies/A.mkv", title: "Alpha")
        seedMovie(conn, relPath: "Movies/B.mkv", title: "Beta")
        seedEpisode(conn, relPath: "TV/Show/S01E01.mkv", seriesKey: "show", seriesTitle: "Show", season: 1, episode: 1)
        seedEpisode(conn, relPath: "TV/Show/S01E02.mkv", seriesKey: "show", seriesTitle: "Show", season: 1, episode: 2)
        let q = makeQueries(conn)
        XCTAssertFalse(q.isEmpty())
        XCTAssertEqual(q.movieCount(), 2)
        XCTAssertEqual(q.seriesCount(in: .tv), 1)
        let counts = q.libraryCounts()
        XCTAssertEqual(counts.movies, 2)
        XCTAssertEqual(counts.tvSeries, 1)
    }

    // MARK: - item building

    func testMoviesGridAndItemLookup() {
        let (conn, _) = openConnection()
        seedMovie(conn, relPath: "Movies/Alpha.mkv", title: "Alpha")
        let q = makeQueries(conn)
        let movies = q.movies(offset: 0, limit: 50)
        XCTAssertEqual(movies.count, 1)
        XCTAssertEqual(movies.first?.title, "Alpha")
        // Resolve the same movie by its file id and its logical movie id.
        let byFile = q.item(id: ShareCatalogID.file("Movies/Alpha.mkv"))
        XCTAssertNotNil(byFile)
        let byMovie = q.item(id: movies[0].id)
        XCTAssertNotNil(byMovie)
    }

    func testSeriesSeasonsAndEpisodes() {
        let (conn, _) = openConnection()
        seedEpisode(conn, relPath: "TV/Show/S01E01.mkv", seriesKey: "show", seriesTitle: "Show", season: 1, episode: 1)
        seedEpisode(conn, relPath: "TV/Show/S01E02.mkv", seriesKey: "show", seriesTitle: "Show", season: 1, episode: 2)
        let q = makeQueries(conn)
        let series = q.series(in: .tv, offset: 0, limit: 50)
        XCTAssertEqual(series.count, 1)
        let seasons = q.seasons(seriesKey: "show")
        XCTAssertEqual(seasons.count, 1)
        let eps = q.episodes(seriesKey: "show", season: 1)
        XCTAssertEqual(eps.count, 2)
    }

    func testMovieGridHonorsEverySortWithStablePaging() {
        let (conn, _) = openConnection()
        seedMovie(conn, relPath: "Movies/Alpha.mkv", title: "Alpha", firstSeen: 30, year: 2001)
        seedMovie(conn, relPath: "Movies/Beta.mkv", title: "Beta", firstSeen: 10, year: 2003)
        seedMovie(conn, relPath: "Movies/Gamma.mkv", title: "Gamma", firstSeen: 20, year: 2002)
        seedMovie(conn, relPath: "Movies/Delta.mkv", title: "Delta", firstSeen: 40, year: nil)

        let alpha = ShareCatalogID.file("Movies/Alpha.mkv")
        let beta = ShareCatalogID.file("Movies/Beta.mkv")
        let gamma = ShareCatalogID.file("Movies/Gamma.mkv")
        seedLocalField(conn, itemID: alpha, field: .sortTitle, valueJSON: #""zulu""#)
        seedLocalField(conn, itemID: alpha, field: .premiereDate, valueJSON: #""2010-01-01""#)
        seedLocalField(conn, itemID: alpha, field: .runtime, valueJSON: "100")
        seedEnrichmentRuntime(conn, itemID: beta, runtime: 300)
        seedLocalField(conn, itemID: gamma, field: .runtime, valueJSON: "200")
        seedLocalField(conn, itemID: alpha, field: .ratings, valueJSON: ratingsJSON(8))
        seedLocalField(conn, itemID: beta, field: .ratings, valueJSON: ratingsJSON(6))
        seedLocalField(conn, itemID: gamma, field: .ratings, valueJSON: ratingsJSON(9))

        let queries = makeQueries(conn)
        XCTAssertEqual(
            movieTitles(queries, field: .name, direction: .ascending),
            ["Beta", "Delta", "Gamma", "Alpha"]
        )
        XCTAssertEqual(
            movieTitles(queries, field: .name, direction: .descending),
            ["Alpha", "Gamma", "Delta", "Beta"]
        )
        XCTAssertEqual(
            movieTitles(queries, field: .dateAdded, direction: .descending),
            ["Delta", "Alpha", "Gamma", "Beta"]
        )
        XCTAssertEqual(
            movieTitles(queries, field: .dateAdded, direction: .ascending),
            ["Beta", "Gamma", "Alpha", "Delta"]
        )
        XCTAssertEqual(
            movieTitles(queries, field: .releaseDate, direction: .descending),
            ["Alpha", "Beta", "Gamma", "Delta"]
        )
        XCTAssertEqual(
            movieTitles(queries, field: .releaseDate, direction: .ascending),
            ["Gamma", "Beta", "Alpha", "Delta"]
        )
        XCTAssertEqual(
            movieTitles(queries, field: .communityRating, direction: .descending),
            ["Gamma", "Alpha", "Beta", "Delta"]
        )
        XCTAssertEqual(
            movieTitles(queries, field: .communityRating, direction: .ascending),
            ["Beta", "Alpha", "Gamma", "Delta"]
        )
        XCTAssertEqual(
            movieTitles(queries, field: .runtime, direction: .descending),
            ["Beta", "Gamma", "Alpha", "Delta"]
        )
        XCTAssertEqual(
            movieTitles(queries, field: .runtime, direction: .ascending),
            ["Alpha", "Gamma", "Beta", "Delta"]
        )
        XCTAssertEqual(
            queries.movies(offset: 0, limit: 20).map(\.id),
            queries.movies(offset: 0, limit: 20, sort: .default).map(\.id)
        )

        let random = CoreModels.SortDescriptor(field: .random, direction: .descending)
        let first = queries.movies(offset: 0, limit: 20, sort: random).map(\.id)
        let second = queries.movies(offset: 0, limit: 20, sort: random).map(\.id)
        let paged = stride(from: 0, to: 4, by: 2).flatMap {
            queries.movies(offset: $0, limit: 2, sort: random).map(\.id)
        }
        XCTAssertEqual(first, second)
        XCTAssertEqual(paged, first)
        XCTAssertEqual(Set(first).count, 4)
    }

    func testLastEpisodeDateAddedPagesSeriesByLatestFirstSeenNotShowAge() {
        let (conn, _) = openConnection()
        seedSeries(conn, key: "old", title: "Old", firstSeen: 10, year: 1990)
        seedSeries(conn, key: "new", title: "New", firstSeen: 20, year: 2020)
        seedEpisode(conn, relPath: "TV/old/S01E02.mkv", seriesKey: "old", seriesTitle: "Old",
                    season: 1, episode: 2, firstSeen: 30)
        seedEpisode(conn, relPath: "TV/new/S01E01-4K.mkv", seriesKey: "new", seriesTitle: "New",
                    season: 1, episode: 1, firstSeen: 40)
        let queries = makeQueries(conn)
        XCTAssertEqual(seriesTitles(queries, field: .dateAdded, direction: .descending), ["New", "Old"])
        for direction in SortDirection.allCases {
            let sort = CoreModels.SortDescriptor(field: .lastEpisodeDateAdded, direction: direction)
            let items = (0..<2).flatMap { queries.series(in: .tv, offset: $0, limit: 1, sort: sort) }
            XCTAssertEqual(items.map(\.title), direction == .ascending ? ["New", "Old"] : ["Old", "New"])
            let old = items.first { $0.title == "Old" }
            XCTAssertEqual(old?.librarySortValues?.dateAdded?.timeIntervalSince1970, 10)
            XCTAssertEqual(old?.librarySortValues?.lastEpisodeDateAdded?.timeIntervalSince1970, 30)
        }
    }

    func testSeriesGridHonorsStoredSortFields() {
        let (conn, _) = openConnection()
        seedSeries(conn, key: "alpha", title: "Alpha", firstSeen: 30, year: 2001)
        seedSeries(conn, key: "beta", title: "Beta", firstSeen: 10, year: 2003)
        seedSeries(conn, key: "gamma", title: "Gamma", firstSeen: 20, year: 2002)
        seedSeries(conn, key: "delta", title: "Delta", firstSeen: 40, year: nil)

        let alpha = ShareCatalogID.series("alpha")
        let beta = ShareCatalogID.series("beta")
        let gamma = ShareCatalogID.series("gamma")
        seedLocalField(conn, itemID: alpha, field: .sortTitle, valueJSON: #""zulu""#)
        seedLocalField(conn, itemID: alpha, field: .premiereDate, valueJSON: #""2010-01-01""#)
        seedLocalField(conn, itemID: alpha, field: .runtime, valueJSON: "100")
        seedEnrichmentRuntime(conn, itemID: beta, runtime: 300)
        seedLocalField(conn, itemID: gamma, field: .runtime, valueJSON: "200")
        seedLocalField(conn, itemID: alpha, field: .ratings, valueJSON: ratingsJSON(8))
        seedLocalField(conn, itemID: beta, field: .ratings, valueJSON: ratingsJSON(6))
        seedLocalField(conn, itemID: gamma, field: .ratings, valueJSON: ratingsJSON(9))

        let queries = makeQueries(conn)
        XCTAssertEqual(
            seriesTitles(queries, field: .name, direction: .ascending),
            ["Beta", "Delta", "Gamma", "Alpha"]
        )
        XCTAssertEqual(
            seriesTitles(queries, field: .dateAdded, direction: .descending),
            ["Delta", "Alpha", "Gamma", "Beta"]
        )
        XCTAssertEqual(
            seriesTitles(queries, field: .releaseDate, direction: .descending),
            ["Alpha", "Beta", "Gamma", "Delta"]
        )
        XCTAssertEqual(
            seriesTitles(queries, field: .communityRating, direction: .descending),
            ["Gamma", "Alpha", "Beta", "Delta"]
        )
        XCTAssertEqual(
            seriesTitles(queries, field: .runtime, direction: .descending),
            ["Beta", "Gamma", "Alpha", "Delta"]
        )

        let random = CoreModels.SortDescriptor(field: .random, direction: .ascending)
        let full = queries.series(in: .tv, offset: 0, limit: 20, sort: random).map(\.id)
        let paged = stride(from: 0, to: 4, by: 2).flatMap {
            queries.series(in: .tv, offset: $0, limit: 2, sort: random).map(\.id)
        }
        XCTAssertEqual(paged, full)
        XCTAssertEqual(Set(full).count, 4)
    }

    private func movieTitles(
        _ queries: CatalogReadQueries,
        field: SortField,
        direction: SortDirection
    ) -> [String] {
        queries.movies(
            offset: 0,
            limit: 20,
            sort: CoreModels.SortDescriptor(field: field, direction: direction)
        ).map(\.title)
    }

    private func seriesTitles(
        _ queries: CatalogReadQueries,
        field: SortField,
        direction: SortDirection
    ) -> [String] {
        queries.series(
            in: .tv,
            offset: 0,
            limit: 20,
            sort: CoreModels.SortDescriptor(field: field, direction: direction)
        ).map(\.title)
    }

    private func ratingsJSON(_ value: Double) -> String {
        """
        [{"source":"imdb","value":\(value),"max":10,"votes":100,"isDefault":true}]
        """
    }

    func testSearchAndLatest() {
        let (conn, _) = openConnection()
        seedMovie(conn, relPath: "Movies/Alpha.mkv", title: "Alpha", firstSeen: 10)
        seedEpisode(conn, relPath: "TV/Show/S01E01.mkv", seriesKey: "show", seriesTitle: "Beta Show", season: 1, episode: 1, firstSeen: 20)
        let q = makeQueries(conn)
        XCTAssertFalse(q.latest(limit: 10).isEmpty)
        XCTAssertEqual(q.search(query: "Alpha", limit: 10).first?.title, "Alpha")
        XCTAssertFalse(q.search(query: "Beta", limit: 10).isEmpty)
    }

    func testCreditSearchChecksStoredNamesAndLibraryBeforeTakingLimit() {
        let (conn, _) = openConnection()
        seedMovie(conn, relPath: "Movies/Work.mkv", title: "Work")
        seedMovie(conn, relPath: "Movies/Other.mkv", title: "Other")
        seedSeries(conn, key: "hidden", title: "Hidden", firstSeen: 3, year: nil)
        XCTAssertTrue(conn.exec("""
            INSERT INTO enrichment(item_id, cast_json, enriched_at, enrich_version) VALUES
              ('movie:work','[{"id":"42","name":"Alex Rivera","kind":"Director"}]',1,1),
              ('movie:other','[{"id":"12","name":"Someone Else","role":"Alex Rivera"}]',2,1),
              ('series:hidden','[{"id":"42","name":"Alex Rivera"}]',3,1);
            """))
        let hits = makeQueries(conn).itemsWithPerson(id: nil, name: "Riv", limit: 1, searchLibraries: [.movies])
        XCTAssertEqual(hits.map(\.title), ["Work"])
        XCTAssertEqual(hits.first?.people.first?.name, "Alex Rivera")
    }

    // MARK: - canonical id folding / asset existence

    func testCanonicalItemIDFoldsMovieFileToLogicalMovie() {
        let (conn, _) = openConnection()
        seedMovie(conn, relPath: "Movies/Alpha.mkv", title: "Alpha")
        let q = makeQueries(conn)
        let canonical = q.canonicalItemID(ShareCatalogID.file("Movies/Alpha.mkv"))
        XCTAssertTrue(canonical.hasPrefix("movie:"), "expected a logical movie id, got \(canonical)")
        XCTAssertTrue(q.containsFileAsset(id: ShareCatalogID.file("Movies/Alpha.mkv")))
        XCTAssertFalse(q.containsFileAsset(id: ShareCatalogID.file("Movies/Missing.mkv")))
    }

    // MARK: - LocalMetadataPresence memo contract

    func testLocalMetadataPresenceMemoLazilyPopulatesAndIsShared() {
        let (conn, _) = openConnection()
        seedMovie(conn, relPath: "Movies/Alpha.mkv", title: "Alpha")
        let presence = LocalMetadataPresence()
        XCTAssertNil(presence.cached, "memo starts unresolved")
        let q = makeQueries(conn, presence: presence)
        // A read that overlays local metadata resolves the shared memo box exactly once.
        _ = q.movies(offset: 0, limit: 50)
        XCTAssertEqual(presence.cached, false, "no local metadata rows exist → memo resolves to false")
        // Invalidation (as the store's write paths do) resets the shared box.
        presence.cached = nil
        _ = q.movies(offset: 0, limit: 50)
        XCTAssertEqual(presence.cached, false)
    }
}
