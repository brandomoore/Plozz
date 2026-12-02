@testable import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import MALService
@testable import TestSupportNetworking

/// MyAnimeList's half of the universal watchlist.
final class MALWatchlistDestinationTests: XCTestCase {
    private func makeDestination(
        http: RecordingHTTPClient,
        tokens: MALTokens? = MALTokens(
            accessToken: "acc",
            refreshToken: "ref",
            // A concrete date, not `.distantFuture`: subtracting the refresh
            // margin from that overflows and reads as already expired.
            expiresAt: Date().addingTimeInterval(3_600)
        )
    ) -> MALWatchlistDestination {
        MALWatchlistDestination(
            config: MALConfig(clientID: "id"),
            http: http,
            tokenStore: InMemoryMALTokenStore(tokens: tokens)
        )
    }

    private func target(
        kind: MediaItemKind,
        _ ids: [(WatchlistExternalID.Namespace, String)]
    ) throws -> WatchlistMutationTarget {
        try XCTUnwrap(WatchlistMutationTarget(
            aliasID: MediaAliasID(UUID()),
            kind: kind,
            externalIDs: ids.compactMap {
                WatchlistExternalID(namespace: $0.0, value: $0.1)
            },
            validatedBindings: []
        ))
    }

    // MARK: - What it declines

    func testTitleWithNoMALIdentityDoesNotResolve() async throws {
        let destination = makeDestination(http: RecordingHTTPClient())
        let dune = try target(kind: .series, [(.imdb, "tt1160419")])

        let resolved = try await destination.resolve(dune)
        XCTAssertNil(resolved)
    }

    /// An AniList id resolves, because `AnimeIDMapper` can translate it — the
    /// same keyless, cached lookup the scrobbler uses. The guard against putting
    /// the wrong show on someone's list lives at WRITE time instead: a title the
    /// mapper cannot translate fails permanently rather than being guessed at.
    func testAniListIdentityResolvesViaTranslation() async throws {
        let destination = makeDestination(http: RecordingHTTPClient())
        let frieren = try target(kind: .series, [(.aniList, "154587")])

        let resolved = try await destination.resolve(frieren)
        XCTAssertEqual(resolved?.opaqueValue, "series|aniList|154587")
    }

    func testSeriesWithAMALIdentityResolves() async throws {
        let destination = makeDestination(http: RecordingHTTPClient())
        let frieren = try target(kind: .series, [(.tvdb, "424536"), (.myAnimeList, "52991")])

        let binding = try await destination.resolve(frieren)

        XCTAssertEqual(binding?.opaqueValue, "series|myAnimeList|52991")
    }

    // MARK: - Writing

    private func stubDetail(
        _ http: RecordingHTTPClient, status: String? = nil, progress: Int = 0, rewatching: Bool = false,
        type: String = "tv"
    ) {
        let entry = status.map {
            #"{"status":"\#($0)","is_rewatching":\#(rewatching),"num_episodes_watched":\#(progress)}"#
        } ?? "null"
        http.stub(pathSuffix: "/users/@me", json: #"{"id":7}"#)
        http.stub(pathSuffix: "/anime/52991", json:
            #"{"id":52991,"media_type":"\#(type)","num_episodes":12,"my_list_status":\#(entry)}"#)
    }

    private func apply(_ state: WatchlistDesiredState, http: RecordingHTTPClient) async throws {
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(destinationID: destination.id, opaqueValue: "series|myAnimeList|52991"))
        try await destination.apply(state, to: binding)
    }

    func testProtectedEntriesSurviveAddsAndRemovalTombstones() async throws {
        for (status, rewatching) in [
            ("watching", false), ("completed", false), ("on_hold", false), ("dropped", false), ("plan_to_watch", true)
        ] {
            let http = RecordingHTTPClient()
            stubDetail(http, status: status, progress: 10, rewatching: rewatching)
            let destination = makeDestination(http: http)
            let binding = try XCTUnwrap(WatchlistDestinationBinding(destinationID: destination.id, opaqueValue: "series|myAnimeList|52991"))
            let outcome = try await destination.applyReportingMembership(.present, to: binding, expectedReconciliationScope: destination.reconciliationScope)
            XCTAssertEqual(outcome, .preservedNonMember)
            try await apply(.absent, http: http)
            XCTAssertFalse(http.sentPaths.contains { $0.hasSuffix("/my_list_status") })
        }
    }

    func testReplayOfAddAfterViewerCompletedTitleDoesNotRecreatePlan() async throws {
        let http = RecordingHTTPClient()
        stubDetail(http)
        stubDetail(http, status: "completed", progress: 12)
        http.stub(pathSuffix: "/my_list_status", json: #"{"status":"plan_to_watch","is_rewatching":false}"#)
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(destinationID: destination.id, opaqueValue: "series|myAnimeList|52991"))
        try await destination.apply(.present, to: binding)
        try await destination.apply(.present, to: binding)
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/my_list_status") }.count, 1)
    }

    func testOmittedEntryWithIncompleteFallbackOrMissingRewatchFlagCannotAuthorizeDelete() async {
        for rows in [
            #"{"data":[]}"#,
            #"{"data":[{"node":{"id":52991,"media_type":"tv"},"list_status":{"status":"plan_to_watch"}}],"paging":{}}"#
        ] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "/users/@me", json: #"{"id":7}"#)
            http.stub(pathSuffix: "/anime/52991", json: #"{"id":52991,"media_type":"tv"}"#)
            http.stub(pathSuffix: "/users/@me/animelist", json: rows)
            do { try await apply(.absent, http: http); XCTFail("Accepted partial list evidence") } catch {}
            XCTAssertFalse(http.sentPaths.contains { $0.hasSuffix("/my_list_status") })
        }
    }

    private func play(http: RecordingHTTPClient, episode: Int?, season: Int = 1, order: EpisodeOrdering? = nil) async throws {
        let scrobbler = MALScrobbler(
            config: .init(clientID: "id"), http: http,
            tokenStore: InMemoryMALTokenStore(tokens: .init(
                accessToken: "fixture", refreshToken: "fixture", expiresAt: Date().addingTimeInterval(3600)
            ))
        )
        try await scrobbler.scrobbleResult(item: .init(
            id: "fixture", title: "Fixture", kind: episode == nil ? .movie : .episode,
            seasonNumber: season, episodeNumber: episode, episodeOrdering: order, providerIDs: ["Mal": "52991"]
        ), progress: 100, event: .stop)
    }

    func testPlaybackDoesNotRewindOrGuessSeasonOffsets() async throws {
        for (status, rewatching) in [("watching", false), ("completed", false), ("watching", true), ("on_hold", false), ("dropped", false)] {
            let http = RecordingHTTPClient()
            stubDetail(http, status: status, progress: 9, rewatching: rewatching)
            try await play(http: http, episode: 4)
            try await play(http: http, episode: 4, season: 2)
            XCTAssertEqual(http.sentPaths, ["/users/@me", "/anime/52991", "/users/@me"])
        }
    }

    func testConflictingOrMissingCounterCannotAuthorizePlayback() async {
        for counts in ["", #","num_episodes_watched":9,"num_watched_episodes":1"#] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "/users/@me", json: #"{"id":7}"#)
            http.stub(pathSuffix: "/anime/52991", json:
                #"{"id":52991,"media_type":"tv","my_list_status":{"status":"watching","is_rewatching":false\#(counts)}}"#)
            do { try await play(http: http, episode: 3); XCTFail("Unknown or conflicting count authorized a write") } catch {}
            XCTAssertFalse(http.sentPaths.contains { $0.hasSuffix("/my_list_status") })
        }
    }

    func testProfileChangeDuringPlaybackDetailReadFencesPatchEvenWithSameToken() async throws {
        let generation = MALProfileGeneration()
        let http = RecordingHTTPClient()
        stubDetail(http)
        let scrobbler = MALScrobbler(
            config: .init(clientID: "id"), http: TrackerReadHook(http: http) { endpoint in
                if endpoint.path == "/anime/52991" { _ = generation.advance() }
            },
            tokenStore: InMemoryMALTokenStore(tokens: .init(
                accessToken: "fixture", refreshToken: "fixture", expiresAt: Date().addingTimeInterval(3600)
            )), profileGeneration: generation
        )
        let item = MediaItem(id: "fixture", title: "Fixture", kind: .episode,
                             seasonNumber: 1, episodeNumber: 3, providerIDs: ["Mal": "52991"])
        do { try await scrobbler.scrobbleResult(item: item, progress: 100, event: .stop); XCTFail("Accepted stale grant") }
        catch { XCTAssertEqual(error as? TrackerHistoryError, .scopeChanged) }
        XCTAssertEqual(http.sentPaths, ["/users/@me", "/anime/52991"])
    }

    func testPlaybackAdvancesExactProgressAndCompletesMoviesOrKnownFinalEpisodes() async throws {
        let cases: [(Int?, String?, String)] = [
            (2, "watching", "num_watched_episodes=2"), (3, "plan_to_watch", "num_watched_episodes=3&status=watching"),
            (12, nil, "num_watched_episodes=12&status=completed"), (nil, nil, "status=completed")
        ]
        for (episode, previous, expected) in cases {
            let http = RecordingHTTPClient()
            stubDetail(http, status: previous, progress: 1, type: episode == nil ? "movie" : "tv")
            let status = episode == 12 || episode == nil ? "completed" : "watching"
            http.stub(pathSuffix: "/my_list_status", json:
                #"{"status":"\#(status)","is_rewatching":false,"num_episodes_watched":\#(episode ?? 1)}"#)
            try await play(http: http, episode: episode, season: 2, order: .absolute)
            XCTAssertEqual(http.sentPaths, ["/users/@me", "/anime/52991", "/users/@me", "/anime/52991/my_list_status"])
            let fields = String(decoding: try XCTUnwrap(http.sent.last?.body), as: UTF8.self).split(separator: "&").sorted()
            XCTAssertEqual(fields, expected.split(separator: "&").sorted())
        }
    }

    func testAddingSetsPlanToWatch() async throws {
        let http = RecordingHTTPClient()
        stubDetail(http)
        http.stub(pathSuffix: "/my_list_status", json: #"{"status":"plan_to_watch","is_rewatching":false}"#)
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(
            destinationID: WatchlistDestinationID(rawValue: "myanimelist")!,
            opaqueValue: "series|myAnimeList|52991"
        ))

        try await destination.apply(.present, to: binding)

        let sent = try XCTUnwrap(http.sent.last)
        XCTAssertTrue(sent.path.hasSuffix("/anime/52991/my_list_status"))
        let body = String(data: sent.body ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(body.contains("plan_to_watch"), "body was: \(body)")
    }

    /// MAL answers 404 when there was no entry to delete. For a removal that
    /// means the desired state already holds, so it must not be reported as a
    /// failure and retried forever.
    func testRemovingPlanningEntryThatDisappearedSucceeds() async throws {
        let http = RecordingHTTPClient()
        stubDetail(http, status: "plan_to_watch")
        http.stub(pathSuffix: "/my_list_status", json: "{}", status: 404)
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(
            destinationID: WatchlistDestinationID(rawValue: "myanimelist")!,
            opaqueValue: "series|myAnimeList|52991"
        ))

        try await destination.apply(.absent, to: binding)
        XCTAssertEqual(http.sentPaths.last, "/anime/52991/my_list_status")
    }

    // MARK: - Reading

    func testReadsPlanToWatchEntries() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/users/@me/animelist", json: """
        {"data":[{"node":{"id":52991,"title":"Sousou no Frieren",
          "start_season":{"year":2023,"season":"fall"}}}]}
        """)

        let entries = try await makeDestination(http: http).fetchEntries()

        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].kind, .series)
        XCTAssertEqual(entries[0].presentation?.title, "Sousou no Frieren")
        XCTAssertEqual(entries[0].presentation?.year, 2023)
        XCTAssertEqual(entries[0].externalIDs.first?.namespace, .myAnimeList)
        XCTAssertEqual(
            http.sent.first?.queryItems.first { $0.name == "sort" }?.value,
            "list_updated_at"
        )
    }

    func testImportedFilmRemovalRechecksPlanningRegardlessOfLegacySeriesKind() async throws {
        for status in ["plan_to_watch", "completed"] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "/users/@me/animelist", json: #"{"data":[{"node":{"id":52991,"title":"Film"}}]}"#)
            stubDetail(http, status: status, type: "movie")
            http.stubEmpty(pathSuffix: "/my_list_status", status: 200)
            let destination = makeDestination(http: http)
            let imported = try await destination.fetchEntries()
            let film = try XCTUnwrap(imported.first)
            XCTAssertEqual(film.kind, .series)
            try await destination.apply(.absent, to: film.binding)
            XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/my_list_status") }.count, status == "plan_to_watch" ? 1 : 0)
        }
    }

    func testReadsEveryPlanToWatchPage() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/users/@me/animelist", json: """
        {"data":[{"node":{"id":1,"title":"First"}}],
         "paging":{"next":"https://api.myanimelist.net/v2/users/@me/animelist?offset=1"}}
        """)
        http.stub(pathSuffix: "/users/@me/animelist", json: """
        {"data":[{"node":{"id":2,"title":"Second"}}],"paging":{}}
        """)

        let entries = try await makeDestination(http: http).fetchEntries()

        XCTAssertEqual(entries.map { $0.presentation?.title }, ["First", "Second"])
        XCTAssertEqual(
            http.sent.compactMap {
                $0.queryItems.first { $0.name == "offset" }?.value
            },
            ["0", "1"]
        )
    }

    func testRejectsDuplicateEntriesAcrossPages() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/users/@me/animelist", json: """
        {"data":[{"node":{"id":1,"title":"First"}}],
         "paging":{"next":"https://api.myanimelist.net/v2/users/@me/animelist?offset=1"}}
        """)
        http.stub(pathSuffix: "/users/@me/animelist", json: """
        {"data":[{"node":{"id":1,"title":"Repeated"}}],"paging":{}}
        """)

        do {
            _ = try await makeDestination(http: http).fetchEntries()
            XCTFail("Expected overlapping pages to fail")
        } catch let error as WatchlistDestinationError {
            XCTAssertEqual(error, .transient)
        }
    }

    func testRejectsPaginationGap() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/users/@me/animelist", json: """
        {"data":[{"node":{"id":1,"title":"First"}}],
         "paging":{"next":"https://api.myanimelist.net/v2/users/@me/animelist?offset=2"}}
        """)

        do {
            _ = try await makeDestination(http: http).fetchEntries()
            XCTFail("Expected a skipped offset to fail")
        } catch let error as WatchlistDestinationError {
            XCTAssertEqual(error, .transient)
        }
    }

    func testFailsClosedWhenListRecordCannotMap() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/users/@me/animelist", json: """
        {"data":[{"node":{"title":"Missing id"}}],"paging":{}}
        """)

        do {
            _ = try await makeDestination(http: http).fetchEntries()
            XCTFail("Expected malformed authoritative input to fail")
        } catch let error as WatchlistDestinationError {
            XCTAssertEqual(error, .transient)
        }
    }

    func testDisconnectedAccountAsksForSignInRatherThanRetrying() async {
        let destination = makeDestination(http: RecordingHTTPClient(), tokens: nil)

        do {
            _ = try await destination.fetchEntries()
            XCTFail("expected an authentication failure")
        } catch let error as WatchlistDestinationError {
            XCTAssertEqual(error, .authenticationRequired)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testProfileSwitchCannotSaveRefreshedTokenIntoNewProfile() async throws {
        let tokenStore = InMemoryMALTokenStore()
        tokenStore.setNamespace("a")
        try tokenStore.save(MALTokens(
            accessToken: "expired-a",
            refreshToken: "refresh-a",
            expiresAt: .distantPast
        ))
        tokenStore.setNamespace("b")
        let profileBTokens = MALTokens(
            accessToken: "account-b",
            refreshToken: "refresh-b",
            expiresAt: Date().addingTimeInterval(3_600)
        )
        try tokenStore.save(profileBTokens)
        tokenStore.setNamespace("a")
        let generation = MALProfileGeneration()
        let http = ProfileSwitchingMALHTTPClient {
            generation.advance {
                tokenStore.setNamespace("b")
            }
        }
        let destination = MALWatchlistDestination(
            config: MALConfig(clientID: "id"),
            http: http,
            tokenStore: tokenStore,
            profileGeneration: generation
        )

        do {
            _ = try await destination.fetchEntries()
            XCTFail("expected stale refresh to be rejected")
        } catch let error as WatchlistDestinationError {
            XCTAssertEqual(error, .transient)
        }
        XCTAssertEqual(tokenStore.load(), profileBTokens)
    }

    private static func waitForWaiters(_ count: Int, on limiter: ConcurrencyLimiter) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while await limiter.pendingWaiterCount < count {
            guard ContinuousClock.now < deadline else { throw AppError.serverUnreachable }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testQueuedAddAndRemoveUseTokenRotatedByEarlierFetch() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/v1/oauth2/token", json: #"{"access_token":"fresh","refresh_token":"rotated","expires_in":3600}"#)
        http.stub(pathSuffix: "/users/@me/animelist", json: #"{"data":[]}"#)
        stubDetail(http)
        stubDetail(http, status: "plan_to_watch")
        http.stub(pathSuffix: "/my_list_status", json: #"{"status":"plan_to_watch","is_rewatching":false}"#)
        let store = InMemoryMALTokenStore(tokens: .init(accessToken: "old", refreshToken: "original", expiresAt: .distantPast))
        let refresh = ConcurrencyLimiter(limit: 1)
        let destination = MALWatchlistDestination(
            config: .init(clientID: "id"), http: TrackerReadHook(http: http) { endpoint in
                if endpoint.path == "/v1/oauth2/token" { await refresh.run {} }
            }, tokenStore: store
        )
        let scope = destination.reconciliationScope
        let binding = try XCTUnwrap(WatchlistDestinationBinding(destinationID: destination.id, opaqueValue: "series|myAnimeList|52991"))
        let (fetch, add, remove) = try await refresh.run {
            let fetch = Task { try await destination.fetchEntries() }
            try await Self.waitForWaiters(1, on: refresh)
            let add = Task { try await destination.apply(.present, to: binding, expectedReconciliationScope: scope) }
            try await Self.waitForWaiters(1, on: MALClient.mutationGate)
            let remove = Task { try await destination.apply(.absent, to: binding, expectedReconciliationScope: scope) }
            try await Self.waitForWaiters(2, on: MALClient.mutationGate)
            return (fetch, add, remove)
        }
        _ = try await fetch.value
        try await add.value
        try await remove.value
        XCTAssertEqual(destination.reconciliationScope, scope)
        let writes = http.sent.filter { $0.path.hasSuffix("/my_list_status") }
        XCTAssertEqual(writes.count, 2)
        XCTAssertTrue(writes.allSatisfy { $0.headers["Authorization"] == "Bearer fresh" })
    }

    func testQueuedAddRejectsReconnectionAndSameCredentialProfileSwitch() async throws {
        for switchProfile in [false, true] {
            let http = RecordingHTTPClient()
            let tokens = MALTokens(accessToken: "old", refreshToken: "refresh", expiresAt: .distantFuture, accountIdentity: "first")
            let store = InMemoryMALTokenStore(tokens: tokens)
            let generation = MALProfileGeneration()
            let destination = MALWatchlistDestination(config: .init(clientID: "id"), http: http, tokenStore: store, profileGeneration: generation)
            let scope = destination.reconciliationScope
            let binding = try XCTUnwrap(WatchlistDestinationBinding(destinationID: destination.id, opaqueValue: "series|myAnimeList|52991"))
            let queued = try await MALClient.mutationGate.run {
                let task = Task { try await destination.apply(.present, to: binding, expectedReconciliationScope: scope) }
                try await Self.waitForWaiters(1, on: MALClient.mutationGate)
                if switchProfile {
                    _ = generation.advance()
                } else {
                    var replacement = tokens
                    replacement.accountIdentity = "new-connection"
                    try store.save(replacement)
                }
                return task
            }
            do { try await queued.value; XCTFail("Stale Add crossed connection boundary") }
            catch { XCTAssertEqual(error as? WatchlistDestinationError, .authenticationRequired) }
            XCTAssertTrue(http.sent.isEmpty)
        }
    }

    func testRotationDuringTargetReadRetriesWithoutParkingConnection() async throws {
        let http = RecordingHTTPClient()
        stubDetail(http, status: "plan_to_watch")
        let tokens = MALTokens(accessToken: "old", refreshToken: "first", expiresAt: Date().addingTimeInterval(3600), accountIdentity: "connection")
        let store = InMemoryMALTokenStore(tokens: tokens)
        let destination = MALWatchlistDestination(
            config: .init(clientID: "id"), http: TrackerReadHook(http: http) { endpoint in
                if endpoint.path == "/anime/52991" {
                    var rotated = tokens
                    rotated.accessToken = "fresh"
                    try store.save(rotated)
                }
            }, tokenStore: store
        )
        let binding = try XCTUnwrap(WatchlistDestinationBinding(destinationID: destination.id, opaqueValue: "series|myAnimeList|52991"))
        do { try await destination.apply(.absent, to: binding); XCTFail("Stale target read authorized deletion") }
        catch { XCTAssertEqual(error as? WatchlistDestinationError, .transient) }
        XCTAssertFalse(http.sentPaths.contains { $0.hasSuffix("/my_list_status") })
    }

    /// The case that actually matters for real libraries: Jellyfin and Plex anime
    /// (Shoko especially) tag only AniDB, so a destination that accepted just its
    /// own catalogue's ids would decline nearly every anime the viewer owns while
    /// looking like it worked. Resolving is what makes the title eligible at all;
    /// the translation itself happens at write time via `AnimeIDMapper`.
    func testAniDBOnlyAnimeStillResolves() async throws {
        let destination = makeDestination(http: RecordingHTTPClient())
        let mushoku = try target(kind: .series, [(.tmdb, "94664"), (.aniDB, "14758")])

        let binding = try await destination.resolve(mushoku)

        XCTAssertNotNil(
            binding,
            "an AniDB-tagged anime must not be silently skipped"
        )
        XCTAssertTrue(binding?.opaqueValue.contains("14758") == true)
    }

    private final class ProfileSwitchingMALHTTPClient:
        HTTPClient, @unchecked Sendable {
        private let switchProfile: @Sendable () -> Void

        init(switchProfile: @escaping @Sendable () -> Void) {
            self.switchProfile = switchProfile
        }

        func send(
            _ endpoint: Endpoint,
            baseURL: URL
        ) async throws -> (Data, HTTPURLResponse) {
            switchProfile()
            let url = URL(string: "https://myanimelist.net/v1/oauth2/token")!
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            let data = Data("""
            {"access_token":"refreshed-a","refresh_token":"rotated-a","expires_in":3600}
            """.utf8)
            return (data, response)
        }
    }

}
