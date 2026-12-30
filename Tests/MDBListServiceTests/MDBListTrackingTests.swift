import CoreModels
import CoreTrackerAuth
import Foundation
import XCTest
@testable import MDBListService
@testable import TestSupportNetworking

final class MDBListTrackingTests: XCTestCase {
    private let episode = MediaItem(id: "server-id", title: "Test", kind: .episode,
                                    seasonNumber: 2, episodeNumber: 3, episodeOrdering: .tmdb,
                                    providerIDs: ["SeriesTmdb": "42", "Tmdb": "321"])

    func testLiveProgressUsesShowCoordinatesAndNeverDuplicatesCompletion() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/scrobble/start", json: #"{"action":"start"}"#)
        http.stub(pathSuffix: "/scrobble/pause", json: #"{"action":"pause"}"#)
        let scrobbler = MDBListScrobbler(client: .init(http: http, accessToken: "fixture"), resolve: nil) {}
        await scrobbler.scrobble(item: episode, progress: 10, event: .start)
        await scrobbler.scrobble(item: episode, progress: 11, event: .progress)
        await scrobbler.scrobble(item: episode, progress: 65, event: .progress)
        await scrobbler.scrobble(item: episode, progress: 82, event: .pause)
        await scrobbler.scrobble(item: episode, progress: 82, event: .unpause)
        await scrobbler.scrobble(item: episode, progress: 90, event: .pause)
        await scrobbler.scrobble(item: episode, progress: 100, event: .stop)
        XCTAssertEqual(http.sentPaths, ["/scrobble/start", "/scrobble/start", "/scrobble/pause", "/scrobble/start"])
        for request in http.sent {
            XCTAssertEqual(request.queryItems, [.init(name: "min_progress", value: "90")])
            let show = try XCTUnwrap(request.json?["show"] as? [String: Any])
            XCTAssertEqual(show["ids"] as? [String: Int], ["tmdb": 42])
            XCTAssertEqual(show["season"] as? Int, 2)
            XCTAssertEqual(show["episode"] as? Int, 3)
        }
    }

    func testLiveQuotaBackoffAlsoCoversLifecycleEvents() async {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/scrobble/start", json: "{}", status: 429, headers: ["Retry-After": "300"])
        let scrobbler = MDBListScrobbler(client: .init(http: http, accessToken: "fixture"), resolve: nil) {}
        await scrobbler.scrobble(item: episode, progress: 10, event: .start)
        await scrobbler.scrobble(item: episode, progress: 30, event: .pause)
        XCTAssertEqual(http.sentPaths, ["/scrobble/start"])
    }

    func testEpisodeWatchUsesExactIDAndStableTimeEvenWhenNumberingDiffers() async throws {
        var item = episode
        item.episodeOrdering = .dvd
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/watched", json: #"{"plays":[{"type":"episode","added":false}]}"#)
        http.stub(pathSuffix: "/sync/watched/remove", json: #"{"deleted":{"episodes":1}}"#)
        let client = MDBListClient(http: http, accessToken: "fixture")
        let target = try XCTUnwrap(MDBListHistoryExportTarget(item: item))
        let canScrobble = try await target.canScrobble(resolve: nil)
        XCTAssertFalse(canScrobble)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        try await client.setWatched(true, target: target, at: date)
        try await client.setWatched(false, target: target, at: nil)
        let play = try XCTUnwrap((http.sent.first?.json?["episodes"] as? [[String: Any]])?.first)
        XCTAssertEqual(play["ids"] as? [String: Int], ["tmdb": 321])
        XCTAssertEqual(play["watched_at"] as? String, date.ISO8601Format(.init(includingFractionalSeconds: true)))
        XCTAssertNil(http.sent.last?.json?["shows"])
        item.providerIDs["Tmdb"] = "42"
        XCTAssertNil(MDBListHistoryExportTarget(item: item))
        item = episode
        item.episodeNumberEnd = 4
        XCTAssertNil(MDBListHistoryExportTarget(item: item))
    }

    func testActivityChangeDuringReadDiscardsMixedHistoryAndRetriesOnce() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let reader = MDBListHistoryReader()
        let first = #"{"server_time":"2026-12-12T00:00:00Z","journal_at":"2026-12-11T00:00:00Z"}"#
        let second = #"{"server_time":"2026-12-13T00:00:00Z","journal_at":"2026-12-12T00:00:00Z"}"#
        for activity in [first, second, second, second] {
            http.stub(pathSuffix: "/sync/last_activities", json: activity)
        }
        for id in [42, 43] {
            http.stub(pathSuffix: "/sync/watched", json: """
            {"movies":[{"movie":{"ids":{"tmdb":\(id)}}}],"pagination":{}}
            """)
            http.stub(pathSuffix: "/sync/watched", json: #"{"episodes":[],"pagination":{}}"#)
            http.stub(pathSuffix: "/sync/playback", json: "[]")
        }
        let snapshot = try await reader.snapshot(client: client, connectionID: "grant")
        XCTAssertEqual(snapshot.observations.map(\.recordID), ["watch/movie/43"])
    }

    func testExpiredJournalFallsBackToFullSnapshotAndRejectsIncompletePagination() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let reader = MDBListHistoryReader()
        let first = #"{"server_time":"2026-12-12T00:00:00Z","journal_at":"2026-12-11T00:00:00Z"}"#
        let changed = #"{"server_time":"2026-12-13T00:00:00Z","journal_at":"2026-12-12T00:00:00Z"}"#
        for activity in [first, first, changed] { http.stub(pathSuffix: "/sync/last_activities", json: activity) }
        http.stub(pathSuffix: "/sync/watched", json: #"{"movies":[],"pagination":{}}"#)
        http.stub(pathSuffix: "/sync/watched", json: #"{"episodes":[],"pagination":{}}"#)
        http.stub(pathSuffix: "/sync/playback", json: "[]")
        http.stub(pathSuffix: "/sync/journal", json: #"{"requires_full_sync":true,"reason":"sync_window_expired"}"#)
        http.stub(pathSuffix: "/sync/watched", json: #"{"movies":[],"pagination":{"has_more":true}}"#)
        _ = try await reader.snapshot(client: client, connectionID: "grant")
        do {
            _ = try await reader.snapshot(client: client, connectionID: "grant")
            XCTFail("A truncated full sync must not replace the baseline")
        } catch TrackerHistoryError.incompleteSnapshot {}
        XCTAssertEqual(Array(http.sentPaths.suffix(2)), ["/sync/journal", "/sync/watched"])
    }

    func testChangedWatchesWithoutANewerJournalRequireFullHistory() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let reader = MDBListHistoryReader()
        for day in ["12", "13"] {
            let activity = """
            {"server_time":"2026-12-\(day)T12:00:00Z","watched_at":"2026-12-\(day)T10:00:00Z",
             "journal_at":"2026-12-11T00:00:00Z"}
            """
            for _ in 0..<2 { http.stub(pathSuffix: "/sync/last_activities", json: activity) }
            http.stub(pathSuffix: "/sync/watched", json: """
            {"movies":[{"movie":{"ids":{"tmdb":\(day)}}}],"pagination":{}}
            """)
            http.stub(pathSuffix: "/sync/watched", json: #"{"episodes":[],"pagination":{}}"#)
        }
        http.stub(pathSuffix: "/sync/playback", json: "[]")
        _ = try await reader.snapshot(client: client, connectionID: "grant")
        let fresh = try await reader.snapshot(client: client, connectionID: "grant")
        XCTAssertEqual(fresh.observations.map(\.recordID), ["watch/movie/13"])
        XCTAssertFalse(http.sentPaths.contains("/sync/journal"))
    }

    func testPaginatedHistoryUsesServerCursorAndRetractsJournalRemovals() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = TrackerHistoryBaseline(directory: directory, tracker: "mdblist", namespace: "profile",
                                          grant: "grant", admission: "active")
        let first = #"{"server_time":"2026-12-12T00:00:00Z","journal_at":"2026-12-11T00:00:00Z"}"#
        let second = #"{"server_time":"2026-12-13T00:00:00Z","journal_at":"2026-12-12T00:00:00Z"}"#
        for activity in [first, first, second, second] {
            http.stub(pathSuffix: "/sync/last_activities", json: activity)
        }
        http.stub(pathSuffix: "/sync/watched", json: """
        {"movies":[{"movie":{"ids":{"tmdb":42}},"last_watched_at":"2026-12-10T00:00:00Z"}],
         "pagination":{"next_cursor":"second-page","total":2}}
        """)
        http.stub(pathSuffix: "/sync/watched", json: """
        {"movies":[{"movie":{"ids":{"tmdb":43}},"watched_at":"2026-12-09T00:00:00Z"}],"pagination":{"total":2}}
        """)
        http.stub(pathSuffix: "/sync/watched", json: """
        {"episodes":[{"episode":{"season":2,"number":3,"show":{"ids":{"tmdb":42}},"ids":{"tmdb":321}},
          "last_watched_at":"2026-12-10T00:00:00.123Z"}],"pagination":{}}
        """)
        http.stub(pathSuffix: "/sync/playback", json: """
        [{"type":"movie","movie":{"ids":{"tmdb":44}},"progress":68.25,"paused_at":"2026-12-11T00:00:00Z"}]
        """)
        http.stub(pathSuffix: "/sync/journal", json: """
        {"journal":[{"category":"watched","item_type":"movie","ids":{"tmdb":42},"status":"removed"}],
         "pagination":{"has_more":false}}
        """)
        let baseline = try await MDBListHistoryReader().snapshot(client: client, connectionID: "grant", disk: disk)
        XCTAssertEqual(baseline.observations.count, 4)
        XCTAssertTrue(baseline.observations.contains { $0.matches(episode) })
        XCTAssertTrue(http.sent[2].queryItems.contains(.init(name: "cursor", value: "second-page")))
        let changed = try await MDBListHistoryReader().snapshot(client: client, connectionID: "grant", disk: disk)
        XCTAssertEqual(changed.observations.count, 3)
        XCTAssertTrue(changed.observations.contains { $0.matches(episode) })
        XCTAssertEqual(http.sentPaths.filter { $0 == "/sync/watched" }.count, 3)
        XCTAssertEqual(http.sentPaths.filter { $0 == "/sync/playback" }.count, 2)
        XCTAssertFalse(changed.observations.contains { $0.recordID == "watch/movie/42" })
        XCTAssertTrue(http.sent.first { $0.path == "/sync/journal" }?.queryItems.contains(
            .init(name: "since", value: "2026-12-12T00:00:00Z")
        ) == true)
    }

    @MainActor
    func testTrackerUnwatchTargetsOneDatedEpisodeAndRequiresLivePermission() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/user", json: #"{"username":"viewer"}"#)
        let tokens = InMemoryTrackerTokenStore(tokens: .init(
            accessToken: "fixture", refreshToken: "refresh", expiresAt: .distantFuture,
            accountIdentity: "grant", clientID: "browser-app"
        ))
        let service = MDBListService(config: .init(pkceClientID: "browser-app"), http: http,
                                     tokenStore: tokens, coordinator: .init(), defaults: defaults)
        await service.refreshStatus()
        service.setTrackingEnabled(true)
        let watch = try TrackerHistoryObservation(recordID: "watch/episode/42/2/3", kind: .episode,
            identities: [.external(source: "series-tmdb:s2e3", value: "42"), .external(source: "tmdb:s2e3", value: "321")],
            season: 2, episode: 3, requiresExactEpisodeIdentity: true, fact: .watched(at: Date(timeIntervalSince1970: 1)))
        http.stub(pathSuffix: "/sync/watched/remove", json: #"{"deleted":{"episodes":1}}"#)
        http.stub(pathSuffix: "/sync/watched/remove", json: #"{"removed":{"movies":0,"shows":0,"seasons":0,"episodes":1}}"#)
        http.stub(pathSuffix: "/sync/watched/remove", json: #"{"removed":{"episodes":0}}"#)
        http.stub(pathSuffix: "/sync/watched/remove", json: #"{"removed":{"episodes":1},"deleted":{"episodes":0}}"#)
        try await service.removeWatches([watch], for: episode) {}
        let entry = try XCTUnwrap((http.sent.last?.json?["episodes"] as? [[String: Any]])?.first)
        XCTAssertEqual(entry["ids"] as? [String: Int], ["tmdb": 321])
        do {
            try await service.removeWatches([watch], for: episode) { throw TrackerHistoryError.scopeChanged }
            XCTFail("Revoked permission")
        } catch TrackerHistoryError.scopeChanged {}
        XCTAssertEqual(http.sentPaths, ["/user", "/sync/watched/remove"])
        try await service.removeWatches([watch], for: episode) {}
        do {
            try await service.removeWatches([watch], for: episode) {}
            XCTFail("No deletion was acknowledged")
        } catch AppError.invalidResponse {}
        do {
            try await service.removeWatches([watch], for: episode) {}
            XCTFail("Contradictory deletion counts")
        } catch AppError.invalidResponse {}
    }

    @MainActor
    func testReenabledGrantCannotReplayOldPlaybackOrWatchlistActions() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/user", json: #"{"username":"viewer"}"#)
        let tokens = InMemoryTrackerTokenStore(tokens: .init(
            accessToken: "fixture", refreshToken: "refresh", expiresAt: .distantFuture,
            accountIdentity: "grant", clientID: "browser-app"
        ))
        let service = MDBListService(config: .init(pkceClientID: "browser-app"), http: http,
                                     tokenStore: tokens, coordinator: .init(), defaults: defaults)
        await service.refreshStatus()
        XCTAssertNil(service.watchlistDestination)
        XCTAssertNil(service.playbackScrobbler())
        service.setTrackingEnabled(true)
        service.setWatchlistEnabled(true)
        let destination = try XCTUnwrap(service.watchlistDestination)
        let scrobbler = try XCTUnwrap(service.playbackScrobbler())
        let edit = try XCTUnwrap(service.historyEdit(item: episode, watched: true, at: Date()))
        service.setTrackingEnabled(false)
        service.setWatchlistEnabled(false)
        service.setTrackingEnabled(true)
        service.setWatchlistEnabled(true)
        await scrobbler.scrobble(item: episode, progress: 10, event: .start)
        do { try await service.applyHistoryEdit(edit); XCTFail("Old grant was accepted") }
        catch TrackerPlaybackDeliveryError.connectionChanged {}
        do { _ = try await destination.fetchEntries(); XCTFail("Old destination remained authorized") }
        catch WatchlistDestinationError.authenticationRequired {}
        XCTAssertEqual(http.sentPaths, ["/user"])
    }

    func testWatchlistPaginatesMixedKindsAndRechecksAmbiguousRemovals() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let destination = MDBListWatchlistDestination(client: client, scope: "grant") {}
        http.stub(pathSuffix: "/watchlist/items", json: """
        {"movies":[{"id":1,"mediatype":"movie","title":"Movie"}],"shows":[],"pagination":{"next_cursor":"page2"}}
        """)
        http.stub(pathSuffix: "/watchlist/items", json: """
        {"movies":[],"shows":[{"id":1,"mediatype":"show","title":"Series"}],"pagination":{}}
        """)
        http.stub(pathSuffix: "/watchlist/items/remove", json: #"{"removed":0}"#)
        http.stub(pathSuffix: "/watchlist/items", json: #"{"movies":[],"shows":[],"pagination":{}}"#)
        let entries = try await destination.fetchEntries()
        XCTAssertEqual(entries.map(\.kind), [.movie, .series])
        XCTAssertTrue(http.sent[1].queryItems.contains(.init(name: "cursor", value: "page2")))
        try await destination.apply(.absent, to: entries[1].binding)
        XCTAssertEqual(Array(http.sentPaths.suffix(2)), ["/watchlist/items/remove", "/watchlist/items"])
        XCTAssertNil(http.sent[2].json?["movies"])
        XCTAssertNotNil(http.sent[2].json?["shows"])
    }
}
