@testable import CoreModels
import Observation
import XCTest
@testable import TrackerRuntime
#if SWIFT_PACKAGE
import FeatureHomeCore
import ProviderJellyfin
import TraktService
@testable import AppRuntime
@testable import TestSupportNetworking
#endif

@MainActor
final class TrackerWatchHistoryLoaderTests: XCTestCase {
    @Observable fileprivate final class Reader: TrackerWatchRemoving {
        let historySyncTrackerID: String
        let historySyncNamespace: String? = "p"
        var historyActivationID: String? = "active"
        var historyConnectionID: String? = "first"
        var trackerEnabled: Bool { historyActivationID != nil }
        var onHistorySyncDisconnect: (@MainActor () throws -> Void)?
        var fails = false
        var denied = false
        var attempts = 0
        var episode: Int?
        var progress: Int?
        var limited = false
        var beforeRead: (() async -> Void)?
        var watches: [TrackerHistoryObservation]?
        var supportsRemoval = false
        var removals: [String] = []
        var afterRemoval: (() -> Void)?

        func canRemoveWatches(_ records: [TrackerHistoryObservation], for item: MediaItem) -> Bool {
            supportsRemoval
        }

        func removeWatches(_ records: [TrackerHistoryObservation], for item: MediaItem,
                           validate: @escaping @MainActor @Sendable () throws -> Void) async throws {
            try validate()
            removals += records.map(\.recordID)
            watches?.removeAll { records.contains($0) }
            afterRemoval?()
        }

        init(_ name: String) { historySyncTrackerID = name }
        func setTrackerEnabled(_ enabled: Bool) { historyActivationID = enabled ? "active" : nil }
        func historySnapshot(expectedConnectionID: String) async throws -> TrackerHistorySnapshot {
            attempts += 1
            await beforeRead?()
            if limited { throw AppError.rateLimited(retryAfter: 60) }
            if denied { throw AppError.unauthorized }
            guard !fails else { throw TrackerHistoryError.incompleteSnapshot }
            if let watches {
                return try .init(trackerID: historySyncTrackerID, connectionID: expectedConnectionID,
                                 observations: watches, expectedCount: watches.count)
            }
            if let progress {
                let fact = try TrackerAnimeListProgress(status: .watching, episodesWatched: progress,
                                                        repeats: nil, score: nil, updatedAt: Date(timeIntervalSince1970: 12))
                return try .init(trackerID: historySyncTrackerID, connectionID: expectedConnectionID,
                                 observations: [.init(recordID: "list/1", kind: .series,
                                     identities: [.external(source: historySyncTrackerID, value: "1")],
                                     fact: .animeList(fact))], expectedCount: 1)
            }
            if let episode {
                let suffix = ":s1e\(episode)"
                return try .init(trackerID: historySyncTrackerID, connectionID: expectedConnectionID,
                                 observations: [.init(recordID: "anime/1" + suffix, kind: .episode,
                                     identities: [.external(source: "series-anidb" + suffix, value: "1")],
                                     season: 1, episode: episode, requiresExactEpisodeIdentity: true,
                                     fact: .watched(at: nil))], expectedCount: 1)
            }
            return try .init(trackerID: historySyncTrackerID, connectionID: expectedConnectionID,
                             observations: [.init(recordID: historySyncTrackerID, kind: .movie,
                                                  identities: [.external(source: "tmdb", value: historySyncTrackerID)],
                                                  fact: .watched(at: nil))], expectedCount: 1)
        }
    }

    private func wait(for condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw WaitError.timedOut }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private enum WaitError: Error { case timedOut }

    func testUnwatchRequiresEveryContributorAndRechecksBeforeAnyDeletion() async throws {
        let a = Reader("trakt"), b = Reader("wetrakr"), other = Reader("simkl")
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, isPlayed: true, providerIDs: ["Tmdb": "11"])
        func watch(_ id: String) throws -> TrackerHistoryObservation {
            try .init(recordID: id, kind: .movie, identities: [.external(source: "tmdb", value: "11")],
                      fact: .watched(at: Date(timeIntervalSince1970: 100)))
        }
        a.watches = try [watch("one"), watch("two")]
        b.watches = try [watch("one")]
        a.supportsRemoval = true
        let history = TrackerWatchHistory(enabled: true)
        let loader = TrackerWatchHistoryLoader(readers: [a, b, other]) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        try await wait { !history.preparingSnapshot }
        XCTAssertNil(history.unwatchAction(for: item))
        b.supportsRemoval = true
        let remove = try XCTUnwrap(history.unwatchAction(for: item))
        other.watches = try [watch("late")]
        do { try await remove(); XCTFail("An unsupported tracker acquired a play") }
        catch TrackerHistoryError.stalePreview {}
        XCTAssertTrue(a.removals.isEmpty && b.removals.isEmpty)
        other.watches = []
        try await wait { a.attempts >= 3 && history.unwatchAction(for: item) != nil }
        let revoked = try XCTUnwrap(history.unwatchAction(for: item) {
            if a.attempts >= 4 { throw AppError.accessRestricted }
        })
        do { try await revoked(); XCTFail("Source authorization changed during the reread") }
        catch AppError.accessRestricted {}
        XCTAssertTrue(a.removals.isEmpty && b.removals.isEmpty)
        try await wait { a.attempts >= 5 && history.unwatchAction(for: item) != nil }
        try await XCTUnwrap(history.unwatchAction(for: item))()
        try await wait { !history.project(item).isPlayed }
        XCTAssertEqual(a.removals, ["one", "two"])
        XCTAssertEqual(b.removals, ["one"])
        XCTAssertTrue(other.removals.isEmpty)
        XCTAssertNil(history.unwatchAction(for: item))
    }

    func testSeasonUnwatchPreflightsTheWholeSelectionAndPreservesOtherSeasons() async throws {
        let a = Reader("trakt"), b = Reader("wetrakr")
        func watch(_ number: Int, season: Int = 1) throws -> TrackerHistoryObservation {
            let key = "s\(season)e\(number)"
            return try .init(recordID: key, kind: .episode,
                             identities: [.external(source: "series-tvdb:\(key)", value: "11")],
                             season: season, episode: number, episodeOrdering: .aired, fact: .watched(at: nil))
        }
        let season = MediaItem(id: "first", title: "First", kind: .season, seasonNumber: 1,
                               seriesID: "show", sourceAccountID: "viewer")
        var episodes = (1...3).map {
            MediaItem(id: "e\($0)", title: "Episode", kind: .episode, seasonNumber: 1, episodeNumber: $0,
                      episodeOrdering: .aired, seriesID: "show", seasonID: "first",
                      providerIDs: ["SeriesTvdb": "11"], sourceAccountID: "viewer")
        }
        let adjacent = try watch(1, season: 2)
        a.watches = try [watch(1), watch(2), adjacent]
        b.watches = try [watch(2)]
        a.supportsRemoval = true
        let history = TrackerWatchHistory(enabled: true)
        let loader = TrackerWatchHistoryLoader(readers: [a, b]) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        try await wait { !history.preparingSnapshot }
        XCTAssertNil(history.unwatchAction(for: season, seasonEpisodes: episodes))
        b.supportsRemoval = true
        XCTAssertNil(history.unwatchAction(for: season))
        episodes[1].sourceAccountID = "other"
        XCTAssertNil(history.unwatchAction(for: season, seasonEpisodes: episodes))
        episodes[1].sourceAccountID = "viewer"
        let stale = try XCTUnwrap(history.unwatchAction(for: season, seasonEpisodes: episodes))
        b.watches?.append(try watch(3))
        do { try await stale(); XCTFail("A new play on another episode must stop all deletions") }
        catch TrackerHistoryError.stalePreview {}
        XCTAssertTrue(a.removals.isEmpty && b.removals.isEmpty)
        try await wait { history.project(episodes[2]).isPlayed && history.prepareUnwatch != nil }
        let reads = a.attempts
        try await XCTUnwrap(history.unwatchAction(for: season, seasonEpisodes: episodes))()
        try await wait { history.observations == [adjacent] }
        XCTAssertEqual(a.attempts, reads + 2, "One preflight and one refresh, not a full read per episode")
        XCTAssertEqual(a.removals, ["s1e1", "s1e2"])
        XCTAssertEqual(b.removals, ["s1e2", "s1e3"])
        XCTAssertNil(history.unwatchAction(for: season, seasonEpisodes: episodes))
    }

    func testSeasonResetCannotLeaveAnUnverifiedPlayOnAnotherTracker() async throws {
        let a = Reader("simkl"), b = Reader("wetrakr")
        let parent = MediaIdentity.external(source: "series-tvdb:s1e1", value: "11")
        a.supportsRemoval = true
        b.supportsRemoval = true
        a.watches = [try .init(recordID: "play", kind: .episode,
                               identities: [parent, .external(source: "tvdb:s1e1", value: "12")],
                               season: 1, episode: 1, requiresExactEpisodeIdentity: true, fact: .watched(at: nil))]
        b.watches = [try .init(recordID: "other", kind: .episode,
                               identities: [parent, .external(source: "series-tmdb:s1e1", value: "21"),
                                            .external(source: "tmdb:s1e1", value: "22")],
                               season: 1, episode: 1, requiresExactEpisodeIdentity: true, fact: .watched(at: nil))]
        let history = TrackerWatchHistory(enabled: true)
        let loader = TrackerWatchHistoryLoader(readers: [a, b]) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        try await wait { !history.preparingSnapshot }
        let season = MediaItem(id: "s", title: "Season", kind: .season, seasonNumber: 1, seriesID: "show", sourceAccountID: "a")
        var episode = MediaItem(id: "e", title: "Episode", kind: .episode, seasonNumber: 1, episodeNumber: 1,
                                seriesID: "show", seasonID: "s", providerIDs: ["SeriesTvdb": "11", "Tvdb": "12", "SeriesTmdb": "21"],
                                sourceAccountID: "a")
        XCTAssertTrue(history.project(episode).isPlayed)
        XCTAssertNil(history.unwatchAction(for: history.project(episode)))
        XCTAssertNil(history.unwatchAction(for: season, seasonEpisodes: [episode]))
        episode.providerIDs["Tmdb"] = "22"
        XCTAssertNotNil(history.unwatchAction(for: season, seasonEpisodes: [episode]))
    }

    func testEpisodeUnwatchStopsAtChangedGrant() async throws {
        let a = Reader("trakt"), b = Reader("wetrakr")
        let item = MediaItem(id: "episode", title: "Episode", kind: .episode, seasonNumber: 1, episodeNumber: 2,
                             episodeOrdering: .aired, isPlayed: true, providerIDs: ["SeriesTvdb": "11"])
        for reader in [a, b] {
            reader.watches = [try .init(recordID: "play", kind: .episode,
                identities: [.external(source: "series-tvdb:s1e2", value: "11")], season: 1, episode: 2,
                episodeOrdering: .aired, fact: .watched(at: nil))]
            reader.supportsRemoval = true
        }
        let history = TrackerWatchHistory(enabled: true)
        let loader = TrackerWatchHistoryLoader(readers: [a, b]) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        try await wait { !history.preparingSnapshot }
        let remove = try XCTUnwrap(history.unwatchAction(for: item))
        a.afterRemoval = { b.historyActivationID = "replacement" }
        do { try await remove(); XCTFail("Continued past a replaced grant") }
        catch TrackerHistoryError.scopeChanged {}
        XCTAssertEqual(a.removals, ["play"])
        XCTAssertTrue(b.removals.isEmpty)
        try await wait { history.observations.count == 1 }
        XCTAssertTrue(history.project(item).isPlayed)
    }

    func testVideoTrackersReadIndependentlyAndPublishOneCombinedGeneration() async throws {
        let ids = ["publicmetadb", "trakt", "wetrakr", "mdblist", "simkl", "anilist", "myanimelist"]
        let readers = ids.map(Reader.init)
        let history = TrackerWatchHistory(enabled: true)
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        readers[0].beforeRead = { for await _ in gate {} }
        let loader = TrackerWatchHistoryLoader(readers: readers) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        try await wait { readers.allSatisfy { $0.attempts == 1 } }
        XCTAssertTrue(history.preparingSnapshot)
        XCTAssertTrue(history.observations.isEmpty)
        release.finish()
        try await wait { !history.preparingSnapshot }
        XCTAssertEqual(history.observations.map(\.recordID), ids.sorted())
        XCTAssertEqual(history.revision, 1)
    }

    func testTraktUnwatchRetriesIncompleteReadWithoutRepeatingRemoval() async throws {
        let trakt = Reader("trakt")
        trakt.supportsRemoval = true
        trakt.watches = [try .init(recordID: "play", kind: .movie,
                                   identities: [.external(source: "tmdb", value: "11")],
                                   fact: .watched(at: Date(timeIntervalSince1970: 100)))]
        let item = MediaItem(id: "movie", title: "Movie", kind: .movie, providerIDs: ["Tmdb": "11"])
        let history = TrackerWatchHistory(enabled: true)
        let loader = TrackerWatchHistoryLoader(readers: [trakt]) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        try await wait { !history.preparingSnapshot }
        trakt.beforeRead = { [weak trakt] in
            guard let trakt else { return }
            trakt.fails = trakt.attempts == 3
        }
        try await XCTUnwrap(history.unwatchAction(for: history.project(item)))()
        try await wait { !history.project(item).isPlayed || history.refreshFailed }
        XCTAssertFalse(history.refreshFailed)
        XCTAssertFalse(history.project(item).isPlayed)
        XCTAssertEqual(trakt.removals, ["play"])
        XCTAssertEqual(trakt.attempts, 4)
    }

    func testReorderingTraktHistoryDoesNotConfirmADelayedWrite() async throws {
        let trakt = Reader("trakt")
        let plays = try ["1", "2"].map {
            try TrackerHistoryObservation(recordID: $0, kind: .movie, identities: [.external(source: "tmdb", value: $0)],
                                          fact: .watched(at: nil))
        }
        trakt.watches = plays
        let history = TrackerWatchHistory(enabled: true)
        let loader = TrackerWatchHistoryLoader(readers: [trakt]) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        try await wait { history.observations == plays }
        trakt.beforeRead = { [weak trakt] in
            guard let trakt else { return }
            trakt.watches = trakt.attempts == 2 ? Array(plays.reversed()) : [plays[1]]
        }
        history.requestRefresh(afterWriting: ["trakt"])
        try await wait { history.observations != plays }
        XCTAssertEqual(history.observations, [plays[1]])
        XCTAssertEqual(trakt.attempts, 3)
    }

    func testPeerWriteCannotCancelPendingTraktSettlement() async throws {
        let trakt = Reader("trakt")
        let history = TrackerWatchHistory(enabled: true)
        let loader = TrackerWatchHistoryLoader(readers: [trakt, Reader("simkl")]) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        try await wait { history.observations.count == 2 }
        trakt.beforeRead = { [weak trakt] in
            if trakt?.attempts == 3 { trakt?.watches = [] }
        }
        history.requestRefresh(afterWriting: ["trakt"])
        history.requestRefresh(afterWriting: ["simkl"])
        try await wait { history.observations.map(\.recordID) == ["simkl"] }
        XCTAssertEqual(trakt.attempts, 3)
    }

    func testLargeHistoriesRespectServerAuthorityAndPeerWritesDoNotWaitForTrakt() async throws {
        let ids = ["trakt", "publicmetadb", "wetrakr", "mdblist", "simkl", "anilist", "myanimelist"]
        let readers = ids.map(Reader.init)
        let count = 5_023
        var movies: [MediaItem] = []
        for (offset, reader) in readers.enumerated() {
            let tracker = reader.historySyncTrackerID
            let anime = tracker == "anilist" || tracker == "myanimelist"
            let source = anime ? tracker : "tmdb"
            let fact: TrackerHistoryObservation.Fact = anime
                ? .animeList(try .init(status: .completed, episodesWatched: 1, repeats: nil, score: nil, updatedAt: nil))
                : .watched(at: nil)
            let last = (offset + 1) * count
            reader.watches = try (1...count).map { number in
                try .init(recordID: "record/\(number)", kind: .movie,
                          identities: [.external(source: source, value: String(offset * count + number))], fact: fact)
            }
            movies.append(.init(id: String(last), title: "Movie", kind: .movie, runtime: 500,
                                resumePosition: 125, providerIDs: [source: String(last)]))
        }
        let history = TrackerWatchHistory()
        let loader = TrackerWatchHistoryLoader(readers: readers) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        XCTAssertTrue(readers.allSatisfy { $0.attempts == 0 })
        XCTAssertTrue(movies.allSatisfy { history.project($0).resumePosition == 125 })
        history.setEnabled(true)
        try await wait { history.observations.count == readers.count * count }
        XCTAssertTrue(readers.allSatisfy { $0.attempts == 1 })
        for movie in movies {
            XCTAssertTrue(history.project(movie).isPlayed)
            XCTAssertNil(history.project(movie).resumePosition)
        }
        readers[1].watches?.removeLast()
        history.requestRefresh(afterWriting: ["publicmetadb"])
        try await wait { history.observations.count == readers.count * count - 1 }
        XCTAssertEqual(readers[0].attempts, 2)
        XCTAssertFalse(history.project(movies[1]).isPlayed)
        XCTAssertTrue(history.project(movies[0]).isPlayed)
        history.setEnabled(false)
        XCTAssertTrue(history.observations.isEmpty)
        XCTAssertTrue(movies.allSatisfy { history.project($0).resumePosition == 125 })
    }

    func testFirstSnapshotReservationEndsOnSuccessFailureOrDisconnect() async throws {
        for fails in [false, true] {
            let reader = Reader("trakt")
            reader.fails = fails
            let history = TrackerWatchHistory(enabled: true)
            let loader = TrackerWatchHistoryLoader(readers: [reader]) { (history, "p", true, true) }
            defer { withExtendedLifetime(loader) {} }
            XCTAssertTrue(history.preparingSnapshot)
            try await wait { !history.preparingSnapshot }
            XCTAssertEqual(history.refreshFailed, fails)
            XCTAssertEqual(history.observations.isEmpty, fails)
            reader.setTrackerEnabled(false)
            try await wait { history.observations.isEmpty }
            XCTAssertFalse(history.preparingSnapshot)
        }
    }

    #if SWIFT_PACKAGE
    func testSeasonMenuUsesLiveEpisodesEvenWhenContainerReportsUnwatched() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let reader = Reader("wetrakr")
        reader.supportsRemoval = true
        reader.watches = try (1...2).map { number in
            try .init(recordID: "play-\(number)", kind: .episode,
                      identities: [.external(source: "series-tvdb:s1e\(number)", value: "11"),
                                   .external(source: "tvdb:s1e\(number)", value: "\(100 + number)")],
                      season: 1, episode: number, requiresExactEpisodeIdentity: true, fact: .watched(at: nil))
        }
        let loader = TrackerWatchHistoryLoader(readers: [reader]) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        try await wait { !history.preparingSnapshot }
        let http = RecordingHTTPClient()
        let session = UserSession(
            server: .init(id: "server", name: "Fixture", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")), provider: .jellyfin),
            userID: "viewer", userName: "Fixture", deviceID: "device", accessToken: "fixture"
        )
        let provider = JellyfinProvider(session: session, accountID: "a", trackerWatchHistory: history, http: http)
        let handler = MediaItemActionCoordinator(
            providerResolver: { _ in provider }, primaryAccountID: { "a" }, crossServerWatchSyncEnabled: { true },
            trackerOnlyWatchHistory: { true }, trackerHistory: { history }, enqueueWatchMutation: { _ in XCTFail("Server reset") }
        )
        let season = MediaItem(id: "s", title: "Season", kind: .season, seasonNumber: 1, seriesID: "show", sourceAccountID: "a")
        var context = MediaItemActionContext.none
        func menu() -> [MediaItemAction] {
            MediaItemActionCatalog.seasonWatchActions(for: season) { handler.actions(for: $0, context: context) }
        }
        XCTAssertEqual(menu(), [.markWatched])
        context.seasonEpisodes = (1...2).map {
            MediaItem(id: "e\($0)", title: "Episode", kind: .episode, seasonNumber: 1, episodeNumber: $0,
                      seriesID: "show", seasonID: "s", providerIDs: ["SeriesTvdb": "11", "Tvdb": "\(100 + $0)"],
                      sourceAccountID: "a")
        }
        XCTAssertEqual(menu(), [.markWatched, .markUnwatched])
        handler.perform(.markUnwatched, on: season, context: context)
        try await wait { history.observations.isEmpty }
        XCTAssertEqual(reader.removals, ["play-1", "play-2"])
        XCTAssertEqual(menu(), [.markWatched])
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    func testMovieMenuDeletesTrackerWatchesWithoutEnqueuingAServerReset() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let reader = Reader("trakt")
        reader.supportsRemoval = true
        reader.watches = [try .init(recordID: "watched/1", kind: .movie, identities: [.external(source: "tmdb", value: "11")],
                                    fact: .watched(at: Date(timeIntervalSince1970: 100)))]
        let loader = TrackerWatchHistoryLoader(readers: [reader]) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        let http = RecordingHTTPClient()
        let session = UserSession(
            server: .init(id: "server", name: "Fixture", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")), provider: .jellyfin),
            userID: "viewer", userName: "Fixture", deviceID: "device", accessToken: "fixture"
        )
        let provider = JellyfinProvider(session: session, accountID: "a", trackerWatchHistory: history, http: http)
        let handler = MediaItemActionCoordinator(
            providerResolver: { _ in provider }, primaryAccountID: { "a" }, crossServerWatchSyncEnabled: { true },
            trackerOnlyWatchHistory: { true }, trackerHistory: { history }, enqueueWatchMutation: { _ in XCTFail("Server reset") }
        )
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie, isPlayed: true, providerIDs: ["Tmdb": "11"])
        XCTAssertFalse(handler.actions(for: movie, context: .none).contains(.markUnwatched))
        try await wait { !history.preparingSnapshot }
        XCTAssertTrue(handler.actions(for: movie, context: .none).contains(.markUnwatched))
        handler.perform(.markUnwatched, on: movie, context: .none)
        try await wait { history.observations.isEmpty }
        XCTAssertEqual(reader.removals, ["watched/1"])
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    func testUnconfirmedTraktRangesPopulateHomeButCannotAuthorizeSyncOrRemoval() async throws {
        let http = RecordingHTTPClient()
        let path = "/users/me/history"
        let stamp = "2026-01-02T12:00:00Z"
        func page(_ count: Int, _ number: Int = 1, limit: Int = 250) -> [String: String] {
            ["X-Pagination-Page": String(number), "X-Pagination-Limit": String(limit),
             "X-Pagination-Item-Count": String(count), "X-Pagination-Page-Count": String((count + limit - 1) / limit)]
        }
        http.stub(pathSuffix: "/users/settings", json: #"{"user":{"username":"fixture"}}"#)
        http.stub(pathSuffix: "/sync/last_activities", json: """
            {"all":"\(stamp)","movies":{"watched_at":"\(stamp)","paused_at":"\(stamp)"},
             "episodes":{"watched_at":"\(stamp)","paused_at":"\(stamp)"}}
            """)
        let watches = "[" + (1...250).map { id in
            """
            {"id":\(id),"type":"episode","watched_at":"2026-01-01T12:00:00Z","action":"watch",
             "episode":{"season":1,"number":1,"ids":{"tmdb":200}},"show":{"ids":{"tvdb":7}}}
            """
        }.joined(separator: ",") + "]"
        let mixed = watches.replacingOccurrences(of: #""id":250,"type":"episode""#, with: #""id":250,"type":"unknown""#)
        for _ in 0..<3 {
            http.stub(pathSuffix: path, json: mixed, headers: page(251))
            http.stub(pathSuffix: path, json: "[]", headers: page(250, 2))
            http.stub(pathSuffix: path, json: mixed, headers: page(250))
            http.stub(pathSuffix: path, json: "[]", headers: page(0))
            http.stub(pathSuffix: path + "/movies", json: "[]", headers: page(0))
            http.stub(pathSuffix: path + "/episodes", json: watches, headers: page(251))
            http.stub(pathSuffix: path + "/episodes", json: "[]", headers: page(250, 2))
        }
        http.stub(pathSuffix: path, json: watches, headers: page(250))
        for progress in [35, 35, 45] {
            http.stub(pathSuffix: "/sync/playback", json: """
                [{"id":1,"progress":\(progress),"paused_at":"\(stamp)","type":"movie","movie":{"ids":{"tmdb":42}}}]
                """, headers: page(1, limit: 100))
        }
        let service = TraktService(config: .init(clientID: "fixture"), http: http, tokenStore: InMemoryTraktTokenStore(
            tokens: .init(accessToken: "fixture", refreshToken: "fixture", expiresAt: .distantFuture, accountIdentity: "fixture")
        ), namespace: "range-test")
        await service.refreshStatus()
        let history = TrackerWatchHistory(enabled: true)
        let loader = TrackerWatchHistoryLoader(readers: [service]) { (history, "range-test", true, true) }
        defer { withExtendedLifetime(loader) {} }
        try await wait { !history.preparingSnapshot }
        XCTAssertTrue(history.refreshFailed)
        XCTAssertNil(history.prepareUnwatch)
        let refresh = try XCTUnwrap(history.diagnosticRefresh)
        let movie = MediaItem(id: "movie", title: "Movie", kind: .movie, runtime: 1000, providerIDs: ["Tmdb": "42"])
        let movies = UpcomingFixtureProvider(kind: .emby, items: [movie],
                                            libraries: [.init(id: "movies", title: "Movies", kind: .movie)], history: history)
        let rows = try await TrackerHistoryFeed(provider: movies, accountID: "account").items(.combined)
        let resumed = try XCTUnwrap(rows.first)
        XCTAssertEqual(resumed.resumePosition, 350)
        XCTAssertFalse(history.canDismiss(resumed))

        let show = MediaItem(id: "show", title: "Show", kind: .series, providerIDs: ["Tvdb": "7"])
        let shows = UpcomingFixtureProvider(kind: .emby, items: [show], history: history)
        let day = Date(timeIntervalSince1970: 1_900_000_000)
        let upcoming = UpcomingFeedModel()
        upcoming.trackerHistory = history
        await upcoming.refresh(scope: "range-test", namespace: nil, isCurrent: { true }) {
            try await UpcomingFeedLoader.load(
                accounts: [.init(account: Account(id: "account", from: shows.session), provider: shows)],
                watchlist: [], regionCode: nil, interval: DateInterval(start: day, duration: 86_400),
                requestedTitles: { [] }, isCurrent: { true }, schedule: { _, _ in
                    [.init(seriesIdentity: .external(source: "tvdb", value: "7"), seasonNumber: 2, episodeNumber: 1,
                           airDate: day, datePrecision: .dateOnly, source: .tvmaze, refreshedAt: day)]
                }
            )
        }
        XCTAssertEqual(upcoming.releases.map(\.item.id), ["show"])
        let releases = upcoming.homeReleases(now: day)
        let resolved = HomePresentationRow.resolve(rows: [], content: .init(), visibility: .default, upcoming: releases)
        upcoming.recordPresentation(resolved, releases: releases)
        upcoming.recordPresentation(resolved, releases: releases)
        func events(_ name: String, for id: UUID) throws -> [[String: Any]] {
            let scope = DiagnosticExportScope()
            let data = try JSONEncoder().encode(LibraryDiagnosticJournal.shared.export(scope: scope))
            let report = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let timeline = try XCTUnwrap(report[name] as? [String: Any])
            let entries = try XCTUnwrap(timeline["entries"] as? [[String: Any]])
            return entries.filter { $0["refresh"] as? String == scope.alias(for: id.uuidString) }
                .compactMap { $0["milestone"] as? [String: Any] }
        }
        let initial = try events("trackerHistory", for: refresh)
        XCTAssertEqual(initial.compactMap { $0["traktRead"] as? [String: Any] }.last?["mode"] as? String, "partial")
        XCTAssertEqual(initial.compactMap { $0["installed"] as? [String: Any] }.last?["observations"] as? Int, 250)
        let home = try events("continueWatching", for: refresh)
        XCTAssertTrue(home.contains { $0["matched"] != nil })
        let presentations = home.compactMap { $0["presentation"] as? [String: String] }
        XCTAssertEqual(presentations.map { $0["upcoming"] }, ["populated"])
        let calendar = try events("upcoming", for: refresh)
        for key in ["catalogRead", "scheduleResult", "published", "homeFilter"] {
            XCTAssertTrue(calendar.contains { $0[key] != nil }, key)
        }
        let activityReads = http.sentPaths.filter { $0 == "/sync/last_activities" }.count
        history.requestRefresh()
        try await wait { history.diagnosticRefresh != refresh }
        XCTAssertGreaterThan(http.sentPaths.filter { $0 == "/sync/last_activities" }.count, activityReads)
        let repeated = try events("trackerHistory", for: XCTUnwrap(history.diagnosticRefresh))
        XCTAssertEqual(repeated.compactMap { $0["traktRead"] as? [String: Any] }.last?["mode"] as? String, "cachedPartial")
        XCTAssertTrue(history.refreshFailed)
        XCTAssertEqual(http.sentPaths.filter { $0 == path + "/movies" }.count, 1)
        let connection = try XCTUnwrap(service.historyConnectionID)
        do {
            _ = try await service.historySnapshot(expectedConnectionID: connection)
            XCTFail("An incomplete Home read cannot authorize sync")
        } catch TrackerHistoryError.incompleteSnapshot {}
        XCTAssertEqual(http.sentPaths.filter { $0 == "/sync/playback" }.count, 1)
        history.requestRefresh(afterWriting: ["trakt"])
        try await wait { history.project(movie).resumePosition == 450 }
        XCTAssertTrue(history.refreshFailed)
        XCTAssertEqual(http.sentPaths.filter { $0 == path + "/movies" }.count, 3)
        XCTAssertEqual(http.sentPaths.filter { $0 == "/sync/playback" }.count, 3)
        let updated = history.project(movie)
        XCTAssertFalse(history.canDismiss(updated))
        history.requestRefresh(retryIncomplete: true)
        try await wait { !history.refreshFailed }
        let retry = try events("trackerHistory", for: XCTUnwrap(history.diagnosticRefresh))
        XCTAssertEqual(retry.compactMap { $0["admission"] as? [String: Any] }.last?["retry"] as? Bool, true)
        let read = try XCTUnwrap(retry.compactMap { $0["traktRead"] as? [String: Any] }.last)
        XCTAssertEqual(read["mode"] as? String, "complete")
        XCTAssertEqual(read["bypassPartial"] as? Bool, true)
        XCTAssertTrue(history.canDismiss(updated))
        XCTAssertNotNil(history.prepareUnwatch)
    }

    func testJellyfinRailMarkWatchedSurvivesChangingTraktTotalsAndReopening() async throws {
        let history = TrackerWatchHistory(enabled: true)
        let library = RecordingHTTPClient(), detail = RecordingHTTPClient()
        let session = UserSession(
            server: .init(id: "server", name: "Fixture", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")), provider: .jellyfin),
            userID: "viewer", userName: "Fixture", deviceID: "device", accessToken: "fixture"
        )
        let provider = JellyfinProvider(session: session, accountID: "a", trackerWatchHistory: history,
                                        http: library, interactiveHTTP: detail)
        detail.stub(pathSuffix: "/Items", json: """
            {"Items":[{"Id":"show","Name":"Show","Type":"Series","ProviderIds":{"Tmdb":"100"}}]}
            """)
        library.stub(pathSuffix: "/Items", json: """
            {"Items":[{"Id":"s","Name":"Season","Type":"Season","SeriesId":"show","IndexNumber":1}]}
            """)
        library.stub(pathSuffix: "/Shows/show/Episodes", json: """
            {"Items":[{"Id":"e","Name":"Episode","Type":"Episode","SeriesId":"show","SeasonId":"s",
            "ParentIndexNumber":1,"IndexNumber":2,"ProviderIds":{},"UserData":{"Played":false}}]}
            """)
        func openDetail() async -> ItemDetailViewModel {
            let model = ItemDetailViewModel(provider: provider, itemID: "show", sourceAccountID: "a",
                                            onlineTrailerResolver: { _ in [] })
            await model.load()
            await model.loadEpisodes(for: "s")
            return model
        }

        let http = RecordingHTTPClient()
        func page(_ count: Int, _ number: Int = 1, limit: Int = 250) -> [String: String] {
            ["X-Pagination-Page": String(number), "X-Pagination-Limit": String(limit),
             "X-Pagination-Item-Count": String(count), "X-Pagination-Page-Count": String((count + limit - 1) / limit)]
        }
        let old = "2026-01-01T12:00:00Z", new = "2026-01-02T12:00:00Z"
        func activity(_ stamp: String) -> String {
            """
            {"all":"\(stamp)","movies":{"watched_at":"\(old)","paused_at":"\(old)"},
             "episodes":{"watched_at":"\(stamp)","paused_at":"\(old)"}}
            """
        }
        func watch(_ id: Int, number: Int) -> String {
            """
            {"id":\(id),"type":"episode","watched_at":"\(number == 2 ? new : old)","action":"scrobble",
             "episode":{"season":1,"number":\(number),"ids":{"tmdb":\(198 + number)}},"show":{"ids":{"tmdb":100,"trakt":10}}}
            """
        }
        http.stub(pathSuffix: "/users/settings", json: #"{"user":{"username":"fixture"}}"#)
        http.stub(pathSuffix: "/sync/last_activities", json: activity(old))
        http.stub(pathSuffix: "/sync/last_activities", json: activity(old))
        http.stub(pathSuffix: "/sync/last_activities", json: activity(old))
        http.stub(pathSuffix: "/sync/last_activities", json: activity(new))
        http.stub(pathSuffix: "/sync/playback", json: "[]", headers: page(0, limit: 100))
        let first = "[" + (1...250).map { watch($0, number: 1) }.joined(separator: ",") + "]"
        http.stub(pathSuffix: "/users/me/history", json: first, headers: page(250))
        let last = "[\(watch(251, number: 2))]"
        http.stub(pathSuffix: "/users/me/history", json: first, headers: page(251))
        http.stub(pathSuffix: "/users/me/history", json: last, headers: page(251, 2))
        let service = TraktService(config: .init(clientID: "fixture"), http: http, tokenStore: InMemoryTraktTokenStore(
            tokens: .init(accessToken: "fixture", refreshToken: "fixture", expiresAt: .distantFuture, accountIdentity: "fixture")
        ), namespace: "rail-test")
        await service.refreshStatus()
        let admission = try XCTUnwrap(service.historyActivationID)
        let loader = TrackerWatchHistoryLoader(readers: [service]) { (history, "rail-test", true, true) }
        defer { withExtendedLifetime(loader) {} }
        try await wait { history.refreshFailed || history.observations.count == 250 }
        XCTAssertFalse(history.refreshFailed, "\(http.sentPaths)")
        let model = await openDetail()
        defer { model.suspendEnrichment() }
        let episode = try XCTUnwrap(model.episodes(for: "s")?.first)
        XCTAssertFalse(episode.isPlayed)

        http.stubEmpty(pathSuffix: "/scrobble/stop")
        http.stub(pathSuffix: "/users/me/watched/shows", json: "[]", headers: page(101, limit: 100))
        http.stub(pathSuffix: "/users/me/history/episodes", json: first, headers: page(255))
        http.stub(pathSuffix: "/users/me/history/episodes", json: last, headers: page(251, 2))
        let scrobbler = service.scrobbler
        let applier = AppShellWatchMutationApplier(
            resolveProvider: { _ in provider }, applyTrakt: { intent in
                try await scrobbler.scrobbleResult(item: intent.makeScrobbleItem(), progress: intent.progress, event: intent.playbackEvent)
            }, applySimkl: { _ in XCTFail() }, applyAniList: { _ in XCTFail() }, applyMAL: { _ in XCTFail() },
            trackerPlaybackAdmissions: { ["trakt": admission] }
        )
        let queue = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: applier,
                                         permitsSourceHistory: { false }, onTrackerHistoryChanged: { trackers in
            Task { @MainActor in history.requestRefresh(afterWriting: trackers) }
        })
        let handler = MediaItemActionCoordinator(
            providerResolver: { _ in provider }, primaryAccountID: { "a" }, crossServerWatchSyncEnabled: { true },
            trackerOnlyWatchHistory: { true }, trackerHistory: { history }, enqueueWatchMutation: { mutation in
                XCTAssertTrue(mutation.targets.isEmpty)
                Task { await queue.enqueue(mutation); await queue.drain() }
            }
        )
        let context = MediaItemActionContext(orderedSiblings: [episode])
        XCTAssertTrue(handler.actions(for: episode, context: context).contains(.markWatched))
        handler.perform(.markWatched, on: episode, context: context)
        try await wait { history.refreshFailed || model.episodes(for: "s")?.first?.isPlayed == true }
        let writes = http.sent.filter { $0.path == "/scrobble/stop" }
        XCTAssertEqual(writes.count, 1)
        let body = try XCTUnwrap(writes.first?.json)
        let show = try XCTUnwrap(body["show"] as? [String: Any])
        XCTAssertEqual((show["ids"] as? [String: Int])?["tmdb"], 100)
        let target = try XCTUnwrap(body["episode"] as? [String: Any])
        XCTAssertEqual(target["season"] as? Int, 1)
        XCTAssertEqual(target["number"] as? Int, 2)
        XCTAssertEqual(body["progress"] as? Int, 100)
        XCTAssertFalse(history.refreshFailed, "\(http.sentPaths)")
        XCTAssertEqual(model.episodes(for: "s")?.first?.isPlayed, true)
        let reopened = await openDetail()
        defer { reopened.suspendEnrichment() }
        XCTAssertEqual(reopened.episodes(for: "s")?.first?.isPlayed, true)
        XCTAssertFalse((library.sentPaths + detail.sentPaths).contains { $0.contains("PlayedItems") })
    }
    #endif

    func testSimklAnimeDisplayMapsOnlyExplicitSeasonRangesAndOffsets() throws {
        let mappings = try AnimeEpisodeMappings(data: Data("""
        {
          "$meta": {"schema_version":"3.0.3"},
          "anidb:69:R": {"tmdb_show:37854:s2":{"62-77":"1-16"}, "tvdb_show:81797:s5":{"62-69":"2-9"}},
          "tmdb_show:37854:s2": {"anidb:69:R":{"1-16":"62-77"}},
          "anidb:14444:R": {"tmdb_show:1429:s3":{"1-10":"13-22"}},
          "tmdb_show:1429:s3": {"anidb:14444:R":{"13-22":"1-10"}},
          "anidb:226:R": {"tmdb_show:34165:s2":{"1-13":"1-13"}, "tmdb_show:34165:s3":{"1-13":"1-13"}},
          "tmdb_show:34165:s2": {"anidb:226:R":{"1-13":"1-13"}},
          "tmdb_show:34165:s3": {"anidb:226:R":{"1-13":"1-13"}}
        }
        """.utf8))
        func watch(_ id: String, _ episode: Int, tmdb: String? = nil) throws -> TrackerHistoryObservation {
            let suffix = ":s1e\(episode)"
            var ids: [MediaIdentity] = [.external(source: "series-anidb" + suffix, value: id)]
            if let tmdb { ids.append(.external(source: "series-tmdb" + suffix, value: tmdb)) }
            return try .init(recordID: "anime/\(id)" + suffix, kind: .episode, identities: ids,
                             season: 1, episode: episode, requiresExactEpisodeIdentity: true, fact: .watched(at: nil))
        }
        let watches = try [watch("69", 62, tmdb: "37854"), watch("14444", 1)]
        let snapshot = try TrackerHistorySnapshot(trackerID: "simkl", connectionID: "test",
                                                  observations: watches, expectedCount: 2)
        let history = TrackerWatchHistory(enabled: true)
        history.install(.init([snapshot], animeAliases: try watches.compactMap(mappings.alias(for:))))
        XCTAssertEqual(history.observations, watches)
        var episode = MediaItem(id: "one", title: "Episode", kind: .episode, seasonNumber: 2, episodeNumber: 1,
                                providerIDs: ["SeriesTmdb": "37854"])
        XCTAssertTrue(history.project(episode).isPlayed)
        XCTAssertFalse(watches[0].matches(episode))
        episode.episodeNumber = 62
        XCTAssertTrue(history.project(episode).isPlayed)
        episode.seasonNumber = 1
        XCTAssertFalse(history.project(episode).isPlayed)
        let show = MediaItem(id: "show", title: "Show", catalogEpisodeCount: 100, kind: .series,
                             providerIDs: ["Tmdb": "37854"])
        XCTAssertEqual(history.project(show).playedPercentage, 0.01)
        episode.seasonNumber = 2
        episode.episodeNumber = 1
        episode.episodeOrdering = .dvd
        XCTAssertFalse(history.project(episode).isPlayed)
        episode.episodeOrdering = nil
        episode.providerIDs["SeriesTvdb"] = "999"
        XCTAssertFalse(history.project(episode).isPlayed)
        episode.providerIDs = ["SeriesTmdb": "1429"]
        episode.seasonNumber = 3
        XCTAssertFalse(history.project(episode).isPlayed)
        episode.episodeNumber = 13
        XCTAssertTrue(history.project(episode).isPlayed)
        XCTAssertNil(try mappings.alias(for: watch("69", 78)))
        XCTAssertNil(try mappings.alias(for: watch("69", 62, tmdb: "999")))
        XCTAssertNil(try mappings.alias(for: watch("226", 1)))
        history.replace(snapshots: [])
        XCTAssertFalse(history.project(episode).isPlayed)
    }

    func testSimklFinaleNeedsReciprocalSpecialRangeAndAgreeingAnchor() throws {
        func mapped(anchor: String = "36", reverse: String = "29-30") throws -> TrackerHistoryObservation? {
            let mappings = try AnimeEpisodeMappings(data: Data("""
            {
              "$meta":{"schema_version":"3.0.3"},
              "anidb:1:R":{"tmdb_show:1:s1":{"1":"1"}},
              "tmdb_show:1:s1":{"anidb:1:R":{"1":"1"}},
              "anidb:17303:R":{"tvdb_show:267440:s4":{"1-2":"29-30"},"tmdb_show:1429:s0":{"1":"\(anchor)"}},
              "tvdb_show:267440:s4":{"anidb:17303:R":{"29-30":"1-2"},"tmdb_show:1429:s0":{"29-30":"36-37"}},
              "tmdb_show:1429:s0":{"anidb:17303:R":{"\(anchor)":"1"},"tvdb_show:267440:s4":{"36-37":"\(reverse)"}}
            }
            """.utf8))
            return try mappings.alias(for: .init(
                recordID: "anime/finale:s1e2", kind: .episode,
                identities: [.external(source: "series-anidb:s1e2", value: "17303")],
                season: 1, episode: 2, requiresExactEpisodeIdentity: true, fact: .watched(at: nil)
            ))?.relative
        }
        let finale = try XCTUnwrap(mapped())
        XCTAssertEqual(finale.season, 0)
        XCTAssertEqual(finale.episode, 37)
        XCTAssertNil(try mapped(anchor: "35"))
        XCTAssertNil(try mapped(reverse: "28-29"))
    }

    func testListWritesRequireBothCatalogsToConfirmTheSameFirstSeasonNumber() throws {
        let mappings = try AnimeEpisodeMappings(data: Data("""
        {"$meta":{"schema_version":"3.0.3"},
         "anilist:10":{"tmdb_show:2:s1":{"1-23":"1-23"},"tvdb_show:3:s1":{"1-14":"1-14"}},
         "mal:20":{"tmdb_show:2:s1":{"1-23":"1-23"},"tvdb_show:3:s1":{"1-14":"1-14"}},
         "tmdb_show:2:s1":{"anilist:10":{"1-23":"1-23"},"mal:20":{"1-23":"1-23"}},
         "tvdb_show:3:s1":{"anilist:10":{"1-14":"1-14"},"mal:20":{"1-14":"2-15"}}}
        """.utf8))
        var episode = MediaItem(id: "e", title: "Episode", kind: .episode, seasonNumber: 1, episodeNumber: 14,
                                providerIDs: ["SeriesTmdb": "2", "SeriesTvdb": "3"])
        XCTAssertEqual(mappings.listItem(episode, for: .seriesAniList).providerIDs.providerID(.seriesAniList), "10")
        XCTAssertEqual(mappings.listItem(episode, for: .seriesMal).providerIDs, episode.providerIDs)
        let snapshot = try TrackerHistorySnapshot(trackerID: "anilist", connectionID: "viewer", observations: [
            .init(recordID: "list/10", kind: .series, identities: [.external(source: "anilist", value: "10")],
                  fact: .animeList(.init(status: .completed, episodesWatched: 23, repeats: nil, score: nil, updatedAt: nil)))
        ], expectedCount: 1)
        let history = TrackerWatchHistory(enabled: true)
        history.install(.init([snapshot], animeRanges: try mappings.listRanges(for: snapshot)))
        XCTAssertTrue(history.project(episode).isPlayed)
        episode.episodeOrdering = .aired
        XCTAssertTrue(history.project(episode).isPlayed)
        XCTAssertNil(history.project(episode).lastPlayedAt)
        episode.providerIDs.removeValue(forKey: "SeriesTvdb")
        XCTAssertFalse(history.project(episode).isPlayed)
        episode.providerIDs["SeriesTvdb"] = "3"
        episode.episodeNumber = 15
        XCTAssertFalse(history.project(episode).isPlayed)
        XCTAssertEqual(mappings.listItem(episode, for: .seriesAniList).providerIDs, episode.providerIDs)
        episode.episodeNumber = 1
        episode.providerIDs["series-tvdb"] = "8"
        XCTAssertEqual(mappings.listItem(episode, for: .seriesAniList).providerIDs, episode.providerIDs)
        episode.providerIDs.removeValue(forKey: "series-tvdb")
        episode.providerIDs["SeriesMal"] = "12"
        XCTAssertEqual(mappings.listItem(episode, for: .seriesAniList).providerIDs, episode.providerIDs)
    }

    func testListProgressUsesOnlyVerifiedSpansAndUnionsTrackerEvidence() async throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("""
        {"$meta":{"schema_version":"3.0.3"},
         "anilist:1":{"tmdb_show:2:s3":{"1-10":"13-22"},"tmdb_show:2:s4":{"11-15":"1-5"}},
         "mal:1":{"tmdb_show:2:s3":{"1-10":"13-22"},"tmdb_show:2:s1":{"1-10":"38-47"},
                  "tvdb_show:3:s3":{"1-10":"13-22"}},
         "tvdb_show:3:s3":{"mal:1":{"13-22":"1-10"}},
         "anidb:1:R":{"tmdb_show:2:s3":{"1-10":"13-22"}},
         "tmdb_show:2:s3":{"anilist:1":{"13-22":"1-10"},"mal:1":{"13-22":"1-10"},"anidb:1:R":{"13-22":"1-10"}},
         "tmdb_show:2:s1":{"mal:1":{"38-47":"1-10"}}}
        """.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let ani = Reader("anilist"), mal = Reader("myanimelist"), simkl = Reader("simkl")
        ani.progress = 3
        mal.progress = 5
        simkl.episode = 2
        let history = TrackerWatchHistory(enabled: true)
        let loader = TrackerWatchHistoryLoader(readers: [mal, simkl, ani], mappingStore: .init(file: file)) {
            (history, "p", true, true)
        }
        defer { withExtendedLifetime(loader) {} }
        func episode(_ number: Int, season: Int = 3) -> MediaItem {
            history.project(MediaItem(id: "e", title: "Episode", kind: .episode, seasonNumber: season,
                                      episodeNumber: number, providerIDs: ["SeriesTmdb": "2"]))
        }
        try await wait { episode(17).isPlayed }
        XCTAssertEqual(history.observations.count, 3)
        XCTAssertFalse(episode(12).isPlayed)
        XCTAssertFalse(episode(18).isPlayed)
        XCTAssertFalse(episode(38, season: 1).isPlayed)
        var combined = episode(1, season: 1)
        combined.providerIDs["SeriesAniList"] = "1"
        XCTAssertFalse(history.project(combined).isPlayed)
        XCTAssertNil(episode(17).lastPlayedAt)
        let show = MediaItem(id: "s", title: "Series", catalogEpisodeCount: 20, kind: .series, providerIDs: ["Tmdb": "2"])
        XCTAssertEqual(history.project(show).playedPercentage, 0.25)
        var conflict = episode(17)
        conflict.providerIDs["SeriesTvdb"] = "4"
        XCTAssertFalse(history.project(conflict).isPlayed)
        mal.setTrackerEnabled(false)
        try await wait { history.observations.count == 2 && episode(15).isPlayed }
        XCTAssertFalse(episode(16).isPlayed)
        ani.progress = 12
        history.requestRefresh()
        try await wait { episode(22).isPlayed }
        XCTAssertFalse(episode(1, season: 4).isPlayed)
        ani.progress = 0
        history.requestRefresh()
        try await wait { !episode(13).isPlayed }
        XCTAssertTrue(episode(14).isPlayed)
    }

    func testSplitSpecialAndMissingDirectListLinksRequireReciprocalEvidence() throws {
        let mappings = try AnimeEpisodeMappings(data: Data("""
        {"$meta":{"schema_version":"3.0.3"},
         "anilist:1":{"tmdb_show:2:s0":{"1":"37"},"tvdb_show:3:s4":{"1":"30"}},
         "tvdb_show:3:s4":{"anilist:1":{"30":"1"},"tmdb_show:2:s0":{"29-30":"36-37"}},
         "tmdb_show:2:s0":{"anilist:1":{"37":"1"},"tvdb_show:3:s4":{"36-37":"29-30"}},
         "anilist:2":{"anidb:4:R":{"1-12":"1-12"},"mal:5":{"1-12":"1-12"}},
         "anilist:3":{"anidb:4:R":{"1-12":"1-12"},"mal:5":{"1-12":"1-12"}},
         "anidb:4:R":{"anilist:2":{"1-12":"1-12"},"tmdb_show:6:s1":{"1-12":"1-12"}},
         "mal:5":{"anilist:2":{"1-12":"1-12"},"tmdb_show:6:s1":{"1-12":"1-12"}},
         "tmdb_show:6:s1":{"mal:5":{"1-12":"1-12"},"anidb:4:R":{"1-12":"1-12"}}}
        """.utf8))
        func projected(_ id: String, tmdb: String, season: Int, episode: Int) throws -> Bool {
            let snapshot = try TrackerHistorySnapshot(trackerID: "anilist", connectionID: "a", observations: [
                .init(recordID: "list/1", kind: .series, identities: [.external(source: "anilist", value: id)],
                      fact: .animeList(.init(status: .completed, episodesWatched: 1, repeats: nil, score: nil, updatedAt: nil)))
            ], expectedCount: 1)
            let history = TrackerWatchHistory(enabled: true)
            history.install(.init([snapshot], animeRanges: try mappings.listRanges(for: snapshot)))
            var show = MediaItem(id: "s", title: "Show", kind: .series, providerIDs: ["Tmdb": tmdb, "AniList": id])
            show.catalogEpisodeCount = 10
            if id != "3" {
                let series = history.project(show)
                XCTAssertTrue(series.hasBeenPlayed)
                XCTAssertFalse(series.isPlayed)
                XCTAssertEqual(series.playedPercentage, season == 0 ? nil : 0.1)
                XCTAssertEqual(series.librarySortValues?.episodeWatchRollup, season > 0)
            }
            return history.project(MediaItem(id: "e", title: "Episode", kind: .episode, seasonNumber: season,
                                             episodeNumber: episode, providerIDs: ["SeriesTmdb": tmdb])).isPlayed
        }
        XCTAssertTrue(try projected("1", tmdb: "2", season: 0, episode: 37))
        XCTAssertFalse(try projected("1", tmdb: "2", season: 0, episode: 36))
        XCTAssertTrue(try projected("2", tmdb: "6", season: 1, episode: 1))
        XCTAssertFalse(try projected("3", tmdb: "6", season: 1, episode: 1))
    }

    func testRateLimitedAnimeReaderKeepsEvidenceWithoutRepeatingTheWalk() async throws {
        let reader = Reader("anilist")
        let history = TrackerWatchHistory(enabled: true)
        let loader = TrackerWatchHistoryLoader(readers: [reader]) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        try await wait { history.observations.count == 1 }
        reader.limited = true
        history.requestRefresh()
        try await wait { history.refreshFailed }
        reader.limited = false
        history.refreshFailed = false
        history.requestRefresh()
        try await wait { history.refreshFailed || reader.attempts > 2 }
        XCTAssertEqual(reader.attempts, 2)
        XCTAssertEqual(history.observations.count, 1)
        reader.historyConnectionID = "new"
        try await wait { reader.attempts == 3 && !history.refreshFailed }
    }

    func testCachedAnimePublishesOnceAndRefreshRechecksEvidenceAndAuthority() async throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("""
        {"$meta":{"schema_version":"3.0.3"},
         "anidb:1:R":{"tmdb_show:2:s2":{"1-12":"1-12"}},
         "tmdb_show:2:s2":{"anidb:1:R":{"1-12":"1-12"}}}
        """.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = Reader("simkl")
        reader.episode = 1
        let history = TrackerWatchHistory(enabled: true)
        let loader = TrackerWatchHistoryLoader(readers: [reader], mappingStore: .init(file: file)) {
            (history, "p", true, true)
        }
        defer { withExtendedLifetime(loader) {} }
        let first = MediaItem(id: "e", title: "Episode", kind: .episode, seasonNumber: 2, episodeNumber: 1,
                              providerIDs: ["SeriesTmdb": "2"])
        try await wait { history.project(first).isPlayed }
        XCTAssertEqual(history.revision, 1)

        reader.fails = true
        history.requestRefresh()
        try await wait { history.refreshFailed }
        reader.fails = false
        history.requestRefresh()
        try await wait { !history.refreshFailed }
        XCTAssertEqual(history.revision, 1)
        XCTAssertTrue(history.project(first).isPlayed)

        reader.episode = 2
        history.requestRefresh()
        try await wait { history.revision == 2 }
        XCTAssertFalse(history.project(first).isPlayed)
        var second = first
        second.episodeNumber = 2
        XCTAssertTrue(history.project(second).isPlayed)
        history.setEnabled(false)
        history.setEnabled(true)
        try await wait { history.project(second).isPlayed }
        reader.setTrackerEnabled(false)
        try await wait { history.observations.isEmpty }
        XCTAssertFalse(history.project(second).isPlayed)
    }

    #if SWIFT_PACKAGE
    func testTraktDenialWithdrawsCachedWatchingButNotIndependentInterests() async throws {
        for status in [401, 403] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "/users/settings", json: #"{"user":{"username":"fixture"}}"#)
            http.stub(pathSuffix: "/sync/last_activities", json: "{}", status: status)
            let service = TraktService(config: .init(clientID: "fixture"), http: http, tokenStore: InMemoryTraktTokenStore(
                tokens: .init(accessToken: "fixture", refreshToken: "fixture", expiresAt: .distantFuture, accountIdentity: "fixture")
            ), namespace: "denial-test")
            await service.refreshStatus()
            let history = TrackerWatchHistory(enabled: true)
            let loader = TrackerWatchHistoryLoader(readers: [service]) { (history, "denial-test", true, true) }
            defer { withExtendedLifetime(loader) {} }
            try await wait { history.refreshFailed && !history.preparingSnapshot }
            let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let cache = UpcomingFeedCache(directory: directory)
            let scope = try XCTUnwrap(history.upcomingCacheScope)
            let releases = ["watching", "saved"].map { id in
                UpcomingRelease(id: id, titleKey: id, item: MediaItem(id: id, title: id, kind: .series).taggingSource("server"),
                                date: .now, datePrecision: .dateOnly, kind: .episode,
                                interests: id == "saved" ? [.watching, .watchlist] : [.watching], episodes: [])
            }
            await cache.save(releases: releases, failedSourceCount: 0, scope: scope, namespace: nil, savedAt: .now)
            let model = UpcomingFeedModel(cache: cache)
            model.trackerHistory = history
            await model.refresh(scope: "viewer", namespace: nil, cacheScope: scope, isCurrent: { true }) {
                let visible = await model.visibleReleases
                XCTAssertEqual(visible.map(\.id), ["saved"])
                XCTAssertEqual(visible.first?.interests, [.watchlist])
                throw CancellationError()
            }
            let cached = await cache.load(scope: scope, namespace: nil)
            XCTAssertEqual(cached?.releases.map(\.id), ["saved"])
            XCTAssertEqual(cached?.releases.first?.interests, [.watchlist])
            XCTAssertNil(model.confirmedReleases)
        }
    }
    #endif

    func testDeniedTrackerWithdrawsItsHistoryWithoutDroppingOtherTrackers() async throws {
        let trakt = Reader("trakt"), peer = Reader("peer")
        let history = TrackerWatchHistory(enabled: true)
        let loader = TrackerWatchHistoryLoader(readers: [trakt, peer]) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        try await wait { history.observations.count == 2 }
        let viewer = history.viewerScope
        trakt.denied = true
        history.requestRefresh()
        try await wait { history.refreshFailed }
        XCTAssertEqual(history.observations.map(\.recordID), ["peer"])
        XCTAssertNotEqual(history.viewerScope, viewer)
        trakt.denied = false
        history.requestRefresh()
        try await wait { !history.refreshFailed }
        XCTAssertEqual(Set(history.observations.map(\.recordID)), ["trakt", "peer"])
    }

    func testFailedRefreshKeepsOnlyStillAuthorizedConnections() async throws {
        let a = Reader("a"), b = Reader("b")
        let history = TrackerWatchHistory(enabled: false)
        let loader = TrackerWatchHistoryLoader(readers: [a, b]) { (history, "p", true, true) }
        defer { withExtendedLifetime(loader) {} }
        XCTAssertEqual(a.attempts + b.attempts, 0)
        history.setEnabled(true)
        try await wait { history.observations.count == 2 }
        b.fails = true
        history.requestRefresh()
        try await wait { history.refreshFailed }
        XCTAssertEqual(Set(history.observations.map(\.recordID)), ["a", "b"])
        b.historyConnectionID = "replacement"
        try await wait { history.observations.map(\.recordID) == ["a"] }
        a.setTrackerEnabled(false)
        try await wait { history.observations.isEmpty }
        b.historyConnectionID = nil
        try await wait { !history.refreshFailed }
        XCTAssertTrue(history.enabled)
    }
}
