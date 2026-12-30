import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import SimklService
@testable import TestSupportNetworking

/// Simkl's half of the universal watchlist. These pin the translation between
/// Plozz's identity vocabulary and Simkl's payloads — the part that has to be
/// right for a title saved on the Apple TV to appear on simkl.com.
final class SimklWatchlistDestinationTests: XCTestCase {
    private func configured() -> SimklConfig {
        SimklConfig(clientID: "client")
    }

    private func makeDestination(
        http: HTTPClient,
        tokens: SimklTokens? = SimklTokens(accessToken: "acc")
    ) -> SimklWatchlistDestination {
        (http as? RecordingHTTPClient)?.stub(pathSuffix: "/sync/all-items/anime/plantowatch", json: "{}")
        return SimklWatchlistDestination(
            config: configured(),
            http: http,
            tokenStore: InMemorySimklTokenStore(tokens: tokens)
        )
    }

    // MARK: - Reading

    func testReadsMoviesAndShowsFromSeparateEndpoints() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/all-items/movies/plantowatch", json: """
        {"movies":[{"added_to_watchlist_at":"2026-02-01T00:00:00Z",
          "movie":{"title":"Dune","year":2021,
          "ids":{"simkl":1,"imdb":"tt1160419","tmdb":438631}}}]}
        """)
        http.stub(pathSuffix: "/sync/all-items/shows/plantowatch", json: """
        {"shows":[{"added_to_watchlist_at":"2026-01-01T00:00:00Z",
          "show":{"title":"Severance","year":2022,
          "ids":{"simkl":2,"tvdb":371980}}}]}
        """)

        let entries = try await makeDestination(http: http).fetchEntries()

        XCTAssertEqual(entries.map(\.kind), [.movie, .series])
        XCTAssertTrue(entries[0].externalIDs.contains {
            $0.namespace == .imdb && $0.value == "tt1160419"
        })
        XCTAssertTrue(entries[1].externalIDs.contains {
            $0.namespace == .tvdb && $0.value == "371980"
        })
        XCTAssertEqual(entries[0].presentation?.title, "Dune")
        XCTAssertEqual(entries[1].presentation?.year, 2022)
        XCTAssertEqual(entries[0].addedAt, ISO8601DateFormatter().date(from: "2026-02-01T00:00:00Z"))
        XCTAssertEqual(entries[1].addedAt, ISO8601DateFormatter().date(from: "2026-01-01T00:00:00Z"))
        XCTAssertTrue(
            http.sent.allSatisfy {
                !$0.queryItems.contains { $0.name == "extended" }
            },
            "The default response includes presentation and added-time metadata"
        )
    }

    func testDroppedListReadsShowsAndAnimeAndMovesShowsBetweenLists() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/all-items/shows/dropped", json: """
        {"shows":[{"show":{"title":"Silo","year":2023,"ids":{"simkl":5,"tvdb":403245}}}]}
        """)
        http.stub(pathSuffix: "/sync/all-items/anime/dropped", json: """
        {"anime":[{"show":{"title":"Frieren","ids":{"simkl":6,"mal":52991}}}]}
        """)
        http.stubEmpty(pathSuffix: "/sync/add-to-list")
        let destination = makeDestination(http: http)

        let dropped = try await destination.fetchDroppedShows()
        XCTAssertEqual(dropped.map(\.title), ["Silo", "Frieren"])
        XCTAssertTrue(dropped[0].identities.contains(DroppedShowIdentity(namespace: "tvdb", value: "403245")!))
        XCTAssertTrue(dropped[1].identities.contains(DroppedShowIdentity(namespace: "myanimelist", value: "52991")!))
        XCTAssertNil(dropped[0].droppedAt, "Simkl doesn't say when")

        let target = try XCTUnwrap(WatchlistMutationTarget(
            aliasID: MediaAliasID(), kind: .series, externalIDs: [WatchlistExternalID(namespace: .tvdb, value: "403245")!]
        ))
        let resolved = try await destination.resolve(target)
        let binding = try XCTUnwrap(resolved)
        try await destination.applyDropped(true, to: binding, expectedReconciliationScope: destination.reconciliationScope)
        try await destination.applyDropped(false, to: binding, expectedReconciliationScope: destination.reconciliationScope)
        let lists = http.sent.filter { $0.path.hasSuffix("/sync/add-to-list") }.compactMap {
            ($0.json?["shows"] as? [[String: Any]])?.first?["to"] as? String
        }
        XCTAssertEqual(lists, ["dropped", "watching"])
    }

    func testReadsPlannedAnimeSeriesAndMovies() async throws {
        let http = RecordingHTTPClient()
        http.stubEmpty(pathSuffix: "/sync/all-items/movies/plantowatch")
        http.stubEmpty(pathSuffix: "/sync/all-items/shows/plantowatch")
        http.stub(pathSuffix: "/sync/all-items/anime/plantowatch", json: """
        {"anime":[
          {"anime_type":"tv","show":{"title":"Frieren","ids":{"simkl":6,"mal":52991}}},
          {"anime_type":"movie","show":{"title":"Your Name.","ids":{"simkl":7,"mal":32281}}}
        ]}
        """)

        let entries = try await makeDestination(http: http).fetchEntries()

        XCTAssertEqual(Set(entries.map(\.kind)), [.series, .movie])
        XCTAssertEqual(entries.first { $0.kind == .series }?.presentation?.title, "Frieren")
        XCTAssertEqual(entries.first { $0.kind == .movie }?.presentation?.title, "Your Name.")
    }

    func testNewerShowSortsBeforeOlderMovie() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/all-items/movies/plantowatch", json: """
        {"movies":[{"added_to_watchlist_at":"2026-01-01T00:00:00Z",
          "movie":{"title":"Older Movie","ids":{"imdb":"tt1"}}}]}
        """)
        http.stub(pathSuffix: "/sync/all-items/shows/plantowatch", json: """
        {"shows":[{"added_to_watchlist_at":"2026-02-01T00:00:00Z",
          "show":{"title":"Newer Show","ids":{"tvdb":2}}}]}
        """)

        let entries = try await makeDestination(http: http).fetchEntries()

        XCTAssertEqual(
            entries.map { $0.presentation?.title },
            ["Newer Show", "Older Movie"]
        )
    }

    func testEqualAddTimesUseBindingAsDeterministicTieBreak() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/all-items/movies/plantowatch", json: """
        {"movies":[{"added_to_watchlist_at":"2026-02-01T00:00:00Z",
          "movie":{"title":"Movie","ids":{"imdb":"tt2"}}}]}
        """)
        http.stub(pathSuffix: "/sync/all-items/shows/plantowatch", json: """
        {"shows":[{"added_to_watchlist_at":"2026-02-01T00:00:00Z",
          "show":{"title":"Show","ids":{"tvdb":1}}}]}
        """)

        let entries = try await makeDestination(http: http).fetchEntries()

        XCTAssertEqual(
            entries.map { $0.presentation?.title },
            ["Movie", "Show"]
        )
    }

    func testEqualAddTimesWithinOneKindPreserveProviderOrder() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/all-items/movies/plantowatch", json: """
        {"movies":[
          {"added_to_watchlist_at":"2026-02-01T00:00:00Z",
           "movie":{"title":"First","ids":{"imdb":"tt2"}}},
          {"added_to_watchlist_at":"2026-02-01T00:00:00Z",
           "movie":{"title":"Second","ids":{"imdb":"tt1"}}}
        ]}
        """)
        http.stub(
            pathSuffix: "/sync/all-items/shows/plantowatch",
            json: """
            {"shows":[]}
            """
        )

        let entries = try await makeDestination(http: http).fetchEntries()

        XCTAssertEqual(
            entries.map { $0.presentation?.title },
            ["First", "Second"]
        )
    }

    func testMalformedAddTimestampFailsClosed() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/all-items/movies/plantowatch", json: """
        {"movies":[{"added_to_watchlist_at":"not-a-date",
          "movie":{"title":"Movie","ids":{"imdb":"tt1"}}}]}
        """)
        http.stub(pathSuffix: "/sync/all-items/shows/plantowatch", json: """
        {"shows":[]}
        """)

        do {
            _ = try await makeDestination(http: http).fetchEntries()
            XCTFail("Expected malformed authoritative ordering data to fail")
        } catch let error as WatchlistDestinationError {
            XCTAssertEqual(error, .transient)
        }
    }

    func testMovieAndShowKindsFetchSequentiallyWithoutDroppingEitherKind() async throws {
        let http = TrackingSimklWatchlistHTTPClient()
        let destination = makeDestination(http: http)

        let entries = try await destination.fetchEntries()

        let maximumConcurrentRequests = await http.maximumConcurrentRequests()
        XCTAssertEqual(maximumConcurrentRequests, 1)
        XCTAssertEqual(entries.count, 2)
    }

    /// Simkl returns numeric ids as a number in some payloads and a string in
    /// others. Both have to land on the same value or the same title read twice
    /// would look like two titles.
    func testNumericIDsDecodeWhetherStringOrNumber() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/all-items/movies/plantowatch", json: """
        {"movies":[{"movie":{"title":"Arrival","ids":{"tmdb":"329865"}}}]}
        """)
        http.stub(pathSuffix: "/sync/all-items/shows/plantowatch", json: """
        {"shows":[]}
        """)

        let entries = try await makeDestination(http: http).fetchEntries()

        XCTAssertEqual(entries.count, 1)
        XCTAssertTrue(entries[0].externalIDs.contains {
            $0.namespace == .tmdb && $0.value == "329865"
        })
    }

    private actor TrackingSimklWatchlistHTTPClient: HTTPClient {
        private var activeRequests = 0
        private var maximumActiveRequests = 0

        func send(
            _ endpoint: Endpoint,
            baseURL: URL
        ) async throws -> (Data, HTTPURLResponse) {
            activeRequests += 1
            maximumActiveRequests = max(maximumActiveRequests, activeRequests)
            try await Task.sleep(for: .milliseconds(10))
            activeRequests -= 1
            let json: String
            if endpoint.path.contains("/movies/") {
                json = """
                {"movies":[{"added_to_watchlist_at":"2026-01-01T00:00:00Z",
                  "movie":{"title":"Movie","ids":{"imdb":"tt1"}}}]}
                """
            } else if endpoint.path.contains("/anime/") {
                json = "{}"
            } else {
                json = """
                {"shows":[{"added_to_watchlist_at":"2026-01-02T00:00:00Z",
                  "show":{"title":"Show","ids":{"tvdb":2}}}]}
                """
            }
            return (
                Data(json.utf8),
                HTTPURLResponse(
                    url: baseURL,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: [:]
                )!
            )
        }

        func maximumConcurrentRequests() -> Int {
            maximumActiveRequests
        }
    }

    /// Dropping an unidentifiable title would make a prior confirmation look
    /// externally removed, so the whole read must fail closed instead.
    func testEntryWithNoSharedIdentityRejectsTheIncompleteRead() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/all-items/movies/plantowatch", json: """
        {"movies":[{"movie":{"title":"Obscure","ids":{"simkl":99}}}]}
        """)
        http.stub(pathSuffix: "/sync/all-items/shows/plantowatch", json: """
        {"shows":[]}
        """)

        do {
            _ = try await makeDestination(http: http).fetchEntries()
            XCTFail("Expected an incomplete native read to fail")
        } catch let error as WatchlistDestinationError {
            XCTAssertEqual(error, .transient)
        }
    }

    // MARK: - Writing

    func testAddingSendsPlanToWatchForTheRightKind() async throws {
        let http = RecordingHTTPClient()
        http.stubEmpty(pathSuffix: "/sync/add-to-list", status: 200)
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(
            destinationID: WatchlistDestinationID(rawValue: "simkl")!,
            opaqueValue: "movie|imdb|tt1160419"
        ))

        http.stub(pathSuffix: "/sync/watched", json: Self.status(list: nil))
        try await destination.apply(.present, to: binding)

        let lookup = try XCTUnwrap(http.sent.first)
        XCTAssertTrue(lookup.path.hasSuffix("/sync/watched"))
        let items = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(lookup.body)) as? [[String: Any]])
        XCTAssertEqual(items.first?["type"] as? String, "movie")
        let sent = try XCTUnwrap(http.sent.last)
        XCTAssertTrue(sent.path.hasSuffix("/sync/add-to-list"))
        let movies = try XCTUnwrap(sent.json?["movies"] as? [[String: Any]])
        XCTAssertEqual(movies.count, 1)
        XCTAssertEqual(movies[0]["to"] as? String, "plantowatch")
        let ids = try XCTUnwrap(movies[0]["ids"] as? [String: Any])
        XCTAssertEqual(ids["imdb"] as? String, "tt1160419")
        // A movie must not be filed as a show.
        XCTAssertNil(sent.json?["shows"])
    }

    private static func status(list: String?, lastWatchedAt: String? = nil) -> String {
        let quoted = { (value: String?) in value.map { "\"\($0)\"" } ?? "null" }
        return "[{\"result\":\(list != nil),\"list\":\(quoted(list)),\"last_watched_at\":\(quoted(lastWatchedAt))}]"
    }

    private func outcome(
        _ desiredState: WatchlistDesiredState, status: String
    ) async throws -> (WatchlistApplyOutcome, [RecordingHTTPClient.Sent]) {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/watched", json: status)
        http.stubEmpty(pathSuffix: "/sync/add-to-list")
        http.stubEmpty(pathSuffix: "/sync/history/remove")
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(
            destinationID: destination.id, opaqueValue: "series|tvdb|371980"
        ))
        let outcome = try await destination.applyReportingMembership(
            desiredState, to: binding, expectedReconciliationScope: destination.reconciliationScope
        )
        return (outcome, http.sent)
    }

    func testRemovingAnUnwatchedPlannedTitleRemovesOnlyThatTitle() async throws {
        let (outcome, sent) = try await outcome(.absent, status: Self.status(list: "plantowatch"))
        XCTAssertEqual(outcome, .confirmed)
        let removal = try XCTUnwrap(sent.last)
        XCTAssertTrue(removal.path.hasSuffix("/sync/history/remove"))
        let shows = try XCTUnwrap(removal.json?["shows"] as? [[String: Any]])
        XCTAssertEqual(shows.count, 1)
        XCTAssertNil(shows[0]["to"])
        XCTAssertEqual((shows[0]["ids"] as? [String: Any])?["tvdb"] as? Int, 371980)
    }

    func testWatchlistChangesNeverMoveOrDeleteStartedTitles() async throws {
        for list in ["watching", "completed", "hold", "dropped"] {
            let status = Self.status(list: list, lastWatchedAt: "2026-05-15T00:35:15Z")
            let (removal, removalRequests) = try await outcome(.absent, status: status)
            XCTAssertEqual(removal, .confirmed, list)
            XCTAssertEqual(removalRequests.count, 1, "\(list): only the status lookup may be sent")
            let (addition, additionRequests) = try await outcome(.present, status: status)
            XCTAssertEqual(addition, .preservedNonMember, list)
            XCTAssertEqual(additionRequests.count, 1, "\(list): only the status lookup may be sent")
        }
        let (rewatch, requests) = try await outcome(
            .absent, status: Self.status(list: "plantowatch", lastWatchedAt: "2026-05-15T00:35:15Z")
        )
        XCTAssertEqual(rewatch, .confirmed)
        let move = try XCTUnwrap(requests.last)
        XCTAssertTrue(move.path.hasSuffix("/sync/add-to-list"), "Removing would delete the recorded watch")
        XCTAssertEqual((move.json?["shows"] as? [[String: Any]])?.first?["to"] as? String, "hold")
    }

    func testWatchFinishedDuringRemovalWaitsForIt() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/watched", json: Self.status(list: "plantowatch"))
        http.stubEmpty(pathSuffix: "/sync/history/remove")
        http.stubEmpty(pathSuffix: "/sync/history")
        let looking = expectation(description: "removal has started")
        let gate = SimklRequestGate(sleep: { _ in
            looking.fulfill()
            try await Task.sleep(for: .milliseconds(200))
        })
        let client = SimklClient(config: configured(), http: http, gate: gate)
        looking.assertForOverFulfill = false
        let destination = SimklWatchlistDestination(
            client: client, tokenStore: InMemorySimklTokenStore(tokens: SimklTokens(accessToken: "acc"))
        )
        let binding = try XCTUnwrap(WatchlistDestinationBinding(
            destinationID: destination.id, opaqueValue: "movie|imdb|tt1160419"
        ))
        async let removal: Void = destination.apply(.absent, to: binding)
        await fulfillment(of: [looking], timeout: 10)
        try await client.addToHistory(body: SimklHistoryBody(movies: [], shows: nil), accessToken: "acc")
        try await removal
        XCTAssertEqual(http.sentPaths, ["/sync/watched", "/sync/history/remove", "/sync/history"])
    }

    func testChangeSimklDidNotMatchIsNotReportedAsDone() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/watched", json: Self.status(list: nil))
        http.stub(pathSuffix: "/sync/add-to-list", json: """
        {"added":{"movies":[],"shows":[]},"not_found":{"movies":[{"ids":{"imdb":"tt1160419"}}],"shows":[]}}
        """, status: 201)
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(
            destinationID: destination.id, opaqueValue: "movie|imdb|tt1160419"
        ))
        do {
            try await destination.apply(.present, to: binding)
            XCTFail("Expected the unmatched title to be reported")
        } catch {
            XCTAssertEqual(error as? WatchlistDestinationError, .permanent)
        }
    }

    func testTitleSimklDoesNotKnowIsLeftAlone() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/watched", json: #"[{"result":"not_found"}]"#)
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(
            destinationID: destination.id, opaqueValue: "series|tvdb|371980"
        ))
        do {
            try await destination.apply(.present, to: binding)
            XCTFail("Expected an unsupported title")
        } catch {
            XCTAssertEqual(error as? WatchlistDestinationError, .permanent)
        }
        XCTAssertEqual(http.sentPaths, ["/sync/watched", "/sync/watched"], "Checks shows, then anime")
    }

    func testAnimeStatusIsFoundWhenTheShowCatalogDoesNotKnowIt() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/sync/watched", json: #"[{"result":"not_found"}]"#)
        http.stub(pathSuffix: "/sync/watched", json: Self.status(list: "watching"))
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(
            destinationID: destination.id, opaqueValue: "series|tvdb|371980"
        ))
        let outcome = try await destination.applyReportingMembership(
            .present, to: binding, expectedReconciliationScope: destination.reconciliationScope
        )
        XCTAssertEqual(outcome, .preservedNonMember)
    }

    func testUnclearStatusSendsNoWatchlistChange() async throws {
        for status in ["[]", "[{}]", "null", #"[{"result":true,"list":"plantowatch"}]"#, #"[{"result":true,"last_watched_at":null}]"#] {
            for state in [WatchlistDesiredState.present, .absent] {
                do {
                    _ = try await outcome(state, status: status)
                    XCTFail("Expected \(status) to be retried")
                } catch {
                    XCTAssertEqual(error as? WatchlistDestinationError, .transient)
                }
            }
        }
    }

    /// The same shape guard Trakt's destination applies: something that isn't
    /// `tt` + digits is not an IMDb id, and sending it would match nothing.
    func testMalformedIMDbIDIsRejectedRatherThanSent() async throws {
        let http = RecordingHTTPClient()
        http.stubEmpty(pathSuffix: "/sync/add-to-list", status: 200)
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(
            destinationID: WatchlistDestinationID(rawValue: "simkl")!,
            opaqueValue: "movie|imdb|not-an-id"
        ))

        do {
            try await destination.apply(.present, to: binding)
            XCTFail("expected a permanent failure")
        } catch let error as WatchlistDestinationError {
            XCTAssertEqual(error, .permanent)
        }
        XCTAssertTrue(http.sent.isEmpty, "nothing should reach the network")
    }

    // MARK: - Identity + auth

    func testResolvePrefersAnIdentitySimklUnderstands() async throws {
        let destination = makeDestination(http: RecordingHTTPClient())
        let target = try XCTUnwrap(WatchlistMutationTarget(
            aliasID: MediaAliasID(UUID()),
            kind: .movie,
            externalIDs: [
                // Trakt ids mean nothing to Simkl and must not be chosen.
                WatchlistExternalID(namespace: .trakt, value: "500")!,
                WatchlistExternalID(namespace: .tmdb, value: "438631")!,
            ],
            validatedBindings: []
        ))

        let binding = try await destination.resolve(target)

        XCTAssertEqual(binding?.opaqueValue, "movie|tmdb|438631")
    }

    func testDisconnectedAccountAsksForSignInRatherThanRetrying() async {
        let destination = makeDestination(http: RecordingHTTPClient(), tokens: nil)

        do {
            _ = try await destination.fetchEntries()
            XCTFail("expected an authentication failure")
        } catch let error as WatchlistDestinationError {
            // Not `.transient`: retrying without a token can never succeed.
            XCTAssertEqual(error, .authenticationRequired)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }
}
