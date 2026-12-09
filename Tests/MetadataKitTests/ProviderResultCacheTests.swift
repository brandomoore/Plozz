import XCTest
import CoreModels
@testable import MetadataKit

/// A provider that records how many times it actually ran, to prove caching.
private final class CountingProvider: MetadataEnrichmentProvider, @unchecked Sendable {
    let id: MetadataSource
    let capabilities: Set<MetadataCapability> = [.canonicalText]
    let policy: ProviderPolicy
    private let output: MetadataEnrichment
    private let lock = NSLock()
    private var _calls = 0

    init(id: MetadataSource, version: Int, output: MetadataEnrichment) {
        self.id = id
        self.policy = ProviderPolicy(version: version)
        self.output = output
    }

    func enrich(_ query: MetadataQuery, missing: Set<MetadataField>) async -> MetadataEnrichment {
        lock.lock(); _calls += 1; lock.unlock()
        return output
    }

    var calls: Int { lock.lock(); defer { lock.unlock() }; return _calls }
}

final class ProviderResultCacheTests: XCTestCase {
    func testDistinctPositiveAndNegativeResultsStayWithinSharedBudget() async {
        let cache = ProviderResultCache(maxEntries: 64)
        for index in 0..<512 {
            await cache.store(
                index.isMultiple(of: 2) ? sourced("result-\(index)", .tvdb) : nil,
                source: index.isMultiple(of: 2) ? .tvdb : .tmdb,
                version: 1, requestKey: "request-\(index)",
                credential: "fixture-\(index % 4)"
            )
            let count = await cache.count
            XCTAssertEqual(count, min(index + 1, 64))
        }
        for index in 0..<4 {
            await cache.invalidate(credential: "fixture-\(index)")
        }
        let remaining = await cache.count
        XCTAssertEqual(remaining, 0)
    }

    private func query(title: String = "Item") -> MetadataQuery {
        MetadataQuery(
            contentType: .movie, kind: .movie, title: title, alternateTitle: nil, year: 2020,
            seasonNumber: nil, episodeNumber: nil, animeIDs: AnimeIDs(), providerIDs: [:]
        )
    }

    private func sourced(_ s: String, _ src: MetadataSource) -> MetadataEnrichment {
        MetadataEnrichment(overview: SourcedValue(value: s, source: src))
    }

    func testSecondCallIsServedFromCache() async {
        let counting = CountingProvider(id: .tvdb, version: 1, output: sourced("x", .tvdb))
        let cache = ProviderResultCache()
        let cached = CachedEnrichmentProvider(base: counting, cache: cache)

        _ = await cached.enrich(query(), missing: [.overview])
        _ = await cached.enrich(query(), missing: [.overview])
        XCTAssertEqual(counting.calls, 1, "The second identical request must hit the cache")
    }

    func testNegativeResultIsCached() async {
        let counting = CountingProvider(id: .tvdb, version: 1, output: MetadataEnrichment())
        let cache = ProviderResultCache()
        let cached = CachedEnrichmentProvider(base: counting, cache: cache)

        let first = await cached.enrich(query(), missing: [.overview])
        let second = await cached.enrich(query(), missing: [.overview])
        XCTAssertTrue(first.isEmpty)
        XCTAssertTrue(second.isEmpty)
        XCTAssertEqual(counting.calls, 1, "A negative (empty) result is remembered too")
    }

    func testNamespaceIsolationBySource() async {
        let cache = ProviderResultCache()
        await cache.store(sourced("a", .tvdb), source: .tvdb, version: 1, requestKey: "k")
        // A different source with the same request key is a different entry.
        let miss = await cache.cached(source: .tmdb, version: 1, requestKey: "k")
        let hit = await cache.cached(source: .tvdb, version: 1, requestKey: "k")
        XCTAssertNil(miss)
        XCTAssertNotNil(hit)
    }

    func testVersionBumpInvalidatesOnlyThatProvider() async {
        let cache = ProviderResultCache()
        await cache.store(sourced("a", .tvdb), source: .tvdb, version: 1, requestKey: "k")
        await cache.store(sourced("b", .tmdb), source: .tmdb, version: 1, requestKey: "k")
        // Reading TheTVDB at a new version is a miss (policy/version change), while
        // TMDb at its unchanged version still hits.
        let tvdbNewVersion = await cache.cached(source: .tvdb, version: 2, requestKey: "k")
        let tmdbSame = await cache.cached(source: .tmdb, version: 1, requestKey: "k")
        XCTAssertNil(tvdbNewVersion)
        XCTAssertNotNil(tmdbSame)
    }

    func testInvalidateNegativesOnlyDropsNegatives() async {
        let cache = ProviderResultCache()
        await cache.store(sourced("pos", .tvdb), source: .tvdb, version: 1, requestKey: "positive")
        await cache.store(nil, source: .tvdb, version: 1, requestKey: "negative")

        await cache.invalidateNegatives(source: .tvdb, version: 1)

        let positive = await cache.cached(source: .tvdb, version: 1, requestKey: "positive")
        let negative = await cache.cached(source: .tvdb, version: 1, requestKey: "negative")
        XCTAssertNotNil(positive)
        XCTAssertNil(negative, "Recovery clears this provider's negatives immediately")
    }

    func testDifferentMissingSetsAreNotConflated() async {
        let counting = CountingProvider(id: .tvdb, version: 1, output: sourced("x", .tvdb))
        let cache = ProviderResultCache()
        let cached = CachedEnrichmentProvider(base: counting, cache: cache)

        _ = await cached.enrich(query(), missing: [.overview])
        _ = await cached.enrich(query(), missing: [.overview, .posterURL])
        XCTAssertEqual(counting.calls, 2, "A wider request must not be served a narrower cached result")
    }

    func testCacheIdentityIncludesEveryKnownNamespaceWithoutDependingOnAliases() {
        func key(_ ids: [String: String]) -> String {
            let query = MetadataQuery(MediaItem(id: "movie", title: "Item", kind: .movie, providerIDs: ids))
            return CachedEnrichmentProvider.requestKey(query: query, missing: [.directors, .genres], source: .tvdb)
        }

        let original = key(["AniList": "1"])
        let identified = key(["AniList": "1", "Imdb": "tt0111161"])
        XCTAssertNotEqual(original, identified)
        XCTAssertNotEqual(identified, key(["AniList": "1", "Imdb": "tt0109830", "Tmdb": "13"]))
        XCTAssertEqual(identified, key(["IMDb ID": " TT0111161 ", "anilistid": "01"]))
    }

    func testCorrectedEpisodeEvidenceBypassesOnlyTheFuzzyTVDBResult() async {
        let plain = MetadataQuery(MediaItem(id: "series:harbor", title: "Harbor", kind: .series))
        let corrected = plain.offering(episodeHints: [.init(season: 2, episode: 3, title: "Platform 9")], titleAlternates: [])
        for (source, expected) in [(MetadataSource.tvdb, 2), (.tmdb, 1)] {
            let provider = CountingProvider(id: source, version: 1, output: sourced("show", source))
            let cached = CachedEnrichmentProvider(base: provider, cache: ProviderResultCache())
            for input in [plain, corrected, corrected] {
                _ = await cached.enrich(input, missing: [.overview])
            }
            XCTAssertEqual(provider.calls, expected)
        }
    }

    func testCalendarResultsExpireWithoutExpiringOrdinaryMetadata() async {
        for resilient in [false, true] {
            for output in [sourced("schedule", .tvmaze), MetadataEnrichment()] {
                let clock = MutableClock(Date(timeIntervalSince1970: 1000))
                let cache = ProviderResultCache(now: { clock.value })
                let base = CountingProvider(id: .tvmaze, version: 1, output: output)
                let provider: any MetadataEnrichmentProvider = resilient
                    ? ResilientEnrichmentProvider(base: base, breaker: ProviderCircuitBreaker(), cache: cache)
                    : CachedEnrichmentProvider(base: base, cache: cache)
                let calendar = query().forScheduleStarting(at: clock.value)
                for _ in 0..<2 {
                    _ = await provider.enrich(calendar, missing: [.nextAiringEpisode])
                    _ = await provider.enrich(query(), missing: [.overview])
                }
                XCTAssertEqual(base.calls, 2)
                clock.value = clock.value.addingTimeInterval(6 * 60 * 60 - 1)
                _ = await provider.enrich(calendar, missing: [.nextAiringEpisode])
                XCTAssertEqual(base.calls, 2)
                clock.value = clock.value.addingTimeInterval(1)
                _ = await provider.enrich(calendar, missing: [.nextAiringEpisode])
                _ = await provider.enrich(query(), missing: [.overview])
                XCTAssertEqual(base.calls, 3, "Only the calendar must be refetched after six hours")
            }
        }
    }

    func testExpiryIsHonored() async {
        let clock = MutableClock(Date(timeIntervalSince1970: 1000))
        let cache = ProviderResultCache(negativeTTL: 10, now: { clock.value })
        await cache.store(nil, source: .tvdb, version: 1, requestKey: "k")
        let fresh = await cache.cached(source: .tvdb, version: 1, requestKey: "k")
        XCTAssertNotNil(fresh)
        clock.value = Date(timeIntervalSince1970: 1011)
        let expired = await cache.cached(source: .tvdb, version: 1, requestKey: "k")
        XCTAssertNil(expired, "Expired entry is a miss")
    }
}

/// A tiny thread-safe mutable clock for the expiry test.
private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Date
    init(_ value: Date) { _value = value }
    var value: Date {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}
