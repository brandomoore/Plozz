import CoreModels
import FeatureHomeCore
import Observation
import ProviderJellyfin
import TraktService
import XCTest
@testable import AppRuntime
@testable import TestSupportNetworking
@testable import TrackerRuntime

@MainActor
final class TrackerWatchHistoryLoaderTests: XCTestCase {
    @Observable fileprivate final class Reader: TrackerHistorySyncReading {
        let historySyncTrackerID: String
        let historySyncNamespace: String? = "p"
        var historyActivationID: String? = "active"
        var historyConnectionID: String? = "first"
        var trackerEnabled: Bool { historyActivationID != nil }
        var onHistorySyncDisconnect: (@MainActor () throws -> Void)?
        var fails = false
        var attempts = 0

        init(_ name: String) { historySyncTrackerID = name }
        func setTrackerEnabled(_ enabled: Bool) { historyActivationID = enabled ? "active" : nil }
        func historySnapshot(expectedConnectionID: String) async throws -> TrackerHistorySnapshot {
            attempts += 1
            guard !fails else { throw TrackerHistoryError.incompleteSnapshot }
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
                                         permitsSourceHistory: { false }, onTrackerHistoryChanged: {
            Task { @MainActor in history.requestRefresh(afterWrite: true) }
        })
        let handler = MediaItemActionCoordinator(
            providerResolver: { _ in provider }, primaryAccountID: { "a" }, crossServerWatchSyncEnabled: { true },
            trackerOnlyWatchHistory: { true }, enqueueWatchMutation: { mutation in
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
