import XCTest
import CoreModels
import CoreNetworking
import CoreUI
import MetadataKit
import RatingsService
import Observation
@testable import FeatureHome
@testable import FeatureHomeCore

private final class ServerRatingsFakeProvider: FakeMediaProvider, ServerRatingsProviding, @unchecked Sendable {
    var serverRatingsHandler: (@Sendable (MediaItem) async throws -> [ExternalRating]?)?

    func serverRatings(for item: MediaItem) async throws -> [ExternalRating]? {
        try await serverRatingsHandler?(item)
    }
}

private final class SeriesResumeFakeProvider: FakeMediaProvider, SeriesResumeProviding, @unchecked Sendable {
    var resumeHandler: (@Sendable (String) async throws -> MediaItem?)?

    func resumeEpisode(inSeries seriesID: String) async throws -> MediaItem? {
        try await resumeHandler?(seriesID)
    }
}

private actor RelatedSearchAttempts {
    private var count = 0
    func next() -> Int { count += 1; return count }
}

private struct DetailRecommendations: RelatedTitlesProviding {
    let id: MetadataSource = .tmdb
    let isEnabled = true
    let operation: @Sendable () async -> [RelatedTitle]
    func relatedTitles(for query: MetadataQuery, limit: Int) async -> [RelatedTitle] { await operation() }
}

@MainActor
final class ItemDetailViewModelTests: XCTestCase {
    func testNumberedTrackerWatchRespectsSeriesOrderingWhenEpisodeOmitsIt() async throws {
        let history = TrackerWatchHistory(enabled: true)
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer", observations: [
            .init(recordID: "watch", kind: .episode,
                  identities: [.external(source: "series-tmdb:s1e2", value: "100"),
                               .external(source: "tmdb:s1e2", value: "200")],
                  season: 1, episode: 2, requiresExactEpisodeIdentity: true, fact: .watched(at: nil))
        ], expectedCount: 1)])
        for ordering in [EpisodeOrdering.dvd, .absolute, .aired] {
            var show = series("show")
            show.providerIDs = ["Tmdb": "100"]
            show.episodeOrdering = ordering
            let provider = FakeMediaProvider(allItems: [show])
            provider.trackerWatchHistory = history
            provider.childrenByParent = [
                "show": [season("s1", "Season 1")],
                "s1": [MediaItem(id: "e", title: "Episode", kind: .episode, seasonNumber: 1, episodeNumber: 2)]
            ]
            let vm = ItemDetailViewModel(provider: provider, itemID: show.id)
            defer { vm.suspendEnrichment() }
            await vm.load()
            await vm.loadEpisodes(for: "s1")
            let episode = try XCTUnwrap(vm.seasonEpisodes["s1"]?.first)
            XCTAssertEqual(episode.isPlayed, ordering == .aired, "\(ordering)")
        }
    }

    func testTrackerHistoryReprojectsSeedAndEveryPlaybackSourceWithoutLosingFavorites() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let provider = FakeMediaProvider(allItems: [])
        provider.trackerWatchHistory = history
        let refs = ["first", "second"].map {
            MediaSourceRef(accountID: $0, itemID: "m", resumePosition: 42, isPlayed: true)
        }
        var movie = MediaItem(id: "m", title: "Movie", kind: .movie, runtime: 600, resumePosition: 42,
                              isPlayed: true, providerIDs: ["TMDb": "12"], sourceAccountID: "first")
        movie.sources = refs
        let detail = ItemDetailViewModel(provider: provider, itemID: movie.id, initialItem: movie,
                                        sourceAccountID: "first", initialSources: refs)
        XCTAssertFalse(try XCTUnwrap(detail.state.value).item.isPlayed)
        XCTAssertTrue(detail.playbackSources.allSatisfy { $0.resumePosition == nil && !$0.hasBeenPlayed })
        detail.applyWatchedState(.init(itemIDs: [movie.id], played: true, favorite: true, resumePosition: 50))
        XCTAssertEqual(detail.state.value?.item.isFavorite, true)
        XCTAssertNil(detail.state.value?.item.resumePosition)
        history.replace(snapshots: [try TrackerHistorySnapshot(trackerID: "trakt", connectionID: "viewer", observations: [
            .init(recordID: "resumed", kind: .movie, identities: [.external(source: "tmdb", value: "12")],
                  fact: .resume(seconds: 60, runtime: 600, updatedAt: nil))
        ], expectedCount: 1)])
        await waitUntil { detail.state.value?.item.resumePosition == 60 }
        XCTAssertEqual(detail.playbackSources.map(\.resumePosition), [60, 60])
    }

    func testArtworkWaitsForAuthoritativeItemButNotChildren() async {
        let itemStarted = expectation(description: "Native detail started")
        let childrenStarted = expectation(description: "Children started")
        let itemGate = AsyncGate()
        let childrenGate = AsyncGate()
        let seed = MediaItem(id: "artwork-series", title: "Series", kind: .series)
        var authoritative = seed
        authoritative.backdropURL = URL(string: "https://example.test/curated.jpg")
        let provider = FakeMediaProvider(allItems: [authoritative])
        provider.itemGate = [seed.id: { itemStarted.fulfill(); await itemGate.wait() }]
        provider.childrenGate = [seed.id: { _ in childrenStarted.fulfill(); await childrenGate.wait() }]
        let vm = ItemDetailViewModel(
            provider: provider, itemID: seed.id, initialItem: seed, onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        let task = Task { await vm.load() }
        await fulfillment(of: [itemStarted], timeout: 2)
        XCTAssertFalse(vm.artworkSourceIsReady)
        XCTAssertNotNil(vm.state.value, "The page remains usable while only artwork waits.")
        itemGate.open()
        await fulfillment(of: [childrenStarted], timeout: 2)
        XCTAssertTrue(vm.artworkSourceIsReady)
        XCTAssertEqual(vm.state.value?.item.backdropURL, authoritative.backdropURL)
        XCTAssertEqual(vm.state.value?.childrenLoaded, false)
        childrenGate.open()
        await task.value
    }

    func testRecommendationsOverlapPrimaryDetailWithoutStartingLibrarySearches() async {
        let primaryStarted = expectation(description: "Primary request started")
        let recommendationsStarted = expectation(description: "Recommendations started before primary completes")
        let searched = expectation(description: "Library search after primary completes")
        let release = AsyncGate()
        let seed = MediaItem(id: "seed", title: "Seed", kind: .movie, providerIDs: ["Tmdb": "999"])
        let copy = MediaItem(id: "copy", title: "Related", kind: .movie, providerIDs: ["Tmdb": "1"])
        let searchStarted = LockedFlag()
        let provider = FakeMediaProvider(allItems: [seed])
        provider.itemGate = [seed.id: { primaryStarted.fulfill(); await release.wait() }]
        let loader = RelatedTitlesLoader(
            resolver: .init(providers: [DetailRecommendations {
                recommendationsStarted.fulfill()
                return [.init(title: "Related", kind: .movie, providerIDs: ["Tmdb": "1"], source: .tmdb)]
            }]),
            store: RelatedTitlesStore(directory: nil), search: { _, _ in
                searchStarted.set(); searched.fulfill(); return [copy]
            }
        )
        let vm = ItemDetailViewModel(
            provider: provider, itemID: seed.id, initialItem: seed,
            onlineTrailerResolver: { _ in [] }, relatedTitlesLoader: loader
        )
        defer { vm.suspendEnrichment() }
        let task = Task { await vm.load() }
        await fulfillment(of: [primaryStarted, recommendationsStarted], timeout: 2)
        let searchedEarly = searchStarted.value
        let entriesEarly = loader.entries
        release.open()
        await task.value
        await fulfillment(of: [searched], timeout: 2)
        XCTAssertFalse(searchedEarly)
        XCTAssertTrue(entriesEarly.isEmpty)
    }

    func testRelatedDoesNotWaitForSeriesChildren() async {
        let childrenStarted = expectation(description: "Children request started")
        let relatedStarted = expectation(description: "Related resolves while children are pending")
        let release = AsyncGate()
        let seed = MediaItem(id: "series", title: "Series", kind: .series, providerIDs: ["Tmdb": "999"])
        let provider = FakeMediaProvider(allItems: [seed])
        provider.childrenByParent = [seed.id: []]
        provider.childrenGate = [seed.id: { _ in childrenStarted.fulfill(); await release.wait() }]
        let loader = RelatedTitlesLoader(
            resolver: .init(providers: [DetailRecommendations {
                [.init(title: "Related", kind: .series, providerIDs: ["Tmdb": "1"], source: .tmdb)]
            }]),
            store: RelatedTitlesStore(directory: nil), search: { _, _ in relatedStarted.fulfill(); return [] }
        )
        let vm = ItemDetailViewModel(
            provider: provider, itemID: seed.id, initialItem: seed,
            onlineTrailerResolver: { _ in [] }, relatedTitlesLoader: loader
        )
        defer { vm.suspendEnrichment() }
        let task = Task { await vm.load() }
        await fulfillment(of: [childrenStarted, relatedStarted], timeout: 2)
        let childrenLoadedEarly = vm.state.value?.childrenLoaded
        release.open()
        await task.value
        XCTAssertEqual(childrenLoadedEarly, false)
        XCTAssertEqual(vm.state.value?.childrenLoaded, true)
    }

    func testFailedPrimaryDetailCancelsUnconsumedRecommendations() async {
        let started = AsyncGate()
        let cancelled = expectation(description: "Preparation cancelled after primary failure")
        let seed = MediaItem(id: "missing", title: "Missing", kind: .movie, providerIDs: ["Tmdb": "999"])
        let provider = FakeMediaProvider(allItems: [])
        provider.itemGate = [seed.id: { await started.wait() }]
        let loader = RelatedTitlesLoader(
            resolver: .init(providers: [DetailRecommendations {
                started.open()
                do { try await Task.sleep(for: .seconds(30)) }
                catch { cancelled.fulfill() }
                return []
            }]),
            store: RelatedTitlesStore(directory: nil),
            search: { _, _ in XCTFail("No library work after primary failure"); return [] }
        )
        let vm = ItemDetailViewModel(
            provider: provider, itemID: seed.id, initialItem: seed,
            onlineTrailerResolver: { _ in [] }, relatedTitlesLoader: loader
        )
        defer { vm.suspendEnrichment() }
        await vm.load()
        await fulfillment(of: [cancelled], timeout: 2)
        XCTAssertFalse(loader.hasResolved)
        XCTAssertTrue(loader.entries.isEmpty)
    }

    func testLeavingAndReturningDetailCancelsAndResumesRelatedSearches() async throws {
        let started = expectation(description: "Related search started")
        let cancelled = expectation(description: "Related search cancelled")
        let resumed = expectation(description: "Related search resumed")
        let calls = RelatedSearchAttempts()
        let seed = MediaItem(id: "seed", title: "Seed", kind: .movie, providerIDs: ["Tmdb": "1"])
        let copy = MediaItem(id: "related", title: "Related", kind: .movie, providerIDs: ["Tmdb": "2"])
        let store = RelatedTitlesStore(directory: nil)
        await store.store(.init(
            seedKey: MetadataQuery(seed).seriesScoped.enrichmentCacheKey,
            titles: [.init(title: "Related", kind: .movie, providerIDs: ["Tmdb": "2"], source: .tmdb)],
            refreshedAt: Date()
        ))
        let loader = RelatedTitlesLoader(
            resolver: .init(providers: []), store: store, search: { _, _ in
                if await calls.next() == 1 {
                    started.fulfill()
                    do { try await Task.sleep(for: .seconds(30)) }
                    catch { cancelled.fulfill(); return [] }
                }
                resumed.fulfill()
                return [copy]
            }
        )
        let vm = ItemDetailViewModel(
            provider: FakeMediaProvider(allItems: [seed]), itemID: seed.id,
            ratingsProvider: CapturingDiscoveryRatingsProvider(),
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(), relatedTitlesLoader: loader
        )
        defer { vm.suspendEnrichment() }
        await vm.load()
        await fulfillment(of: [started], timeout: 1)
        vm.suspendEnrichment()
        await fulfillment(of: [cancelled], timeout: 1)
        XCTAssertFalse(loader.hasResolved)
        vm.resumeEnrichmentIfNeeded()
        await fulfillment(of: [resumed], timeout: 1)
        let deadline = ContinuousClock.now + .seconds(1)
        while !loader.hasResolved, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(loader.hasResolved)
        XCTAssertEqual(loader.entries.map(\.item.id), [copy.id])
    }

    func testServerRatingsDoNotDelayDetailLoadOrReplaceContentWithAPlaceholder() async {
        let native = ExternalRating(source: .community, value: 7, scale: .outOfTen)
        let supplied = ExternalRating(source: .imdb, value: 8.7, scale: .outOfTen)
        let item = MediaItem(id: "movie", title: "Immediate title", kind: .movie, ratings: [native])
        let started = AsyncGate()
        let release = AsyncGate()
        let provider = ServerRatingsFakeProvider(allItems: [item])
        provider.serverRatingsHandler = { _ in
            started.open()
            await release.wait()
            return [supplied]
        }

        let external = CapturingDiscoveryRatingsProvider()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id, ratingsProvider: external,
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        let returned = expectation(description: "Detail load returns without optional metadata")
        let load = Task { await vm.load(); returned.fulfill() }
        await started.wait()
        await fulfillment(of: [returned], timeout: 1)
        XCTAssertEqual(vm.state.value?.item.title, item.title)
        XCTAssertEqual(vm.state.value?.item.ratings, [native])
        XCTAssertNil(external.seenItem)
        release.open()
        await load.value
        await vm.waitForServerRatings()
        XCTAssertEqual(vm.state.value?.item.ratings, [supplied])
        XCTAssertEqual(vm.state.value?.item.usesProviderRatings, true)
        XCTAssertNil(external.seenItem, "A supplied set must not initiate client-side rating lookups.")
        vm.suspendEnrichment()
    }

    func testMissingServerRatingsUseExistingFallbackWithoutHoldingLoadOpen() async {
        let item = MediaItem(id: "movie", title: "Title", kind: .movie)
        let release = AsyncGate()
        let provider = ServerRatingsFakeProvider(allItems: [item])
        provider.serverRatingsHandler = { _ in await release.wait(); return nil }
        let external = CapturingDiscoveryRatingsProvider()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id, ratingsProvider: external, sourceAccountID: "ratings-account",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        let returned = expectation(description: "Detail load returns with a missing server rating response pending")
        let load = Task { await vm.load(); returned.fulfill() }
        await fulfillment(of: [returned], timeout: 1)
        XCTAssertEqual(vm.state.value?.item.title, item.title)
        XCTAssertNil(external.seenItem)
        release.open()
        await load.value
        await vm.waitForServerRatings()
        XCTAssertEqual(external.seenItem?.id, item.id)
        XCTAssertEqual(external.seenItem?.sourceAccountID, "ratings-account")
        XCTAssertFalse(vm.state.value?.item.ratings.isEmpty ?? true)
        vm.suspendEnrichment()
    }

    func testLeavingDetailCancelsOptionalServerMetadataAndDoesNotFetchFallback() async {
        let item = MediaItem(id: "movie", title: "Title", kind: .movie)
        let started = expectation(description: "Optional request started")
        let cancelled = expectation(description: "Optional request cancelled")
        let provider = ServerRatingsFakeProvider(allItems: [item])
        provider.serverRatingsHandler = { _ in
            started.fulfill()
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                cancelled.fulfill()
                throw error
            }
            return nil
        }
        let external = CapturingDiscoveryRatingsProvider()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id, ratingsProvider: external,
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        await vm.load()
        await fulfillment(of: [started], timeout: 1)
        vm.suspendEnrichment()
        await fulfillment(of: [cancelled], timeout: 1)
        XCTAssertNil(external.seenItem)
        XCTAssertEqual(vm.state.value?.item.usesProviderRatings, false)
    }

    func testMoviePointerRequiresLiveInventoryBeforeOfferingPlay() async throws {
        let seed = MediaItem(id: "film", title: "Film", kind: .movie)
        var pointer = seed
        pointer.filePresentationEvidence = .streamPointer("r1")
        let provider = FakeMediaProvider(allItems: [pointer])
        provider.playbackInventoryRequiresEnrichment = true
        let event = TitleReleaseEvent(kind: .theatrical, date: Date().addingTimeInterval(86400), regionCode: "US")
        let vm = ItemDetailViewModel(provider: provider, itemID: seed.id, initialItem: seed,
                                     movieAvailabilityResolver: { _, region in
                                         ExternalTitleAvailability(regionCode: region, releaseEvents: [event])
                                     }, availabilityRegionCode: "US",
                                     sourceAccountID: "server", onlineTrailerResolver: { _ in [] })
        defer { vm.suspendEnrichment() }
        XCTAssertEqual(vm.movieStreamCheck(for: seed), .checking)
        await vm.load()
        let item = try XCTUnwrap(vm.state.value?.item)
        XCTAssertEqual(vm.movieStreamCheck(for: item), .checking)
        XCTAssertNil(vm.movieStreamCheck(for: item.taggingSource("other")))
        XCTAssertNil(vm.movieStreamCheck(for: seed), "Ordinary files do not need a second lookup.")
        provider.playbackItemHandler = { _ in throw URLError(.timedOut) }
        await vm.checkMovieStreams(for: item)
        XCTAssertEqual(vm.movieStreamCheck(for: item), .failed)
        await vm.loadUnavailableMovieRelease(for: item)
        XCTAssertNil(vm.unavailableMovieRelease)
        XCTAssertFalse(vm.hasNoPlaybackStreams(for: item))
        provider.playbackItemHandler = { _ in throw StreamingQualityError.noStreams }
        await vm.checkMovieStreams(for: item)
        XCTAssertTrue(vm.hasNoPlaybackStreams(for: item))
        XCTAssertEqual(vm.movieStreamCheck(for: item), .unavailable)
        await vm.loadUnavailableMovieRelease(for: item)
        XCTAssertEqual(vm.unavailableMovieRelease?.releaseEvents, [event])
        provider.playbackItemHandler = { _ in
            var available = seed
            available.filePresentationEvidence = .resolved("r1")
            available.versions = [.init(id: "real")]
            return available
        }
        await vm.retryPlaybackInventory(for: item)
        let available = try XCTUnwrap(vm.state.value?.item)
        XCTAssertFalse(vm.hasNoPlaybackStreams(for: available))
        XCTAssertNil(vm.movieStreamCheck(for: available))
        XCTAssertNil(vm.unavailableMovieRelease)
        XCTAssertEqual(available.versions.map(\.id), ["real"])
    }

    func testConfirmedNoStreamsReplacesStaleInventoryAndExplicitRetryCanRecover() async throws {
        for isEpisode in [false, true] {
            let root = MediaItem(id: "root", title: "Title", kind: isEpisode ? .series : .movie)
            let target = isEpisode ? MediaItem(id: "episode", title: "Episode", kind: .episode) : root
            var available = target
            available.versions = [.init(id: "4k"), .init(id: "hd")]
            let resolved = available
            let provider = FakeMediaProvider(allItems: isEpisode ? [root, target] : [root])
            provider.childrenByParent = ["root": []]
            provider.playbackInventoryRequiresEnrichment = true
            provider.playbackItemHandler = { _ in throw StreamingQualityError.noStreams }
            let vm = ItemDetailViewModel(
                provider: provider, itemID: root.id, sourceAccountID: "server",
                onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
                trailerCache: TrailerResolutionCache()
            )
            await vm.load()
            XCTAssertFalse(vm.hasNoPlaybackStreams(for: target), "Browsing must not discover playback sources.")
            do { _ = try await vm.loadPlaybackVersions(for: target); XCTFail("Expected no streams.") }
            catch { XCTAssertEqual(error as? StreamingQualityError, .noStreams) }
            XCTAssertFalse(vm.hasNoPlaybackStreams(for: target.taggingSource("other")))
            XCTAssertTrue(vm.episodeWithEnrichedBadges(available).versions.isEmpty)
            provider.playbackItemHandler = { _ in throw URLError(.timedOut) }
            await vm.retryPlaybackInventory(for: target)
            XCTAssertNotNil(vm.playbackInventoryRetryError, "An explicit retry must surface its network failure.")
            XCTAssertTrue(vm.hasNoPlaybackStreams(for: target), "A timeout does not replace the last confirmed inventory.")

            let entered = AsyncGate()
            let release = AsyncGate()
            let calls = LockedCounter()
            provider.playbackItemHandler = { _ in
                _ = calls.increment()
                entered.open()
                await release.wait()
                return resolved
            }

            _ = await EnrichmentScheduler.shared.bumpGeneration()
            let retry = Task { await vm.retryPlaybackInventory(for: target) }
            await entered.wait()
            XCTAssertTrue(vm.isRetryingPlaybackInventory(for: target))
            XCTAssertNil(vm.playbackInventoryRetryError)
            await vm.retryPlaybackInventory(for: target)
            XCTAssertEqual(calls.value, 1, "Coalesce repeat taps; do not negotiate or start playback.")
            release.open()
            await retry.value
            XCTAssertFalse(vm.hasNoPlaybackStreams(for: target))
            XCTAssertFalse(vm.isRetryingPlaybackInventory(for: target))
            let displayed = isEpisode ? vm.episodeWithEnrichedBadges(target) : vm.state.value?.item
            XCTAssertEqual(displayed?.versions, resolved.versions)
            vm.suspendEnrichment()
        }
    }

    func testFailedInventoryIsNotTreatedAsConfirmedNoStreams() async {
        let errors: [any Error] = [URLError(.timedOut), AppError.invalidResponse, StreamingQualityError.sourceUnavailable]
        for error in errors {
            let root = series("show")
            let target = episode("episode", number: 1)
            let provider = FakeMediaProvider(allItems: [root])
            provider.playbackInventoryRequiresEnrichment = true
            provider.playbackItemHandler = { _ in throw error }
            let vm = ItemDetailViewModel(provider: provider, itemID: root.id)
            await vm.load()
            do { _ = try await vm.loadPlaybackVersions(for: target); XCTFail("Expected inventory failure.") }
            catch { }
            XCTAssertFalse(vm.hasNoPlaybackStreams(for: target))
            vm.suspendEnrichment()
        }
    }

    func testNoStreamsAndLateRetryAreScopedToTheSelectedServer() async {
        let item = MediaItem(id: "same", title: "Movie", kind: .movie)
        let provider = FakeMediaProvider(allItems: [item])
        provider.playbackInventoryRequiresEnrichment = true
        provider.playbackItemHandler = { _ in throw StreamingQualityError.noStreams }
        let other = FakeMediaProvider(allItems: [item])
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id, sourceAccountID: "first",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            initialSources: [.init(accountID: "first", itemID: item.id), .init(accountID: "second", itemID: item.id)],
            alternateProviderResolver: { _ in other }
        )
        await vm.load()
        do { _ = try await vm.loadPlaybackVersions(for: item); XCTFail("Expected no streams.") }
        catch { XCTAssertEqual(error as? StreamingQualityError, .noStreams) }
        let entered = AsyncGate()
        let release = AsyncGate()
        provider.playbackItemHandler = { _ in
            entered.open()
            await release.wait()
            throw StreamingQualityError.noStreams
        }
        let retry = Task { await vm.retryPlaybackInventory(for: item) }
        await entered.wait()
        await vm.switchToSource(accountID: "second")
        release.open()
        await retry.value
        XCTAssertFalse(vm.hasNoPlaybackStreams(for: item))
        XCTAssertFalse(vm.isRetryingPlaybackInventory(for: item))
        XCTAssertNil(vm.playbackInventoryRetryError)
        vm.suspendEnrichment()
    }

    func testExplicitInventoryUpdatesDetailMenuWithoutBlockingHeroOrLosingToDiscovery() async throws {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, sourceAccountID: "account")
        var resolved = item
        resolved.versions = [.init(id: "hd"), .init(id: "4k")]
        let inventory = resolved
        let entered = AsyncGate()
        let release = AsyncGate()
        let discoveryRelease = AsyncGate()
        let primary = MediaSourceRef(accountID: "account", itemID: item.id, kind: .movie)
        let alternate = MediaSourceRef(
            accountID: "account", itemID: "alternate", kind: .movie, versions: [.init(id: "alternate-file")]
        )
        let provider = FakeMediaProvider(allItems: [item])
        provider.playbackInventoryRequiresEnrichment = true
        provider.playbackItemHandler = { _ in
            entered.open()
            await release.wait()
            return inventory
        }
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id,
            sourceAccountID: "account",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            crossServerSourceResolver: { _ in
                await discoveryRelease.wait()
                return CrossServerSourceResolution(sources: [primary, alternate])
            }
        )
        defer {
            release.open()
            discoveryRelease.open()
            vm.suspendEnrichment()
        }
        await vm.load()
        XCTAssertNotNil(vm.playbackVersionsLoader(for: item), "Explicit inventory loading remains available to callers.")
        let lookup = Task { try await vm.loadPlaybackVersions(for: item) }
        await entered.wait()
        XCTAssertEqual(vm.state.value?.item.title, "Movie")
        XCTAssertEqual(vm.state.value?.item.versions, [])
        release.open()
        _ = try await lookup.value
        await waitUntil { vm.state.value?.item.versions.count == 2 }
        discoveryRelease.open()
        await waitUntil { vm.sources.count == 2 }
        let displayed = try XCTUnwrap(vm.state.value?.item)
        let versions = DetailPlaybackSelection.versions(for: displayed, sources: vm.sources, activeAccountID: "account")
        XCTAssertEqual(Set(versions.compactMap(\.playbackMediaSourceID)), ["hd", "4k", "alternate-file"])
    }

    func testSuspendedDetailCannotPublishLateInventoryOrAutomaticallyRetryOnReturn() async throws {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, sourceAccountID: "account")
        var resolved = item
        resolved.versions = [.init(id: "hd"), .init(id: "4k")]
        let inventory = resolved
        let entered = AsyncGate()
        let release = AsyncGate()
        let returned = AsyncGate()
        let calls = LockedCounter()
        let provider = FakeMediaProvider(allItems: [item])
        provider.playbackInventoryRequiresEnrichment = true
        provider.playbackItemHandler = { _ in
            let call = calls.increment()
            entered.open()
            await release.wait()
            if call == 1 { returned.open() }
            return inventory
        }
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id, sourceAccountID: "account",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        await vm.load()
        XCTAssertEqual(calls.value, 0)
        let lookup = Task { try await vm.loadPlaybackVersions(for: item) }
        await entered.wait()
        vm.suspendEnrichment()
        lookup.cancel()
        release.open()
        await returned.wait()
        do { _ = try await lookup.value; XCTFail("Suspended detail must reject a late response.") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(vm.state.value?.item.versions, [])
        vm.resumeEnrichmentIfNeeded()
        XCTAssertEqual(calls.value, 1, "Returning to a detail must not repeat source discovery.")
        _ = try await vm.loadPlaybackVersions(for: item)
        XCTAssertEqual(calls.value, 2)
        vm.suspendEnrichment()
    }

    func testExplicitVersionPickerDiscoversLazySameAccountAlternateFiles() async throws {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, sourceAccountID: "account")
        let source = MediaSourceRef(accountID: "account", itemID: item.id, kind: .movie)
        let alternate = MediaSourceRef(accountID: "account", itemID: "alternate", kind: .movie)
        let provider = FakeMediaProvider(allItems: [item])
        let calls = LockedCounter()
        provider.playbackInventoryRequiresEnrichment = true
        provider.playbackItemHandler = { id in
            _ = calls.increment()
            return MediaItem(
                id: id, title: "Movie", kind: .movie, sourceAccountID: "account",
                versions: [.init(id: "\(id)-hd"), .init(id: "\(id)-4k")]
            )
        }
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id, sourceAccountID: "account",
            initialSources: [source, alternate]
        )
        await vm.load()
        XCTAssertEqual(calls.value, 0)
        let loader = try XCTUnwrap(vm.playbackVersionsLoader(for: item))
        let versions = try await loader.load()
        XCTAssertEqual(calls.value, 2)
        XCTAssertEqual(Set(versions.compactMap(\.playbackMediaSourceID)),
                       ["movie-hd", "movie-4k", "alternate-hd", "alternate-4k"])
        XCTAssertEqual(Set(versions.compactMap(\.sourceItemID)), ["movie", "alternate"])
        vm.suspendEnrichment()
    }

    func testLateAlternateMetadataKeepsDiscoveredFilesWhileUpdatingWatchState() async throws {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, sourceAccountID: "account")
        var alternateItem = MediaItem(id: "alternate", title: "Movie", kind: .movie, sourceAccountID: "account")
        alternateItem.resumePosition = 91
        let entered = AsyncGate()
        let release = AsyncGate()
        let metadata = FakeMediaProvider(allItems: [alternateItem])
        metadata.itemGate = ["alternate": { entered.open(); await release.wait() }]
        let provider = FakeMediaProvider(allItems: [item])
        provider.playbackInventoryRequiresEnrichment = true
        provider.playbackItemHandler = { id in
            MediaItem(
                id: id, title: "Movie", kind: .movie, sourceAccountID: "account",
                versions: [.init(id: "\(id)-hd"), .init(id: "\(id)-4k")]
            )
        }
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id, sourceAccountID: "account",
            initialSources: [.init(accountID: "account", itemID: item.id, kind: .movie),
                             .init(accountID: "account", itemID: "alternate", kind: .movie)],
            alternateProviderResolver: { _ in metadata }
        )
        await vm.load()
        await entered.wait()
        _ = try await vm.loadPlaybackVersions(for: item)
        release.open()
        await waitUntil { vm.sources.first { $0.itemID == "alternate" }?.resumePosition == 91 }
        XCTAssertEqual(vm.sources.first { $0.itemID == "alternate" }?.versions.map(\.id),
                       ["alternate-hd", "alternate-4k"])
        vm.suspendEnrichment()
    }

    func testOnlyUnreachableServersAreMarkedOffline() async throws {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, sourceAccountID: "account")
        let alternates = FakeMediaProvider(allItems: [])
        alternates.itemErrors = [
            "down": .serverUnreachable, "gone": .notFound, "signed-out": .unauthorized, "stopped": .cancelled
        ]
        let ids = ["gone", "signed-out", "stopped", "down"]
        let vm = ItemDetailViewModel(
            provider: FakeMediaProvider(allItems: [item]), itemID: item.id, sourceAccountID: "account",
            initialSources: [.init(accountID: "account", itemID: item.id, kind: .movie)]
                + ids.map { .init(accountID: $0, itemID: $0, kind: .movie) },
            alternateProviderResolver: { _ in alternates }
        )
        await vm.load()
        await waitUntil { !vm.unreachableSourceAccountIDs.isEmpty }
        XCTAssertEqual(vm.unreachableSourceAccountIDs, ["down"], "Offline servers cannot be selected")
        vm.suspendEnrichment()
    }

    func testLatePassiveEpisodeMetadataCannotEraseExplicitInventory() async throws {
        let root = series("show")
        let item = MediaItem(id: "episode", title: "Episode", kind: .episode, sourceAccountID: "account")
        let provider = FakeMediaProvider(allItems: [root, item])
        provider.childrenByParent = ["show": []]
        provider.playbackInventoryRequiresEnrichment = true
        let vm = ItemDetailViewModel(provider: provider, itemID: root.id, sourceAccountID: "account")
        await vm.load()
        let entered = AsyncGate()
        let release = AsyncGate()
        provider.itemGate = ["episode": {
            entered.open()
            await release.wait()
        }]
        provider.playbackItemHandler = { _ in
            var resolved = item
            resolved.versions = [.init(id: "hd"), .init(id: "4k")]
            resolved.mediaInfo = .init(video: .init(videoRangeType: "HDR10"))
            return resolved
        }
        let passive = Task { await vm.enrichEpisodeBadgesIfNeeded(item) }
        await entered.wait()
        _ = try await vm.loadPlaybackVersions(for: item)
        release.open()
        _ = await passive.value
        XCTAssertEqual(vm.episodeWithEnrichedBadges(item).versions.map(\.id), ["hd", "4k"])
        XCTAssertEqual(vm.episodeWithEnrichedBadges(item).technicalBadges.map(\.label), ["HDR10"])
        vm.suspendEnrichment()
    }

    func testReopenedHeroKeepsOnlyMatchingResolvedFileFactsWhileRefreshingProgress() async throws {
        var known = MediaItem(id: "movie", title: "Movie", kind: .movie, sourceAccountID: "account")
        known.mediaInfo = .init(video: .init(videoRangeType: "HDR10"))
        known.versions = [.init(id: "hdr", videoRange: "HDR10"), .init(id: "sdr", videoRange: "SDR"), .init(id: "unknown")]
        known.filePresentationEvidence = .resolved("viewer-revision")
        for match in [true, false] {
            var fresh = known
            fresh.versions = []
            fresh.mediaInfo = nil
            fresh.filePresentationEvidence = .catalog(match ? "viewer-revision" : "different-revision")
            fresh.resumePosition = 75
            let provider = FakeMediaProvider(allItems: [fresh], kind: .jellyfin)
            let vm = ItemDetailViewModel(provider: provider, itemID: fresh.id, initialItem: known,
                                         sourceAccountID: "account", onlineTrailerResolver: { _ in [] })
            await vm.load()
            let item = try XCTUnwrap(vm.state.value?.item)
            XCTAssertEqual(item.resumePosition, 75)
            XCTAssertEqual(item.versions.map(\.id), match ? ["hdr", "sdr", "unknown"] : [])
            if match {
                let hero = HeroPresentation(item: item, artworkStyle: .landscape, surface: .detail)
                for (id, labels) in [("sdr", ["SDR"]), ("hdr", ["HDR10"]), ("unknown", [])] {
                    let chosen = try XCTUnwrap(PlayerVersionSelection.selecting(id, in: item))
                    XCTAssertEqual(chosen.selectedVersionID, id)
                    let badges = HeroContentPolicy.fileBadges(
                        versions: item.versions, selectedID: id, itemBadges: item.technicalBadges
                    )
                    XCTAssertEqual(HeroContentPolicy.technicalBadges(focused: hero, root: hero, override: badges).map(\.label), labels)
                }
            }
            vm.suspendEnrichment()
        }
    }

    func testAllProvidersFillDetailGapsAfterHydrationWithoutReplacingServerCrew() async {
        for kind: ProviderKind in [.plex, .jellyfin, .emby, .silo, .mediaShare] {
            let director = MediaPerson(id: "server-director", name: "Server director", kind: "Director")
            let item = MediaItem(
                id: "movie", title: "Movie", kind: .movie, overview: "Server plot",
                people: [director], sourceAccountID: "account"
            )
            let provider = FakeMediaProvider(allItems: [item], kind: kind)
            let actor = MediaPerson(id: "tmdb:person:1", name: "Actor", kind: "Actor")
            let vm = ItemDetailViewModel(
                provider: provider, itemID: item.id,
                initialItem: MediaItem(id: item.id, title: item.title, kind: .movie),
                detailMetadataResolver: { hydrated in
                    XCTAssertEqual(hydrated.people, [director], "Do not judge gaps from the Home seed")
                    return MetadataEnrichment(
                        cast: .init(value: [actor], source: .tmdb),
                        studios: .init(value: ["Studio"], source: .tmdb)
                    )
                },
                sourceAccountID: "account",
                onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
                trailerCache: TrailerResolutionCache()
            )
            await vm.load()
            XCTAssertEqual(vm.state.value?.item.people, [director, actor], "\(kind)")
            XCTAssertEqual(vm.state.value?.item.studios, ["Studio"], "\(kind)")
            XCTAssertEqual(vm.state.value?.item.overview, "Server plot")
            vm.suspendEnrichment()
        }
    }

    func testFrenchNativeMetadataSurvivesEnglishSeedsAndExternalEnrichment() async throws {
        for kind: ProviderKind in [.jellyfin, .plex, .emby] {
            let show = MediaItem(
                id: "show-fr", title: "Titre FR", kind: .series, overview: "Description FR",
                genres: ["Genre FR"], allowsTitleBasedMetadataMatching: false, sourceAccountID: "account"
            )
            let episode = MediaItem(
                id: "episode-34-fr", title: "Episode 34 FR", kind: .episode,
                overview: "Description 34 FR", parentTitle: show.title,
                seasonNumber: 1, episodeNumber: 34, genres: ["Genre FR"], seriesID: show.id,
                allowsTitleBasedMetadataMatching: false, sourceAccountID: "account"
            )
            var stale = episode
            stale.title = "English episode"
            stale.overview = "English overview"
            stale.genres = ["English genre"]
            let provider = FakeMediaProvider(allItems: [show, episode], kind: kind, accountID: "account")
            let environment = DetailOpenEnvironment(
                resolveProvider: { _ in provider }, resolveOptionalProvider: { _ in provider },
                identitySources: { _ in [] }, crossServerSourceResolver: nil,
                detailMetadataResolver: { _ in
                    .init(
                        overview: .init(value: "English fallback", source: .tmdb),
                        genres: .init(value: ["English genre"], source: .tmdb)
                    )
                },
                metadataLanguage: "fr", onlineTrailerResolver: { _ in [] }
            )
            let routes = [
                (try environment.makeViewModel(for: show, libraryOrigin: nil), show),
                (try environment.makeSeriesContextViewModel(
                    seriesID: show.id, seed: stale, sourceAccountID: "account", originAccountID: nil
                ), show),
                (try environment.makeViewModel(for: stale, libraryOrigin: nil), episode)
            ]
            for (model, expected) in routes {
                defer { model.suspendEnrichment() }
                await model.load()
                let loaded = try XCTUnwrap(model.state.value?.item)
                XCTAssertEqual(loaded.title, expected.title, "\(kind)")
                XCTAssertEqual(loaded.overview, expected.overview, "\(kind)")
                XCTAssertEqual(loaded.genres, expected.genres, "\(kind)")
                XCTAssertEqual(loaded.id, expected.id)
                XCTAssertEqual(loaded.sourceAccountID, expected.sourceAccountID)
            }
        }
    }

    func testSearchLibraryAndStaleEpisodeEntriesResolveTheSameHydratedShowAndResume() async throws {
        let a = MediaItem(
            id: "show-a", title: "Titre FR", kind: .series, overview: "Description FR",
            genres: ["Animation"], providerIDs: ["Tmdb": "62211"],
            allowsTitleBasedMetadataMatching: false, sourceAccountID: "a"
        )
        var b = a
        b.id = "show-b"
        b.sourceAccountID = "b"
        b.overview = "Different server description"
        let current = MediaItem(
            id: "a-36", title: "Current", kind: .episode, seasonNumber: 1, episodeNumber: 36,
            seriesID: a.id, seasonID: "a-season", resumePosition: 90, sourceAccountID: "a"
        )
        let stale = MediaItem(
            id: "b-34", title: "Stale", kind: .episode, parentTitle: b.title,
            seasonNumber: 1, episodeNumber: 34, seriesID: b.id, seasonID: "b-season", sourceAccountID: "b"
        )
        let first = FakeMediaProvider(allItems: [a, current], accountID: "a")
        let second = FakeMediaProvider(allItems: [b, stale], accountID: "b")
        first.childrenByParent = [a.id: []]
        second.childrenByParent = [b.id: []]
        first.continueWatchingItems = [current]
        second.continueWatchingItems = [stale]
        let sources = [
            MediaSourceRef(accountID: "b", itemID: b.id, kind: .series, providerKind: .jellyfin),
            MediaSourceRef(accountID: "a", itemID: a.id, kind: .series, providerKind: .jellyfin),
        ]
        let environment = DetailOpenEnvironment(
            resolveProvider: { $0 == "b" ? second : first },
            resolveOptionalProvider: { $0 == "b" ? second : first },
            identitySources: { $0.providerIDs["Tmdb"] == "62211" ? sources : [] },
            crossServerSourceResolver: nil,
            continueWatchingSnapshot: { [stale] },
            metadataLanguage: "fr", onlineTrailerResolver: { _ in [] }
        )
        let models = [
            try environment.makeViewModel(for: a, libraryOrigin: nil),
            try environment.makeViewModel(for: b, libraryOrigin: "b"),
            try environment.makeSeriesContextViewModel(
                seriesID: b.id, seed: stale, sourceAccountID: "b", originAccountID: nil
            ),
        ]
        for model in models {
            defer { model.suspendEnrichment() }
            await model.load()
            let item = try XCTUnwrap(model.state.value?.item)
            XCTAssertEqual(item.id, a.id)
            XCTAssertEqual(item.sourceAccountID, "a")
            XCTAssertEqual(item.overview, a.overview)
            XCTAssertEqual(item.genres, a.genres)
            XCTAssertEqual(model.serverResumeEpisode?.id, current.id)
            XCTAssertEqual(model.serverResumeEpisode?.resumePosition, 90)
            XCTAssertNil(model.originSourceAccountID)
        }
    }

    func testRetainedLanguageChangeRejectsInflightEnglishAndReloadsNativeGaps() async {
        let native = MediaItem(id: "movie", title: "Movie", kind: .movie, sourceAccountID: "account")
        let provider = FakeMediaProvider(allItems: [native])
        let entered = AsyncGate()
        let release = AsyncGate()
        let model = ItemDetailViewModel(
            provider: provider, itemID: native.id, initialItem: native,
            detailMetadataResolver: { _ in
                entered.open()
                await release.wait()
                return .init(overview: .init(value: "English", source: .tmdb))
            },
            sourceAccountID: "account", onlineTrailerResolver: { _ in [] }
        )
        defer { model.suspendEnrichment() }
        let english = Task { await model.load() }
        await entered.wait()
        model.updateMetadataLanguage("fr_FR") { item in
            XCTAssertNil(item.overview, "Enriched English is not native server text")
            return .init(overview: .init(value: "Description FR", source: .tmdb))
        }
        await model.load()
        release.open()
        await english.value
        XCTAssertEqual(model.metadataLanguage, "fr-FR")
        XCTAssertEqual(model.state.value?.item.overview, "Description FR")
        model.updateMetadataLanguage("en") { item in
            XCTAssertNil(item.overview, "Prior French enrichment is not native either")
            return .init(overview: .init(value: "English", source: .tmdb))
        }
        await model.load()
        XCTAssertEqual(model.state.value?.item.overview, "English")
            }

    func testRetainedLanguageChangeKeepsSeasonLoadingAvailable() async throws {
        let show = series("show")
        let season = MediaItem(id: "season", title: "Season", kind: .season, seriesID: show.id)
        let episode = MediaItem(id: "episode", title: "Episode", kind: .episode, seriesID: show.id, seasonID: season.id)
        let provider = FakeMediaProvider(allItems: [show, season, episode])
        provider.childrenByParent = [show.id: [season], season.id: [episode]]
        let model = ItemDetailViewModel(
            provider: provider, itemID: show.id, initialItem: show,
            detailMetadataResolver: { _ in .init() }, sourceAccountID: "account",
            onlineTrailerResolver: { _ in [] }
        )
        defer { model.suspendEnrichment() }
        await model.load()
        await model.loadEpisodes(for: season.id)
        XCTAssertEqual(model.episodes(for: season.id)?.map(\.id), [episode.id])
        model.updateMetadataLanguage("fr")
        XCTAssertEqual(model.episodes(for: season.id)?.map(\.id), [episode.id])
        await model.load()
        XCTAssertEqual(model.episodes(for: season.id)?.map(\.id), [episode.id])
    }

    func testLanguageChangeDuringSourceSwitchNeverRetagsTheOldNativeItem() async {
        let a = MediaItem(id: "a-movie", title: "Movie", kind: .movie, sourceAccountID: "a")
        let b = MediaItem(id: "b-movie", title: "Movie", kind: .movie, sourceAccountID: "b")
        let first = FakeMediaProvider(allItems: [a], accountID: "a")
        let second = FakeMediaProvider(allItems: [b], accountID: "b")
        let model = ItemDetailViewModel(
            provider: first, itemID: a.id, initialItem: a,
            detailMetadataResolver: { _ in .init() }, sourceAccountID: "a",
            onlineTrailerResolver: { _ in [] },
            initialSources: [
                MediaSourceRef(accountID: "a", itemID: a.id),
                MediaSourceRef(accountID: "b", itemID: b.id)
            ],
            alternateProviderResolver: { $0 == "b" ? second : first }
        )
        defer { model.suspendEnrichment() }
        await model.load()
        model.suspendEnrichment()
        let entered = AsyncGate()
        let release = AsyncGate()
        second.itemGate = [b.id: { entered.open(); await release.wait() }]
        let switching = Task { await model.switchToSource(accountID: "b") }
        await entered.wait()
        model.updateMetadataLanguage("fr")
        XCTAssertNil(model.state.value, "The old native item cannot be displayed under the new account")
        release.open()
        await switching.value
        await model.load()
        XCTAssertEqual(model.state.value?.item.id, b.id)
        XCTAssertEqual(model.state.value?.item.sourceAccountID, "b")
    }

    func testLanguageReloadRestartsAnInterruptedSeasonRequestWithoutASelectionChange() async {
        let show = series("show")
        let season = MediaItem(id: "season", title: "Season", kind: .season, seriesID: show.id)
        let episode = MediaItem(id: "episode", title: "Episode", kind: .episode, seriesID: show.id, seasonID: season.id)
        let provider = FakeMediaProvider(allItems: [show, season, episode])
        provider.childrenByParent = [show.id: [season], season.id: [episode]]
        let entered = AsyncGate()
        let release = AsyncGate()
        provider.childrenGate = [season.id: { call in
            if call == 1 { entered.open(); await release.wait() }
        }]
        let model = ItemDetailViewModel(
            provider: provider, itemID: show.id, initialItem: show,
            detailMetadataResolver: { _ in .init() }, sourceAccountID: "account",
            onlineTrailerResolver: { _ in [] }
        )
        defer { model.suspendEnrichment() }
        await model.load()
        let oldLoad = Task { await model.loadEpisodes(for: season.id) }
        await entered.wait()
        model.updateMetadataLanguage("fr")
        await model.load()
        XCTAssertEqual(model.episodes(for: season.id)?.map(\.id), [episode.id])
        XCTAssertEqual(provider.childrenCallCount[season.id], 2)
        release.open()
        await oldLoad.value
        XCTAssertEqual(model.episodes(for: season.id)?.map(\.id), [episode.id])
    }

    func testOpeningHydrationRestoresCachedDetailButFailsClosedOnAuthorization() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("plozz-opening-snapshot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = DetailSnapshotCache(directory: directory)
        let native = MediaItem(
            id: "series", title: "Show", kind: .series, overview: "Cached description",
            sourceAccountID: "account"
        )
        let season = MediaItem(id: "season", title: "Season", kind: .season, seriesID: native.id)
        await cache.store(.init(item: native, children: [season]), for: "account|series")
        let provider = FakeMediaProvider(allItems: [native])
        let release = AsyncGate()
        var seed = native
        seed.overview = nil
        let model = ItemDetailViewModel(
            provider: provider, itemID: native.id, initialItem: seed,
            sourceAccountID: "account", onlineTrailerResolver: { _ in [] }, snapshotCache: cache,
            openingResolver: { await release.wait(); throw AppError.serverUnreachable }
        )
        defer { model.suspendEnrichment() }
        XCTAssertFalse(model.metadataIsReady, "A navigation seed is not hydrated detail.")
        let loading = Task { await model.load() }
        await waitUntil { model.state.value?.item.overview == native.overview }
        XCTAssertEqual(model.state.value?.children.map(\.id), [season.id])
        XCTAssertTrue(model.metadataIsReady, "Cached metadata must not wait for live resolution.")
        XCTAssertFalse(model.artworkSourceIsReady, "Metadata readiness must not choose an artwork source.")
        release.open()
        await loading.value
        XCTAssertEqual(model.state.value?.item.overview, native.overview)
        XCTAssertFalse(model.isTrailerLookupPending)

        let forbidden = ItemDetailViewModel(
            provider: provider, itemID: native.id, initialItem: native,
            sourceAccountID: "account", onlineTrailerResolver: { _ in [] }, snapshotCache: cache,
            openingResolver: { throw AppError.unauthorized }
        )
        defer { forbidden.suspendEnrichment() }
        await forbidden.load()
        guard case .failed(.unauthorized) = forbidden.state else {
            return XCTFail("Cached metadata must not mask an authorization failure")
        }
    }

    func testExplicitSeasonAndEpisodeKeepTheirOwnerDespiteCanonicalSourceRanking() async throws {
        let show = MediaItem(
            id: "b-show", title: "Show", kind: .series,
            providerIDs: ["Tmdb": "1"], sourceAccountID: "b"
        )
        let season = MediaItem(
            id: "b-season", title: "Season 2", kind: .season,
            seasonNumber: 2, seriesID: show.id, sourceAccountID: "b"
        )
        let episode = MediaItem(
            id: "b-episode", title: "Episode", kind: .episode,
            seasonNumber: 2, episodeNumber: 3, seriesID: show.id,
            seasonID: season.id, sourceAccountID: "b"
        )
        let provider = FakeMediaProvider(allItems: [show, season, episode], accountID: "b")
        let environment = DetailOpenEnvironment(
            resolveProvider: { account in
                XCTAssertEqual(account, "b")
                return provider
            },
            resolveOptionalProvider: { _ in provider },
            identitySources: { item in [
                MediaSourceRef(accountID: "a", itemID: "a-\(item.kind)", kind: item.kind, providerKind: .jellyfin)
            ] },
            crossServerSourceResolver: nil, onlineTrailerResolver: { _ in [] }
        )
        let models = [
            try environment.makeViewModel(for: episode, libraryOrigin: nil),
            try environment.makeSeriesContextViewModel(
                seriesID: show.id, seed: season, sourceAccountID: "b", originAccountID: nil
            )
        ]
        for model in models {
            defer { model.suspendEnrichment() }
            await model.load()
            XCTAssertEqual(model.state.value?.item.sourceAccountID, "b")
            XCTAssertEqual(model.originSourceAccountID, "b")
        }
        XCTAssertEqual(models[0].state.value?.item.id, episode.id)
        XCTAssertEqual(models[1].state.value?.item.id, show.id)
    }

    func testUntaggedLibrarySeedUsesItsOwnerThroughHydration() async throws {
        let native = MediaItem(id: "movie", title: "Movie", kind: .movie, sourceAccountID: "b")
        var seed = native
        seed.sourceAccountID = nil
        let provider = FakeMediaProvider(allItems: [native], accountID: "b")
        let environment = DetailOpenEnvironment(
            resolveProvider: { account in
                XCTAssertEqual(account, "b")
                return provider
            },
            resolveOptionalProvider: { _ in provider },
            identitySources: { _ in [] }, crossServerSourceResolver: nil,
            onlineTrailerResolver: { _ in [] }
        )
        let model = try environment.makeViewModel(for: seed, libraryOrigin: "b")
        defer { model.suspendEnrichment() }
        await model.load()
        XCTAssertEqual(model.state.value?.item.sourceAccountID, "b")
    }

    func testNewEmbyMovieOpensWhenAnOlderIndexedIDIsGone() async throws {
        let movie = MediaItem(
            id: "202", title: "Film", kind: .movie, providerIDs: ["Tmdb": "42"], sourceAccountID: "emby"
        )
        let index = IdentityIndexSnapshot(byIdentity: [
            .external(source: "tmdb", value: "42"): [
                IndexedSource(accountID: "emby", itemID: "101", providerKind: .emby, kind: .movie)
            ]
        ])
        let provider = FakeMediaProvider(allItems: [movie], kind: .emby, accountID: "emby")
        let environment = DetailOpenEnvironment(
            resolveProvider: { _ in provider }, resolveOptionalProvider: { _ in provider },
            identitySources: { index.sourceRefs(for: $0) }, crossServerSourceResolver: nil,
            onlineTrailerResolver: { _ in [] }
        )
        let model = try environment.makeViewModel(for: movie, libraryOrigin: "emby")
        defer { model.suspendEnrichment() }
        await model.load()
        XCTAssertEqual(model.state.value?.item.id, movie.id)
        await model.reload()
        XCTAssertEqual(model.state.value?.item.id, movie.id)
        XCTAssertFalse(model.playbackSources.contains { $0.itemID == "101" })
        XCTAssertEqual(provider.itemCallCount(for: "101"), 1)
    }

    func testCanonicalOpeningRejectsConflictingFreshIndexedCopy() async throws {
        let native = MediaItem(
            id: "b-show", title: "Show", kind: .series,
            providerIDs: ["Tmdb": "1"], sourceAccountID: "b"
        )
        let wrong = MediaItem(
            id: "a-show", title: "Other show", kind: .series,
            providerIDs: ["Tmdb": "2"], sourceAccountID: "a"
        )
        let first = FakeMediaProvider(allItems: [wrong], accountID: "a")
        let second = FakeMediaProvider(allItems: [native], accountID: "b")
        let environment = DetailOpenEnvironment(
            resolveProvider: { $0 == "b" ? second : first },
            resolveOptionalProvider: { $0 == "b" ? second : first },
            identitySources: { _ in [
                MediaSourceRef(accountID: "a", itemID: wrong.id, kind: .series, providerKind: .jellyfin)
            ] }, crossServerSourceResolver: nil, onlineTrailerResolver: { _ in [] }
        )
        let model = try environment.makeViewModel(for: native, libraryOrigin: nil)
        defer { model.suspendEnrichment() }
        await model.load()
        guard case .failed(.invalidResponse) = model.state else {
            return XCTFail("An indexed item with conflicting catalog identity must not become the detail subject")
        }
    }

    func testOpeningAcceptsCatalogCorrectionsFromTheSameNativeItem() async throws {
        let fresh = MediaItem(
            id: "show", title: "Show", kind: .series,
            providerIDs: ["Tmdb": "2"], sourceAccountID: "account"
        )
        var stale = fresh
        stale.providerIDs = ["Tmdb": "1"]
        let provider = FakeMediaProvider(allItems: [fresh])
        let environment = DetailOpenEnvironment(
            resolveProvider: { _ in provider }, resolveOptionalProvider: { _ in provider },
            identitySources: { _ in [] }, crossServerSourceResolver: nil,
            onlineTrailerResolver: { _ in [] }
        )
        let model = try environment.makeViewModel(for: stale, libraryOrigin: nil)
        defer { model.suspendEnrichment() }
        await model.load()
        XCTAssertEqual(model.state.value?.item.providerIDs["Tmdb"], "2")
    }

    func testOpeningKeepsHigherQualitySourceWhenIndexOnlyKnowsMembership() async throws {
        let a = MediaItem(
            id: "a-movie", title: "Movie", kind: .movie, providerIDs: ["Tmdb": "1"], sourceAccountID: "a",
            versions: [.init(id: "a-file", height: 1080, videoCodec: "h264")]
        )
        let b = MediaItem(
            id: "b-movie", title: "Movie", kind: .movie, providerIDs: ["Tmdb": "1"], sourceAccountID: "b",
            versions: [.init(id: "b-file", height: 2160, videoCodec: "h264")]
        )
        let first = FakeMediaProvider(allItems: [], accountID: "a")
        let second = FakeMediaProvider(allItems: [b], accountID: "b")
        let thin = [a, b].map {
            MediaSourceRef(accountID: $0.sourceAccountID!, itemID: $0.id, kind: .movie, providerKind: .jellyfin)
        }
        var merged = a
        merged.sources = [
            .init(accountID: "a", itemID: a.id, kind: .movie, versions: a.versions),
            .init(accountID: "b", itemID: b.id, kind: .movie, versions: b.versions)
        ]
        let environment = DetailOpenEnvironment(
            resolveProvider: { $0 == "b" ? second : first },
            resolveOptionalProvider: { $0 == "b" ? second : first },
            identitySources: { _ in thin }, crossServerSourceResolver: nil, onlineTrailerResolver: { _ in [] }
        )
        let model = try environment.makeViewModel(for: merged, libraryOrigin: nil)
        defer { model.suspendEnrichment() }
        await model.load()
        XCTAssertEqual(model.state.value?.item.id, b.id)
        XCTAssertEqual(model.state.value?.item.sourceAccountID, "b")
        XCTAssertEqual(model.currentSourceForDisplay?.selectableVersions.first?.height, 2160)
    }

    func testExplicitSwitchRetiresAnOpeningResolverRetainedAfterAnOutage() async throws {
        let a = MediaItem(id: "offline-a", title: "Movie", kind: .movie, sourceAccountID: "a")
        let b = MediaItem(id: "available-b", title: "Movie", kind: .movie, sourceAccountID: "b")
        let first = FakeMediaProvider(allItems: [a], accountID: "a")
        let second = FakeMediaProvider(allItems: [b], accountID: "b")
        let sources = [
            MediaSourceRef(accountID: "a", itemID: a.id, kind: .movie),
            MediaSourceRef(accountID: "b", itemID: b.id, kind: .movie)
        ]
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("plozz-opening-switch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = DetailSnapshotCache(directory: directory)
        await cache.store(.init(item: a, children: [], sources: sources), for: "a|offline-a")
        var attempts = 0
        let model = ItemDetailViewModel(
            provider: first, itemID: a.id, initialItem: a,
            sourceAccountID: "a", onlineTrailerResolver: { _ in [] }, initialSources: sources,
            alternateProviderResolver: { $0 == "b" ? second : first },
            snapshotCache: cache,
            openingResolver: {
                attempts += 1
                if attempts == 1 { throw AppError.serverUnreachable }
                return .init(provider: first, item: a, sources: sources, resumeEpisode: nil)
            }
        )
        defer { model.suspendEnrichment() }
        await model.load()
        XCTAssertNotNil(model.state.value)
        XCTAssertEqual(model.sources.count, 2)
        await model.switchToSource(accountID: "b")
        XCTAssertEqual(model.state.value?.item.id, b.id)
        model.updateMetadataLanguage("fr")
        await model.load()
        XCTAssertEqual(model.state.value?.item.id, b.id)
        XCTAssertEqual(model.state.value?.item.sourceAccountID, "b")
        XCTAssertEqual(attempts, 1)
    }

    func testColdDiscoveryAndNativeEntryShareDeterministicSourceSelection() async throws {
        let a = MediaItem(id: "a-owned", title: "Movie", kind: .movie, overview: "A", sourceAccountID: "a")
        let b = MediaItem(id: "b-owned", title: "Movie", kind: .movie, overview: "B", sourceAccountID: "b")
        let first = FakeMediaProvider(allItems: [a], accountID: "a")
        let second = FakeMediaProvider(allItems: [b], accountID: "b")
        let sources = [
            MediaSourceRef(accountID: "b", itemID: b.id, kind: .movie),
            MediaSourceRef(accountID: "a", itemID: a.id, kind: .movie)
        ]
        let environment = DetailOpenEnvironment(
            resolveProvider: { $0 == "b" ? second : first },
            resolveOptionalProvider: { $0 == "b" ? second : first },
            identitySources: { _ in [] }, crossServerSourceResolver: { _ in .init(sources: sources) },
            onlineTrailerResolver: { _ in [] }
        )
        let external = MediaItem(
            id: "external", title: "Movie", kind: .movie, providerIDs: ["Tmdb": "1"],
            locallyValidatedPlayableSource: false
        )
        let native = try environment.makeViewModel(for: a, libraryOrigin: nil)
        let discovery = try environment.makeViewModel(for: external, libraryOrigin: nil)
        defer { native.suspendEnrichment(); discovery.suspendEnrichment() }
        await native.load()
        await discovery.load()
        XCTAssertFalse(discovery.isDiscoveryItem)
        XCTAssertEqual(discovery.state.value?.item.id, native.state.value?.item.id)
        XCTAssertEqual(discovery.state.value?.item.sourceAccountID, "a")
        XCTAssertEqual(discovery.state.value?.item.overview, "A")
    }

    func testFrenchDetailRestoresOnlyItsLanguageSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("plozz-language-snapshot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = DetailSnapshotCache(directory: directory)
        let english = MediaItem(
            id: "movie", title: "Movie", kind: .movie, overview: "English cached description",
            sourceAccountID: "account"
        )
        var french = english
        french.overview = "Description FR"
        await cache.store(.init(item: english, children: []), for: "account|movie")
        await cache.store(.init(item: french, children: []), for: "account|movie|text-language-v2:fr")
        let provider = FakeMediaProvider(allItems: [french])
        let entered = AsyncGate()
        let release = AsyncGate()
        provider.itemGate = ["movie": { entered.open(); await release.wait() }]
        let model = ItemDetailViewModel(
            provider: provider, itemID: "movie", metadataLanguage: "fr",
            sourceAccountID: "account", onlineTrailerResolver: { _ in [] }, snapshotCache: cache
        )
        defer { model.suspendEnrichment() }
        let load = Task { await model.load() }
        await entered.wait()
        await waitUntil { model.state.value != nil }
        XCTAssertEqual(model.state.value?.item.overview, french.overview)
        release.open()
        await load.value
        XCTAssertEqual(model.state.value?.item.overview, french.overview)
    }

    func testMissingFrenchSnapshotCannotFallBackToEnglishNavigationSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = DetailSnapshotCache(directory: directory)
        let seed = MediaItem(id: "movie", title: "Movie", kind: .movie, locallyValidatedPlayableSource: false)
        var english = seed
        english.overview = "English cached description"
        await cache.store(.init(item: english, children: []), for: "_|movie")
        let gate = AsyncGate()
        let started = AsyncGate()
        let model = ItemDetailViewModel(
            provider: nil, itemID: seed.id, initialItem: seed, isDiscoveryItem: true,
            externalMetadataResolver: { _, region in
                started.open()
                await gate.wait()
                return .init(enrichment: MetadataEnrichment(), availability: .init(regionCode: region))
            },
            metadataLanguage: "fr", onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(), snapshotCache: cache
        )
        defer { model.suspendEnrichment() }
        let load = Task { await model.load() }
        await started.wait()
        await waitUntil { !model.isRestoringSnapshot }
        XCTAssertNil(model.state.value?.item.overview)
        gate.open()
        await load.value
        XCTAssertNil(model.state.value?.item.overview)
    }

    func testCancelledDetailEnrichmentCannotPublishLateCrew() async {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, overview: "Plot")
        let provider = FakeMediaProvider(allItems: [item], kind: .jellyfin)
        let entered = AsyncGate()
        let release = AsyncGate()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id,
            detailMetadataResolver: { _ in
                entered.open()
                await release.wait()
                return MetadataEnrichment(studios: .init(value: ["Late studio"], source: .tmdb))
            },
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        let load = Task { await vm.load() }
        await entered.wait()
        load.cancel()
        release.open()
        await load.value
        XCTAssertEqual(vm.state.value?.item.studios, [])
        vm.suspendEnrichment()
    }

    func testResumePublishesEarlyWithoutChoosingASeasonBeforeItArrives() async {
        for holdResume in [true, false] {
            let show = MediaItem(
                id: "show", title: "Show", kind: .series,
                overview: "Overview", sourceAccountID: "plex"
            )
            let season = MediaItem(id: "s4", title: "Season 4", kind: .season, seasonNumber: 4)
            let resume = MediaItem(
                id: "s4e1", title: "Episode", kind: .episode,
                seasonNumber: 4, episodeNumber: 1, seriesID: show.id,
                seasonID: season.id, resumePosition: 867
            )
            let provider = FakeMediaProvider(allItems: [show], kind: .plex)
            provider.childrenByParent = [show.id: [season]]
            provider.continueWatchingItems = [resume]
            let gate = AsyncGate()
            if holdResume {
                provider.continueWatchingGate = { await gate.wait() }
            } else {
                provider.childrenGate = [show.id: { _ in await gate.wait() }]
            }
            let vm = ItemDetailViewModel(
                provider: provider, itemID: show.id, initialItem: show,
                sourceAccountID: "plex",
                onlineTrailerResolver: { _ in [] },
                playableVideoIDResolver: { _ in nil },
                trailerCache: TrailerResolutionCache()
            )
            let load = Task { await vm.load() }
            if holdResume {
                await waitUntil { vm.state.value?.childrenLoaded == true }
                XCTAssertTrue(vm.isResolvingServerResume)
                XCTAssertEqual(vm.state.value?.children.map(\.id), ["s4"])
                XCTAssertNil(vm.serverResumeEpisode)
                XCTAssertTrue(SeriesEpisodeEntry.waitsForResume(
                    isResolving: vm.isResolvingServerResume,
                    hasResumeSeed: false, hasExplicitSelection: false
                ))
            } else {
                await waitUntil { vm.serverResumeEpisode != nil }
                XCTAssertEqual(vm.serverResumeEpisode?.id, resume.id)
                XCTAssertEqual(
                    SeriesEpisodeEntry.openingSeed(
                        for: show, initialEpisode: nil, initialSeasonID: nil,
                        resumeEpisode: vm.serverResumeEpisode
                    )?.resumePosition,
                    867
                )
                XCTAssertEqual(vm.state.value?.childrenLoaded, false)
            }
            gate.open()
            await load.value
            XCTAssertFalse(vm.isResolvingServerResume)
            XCTAssertEqual(vm.serverResumeEpisode?.id, resume.id)
            XCTAssertEqual(vm.state.value?.children.map(\.id), ["s4"])
            vm.suspendEnrichment()
        }
    }

    func testGoToShowPublishesSeasonsWhileResumeLookupIsStillPending() async throws {
        for kind in [ProviderKind.plex, .jellyfin, .emby] {
            let show = MediaItem(id: "show", title: "Show", kind: .series, sourceAccountID: "account")
            let seasons = [1, 4].map { (number: Int) in
                MediaItem(id: "s\(number)", title: "Season \(number)", kind: .season, seasonNumber: number)
            }
            let episode = MediaItem(
                id: "s4e2", title: "Episode", kind: .episode, parentTitle: show.title,
                seasonNumber: 4, episodeNumber: 2, seriesID: show.id, seasonID: "s4",
                sourceAccountID: "account"
            )
            let target = try XCTUnwrap(episode.navigationTarget(for: .goToSeason))
            let provider: FakeMediaProvider = kind == .plex
                ? FakeMediaProvider(allItems: [show], kind: kind)
                : SeriesResumeFakeProvider(allItems: [show], kind: kind)
            provider.childrenByParent = [show.id: seasons, "s4": [episode]]
            let resumeStarted = expectation(description: "\(kind) resume lookup started")
            let releaseResume = AsyncGate()
            let resume = MediaItem(
                id: "s1e1", title: "Resume", kind: .episode,
                seriesID: show.id, seasonID: "s1", resumePosition: 100
            )
            if let scoped = provider as? SeriesResumeFakeProvider {
                scoped.resumeHandler = { seriesID in
                    XCTAssertEqual(seriesID, show.id)
                    resumeStarted.fulfill()
                    await releaseResume.wait()
                    return resume
                }
            } else {
                provider.continueWatchingItems = [resume]
                provider.continueWatchingGate = {
                    resumeStarted.fulfill()
                    await releaseResume.wait()
                }
            }
            let vm = ItemDetailViewModel(
                provider: provider, itemID: target.id, initialItem: target, sourceAccountID: "account",
                onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
                trailerCache: TrailerResolutionCache()
            )
            let load = Task { await vm.load() }
            await fulfillment(of: [resumeStarted], timeout: 1)
            await waitUntil { vm.state.value?.childrenLoaded == true }
            XCTAssertEqual(vm.state.value?.children.map(\.id), ["s1", "s4"])
            XCTAssertTrue(vm.isResolvingServerResume)
            let selected = SeriesResume.openingSeasonID(
                seasons: vm.state.value?.children ?? [], episodes: [],
                selectedSeasonID: nil, preserveSelection: false,
                initialSeasonID: target.seasonID, initialEpisode: nil, resumeEpisode: vm.serverResumeEpisode
            )
            XCTAssertEqual(selected, "s4")
            if let selected {
                await vm.loadEpisodes(for: selected)
                XCTAssertEqual(vm.episodes(for: selected)?.map(\.id), [episode.id])
                XCTAssertFalse(SeriesEpisodeEntry.waitsForResume(
                    isResolving: vm.isResolvingServerResume,
                    hasResumeSeed: vm.serverResumeEpisode != nil, hasExplicitSelection: true
                ))
            }
            releaseResume.open()
            await load.value
            XCTAssertEqual(vm.serverResumeEpisode?.id, resume.id)
            XCTAssertEqual(SeriesResume.openingSeasonID(
                seasons: vm.state.value?.children ?? [], episodes: [],
                selectedSeasonID: selected, preserveSelection: false,
                initialSeasonID: target.seasonID, initialEpisode: nil, resumeEpisode: vm.serverResumeEpisode
            ), "s4", "Late resume must not override Go to Show's explicit season")
            XCTAssertEqual(vm.episodes(for: "s4")?.map(\.id), [episode.id])
            vm.suspendEnrichment()
        }
    }

    func testGoToShowFetchFailureExitsLoadingAndCanBeRetried() async throws {
        let episode = MediaItem(
            id: "episode", title: "Episode", kind: .episode,
            seriesID: "show", seasonID: "season", sourceAccountID: "account"
        )
        let target = try XCTUnwrap(episode.navigationTarget(for: .goToSeason))
        let provider = FakeMediaProvider(allItems: [])
        let vm = ItemDetailViewModel(
            provider: provider, itemID: target.id, initialItem: target, sourceAccountID: "account",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        await vm.load()
        guard case .failed(.notFound) = vm.state else {
            vm.suspendEnrichment()
            return XCTFail("A bare show seed must not remain loading after its request failed")
        }
        let season = MediaItem(id: "season", title: "Season", kind: .season)
        provider.allItems = [target]
        provider.childrenByParent = [target.id: [season]]
        await vm.load()
        XCTAssertEqual(vm.state.value?.childrenLoaded, true)
        XCTAssertEqual(vm.state.value?.children.map(\.id), [season.id])
        vm.suspendEnrichment()
    }

    func testCancelledShowFetchKeepsTheSeedWithoutReportingFailure() async {
        let show = MediaItem(id: "show", title: "Show", kind: .series)
        let provider = FakeMediaProvider(allItems: [])
        let entered = AsyncGate()
        let release = AsyncGate()
        provider.itemGate = [show.id: { entered.open(); await release.wait() }]
        let vm = ItemDetailViewModel(
            provider: provider, itemID: show.id, initialItem: show,
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        let load = Task { await vm.load() }
        await entered.wait()
        load.cancel()
        release.open()
        await load.value
        XCTAssertEqual(vm.state.value?.item.id, show.id)
        vm.suspendEnrichment()
    }

    func testFailedShowRefreshPreservesPreviouslyLoadedSeasons() async {
        let show = MediaItem(id: "show", title: "Show", kind: .series)
        let season = MediaItem(id: "s1", title: "Season 1", kind: .season)
        let provider = FakeMediaProvider(allItems: [show])
        provider.childrenByParent = [show.id: [season]]
        let vm = ItemDetailViewModel(
            provider: provider, itemID: show.id, initialItem: show,
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        await vm.load()
        provider.allItems = []
        await vm.load()
        XCTAssertEqual(vm.state.value?.item.id, show.id)
        XCTAssertEqual(vm.state.value?.childrenLoaded, true)
        XCTAssertEqual(vm.state.value?.children.map(\.id), [season.id])
        vm.suspendEnrichment()
    }

    func testDetailFactorySeedsTheCurrentEpisodeAndMovieProgressBeforeAnyLoad() throws {
        let provider = FakeMediaProvider(allItems: [], kind: .plex)
        let show = MediaItem(id: "show", title: "Show", kind: .series, sourceAccountID: "plex")
        let episode = MediaItem(
            id: "s4e1", title: "Resume", kind: .episode,
            seasonNumber: 4, episodeNumber: 1,
            seriesID: show.id, seasonID: "s4",
            runtime: 3_000, resumePosition: 867,
            sourceAccountID: "plex"
        )
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie, sourceAccountID: "plex")
        var movieResume = movie
        movieResume.runtime = 2_000
        movieResume.resumePosition = 800
        movieResume.playedPercentage = 0.4
        let environment = DetailOpenEnvironment(
            resolveProvider: { _ in provider },
            resolveOptionalProvider: { _ in provider },
            identitySources: { item in [
                MediaSourceRef(accountID: "plex", itemID: item.id, kind: item.kind)
            ] },
            crossServerSourceResolver: nil,
            continueWatchingSnapshot: { [episode, movieResume] }
        )

        let seriesVM = try environment.makeViewModel(for: show, libraryOrigin: nil)
        XCTAssertEqual(seriesVM.serverResumeEpisode?.id, "s4e1")
        XCTAssertEqual(seriesVM.serverResumeEpisode?.resumePosition, 867)
        XCTAssertEqual(
            SeriesEpisodeEntry.playableSeed(seriesVM.serverResumeEpisode, for: show)?.id,
            episode.id
        )

        let movieVM = try environment.makeViewModel(for: movie, libraryOrigin: nil)
        XCTAssertEqual(movieVM.state.value?.item.resumePosition, 800)
        XCTAssertEqual(movieVM.state.value?.item.resumeProgressFraction, 0.4)
        let contextVM = try environment.makeSeriesContextViewModel(
            seriesID: show.id, seed: episode,
            sourceAccountID: "plex", originAccountID: nil
        )
        XCTAssertEqual(contextVM.serverResumeEpisode?.id, "s4e1")
        XCTAssertTrue(provider.itemCallCounts.isEmpty, "Resume is available synchronously, before network work")
    }

    func testResumeSeedFromAnotherAccountOrSeriesIsRejected() {
        let show = MediaItem(id: "show", title: "Show", kind: .series, sourceAccountID: "plex")
        let provider = FakeMediaProvider(allItems: [], kind: .plex)
        for (account, seriesID) in [("other", "show"), ("plex", "other-show")] {
            let resume = MediaItem(
                id: "episode", title: "Episode", kind: .episode,
                seriesID: seriesID, resumePosition: 867, sourceAccountID: account
            )
            let vm = ItemDetailViewModel(
                provider: provider, itemID: show.id, initialItem: show,
                initialResumeEpisode: resume, sourceAccountID: "plex"
            )
            XCTAssertNil(vm.serverResumeEpisode)
        }
    }

    func testSeriesEntryFactoriesKeepHeaderAndPlaybackSubjectsSeparate() async throws {
        for kind in [ProviderKind.plex, .jellyfin, .emby, .silo, .mediaShare] {
            let show = MediaItem(
                id: "show", title: "Village stories", kind: .series, overview: "The whole show.",
                ratings: [.init(source: .imdb, value: 8.7, scale: .outOfTen)],
                allowsTitleBasedMetadataMatching: false, sourceAccountID: "account"
            )
            let season = MediaItem(
                id: "season", title: "Season two", kind: .season, overview: "Season spoilers.",
                parentTitle: show.title, seasonNumber: 2, seriesID: show.id,
                allowsTitleBasedMetadataMatching: false, sourceAccountID: "account"
            )
            let episode = MediaItem(
                id: "episode", title: "The secret", kind: .episode, overview: "Episode spoilers.",
                parentTitle: show.title, seasonNumber: 2, episodeNumber: 4, seriesID: show.id,
                seasonID: season.id, runtime: 1800, resumePosition: 120,
                ratings: [.init(source: .imdb, value: 2.3, scale: .outOfTen)],
                allowsTitleBasedMetadataMatching: false, sourceAccountID: "account"
            )
            let provider = FakeMediaProvider(
                allItems: [show, season, episode], kind: kind, accountID: "account"
            )
            provider.childrenByParent = [show.id: [season], season.id: [episode]]
            let environment = DetailOpenEnvironment(
                resolveProvider: { _ in provider }, resolveOptionalProvider: { _ in provider },
                identitySources: { _ in [] }, crossServerSourceResolver: nil,
                continueWatchingSnapshot: { [episode] },
                onlineTrailerResolver: { _ in [] }
            )
            let entries = [
                try environment.makeViewModel(for: show, libraryOrigin: nil),
                try environment.makeViewModel(for: show, libraryOrigin: "account"),
                try environment.makeSeriesContextViewModel(
                    seriesID: show.id, seed: episode, sourceAccountID: "account", originAccountID: nil
                ),
                try environment.makeSeriesContextViewModel(
                    seriesID: show.id, seed: season, sourceAccountID: "account", originAccountID: "account"
                ),
                try environment.makeViewModel(for: season, libraryOrigin: "account")
            ]
            for model in entries {
                defer { model.suspendEnrichment() }
                let seed = try XCTUnwrap(model.state.value?.item)
                XCTAssertEqual(seed.kind, .series, "\(kind): series identity is required before loading.")
                XCTAssertEqual(seed.id, show.id)
                XCTAssertNotEqual(seed.overview, episode.overview)
                XCTAssertNotEqual(seed.overview, season.overview)
                XCTAssertNotEqual(seed.ratings, episode.ratings)
                await model.load()
                let loaded = try XCTUnwrap(model.state.value?.item)
                XCTAssertEqual(loaded.id, show.id)
                XCTAssertEqual(loaded.overview, show.overview)
                XCTAssertEqual(loaded.ratings, show.ratings)
                let subject = HeroContentPolicy.detailSubject(focused: episode, root: loaded)
                XCTAssertEqual(subject.id, show.id)
                XCTAssertEqual(SeriesEpisodeEntry.openingSeed(
                    for: loaded, initialEpisode: episode, initialSeasonID: season.id,
                    resumeEpisode: model.serverResumeEpisode
                )?.id, episode.id)
            }
            XCTAssertEqual(entries.last?.preselectedSeasonID, season.id)
            let explicitEpisode = try environment.makeViewModel(for: episode, libraryOrigin: "account")
            defer { explicitEpisode.suspendEnrichment() }
            XCTAssertEqual(explicitEpisode.state.value?.item.id, episode.id)
            await explicitEpisode.load()
            XCTAssertEqual(explicitEpisode.state.value?.item.kind, .episode)
            XCTAssertEqual(explicitEpisode.state.value?.item.overview, episode.overview)
            XCTAssertEqual(explicitEpisode.state.value?.item.ratings, episode.ratings)
        }
    }

    func testEpisodeEntryWaitsForResumeWithoutFreezingAProvisionalSeason() {
        XCTAssertTrue(SeriesEpisodeEntry.waitsForResume(
            isResolving: true, hasResumeSeed: false, hasExplicitSelection: false
        ))
        XCTAssertFalse(SeriesEpisodeEntry.waitsForResume(
            isResolving: false, hasResumeSeed: false, hasExplicitSelection: false
        ))
        XCTAssertFalse(SeriesEpisodeEntry.waitsForResume(
            isResolving: true, hasResumeSeed: true, hasExplicitSelection: false
        ))
        XCTAssertFalse(SeriesEpisodeEntry.waitsForResume(
            isResolving: true, hasResumeSeed: false, hasExplicitSelection: true
        ))
    }

    func testResumeArrivalIsObservedAfterCachedSeasonsHaveAlreadyRendered() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("resume-arrival-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = DetailSnapshotCache(directory: directory)
        let show = MediaItem(
            id: "show", title: "Show", kind: .series,
            overview: "Overview", sourceAccountID: "plex"
        )
        let seasons = [1, 4].map { (number: Int) in
            MediaItem(id: "s\(number)", title: "Season \(number)", kind: .season, seasonNumber: number)
        }
        let resume = MediaItem(
            id: "s4e1", title: "Resume", kind: .episode,
            seasonNumber: 4, episodeNumber: 1,
            seriesID: show.id, seasonID: "s4", resumePosition: 867
        )
        await cache.store(.init(item: show, children: seasons), for: "plex|show")
        let gate = AsyncGate()
        let provider = FakeMediaProvider(allItems: [show], kind: .plex)
        provider.itemGate = [show.id: { await gate.wait() }]
        provider.childrenByParent = [show.id: seasons]
        provider.continueWatchingItems = [resume]
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: show.id,
            initialItem: show,
            sourceAccountID: "plex",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            snapshotCache: cache
        )
        let load = Task { await vm.load() }
        await waitUntil { vm.state.value?.children.count == 2 }
        XCTAssertEqual(vm.state.value?.children.map(\.id), ["s1", "s4"])
        XCTAssertNil(vm.serverResumeEpisode)
        let changed = LockedFlag()
        withObservationTracking {
            _ = vm.serverResumeEpisode
        } onChange: {
            changed.set()
        }
        gate.open()
        await load.value

        XCTAssertTrue(changed.value, "Identical season ids must not hide the arriving resume point")
        XCTAssertEqual(vm.serverResumeEpisode?.seasonNumber, 4)
        XCTAssertEqual(vm.serverResumeEpisode?.episodeNumber, 1)
        XCTAssertEqual(vm.serverResumeEpisode?.resumePosition, 867)
        XCTAssertEqual(vm.serverResumeEpisode?.sourceAccountID, "plex")
        vm.suspendEnrichment()
    }

    private func series(_ id: String) -> MediaItem {
        MediaItem(id: id, title: "Avatar", kind: .series)
    }

    private func season(_ id: String, _ title: String) -> MediaItem {
        MediaItem(id: id, title: title, kind: .season, parentTitle: "Avatar")
    }

    private func episode(_ id: String, number: Int, resume: TimeInterval? = nil) -> MediaItem {
        MediaItem(id: id, title: "Episode \(number)", kind: .episode, episodeNumber: number, resumePosition: resume)
    }

    func testExternalDetailResolvesOwnedMovieAndSeriesWithoutAnIndex() async {
        for providerKind in [ProviderKind.plex, .jellyfin] {
            for kind in [MediaItemKind.movie, .series] {
                let ids = providerKind == .plex
                    ? ["PlexGuid": "plex://\(kind == .series ? "show" : "movie")/global-id"]
                    : ["Tmdb": "84958"]
                let seed = MediaItem(
                    id: "discover-global-id",
                    title: "Loki",
                    kind: kind,
                    productionYear: 2021,
                    providerIDs: ids,
                    availability: .unknown,
                    locallyValidatedPlayableSource: false,
                    sourceAccountID: "account"
                )
                let owned = MediaItem(
                    id: "12001",
                    title: "Loki",
                    kind: kind,
                    overview: "Library overview",
                    productionYear: 2021,
                    people: [MediaPerson(id: "actor", name: "Actor", kind: "Actor")],
                    providerIDs: ids
                )
                let provider = FakeMediaProvider(
                    allItems: [owned],
                    kind: providerKind,
                    accountID: "account"
                )
                provider.childrenByParent = [owned.id: [season("season-1", "Season 1")]]
                let ratings = CapturingDiscoveryRatingsProvider()
                let vm = ItemDetailViewModel(
                    provider: provider,
                    itemID: seed.id,
                    initialItem: seed,
                    isDiscoveryItem: true,
                    externalMetadataResolver: { _, region in
                        return ExternalTitleMetadata(
                            enrichment: MetadataEnrichment(),
                            availability: ExternalTitleAvailability(regionCode: region)
                        )
                    },
                    ratingsProvider: ratings,
                    sourceAccountID: "account",
                    onlineTrailerResolver: { _ in [] },
                    playableVideoIDResolver: { _ in nil },
                    trailerCache: TrailerResolutionCache(),
                    alternateProviderResolver: { $0 == "account" ? provider : nil },
                    crossServerSourceResolver: { external in
                        await CrossServerSourceResolver.resolveWithEvidence(
                            primary: external,
                            otherAccountIDs: ["account"],
                            search: { _, _ in [owned] }
                        )
                    }
                )

                XCTAssertTrue(vm.isDiscoveryItem)
                await vm.load()

                XCTAssertFalse(vm.isDiscoveryItem, "\(providerKind) \(kind)")
                XCTAssertEqual(vm.state.value?.item.id, owned.id)
                XCTAssertEqual(vm.state.value?.item.sourceAccountID, "account")
                XCTAssertEqual(vm.state.value?.item.overview, "Library overview")
                XCTAssertEqual(vm.state.value?.item.ownershipPresentation().canPlay, true)
                XCTAssertEqual(vm.state.value?.item.ratings.map(\.source), [.imdb])
                XCTAssertEqual(ratings.seenItem?.id, owned.id)
                XCTAssertEqual(provider.itemCallCount(for: seed.id), 0)
                XCTAssertEqual(
                    vm.state.value?.children.map(\.id),
                    kind == .series ? ["season-1"] : []
                )
                XCTAssertTrue(provider.requestedPages.isEmpty, "No catalogue scan is required")
                vm.suspendEnrichment()
            }
        }
    }

    func testDiscoveryRemovesRejectedRetainedSourcesWithoutDroppingInconclusiveOnes() async {
        for includeValid in [false, true] {
            for searchFindsWrong in [false, true] {
                let owned = MediaItem(
                    id: "owned", title: "Same Title", kind: .movie,
                    providerIDs: ["Imdb": "tt111", "Tmdb": "123"], sourceAccountID: "account"
                )
                var wrong = owned
                wrong.id = "wrong"
                wrong.providerIDs["Imdb"] = "tt222"
                var valid = owned
                valid.id = "valid"
                let refs = [
                    MediaSourceRef(accountID: "account", itemID: owned.id, kind: .movie),
                    MediaSourceRef(accountID: "account", itemID: wrong.id, kind: .movie)
                ]
                let provider = FakeMediaProvider(
                    allItems: [owned, valid] + (searchFindsWrong ? [wrong] : []),
                    kind: .plex, accountID: "account"
                )
                let hits = (searchFindsWrong ? [wrong] : []) + (includeValid ? [valid] : [])
                let searched = expectation(description: "Completed ownership search")
                let vm = ItemDetailViewModel(
                    provider: provider, itemID: owned.id, initialItem: owned,
                    sourceAccountID: "account",
                    onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
                    trailerCache: TrailerResolutionCache(), initialSources: refs,
                    alternateProviderResolver: { $0 == "account" ? provider : nil },
                    crossServerSourceResolver: { primary in
                        let result = await CrossServerSourceResolver.resolveWithEvidence(
                            primary: primary, otherAccountIDs: ["account"],
                            search: { _, _ in hits }
                        )
                        searched.fulfill()
                        return result
                    }
                )
                await vm.load()
                await fulfillment(of: [searched], timeout: 3)
                await waitUntil {
                    (!includeValid || vm.sources.contains { $0.itemID == "valid" })
                        && (!searchFindsWrong || !vm.sources.contains { $0.itemID == "wrong" })
                }
                let expected = Set(["owned"] + (includeValid ? ["valid"] : [])
                    + (searchFindsWrong ? [] : ["wrong"]))
                XCTAssertEqual(Set(vm.sources.map(\.itemID)), expected)
                XCTAssertEqual(Set(vm.state.value?.item.sources.map(\.itemID) ?? []), expected)
                vm.suspendEnrichment()
            }
        }
    }

    func testFullAlternateDetailRejectsWrongCopyEvenWhenSearchIsInconclusive() async {
        let owned = MediaItem(id: "owned", title: "Same Title", kind: .movie,
                              providerIDs: ["Imdb": "tt111", "Tmdb": "123"], sourceAccountID: "account")
        var wrong = owned
        wrong.id = "wrong"
        wrong.providerIDs["Imdb"] = "tt222"
        wrong.isPlayed = true
        let provider = FakeMediaProvider(allItems: [owned, wrong], kind: .plex, accountID: "account")
        let vm = ItemDetailViewModel(
            provider: provider, itemID: owned.id, initialItem: owned, sourceAccountID: "account",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            initialSources: [MediaSourceRef(accountID: "account", itemID: "owned", kind: .movie),
                             MediaSourceRef(accountID: "account", itemID: "wrong", kind: .movie)],
            alternateProviderResolver: { $0 == "account" ? provider : nil },
            crossServerSourceResolver: { _ in .init() }
        )
        await vm.load()
        await waitUntil { vm.state.value?.item.rejectedSourceIDs.contains("account:wrong") == true }
        XCTAssertEqual(vm.sources.map(\.itemID), ["owned"])
        XCTAssertEqual(vm.state.value?.item.isPlayed, false)
        vm.suspendEnrichment()
    }

    func testFullAlternateRejectionRemovesDependentIndexBridge() async throws {
        let a = MediaItem(id: "a", title: "Movie", kind: .movie,
                          providerIDs: ["Imdb": "tt111", "Tmdb": "123"], sourceAccountID: "account")
        let b = MediaItem(id: "b", title: "Movie", kind: .movie,
                          providerIDs: ["Tmdb": "123", "Tvdb": "456"], sourceAccountID: "account")
        let c = MediaItem(id: "c", title: "Movie", kind: .movie,
                          providerIDs: ["Tvdb": "456"], sourceAccountID: "account")
        let index = IdentityIndex()
        await index.ingest([a, b, c], accountID: "account")
        let snapshot = await index.snapshot()
        var freshB = b
        freshB.providerIDs["Imdb"] = "tt222"
        let provider = FakeMediaProvider(allItems: [a, freshB, c], kind: .plex, accountID: "account")
        let environment = DetailOpenEnvironment(
            resolveProvider: { _ in provider }, resolveOptionalProvider: { _ in provider },
            identitySources: { snapshot.sourceRefs(for: $0) },
            crossServerSourceResolver: { _ in .init() }
        )
        let vm = try environment.makeViewModel(for: a, libraryOrigin: "account")
        await vm.load()
        await waitUntil { vm.state.value?.item.rejectedSourceIDs.contains("account:b") == true }
        XCTAssertEqual(vm.sources.map(\.itemID), ["a"])
        XCTAssertEqual(vm.state.value?.item.sources.map(\.itemID), ["a"])
        XCTAssertTrue(vm.state.value?.item.rejectedSourceIDs.contains("account:c") == true)
        vm.suspendEnrichment()
    }

    func testLateChildrenKeepDiscoveredSourceRejections() async {
        let owned = MediaItem(id: "show", title: "Show", kind: .series,
                              providerIDs: ["Tmdb": "123"], sourceAccountID: "account")
        let provider = FakeMediaProvider(allItems: [owned], accountID: "account")
        let gate = AsyncGate()
        provider.childrenGate = ["show": { _ in await gate.wait() }]
        provider.childrenByParent = ["show": []]
        let vm = ItemDetailViewModel(
            provider: provider, itemID: owned.id, initialItem: owned, sourceAccountID: "account",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            initialSources: [MediaSourceRef(accountID: "account", itemID: "show", kind: .series),
                             MediaSourceRef(accountID: "account", itemID: "wrong", kind: .series)],
            alternateProviderResolver: { _ in provider },
            crossServerSourceResolver: { _ in .init(rejectedSourceIDs: ["account:wrong"]) }
        )
        let load = Task { await vm.load() }
        await waitUntil { vm.state.value?.item.rejectedSourceIDs.contains("account:wrong") == true }
        gate.open()
        await load.value
        XCTAssertEqual(vm.state.value?.item.rejectedSourceIDs, ["account:wrong"])
        XCTAssertEqual(vm.state.value?.item.sources.map(\.itemID), ["show"])
        vm.suspendEnrichment()
    }

    func testSnapshotRejectionsSurviveFreshProviderDetailAndSparseRediscovery() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = DetailSnapshotCache(directory: directory)
        let owned = MediaItem(id: "owned", title: "Same Title", kind: .movie,
                              providerIDs: ["Tmdb": "123"], sourceAccountID: "account")
        var cached = owned
        cached.rejectedSourceIDs = ["account:wrong"]
        let ownRef = MediaSourceRef(accountID: "account", itemID: "owned", kind: .movie)
        await cache.store(.init(item: cached, children: [], seasonEpisodes: [:], sources: [ownRef]),
                          for: "account|owned")
        let provider = FakeMediaProvider(allItems: [owned], kind: .plex, accountID: "account")
        let gate = AsyncGate()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: owned.id, initialItem: owned, sourceAccountID: "account",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            alternateProviderResolver: { $0 == "account" ? provider : nil },
            crossServerSourceResolver: { _ in
                await gate.wait()
                return .init(sources: [ownRef, MediaSourceRef(accountID: "account", itemID: "wrong", kind: .movie)])
            }, snapshotCache: cache
        )
        await vm.load()
        await waitUntil { vm.state.value?.item.rejectedSourceIDs.contains("account:wrong") == true }
        gate.open()
        await waitUntil { vm.sources.count == 1 }
        XCTAssertEqual(vm.sources.map(\.itemID), ["owned"])
        XCTAssertEqual(vm.state.value?.item.rejectedSourceIDs, ["account:wrong"])
        vm.suspendEnrichment()
    }

    func testSparseIndexedSearchLoadsRealOwnedDetail() async {
        let seed = MediaItem(
            id: "discovery", title: "Same Title", kind: .movie,
            providerIDs: ["Tmdb": "123"], availability: .unknown,
            locallyValidatedPlayableSource: false
        )
        let owned = MediaItem(
            id: "owned", title: seed.title, kind: .movie, overview: "Library overview",
            providerIDs: ["Imdb": "tt111", "Tmdb": "123"]
        )
        var sparse = owned
        sparse.providerIDs = ["Imdb": "tt111"]
        let searchHit = sparse
        let provider = FakeMediaProvider(allItems: [owned], kind: .plex, accountID: "account")
        let index = IdentityIndex()
        await index.ingest([owned], accountID: "account")
        let snapshot = await index.snapshot()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: seed.id, initialItem: seed, isDiscoveryItem: true,
            externalMetadataResolver: { _, region in
                return ExternalTitleMetadata(
                    enrichment: MetadataEnrichment(),
                    availability: ExternalTitleAvailability(regionCode: region)
                )
            },
            sourceAccountID: "account",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            alternateProviderResolver: { $0 == "account" ? provider : nil },
            crossServerSourceResolver: { external in
                await CrossServerSourceResolver.resolveWithEvidence(
                    primary: external, otherAccountIDs: ["account"],
                    search: { _, _ in [searchHit] },
                    identitySources: { snapshot.sourceRefs(for: $0) }
                )
            }
        )
        await vm.load()
        XCTAssertFalse(vm.isDiscoveryItem)
        XCTAssertEqual(vm.state.value?.item.id, owned.id)
        XCTAssertEqual(vm.state.value?.item.overview, "Library overview")
        XCTAssertEqual(vm.state.value?.item.ownershipPresentation().canPlay, true)
        XCTAssertEqual(provider.itemCallCount(for: seed.id), 0)
        vm.suspendEnrichment()
    }

    func testDiscoveryRechecksLibraryAfterExternalMetadataSuppliesMissingIDs() async {
        let nativeStarted = expectation(description: "Resolved library item started")
        let nativeGate = AsyncGate()
        let seed = MediaItem(
            id: "orphan-alias", title: "Star Wars: Skeleton Crew", kind: .series,
            productionYear: 2024, availability: .unknown, locallyValidatedPlayableSource: false
        )
        let owned = MediaItem(
            id: "series-tvdb-420600", title: seed.title, kind: .series,
            productionYear: 2024, providerIDs: ["Tmdb": "202879", "Tvdb": "420600"]
        )
        let provider = FakeMediaProvider(allItems: [owned], kind: .silo)
        provider.itemGate = [owned.id: { nativeStarted.fulfill(); await nativeGate.wait() }]
        provider.childrenByParent = [owned.id: [season("s1", "Season 1")]]
        let vm = ItemDetailViewModel(
            provider: nil, itemID: seed.id, initialItem: seed, isDiscoveryItem: true,
            externalMetadataResolver: { _, region in
                ExternalTitleMetadata(
                    enrichment: MetadataEnrichment(externalIDs: [
                        "Tmdb": SourcedValue(value: "202879", source: .tmdb)
                    ]),
                    availability: ExternalTitleAvailability(regionCode: region)
                )
            },
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            alternateProviderResolver: { $0 == "silo" ? provider : nil },
            crossServerSourceResolver: { item in
                guard item.providerID(.tmdb) == "202879" else { return .init() }
                return .init(sources: [MediaSourceRef(accountID: "silo", itemID: owned.id, kind: .series, providerKind: .silo)])
            }
        )
        let load = Task { await vm.load() }
        await fulfillment(of: [nativeStarted], timeout: 2)
        XCTAssertFalse(vm.artworkSourceIsReady, "Discovery art must not paint before the matching library source settles.")
        nativeGate.open()
        await load.value
        XCTAssertTrue(vm.artworkSourceIsReady)
        XCTAssertFalse(vm.isDiscoveryItem)
        XCTAssertEqual(vm.state.value?.item.id, owned.id)
        XCTAssertEqual(vm.state.value?.children.map(\.id), ["s1"])
        XCTAssertEqual(provider.itemCallCount(for: seed.id), 0)
        XCTAssertGreaterThan(provider.itemCallCount(for: owned.id), 0)
        XCTAssertEqual(vm.currentSourceForDisplay?.accountID, "silo")
        vm.suspendEnrichment()
    }

    func testDiscoveryMetadataStartsWhileOwnershipSearchIsPending() async {
        let ownershipGate = AsyncGate()
        let metadataStarted = expectation(description: "Metadata overlaps ownership")
        let seed = MediaItem(
            id: "discovery-overlap", title: "Discovery", kind: .movie,
            locallyValidatedPlayableSource: false
        )
        let vm = ItemDetailViewModel(
            provider: nil, itemID: seed.id, initialItem: seed, isDiscoveryItem: true,
            externalMetadataResolver: { _, region in
                metadataStarted.fulfill()
                return .init(
                    enrichment: MetadataEnrichment(overview: .init(value: "Resolved", source: .tmdb)),
                    availability: ExternalTitleAvailability(regionCode: region)
                )
            },
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            crossServerSourceResolver: { _ in
                await ownershipGate.wait()
                return .init()
            }
        )
        defer { vm.suspendEnrichment() }
        let load = Task { await vm.load() }
        await fulfillment(of: [metadataStarted], timeout: 1)
        XCTAssertFalse(vm.artworkSourceIsReady, "Overlapping requests must not bypass ownership.")
        ownershipGate.open()
        await load.value
        XCTAssertEqual(vm.state.value?.item.overview, "Resolved")
        XCTAssertTrue(vm.artworkSourceIsReady)
    }

    func testOwnedDiscoveryDoesNotWaitForOrPublishSpeculativeExternalMetadata() async {
        let gate = AsyncGate()
        let completed = expectation(description: "Native detail completes without external metadata")
        let seed = MediaItem(
            id: "discovery-native", title: "Movie", kind: .movie,
            providerIDs: ["Tmdb": "123"], locallyValidatedPlayableSource: false
        )
        let owned = MediaItem(
            id: "owned", title: "Movie", kind: .movie, overview: "Library overview",
            providerIDs: ["Tmdb": "123"]
        )
        let provider = FakeMediaProvider(allItems: [owned], kind: .plex, accountID: "account")
        let vm = ItemDetailViewModel(
            provider: nil, itemID: seed.id, initialItem: seed, isDiscoveryItem: true,
            externalMetadataResolver: { _, region in
                await gate.wait()
                return .init(
                    enrichment: MetadataEnrichment(overview: .init(value: "External overview", source: .tmdb)),
                    availability: .init(regionCode: region)
                )
            },
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            alternateProviderResolver: { $0 == "account" ? provider : nil },
            crossServerSourceResolver: { _ in .init(sources: [
                MediaSourceRef(accountID: "account", itemID: owned.id, kind: .movie, providerKind: .plex)
            ]) }
        )
        defer { vm.suspendEnrichment() }
        let load = Task { await vm.load(); completed.fulfill() }
        await fulfillment(of: [completed], timeout: 2)
        gate.open()
        await load.value
        XCTAssertFalse(vm.isDiscoveryItem)
        XCTAssertEqual(vm.state.value?.item.id, owned.id)
        XCTAssertEqual(vm.state.value?.item.overview, owned.overview)
    }

    func testDiscoveryRestoresSnapshotWhileOwnershipAndMetadataArePending() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = DetailSnapshotCache(directory: directory)
        let seed = MediaItem(
            id: "cached-discovery", title: "Discovery", kind: .movie,
            locallyValidatedPlayableSource: false
        )
        var cached = seed
        cached.overview = "Previously resolved overview"
        await cache.store(.init(item: cached, children: []), for: "_|\(seed.id)")
        let gate = AsyncGate()
        let vm = ItemDetailViewModel(
            provider: nil, itemID: seed.id, initialItem: seed, isDiscoveryItem: true,
            externalMetadataResolver: { _, region in
                await gate.wait()
                return .init(enrichment: MetadataEnrichment(), availability: .init(regionCode: region))
            },
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            crossServerSourceResolver: { _ in await gate.wait(); return .init() },
            snapshotCache: cache
        )
        defer { vm.suspendEnrichment() }
        let load = Task { await vm.load() }
        await waitUntil { vm.state.value?.item.overview == cached.overview }
        XCTAssertEqual(vm.state.value?.item.overview, cached.overview)
        XCTAssertFalse(vm.artworkSourceIsReady)
        gate.open()
        await load.value
    }

    func testDiscoveryPagePersistsItsSnapshotForTheNextOpen() async throws {
        // Anime and other discovery titles have no library item, so they take
        // `loadDiscoveryDetail` rather than `load()`. That path never wrote a
        // snapshot, so reopening one always repainted placeholders while TV and
        // film pages restored instantly. Pin the write down.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("plozz-discovery-snapshot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = DetailSnapshotCache(directory: directory)
        let seed = MediaItem(
            id: "external-anime", title: "External anime", kind: .series,
            overview: "Cached by the discovery path", locallyValidatedPlayableSource: false
        )
        let vm = ItemDetailViewModel(
            provider: nil, itemID: seed.id, initialItem: seed, isDiscoveryItem: true,
            externalMetadataResolver: { _, region in
                ExternalTitleMetadata(
                    enrichment: MetadataEnrichment(),
                    availability: ExternalTitleAvailability(regionCode: region)
                )
            },
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            snapshotCache: cache
        )
        await vm.load()
        XCTAssertEqual(vm.state.value?.item.overview, "Cached by the discovery path")

        // `persistSnapshot` coalesces behind a short debounce, so poll the cache
        // rather than assuming the first write already landed.
        let key = "_|\(seed.id)"
        var stored: DetailSnapshotCache.Snapshot?
        for _ in 0..<50 {
            stored = await cache.snapshot(for: key)
            if stored != nil { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(stored?.item.id, seed.id, "Discovery pages must cache like library pages")
        XCTAssertEqual(stored?.item.overview, "Cached by the discovery path")
        vm.suspendEnrichment()
    }

    func testDiscoveryArtworkDoesNotWaitForRequestStatus() async {
        let gate = AsyncGate()
        let calls = LockedCounter()
        let seed = MediaItem(
            id: "external", title: "External movie", kind: .movie,
            locallyValidatedPlayableSource: false
        )
        let backdrop = URL(string: "https://art.example.test/discovery.jpg")!
        let vm = ItemDetailViewModel(
            provider: nil, itemID: seed.id, initialItem: seed, isDiscoveryItem: true,
            discoveryStatusRefresh: { _ in
                _ = calls.increment()
                await gate.wait()
                return .init(status: .pending)
            },
            externalMetadataResolver: { _, region in
                .init(
                    enrichment: MetadataEnrichment(
                        backdropCandidates: [SourcedValue(value: backdrop, source: .tmdb)]
                    ),
                    availability: ExternalTitleAvailability(regionCode: region)
                )
            },
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        defer { vm.suspendEnrichment() }
        let load = Task { await vm.load() }
        await waitUntil { calls.value == 1 }
        XCTAssertTrue(vm.artworkSourceIsReady)
        XCTAssertEqual(vm.state.value?.item.heroBackdropURL, backdrop)
        XCTAssertNil(vm.state.value?.item.availability)
        gate.open()
        await load.value
        XCTAssertTrue(vm.artworkSourceIsReady)
        XCTAssertEqual(vm.state.value?.item.availability, .pending)
        XCTAssertEqual(vm.state.value?.item.heroBackdropURL, backdrop)
    }

    func testProviderFreeDiscoveryLoadsMetadataAndRequestStatus() async {
        let seed = MediaItem(
            id: "external", title: "External movie", kind: .movie,
            overview: "Original feed overview",
            locallyValidatedPlayableSource: false
        )
        let vm = ItemDetailViewModel(
            provider: nil, itemID: seed.id, initialItem: seed, isDiscoveryItem: true,
            discoveryStatusRefresh: { _ in .init(status: .pending) },
            externalMetadataResolver: { _, region in
                .init(
                    enrichment: MetadataEnrichment(
                        title: SourcedValue(value: "Localized movie", source: .tmdb),
                        overview: SourcedValue(value: "External overview", source: .tmdb)
                    ),
                    availability: ExternalTitleAvailability(regionCode: region)
                )
            },
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        defer { vm.suspendEnrichment() }
        await vm.load()
        vm.resumeEnrichmentIfNeeded()
        XCTAssertTrue(vm.isDiscoveryItem)
        XCTAssertEqual(vm.state.value?.item.id, seed.id)
        XCTAssertEqual(vm.state.value?.item.title, "Localized movie")
        XCTAssertEqual(vm.state.value?.item.overview, "External overview")
        XCTAssertEqual(vm.state.value?.item.availability, .pending)
        XCTAssertEqual(vm.state.value?.item.ownershipPresentation().canPlay, false)
        XCTAssertNil(vm.currentSourceForDisplay)
        XCTAssertNil(vm.themeMusicPlaybackID)
        let music = await vm.resolveThemeMusic()
        XCTAssertNil(music)
    }

    func testExternalDetailWithoutMatchingLibraryCopyStaysUnplayable() async {
        let seed = MediaItem(
            id: "external",
            title: "Loki",
            kind: .series,
            providerIDs: ["Tmdb": "84958"],
            locallyValidatedPlayableSource: false
        )
        let wrongMovie = MediaItem(
            id: "movie",
            title: "Loki",
            kind: .movie,
            providerIDs: ["Tmdb": "84958"]
        )
        let provider = FakeMediaProvider(allItems: [wrongMovie])
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: seed.id,
            initialItem: seed,
            isDiscoveryItem: true,
            externalMetadataResolver: { _, region in
                ExternalTitleMetadata(
                    enrichment: MetadataEnrichment(
                        overview: SourcedValue(value: "External overview", source: .tmdb)
                    ),
                    availability: ExternalTitleAvailability(regionCode: region)
                )
            },
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            alternateProviderResolver: { _ in provider },
            crossServerSourceResolver: { external in
                await CrossServerSourceResolver.resolveWithEvidence(
                    primary: external,
                    otherAccountIDs: ["account"],
                    search: { _, _ in [wrongMovie] }
                )
            }
        )

        await vm.load()

        XCTAssertTrue(vm.isDiscoveryItem)
        XCTAssertEqual(vm.state.value?.item.id, seed.id)
        XCTAssertEqual(vm.state.value?.item.overview, "External overview")
        XCTAssertEqual(vm.state.value?.item.ownershipPresentation().canPlay, false)
        XCTAssertTrue(provider.itemCallCounts.isEmpty)
    }

    func testDiscoveryOwnershipProbeIgnoresInactiveAndWrongKindSources() async {
        let seed = MediaItem(
            id: "external",
            title: "Loki",
            kind: .series,
            locallyValidatedPlayableSource: false
        )
        let provider = FakeMediaProvider(allItems: [])
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: seed.id,
            initialItem: seed,
            isDiscoveryItem: true,
            externalMetadataResolver: { _, region in
                ExternalTitleMetadata(
                    enrichment: MetadataEnrichment(),
                    availability: ExternalTitleAvailability(regionCode: region)
                )
            },
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            alternateProviderResolver: { $0 == "active" ? provider : nil },
            crossServerSourceResolver: { _ in .init(sources: [
                MediaSourceRef(accountID: "removed", itemID: "show", kind: .series),
                MediaSourceRef(accountID: "active", itemID: "movie", kind: .movie)
            ]) }
        )

        await vm.load()

        XCTAssertTrue(vm.isDiscoveryItem)
        XCTAssertTrue(provider.itemCallCounts.isEmpty)
        XCTAssertEqual(vm.state.value?.item.ownershipPresentation().canPlay, false)
    }

    func testCancelledDiscoveryProbeCannotPromoteTheDetail() async {
        let seed = MediaItem(
            id: "external",
            title: "Loki",
            kind: .series,
            locallyValidatedPlayableSource: false
        )
        let provider = FakeMediaProvider(allItems: [])
        let entered = AsyncGate()
        let release = AsyncGate()
        let metadataEntered = AsyncGate()
        let metadataCancelled = expectation(description: "Speculative metadata is cancelled with the page")
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: seed.id,
            initialItem: seed,
            isDiscoveryItem: true,
            externalMetadataResolver: { _, region in
                await withTaskCancellationHandler {
                    metadataEntered.open()
                    await release.wait()
                    return .init(
                        enrichment: MetadataEnrichment(overview: .init(value: "Late metadata", source: .tmdb)),
                        availability: .init(regionCode: region)
                    )
                } onCancel: { metadataCancelled.fulfill() }
            },
            alternateProviderResolver: { _ in provider },
            crossServerSourceResolver: { _ in
                entered.open()
                await release.wait()
                return .init(sources: [MediaSourceRef(accountID: "account", itemID: "show", kind: .series)])
            }
        )
        let load = Task { await vm.load() }
        await entered.wait()
        await metadataEntered.wait()
        load.cancel()
        await fulfillment(of: [metadataCancelled], timeout: 1)
        release.open()
        await load.value

        XCTAssertTrue(vm.isDiscoveryItem)
        XCTAssertEqual(vm.state.value?.item.id, seed.id)
        XCTAssertNil(vm.state.value?.item.overview)
        XCTAssertTrue(provider.itemCallCounts.isEmpty)
    }

    func testDetailEnvironmentProbesLibraryAfterAnIndexMiss() async throws {
        let provider = FakeMediaProvider(allItems: [])
        let entered = AsyncGate()
        let release = AsyncGate()
        let environment = DetailOpenEnvironment(
            resolveProvider: { _ in provider },
            resolveOptionalProvider: { _ in provider },
            identitySources: { _ in [] },
            crossServerSourceResolver: { _ in
                entered.open()
                await release.wait()
                return .init()
            }
        )
        let vm = try environment.makeViewModel(
            for: MediaItem(
                id: "external",
                title: "Loki",
                kind: .series,
                locallyValidatedPlayableSource: false
            ),
            libraryOrigin: nil
        )
        let load = Task { await vm.load() }
        await entered.wait()
        load.cancel()
        release.open()
        await load.value

        XCTAssertTrue(vm.isDiscoveryItem)
        XCTAssertTrue(provider.itemCallCounts.isEmpty)
    }

    func testMissingSourceFailsBeforeConstructingADetailModel() {
        let environment = DetailOpenEnvironment(
            resolveProvider: { _ in throw AppError.unauthorized },
            resolveOptionalProvider: { _ in nil },
            identitySources: { _ in [] },
            crossServerSourceResolver: nil
        )
        let item = MediaItem(id: "saved", title: "Saved", kind: .movie, sourceAccountID: "removed")
        XCTAssertThrowsError(try environment.makeViewModel(for: item, libraryOrigin: nil)) {
            XCTAssertEqual($0 as? AppError, .unauthorized)
        }
        XCTAssertThrowsError(try environment.makeSeriesContextViewModel(
            seriesID: "series", seed: item, sourceAccountID: nil, originAccountID: "removed"
        )) {
            XCTAssertEqual($0 as? AppError, .unauthorized)
        }
    }

    func testExternalDetailsDoNotRequireAProviderEvenWithAnInactiveAccountTag() throws {
        let environment = DetailOpenEnvironment(
            resolveProvider: { _ in
                XCTFail("External metadata must not resolve a media server")
                throw AppError.unauthorized
            },
            resolveOptionalProvider: { _ in nil },
            identitySources: { _ in [] },
            crossServerSourceResolver: nil
        )
        for account: String? in [nil, "removed"] {
            let item = MediaItem(
                id: "external", title: "Watchlist", kind: .movie,
                locallyValidatedPlayableSource: false, sourceAccountID: account
            )
            let model = try environment.makeViewModel(for: item, libraryOrigin: nil)
            XCTAssertTrue(model.isDiscoveryItem)
            XCTAssertEqual(model.state.value?.item.id, item.id)
            XCTAssertEqual(model.state.value?.item.ownershipPresentation().canPlay, false)
            XCTAssertNil(model.currentSourceForDisplay)
        }
    }

    func testStaleIndexCannotRouteAnExternalIDToThePrimaryProvider() throws {
        let primary = FakeMediaProvider(allItems: [], kind: .plex, accountID: "primary")
        let removed = MediaSourceRef(accountID: "removed", itemID: "42", kind: .movie)
        let environment = DetailOpenEnvironment(
            resolveProvider: { _ in
                XCTFail("A stale index must not turn an external ID into a primary-server request")
                return primary
            },
            resolveOptionalProvider: { $0 == "primary" ? primary : nil },
            identitySources: { _ in [removed] },
            crossServerSourceResolver: nil
        )
        var item = MediaItem(
            id: "external", title: "Watchlist", kind: .movie, locallyValidatedPlayableSource: false
        )
        item.sources = [removed]
        let model = try environment.makeViewModel(for: item, libraryOrigin: nil)
        XCTAssertTrue(model.isDiscoveryItem)
        XCTAssertEqual(model.state.value?.item.id, "external")
        XCTAssertEqual(model.state.value?.item.sources, [])
        XCTAssertNil(model.currentSourceForDisplay)
        XCTAssertTrue(primary.itemCallCounts.isEmpty)
    }

    func testExternalDetailSelectsTheSurvivingIndexedCopyUsingItsOwnID() throws {
        let live = FakeMediaProvider(allItems: [], kind: .jellyfin, accountID: "live")
        let environment = DetailOpenEnvironment(
            resolveProvider: { accountID in
                XCTAssertEqual(accountID, "live")
                return live
            },
            resolveOptionalProvider: { $0 == "live" ? live : nil },
            identitySources: { _ in [
                MediaSourceRef(accountID: "removed", itemID: "42", kind: .movie, locality: .local),
                MediaSourceRef(accountID: "live", itemID: "live-id", kind: .movie, locality: .remote)
            ] },
            crossServerSourceResolver: nil
        )
        let item = MediaItem(
            id: "external", title: "Watchlist", kind: .movie, locallyValidatedPlayableSource: false
        )
        let model = try environment.makeViewModel(for: item, libraryOrigin: nil)
        XCTAssertFalse(model.isDiscoveryItem)
        XCTAssertEqual(model.state.value?.item.id, "live-id")
        XCTAssertEqual(model.currentSourceForDisplay?.accountID, "live")
        XCTAssertEqual(model.currentSourceForDisplay?.itemID, "live-id")
        XCTAssertEqual(model.state.value?.item.sources.map(\.accountID), ["live"])
    }

    func testDetailSelectionSkipsRemovedSourcesWithoutSendingTheirItemIDToAnotherServer() async throws {
        let native = MediaItem(id: "live-id", title: "Saved", kind: .movie, sourceAccountID: "live")
        let live = FakeMediaProvider(allItems: [native], kind: .jellyfin, accountID: "live")
        var item = MediaItem(id: "old-id", title: "Saved", kind: .movie, sourceAccountID: "removed")
        item.sources = [
            MediaSourceRef(accountID: "removed", itemID: "old-id", kind: .movie, locality: .local),
            MediaSourceRef(accountID: "live", itemID: "live-id", kind: .movie, locality: .remote)
        ]
        let environment = DetailOpenEnvironment(
            resolveProvider: { accountID in
                guard accountID == "live" else { throw AppError.unauthorized }
                return live
            },
            resolveOptionalProvider: { $0 == "live" ? live : nil },
            identitySources: { _ in [] },
            crossServerSourceResolver: nil
        )
        let model = try environment.makeViewModel(for: item, libraryOrigin: nil)
        XCTAssertEqual(model.currentSourceForDisplay?.accountID, "live")
        XCTAssertEqual(model.currentSourceForDisplay?.itemID, "live-id")
        XCTAssertEqual(model.state.value?.item.sources.map(\.accountID), ["live"])
        XCTAssertTrue(live.itemCallCounts.isEmpty)
        defer { model.suspendEnrichment() }
        await model.load()
        XCTAssertEqual(model.state.value?.item.id, "live-id")
        XCTAssertEqual(model.state.value?.item.sourceAccountID, "live")
        XCTAssertEqual(live.itemCallCount(for: "old-id"), 0)
    }

    func testSeriesContextResolvesItsOriginWhenTheSeedHasNoSource() throws {
        let provider = FakeMediaProvider(allItems: [], kind: .plex, accountID: "origin")
        var requested: [String?] = []
        let environment = DetailOpenEnvironment(
            resolveProvider: { accountID in
                requested.append(accountID)
                guard accountID == "origin" else { throw AppError.unauthorized }
                return provider
            },
            resolveOptionalProvider: { _ in provider },
            identitySources: { _ in [] },
            crossServerSourceResolver: nil
        )
        let model = try environment.makeSeriesContextViewModel(
            seriesID: "series", seed: .init(id: "season", title: "Season", kind: .season),
            sourceAccountID: nil, originAccountID: "origin"
        )
        XCTAssertEqual(requested, ["origin", "origin"], "Explicit season entry validates its owner before selection")
        XCTAssertEqual(model.currentSourceForDisplay?.accountID, "origin")
    }

    func testSeriesResumeFindsNextEpisodeBeyondSixtyTitles() async {
        let show = series("old-series")
        let nextEpisode = MediaItem(
            id: "old-next",
            title: "Next Episode",
            kind: .episode,
            episodeNumber: 2,
            seriesID: show.id
        )
        let provider = FakeMediaProvider(allItems: [show])
        provider.continueWatchingItems = (0..<125).map {
            MediaItem(id: "other-\($0)", title: "Other \($0)", kind: .movie)
        } + [nextEpisode]
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: show.id,
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        await vm.load()
        XCTAssertEqual(vm.serverResumeEpisode?.id, nextEpisode.id)
    }

    func testDiscoveryLoadsRichMetadataWithoutCallingMediaProvider() async {
        var seed = MediaItem(
            id: "seer:movie:42",
            title: "External Movie",
            kind: .movie,
            providerIDs: ["Tmdb": "42"],
            availability: .unknown
        )
        seed.posterURL = URL(string: "https://image.test/seed.jpg")
        let provider = FakeMediaProvider(allItems: [])
        let release = TitleReleaseEvent(
            kind: .digital,
            date: Date(timeIntervalSince1970: 1_900_000_000),
            regionCode: "US"
        )
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: seed.id,
            initialItem: seed,
            isDiscoveryItem: true,
            externalMetadataResolver: { _, region in
                ExternalTitleMetadata(
                    enrichment: MetadataEnrichment(
                        overview: SourcedValue(
                            value: "A rich external overview.",
                            source: .tmdb
                        ),
                        genres: SourcedValue(
                            value: ["Drama"],
                            source: .tmdb
                        ),
                        cast: SourcedValue(
                            value: [
                                MediaPerson(
                                    id: "person:1",
                                    name: "Actor",
                                    kind: "Actor"
                                )
                            ],
                            source: .tmdb
                        )
                    ),
                    availability: ExternalTitleAvailability(
                        regionCode: region,
                        releaseEvents: [release]
                    )
                )
            },
            availabilityRegionCode: "US",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()

        XCTAssertEqual(provider.itemCallCount(for: seed.id), 0)
        XCTAssertEqual(vm.state.value?.item.overview, "A rich external overview.")
        XCTAssertEqual(vm.state.value?.item.genres, ["Drama"])
        XCTAssertEqual(
            vm.state.value?.item.cast.map { $0.name },
            ["Actor"]
        )
        XCTAssertEqual(
            vm.state.value?.externalAvailability?.releaseEvents,
            [release]
        )
        XCTAssertEqual(vm.state.value?.childrenLoaded, true)
    }

    func testDiscoveryRatingsReceiveIDsFromMetadataEnrichment() async {
        let seed = MediaItem(
            id: "seer:movie:42",
            title: "External Movie",
            kind: .movie,
            providerIDs: ["Tmdb": "42"],
            availability: .unknown
        )
        let ratings = CapturingDiscoveryRatingsProvider()
        let vm = ItemDetailViewModel(
            provider: FakeMediaProvider(allItems: []),
            itemID: seed.id,
            initialItem: seed,
            isDiscoveryItem: true,
            externalMetadataResolver: { _, region in
                ExternalTitleMetadata(
                    enrichment: MetadataEnrichment(
                        externalIDs: [
                            "Imdb": SourcedValue(
                                value: "tt1234567",
                                source: .tmdb
                            )
                        ]
                    ),
                    availability: ExternalTitleAvailability(regionCode: region)
                )
            },
            ratingsProvider: ratings,
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()

        XCTAssertEqual(ratings.seenItem?.providerID(.imdb), "tt1234567")
        XCTAssertEqual(vm.state.value?.item.ratings.map(\.source), [.imdb])
    }

    func testDiscoveryMetadataPaintsBeforeRatingsFinish() async {
        let seed = MediaItem(
            id: "seer:movie:42",
            title: "External Movie",
            kind: .movie,
            availability: .unknown
        )
        let gate = AsyncGate()
        let ratings = CapturingDiscoveryRatingsProvider(gate: gate)
        let vm = ItemDetailViewModel(
            provider: FakeMediaProvider(allItems: []),
            itemID: seed.id,
            initialItem: seed,
            isDiscoveryItem: true,
            externalMetadataResolver: { _, region in
                ExternalTitleMetadata(
                    enrichment: MetadataEnrichment(
                        overview: SourcedValue(
                            value: "Paint this first.",
                            source: .tmdb
                        )
                    ),
                    availability: ExternalTitleAvailability(regionCode: region)
                )
            },
            ratingsProvider: ratings,
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        let load = Task { await vm.load() }
        while ratings.seenItem == nil { await Task.yield() }

        XCTAssertEqual(vm.state.value?.item.overview, "Paint this first.")
        XCTAssertTrue(vm.state.value?.item.ratings.isEmpty == true)

        gate.open()
        await load.value
        XCTAssertEqual(vm.state.value?.item.ratings.map(\.source), [.imdb])
    }

    func testLateDiscoveryStatusRefreshPreservesRichMetadata() async {
        let seed = MediaItem(
            id: "seer:movie:42",
            title: "External Movie",
            kind: .movie,
            providerIDs: ["Tmdb": "42"],
            availability: .unknown
        )
        let provider = FakeMediaProvider(allItems: [])
        let firstStatusGate = AsyncGate()
        let statusCalls = LockedCounter()
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: seed.id,
            initialItem: seed,
            isDiscoveryItem: true,
            discoveryStatusRefresh: { _ in
                if statusCalls.increment() == 1 {
                    await firstStatusGate.wait()
                }
                return .init(status: .processing)
            },
            externalMetadataResolver: { _, region in
                ExternalTitleMetadata(
                    enrichment: MetadataEnrichment(
                        overview: SourcedValue(
                            value: "Enriched while status was in flight.",
                            source: .tmdb
                        )
                    ),
                    availability: ExternalTitleAvailability(
                        regionCode: region,
                        watchOffers: [
                            TitleWatchOffer(
                                providerID: 1,
                                providerName: "Max",
                                kind: .subscription,
                                regionCode: region
                            )
                        ]
                    )
                )
            },
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        let staleRefresh = Task {
            await vm.refreshDiscoveryStatusNow()
        }
        await waitUntil { statusCalls.value >= 1 }
        await vm.load()
        XCTAssertEqual(
            vm.state.value?.item.overview,
            "Enriched while status was in flight."
        )

        firstStatusGate.open()
        await staleRefresh.value

        XCTAssertEqual(
            vm.state.value?.item.overview,
            "Enriched while status was in flight."
        )
        XCTAssertEqual(
            vm.state.value?.externalAvailability?.watchOffers.first?.providerName,
            "Max"
        )
        XCTAssertEqual(vm.state.value?.item.availability, .processing)
    }

    func testDiscoveryQueueOnlyChangesUpdateUnreleasedMovieStatus() async throws {
        let seed = MediaItem(
            id: "seer:movie:42", title: "Future Movie", kind: .movie,
            releaseDate: MediaItem.calendarDayReleaseDate(from: "2099-10-20"),
            providerIDs: ["Tmdb": "42"], availability: .processing,
            locallyValidatedPlayableSource: false, hasRequestDownloadActivity: false
        )
        let calls = LockedCounter()
        let vm = ItemDetailViewModel(
            provider: FakeMediaProvider(allItems: []), itemID: seed.id, initialItem: seed,
            isDiscoveryItem: true,
            discoveryStatusRefresh: { _ in
                .init(status: .processing, hasDownloadActivity: calls.increment() == 1)
            }
        )
        XCTAssertEqual(vm.state.value?.item.heroCTA(seerConnected: true), .awaitingRelease)
        await vm.refreshDiscoveryStatusNow()
        XCTAssertEqual(vm.state.value?.item.hasRequestDownloadActivity, true)
        XCTAssertEqual(vm.state.value?.item.heroCTA(seerConnected: true), .requested)
        let queued = try XCTUnwrap(vm.state.value?.item)
        XCTAssertEqual(HeroDiscoveryStatus.merging([queued], into: [seed]).first?.hasRequestDownloadActivity, true)
        await vm.refreshDiscoveryStatusNow()
        XCTAssertEqual(vm.state.value?.item.hasRequestDownloadActivity, false)
        XCTAssertEqual(vm.state.value?.item.heroCTA(seerConnected: true), .awaitingRelease)
        XCTAssertEqual(vm.state.value?.item.releaseDate, seed.releaseDate)
        let merged = HeroDiscoveryStatus.merging([try XCTUnwrap(vm.state.value?.item)], into: [queued])
        XCTAssertEqual(merged.first?.hasRequestDownloadActivity, false)
    }

    func testLoadFetchesSeasonsAsChildren() async {
        let provider = FakeMediaProvider(allItems: [])
        provider.childrenByParent = [
            "show": [season("s1", "Book One: Water"), season("s2", "Book Two: Earth")]
        ]
        provider.allItems = [series("show")]
        let vm = ItemDetailViewModel(provider: provider, itemID: "show")

        await vm.load()

        XCTAssertEqual(vm.state.value?.item.id, "show")
        XCTAssertEqual(vm.state.value?.children.map(\.id), ["s1", "s2"])
    }

    func testAtmosProbeUpdatesBadgeAfterFirstPaint() async {
        let item = MediaItem(
            id: "movie",
            title: "Movie",
            kind: .movie,
            mediaInfo: MediaSourceMetadata(
                container: "mkv",
                sourceRevision: "rev-1",
                audio: .init(codec: "eac3", channels: 6, channelLayout: "5.1")
            )
        )
        let provider = FakeMediaProvider(allItems: [item])
        let probeGate = AsyncGate()
        provider.supplementalFactsGate = { await probeGate.wait() }
        provider.supplementalFactsByItem["movie"] = ProbedStreamFacts(
            audioCodec: "eac3",
            audioChannels: 6,
            audioIsAtmos: true
        )
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "movie",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()
        XCTAssertEqual(vm.state.value?.item.mediaInfo?.audio?.profile, nil)

        probeGate.open()
        await waitUntil {
            vm.state.value?.item.mediaInfo?.audio?.profile == "Dolby Atmos"
        }

        XCTAssertEqual(provider.supplementalProbeCount, 1)
        XCTAssertEqual(
            vm.state.value?.item.technicalBadges.map(\.label),
            ["Dolby Digital+", "Dolby Atmos"]
        )
    }

    func testShareProbeCreatesAtmosMetadataWithoutServerStreamFacts() async {
        let item = MediaItem(
            id: "share-movie",
            title: "Movie",
            kind: .movie,
            sourceAccountID: "share",
            versions: [
                MediaVersion(
                    id: "Movies/Movie.mkv",
                    container: "mkv",
                    sourceItemID: "share-movie",
                    sourceAccountID: "share"
                )
            ]
        )
        let provider = FakeMediaProvider(allItems: [item], kind: .mediaShare)
        provider.supplementalFactsByItem[item.id] = ProbedStreamFacts(
            videoWidth: 3840,
            videoHeight: 2160,
            videoRangeType: "DOVI",
            videoCodec: "hevc",
            audioTrackID: 1,
            audioCodec: "eac3",
            audioChannels: 6,
            audioIsAtmos: true
        )
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: item.id,
            sourceAccountID: "share",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()
        await waitUntil {
            vm.state.value?.item.mediaInfo?.audio?.profile == "Dolby Atmos"
        }

        XCTAssertEqual(vm.state.value?.item.mediaInfo?.video?.videoRangeType, "DOVI")
        XCTAssertEqual(vm.state.value?.item.versions.first?.audioProfile, "Dolby Atmos")
        XCTAssertEqual(
            vm.state.value?.item.versions.first?.technicalBadges.map { $0.label },
            ["4K", "Dolby Vision", "Dolby Digital+", "Dolby Atmos"]
        )
    }

    func testEmbyHDR10PlusProbeUpdatesDetailDespiteKnownAtmos() async {
        let item = MediaItem(
            id: "hdr-movie", title: "HDR movie", kind: .movie,
            mediaInfo: MediaSourceMetadata(
                container: "mp4", sourceRevision: "hdr-r1",
                video: .init(codec: "hevc", videoRangeType: "HDR10"),
                audio: .init(codec: "eac3", profile: "Dolby Atmos")))
        let provider = FakeMediaProvider(allItems: [item], kind: .emby)
        let gate = AsyncGate()
        provider.supplementalFactsGate = { await gate.wait() }
        provider.supplementalFactsByItem[item.id] = .init(videoRangeType: "HDR10Plus")
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id,
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache())
        await vm.load()
        XCTAssertEqual(vm.state.value?.item.mediaInfo?.video?.videoRangeType, "HDR10")
        gate.open()
        await waitUntil { vm.state.value?.item.mediaInfo?.video?.videoRangeType == "HDR10Plus" }
        XCTAssertEqual(provider.supplementalProbeCount, 1)
        XCTAssertEqual(vm.state.value?.item.mediaInfo?.audio?.profile, "Dolby Atmos")
    }

    func testShareHDRProbeRunsDespiteKnownAtmosAndUpdatesSelectedVersionAfterFirstPaint() async {
        let metadata = MediaSourceMetadata(
            sourceRevision: "share-r1",
            video: .init(codec: "av1", width: 3840, height: 2160, videoRangeType: "HDR10"),
            audio: .init(codec: "eac3", profile: "Dolby Atmos", channels: 6))
        let item = MediaItem(
            id: "share-hdr", title: "Share HDR", kind: .movie, mediaInfo: metadata,
            versions: [
                .init(id: "movie.mkv", isDefault: true, videoRange: "HDR10",
                      audioProfile: "Dolby Atmos", sourceMetadata: metadata),
                .init(id: "alternate.mkv", videoRange: "SDR")
            ])
        let provider = FakeMediaProvider(allItems: [item], kind: .mediaShare)
        let gate = AsyncGate()
        provider.supplementalFactsGate = { await gate.wait() }
        provider.supplementalFactsByItem[item.id] = .init(videoRangeType: "HDR10Plus")
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id,
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache())
        await vm.load()
        XCTAssertEqual(vm.state.value?.item.mediaInfo?.video?.videoRangeType, "HDR10")
        await waitUntil { provider.supplementalProbeCount == 1 }
        gate.open()
        await waitUntil { vm.state.value?.item.mediaInfo?.video?.videoRangeType == "HDR10Plus" }
        XCTAssertEqual(vm.state.value?.item.mediaInfo?.audio?.profile, "Dolby Atmos")
        XCTAssertEqual(vm.state.value?.item.mediaInfo?.sourceRevision, "share-r1")
        XCTAssertEqual(vm.state.value?.item.versions.first?.videoRange, "HDR10Plus")
        XCTAssertEqual(vm.state.value?.item.versions.first?.audioProfile, "Dolby Atmos")
        XCTAssertEqual(vm.state.value?.item.versions.last?.videoRange, "SDR")
        vm.suspendEnrichment()
    }

    func testShareAtmosProbeCannotDemoteKnownDolbyVision() async {
        let item = MediaItem(
            id: "share-dv", title: "Share DV", kind: .movie,
            mediaInfo: .init(
                video: .init(codec: "hevc", width: 3840, height: 2160, videoRangeType: "DOVI"),
                audio: .init(codec: "eac3", channels: 6)),
            versions: [.init(id: "movie.mkv", videoRange: "DOVI")])
        let provider = FakeMediaProvider(allItems: [item], kind: .mediaShare)
        provider.supplementalFactsByItem[item.id] = .init(videoRangeType: "HDR10Plus", audioIsAtmos: true)
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id,
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache())
        await vm.load()
        await waitUntil { vm.state.value?.item.mediaInfo?.audio?.profile == "Dolby Atmos" }
        XCTAssertEqual(vm.state.value?.item.mediaInfo?.video?.videoRangeType, "DOVI")
        XCTAssertEqual(vm.state.value?.item.versions.first?.videoRange, "DOVI")
        XCTAssertEqual(vm.state.value?.item.versions.first?.sourceMetadata?.video?.videoRangeType, "DOVI")
        vm.suspendEnrichment()
    }

    func testLateShareProbeCannotEnrichAnotherAccountWithTheSameItemID() async {
        let oldItem = MediaItem(id: "movie", title: "Movie", kind: .movie, sourceAccountID: "old")
        let newItem = MediaItem(
            id: "movie", title: "Movie", kind: .movie,
            mediaInfo: .init(
                video: .init(codec: "h264", width: 1920, height: 1080, videoRangeType: "SDR"),
                audio: .init(codec: "eac3", profile: "Dolby Atmos", channels: 6)),
            sourceAccountID: "new")
        let old = FakeMediaProvider(allItems: [oldItem], kind: .mediaShare, accountID: "old")
        let new = FakeMediaProvider(allItems: [newItem], kind: .mediaShare, accountID: "new")
        let gate = AsyncGate()
        let returned = LockedFlag()
        old.supplementalFactsGate = {
            await gate.wait()
            returned.set()
        }
        old.supplementalFactsByItem[oldItem.id] = .init(
            videoWidth: 3840, videoHeight: 2160, videoRangeType: "HDR10Plus", audioIsAtmos: true)
        let vm = ItemDetailViewModel(
            provider: old, itemID: oldItem.id, sourceAccountID: "old",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            initialSources: [
                MediaSourceRef(accountID: "old", itemID: oldItem.id),
                MediaSourceRef(accountID: "new", itemID: newItem.id)
            ],
            alternateProviderResolver: { $0 == "new" ? new : old })
        await vm.load()
        await waitUntil { old.supplementalProbeCount == 1 }
        await vm.switchToSource(accountID: "new")
        gate.open()
        await waitUntil { returned.value }
        XCTAssertEqual(vm.state.value?.item.sourceAccountID, "new")
        XCTAssertEqual(vm.state.value?.item.mediaInfo?.video?.videoRangeType, "SDR")
        XCTAssertEqual(vm.state.value?.item.mediaInfo?.video?.width, 1920)
        XCTAssertEqual(new.supplementalProbeCount, 0)
        vm.suspendEnrichment()
    }

    func testShareDolbyVisionProofSurvivesOnlyTheSameSourceRevision() async {
        for sameRevision in [true, false] {
            let fresh = MediaItem(
                id: "dv-movie", title: "DV", kind: .movie,
                mediaInfo: .init(
                    sourceRevision: sameRevision ? "share-r1" : "share-r2",
                    video: .init(codec: "hevc", width: 3840, height: 2160, videoRangeType: "HDR10"),
                    audio: .init(codec: "aac", channels: 2)))
            var cached = fresh
            cached.mediaInfo?.sourceRevision = "share-r1"
            cached.mediaInfo?.video?.videoRangeType = "DOVI"
            let provider = FakeMediaProvider(allItems: [fresh], kind: .mediaShare)
            let vm = ItemDetailViewModel(
                provider: provider, itemID: fresh.id, initialItem: cached,
                onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
                trailerCache: TrailerResolutionCache())
            await vm.load()
            XCTAssertEqual(
                vm.state.value?.item.mediaInfo?.video?.videoRangeType, sameRevision ? "DOVI" : "HDR10")
            vm.suspendEnrichment()
        }
    }

    func testHDR10PlusConfirmationSurvivesOnlyTheSameSourceRevision() async {
        for sameRevision in [true, false] {
            let fresh = MediaItem(
                id: "hdr-movie", title: "HDR movie", kind: .movie,
                mediaInfo: MediaSourceMetadata(
                    container: "mp4", sourceRevision: sameRevision ? "hdr-r1" : "hdr-r2",
                    video: .init(codec: "hevc", videoRangeType: "HDR10"),
                    audio: .init(codec: "aac")))
            var cached = fresh
            cached.mediaInfo?.sourceRevision = "hdr-r1"
            cached.mediaInfo?.video?.videoRangeType = "HDR10Plus"
            let provider = FakeMediaProvider(allItems: [fresh], kind: .emby)
            let vm = ItemDetailViewModel(
                provider: provider, itemID: fresh.id, initialItem: cached,
                onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
                trailerCache: TrailerResolutionCache())
            await vm.load()
            XCTAssertEqual(
                vm.state.value?.item.mediaInfo?.video?.videoRangeType, sameRevision ? "HDR10Plus" : "HDR10")
        }
    }

    func testAtmosProbeDoesNotRunWhenServerAlreadyReportsAtmos() async {
        let item = MediaItem(
            id: "movie",
            title: "Movie",
            kind: .movie,
            mediaInfo: MediaSourceMetadata(
                container: "mkv",
                sourceRevision: "rev-1",
                audio: .init(codec: "eac3", profile: "Dolby Atmos", channels: 6)
            )
        )
        let provider = FakeMediaProvider(allItems: [item])
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "movie",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()
        for _ in 0..<20 { await Task.yield() }

        XCTAssertEqual(provider.supplementalProbeCount, 0)
        XCTAssertEqual(vm.state.value?.item.mediaInfo?.audio?.profile, "Dolby Atmos")
    }

    func testConfirmedAtmosSurvivesRefreshForSameSourceRevision() async {
        let fresh = MediaItem(
            id: "movie",
            title: "Movie",
            kind: .movie,
            mediaInfo: MediaSourceMetadata(
                container: "mkv",
                sourceRevision: "rev-1",
                audio: .init(codec: "eac3", channels: 6)
            )
        )
        var cached = fresh
        cached.mediaInfo?.audio?.profile = "Dolby Atmos"
        let provider = FakeMediaProvider(allItems: [fresh])
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "movie",
            initialItem: cached,
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()
        for _ in 0..<20 { await Task.yield() }

        XCTAssertEqual(vm.state.value?.item.mediaInfo?.audio?.profile, "Dolby Atmos")
        XCTAssertEqual(provider.supplementalProbeCount, 0)
    }

    func testConfirmedAtmosIsDroppedWhenSourceRevisionChanges() async {
        let fresh = MediaItem(
            id: "movie",
            title: "Movie",
            kind: .movie,
            mediaInfo: MediaSourceMetadata(
                container: "mkv",
                sourceRevision: "rev-2",
                audio: .init(codec: "eac3", channels: 6)
            )
        )
        var cached = fresh
        cached.mediaInfo?.sourceRevision = "rev-1"
        cached.mediaInfo?.audio?.profile = "Dolby Atmos"
        let provider = FakeMediaProvider(allItems: [fresh])
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "movie",
            initialItem: cached,
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()
        await waitUntil { provider.supplementalProbeCount == 1 }

        XCTAssertNil(vm.state.value?.item.mediaInfo?.audio?.profile)
    }

    func testSwitchingFromPlexToEmbyStartsEmbyAtmosProbe() async {
        let plexItem = MediaItem(
            id: "plex-movie",
            title: "Movie",
            kind: .movie,
            mediaInfo: MediaSourceMetadata(
                container: "mkv",
                sourceRevision: "plex-rev",
                audio: .init(codec: "truehd", profile: "Dolby Atmos", channels: 8)
            ),
            sourceAccountID: "plex"
        )
        let embyItem = MediaItem(
            id: "emby-movie",
            title: "Movie",
            kind: .movie,
            mediaInfo: MediaSourceMetadata(
                container: "mkv",
                sourceRevision: "emby-rev",
                audio: .init(codec: "eac3", channels: 6)
            ),
            sourceAccountID: "emby"
        )
        let plex = FakeMediaProvider(allItems: [plexItem], kind: .plex)
        let emby = FakeMediaProvider(allItems: [embyItem], kind: .emby)
        emby.supplementalFactsByItem["emby-movie"] = ProbedStreamFacts(
            audioCodec: "eac3",
            audioChannels: 6,
            audioIsAtmos: true
        )
        let vm = ItemDetailViewModel(
            provider: plex,
            itemID: "plex-movie",
            sourceAccountID: "plex",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            initialSources: [
                MediaSourceRef(accountID: "plex", itemID: "plex-movie"),
                MediaSourceRef(accountID: "emby", itemID: "emby-movie")
            ],
            alternateProviderResolver: { $0 == "emby" ? emby : nil }
        )

        await vm.load()
        await vm.switchToSource(accountID: "emby")
        await waitUntil {
            vm.state.value?.item.mediaInfo?.audio?.profile == "Dolby Atmos"
        }

        XCTAssertEqual(vm.state.value?.item.id, "emby-movie")
        XCTAssertEqual(emby.supplementalProbeCount, 1)
        XCTAssertEqual(plex.supplementalProbeCount, 0)
        XCTAssertEqual(
            vm.sources.first { $0.accountID == "emby" }?.versions.first?.audioProfile,
            "Dolby Atmos"
        )
    }

    func testSwitchingBetweenShareAccountsRunsEachSourceProbe() async {
        let smbItem = MediaItem(
            id: "movie",
            title: "Movie",
            kind: .movie,
            sourceAccountID: "smb"
        )
        let webDAVItem = MediaItem(
            id: "movie",
            title: "Movie",
            kind: .movie,
            sourceAccountID: "webdav"
        )
        let smb = FakeMediaProvider(
            allItems: [smbItem],
            kind: .mediaShare,
            accountID: "smb"
        )
        let webDAV = FakeMediaProvider(
            allItems: [webDAVItem],
            kind: .mediaShare,
            accountID: "webdav"
        )
        smb.supplementalFactsByItem["movie"] = ProbedStreamFacts(
            audioCodec: "eac3",
            audioChannels: 6
        )
        webDAV.supplementalFactsByItem["movie"] = ProbedStreamFacts(
            audioCodec: "eac3",
            audioChannels: 6,
            audioIsAtmos: true
        )
        let vm = ItemDetailViewModel(
            provider: smb,
            itemID: "movie",
            sourceAccountID: "smb",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            initialSources: [
                MediaSourceRef(accountID: "smb", itemID: "movie"),
                MediaSourceRef(accountID: "webdav", itemID: "movie")
            ],
            alternateProviderResolver: { $0 == "webdav" ? webDAV : smb }
        )

        await vm.load()
        await waitUntil { smb.supplementalProbeCount == 1 }
        await vm.switchToSource(accountID: "webdav")
        await waitUntil {
            vm.state.value?.item.mediaInfo?.audio?.profile == "Dolby Atmos"
        }

        XCTAssertEqual(smb.supplementalProbeCount, 1)
        XCTAssertEqual(webDAV.supplementalProbeCount, 1)
    }

    func testEnrichesAlternateSourcesAndUnifiesWatchState() async {
        let primary = MediaItem(id: "p1", title: "Dune", kind: .movie, productionYear: 2021,
                                sourceAccountID: "plex",
                                versions: [MediaVersion(id: "pv", height: 1080)])
        let alt = MediaItem(id: "j1", title: "Dune", kind: .movie, productionYear: 2021,
                            resumePosition: 300,
                            sourceAccountID: "jelly",
                            versions: [MediaVersion(id: "jv", height: 2160)],
                            lastPlayedAt: Date(timeIntervalSince1970: 1000))
        let provider = FakeMediaProvider(allItems: [primary, alt])
        let sources = [
            MediaSourceRef(accountID: "plex", itemID: "p1"),
            MediaSourceRef(accountID: "jelly", itemID: "j1")
        ]
        let vm = ItemDetailViewModel(
            provider: provider, itemID: "p1", sourceAccountID: "plex",
            initialSources: sources,
            alternateProviderResolver: { _ in provider }
        )

        await vm.load()
        await waitUntil {
            vm.sources.first { $0.accountID == "jelly" }?.versions.map(\.id) == ["jv"]
        }

        XCTAssertEqual(vm.sources.count, 2)
        XCTAssertEqual(vm.sources.first { $0.accountID == "plex" }?.versions.map(\.id), ["pv"],
                       "Primary source seeded with the loaded detail's own versions")
        let jelly = vm.sources.first { $0.accountID == "jelly" }
        XCTAssertEqual(jelly?.versions.map(\.id), ["jv"], "Alternate server's versions fetched off the critical path")
        XCTAssertEqual(jelly?.resumePosition, 300)
        XCTAssertEqual(vm.state.value?.item.resumePosition, 300,
                       "Detail hero reflects unified (newest-wins) progress from the alternate server")
    }

    func testLoadDoesNotWaitForAlternateSourceEnrichment() async {
        let primary = MediaItem(id: "p1", title: "Dune", kind: .movie, productionYear: 2021,
                                sourceAccountID: "plex",
                                versions: [MediaVersion(id: "pv", height: 1080)])
        let alt = MediaItem(id: "j1", title: "Dune", kind: .movie, productionYear: 2021,
                            resumePosition: 300,
                            sourceAccountID: "jelly",
                            versions: [MediaVersion(id: "jv", height: 2160)],
                            lastPlayedAt: Date(timeIntervalSince1970: 1000))
        let primaryProvider = FakeMediaProvider(allItems: [primary])
        let alternateProvider = FakeMediaProvider(allItems: [alt])
        let gate = AsyncGate()
        alternateProvider.itemGate = ["j1": { await gate.wait() }]
        let vm = ItemDetailViewModel(
            provider: primaryProvider,
            itemID: "p1",
            sourceAccountID: "plex",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            initialSources: [
                MediaSourceRef(accountID: "plex", itemID: "p1"),
                MediaSourceRef(accountID: "jelly", itemID: "j1")
            ],
            alternateProviderResolver: { accountID in
                accountID == "jelly" ? alternateProvider : nil
            }
        )

        await vm.load()

        XCTAssertEqual(vm.sources.first { $0.accountID == "plex" }?.versions.map(\.id), ["pv"])
        XCTAssertEqual(
            vm.sources.first { $0.accountID == "jelly" }?.versions,
            [],
            "Alternate metadata should enrich off the critical path"
        )

        gate.open()
        await waitUntil {
            vm.sources.first { $0.accountID == "jelly" }?.versions.map(\.id) == ["jv"]
        }
        XCTAssertEqual(vm.state.value?.item.resumePosition, 300)
    }

    func testLateAlternateMetadataPreservesScopedPlaybackProgressAndOtherSources() async throws {
        let primary = MediaItem(
            id: "plex-movie", title: "Movie", kind: .movie, overview: "Fixture",
            runtime: 1_000, isPlayed: true, sourceAccountID: "plex",
            lastPlayedAt: Date(timeIntervalSince1970: 1_000)
        )
        let alternate = MediaItem(
            id: "share-movie", title: "Movie", kind: .movie, overview: "Fixture",
            runtime: 1_000, sourceAccountID: "share",
            versions: [MediaVersion(id: "fresh-file", height: 2160)]
        )
        let plex = FakeMediaProvider(allItems: [primary], kind: .plex)
        let share = FakeMediaProvider(allItems: [alternate], kind: .mediaShare)
        let gate = AsyncGate()
        share.itemGate = [alternate.id: { await gate.wait() }]
        let vm = ItemDetailViewModel(
            provider: plex, itemID: primary.id, sourceAccountID: "plex",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            initialSources: [
                MediaSourceRef(accountID: "plex", itemID: primary.id, kind: .movie),
                MediaSourceRef(accountID: "share", itemID: alternate.id, kind: .movie)
            ],
            alternateProviderResolver: { $0 == "share" ? share : plex }
        )
        defer { gate.open(); vm.suspendEnrichment() }
        await vm.load()
        await waitUntil { share.itemCallCount(for: alternate.id) > 0 }
        let priorPlex = try XCTUnwrap(vm.sources.first { $0.accountID == "plex" })
        vm.applyWatchedState(MediaItemMutation(
            itemIDs: [alternate.id], scopedItemIDs: ["share:\(alternate.id)"],
            resumePosition: 120, playedPercentage: 0.12
        ))
        XCTAssertEqual(vm.state.value?.item.resumePosition, 120)
        XCTAssertFalse(vm.state.value?.item.isPlayed ?? true)
        XCTAssertEqual(MediaItemMerger.playbackResumePosition(from: vm.sources), 120)

        gate.open()
        await waitUntil {
            vm.sources.first { $0.accountID == "share" }?.versions.first?.id == "fresh-file"
        }
        XCTAssertEqual(vm.sources.first { $0.accountID == "plex" }, priorPlex)
        XCTAssertEqual(vm.state.value?.item.resumePosition, 120)
        XCTAssertEqual(vm.sources.first { $0.accountID == "share" }?.resumePosition, 120)
        XCTAssertEqual(MediaItemMerger.playbackResumePosition(from: vm.sources), 120)
        XCTAssertEqual(vm.state.value?.item.sources, vm.sources)
    }

    func testSupplementalMetadataDoesNotCopyMergedProgressIntoAnUntargetedSource() async {
        let primary = MediaItem(
            id: "plex-movie", title: "Movie", kind: .movie, overview: "Fixture",
            mediaInfo: .init(container: "mkv", audio: .init(codec: "eac3", channels: 6)),
            sourceAccountID: "plex"
        )
        let alternate = MediaItem(
            id: "share-movie", title: "Movie", kind: .movie,
            overview: "Fixture", sourceAccountID: "share"
        )
        let plex = FakeMediaProvider(allItems: [primary], kind: .plex)
        let share = FakeMediaProvider(allItems: [alternate], kind: .mediaShare)
        let gate = AsyncGate()
        plex.supplementalFactsGate = { await gate.wait() }
        plex.supplementalFactsByItem[primary.id] = .init(
            audioCodec: "eac3", audioChannels: 6, audioIsAtmos: true
        )
        let vm = ItemDetailViewModel(
            provider: plex, itemID: primary.id, sourceAccountID: "plex",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            initialSources: [
                MediaSourceRef(accountID: "plex", itemID: primary.id, kind: .movie),
                MediaSourceRef(accountID: "share", itemID: alternate.id, kind: .movie)
            ],
            alternateProviderResolver: { $0 == "share" ? share : plex }
        )
        defer { gate.open(); vm.suspendEnrichment() }
        await vm.load()
        await waitUntil { plex.supplementalProbeCount == 1 }
        vm.applyWatchedState(MediaItemMutation(
            itemIDs: [alternate.id], scopedItemIDs: ["share:\(alternate.id)"],
            resumePosition: 120, playedPercentage: 0.12
        ))
        gate.open()
        await waitUntil { vm.state.value?.item.mediaInfo?.audio?.profile == "Dolby Atmos" }
        XCTAssertNil(vm.sources.first { $0.accountID == "plex" }?.resumePosition)
        XCTAssertEqual(vm.sources.first { $0.accountID == "share" }?.resumePosition, 120)
        XCTAssertEqual(vm.state.value?.item.resumePosition, 120)
        XCTAssertEqual(vm.sources.first { $0.accountID == "plex" }?.versions.first?.audioProfile, "Dolby Atmos")
    }

    func testSingleSourceItemHasNoSourcePicker() async {
        let movie = MediaItem(id: "m1", title: "Arrival", kind: .movie, productionYear: 2016,
                              sourceAccountID: "plex")
        let provider = FakeMediaProvider(allItems: [movie])
        let vm = ItemDetailViewModel(provider: provider, itemID: "m1", sourceAccountID: "plex",
                                     initialSources: [MediaSourceRef(accountID: "plex", itemID: "m1")])
        await vm.load()
        XCTAssertTrue(vm.sources.isEmpty, "A single-server title carries no sources (no server picker)")
    }

    func testSeedSourcesPrunesInactiveAccountFromPicker() async {
        // A merged card built while three servers were enabled, but "gone" has
        // since signed out / been excluded from the active profile (its resolver
        // returns nil). The picker must seed only the two reachable servers.
        let primary = MediaItem(id: "p1", title: "Dune", kind: .movie, productionYear: 2021, sourceAccountID: "plex")
        let provider = FakeMediaProvider(allItems: [primary])
        let vm = ItemDetailViewModel(
            provider: provider, itemID: "p1", sourceAccountID: "plex",
            initialSources: [
                MediaSourceRef(accountID: "plex", itemID: "p1"),
                MediaSourceRef(accountID: "jelly", itemID: "j1"),
                MediaSourceRef(accountID: "gone", itemID: "g1")
            ],
            alternateProviderResolver: { accountID in
                accountID == "jelly" ? provider : nil
            }
        )

        await vm.load()

        XCTAssertFalse(
            vm.sources.contains { $0.accountID == "gone" },
            "A source whose account is no longer active must be pruned from the picker"
        )
        XCTAssertTrue(vm.sources.contains { $0.accountID == "plex" }, "Active primary source retained")
        XCTAssertTrue(vm.sources.contains { $0.accountID == "jelly" }, "Other active source retained")
    }

    func testSeedSourcesDropsPickerWhenPruningLeavesOneServer() async {
        // Same card, but now only the primary survives pruning — the second server
        // is dead. That collapses to a single-server title: no picker.
        let primary = MediaItem(id: "p1", title: "Dune", kind: .movie, productionYear: 2021, sourceAccountID: "plex")
        let provider = FakeMediaProvider(allItems: [primary])
        let vm = ItemDetailViewModel(
            provider: provider, itemID: "p1", sourceAccountID: "plex",
            initialSources: [
                MediaSourceRef(accountID: "plex", itemID: "p1"),
                MediaSourceRef(accountID: "gone", itemID: "g1")
            ],
            alternateProviderResolver: { _ in nil }
        )

        await vm.load()

        XCTAssertTrue(
            vm.sources.isEmpty,
            "Pruning to a single reachable server yields no picker (single-server contract)"
        )
    }

    func testOriginSourceAccountIDDefaultsNilForHomeAndSearchFlows() {
        let provider = FakeMediaProvider(allItems: [])
        let vm = ItemDetailViewModel(provider: provider, itemID: "m1", sourceAccountID: "plex")
        XCTAssertNil(vm.originSourceAccountID,
                     "Home/Search details carry no origin, so the picker defaults to the smart best version")
        XCTAssertFalse(vm.isLibraryOriginPinned)
    }

    func testOriginSourceAccountIDIsThreadedForLibraryOpenedItems() {
        // Items opened from a library tile carry the library's owning account as
        // the origin, so the cross-server picker defaults to that server.
        let provider = FakeMediaProvider(allItems: [])
        let vm = ItemDetailViewModel(provider: provider, itemID: "m1",
                                     sourceAccountID: "jelly", originSourceAccountID: "jelly")
        XCTAssertEqual(vm.originSourceAccountID, "jelly")
        XCTAssertTrue(vm.isLibraryOriginPinned,
                      "Playback from a source-specific library must remain on that source")
    }

    // MARK: - Source stability after construction

    func testViewModelNeverRetargetsMergedPrimaryAfterConstruction() async {
        // DetailOpenEnvironment chooses the source before constructing this model.
        // Once constructed, even a better alternate must never reload the page.
        let remoteShow = MediaItem(id: "r-show", title: "Avatar", kind: .series, sourceAccountID: "remote")
        let localShow = MediaItem(id: "l-show", title: "Avatar", kind: .series, sourceAccountID: "local")
        let remote = FakeMediaProvider(allItems: [remoteShow])
        remote.localityOverride = .remote
        let local = FakeMediaProvider(allItems: [localShow])
        local.localityOverride = .local

        let vm = ItemDetailViewModel(
            provider: remote, itemID: "r-show", sourceAccountID: "remote",
            initialSources: [
                MediaSourceRef(accountID: "remote", itemID: "r-show"),
                MediaSourceRef(accountID: "local", itemID: "l-show")
            ],
            alternateProviderResolver: { accountID in
                accountID == "local" ? local : (accountID == "remote" ? remote : nil)
            }
        )

        await vm.load()

        XCTAssertEqual(vm.state.value?.item.id, "r-show")
        XCTAssertEqual(vm.state.value?.item.sourceAccountID, "remote")
    }

    func testLibraryOpenKeepsItsServerEvenWhenRemote() async {
        // A deliberate library-tile browse (originSourceAccountID set) must stay on
        // that library's server even if another copy is more local — the user
        // chose that library.
        let remoteShow = MediaItem(id: "r-show", title: "Avatar", kind: .series, sourceAccountID: "remote")
        let localShow = MediaItem(id: "l-show", title: "Avatar", kind: .series, sourceAccountID: "local")
        let remote = FakeMediaProvider(allItems: [remoteShow])
        remote.localityOverride = .remote
        let local = FakeMediaProvider(allItems: [localShow])
        local.localityOverride = .local

        let vm = ItemDetailViewModel(
            provider: remote, itemID: "r-show", sourceAccountID: "remote",
            originSourceAccountID: "remote",
            initialSources: [
                MediaSourceRef(accountID: "remote", itemID: "r-show"),
                MediaSourceRef(accountID: "local", itemID: "l-show")
            ],
            alternateProviderResolver: { accountID in
                accountID == "local" ? local : (accountID == "remote" ? remote : nil)
            }
        )

        await vm.load()

        XCTAssertEqual(vm.state.value?.item.id, "r-show",
                       "A library-tile open keeps its own server, locality notwithstanding")
    }

    func testLibraryOriginDoesNotRetargetAnAlreadyConstructedModel() async {
        let jellyfinMovie = MediaItem(
            id: "jellyfin-movie",
            title: "Movie",
            kind: .movie,
            sourceAccountID: "jellyfin"
        )
        let plexMovie = MediaItem(
            id: "plex-movie",
            title: "Movie",
            kind: .movie,
            sourceAccountID: "plex"
        )
        let jellyfin = FakeMediaProvider(allItems: [jellyfinMovie])
        let plex = FakeMediaProvider(allItems: [plexMovie])
        let vm = ItemDetailViewModel(
            provider: jellyfin,
            itemID: jellyfinMovie.id,
            initialItem: jellyfinMovie,
            sourceAccountID: "jellyfin",
            originSourceAccountID: "plex",
            initialSources: [
                MediaSourceRef(accountID: "jellyfin", itemID: jellyfinMovie.id),
                MediaSourceRef(accountID: "plex", itemID: plexMovie.id)
            ],
            alternateProviderResolver: { accountID in
                accountID == "plex" ? plex : jellyfin
            }
        )

        await vm.load()

        XCTAssertEqual(vm.state.value?.item.id, jellyfinMovie.id)
        XCTAssertEqual(vm.state.value?.item.sourceAccountID, "jellyfin")
        XCTAssertTrue(vm.isLibraryOriginPinned)
    }

    func testLibraryOriginWinsOverMoreLocalDetailSource() {
        let jellyfin = MediaSourceRef(
            accountID: "jellyfin",
            itemID: "jellyfin-movie",
            locality: .local
        )
        let plex = MediaSourceRef(
            accountID: "plex",
            itemID: "plex-movie",
            locality: .remote
        )

        let selected = preferredDetailSource(
            sourceOverride: nil,
            libraryOrigin: "plex",
            itemSourceAccountID: "plex",
            sources: [jellyfin, plex],
            serverChoices: [jellyfin, plex],
            capabilities: .detected()
        )

        XCTAssertEqual(
            selected?.accountID,
            "plex",
            "A source-specific library is authoritative even when another copy ranks as more local"
        )
    }

    func testHomeEpisodeEntryCanToggleWatchedRepeatedlyWithoutReopening() async throws {
        for kind: ProviderKind in [.plex, .jellyfin] {
            for hasResumeSeed in [false, true] {
                let account = kind.rawValue
                let series = MediaItem(id: "series", title: "Series", kind: .series)
                let season = MediaItem(id: "season", title: "Season 1", kind: .season, seasonNumber: 1)
                let tapped = MediaItem(
                    id: "episode-4", title: "Four", kind: .episode,
                    seasonNumber: 1, episodeNumber: 4, seriesID: series.id, seasonID: season.id,
                    sourceAccountID: account
                )
                let sibling = MediaItem(id: "episode-5", title: "Five", kind: .episode, episodeNumber: 5)
                let provider = FakeMediaProvider(allItems: [series, season, tapped, sibling], kind: kind)
                provider.childrenByParent = [series.id: [season], season.id: [tapped, sibling]]
                provider.continueWatchingItems = hasResumeSeed ? [tapped] : []
                let vm = ItemDetailViewModel(
                    provider: provider, itemID: series.id,
                    sourceAccountID: account,
                    onlineTrailerResolver: { _ in [] },
                    playableVideoIDResolver: { _ in nil },
                    trailerCache: TrailerResolutionCache()
                )
                defer { vm.suspendEnrichment() }
                await vm.load()
                await vm.loadEpisodes(for: season.id)
                for played in [true, false, true, false] {
                    vm.applyWatchedState(MediaItemMutation(
                        itemIDs: [tapped.id], scopedItemIDs: ["\(account):\(tapped.id)"],
                        played: played, resumePosition: 0
                    ))
                    let episodes = try XCTUnwrap(vm.episodes(for: season.id))
                    let hero = try XCTUnwrap(SeriesEpisodeEntry.resolvedOpeningEpisode(
                        initialEpisode: tapped, initialSeasonID: season.id,
                        resumeEpisode: vm.serverResumeEpisode, in: episodes
                    ))
                    XCTAssertEqual(hero.id, tapped.id)
                    XCTAssertEqual(hero.sourceAccountID, account)
                    XCTAssertEqual(hero.isPlayed, played, "\(kind), resume=\(hasResumeSeed)")
                    XCTAssertEqual(
                        MediaItemActionCatalog.actions(for: hero, supportsWatchState: true).first,
                        played ? .markUnwatched : .markWatched
                    )
                    XCTAssertEqual(episodes.map(\.id), [tapped.id, sibling.id])
                    XCTAssertFalse(episodes[1].isPlayed)
                }
            }
        }
    }

    func testShareSeasonRailFillsOnlyMissingEpisodePlotsAfterListingIsReady() async throws {
        let series = MediaItem(id: "series", title: "Series", kind: .series, overview: "Show plot", providerIDs: ["Tmdb": "42"])
        let season = MediaItem(id: "season", title: "Season", kind: .season, seasonNumber: 1)
        var episodes = (1...4).map { n in
            MediaItem(id: "file-\(n)", title: "Episode \(n)", kind: .episode,
                      seasonNumber: 1, episodeNumber: n, seriesID: series.id, seasonID: season.id)
        }
        episodes[1].overview = "Local plot"
        episodes[2].episodeNumberEnd = 4
        episodes[3].episodeOrdering = .dvd
        let provider = FakeMediaProvider(allItems: [series, season] + episodes, kind: .mediaShare)
        provider.childrenByParent = [series.id: [season], season.id: episodes]
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, metadataLanguage: "fr", sourceAccountID: "share",
            seasonOverviewLoader: { parent, number, missing, language in
                XCTAssertEqual(parent.id, series.id)
                XCTAssertEqual(number, 1)
                XCTAssertEqual(missing, [1])
                XCTAssertTrue(["fr", "en"].contains(language))
                return [1: .init(value: language == "fr" ? "Premier épisode" : "First episode", source: .tmdb),
                        2: .init(value: "Online plot", source: .tmdb)]
            }
        )
        defer { vm.suspendEnrichment() }
        await vm.load()
        await vm.loadEpisodes(for: season.id)
        XCTAssertNil(vm.episodes(for: season.id)?.first?.overview)
        let request = try XCTUnwrap(vm.seasonOverviewRequest(for: season.id))
        await vm.fillSeasonOverviews(request)
        let rail = try XCTUnwrap(vm.episodes(for: season.id))
        XCTAssertEqual(rail.map(\.id), episodes.map(\.id))
        XCTAssertEqual(rail.map(\.overview), ["Premier épisode", "Local plot", nil, nil])
        XCTAssertEqual(rail[0].metadataProvenance[.overview]?.source, .tmdb)
        XCTAssertEqual(EpisodeColumnPresentation(item: rail[0], spoilerSettings: .init()).visibleOverview, "Premier épisode")
        XCTAssertEqual(vm.state.value?.item.overview, "Show plot")

        vm.updateMetadataLanguage("en")
        vm.resumeEnrichmentIfNeeded()
        let retained = try XCTUnwrap(vm.episodes(for: season.id))
        XCTAssertEqual(retained.map(\.id), episodes.map(\.id))
        XCTAssertEqual(retained.map(\.overview), [nil, "Local plot", nil, nil])
        XCTAssertNil(retained[0].metadataProvenance[.overview])
        await vm.fillSeasonOverviews(request)
        XCTAssertNil(vm.episodes(for: season.id)?.first?.overview)
        let english = try XCTUnwrap(vm.seasonOverviewRequest(for: season.id))
        await vm.fillSeasonOverviews(english)
        XCTAssertEqual(vm.episodes(for: season.id)?.map(\.overview), ["First episode", "Local plot", nil, nil])
    }

    func testSeriesWatchMutationCascadesToLoadedEpisodes() async {
        let series = MediaItem(id: "series", title: "Series", kind: .series)
        let season = MediaItem(id: "season", title: "Season 1", kind: .season)
        let episodes = [
            MediaItem(id: "episode-1", title: "One", kind: .episode),
            MediaItem(id: "episode-2", title: "Two", kind: .episode)
        ]
        let provider = FakeMediaProvider(allItems: [series, season] + episodes)
        provider.childrenByParent = [
            series.id: [season],
            season.id: episodes
        ]
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: series.id,
            sourceAccountID: "jellyfin"
        )
        await vm.load()
        await vm.loadEpisodes(for: season.id)

        vm.applyWatchedState(
            MediaItemMutation(
                itemIDs: [series.id],
                scopedItemIDs: ["jellyfin:\(series.id)"],
                played: true
            )
        )

        XCTAssertTrue(vm.state.value?.item.isPlayed ?? false)
        XCTAssertTrue(vm.episodes(for: season.id)?.allSatisfy(\.isPlayed) ?? false)
    }

    func testSeasonWatchMutationUpdatesOnlyItsEpisodesAndPreservesOrder() async {
        let series = MediaItem(id: "series", title: "Series", kind: .series)
        let first = MediaItem(id: "s1", title: "Season 1", kind: .season)
        let second = MediaItem(id: "s2", title: "Season 2", kind: .season)
        let episodes = [
            MediaItem(id: "e1", title: "One", kind: .episode),
            MediaItem(id: "e2", title: "Two", kind: .episode)
        ]
        let provider = FakeMediaProvider(allItems: [series, first, second] + episodes)
        provider.childrenByParent = [
            series.id: [first, second],
            first.id: [MediaItem(id: "earlier", title: "Earlier", kind: .episode)],
            second.id: episodes
        ]
        let vm = ItemDetailViewModel(provider: provider, itemID: series.id, sourceAccountID: "a")
        await vm.load()
        await vm.loadEpisodes(for: first.id)
        await vm.loadEpisodes(for: second.id)
        for played in [true, false] {
            vm.applyWatchedState(MediaItemMutation(
                itemIDs: [second.id], scopedItemIDs: ["a:s2"],
                cascadesToSeasonEpisodes: true, played: played
            ))
            XCTAssertEqual(vm.episodes(for: second.id)?.map(\.id), ["e1", "e2"])
            XCTAssertEqual(vm.episodes(for: second.id)?.map(\.isPlayed), [played, played])
            XCTAssertEqual(vm.episodes(for: first.id)?.map(\.isPlayed), [false])
            XCTAssertEqual(vm.state.value?.children.map(\.id), ["s1", "s2"])
            XCTAssertEqual(vm.state.value?.children.map(\.isPlayed), [false, played])
            XCTAssertFalse(vm.state.value?.item.isPlayed ?? true)
        }
        vm.suspendEnrichment()
    }

    func testSeasonWatchEditSurvivesLateFetchAndLaterEpisodeEditWins() async {
        let series = MediaItem(id: "series", title: "Series", kind: .series)
        let season = MediaItem(id: "s2", title: "Season 2", kind: .season)
        let episode = MediaItem(id: "e1", title: "One", kind: .episode)
        let provider = FakeMediaProvider(allItems: [series, season, episode])
        provider.childrenByParent = [series.id: [season], season.id: [episode]]
        let vm = ItemDetailViewModel(provider: provider, itemID: series.id, sourceAccountID: "a")
        await vm.load()
        let gate = AsyncGate()
        provider.childrenGate = [season.id: { _ in await gate.wait() }]
        let loading = Task { await vm.loadEpisodes(for: season.id) }
        await waitUntil { provider.childrenCallCount[season.id] == 1 }
        vm.applyWatchedState(MediaItemMutation(
            itemIDs: [season.id], scopedItemIDs: ["a:s2"],
            cascadesToSeasonEpisodes: true, played: true
        ))
        gate.open()
        await loading.value
        XCTAssertEqual(vm.episodes(for: season.id)?.map(\.isPlayed), [true])

        vm.applyWatchedState(MediaItemMutation(itemIDs: ["e1"], scopedItemIDs: ["a:e1"], played: false))
        await vm.loadEpisodes(for: season.id, forceRefresh: true)
        XCTAssertEqual(vm.episodes(for: season.id)?.map(\.isPlayed), [false])
        vm.applyWatchedState(MediaItemMutation(
            itemIDs: [season.id], scopedItemIDs: ["a:s2"],
            cascadesToSeasonEpisodes: true, played: true
        ))
        vm.applyWatchedState(MediaItemMutation(
            itemIDs: [series.id], scopedItemIDs: ["a:series"], played: false
        ))
        await vm.loadEpisodes(for: season.id, forceRefresh: true)
        XCTAssertEqual(vm.episodes(for: season.id)?.map(\.isPlayed), [false])
        vm.suspendEnrichment()
    }

    func testSwitchToSourceIsNotOverriddenByInitialLocalityPreference() async {
        // After a user explicitly switches servers, a later load() must NOT re-apply
        // the automatic local-first preference and drag them back.
        let remoteShow = MediaItem(id: "r-show", title: "Avatar", kind: .series, sourceAccountID: "remote")
        let localShow = MediaItem(id: "l-show", title: "Avatar", kind: .series, sourceAccountID: "local")
        let remote = FakeMediaProvider(allItems: [remoteShow])
        remote.localityOverride = .remote
        let local = FakeMediaProvider(allItems: [localShow])
        local.localityOverride = .local

        let vm = ItemDetailViewModel(
            provider: local, itemID: "l-show", sourceAccountID: "local",
            initialSources: [
                MediaSourceRef(accountID: "local", itemID: "l-show"),
                MediaSourceRef(accountID: "remote", itemID: "r-show")
            ],
            alternateProviderResolver: { accountID in
                accountID == "local" ? local : (accountID == "remote" ? remote : nil)
            }
        )

        await vm.load()
        XCTAssertEqual(vm.state.value?.item.sourceAccountID, "local")

        await vm.switchToSource(accountID: "remote")
        XCTAssertEqual(vm.state.value?.item.sourceAccountID, "remote", "User switch takes effect")

        await vm.load()
        XCTAssertEqual(vm.state.value?.item.sourceAccountID, "remote",
                       "A subsequent load() must not re-apply the local-first preference over the user's pick")
    }

    func testDiscoveryPreservesServerLabelsForSeparateSignInsOnTheSameServer() async {
        for kind in [ProviderKind.plex, .jellyfin] {
            let primary = MediaItem(
                id: "movie", title: "Movie", kind: .movie, resumePosition: 30,
                sourceAccountID: "first", versions: [.init(id: "current-file")]
            )
            let alternate = MediaItem(
                id: "movie", title: "Movie", kind: .movie, resumePosition: 300,
                sourceAccountID: "second", versions: [.init(id: "other-file")]
            )
            let first = FakeMediaProvider(
                allItems: [primary], kind: kind, accountID: "shared-server",
                serverName: "Family library", userName: "Alice"
            )
            let second = FakeMediaProvider(
                allItems: [alternate], kind: kind, accountID: "shared-server",
                serverName: "Family library", userName: "Bob"
            )
            let discovered = [
                MediaSourceRef(
                    accountID: "first", itemID: "movie", kind: .movie, providerKind: kind,
                    serverName: "Family library", accountName: "Alice",
                    versions: [.init(id: "stale-file")], resumePosition: 5
                ),
                MediaSourceRef(
                    accountID: "second", itemID: "movie", kind: .movie, providerKind: kind,
                    serverName: "Family library", accountName: "Bob"
                )
            ]
            let vm = ItemDetailViewModel(
                provider: first, itemID: "movie", sourceAccountID: "first",
                onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
                trailerCache: TrailerResolutionCache(),
                alternateProviderResolver: { $0 == "second" ? second : nil },
                crossServerSourceResolver: { _ in .init(sources: discovered) }
            )
            defer { vm.suspendEnrichment() }
            await vm.load()
            await waitUntil { vm.sources.last?.versions.first?.id == "other-file" }

            let choices = DetailPlaybackSelection.serverChoices(from: vm.sources)
            XCTAssertEqual(choices.map(\.accountID), ["first", "second"])
            XCTAssertEqual(choices.map(\.itemID), ["movie", "movie"])
            XCTAssertEqual(choices.map(\.displayName), ["Family library", "Family library"])
            XCTAssertEqual(choices.map(\.providerKind), [kind, kind])
            XCTAssertEqual(choices.map(\.accountName), ["Alice", "Bob"])
            XCTAssertEqual(choices.first?.versions.map(\.id), ["current-file"])
            XCTAssertEqual(choices.map(\.resumePosition), [30, 300])
            XCTAssertEqual(vm.state.value?.item.sourceAccountID, "first")
            XCTAssertEqual(vm.currentSourceForDisplay?.displayName, "Family library")

            await vm.switchToSource(accountID: "second")
            XCTAssertEqual(vm.state.value?.item.sourceAccountID, "second")
            XCTAssertEqual(vm.currentSourceForDisplay?.accountName, "Bob")
        }
    }

    func testSeededSourceLabelsUseExactAccountsAndPreserveKnownDisplayNames() async {
        let primary = MediaItem(id: "movie", title: "Movie", kind: .movie, sourceAccountID: "first")
        let alternate = primary.taggingSource("second")
        let first = FakeMediaProvider(allItems: [primary], kind: .plex, serverName: "Plex library")
        let second = FakeMediaProvider(
            allItems: [alternate], kind: .jellyfin, serverName: "Jellyfin library", userName: "Bob"
        )
        let vm = ItemDetailViewModel(
            provider: first, itemID: "movie", sourceAccountID: "first",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            initialSources: [
                .init(accountID: "first", itemID: "movie", serverName: " \n", accountName: "\t"),
                .init(accountID: "second", itemID: "movie", serverName: "Known server label", accountName: "Known user"),
                .init(accountID: "disabled", itemID: "movie", serverName: "Disabled account")
            ],
            alternateProviderResolver: { $0 == "second" ? second : nil }
        )
        defer { vm.suspendEnrichment() }
        await vm.load()

        XCTAssertEqual(vm.sources.map(\.accountID), ["first", "second"])
        XCTAssertEqual(vm.sources.map(\.displayName), ["Plex library", "Known server label"])
        XCTAssertEqual(vm.sources.map(\.accountName), ["Alice", "Known user"])
        XCTAssertEqual(vm.sources.map(\.providerKind), [.plex, .jellyfin])
    }

    func testSnapshotSourceLabelsAreRepairedBeforeLiveDetailReturns() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("plozz-server-labels-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = DetailSnapshotCache(directory: directory)
        let primary = MediaItem(id: "movie", title: "Movie", kind: .movie, sourceAccountID: "first")
        let alternate = primary.taggingSource("second")
        await cache.store(
            .init(item: primary, children: [], seasonEpisodes: [:], sources: [
                .init(accountID: "first", itemID: "movie"),
                .init(accountID: "second", itemID: "movie")
            ]),
            for: "first|movie"
        )
        let first = FakeMediaProvider(
            allItems: [primary], kind: .plex, accountID: "shared-server", serverName: "Family library"
        )
        let second = FakeMediaProvider(
            allItems: [alternate], kind: .plex, accountID: "shared-server",
            serverName: "Family library", userName: "Bob"
        )
        let release = AsyncGate()
        first.itemGate = ["movie": { await release.wait() }]
        let vm = ItemDetailViewModel(
            provider: first, itemID: "movie", sourceAccountID: "first",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            alternateProviderResolver: { $0 == "second" ? second : nil },
            snapshotCache: cache
        )
        defer { release.open(); vm.suspendEnrichment() }
        let loading = Task { await vm.load() }
        await waitUntil { vm.sources.count == 2 }
        XCTAssertEqual(vm.sources.map(\.displayName), ["Family library", "Family library"])
        XCTAssertEqual(vm.sources.map(\.accountName), ["Alice", "Bob"])
        XCTAssertEqual(vm.sources.map(\.providerKind), [.plex, .plex])
        release.open()
        await loading.value
        XCTAssertEqual(vm.currentSourceForDisplay?.displayName, "Family library")
        XCTAssertEqual(vm.sources.map(\.accountID), ["first", "second"])
    }

    func testRediscoveryFillsMissingLabelsWithoutReplacingLiveSourceState() async {
        let primary = MediaItem(
            id: "movie", title: "Movie", kind: .movie, resumePosition: 90,
            sourceAccountID: "first", versions: [.init(id: "current-file")]
        )
        let alternate = primary.taggingSource("second")
        let first = FakeMediaProvider(allItems: [primary], serverName: "", userName: "")
        let second = FakeMediaProvider(allItems: [alternate], serverName: "", userName: "")
        let gate = AsyncGate()
        let discovered = [
            MediaSourceRef(accountID: "first", itemID: "movie"),
            MediaSourceRef(
                accountID: "first", itemID: "movie", serverName: "First server", accountName: "Alice",
                locality: .local, versions: [.init(id: "stale-file")], resumePosition: 1
            ),
            MediaSourceRef(accountID: "second", itemID: "movie", serverName: "Second server", accountName: "Bob")
        ]
        let vm = ItemDetailViewModel(
            provider: first, itemID: "movie", sourceAccountID: "first",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            initialSources: [
                .init(accountID: "first", itemID: "movie", locality: .local),
                .init(accountID: "second", itemID: "movie")
            ],
            alternateProviderResolver: { $0 == "second" ? second : nil },
            crossServerSourceResolver: { _ in
                await gate.wait()
                return .init(sources: discovered)
            }
        )
        defer { gate.open(); vm.suspendEnrichment() }
        await vm.load()
        gate.open()
        await waitUntil { vm.sources.first?.serverName == "First server" }
        XCTAssertEqual(vm.sources.map(\.displayName), ["First server", "Second server"])
        XCTAssertEqual(vm.sources.map(\.accountName), ["Alice", "Bob"])
        XCTAssertEqual(vm.sources.first?.versions.map(\.id), ["current-file"])
        XCTAssertEqual(vm.sources.first?.resumePosition, 90)
        XCTAssertEqual(vm.sources.first?.locality, .local)
        XCTAssertEqual(vm.state.value?.item.sourceAccountID, "first")
    }

    func testAsyncDiscoveryOnlyEnrichesPickerWithoutRetargetingMovie() async {
        let remoteMovie = MediaItem(
            id: "remote-movie",
            title: "Movie",
            kind: .movie,
            sourceAccountID: "remote"
        )
        let localMovie = MediaItem(
            id: "local-movie",
            title: "Movie",
            kind: .movie,
            sourceAccountID: "local"
        )
        let remote = FakeMediaProvider(allItems: [remoteMovie])
        remote.localityOverride = .remote
        let local = FakeMediaProvider(allItems: [localMovie])
        local.localityOverride = .local
        let discovered = [
            MediaSourceRef(
                accountID: "remote",
                itemID: "remote-movie",
                locality: .remote
            ),
            MediaSourceRef(
                accountID: "local",
                itemID: "local-movie",
                locality: .local
            )
        ]
        let vm = ItemDetailViewModel(
            provider: remote,
            itemID: "remote-movie",
            sourceAccountID: "remote",
            initialSources: [discovered[0]],
            alternateProviderResolver: { accountID in
                accountID == "local" ? local : (accountID == "remote" ? remote : nil)
            },
            crossServerSourceResolver: { _ in .init(sources: discovered) }
        )

        await vm.load()
        await waitUntil { vm.sources.count == 2 }

        XCTAssertEqual(vm.state.value?.item.id, "remote-movie")
        XCTAssertEqual(vm.state.value?.item.sourceAccountID, "remote")
    }

    func testLoadEpisodesFetchesAndCachesPerSeason() async {
        let provider = FakeMediaProvider(allItems: [series("show")])
        provider.childrenByParent = [
            "show": [season("s1", "Book One: Water")],
            "s1": [episode("e1", number: 1), episode("e2", number: 2)]
        ]
        let vm = ItemDetailViewModel(
            provider: provider, itemID: "show", prefetchesOpeningSeason: false
        )
        await vm.load()

        XCTAssertNil(vm.episodes(for: "s1"))

        await vm.loadEpisodes(for: "s1")
        XCTAssertEqual(vm.episodes(for: "s1")?.map(\.id), ["e1", "e2"])
        XCTAssertEqual(provider.childrenCallCount["s1"], 1)

        // Re-requesting a cached season does not hit the provider again.
        await vm.loadEpisodes(for: "s1")
        XCTAssertEqual(provider.childrenCallCount["s1"], 1)
    }

    func testConcurrentLoadEpisodesCoalescesAndAllCallersAwaitResult() async {
        let provider = FakeMediaProvider(allItems: [series("show")])
        provider.childrenByParent = [
            "show": [season("s1", "Book One: Water")],
            "s1": [episode("e1", number: 1)]
        ]
        let gate = AsyncGate()
        provider.childrenGate = ["s1": { _ in await gate.wait() }]
        let vm = ItemDetailViewModel(provider: provider, itemID: "show")
        await vm.load()

        let first = Task { @MainActor in
            await vm.loadEpisodes(for: "s1")
        }
        await waitUntil { provider.childrenCallCount["s1"] == 1 }

        let secondStarted = LockedFlag()
        let secondReturned = LockedFlag()
        let second = Task { @MainActor in
            secondStarted.set()
            await vm.loadEpisodes(for: "s1")
            secondReturned.set()
        }
        await waitUntil { secondStarted.value }

        XCTAssertFalse(secondReturned.value, "A foreground caller must await the prewarm already in flight")
        XCTAssertEqual(provider.childrenCallCount["s1"], 1)

        gate.open()
        await first.value
        await second.value

        XCTAssertTrue(secondReturned.value)
        XCTAssertEqual(vm.episodes(for: "s1")?.map(\.id), ["e1"])
        XCTAssertEqual(provider.childrenCallCount["s1"], 1)
    }

    func testReloadRestartsInFlightSeasonAndItsWaitersReceiveReplacement() async {
        let provider = FakeMediaProvider(allItems: [series("show")])
        provider.childrenByParent = ["show": [season("s1", "Book One: Water")]]
        provider.childrenResponsesByParent = [
            "s1": [
                [episode("stale", number: 1)],
                [episode("fresh", number: 1)]
            ]
        ]
        let staleRequestGate = AsyncGate()
        let freshRequestGate = AsyncGate()
        provider.childrenGate = ["s1": { callNumber in
            switch callNumber {
            case 1:
                await staleRequestGate.wait()
            case 2:
                await freshRequestGate.wait()
            default:
                break
            }
        }]
        let vm = ItemDetailViewModel(provider: provider, itemID: "show")
        await vm.load()

        let originalReturned = LockedFlag()
        let originalLoad = Task { @MainActor in
            await vm.loadEpisodes(for: "s1")
            originalReturned.set()
        }
        await waitUntil { provider.childrenCallCount["s1"] == 1 }

        let reload = Task { @MainActor in
            await vm.reload()
        }
        await waitUntil { provider.childrenCallCount["s1"] == 2 }

        XCTAssertFalse(originalReturned.value, "The invalidated caller must await the replacement")
        XCTAssertNil(vm.episodes(for: "s1"))

        freshRequestGate.open()
        await waitUntil {
            originalReturned.value
                && vm.episodes(for: "s1")?.map(\.id) == ["fresh"]
        }
        XCTAssertEqual(vm.episodes(for: "s1")?.map(\.id), ["fresh"])

        staleRequestGate.open()
        await originalLoad.value
        await reload.value
        await Task.yield()

        XCTAssertEqual(provider.childrenCallCount["s1"], 2)
        XCTAssertEqual(vm.episodes(for: "s1")?.map(\.id), ["fresh"])
    }

    func testSuspendPreventsReloadInvalidatedWaiterFromRestartingLater() async {
        let provider = FakeMediaProvider(allItems: [series("show")])
        provider.childrenByParent = ["show": [season("s1", "Book One: Water")]]
        provider.childrenResponsesByParent = [
            "s1": [
                [episode("stale", number: 1)],
                [episode("replacement", number: 1)]
            ]
        ]
        let staleRequestGate = AsyncGate()
        let replacementRequestGate = AsyncGate()
        provider.childrenGate = ["s1": { callNumber in
            switch callNumber {
            case 1:
                await staleRequestGate.wait()
            case 2:
                await replacementRequestGate.wait()
            default:
                break
            }
        }]
        let vm = ItemDetailViewModel(provider: provider, itemID: "show")
        await vm.load()

        let originalReturned = LockedFlag()
        let originalLoad = Task { @MainActor in
            await vm.loadEpisodes(for: "s1")
            originalReturned.set()
        }
        await waitUntil { provider.childrenCallCount["s1"] == 1 }

        let reload = Task { @MainActor in
            await vm.reload()
        }
        await waitUntil { provider.childrenCallCount["s1"] == 2 }

        vm.suspendEnrichment()
        await waitUntil { originalReturned.value }
        XCTAssertNil(vm.episodes(for: "s1"))

        replacementRequestGate.open()
        staleRequestGate.open()
        await originalLoad.value
        await reload.value
        for _ in 0..<100 {
            await Task.yield()
        }

        XCTAssertEqual(provider.childrenCallCount["s1"], 2)
        XCTAssertNil(vm.episodes(for: "s1"))
    }

    func testLoadEpisodesTagsChildrenWithSourceAccount() async {
        let provider = FakeMediaProvider(allItems: [series("show")])
        provider.childrenByParent = [
            "show": [season("s1", "Book One: Water")],
            "s1": [episode("e1", number: 1)]
        ]
        let vm = ItemDetailViewModel(provider: provider, itemID: "show", sourceAccountID: "acct-7")
        await vm.load()
        await vm.loadEpisodes(for: "s1")

        XCTAssertEqual(vm.episodes(for: "s1")?.first?.sourceAccountID, "acct-7")
    }

    func testLoadEpisodesCachesEmptyOnFailure() async {
        let provider = FakeMediaProvider(allItems: [series("show")])
        provider.childrenByParent = ["show": [season("s1", "Book One: Water")]]
        // "s1" intentionally absent from childrenByParent → resolves to [].
        let vm = ItemDetailViewModel(provider: provider, itemID: "show")
        await vm.load()

        await vm.loadEpisodes(for: "s1")
        XCTAssertEqual(vm.episodes(for: "s1"), [])
    }

    func testTrailerOffSkipsAllTrailerLookupsButKeepsOtherExtrasAndMetadata() async {
        let item = MediaItem(id: "m1", title: "Movie", kind: .movie)
        let trailer = MediaItem(id: "t1", title: "Trailer", kind: .video).markingAsTrailer()
        let provider = FakeMediaProvider(allItems: [item])
        provider.trailersByItem = [item.id: [trailer]]
        provider.extrasByItem = [item.id: [
            MediaExtra(item: trailer, kind: .trailer),
            MediaExtra(item: MediaItem(id: "interview", title: "Interview", kind: .video), kind: .interview)
        ]]
        let metadataCalled = LockedFlag()
        let cache = TrailerResolutionCache()
        let settings = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore(
            HeroBackgroundSettings(detailMode: .themeMusic, trailerSources: .off)
        ))
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id,
            detailMetadataResolver: { _ in metadataCalled.set(); return MetadataEnrichment() },
            onlineTrailerResolver: { _ in XCTFail("Disabled trailers must not query metadata"); return [] },
            playableVideoIDResolver: { _ in XCTFail("Disabled trailers must not resolve links"); return nil },
            trailerCache: cache, trailerSettings: settings
        )
        await vm.load()
        XCTAssertTrue(provider.trailerCallCount.isEmpty)
        XCTAssertFalse(vm.isTrailerLookupPending)
        XCTAssertTrue(vm.trailers.isEmpty)
        XCTAssertEqual(vm.extrasState.value?.map(\.item.id), ["interview"])
        XCTAssertFalse(vm.canPlayTrailer(trailer))
        XCTAssertTrue(metadataCalled.value, "Ordinary metadata enrichment remains independent.")
        XCTAssertTrue(settings.settings.themeMusicEnabled)
        XCTAssertNil(cache.outcome(for: item.id), "A disabled lookup is not a negative result.")
        settings.settings.trailerSources = .serverOnly
        await vm.refreshTrailerPolicy()
        XCTAssertEqual(vm.trailers.map(\.id), ["t1"])
        XCTAssertEqual(provider.trailerCallCount[item.id], 1)
        XCTAssertEqual(vm.extrasState.value?.count, 2)
    }

    func testServerOnlyRejectsServerAndCachedYouTubeWithoutSearching() async {
        for cached in [false, true] {
            let provider = FakeMediaProvider(allItems: [MediaItem(id: "m1", title: "Movie", kind: .movie)])
            let youtube = MediaItem.youTubeTrailer(videoID: "serverID", title: "Trailer")
            provider.trailersByItem = ["m1": [youtube]]
            let cache = TrailerResolutionCache()
            if cached { cache.record(.working("cachedID"), for: "m1") }
            let settings = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore(
                HeroBackgroundSettings(trailerSources: .serverOnly)
            ))
            let vm = ItemDetailViewModel(
                provider: provider, itemID: "m1",
                onlineTrailerResolver: { _ in XCTFail("Server only must not search"); return [] },
                playableVideoIDResolver: { _ in XCTFail("Server only must not resolve YouTube"); return nil },
                trailerCache: cache, trailerSettings: settings
            )
            await vm.load()
            XCTAssertTrue(vm.trailers.isEmpty)
            XCTAssertFalse(vm.isTrailerLookupPending)
            XCTAssertFalse(vm.canPlayTrailer(youtube))
            XCTAssertEqual(provider.trailerCallCount["m1"], 1)
            XCTAssertEqual(cache.outcome(for: "m1"), cached ? .working("cachedID") : nil)
        }
    }

    func testTrailerPolicyChangesFenceInFlightServerAndMetadataResponses() async {
        for blockMetadata in [false, true] {
            let started = AsyncGate()
            let release = AsyncGate()
            let item = MediaItem(id: "m1", title: "Movie", kind: .movie)
            let provider = FakeMediaProvider(allItems: [item])
            let settings = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore())
            let cache = TrailerResolutionCache()
            provider.trailersHandler = { _ in
                if !blockMetadata {
                    started.open()
                    await release.wait()
                    return [MediaItem(id: "local", title: "Trailer", kind: .video)]
                }
                return []
            }
            let vm = ItemDetailViewModel(
                provider: provider, itemID: item.id,
                onlineTrailerResolver: { _ in
                    XCTAssertTrue(blockMetadata)
                    started.open()
                    await release.wait()
                    return [MediaItem.youTubeTrailer(videoID: "youtubeID", title: "Trailer")]
                },
                playableVideoIDResolver: { $0.first }, trailerCache: cache, trailerSettings: settings
            )
            let loading = Task { await vm.load() }
            await started.wait()
            settings.settings.trailerSources = .off
            await vm.refreshTrailerPolicy()
            release.open()
            await loading.value
            XCTAssertTrue(vm.trailers.isEmpty)
            XCTAssertNil(cache.outcome(for: item.id))
            XCTAssertEqual(provider.trailerCallCount[item.id], 1)
        }
    }

    func testAllowedYouTubeRemainsPreparedWithoutAutoplayAndRespondsToPolicyChanges() async {
        let item = MediaItem(id: "m1", title: "Movie", kind: .movie)
        let provider = FakeMediaProvider(allItems: [item])
        let settings = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore(
            HeroBackgroundSettings(homeTrailerEnabled: false, detailMode: .themeMusic)
        ))
        let cache = TrailerResolutionCache()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id,
            onlineTrailerResolver: { _ in [MediaItem.youTubeTrailer(videoID: "youtubeID", title: "Trailer")] },
            playableVideoIDResolver: { $0.first }, trailerCache: cache, trailerSettings: settings
        )
        await vm.load()
        XCTAssertEqual(vm.trailers.first?.youTubeTrailerVideoID, "youtubeID")
        let staleAction = vm.trailers[0]
        settings.settings.trailerSources = .serverOnly
        XCTAssertTrue(vm.trailers.isEmpty, "Published buttons disappear before a refresh task runs.")
        XCTAssertFalse(vm.canPlayTrailer(staleAction))
        await vm.refreshTrailerPolicy()
        settings.settings.trailerSources = .serverAndYouTube
        await vm.refreshTrailerPolicy()
        XCTAssertEqual(vm.trailers.first?.youTubeTrailerVideoID, "youtubeID")
        XCTAssertTrue(settings.settings.themeMusicEnabled)
        XCTAssertFalse(settings.settings.homeTrailerPlaybackEnabled)
    }

    func testIdentifiedDiscoveryTrailerDoesNotWaitForArtworkAndAvailability() async {
        let seed = MediaItem(
            id: "external", title: "Movie", kind: .movie,
            providerIDs: ["Tmdb": "42"], locallyValidatedPlayableSource: false
        )
        let metadata = AsyncGate()
        let calls = LockedCounter()
        let vm = ItemDetailViewModel(
            provider: nil, itemID: seed.id, initialItem: seed, isDiscoveryItem: true,
            externalMetadataResolver: { _, region in
                await metadata.wait()
                return .init(enrichment: .init(), availability: .init(regionCode: region))
            },
            onlineTrailerResolver: { item in
                XCTAssertEqual(item.providerID(.tmdb), "42")
                _ = calls.increment()
                return [.youTubeTrailer(videoID: "n9xhJrPXop4", title: item.title)]
            },
            trailerCache: TrailerResolutionCache()
        )
        await vm.refreshTrailerPolicy()
        XCTAssertEqual(calls.value, 0)
        let load = Task { await vm.loadIfNeeded() }
        await waitUntil { vm.trailers.first?.youTubeTrailerVideoID == "n9xhJrPXop4" }
        XCTAssertFalse(vm.artworkSourceIsReady)
        metadata.open()
        await load.value
        XCTAssertEqual(calls.value, 1)
    }

    func testDiscoveryUsesSeerrTrailerDespiteUnchangedStatusAndCachedMetadataMiss() async {
        let item = MediaItem(id: "seer:movie:438631", title: "Dune", kind: .movie,
                             availability: .unknown, hasRequestDownloadActivity: false)
        let cache = TrailerResolutionCache()
        cache.record(.none, for: item.id)
        let metadata = AsyncGate()
        let settings = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore(
            HeroBackgroundSettings(trailerSources: .serverAndYouTube)
        ))
        let vm = ItemDetailViewModel(
            provider: nil, itemID: item.id, initialItem: item, isDiscoveryItem: true,
            discoveryStatusRefresh: { _ in .init(status: .unknown, youTubeTrailerVideoID: "n9xhJrPXop4") },
            externalMetadataResolver: { _, region in
                await metadata.wait()
                return ExternalTitleMetadata(
                    enrichment: MetadataEnrichment(), availability: ExternalTitleAvailability(regionCode: region)
                )
            },
            onlineTrailerResolver: { _ in XCTFail("Cached miss should avoid a second lookup"); return [] },
            trailerCache: cache, trailerSettings: settings
        )
        let load = Task { await vm.load() }
        await waitUntil { vm.trailers.first?.youTubeTrailerVideoID == "n9xhJrPXop4" }
        metadata.open()
        await load.value
        XCTAssertEqual(vm.trailers.first?.youTubeTrailerWatchURL?.absoluteString, "https://www.youtube.com/watch?v=n9xhJrPXop4")
        for policy in [TrailerSourcePolicy.off, .serverOnly] {
            settings.settings.trailerSources = policy
            await vm.refreshTrailerPolicy()
            XCTAssertTrue(vm.trailers.isEmpty)
        }
        settings.settings.trailerSources = .serverAndYouTube
        await vm.refreshTrailerPolicy()
        XCTAssertEqual(vm.trailers.first?.youTubeTrailerVideoID, "n9xhJrPXop4")
    }

    func testDiscoveryTrailerPolicyOverridesCacheWithoutDisablingOrdinaryMetadata() async {
        for policy in [TrailerSourcePolicy.off, .serverOnly] {
            let item = MediaItem(id: "discovery", title: "Discovery", kind: .movie)
            let cache = TrailerResolutionCache()
            cache.record(.working("cachedID"), for: item.id)
            let metadataCalled = LockedFlag()
            let settings = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore(
                HeroBackgroundSettings(trailerSources: policy)
            ))
            let vm = ItemDetailViewModel(
                provider: nil, itemID: item.id, initialItem: item, isDiscoveryItem: true,
                externalMetadataResolver: { _, region in
                    metadataCalled.set()
                    return ExternalTitleMetadata(
                        enrichment: MetadataEnrichment(), availability: ExternalTitleAvailability(regionCode: region)
                    )
                },
                onlineTrailerResolver: { _ in XCTFail("Discovery cannot use a disallowed source"); return [] },
                playableVideoIDResolver: { _ in XCTFail("Discovery cannot resolve YouTube"); return nil },
                trailerCache: cache, trailerSettings: settings
            )
            await vm.load()
            XCTAssertTrue(vm.trailers.isEmpty)
            XCTAssertTrue(metadataCalled.value)
            XCTAssertEqual(cache.outcome(for: item.id), .working("cachedID"))
            settings.settings.trailerSources = .serverAndYouTube
            await vm.refreshTrailerPolicy()
            XCTAssertEqual(vm.trailers.first?.youTubeTrailerVideoID, "cachedID")
        }
    }

    func testCancelledTrailerPreferenceRefreshCanResumeOnReturn() async {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie)
        let provider = FakeMediaProvider(allItems: [item])
        let settings = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore(
            HeroBackgroundSettings(trailerSources: .off)
        ))
        let release = AsyncGate()
        let started = expectation(description: "Trailer lookup started")
        provider.trailersHandler = { _ in
            started.fulfill()
            await release.wait()
            return [MediaItem(id: "local", title: "Trailer", kind: .video)]
        }
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id,
            onlineTrailerResolver: { _ in [] }, trailerCache: TrailerResolutionCache(),
            trailerSettings: settings
        )
        await vm.load()
        settings.settings.trailerSources = .serverOnly
        let refresh = Task { await vm.refreshTrailerPolicy() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(vm.isTrailerLookupPending)
        refresh.cancel()
        release.open()
        await refresh.value
        XCTAssertTrue(vm.trailers.isEmpty)
        XCTAssertFalse(vm.isTrailerLookupPending)
        provider.trailersHandler = nil
        provider.trailersByItem = [item.id: [MediaItem(id: "local", title: "Trailer", kind: .video)]]
        await vm.refreshTrailerPolicy()
        XCTAssertEqual(vm.trailers.first?.id, "local")
        XCTAssertFalse(vm.isTrailerLookupPending)
        XCTAssertEqual(provider.trailerCallCount[item.id], 2)
    }

    func testServerOnlyPreparesCrossServerLocalTrailerWithItsPlaybackOwner() async {
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie)
        let provider = FakeMediaProvider(allItems: [movie])
        provider.trailersByItem = [movie.id: [MediaItem.youTubeTrailer(videoID: "youtubeID", title: "Trailer")]]
        let alternate = FakeMediaProvider(allItems: [movie])
        alternate.trailersByItem = ["alternate-movie": [MediaItem(id: "local", title: "Trailer", kind: .video)]]
        let settings = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore(
            HeroBackgroundSettings(trailerSources: .serverOnly)
        ))
        let vm = ItemDetailViewModel(
            provider: provider, itemID: movie.id, sourceAccountID: "primary",
            onlineTrailerResolver: { _ in XCTFail("Server only must not search"); return [] },
            trailerCache: TrailerResolutionCache(), trailerSettings: settings,
            initialSources: [MediaSourceRef(accountID: "alternate", itemID: "alternate-movie", kind: .movie)],
            alternateProviderResolver: { $0 == "alternate" ? alternate : nil }
        )
        await vm.load()
        XCTAssertEqual(vm.trailers.first?.id, "local")
        XCTAssertEqual(vm.trailers.first?.sourceAccountID, "alternate")
        XCTAssertEqual(alternate.trailerCallCount["alternate-movie"], 1)
    }

    func testLoadFetchesTrailersTaggedWithSource() async {
        let provider = FakeMediaProvider(allItems: [MediaItem(id: "m1", title: "Dune", kind: .movie)])
        provider.trailersByItem = ["m1": [MediaItem(id: "t1", title: "Trailer", kind: .video)]]
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "m1",
            sourceAccountID: "acct-9",
            onlineTrailerResolver: { _ in [MediaItem.youTubeTrailer(videoID: "yt1", title: "online")] },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()

        // Local trailer is preferred over the online fallback, and stays tagged.
        XCTAssertEqual(vm.trailers.map(\.id), ["t1"])
        XCTAssertEqual(vm.trailers.first?.sourceAccountID, "acct-9")
        XCTAssertFalse(vm.trailers.first?.isYouTubeTrailer ?? true)
        vm.applyWatchedState(.init(
            itemIDs: ["t1"], scopedItemIDs: ["acct-9:t1"], resumePosition: 15
        ))
        XCTAssertEqual(vm.trailers.first?.resumePosition, 15)
        XCTAssertNil(vm.state.value?.item.resumePosition)
    }

    func testSeriesExtrasAggregateShowAndSeasonsWithoutCrawlingEpisodes() async {
        let show = series("show")
        let firstSeason = season("s1", "Season 1")
        let secondSeason = season("s2", "Season 2")
        let provider = FakeMediaProvider(allItems: [show, firstSeason, secondSeason])
        provider.childrenByParent = ["show": [firstSeason, secondSeason]]
        provider.extrasByItem = [
            "show": [
                MediaExtra(
                    item: MediaItem(id: "show-extra", title: "Retrospective", kind: .video),
                    kind: .interview
                )
            ],
            "s1": [
                MediaExtra(
                    item: MediaItem(id: "season-extra", title: "Gag Reel", kind: .video),
                    kind: .behindTheScenes
                )
            ]
        ]
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "show",
            sourceAccountID: "acct-9",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache(),
            prefetchesOpeningSeason: false
        )

        await vm.load()
        XCTAssertTrue(vm.extrasDeferred)
        XCTAssertEqual(vm.extrasState, .idle)

        await vm.retryExtras()

        let extras = try? XCTUnwrap(vm.extrasState.value)
        XCTAssertEqual(extras?.map(\.item.id), ["season-extra", "show-extra"])
        XCTAssertEqual(extras?.map(\.item.sourceAccountID), ["acct-9", "acct-9"])
        XCTAssertEqual(extras?.first(where: { $0.item.id == "show-extra" })?.owner?.kind, .series)
        XCTAssertEqual(extras?.first(where: { $0.item.id == "season-extra" })?.owner?.kind, .season)
        XCTAssertNil(provider.childrenCallCount["s1"])
        XCTAssertNil(provider.childrenCallCount["s2"])
    }

    func testSeriesExtrasKeepPartialResultsWhenOneOwnerFails() async {
        let show = series("show")
        let firstSeason = season("s1", "Season 1")
        let provider = FakeMediaProvider(allItems: [show, firstSeason])
        provider.childrenByParent = ["show": [firstSeason]]
        provider.extrasByItem = [
            "s1": [
                MediaExtra(
                    item: MediaItem(id: "season-extra", title: "Making Of", kind: .video),
                    kind: .featurette
                )
            ]
        ]
        provider.extrasErrorsByItem = ["show": .serverUnreachable]
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "show",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()
        XCTAssertTrue(vm.extrasDeferred)
        vm.setActiveSeason("s1")
        await vm.loadEpisodes(for: "s1")
        await vm.waitForDeferredExtras()

        XCTAssertEqual(vm.extrasState.value?.map(\.item.id), ["season-extra"])
    }

    func testRetryExtrasRecoversAfterFailure() async {
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie)
        let provider = FakeMediaProvider(allItems: [movie])
        provider.extrasErrorsByItem = ["movie": .serverUnreachable]
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "movie",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()
        guard case .failed(.serverUnreachable) = vm.extrasState else {
            return XCTFail("Expected an extras failure")
        }

        provider.extrasErrorsByItem = nil
        provider.extrasByItem = [
            "movie": [
                MediaExtra(
                    item: MediaItem(id: "extra", title: "Deleted Scene", kind: .video),
                    kind: .deletedScene
                )
            ]
        ]
        await vm.retryExtras()

        XCTAssertEqual(vm.extrasState.value?.map(\.item.id), ["extra"])
        XCTAssertEqual(provider.extrasCallCount["movie"], 2)
    }

    func testWatchedStateMutationUpdatesLoadedExtraInPlace() async {
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie)
        let provider = FakeMediaProvider(allItems: [movie])
        provider.extrasByItem = [
            "movie": [
                MediaExtra(
                    item: MediaItem(id: "extra", title: "Featurette", kind: .video),
                    kind: .featurette
                )
            ]
        ]
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "movie",
            sourceAccountID: "plex",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )
        await vm.load()

        vm.applyWatchedState(
            MediaItemMutation(
                itemIDs: ["extra"],
                scopedItemIDs: ["plex:extra"],
                resumePosition: 42,
                playedPercentage: 0.25
            )
        )

        XCTAssertEqual(vm.extrasState.value?.first?.item.resumePosition, 42)
        XCTAssertEqual(vm.extrasState.value?.first?.item.playedPercentage, 0.25)
    }

    func testSeriesTrailerLookupStartsOnOpenAndCancelsWhileSeasonsAndResumeArePending() async {
        let show = series("show")
        let provider = FakeMediaProvider(allItems: [show], kind: .plex)
        let listing = AsyncGate()
        provider.childrenGate = [show.id: { _ in await listing.wait() }]
        provider.continueWatchingGate = { await listing.wait() }
        let started = expectation(description: "Trailer lookup overlaps seasons and resume")
        let release = AsyncGate()
        let cache = TrailerResolutionCache()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: show.id, initialItem: show,
            onlineTrailerResolver: { item in
                started.fulfill()
                await release.wait()
                return [.youTubeTrailer(videoID: "n9xhJrPXop4", title: item.title)]
            },
            trailerCache: cache
        )

        await vm.refreshTrailerPolicy()
        XCTAssertTrue(provider.trailerCallCount.isEmpty)
        let load = Task { await vm.loadIfNeeded() }
        await fulfillment(of: [started], timeout: 1)
        XCTAssertEqual(vm.state.value?.childrenLoaded, false)
        XCTAssertTrue(vm.isResolvingServerResume)
        load.cancel()
        release.open()
        listing.open()
        await load.value
        XCTAssertTrue(vm.trailers.isEmpty)
        XCTAssertNil(cache.outcome(for: show.id))
        XCTAssertEqual(provider.trailerCallCount[show.id], 1)
    }

    func testFallsBackToOnlineTrailerWhenNoLocal() async {
        let provider = FakeMediaProvider(allItems: [MediaItem(id: "m1", title: "Dune", kind: .movie)])
        // No local trailers configured → online fallback is used.
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "m1",
            sourceAccountID: "acct-9",
            onlineTrailerResolver: { item in
                [MediaItem.youTubeTrailer(videoID: "yt1", title: "\(item.title) — Trailer")]
            },
            playableVideoIDResolver: { $0.first },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()

        XCTAssertEqual(vm.trailers.map(\.youTubeTrailerVideoID), ["yt1"])
        // Online trailers are not tagged to an account — they route to YouTube.
        XCTAssertNil(vm.trailers.first?.sourceAccountID)
    }

    func testServerYouTubeTrailerIsStampedWithParentTitleAndYear() async {
        let provider = FakeMediaProvider(
            allItems: [MediaItem(id: "m1", title: "Mary Poppins Returns", kind: .movie, productionYear: 2018)]
        )
        // A server RemoteTrailers entry: a YouTube trailer with a generic name and
        // no parent title/year of its own — and which verifies as playable.
        provider.trailersByItem = ["m1": [
            MediaItem.youTubeTrailer(videoID: "serverID", title: "Trailer")
        ]]
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "m1",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { $0.first },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()

        // Stamped so a later replacement search has a clean title and year.
        XCTAssertEqual(vm.trailers.first?.youTubeTrailerVideoID, "serverID")
        XCTAssertEqual(vm.trailers.first?.parentTitle, "Mary Poppins Returns")
        XCTAssertEqual(vm.trailers.first?.productionYear, 2018)
        let subject = vm.trailers.first?.alternativeTrailerSearchSubject
        XCTAssertEqual(subject?.title, "Mary Poppins Returns")
        XCTAssertEqual(subject?.productionYear, 2018)
    }

    func testDeadServerTrailerFallsBackToVerifiedSearchResult() async {
        let provider = FakeMediaProvider(
            allItems: [MediaItem(id: "m1", title: "Mary Poppins Returns", kind: .movie, productionYear: 2018)]
        )
        // Server points at a now-private video that fails verification.
        provider.trailersByItem = ["m1": [
            MediaItem.youTubeTrailer(videoID: "deadID", title: "Trailer")
        ]]
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "m1",
            onlineTrailerResolver: { _ in
                [MediaItem.youTubeTrailer(videoID: "freshID", title: "Mary Poppins Returns — Trailer")]
            },
            // Dead server id doesn't verify; the searched replacement does.
            playableVideoIDResolver: { ids in ids.contains("deadID") ? nil : ids.first },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()

        XCTAssertEqual(vm.trailers.map(\.youTubeTrailerVideoID), ["freshID"])
    }

    func testNoButtonWhenNothingVerifies() async {
        let provider = FakeMediaProvider(
            allItems: [MediaItem(id: "m1", title: "Mary Poppins Returns", kind: .movie, productionYear: 2018)]
        )
        provider.trailersByItem = ["m1": [
            MediaItem.youTubeTrailer(videoID: "deadID", title: "Trailer")
        ]]
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "m1",
            // A replacement is found but it also fails to verify → no button.
            onlineTrailerResolver: { _ in
                [MediaItem.youTubeTrailer(videoID: "alsoDead", title: "Mary Poppins Returns — Trailer")]
            },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()

        XCTAssertTrue(vm.trailers.isEmpty)
    }

    func testLocalTrailerSkipsVerificationAndSearch() async {
        let provider = FakeMediaProvider(allItems: [MediaItem(id: "m1", title: "Dune", kind: .movie)])
        provider.trailersByItem = ["m1": [MediaItem(id: "t1", title: "Trailer", kind: .video)]]
        let searchCalled = LockedFlag()
        let verifyCalled = LockedFlag()
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "m1",
            onlineTrailerResolver: { _ in searchCalled.set(); return [] },
            playableVideoIDResolver: { _ in verifyCalled.set(); return nil },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()

        XCTAssertEqual(vm.trailers.map(\.id), ["t1"])
        XCTAssertFalse(searchCalled.value, "Local trailer should not trigger an online search")
        XCTAssertFalse(verifyCalled.value, "Local trailer should not be verification-extracted")
    }

    func testLoadLeavesTrailersEmptyWhenNoLocalOrOnline() async {
        let item = MediaItem(id: "m1", title: "Dune", kind: .movie)
        let provider = FakeMediaProvider(allItems: [item])
        let started = expectation(description: "Online fallback started")
        let release = AsyncGate()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id, initialItem: item,
            onlineTrailerResolver: { _ in
                started.fulfill()
                await release.wait()
                return []
            },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        XCTAssertTrue(vm.isTrailerLookupPending)
        let load = Task { await vm.load() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(vm.isTrailerLookupPending)
        XCTAssertTrue(vm.trailers.isEmpty)
        release.open()
        await load.value

        XCTAssertFalse(vm.isTrailerLookupPending)
        XCTAssertTrue(vm.trailers.isEmpty)
    }

    // MARK: - Fast button: optimistic surfacing + caching

    func testServerTrailerShowsButtonOptimisticallyBeforeVerification() async {
        let provider = FakeMediaProvider(allItems: [MediaItem(id: "m1", title: "Dune", kind: .movie)])
        provider.trailersByItem = ["m1": [MediaItem.youTubeTrailer(videoID: "serverID", title: "Trailer")]]
        let gate = AsyncGate()
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "m1",
            // Verification blocks until released — modelling a slow network so the
            // button must appear before it finishes.
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { ids in await gate.wait(); return ids.first },
            trailerCache: TrailerResolutionCache()
        )

        let loadTask = Task { await vm.load() }
        // The button appears optimistically from the server id while the gated
        // verification is still suspended.
        await waitUntil { !vm.trailers.isEmpty }
        XCTAssertEqual(vm.trailers.first?.youTubeTrailerVideoID, "serverID")

        gate.open()
        await loadTask.value
        // The verified id (here the same) remains after the pass completes.
        XCTAssertEqual(vm.trailers.first?.youTubeTrailerVideoID, "serverID")
    }

    func testCachedWorkingOutcomeShowsButtonWithoutReResolving() async {
        let provider = FakeMediaProvider(allItems: [MediaItem(id: "m1", title: "Dune", kind: .movie)])
        provider.trailersByItem = ["m1": [MediaItem.youTubeTrailer(videoID: "serverID", title: "Trailer")]]
        let cache = TrailerResolutionCache()
        cache.record(.working("cachedID"), for: "m1")
        let searchCalled = LockedFlag()
        let verifyCalled = LockedFlag()
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "m1",
            onlineTrailerResolver: { _ in searchCalled.set(); return [] },
            playableVideoIDResolver: { _ in verifyCalled.set(); return nil },
            trailerCache: cache
        )

        await vm.load()

        XCTAssertEqual(vm.trailers.first?.youTubeTrailerVideoID, "cachedID")
        XCTAssertFalse(verifyCalled.value, "A cached outcome should not re-verify")
        XCTAssertFalse(searchCalled.value, "A cached outcome should not re-search")
    }

    func testCachedNoneHidesButtonWithoutWork() async {
        let provider = FakeMediaProvider(allItems: [MediaItem(id: "m1", title: "Dune", kind: .movie)])
        provider.trailersByItem = ["m1": [MediaItem.youTubeTrailer(videoID: "serverID", title: "Trailer")]]
        let cache = TrailerResolutionCache()
        cache.record(.none, for: "m1")
        let verifyCalled = LockedFlag()
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "m1",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in verifyCalled.set(); return nil },
            trailerCache: cache
        )

        await vm.load()

        XCTAssertTrue(vm.trailers.isEmpty)
        XCTAssertFalse(vm.isTrailerLookupPending)
        XCTAssertFalse(verifyCalled.value, "A cached 'none' should not re-verify")
    }

    func testVerifiedOutcomeIsCachedForNextVisit() async {
        let provider = FakeMediaProvider(allItems: [MediaItem(id: "m1", title: "Dune", kind: .movie)])
        provider.trailersByItem = ["m1": [MediaItem.youTubeTrailer(videoID: "serverID", title: "Trailer")]]
        let cache = TrailerResolutionCache()
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "m1",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { $0.first },
            trailerCache: cache
        )

        await vm.load()

        XCTAssertEqual(cache.outcome(for: "m1"), .working("serverID"))
    }

    func testNoPlayableTrailerIsCachedAsNone() async {
        let provider = FakeMediaProvider(allItems: [MediaItem(id: "m1", title: "Dune", kind: .movie)])
        provider.trailersByItem = ["m1": [MediaItem.youTubeTrailer(videoID: "deadID", title: "Trailer")]]
        let cache = TrailerResolutionCache()
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "m1",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: cache
        )

        await vm.load()

        // NB: `.none` here must be the Outcome case, not Optional.none. Written as
        // a bare `.none`, Swift binds it to `Optional<Outcome>.none` (nil) and the
        // test silently checks the opposite of its intent. `.some(.none)` pins it to
        // a cached `Outcome.none`, which is the documented behavior: a verified
        // "no playable trailer" is memoized so a revisit hides the button instantly.
        XCTAssertEqual(cache.outcome(for: "m1"), .some(.none))
        XCTAssertTrue(vm.trailers.isEmpty)
    }

    /// BUG B reproducer: on a return visit the snapshot restore briefly
    /// populated the multi-source picker (primary + sibling), then the live
    /// `seedSources` clobbered it back to a single entry because
    /// `initialSources.count <= 1`. After the fix `seedSources` must NOT
    /// downgrade a richer set already on the model; it should re-stamp the
    /// primary entry and leave the sibling alone.
    func testSeedSourcesDoesNotClobberSnapshotRestoredSiblings() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("plozz-bugb-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let cache = DetailSnapshotCache(directory: tempDir)

        let primary = MediaItem(id: "p1", title: "Dune", kind: .movie, productionYear: 2021,
                                providerIDs: ["Tmdb": "438631"],
                                sourceAccountID: "jelly")
        let siblingRef = MediaSourceRef(accountID: "jelly", itemID: "p2",
                                        providerKind: .jellyfin,
                                        versions: [MediaVersion(id: "synth:p2", height: 2160,
                                                                sourceItemID: "p2",
                                                                sourceAccountID: "jelly")])
        let primaryRef = MediaSourceRef(accountID: "jelly", itemID: "p1",
                                        providerKind: .jellyfin,
                                        versions: [MediaVersion(id: "synth:p1", height: 720,
                                                                sourceItemID: "p1",
                                                                sourceAccountID: "jelly")])
        let snapshot = DetailSnapshotCache.Snapshot(
            item: primary, children: [], seasonEpisodes: [:],
            sources: [primaryRef, siblingRef]
        )
        await cache.store(snapshot, for: "jelly|p1")

        let provider = FakeMediaProvider(allItems: [primary])
        let vm = ItemDetailViewModel(
            provider: provider, itemID: "p1", sourceAccountID: "jelly",
            initialSources: [primaryRef], // only one — same as a typical revisit
            snapshotCache: cache
        )
        await vm.load()
        // Allow the snapshot restore task to land if it hasn't already.
        await waitUntil { vm.sources.count == 2 }

        XCTAssertEqual(vm.sources.count, 2,
                       "Snapshot-restored siblings must NOT be clobbered by seedSources")
        XCTAssertEqual(Set(vm.sources.map(\.itemID)), ["p1", "p2"])
    }

    func testUnchangedDiscoveryKeepsSnapshotRestoredMovieSourceStable() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("plozz-atmos-source-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let cache = DetailSnapshotCache(directory: tempDir)
        let remoteMovie = MediaItem(
            id: "remote-movie",
            title: "Movie",
            kind: .movie,
            sourceAccountID: "remote"
        )
        let localMovie = MediaItem(
            id: "local-movie",
            title: "Movie",
            kind: .movie,
            sourceAccountID: "local"
        )
        let restoredSources = [
            MediaSourceRef(
                accountID: "remote",
                itemID: "remote-movie",
                locality: .remote
            ),
            MediaSourceRef(
                accountID: "local",
                itemID: "local-movie",
                locality: .local
            )
        ]
        await cache.store(
            DetailSnapshotCache.Snapshot(
                item: remoteMovie,
                children: [],
                seasonEpisodes: [:],
                sources: restoredSources
            ),
            for: "remote|remote-movie"
        )
        let remote = FakeMediaProvider(allItems: [remoteMovie])
        remote.localityOverride = .remote
        let local = FakeMediaProvider(allItems: [localMovie])
        local.localityOverride = .local
        let discoveryGate = AsyncGate()
        let vm = ItemDetailViewModel(
            provider: remote,
            itemID: "remote-movie",
            sourceAccountID: "remote",
            initialSources: [restoredSources[0]],
            alternateProviderResolver: { accountID in
                accountID == "local" ? local : (accountID == "remote" ? remote : nil)
            },
            crossServerSourceResolver: { _ in
                await discoveryGate.wait()
                return .init(sources: restoredSources)
            },
            snapshotCache: cache
        )

        await vm.load()
        await waitUntil { vm.sources.count == 2 }
        discoveryGate.open()
        try? await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(vm.state.value?.item.id, "remote-movie")
        XCTAssertEqual(vm.state.value?.item.sourceAccountID, "remote")
    }

    /// Disabling a server (its account is excluded from the active profile, so
    /// `alternateProviderResolver` returns nil for it) must drop that server from
    /// the picker even when it lingers in an on-disk snapshot persisted while the
    /// server was still enabled. The same-account sibling is always kept, so once
    /// the restore lands the picker settles to exactly the live entries.
    func testSnapshotRestoreDropsDisabledServerSources() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("plozz-disabled-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let cache = DetailSnapshotCache(directory: tempDir)

        let primary = MediaItem(id: "p1", title: "Dune", kind: .movie, productionYear: 2021,
                                providerIDs: ["Tmdb": "438631"],
                                sourceAccountID: "jelly")
        let primaryRef = MediaSourceRef(accountID: "jelly", itemID: "p1", providerKind: .jellyfin)
        let sameAccountSibling = MediaSourceRef(accountID: "jelly", itemID: "p2", providerKind: .jellyfin)
        let disabledServerSibling = MediaSourceRef(accountID: "plex", itemID: "p3", providerKind: .plex)
        let snapshot = DetailSnapshotCache.Snapshot(
            item: primary, children: [], seasonEpisodes: [:],
            sources: [primaryRef, sameAccountSibling, disabledServerSibling]
        )
        await cache.store(snapshot, for: "jelly|p1")

        let provider = FakeMediaProvider(allItems: [primary])
        let vm = ItemDetailViewModel(
            provider: provider, itemID: "p1", sourceAccountID: "jelly",
            initialSources: [primaryRef], // typical revisit: only the primary
            // "plex" has been disabled in the active profile → no provider.
            alternateProviderResolver: { $0 == "plex" ? nil : provider },
            snapshotCache: cache
        )
        await vm.load()
        // The same-account sibling survives, so the picker settles to exactly 2.
        await waitUntil { vm.sources.count == 2 }

        XCTAssertEqual(Set(vm.sources.map(\.itemID)), ["p1", "p2"],
                       "Disabled server's source must be pruned from the restored picker")
        XCTAssertFalse(vm.sources.contains { $0.accountID == "plex" },
                       "No source from the disabled (plex) account should remain")
    }

    /// Control for the above: while the server is still enabled (its account
    /// resolves a provider) the cross-server sibling stays in the restored picker,
    /// proving the prune targets only disabled accounts and never over-prunes.
    func testSnapshotRestoreKeepsEnabledCrossServerSources() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("plozz-enabled-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let cache = DetailSnapshotCache(directory: tempDir)

        let primary = MediaItem(id: "p1", title: "Dune", kind: .movie, sourceAccountID: "jelly")
        let primaryRef = MediaSourceRef(accountID: "jelly", itemID: "p1", providerKind: .jellyfin)
        let crossServerSibling = MediaSourceRef(accountID: "plex", itemID: "p3", providerKind: .plex)
        let snapshot = DetailSnapshotCache.Snapshot(
            item: primary, children: [], seasonEpisodes: [:],
            sources: [primaryRef, crossServerSibling]
        )
        await cache.store(snapshot, for: "jelly|p1")

        let provider = FakeMediaProvider(allItems: [primary])
        let vm = ItemDetailViewModel(
            provider: provider, itemID: "p1", sourceAccountID: "jelly",
            initialSources: [primaryRef],
            alternateProviderResolver: { _ in provider }, // all accounts enabled
            snapshotCache: cache
        )
        await vm.load()
        await waitUntil { vm.sources.count == 2 }

        XCTAssertEqual(Set(vm.sources.map(\.accountID)), ["jelly", "plex"],
                       "Enabled cross-server source must remain in the restored picker")
    }

    func testSnapshotEpisodesPaintImmediatelyAndLiveLoadReplacesThem() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("plozz-watch-refresh-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let cache = DetailSnapshotCache(directory: tempDir)

        let show = series("show")
        let seasonItem = season("season-2", "Season 2")
        var staleEpisode = episode("episode-1", number: 1)
        staleEpisode.isPlayed = false
        var liveEpisode = staleEpisode
        liveEpisode.isPlayed = true
        var missingEpisode = episode("virtual", number: 6)
        missingEpisode.locallyValidatedPlayableSource = false
        let snapshot = DetailSnapshotCache.Snapshot(
            item: show.taggingSource("share"),
            children: [seasonItem.taggingSource("share"), missingEpisode.taggingSource("share")],
            seasonEpisodes: [
                seasonItem.id: [missingEpisode.taggingSource("share"), staleEpisode.taggingSource("share")]
            ]
        )
        await cache.store(snapshot, for: "share|show")

        let provider = FakeMediaProvider(allItems: [show, seasonItem, liveEpisode], kind: .jellyfin)
        provider.childrenByParent = [
            show.id: [seasonItem],
            seasonItem.id: [liveEpisode, missingEpisode]
        ]
        provider.seasonEpisodeHandler = { [liveEpisode] seasonID, seriesID in
            XCTAssertEqual(seriesID, show.id)
            XCTAssertEqual(seasonID, seasonItem.id)
            return [liveEpisode]
        }
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: show.id,
            sourceAccountID: "share",
            snapshotCache: cache,
            prefetchesOpeningSeason: false
        )
        await vm.load()
        await waitUntil { vm.episodes(for: seasonItem.id) != nil }
        // A revisit paints the cached rail immediately: withholding it until the
        // live season fetch lands is exactly the placeholder pass the viewer
        // reported on every reopen. The snapshot's played state may be a moment
        // stale, and the live load below replaces it.
        XCTAssertEqual(
            vm.episodes(for: seasonItem.id)?.map(\.id), [staleEpisode.id],
            "A revisited series must paint its cached rail instead of a placeholder"
        )
        let scopedShow = show.taggingSource("share")
        XCTAssertEqual(vm.episodeRailEvidence(for: scopedShow, seasonID: seasonItem.id), .snapshot)
        XCTAssertNil(vm.episodeRailEvidence(for: show.taggingSource("other"), seasonID: seasonItem.id))

        await vm.loadEpisodes(for: seasonItem.id)

        XCTAssertEqual(vm.episodes(for: seasonItem.id)?.map(\.id), [liveEpisode.id])
        XCTAssertEqual(vm.episodeRailEvidence(for: scopedShow, seasonID: seasonItem.id), .unknown,
                       "A provider that reports no raw response count must not inherit the snapshot's provenance")
        XCTAssertEqual(vm.episodes(for: seasonItem.id)?.first?.isPlayed, true)
        XCTAssertEqual(provider.childrenCallCount[seasonItem.id, default: 0], 0)
    }

    /// The Plex episode-badge bug: a season's `/children` listing can return a
    /// trimmed, SDR-looking episode (no per-stream DoVi/HDR, no Media-level Atmos
    /// hint), while the full per-item fetch carries the real 4K Dolby Vision /
    /// HDR10 / Atmos facts. The focused-episode hero must enrich from the full
    /// fetch without rewriting the visible rail.
    func testFocusedEpisodeBadgesEnrichFromFullItemFetch() async {
        let sparse = MediaItem(
            id: "e1", title: "The End", kind: .episode, episodeNumber: 1,
            mediaInfo: MediaSourceMetadata(
                container: "mkv",
                video: .init(codec: "hevc", width: 3840, height: 2160, videoRangeType: "SDR"),
                audio: .init(codec: "eac3", profile: "Dolby Digital+", channels: 6, channelLayout: "5.1")
            )
        )
        let rich = MediaItem(
            id: "e1", title: "The End", kind: .episode, episodeNumber: 1,
            mediaInfo: MediaSourceMetadata(
                container: "mkv",
                video: .init(codec: "hevc", width: 3840, height: 2160, videoRangeType: "DOVIWithHDR10"),
                audio: .init(codec: "eac3", profile: "Dolby Atmos", channels: 6, channelLayout: "5.1")
            )
        )
        let provider = FakeMediaProvider(allItems: [series("show"), rich])
        provider.childrenByParent = ["show": [season("s1", "Season 1")], "s1": [sparse]]

        let vm = ItemDetailViewModel(provider: provider, itemID: "show")
        await vm.load()
        await vm.loadEpisodes(for: "s1")

        // Pre-enrichment the rail entry badges from the sparse listing: SDR, no DoVi/Atmos.
        let before = vm.seasonEpisodes["s1"]?.first?.technicalBadges.map(\.label) ?? []
        XCTAssertFalse(before.contains("Dolby Vision"))
        XCTAssertFalse(before.contains("Dolby Atmos"))

        let enriched = await vm.enrichEpisodeBadgesIfNeeded(sparse)
        XCTAssertEqual(enriched?.technicalBadges.map(\.label),
                       ["4K", "Dolby Vision", "Dolby Digital+", "Dolby Atmos"],
                       "Focused episode must badge from the full fetch's real metadata")
        XCTAssertEqual(enriched?.technicalBadges[1].detail, "HDR10")
        XCTAssertEqual(
            vm.seasonEpisodes["s1"]?.first?.technicalBadges.map(\.label),
            before,
            "Hero-only enrichment must not replace the visible episode array"
        )
    }

    func testSeriesHeroResolvesEpisodeVersionsWithoutChangingSeriesOrWatchState() async throws {
        for versions: [MediaVersion] in [[], [.init(id: "hd"), .init(id: "4k")]] {
            let show = series("show")
            var sparse = episode("e1", number: 1)
            sparse.sourceAccountID = "server"
            sparse.resumePosition = 600
            sparse.versions = [.init(id: "stale-one"), .init(id: "stale-two")]
            var rich = sparse
            rich.resumePosition = 0
            rich.versions = versions
            let full = rich
            let provider = FakeMediaProvider(allItems: [show, sparse])
            provider.childrenByParent = ["show": []]
            provider.playbackInventoryRequiresEnrichment = true
            provider.playbackItemHandler = { id in
                XCTAssertEqual(id, "e1", "Resolve the playable episode, not its series container.")
                return full
            }
            let vm = ItemDetailViewModel(provider: provider, itemID: "show", sourceAccountID: "server")
            await vm.load()
            let passive = await vm.enrichEpisodeBadgesIfNeeded(sparse)
            XCTAssertEqual(passive?.versions, sparse.versions, "Hero enrichment uses only presentation metadata.")
            _ = try await vm.loadPlaybackVersions(for: sparse)
            let target = vm.episodeWithEnrichedBadges(sparse)
            XCTAssertEqual(target.versions, versions)
            XCTAssertEqual(target.resumePosition, 600)
            XCTAssertEqual(target.sourceAccountID, "server")
            XCTAssertEqual(vm.state.value?.item.kind, .series)
            XCTAssertTrue(vm.state.value?.item.versions.isEmpty == true)
            let menuVersions = DetailPlaybackSelection.versions(
                for: target,
                sources: [.init(accountID: "server", itemID: "show", kind: .series)],
                activeAccountID: "server"
            )
            XCTAssertEqual(Set(menuVersions.map(\.id)), Set(versions.map(\.id)))
            XCTAssertEqual(provider.itemCallCount(for: "e1"), 1)
            vm.suspendEnrichment()
        }
    }

    func testEpisodeInventoryFailureAndWrongIdentityCannotPoisonHeroCache() async {
        let show = series("show")
        let sparse = episode("e1", number: 1)
        var full = sparse
        full.versions = [.init(id: "hd"), .init(id: "4k")]
        let provider = FakeMediaProvider(allItems: [show])
        provider.childrenByParent = ["show": []]
        provider.playbackInventoryRequiresEnrichment = true
        let vm = ItemDetailViewModel(provider: provider, itemID: "show", sourceAccountID: "server")
        await vm.load()
        provider.playbackItemHandler = { _ in throw StreamingQualityError.sourceUnavailable }
        do { _ = try await vm.loadPlaybackVersions(for: sparse); XCTFail("Expected failure.") }
        catch { XCTAssertEqual(error as? StreamingQualityError, .sourceUnavailable) }
        for mismatch in ["kind", "account", "id"] {
            var wrong = full
            if mismatch == "kind" { wrong.kind = .series }
            if mismatch == "account" { wrong.sourceAccountID = "another-server" }
            if mismatch == "id" { wrong.id = "another-episode" }
            let response = wrong
            provider.playbackItemHandler = { _ in response }
            do { _ = try await vm.loadPlaybackVersions(for: sparse); XCTFail("Reject mismatched inventory.") }
            catch { XCTAssertEqual(error as? StreamingQualityError, .sourceUnavailable) }
        }
        let response = full
        provider.playbackItemHandler = { _ in response }
        do { _ = try await vm.loadPlaybackVersions(for: sparse) }
        catch { XCTFail("Expected inventory recovery: \(error)") }
        XCTAssertEqual(vm.episodeWithEnrichedBadges(sparse).versions, full.versions)
        vm.suspendEnrichment()
    }

    /// Enrichment is idempotent: a second focus of the same episode returns the
    /// already-rich cached copy without a second provider fetch.
    func testEpisodeHeroKeepsEnrichedBadgesWhenSparseSeasonArrivesLater() async {
        let show = series("show")
        var sparse = episode("e1", number: 1)
        sparse.runtime = 2100
        sparse.resumePosition = 600
        let metadata = MediaSourceMetadata(
            container: "mkv",
            video: .init(codec: "vp9", height: 1080, videoRange: "SDR"),
            audio: .init(codec: "aac", channels: 6)
        )
        var rich = sparse
        rich.resumePosition = 0
        rich.mediaInfo = metadata
        rich.versions = [MediaVersion(id: "file42", sourceMetadata: metadata)]
        let provider = FakeMediaProvider(allItems: [show, rich], kind: .silo)
        let gate = AsyncGate()
        provider.childrenByParent = ["show": [season("s1", "Season 1")], "s1": [sparse]]
        provider.childrenGate = ["s1": { _ in await gate.wait() }]
        let vm = ItemDetailViewModel(provider: provider, itemID: show.id, sourceAccountID: "silo")
        await vm.load()
        let seasonLoad = Task { await vm.loadEpisodes(for: "s1") }
        await waitUntil { provider.childrenCallCount["s1"] == 1 }

        let changed = LockedFlag()
        withObservationTracking {
            _ = vm.episodeWithEnrichedBadges(sparse).technicalBadges
        } onChange: {
            changed.set()
        }
        _ = await vm.enrichEpisodeBadgesIfNeeded(sparse)
        XCTAssertTrue(changed.value, "Publishing file facts must invalidate the hero")
        gate.open()
        await seasonLoad.value

        guard let lateEpisode = vm.episodes(for: "s1")?.first else {
            return XCTFail("Missing authoritative season episode")
        }
        XCTAssertNil(lateEpisode.mediaInfo, "Enrichment must not rewrite the visible rail")
        let hero = vm.episodeWithEnrichedBadges(lateEpisode)
        XCTAssertEqual(Set(hero.technicalBadges.map(\.label)), ["1080p", "SDR", "5.1"])
        XCTAssertEqual(hero.versions.map(\.id), ["file42"])
        XCTAssertEqual(hero.resumePosition, 600, "Cached file facts must not restore old watch state")
        XCTAssertEqual(hero.sourceAccountID, "silo")
        let cached = await vm.enrichEpisodeBadgesIfNeeded(lateEpisode)
        XCTAssertEqual(cached?.resumePosition, 600)
        XCTAssertEqual(provider.itemCallCount(for: "e1"), 1)
        vm.suspendEnrichment()
    }

    func testEpisodeBadgeEnrichmentRejectsLateSameIDFromPreviousSource() async {
        let show = series("show")
        let sparse = episode("e1", number: 1)
        var oldEpisode = sparse
        oldEpisode.mediaInfo = MediaSourceMetadata(video: .init(height: 2160, videoRangeType: "HDR10"))
        var newEpisode = sparse
        newEpisode.mediaInfo = MediaSourceMetadata(video: .init(height: 1080, videoRangeType: "SDR"))
        let oldProvider = FakeMediaProvider(allItems: [show, oldEpisode], kind: .silo)
        let newProvider = FakeMediaProvider(allItems: [show, newEpisode], kind: .silo)
        oldProvider.childrenByParent = ["show": []]
        newProvider.childrenByParent = ["show": []]
        let gate = AsyncGate()
        oldProvider.itemGate = ["e1": { await gate.wait() }]
        let vm = ItemDetailViewModel(
            provider: oldProvider, itemID: "show", sourceAccountID: "silo-a",
            initialSources: [
                MediaSourceRef(accountID: "silo-a", itemID: "show"),
                MediaSourceRef(accountID: "silo-b", itemID: "show")
            ],
            alternateProviderResolver: { $0 == "silo-b" ? newProvider : oldProvider }
        )
        await vm.load()
        let oldKey = vm.episodeBadgeEnrichmentKey(for: sparse)
        let oldLookup = Task { await vm.enrichEpisodeBadgesIfNeeded(sparse.taggingSource("silo-a")) }
        await waitUntil { oldProvider.itemCallCount(for: "e1") == 1 }
        await vm.switchToSource(accountID: "silo-b")
        XCTAssertNotEqual(vm.episodeBadgeEnrichmentKey(for: sparse), oldKey)
        _ = await vm.enrichEpisodeBadgesIfNeeded(sparse.taggingSource("silo-b"))
        gate.open()
        let stale = await oldLookup.value
        XCTAssertNil(stale)
        XCTAssertEqual(
            vm.episodeWithEnrichedBadges(sparse.taggingSource("silo-b")).technicalBadges.map(\.label),
            ["1080p", "SDR"]
        )
        XCTAssertNil(vm.episodeWithEnrichedBadges(sparse.taggingSource("silo-a")).mediaInfo)
        vm.suspendEnrichment()
    }

    func testEpisodeBadgeEnrichmentIsCachedPerEpisode() async {
        let rich = MediaItem(
            id: "e1", title: "The End", kind: .episode, episodeNumber: 1,
            mediaInfo: MediaSourceMetadata(
                container: "mkv",
                video: .init(codec: "hevc", width: 3840, height: 2160, videoRangeType: "DOVIWithHDR10"),
                audio: .init(codec: "eac3", profile: "Dolby Atmos", channels: 6)
            )
        )
        let sparse = MediaItem(id: "e1", title: "The End", kind: .episode, episodeNumber: 1)
        let provider = FakeMediaProvider(allItems: [series("show"), rich])
        provider.childrenByParent = ["show": [season("s1", "Season 1")], "s1": [sparse]]

        let vm = ItemDetailViewModel(provider: provider, itemID: "show")
        await vm.load()
        await vm.loadEpisodes(for: "s1")

        _ = await vm.enrichEpisodeBadgesIfNeeded(sparse)
        let firstCount = provider.itemCallCount(for: "e1")
        let second = await vm.enrichEpisodeBadgesIfNeeded(sparse)
        XCTAssertEqual(provider.itemCallCount(for: "e1"), firstCount,
                       "A re-focus must not trigger a second item fetch")
        XCTAssertTrue(second?.technicalBadges.map(\.label).contains("Dolby Vision") ?? false)
    }

    func testResolvedArtworkMergeDoesNotAdoptHeroOnlyBadgeEnrichment() async {
        let sparse = MediaItem(id: "e1", title: "The End", kind: .episode, episodeNumber: 1)
        let rich = MediaItem(
            id: "e1", title: "The End", kind: .episode, episodeNumber: 1,
            mediaInfo: MediaSourceMetadata(
                container: "mkv",
                video: .init(codec: "hevc", width: 3840, height: 2160, videoRangeType: "DOVIWithHDR10"),
                audio: .init(codec: "eac3", profile: "Dolby Atmos", channels: 6)
            )
        )
        let provider = FakeMediaProvider(allItems: [series("show"), rich])
        provider.childrenByParent = ["show": [season("s1", "Season 1")], "s1": [sparse]]
        let vm = ItemDetailViewModel(provider: provider, itemID: "show")
        await vm.load()
        await vm.loadEpisodes(for: "s1")
        _ = await vm.enrichEpisodeBadgesIfNeeded(sparse)

        let posterURL = URL(string: "https://example.com/e1.jpg")!
        vm.mergeResolvedEpisodePosterURLs(["e1": posterURL], for: "s1")

        let cached = vm.episodes(for: "s1")?.first
        XCTAssertEqual(cached?.posterURL, posterURL)
        XCTAssertFalse(cached?.technicalBadges.map(\.label).contains("Dolby Vision") ?? false)
        XCTAssertFalse(cached?.technicalBadges.map(\.label).contains("Dolby Atmos") ?? false)
    }

    // MARK: - In-place cross-server switch (Problem 4)

    /// Switching a series to another server's copy in place re-points the page to
    /// that server's item, reloads its seasons, keeps the cross-server picker
    /// intact, and tags the hero with the new active account — all without any
    /// navigation, so the back stack never grows.
    func testSwitchToSourceRepointsSeriesInPlace() async {
        let provider = FakeMediaProvider(allItems: [series("showA"), series("showB")])
        provider.childrenByParent = [
            "showA": [season("a-s1", "Season 1")],
            "showB": [season("b-s1", "Season 1")],
            "a-s1": [episode("a-e1", number: 1)],
            "b-s1": [episode("b-e1", number: 1)],
        ]
        provider.extrasByItem = [
            "showA": [
                MediaExtra(
                    item: MediaItem(id: "a-extra", title: "A Extra", kind: .video),
                    kind: .featurette
                )
            ],
            "showB": [
                MediaExtra(
                    item: MediaItem(id: "b-extra", title: "B Extra", kind: .video),
                    kind: .interview
                )
            ]
        ]
        let sources = [
            MediaSourceRef(accountID: "jelly", itemID: "showA"),
            MediaSourceRef(accountID: "plex", itemID: "showB"),
        ]
        let vm = ItemDetailViewModel(
            provider: provider, itemID: "showA", sourceAccountID: "jelly",
            initialSources: sources,
            alternateProviderResolver: { _ in provider },
            prefetchesOpeningSeason: false
        )

        await vm.load()
        XCTAssertEqual(vm.state.value?.item.id, "showA")
        XCTAssertEqual(vm.state.value?.children.map(\.id), ["a-s1"])
        XCTAssertTrue(vm.extrasDeferred)
        await vm.retryExtras()
        XCTAssertEqual(vm.extrasState.value?.map(\.item.id), ["a-extra"])

        await vm.switchToSource(accountID: "plex")

        XCTAssertEqual(vm.state.value?.item.id, "showB", "Page re-points to the other server's series")
        XCTAssertEqual(vm.state.value?.children.map(\.id), ["b-s1"], "Reloads the new server's seasons")
        XCTAssertEqual(vm.state.value?.item.sourceAccountID, "plex", "Hero tagged with the new active account")
        XCTAssertEqual(Set(vm.sources.map(\.accountID)), ["jelly", "plex"], "Cross-server picker stays intact")
        XCTAssertTrue(vm.extrasDeferred)

        await vm.loadEpisodes(for: "a-s1")
        XCTAssertNil(provider.childrenCallCount["a-s1"], "An obsolete season id must not reach the replacement source")

        vm.setActiveSeason("b-s1")
        await vm.loadEpisodes(for: "b-s1")
        await vm.waitForDeferredExtras()
        XCTAssertEqual(vm.episodes(for: "b-s1")?.map(\.id), ["b-e1"], "Episodes come from the new server")
        XCTAssertEqual(vm.extrasState.value?.map(\.item.id), ["b-extra"])
    }

    func testFailedSourceSwitchDoesNotLeaveTrailerLookupPending() async {
        let primary = FakeMediaProvider(allItems: [series("showA")])
        let alternate = FakeMediaProvider(allItems: [])
        let vm = ItemDetailViewModel(
            provider: primary, itemID: "showA", sourceAccountID: "jelly",
            onlineTrailerResolver: { _ in [] }, trailerCache: TrailerResolutionCache(),
            initialSources: [
                MediaSourceRef(accountID: "jelly", itemID: "showA"),
                MediaSourceRef(accountID: "plex", itemID: "missing")
            ],
            alternateProviderResolver: { $0 == "plex" ? alternate : primary }
        )
        await vm.load()
        let previousFetches = alternate.itemCallCount(for: "missing")
        await vm.switchToSource(accountID: "plex")
        XCTAssertGreaterThan(alternate.itemCallCount(for: "missing"), previousFetches)
        XCTAssertEqual(vm.state.value?.item.id, "showA")
        XCTAssertFalse(vm.isTrailerLookupPending)
    }

    func testInitialLoadCannotOverwriteAnExplicitSourceSwitch() async {
        let primary = FakeMediaProvider(allItems: [series("showA")])
        primary.childrenByParent = ["showA": [season("a-s1", "Season A")]]
        let primaryChildrenGate = AsyncGate()
        primary.childrenGate = ["showA": { _ in await primaryChildrenGate.wait() }]

        let alternate = FakeMediaProvider(allItems: [series("showB")])
        alternate.childrenByParent = ["showB": [season("b-s1", "Season B")]]
        let vm = ItemDetailViewModel(
            provider: primary,
            itemID: "showA",
            sourceAccountID: "jelly",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            initialSources: [
                MediaSourceRef(accountID: "jelly", itemID: "showA"),
                MediaSourceRef(accountID: "plex", itemID: "showB")
            ],
            alternateProviderResolver: { accountID in
                accountID == "plex" ? alternate : primary
            }
        )

        let initialLoad = Task { @MainActor in
            await vm.load()
        }
        await waitUntil { primary.childrenCallCount["showA"] == 1 }

        await vm.switchToSource(accountID: "plex")
        XCTAssertEqual(vm.state.value?.item.id, "showB")
        XCTAssertEqual(vm.state.value?.children.map(\.id), ["b-s1"])

        primaryChildrenGate.open()
        await initialLoad.value

        XCTAssertEqual(vm.state.value?.item.id, "showB")
        XCTAssertEqual(vm.state.value?.item.sourceAccountID, "plex")
        XCTAssertEqual(vm.state.value?.children.map(\.id), ["b-s1"])
    }

    func testLateResumeCannotOverwriteAReplacementSourceAfterSeasonsPublished() async {
        let primary = SeriesResumeFakeProvider(allItems: [series("showA")])
        primary.childrenByParent = ["showA": [season("a-s1", "Season A")]]
        let release = AsyncGate()
        primary.resumeHandler = { _ in
            await release.wait()
            return MediaItem(
                id: "old-resume", title: "Old resume", kind: .episode,
                seriesID: "showA", seasonID: "a-s1", resumePosition: 100
            )
        }
        let alternate = FakeMediaProvider(allItems: [series("showB")])
        alternate.childrenByParent = ["showB": [season("b-s1", "Season B")]]
        let vm = ItemDetailViewModel(
            provider: primary, itemID: "showA", sourceAccountID: "jelly",
            onlineTrailerResolver: { _ in [] }, playableVideoIDResolver: { _ in nil },
            initialSources: [
                MediaSourceRef(accountID: "jelly", itemID: "showA"),
                MediaSourceRef(accountID: "plex", itemID: "showB")
            ],
            alternateProviderResolver: { $0 == "plex" ? alternate : primary }
        )
        let load = Task { await vm.load() }
        await waitUntil { vm.state.value?.childrenLoaded == true }
        XCTAssertTrue(vm.isResolvingServerResume)
        await vm.switchToSource(accountID: "plex")
        release.open()
        await load.value
        XCTAssertEqual(vm.state.value?.item.id, "showB")
        XCTAssertEqual(vm.state.value?.children.map(\.id), ["b-s1"])
        XCTAssertNil(vm.serverResumeEpisode)
        vm.suspendEnrichment()
    }

    func testResumeDuringSourceSwitchCannotLoadAnOldSeasonFromNewProvider() async {
        let primary = FakeMediaProvider(allItems: [series("showA")])
        primary.childrenByParent = ["showA": [season("a-s1", "Season A")]]
        let alternate = FakeMediaProvider(allItems: [series("showB")])
        alternate.childrenByParent = [
            "showB": [season("b-s1", "Season B")],
            "b-s1": [episode("b-e1", number: 1)]
        ]
        let vm = ItemDetailViewModel(
            provider: primary,
            itemID: "showA",
            sourceAccountID: "jelly",
            originSourceAccountID: "jelly",
            initialSources: [
                MediaSourceRef(accountID: "jelly", itemID: "showA"),
                MediaSourceRef(accountID: "plex", itemID: "showB")
            ],
            alternateProviderResolver: { accountID in
                accountID == "plex" ? alternate : primary
            }
        )
        await vm.load()

        // Remove the initial load's optional speculative fan-out from the
        // choreography so only the source switch can enter this gate.
        vm.suspendEnrichment()
        let alternateItemGate = AsyncGate()
        let sourceSwitchItemStarted = LockedFlag()
        alternate.itemGate = ["showB": {
            sourceSwitchItemStarted.set()
            await alternateItemGate.wait()
        }]
        let sourceSwitch = Task { @MainActor in
            await vm.switchToSource(accountID: "plex")
        }
        await waitUntil { sourceSwitchItemStarted.value }

        vm.resumeEnrichmentIfNeeded()
        await vm.loadEpisodes(for: "a-s1")
        XCTAssertNil(alternate.childrenCallCount["a-s1"])

        alternateItemGate.open()
        await sourceSwitch.value
        XCTAssertEqual(vm.state.value?.children.map(\.id), ["b-s1"])
    }

    /// Switching to the already-active server, an unknown account, or one with no
    /// alternate provider is a no-op (so re-picking the current server can't
    /// reload or disturb the page).
    func testSwitchToSourceNoOps() async {
        let provider = FakeMediaProvider(allItems: [series("showA"), series("showB")])
        provider.childrenByParent = ["showA": [season("a-s1", "Season 1")], "showB": []]
        let sources = [
            MediaSourceRef(accountID: "jelly", itemID: "showA"),
            MediaSourceRef(accountID: "plex", itemID: "showB"),
        ]
        let vm = ItemDetailViewModel(
            provider: provider, itemID: "showA", sourceAccountID: "jelly",
            initialSources: sources,
            alternateProviderResolver: { $0 == "plex" ? provider : nil }
        )
        await vm.load()

        await vm.switchToSource(accountID: "jelly")
        XCTAssertEqual(vm.state.value?.item.id, "showA", "Re-picking the active server is a no-op")

        await vm.switchToSource(accountID: "unknown")
        XCTAssertEqual(vm.state.value?.item.id, "showA", "Unknown account is a no-op")

        XCTAssertTrue(vm.canSwitchToSource(accountID: "plex"))
        XCTAssertFalse(vm.canSwitchToSource(accountID: "jelly"))
        XCTAssertFalse(vm.canSwitchToSource(accountID: "unknown"))
    }


    /// Waits for asynchronous publication with a wall-clock deadline.
    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Condition not met before timeout")
    }

    // MARK: - Hero-first paint (TTFP: don't gate the hero on children/trailers)

    func testHeroPaintsImmediatelyForLeafKinds() async {
        // For movies/episodes there are no children, so the loaded state should
        // appear the moment `item` is fetched.
        let provider = FakeMediaProvider(allItems: [MediaItem(id: "m1", title: "Dune", kind: .movie)])
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "m1",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()

        XCTAssertEqual(vm.state.value?.item.id, "m1")
        XCTAssertEqual(vm.state.value?.children, [])
    }

    func testSeriesPublishesHeroThenFillsChildren() async {
        // Current detail loading intentionally paints the full series hero before
        // a potentially slow remote children request. SeriesDetailView observes the
        // season-id list and re-latches selection/Play when children arrive.
        let provider = FakeMediaProvider(allItems: [series("show")])
        provider.childrenByParent = [
            "show": [season("s1", "Book One"), season("s2", "Book Two")]
        ]
        let gate = AsyncGate()
        provider.childrenGate = ["show": { _ in await gate.wait() }]

        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "show",
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        let loadTask = Task { await vm.load() }

        await waitUntil { vm.state.value?.item.id == "show" }
        XCTAssertEqual(vm.state.value?.item.id, "show")
        XCTAssertTrue(vm.state.value?.children.isEmpty ?? false)
        XCTAssertEqual(vm.state.value?.childrenLoaded, false)

        // Release the gate; the same page fills its season list in place.
        gate.open()
        await loadTask.value
        XCTAssertEqual(vm.state.value?.children.map(\.id), ["s1", "s2"])
        XCTAssertFalse(vm.state.value?.children.isEmpty ?? true)
    }

    // MARK: - initialItem seeding (instant first paint from the tapped list item)

    func testInitialItemSeedsLoadedStateBeforeLoad() async {
        // Constructing the VM with the tapped list item must paint a hero
        // *immediately* — before `load()` and before any network call returns.
        let listItem = MediaItem(id: "m1", title: "Dune", kind: .movie)
        let provider = FakeMediaProvider(allItems: [
            MediaItem(id: "m1", title: "Dune: Part Two", kind: .movie)
        ])
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "m1",
            initialItem: listItem,
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        // Seeded synchronously in init.
        XCTAssertEqual(vm.state.value?.item.id, "m1")
        XCTAssertEqual(vm.state.value?.item.title, "Dune")

        await vm.load()

        // After load() the fully-detailed item replaces the seeded one in place.
        XCTAssertEqual(vm.state.value?.item.id, "m1")
        XCTAssertEqual(vm.state.value?.item.title, "Dune: Part Two")
    }

    func testSeededHeroIsNeverReplacedByLoadingState() async {
        // A seeded hero must not flash back to a full-screen loading/skeleton
        // state while the detail re-fetch is in flight: load() observes a gated
        // children fetch but the seeded hero stays loaded throughout.
        let provider = FakeMediaProvider(allItems: [series("show")])
        provider.childrenByParent = ["show": [season("s1", "Book One")]]
        let gate = AsyncGate()
        provider.childrenGate = ["show": { _ in await gate.wait() }]

        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "show",
            initialItem: series("show"),
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        let loadTask = Task { await vm.load() }
        // Throughout the gated load the state is continuously `.loaded` — never
        // `.loading`/`.idle`/`.failed`.
        for _ in 0..<50 {
            XCTAssertNotNil(vm.state.value, "Seeded hero must stay loaded during re-fetch")
            await Task.yield()
        }
        gate.open()
        await loadTask.value
        XCTAssertEqual(vm.state.value?.children.map(\.id), ["s1"])
    }

    func testSeededHeroSurvivesDetailFetchFailure() async {
        // If the detail re-fetch fails, a seeded hero must remain usable rather
        // than being buried under a full-screen error.
        let provider = FakeMediaProvider(allItems: []) // item(id:) throws .notFound
        let vm = ItemDetailViewModel(
            provider: provider,
            itemID: "m1",
            initialItem: MediaItem(id: "m1", title: "Dune", kind: .movie),
            onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil },
            trailerCache: TrailerResolutionCache()
        )

        await vm.load()

        XCTAssertEqual(vm.state.value?.item.id, "m1")
        XCTAssertFalse(vm.isTrailerLookupPending)
        if case .failed = vm.state {
            XCTFail("Seeded hero must not be replaced by a full-screen error")
        }
    }
}

private final class CapturingDiscoveryRatingsProvider:
    ExternalRatingsProviding,
    @unchecked Sendable {
    private let lock = NSLock()
    private var _seenItem: MediaItem?
    private let gate: AsyncGate?

    init(gate: AsyncGate? = nil) {
        self.gate = gate
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var seenItem: MediaItem? {
        withLock { _seenItem }
    }

    func ratings(for item: MediaItem) async -> [ExternalRating] {
        withLock { _seenItem = item }
        await gate?.wait()
        return [
            ExternalRating(source: .imdb, value: 7.5, scale: .outOfTen)
        ]
    }
}

/// A one-shot async gate: `wait()` suspends until `open()` is called (or returns
/// immediately if already open). Lets a test hold an injected async closure at a
/// known suspension point to observe intermediate view-model state.
private final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        lock.lock()
        opened = true
        let pending = waiters
        waiters = []
        lock.unlock()
        pending.forEach { $0.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if opened {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }
}

/// A tiny thread-safe boolean flag for asserting whether an injected async
/// closure was invoked.
private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    @discardableResult
    func increment() -> Int {
        lock.lock()
        count += 1
        let result = count
        lock.unlock()
        return result
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

@MainActor
final class ThemeMusicSourceResolutionTests: XCTestCase {
    func testAuthenticatedThemeResolvesAtPlaybackBoundary() async throws {
        let locator = try AuthenticatedHTTPPlaybackLocator(
            provider: .plex,
            accountID: "account",
            credentialRevision: CredentialRevision(rawValue: UUID()),
            itemID: "movie",
            deliveryMode: .directFile,
            purpose: .themeMusic,
            resource: try AuthenticatedHTTPResource(
                pathBase: .serverRoot,
                path: "/library/metadata/movie/theme/1"
            )
        )
        let theme = ThemeMusic(
            itemID: "movie",
            playbackSource: .authenticatedHTTP(locator)
        )
        let expected = URL(
            string: "https://plex.example/library/metadata/movie/theme/1?X-Plex-Token=secret"
        )!
        let resolver = ThemeMusicResolverStub(url: expected)

        let result = try await resolveThemeMusicURL(
            theme,
            authenticatedHTTPResolver: resolver
        )

        XCTAssertEqual(result, expected)
        XCTAssertEqual(resolver.locator, locator)
    }

}

@MainActor
final class DetailReturnRefreshTests: XCTestCase {
    func testSingleSourcePlaybackUsesRefreshedProgressInsteadOfOpeningCard() async throws {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie,
                             runtime: 1800, sourceAccountID: "account")
        let provider = FakeMediaProvider(allItems: [item], accountID: "account")
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id, initialItem: item,
            sourceAccountID: "account", onlineTrailerResolver: { _ in [] },
            initialSources: [MediaSourceRef(accountID: "account", itemID: item.id, kind: .movie)]
        )
        defer { vm.suspendEnrichment() }
        await vm.load()
        XCTAssertTrue(vm.sources.isEmpty, "A single source does not need a server picker.")
        var updated = item
        updated.resumePosition = 600
        updated.playedPercentage = 1.0 / 3
        updated.hasBeenPlayed = true
        provider.allItems = [updated]
        await vm.refreshWatchStateOnly()
        let detail = try XCTUnwrap(vm.state.value)
        let selected = DetailPlaybackSelection.playItem(
            for: detail.item,
            sources: vm.playbackSources, activeAccountID: "account", versionID: nil, explicit: false
        )
        XCTAssertEqual(selected.resumePosition, 600)
        XCTAssertEqual(selected.playedPercentage, 1.0 / 3)
        XCTAssertTrue(selected.hasBeenPlayed)
        XCTAssertEqual(selected.sourceAccountID, "account")
        XCTAssertEqual(selected.id, item.id)

        let suite = "detail-resolution-refresh-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = VersionPreferenceStore(defaults: defaults)
        func resolvedItem() throws -> MediaItem {
            DetailPlaybackSelection.resolve(
                for: try XCTUnwrap(vm.state.value?.item), sources: vm.playbackSources,
                sourceOverride: nil, versionOverride: nil, libraryOrigin: nil,
                isLibraryOriginPinned: false, preferences: preferences, capabilities: .detected()
            ).playItem
        }
        XCTAssertEqual(try resolvedItem().resumePosition, 600)
        XCTAssertTrue(try resolvedItem().hasBeenPlayed)

        provider.allItems = [item]
        await vm.refreshWatchStateOnly()
        let cleared = try XCTUnwrap(vm.playbackSources.first)
        XCTAssertNil(cleared.resumePosition)
        XCTAssertNil(cleared.playedPercentage)
        XCTAssertFalse(cleared.hasBeenPlayed)
        let clearedPlayItem = try resolvedItem()
        XCTAssertNil(clearedPlayItem.resumePosition)
        XCTAssertNil(clearedPlayItem.playedPercentage)
        XCTAssertFalse(clearedPlayItem.hasBeenPlayed)
    }

    func testRefreshWatchStateOnlyUpdatesProgressWithoutReloadingChildren() async {
        var episode = MediaItem(id: "episode", title: "Episode", kind: .episode)
        episode.resumePosition = 30
        episode.playedPercentage = 0.1
        let provider = FakeMediaProvider(allItems: [episode])
        let vm = ItemDetailViewModel(
            provider: provider, itemID: episode.id, initialItem: episode,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.load()
        XCTAssertEqual(vm.state.value?.item.resumePosition, 30)

        var refreshed = episode
        refreshed.resumePosition = 120
        refreshed.playedPercentage = 0.4
        provider.allItems = [refreshed]
        let childCalls = provider.childrenCallCount
        let trailerCalls = provider.trailerCallCount

        await vm.refreshWatchStateOnly()

        XCTAssertEqual(vm.state.value?.item.resumePosition, 120)
        XCTAssertEqual(vm.state.value?.item.playedPercentage, 0.4)
        XCTAssertEqual(vm.state.value?.childrenLoaded, true)
        XCTAssertEqual(provider.childrenCallCount, childCalls)
        XCTAssertEqual(provider.trailerCallCount, trailerCalls)
    }

    private func returnSeries() -> (MediaItem, FakeMediaProvider) {
        let series = MediaItem(id: "series", title: "Series", kind: .series)
        var season = MediaItem(id: "season", title: "Season 1", kind: .season)
        season.seriesID = series.id
        season.seasonNumber = 1
        let provider = FakeMediaProvider(allItems: [series, season])
        provider.childrenByParent = [series.id: [season], season.id: []]
        return (series, provider)
    }

    func testReappearanceAfterCompletedLoadKeepsTheLoadedPage() async {
        let (series, provider) = returnSeries()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, initialItem: series,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.loadIfNeeded()
        XCTAssertEqual(vm.state.value?.childrenLoaded, true)
        let childCalls = provider.childrenCallCount
        let trailerCalls = provider.trailerCallCount

        // Popping a pushed page back restarts the appearance task.
        vm.suspendEnrichment()
        vm.resumeEnrichmentIfNeeded()
        await vm.loadIfNeeded()

        XCTAssertEqual(provider.childrenCallCount, childCalls)
        XCTAssertEqual(provider.trailerCallCount, trailerCalls)
        XCTAssertEqual(vm.state.value?.childrenLoaded, true)
    }

    func testReappearanceAfterInterruptedLoadLoadsAgain() async throws {
        let (series, provider) = returnSeries()
        let gate = AsyncGate()
        provider.itemGate = [series.id: { await gate.wait() }]
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, initialItem: series,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        let interrupted = Task { await vm.loadIfNeeded() }
        let deadline = ContinuousClock.now + .seconds(5)
        while provider.itemCallCounts[series.id] != 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(provider.itemCallCounts[series.id], 1)
        interrupted.cancel()
        gate.open()
        await interrupted.value
        XCTAssertNil(provider.childrenCallCount[series.id])

        await vm.loadIfNeeded()

        XCTAssertEqual(provider.childrenCallCount[series.id], 1)
        XCTAssertEqual(vm.state.value?.childrenLoaded, true)
    }

    func testReappearanceAfterLanguageChangeLoadsAgain() async {
        let (series, provider) = returnSeries()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, initialItem: series,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.loadIfNeeded()
        XCTAssertEqual(provider.childrenCallCount[series.id], 1)

        vm.updateMetadataLanguage("fr")
        await vm.loadIfNeeded()

        XCTAssertEqual(provider.childrenCallCount[series.id], 2)
    }

    func testReappearanceAfterFailedLoadRetries() async {
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie)
        let provider = FakeMediaProvider(allItems: [])
        let vm = ItemDetailViewModel(
            provider: provider, itemID: movie.id, initialItem: movie,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.loadIfNeeded()
        XCTAssertEqual(provider.itemCallCounts[movie.id], 1)

        provider.allItems = [movie]
        await vm.loadIfNeeded()

        XCTAssertEqual(provider.itemCallCounts[movie.id], 2)
    }

    private func resumeSeries() -> (MediaItem, MediaItem, MediaItem, SeriesResumeFakeProvider) {
        let series = MediaItem(id: "series", title: "Series", kind: .series)
        var first = MediaItem(id: "e1", title: "E1", kind: .episode, seriesID: series.id)
        first.episodeNumber = 1
        var second = MediaItem(id: "e2", title: "E2", kind: .episode, seriesID: series.id)
        second.episodeNumber = 2
        let provider = SeriesResumeFakeProvider(allItems: [series, first, second])
        provider.childrenByParent = [series.id: [first, second]]
        provider.resumeHandler = { _ in first }
        return (series, first, second, provider)
    }

    func testReappearanceAfterAWatchChangeRefreshesTheResumeEpisode() async {
        let (series, first, second, provider) = resumeSeries()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, initialItem: series,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.loadIfNeeded()
        XCTAssertEqual(vm.serverResumeEpisode?.id, first.id)
        let trailerCalls = provider.trailerCallCount

        // E1 finished on its own pushed page; the server now resumes at E2.
        provider.resumeHandler = { _ in second }
        vm.applyWatchedState(MediaItemMutation(itemIDs: [first.id], played: true))
        await vm.loadIfNeeded()

        XCTAssertEqual(vm.serverResumeEpisode?.id, second.id)
        XCTAssertEqual(provider.trailerCallCount, trailerCalls)
    }

    func testReappearanceAfterAnUnrelatedWatchChangeKeepsTheLoadedPage() async {
        let (series, first, second, provider) = resumeSeries()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, initialItem: series,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.loadIfNeeded()
        let itemCalls = provider.itemCallCounts[series.id]

        provider.resumeHandler = { _ in second }
        let other = MediaItem(id: "another-show-episode", title: "Other", kind: .episode, seriesID: "another-show")
        vm.applyWatchedState(MediaItemMutation(itemIDs: [other.id], played: true, item: other))
        await vm.loadIfNeeded()

        XCTAssertEqual(provider.itemCallCounts[series.id], itemCalls)
        XCTAssertEqual(vm.serverResumeEpisode?.id, first.id)
    }

    func testReappearanceAfterAnUnidentifiedEpisodeWatchChangeRefreshesASeriesPage() async {
        let (series, _, second, provider) = resumeSeries()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, initialItem: series,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.loadIfNeeded()

        // Remove from Continue Watching posts ids only.
        provider.resumeHandler = { _ in second }
        vm.applyWatchedState(MediaItemMutation(itemIDs: ["s3e4"], resumePosition: 0, playedPercentage: 0))
        await vm.loadIfNeeded()

        XCTAssertEqual(vm.serverResumeEpisode?.id, second.id)
    }

    func testReappearanceAfterAFailedSeasonListLoadsAgain() async {
        let (series, provider) = returnSeries()
        provider.childrenFailuresByParent = [series.id: [1]]
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, initialItem: series,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.loadIfNeeded()
        XCTAssertEqual(vm.state.value?.children.count, 0)

        await vm.loadIfNeeded()

        XCTAssertEqual(vm.state.value?.children.map(\.id), ["season"])
    }

    func testReappearanceAfterAFailedResumeLookupLoadsAgain() async {
        let (series, first, _, provider) = resumeSeries()
        provider.resumeHandler = { _ in throw AppError.serverUnreachable }
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, initialItem: series,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.loadIfNeeded()
        XCTAssertNil(vm.serverResumeEpisode)

        provider.resumeHandler = { _ in first }
        await vm.loadIfNeeded()

        XCTAssertEqual(vm.serverResumeEpisode?.id, first.id)
    }

    func testReappearanceRestartsAnInterruptedOpeningSeasonPrefetch() async throws {
        let (series, provider) = returnSeries()
        let episode = MediaItem(id: "e1", title: "E1", kind: .episode, seriesID: series.id, seasonID: "season")
        provider.childrenByParent?["season"] = [episode]
        let gate = AsyncGate()
        provider.childrenGate = ["season": { call in if call == 1 { await gate.wait() } }]
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, initialItem: series,
            onlineTrailerResolver: { _ in [] }, prefetchesOpeningSeason: true
        )
        defer { vm.suspendEnrichment() }
        await vm.loadIfNeeded()
        let deadline = ContinuousClock.now + .seconds(5)
        while provider.childrenCallCount["season"] != 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        // A pushed page hides this one while the opening season is still loading.
        vm.suspendEnrichment()
        gate.open()
        vm.resumeEnrichmentIfNeeded()
        await vm.loadIfNeeded()

        while vm.episodes(for: "season") == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(vm.episodes(for: "season")?.map(\.id), [episode.id])
    }

    func testReappearanceAfterAWatchChangeInAnUnloadedSeasonRefreshesTheResumeEpisode() async {
        let (series, _, second, provider) = resumeSeries()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, initialItem: series,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.loadIfNeeded()

        let unloaded = MediaItem(id: "s4e1", title: "S4E1", kind: .episode, seriesID: series.id)
        provider.resumeHandler = { _ in second }
        vm.applyWatchedState(MediaItemMutation(itemIDs: [unloaded.id], played: true, item: unloaded))
        await vm.loadIfNeeded()

        XCTAssertEqual(vm.serverResumeEpisode?.id, second.id)
    }

    func testReappearanceAfterAFavoriteChangeKeepsTheLoadedPage() async {
        let (series, _, _, provider) = resumeSeries()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, initialItem: series,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.loadIfNeeded()
        let itemCalls = provider.itemCallCounts[series.id]

        vm.applyWatchedState(MediaItemMutation(itemIDs: [series.id], favorite: true))
        await vm.loadIfNeeded()

        XCTAssertEqual(provider.itemCallCounts[series.id], itemCalls)
    }

    func testReappearanceRetriesAFailedWatchRefresh() async {
        let (series, first, second, provider) = resumeSeries()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, initialItem: series,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.loadIfNeeded()

        provider.resumeHandler = { _ in throw AppError.serverUnreachable }
        vm.applyWatchedState(MediaItemMutation(itemIDs: [first.id], played: true))
        await vm.loadIfNeeded()
        XCTAssertEqual(vm.serverResumeEpisode?.id, first.id)

        provider.resumeHandler = { _ in second }
        await vm.loadIfNeeded()

        XCTAssertEqual(vm.serverResumeEpisode?.id, second.id)
    }

    func testReappearanceAfterAReturnRefreshDoesNotRefreshAgain() async {
        let (series, first, second, provider) = resumeSeries()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, initialItem: series,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.loadIfNeeded()

        provider.resumeHandler = { _ in second }
        vm.applyWatchedState(MediaItemMutation(itemIDs: [first.id], played: true))
        await vm.refreshSeriesContextAfterReturn()
        XCTAssertEqual(vm.serverResumeEpisode?.id, second.id)
        let itemCalls = provider.itemCallCounts[series.id]

        await vm.loadIfNeeded()

        XCTAssertEqual(provider.itemCallCounts[series.id], itemCalls)
    }

    func testReappearanceAfterEnrichmentWasSuspendedMidLoadLoadsAgain() async {
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie)
        let provider = FakeMediaProvider(allItems: [movie])
        let entered = AsyncGate()
        let release = AsyncGate()
        let vm = ItemDetailViewModel(
            provider: provider, itemID: movie.id, initialItem: movie,
            detailMetadataResolver: { _ in
                entered.open()
                await release.wait()
                return .init(overview: .init(value: "Overview", source: .tmdb))
            },
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        let firstLoad = Task { await vm.loadIfNeeded() }
        await entered.wait()

        // The page is hidden while cast and metadata are still in flight, and the
        // load itself runs to its end.
        vm.suspendEnrichment()
        release.open()
        await firstLoad.value
        XCTAssertNil(vm.state.value?.item.overview)

        vm.resumeEnrichmentIfNeeded()
        await vm.loadIfNeeded()

        XCTAssertEqual(vm.state.value?.item.overview, "Overview")
    }

    func testRefreshSeriesContextAfterReturnRefreshesResumeAndPreservesExplicitSeason() async {
        let series = MediaItem(id: "series", title: "Series", kind: .series)
        var season1 = MediaItem(id: "s1", title: "Season 1", kind: .season)
        season1.seriesID = series.id
        season1.seasonNumber = 1
        var season2 = MediaItem(id: "s2", title: "Season 2", kind: .season)
        season2.seriesID = series.id
        season2.seasonNumber = 2
        func episode(_ id: String) -> MediaItem {
            var episode = MediaItem(id: id, title: id, kind: .episode)
            episode.seriesID = series.id
            episode.seasonID = season2.id
            episode.seasonNumber = 2
            episode.episodeNumber = 1
            return episode
        }
        let firstResume = episode("s2e1")
        var secondResume = episode("s2e2")
        secondResume.episodeNumber = 2
        let updatedResume = secondResume
        let provider = SeriesResumeFakeProvider(allItems: [series, season1, season2, firstResume])
        provider.childrenByParent = [
            series.id: [season1, season2],
            season1.id: [],
            season2.id: [firstResume]
        ]
        provider.resumeHandler = { _ in firstResume }

        let vm = ItemDetailViewModel(
            provider: provider, itemID: season1.id, initialItem: season1,
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.load()

        XCTAssertEqual(vm.state.value?.item.kind, .series)
        XCTAssertEqual(vm.preselectedSeasonID, season1.id)
        XCTAssertEqual(vm.serverResumeEpisode?.id, firstResume.id)

        provider.resumeHandler = { _ in updatedResume }
        await vm.refreshSeriesContextAfterReturn()

        XCTAssertEqual(vm.serverResumeEpisode?.id, secondResume.id)
        XCTAssertEqual(vm.preselectedSeasonID, season1.id)
    }

    func testStaleSeasonAndResumeReadsCannotRewindLocalEpisodePlayback() async throws {
        let series = MediaItem(id: "show", title: "Show", kind: .series)
        let season = MediaItem(id: "s1", title: "Season", kind: .season, seriesID: series.id)
        let first = MediaItem(id: "e1", title: "First", kind: .episode,
                              seasonNumber: 1, episodeNumber: 1, seriesID: series.id, seasonID: season.id)
        let second = MediaItem(id: "e2", title: "Next", kind: .episode,
                               seasonNumber: 1, episodeNumber: 2, seriesID: series.id, seasonID: season.id)
        let provider = SeriesResumeFakeProvider(allItems: [series, season, first, second], accountID: "plex")
        provider.childrenByParent = [series.id: [season], season.id: [first, second]]
        provider.resumeHandler = { _ in first }
        let vm = ItemDetailViewModel(provider: provider, itemID: series.id, sourceAccountID: "plex",
                                     onlineTrailerResolver: { _ in [] })
        defer { vm.suspendEnrichment() }
        await vm.load()
        await vm.loadEpisodes(for: season.id)
        for finished in [false, true] {
            vm.applyWatchedState(.init(itemIDs: [first.id], scopedItemIDs: ["plex:e1"], played: finished,
                                       resumePosition: finished ? 0 : 600, playedPercentage: finished ? 1 : 0.4))
            await vm.refreshSeriesContextAfterReturn()
            let pool = try XCTUnwrap(vm.episodes(for: season.id))
            XCTAssertEqual(pool.first?.isPlayed, finished)
            XCTAssertEqual(pool.first?.resumePosition, finished ? nil : 600)
            XCTAssertEqual(vm.serverResumeEpisode?.isPlayed, finished)
            let opening = SeriesEpisodeEntry.resolvedOpeningEpisode(
                initialEpisode: nil, initialSeasonID: nil, resumeEpisode: vm.serverResumeEpisode, in: pool
            )
            XCTAssertEqual((opening ?? SeriesResume.nextUp(in: pool))?.id, finished ? second.id : first.id)
            XCTAssertEqual(opening?.resumePosition, finished ? nil : 600)
        }
    }

    func testFailedSeriesRefreshPreservesContextButSuccessfulEmptyResumeClearsIt() async {
        let series = MediaItem(id: "series", title: "Series", kind: .series)
        let episode = MediaItem(id: "episode", title: "Episode", kind: .episode, seriesID: series.id)
        let provider = SeriesResumeFakeProvider(allItems: [series, episode])
        provider.childrenByParent = [series.id: [episode]]
        provider.resumeHandler = { _ in episode }
        let vm = ItemDetailViewModel(
            provider: provider, itemID: series.id, onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.load()
        provider.resumeHandler = { _ in throw AppError.serverUnreachable }
        await vm.refreshSeriesContextAfterReturn()
        XCTAssertEqual(vm.serverResumeEpisode?.id, episode.id)
        XCTAssertEqual(vm.state.value?.children.map(\.id), [episode.id])
        XCTAssertFalse(vm.isResolvingServerResume)
        provider.resumeHandler = { _ in nil }
        await vm.refreshSeriesContextAfterReturn()
        XCTAssertNil(vm.serverResumeEpisode)
        XCTAssertFalse(vm.isResolvingServerResume)
    }

    func testCancelledWatchRefreshCannotPublish() async {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, resumePosition: 30)
        let provider = FakeMediaProvider(allItems: [item])
        let vm = ItemDetailViewModel(provider: provider, itemID: item.id, onlineTrailerResolver: { _ in [] })
        defer { vm.suspendEnrichment() }
        await vm.load()
        let entered = expectation(description: "Refresh entered provider")
        let gate = AsyncGate()
        var updated = item
        updated.resumePosition = 200
        provider.allItems = [updated]
        provider.itemGate = [item.id: { entered.fulfill(); await gate.wait() }]
        let task = Task { await vm.refreshWatchStateOnly() }
        await fulfillment(of: [entered], timeout: 2)
        task.cancel()
        gate.open()
        await task.value
        XCTAssertEqual(vm.state.value?.item.resumePosition, 30)
    }

    func testLateWatchResponseCannotCrossSameIDSourceSwitch() async {
        let oldItem = MediaItem(id: "movie", title: "Movie", kind: .movie,
                                resumePosition: 30, sourceAccountID: "old")
        let newItem = MediaItem(id: "movie", title: "Movie", kind: .movie,
                                resumePosition: 60, sourceAccountID: "new")
        let old = FakeMediaProvider(allItems: [oldItem], accountID: "old")
        let new = FakeMediaProvider(allItems: [newItem], accountID: "new")
        let vm = ItemDetailViewModel(
            provider: old, itemID: oldItem.id, sourceAccountID: "old",
            onlineTrailerResolver: { _ in [] },
            initialSources: [
                MediaSourceRef(accountID: "old", itemID: oldItem.id),
                MediaSourceRef(accountID: "new", itemID: newItem.id)
            ],
            alternateProviderResolver: { $0 == "new" ? new : old }
        )
        defer { vm.suspendEnrichment() }
        await vm.load()
        let entered = expectation(description: "Old source refresh entered")
        let gate = AsyncGate()
        old.itemGate = [oldItem.id: { entered.fulfill(); await gate.wait() }]
        let task = Task { await vm.refreshWatchStateOnly() }
        await fulfillment(of: [entered], timeout: 2)
        await vm.switchToSource(accountID: "new")
        let switched = vm.state.value?.item
        gate.open()
        await task.value
        XCTAssertEqual(vm.state.value?.item, switched)
        XCTAssertEqual(vm.state.value?.item.sourceAccountID, "new")
    }

    func testLocalWatchMutationWinsOverLateRefresh() async {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie,
                             resumePosition: 30, sourceAccountID: "account")
        let provider = FakeMediaProvider(allItems: [item], accountID: "account")
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id, sourceAccountID: "account",
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.load()
        let entered = expectation(description: "Watch refresh entered")
        let gate = AsyncGate()
        provider.itemGate = [item.id: { entered.fulfill(); await gate.wait() }]
        let task = Task { await vm.refreshWatchStateOnly() }
        await fulfillment(of: [entered], timeout: 2)
        vm.applyWatchedState(MediaItemMutation(itemIDs: [item.id], scopedItemIDs: ["account:\(item.id)"], played: true))
        gate.open()
        await task.value
        XCTAssertEqual(vm.state.value?.item.isPlayed, true)
    }

    func testSeriesRefreshCannotAdoptOldResumeAfterSourceSwitch() async {
        let oldSeries = MediaItem(id: "series", title: "Series", kind: .series, sourceAccountID: "old")
        let newSeries = MediaItem(id: "series", title: "Series", kind: .series, sourceAccountID: "new")
        let episode = MediaItem(id: "episode", title: "Episode", kind: .episode,
                                seriesID: oldSeries.id, sourceAccountID: "old")
        let old = SeriesResumeFakeProvider(allItems: [oldSeries], accountID: "old")
        let new = SeriesResumeFakeProvider(allItems: [newSeries], accountID: "new")
        old.childrenByParent = [oldSeries.id: []]
        new.childrenByParent = [newSeries.id: []]
        let vm = ItemDetailViewModel(
            provider: old, itemID: oldSeries.id, sourceAccountID: "old",
            onlineTrailerResolver: { _ in [] },
            initialSources: [
                MediaSourceRef(accountID: "old", itemID: oldSeries.id),
                MediaSourceRef(accountID: "new", itemID: newSeries.id)
            ],
            alternateProviderResolver: { $0 == "new" ? new : old }
        )
        defer { vm.suspendEnrichment() }
        await vm.load()
        let entered = expectation(description: "Old series resume entered")
        let gate = AsyncGate()
        old.resumeHandler = { _ in entered.fulfill(); await gate.wait(); return episode }
        let task = Task { await vm.refreshSeriesContextAfterReturn() }
        await fulfillment(of: [entered], timeout: 2)
        await vm.switchToSource(accountID: "new")
        gate.open()
        await task.value
        XCTAssertEqual(vm.state.value?.item.sourceAccountID, "new")
        XCTAssertNil(vm.serverResumeEpisode)
        XCTAssertFalse(vm.isResolvingServerResume)
    }

    func testWatchRefreshRejectsWrongAccountResponse() async {
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie,
                             resumePosition: 30, sourceAccountID: "account")
        let provider = FakeMediaProvider(allItems: [item], accountID: "account")
        let vm = ItemDetailViewModel(
            provider: provider, itemID: item.id, sourceAccountID: "account",
            onlineTrailerResolver: { _ in [] }
        )
        defer { vm.suspendEnrichment() }
        await vm.load()
        let before = vm.state.value?.item
        var foreign = item
        foreign.sourceAccountID = "another-account"
        foreign.resumePosition = 200
        provider.allItems = [foreign]
        await vm.refreshWatchStateOnly()
        XCTAssertEqual(vm.state.value?.item, before)
    }
}

extension ThemeMusicSourceResolutionTests {
    func testPublicThemeDoesNotRequireAuthenticatedResolver() async throws {
        let expected = URL(string: "https://themes.example/movie.mp3")!
        let theme = ThemeMusic(
            itemID: "movie",
            playbackSource: .publicURL(
                try SecretFreeURLSource(url: expected)
            )
        )

        let result = try await resolveThemeMusicURL(
            theme,
            authenticatedHTTPResolver: nil
        )

        XCTAssertEqual(result, expected)
    }
}

@MainActor
private final class ThemeMusicResolverStub:
    AuthenticatedHTTPResourceResolving
{
    let url: URL
    private(set) var locator: AuthenticatedHTTPPlaybackLocator?

    init(url: URL) {
        self.url = url
    }

    func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL {
        self.locator = locator
        return url
    }
}
