import CoreModels
import Foundation
import MetadataKit
@testable import ProviderShare
import XCTest

private final class FakePipelineProvider: MetadataEnrichmentProvider, @unchecked Sendable {
    let id: MetadataSource
    let capabilities: Set<MetadataCapability>
    let policy: ProviderPolicy
    private let output: MetadataEnrichment
    private let health: ProviderHealth
    private let lock = NSLock()
    private var _lastMissing: Set<MetadataField> = []
    private var _lastQuery: MetadataQuery?
    private var _calls = 0

    init(
        id: MetadataSource,
        capabilities: Set<MetadataCapability>,
        output: MetadataEnrichment,
        health: ProviderHealth = .ok
    ) {
        self.id = id
        self.capabilities = capabilities
        self.output = output
        self.health = health
        self.policy = ProviderPolicy()
    }

    func enrich(_ query: MetadataQuery, missing: Set<MetadataField>) async -> MetadataEnrichment {
        await enrichReporting(query, missing: missing).enrichment
    }

    func enrichReporting(_ query: MetadataQuery, missing: Set<MetadataField>) async -> ProviderResponse {
        lock.lock(); _lastMissing = missing; _lastQuery = query; _calls += 1; lock.unlock()
        return ProviderResponse(enrichment: output, health: health)
    }

    var lastMissing: Set<MetadataField> { lock.lock(); defer { lock.unlock() }; return _lastMissing }
    var lastQuery: MetadataQuery? { lock.lock(); defer { lock.unlock() }; return _lastQuery }
    var calls: Int { lock.lock(); defer { lock.unlock() }; return _calls }
}

final class PipelineShareResolverTests: XCTestCase {
    func testDatedShareSeriesKeepsItsPremiereYearThroughTheProviderBoundary() async {
        for (title, original, remake) in [("Dark Matter", 2015, 2024), ("Scrubs", 2001, 2026)] {
            let http = MetadataDiscoveryHTTPClient { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.path, "/search/shows")
                let hits = [original, remake].map { year in
                    """
                    {"show":{"id":\(year),"name":"\(title)","premiered":"\(year)-01-01",
                    "summary":"\(title) \(year)","image":{"original":"https://art.test/\(year).jpg"},
                    "externals":{"thetvdb":\(year)}}}
                    """
                }
                return (Data("[\(hits.joined(separator: ","))]".utf8),
                        try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
            }
            let tvmaze = TVmazeEnrichmentProvider(client: TVmazeClient(http: http))
            let resolver = PipelineShareResolver(pipeline: .init(providers: [tvmaze], config: flatConfig([.tvmaze])))
            for year in [remake, original, 1990] {
                let record = await resolver.resolve(.init(itemID: "series:\(year)", title: title, year: year,
                                                          isMovie: false, isAnime: false))
                if year == 1990 {
                    XCTAssertFalse(record.isUsable, "Neither namesake matches this year")
                } else {
                    XCTAssertEqual(record.providerIDs["Tvdb"], String(year))
                    XCTAssertEqual(record.overview, "\(title) \(year)")
                    XCTAssertEqual(record.posterURL?.lastPathComponent, "\(year).jpg")
                }
            }
        }
    }

    func testRetainedResolverUsesLiveOrderAndNeverCallsNewlyDisabledProvider() async throws {
        let tvdbURL = try XCTUnwrap(URL(string: "https://art.example.test/tvdb.jpg"))
        let tmdbURL = try XCTUnwrap(URL(string: "https://art.example.test/tmdb.jpg"))
        let tvdb = FakePipelineProvider(
            id: .tvdb, capabilities: [.poster],
            output: .init(posterURL: .init(value: tvdbURL, source: .tvdb))
        )
        let tmdb = FakePipelineProvider(
            id: .tmdb, capabilities: [.poster],
            output: .init(posterURL: .init(value: tmdbURL, source: .tmdb))
        )
        let config = LivePipelineConfig(flatConfig([.tvdb, .tmdb]))
        let resolver = PipelineShareResolver(makePipeline: {
            MetadataEnrichmentPipeline(providers: [tvdb, tmdb], config: config.load())
        })
        let first = await resolver.resolve(request(title: "First", knownProviderIDs: ["Tvdb": "known-show"]))
        XCTAssertEqual(first.posterURL, tvdbURL)
        XCTAssertEqual(tvdb.lastQuery?.providerIDs.providerID(.tvdb), "known-show")

        config.save(flatConfig([.tmdb, .tvdb]))
        let reordered = await resolver.resolve(request(title: "Second"))
        XCTAssertEqual(reordered.posterURL, tmdbURL)
        let callsBeforeDisable = tmdb.calls

        var disabled = flatConfig([.tmdb, .tvdb])
        disabled.disabledSources = [.tmdb]
        config.save(disabled)
        let afterDisable = await resolver.resolve(request(title: "Third"))
        XCTAssertEqual(afterDisable.posterURL, tvdbURL)
        XCTAssertEqual(afterDisable.provenance[.posterURL]?.source, .tvdb)
        XCTAssertEqual(tmdb.calls, callsBeforeDisable, "Filtering projected URLs must not hide a disabled request.")
    }

    private func flatConfig(_ order: [MetadataSource]) -> MetadataEnrichmentConfig {
        MetadataEnrichmentConfig(order: order, priority: MetadataPriorityPolicy(rules: []))
    }

    private final class LivePipelineConfig: @unchecked Sendable {
        private let lock = NSLock()
        private var value: MetadataEnrichmentConfig
        init(_ value: MetadataEnrichmentConfig) { self.value = value }
        func load() -> MetadataEnrichmentConfig { lock.lock(); defer { lock.unlock() }; return value }
        func save(_ value: MetadataEnrichmentConfig) { lock.lock(); self.value = value; lock.unlock() }
    }

    private func request(
        title: String = "Fixture",
        isMovie: Bool = true,
        isAnime: Bool = false,
        knownProviderIDs: [String: String] = [:]
    ) -> ShareEnrichRequest {
        ShareEnrichRequest(
            itemID: "item-1", title: title, year: 2016, isMovie: isMovie,
            isAnime: isAnime, knownProviderIDs: knownProviderIDs
        )
    }

    func testBareMovieResolvesTheTVDBMetadataWithProvenance() async {
        let tvdb = FakePipelineProvider(
            id: .tvdb,
            capabilities: [.externalIDs, .canonicalText, .poster, .backdrop],
            output: MetadataEnrichment(
                externalIDs: [
                    "Tvdb": SourcedValue(value: "555", source: .tvdb),
                    "Imdb": SourcedValue(value: "tt9", source: .tvdb),
                ],
                overview: SourcedValue(value: "A movie.", source: .tvdb),
                genres: SourcedValue(value: ["Sci-Fi"], source: .tvdb),
                posterURL: SourcedValue(value: URL(string: "https://p/p.jpg")!, source: .tvdb),
                backdropCandidates: [SourcedValue(value: URL(string: "https://b/b.jpg")!, source: .tvdb)]
            )
        )
        let pipeline = MetadataEnrichmentPipeline(providers: [tvdb], config: flatConfig([.tvdb]))
        let resolver = PipelineShareResolver(pipeline: pipeline)

        let record = await resolver.resolve(request())

        XCTAssertEqual(record.providerIDs["Tvdb"], "555")
        XCTAssertEqual(record.providerIDs["Imdb"], "tt9")
        XCTAssertEqual(record.overview, "A movie.")
        XCTAssertEqual(record.genres, ["Sci-Fi"])
        XCTAssertEqual(record.posterURL, URL(string: "https://p/p.jpg"))
        XCTAssertEqual(record.backdropURL, URL(string: "https://b/b.jpg"))
        XCTAssertTrue(record.isUsable)
        XCTAssertEqual(record.provenance[.overview]?.source, .tvdb)
        XCTAssertEqual(record.provenance[.providerID("Tvdb")]?.source, .tvdb)
    }

    func testCrewIsSavedWithTheCast() async {
        func person(_ name: String, _ kind: String) -> MediaPerson { MediaPerson(id: name, name: name, kind: kind) }
        let writers = (1...12).map { person("Writer \($0)", "Writer") }
        let tmdb = FakePipelineProvider(
            id: .tmdb,
            capabilities: [.canonicalText, .cast],
            output: MetadataEnrichment(
                cast: SourcedValue(value: [person("Alex", "Actor")], source: .tmdb),
                directors: SourcedValue(value: [person("Sam", "Director")], source: .tmdb),
                writers: SourcedValue(value: writers, source: .tmdb)
            )
        )
        let resolver = PipelineShareResolver(pipeline: .init(providers: [tmdb], config: flatConfig([.tmdb])))

        let record = await resolver.resolve(request())

        XCTAssertEqual(record.cast.map(\.name), ["Alex", "Sam"] + writers.prefix(10).map(\.name))
        XCTAssertEqual(record.provenance[.cast]?.source, .tmdb)
    }

    func testKnownIDsAreSeededAsPresentAndThreadedIntoTheQuery() async {
        let tvdb = FakePipelineProvider(
            id: .tvdb,
            capabilities: [.externalIDs, .canonicalText, .poster, .backdrop],
            output: MetadataEnrichment(overview: SourcedValue(value: "x", source: .tvdb))
        )
        let pipeline = MetadataEnrichmentPipeline(providers: [tvdb], config: flatConfig([.tvdb]))
        let resolver = PipelineShareResolver(pipeline: pipeline)

        _ = await resolver.resolve(request(knownProviderIDs: ["tvdb": "12345"]))

        XCTAssertFalse(tvdb.lastMissing.contains(.providerID("Tvdb")))
        XCTAssertEqual(tvdb.lastQuery?.providerIDs.providerID(.tvdb), "12345")
    }

    func testAnimeGetsTheTVDBIdentityAndAniListArt() async {
        let tvdb = FakePipelineProvider(
            id: .tvdb,
            capabilities: [.externalIDs, .canonicalText],
            output: MetadataEnrichment(externalIDs: ["Tvdb": SourcedValue(value: "111", source: .tvdb)])
        )
        let anilist = FakePipelineProvider(
            id: .anilist,
            capabilities: [.externalIDs, .score, .poster, .backdrop],
            output: MetadataEnrichment(
                externalIDs: ["AniList": SourcedValue(value: "21", source: .anilist)],
                posterURL: SourcedValue(value: URL(string: "https://a/cover.jpg")!, source: .anilist),
                backdropCandidates: [SourcedValue(value: URL(string: "https://a/banner.jpg")!, source: .anilist)]
            )
        )
        let pipeline = MetadataEnrichmentPipeline(providers: [anilist, tvdb], config: flatConfig([.anilist, .tvdb]))
        let resolver = PipelineShareResolver(pipeline: pipeline)

        let record = await resolver.resolve(request(isMovie: false, isAnime: true))

        XCTAssertEqual(record.providerIDs["Tvdb"], "111")
        XCTAssertEqual(record.providerIDs["AniList"], "21")
        XCTAssertEqual(record.posterURL, URL(string: "https://a/cover.jpg"))
        XCTAssertEqual(record.provenance[.posterURL]?.source, .anilist)
    }

    func testTotalOutageDegradesToAnUnusableRecord() async {
        let downTVDB = ResilientEnrichmentProvider(
            base: FakePipelineProvider(
                id: .tvdb,
                capabilities: [.externalIDs, .canonicalText, .poster, .backdrop],
                output: MetadataEnrichment(),
                health: .failure(.transient)
            ),
            breaker: ProviderCircuitBreaker(),
            cache: ProviderResultCache()
        )
        let pipeline = MetadataEnrichmentPipeline(providers: [downTVDB], config: flatConfig([.tvdb]))
        let resolver = PipelineShareResolver(pipeline: pipeline)

        let record = await resolver.resolve(request())
        XCTAssertFalse(record.isUsable, "A total outage yields an unusable record (retried later), not a poisoned blank")
    }
}
