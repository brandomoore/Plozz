import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import AniListService
@testable import TestSupportNetworking

/// AniList's half of the universal watchlist. The behaviour that matters most
/// here is what it DECLINES: this destination must be silent about everything
/// that isn't anime, without anywhere in the app classifying titles.
final class AniListWatchlistDestinationTests: XCTestCase {
    private func makeDestination(
        http: RecordingHTTPClient,
        tokens: AniListTokens? = AniListTokens(accessToken: "acc")
    ) -> AniListWatchlistDestination {
        AniListWatchlistDestination(
            config: AniListConfig(clientID: "id", clientSecret: "secret"),
            http: http,
            tokenStore: InMemoryAniListTokenStore(tokens: tokens)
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

    /// The anime-only rule, expressed where it belongs: a title with no anime
    /// identity simply does not resolve, so the reconciler never asks AniList
    /// about it. Watchlisting Dune must not reach this service at all.
    func testTitleWithNoAnimeIdentityDoesNotResolve() async throws {
        let destination = makeDestination(http: RecordingHTTPClient())
        let dune = try target(kind: .series, [(.imdb, "tt1160419"), (.tmdb, "438631")])

        let binding = try await destination.resolve(dune)

        XCTAssertNil(binding)
    }

    /// An anime FILM is declined too: AniList catalogues films as their own
    /// works, and a movie in the viewer's library carrying an AniList id is far
    /// more likely to be a bad match than a real one.
    func testMovieDoesNotResolveEvenWithAnAnimeIdentity() async throws {
        let destination = makeDestination(http: RecordingHTTPClient())
        let film = try target(kind: .movie, [(.aniList, "21519")])

        let resolved = try await destination.resolve(film)
        XCTAssertNil(resolved)
    }

    func testSeriesWithAnAniListIdentityResolves() async throws {
        let destination = makeDestination(http: RecordingHTTPClient())
        let frieren = try target(kind: .series, [(.tvdb, "424536"), (.aniList, "154587")])

        let binding = try await destination.resolve(frieren)

        XCTAssertEqual(binding?.opaqueValue, "series|aniList|154587")
    }

    // MARK: - Writing

    private func detail(_ status: String? = nil, progress: Int = 0, format: String = "TV") -> String {
        let media = #"{"id":154587,"idMal":52991,"type":"ANIME","format":"\#(format)"}"#
        let entry = status.map {
            #"{"id":77,"userId":1,"mediaId":154587,"status":"\#($0)","progress":\#(progress),"media":\#(media)}"#
        } ?? "null"
        return """
        {"data":{"Viewer":{"id":1},"Media":{"id":154587,"idMal":52991,"type":"ANIME","format":"\(format)",
        "episodes":12,"mediaListEntry":\(entry)}}}
        """
    }

    private func apply(_ state: WatchlistDesiredState, http: RecordingHTTPClient) async throws {
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(destinationID: destination.id, opaqueValue: "series|aniList|154587"))
        try await destination.apply(state, to: binding)
    }

    func testProtectedEntriesSurviveAddsAndRemovalTombstones() async throws {
        for status in ["CURRENT", "COMPLETED", "PAUSED", "DROPPED", "REPEATING"] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "", json: detail(status, progress: 10))
            let destination = makeDestination(http: http)
            let binding = try XCTUnwrap(WatchlistDestinationBinding(destinationID: destination.id, opaqueValue: "series|aniList|154587"))
            let outcome = try await destination.applyReportingMembership(.present, to: binding, expectedReconciliationScope: destination.reconciliationScope)
            XCTAssertEqual(outcome, .preservedNonMember)
            try await apply(.absent, http: http)
            XCTAssertEqual(http.sent.count, 2)
            XCTAssertTrue(http.sent.allSatisfy { ($0.json?["query"] as? String)?.contains("mediaListEntry") == true })
        }
    }

    func testRemoveDeletesOnlyVerifiedPlanningEntryByEntryID() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: detail("PLANNING"))
        http.stub(pathSuffix: "", json: #"{"data":{"DeleteMediaListEntry":{"deleted":true}}}"#)
        try await apply(.absent, http: http)
        XCTAssertEqual(http.sent.last?.json?["variables"] as? [String: Int], ["id": 77])
    }

    func testReplacedCredentialsFenceDeleteAfterPlanningRead() async throws {
        let store = InMemoryAniListTokenStore(tokens: .init(accessToken: "before"))
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: detail("PLANNING"))
        let destination = AniListWatchlistDestination(
            config: .init(clientID: "id", clientSecret: "secret"),
            http: TrackerReadHook(http: http) { _ in try store.save(.init(accessToken: "after")) },
            tokenStore: store
        )
        let binding = try XCTUnwrap(WatchlistDestinationBinding(destinationID: destination.id, opaqueValue: "series|aniList|154587"))
        do { try await destination.apply(.absent, to: binding); XCTFail("Accepted stale grant") }
        catch { XCTAssertEqual(error as? WatchlistDestinationError, .authenticationRequired) }
        XCTAssertEqual(http.sent.count, 1)
    }

    func testReplayOfRemovalAfterViewerStartedWatchingDoesNotDeleteAgain() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: detail("PLANNING"))
        http.stub(pathSuffix: "", json: #"{"data":{"DeleteMediaListEntry":{"deleted":true}}}"#)
        http.stub(pathSuffix: "", json: detail("CURRENT", progress: 5))
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(destinationID: destination.id, opaqueValue: "series|aniList|154587"))
        try await destination.apply(.absent, to: binding)
        try await destination.apply(.absent, to: binding)
        XCTAssertEqual(http.sent.count, 3)
        XCTAssertEqual(http.sent.filter { ($0.json?["query"] as? String)?.contains("mutation") == true }.count, 1)
    }

    func testIncompleteOrForeignStateCannotAuthorizeWatchlistWrite() async {
        let valid = detail("PLANNING")
        for response in [
            detail().replacingOccurrences(of: #","mediaListEntry":null"#, with: ""),
            valid.replacingOccurrences(of: #""userId":1"#, with: #""userId":2"#),
            String(valid.dropLast()) + #","errors":[{"message":"partial"}]}"#
        ] {
            for state in [WatchlistDesiredState.absent, .present] {
                let http = RecordingHTTPClient()
                http.stub(pathSuffix: "", json: String(response))
                do { try await apply(state, http: http); XCTFail("Accepted invalid evidence") } catch {}
                XCTAssertEqual(http.sent.count, 1)
            }
        }
    }

    private func play(http: RecordingHTTPClient, episode: Int?, season: Int = 1, order: EpisodeOrdering? = nil) async throws {
        let scrobbler = AniListScrobbler(
            config: .init(clientID: "id", clientSecret: "secret"), http: http,
            tokenStore: InMemoryAniListTokenStore(tokens: .init(accessToken: "fixture"))
        )
        try await scrobbler.scrobbleResult(item: .init(
            id: "fixture", title: "Fixture", kind: episode == nil ? .movie : .episode,
            seasonNumber: season, episodeNumber: episode, episodeOrdering: order, providerIDs: ["AniList": "154587"]
        ), progress: 100, event: .stop)
    }

    func testPlaybackDoesNotRewindOrGuessSeasonOffsets() async throws {
        for status in ["CURRENT", "COMPLETED", "REPEATING", "DROPPED", "PAUSED"] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "", json: detail(status, progress: 9))
            try await play(http: http, episode: 4)
            try await play(http: http, episode: 4, season: 2)
            XCTAssertEqual(http.sent.count, 1)
        }
    }

    func testMissingCounterIsNotZeroForPlayback() async {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: detail("CURRENT").replacingOccurrences(of: #""progress":0,"#, with: ""))
        do { try await play(http: http, episode: 3); XCTFail("Missing progress authorized a write") } catch {}
        XCTAssertEqual(http.sent.count, 1)
    }

    func testPlaybackAdvancesExactProgressAndCompletesMoviesOrKnownFinalEpisodes() async throws {
        let cases: [(Int?, String?, String?)] = [
            (2, "CURRENT", nil), (3, "PLANNING", "CURRENT"), (12, nil, "COMPLETED"), (nil, nil, "COMPLETED")
        ]
        for (episode, previous, expected) in cases {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "", json: detail(previous, progress: 1, format: episode == nil ? "MOVIE" : "TV"))
            let ack = #"{"id":77,"userId":1,"mediaId":154587,"status":"\#(expected ?? "CURRENT")","progress":\#(episode ?? 1)}"#
            http.stub(pathSuffix: "", json: #"{"data":{"SaveMediaListEntry":\#(ack)}}"#)
            try await play(http: http, episode: episode, season: 2, order: .absolute)
            let variables = try XCTUnwrap(http.sent.last?.json?["variables"] as? [String: Any])
            XCTAssertEqual(variables["progress"] as? Int, episode)
            XCTAssertEqual(variables["status"] as? String, expected)
            XCTAssertEqual(variables["mediaId"] as? Int, 154587)
        }
    }

    func testAddingSetsPlanningStatus() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: detail())
        http.stub(pathSuffix: "", json: """
        {"data":{"SaveMediaListEntry":{"id":1,"userId":1,"mediaId":154587,"status":"PLANNING","progress":0}}}
        """)
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(
            destinationID: WatchlistDestinationID(rawValue: "anilist")!,
            opaqueValue: "series|aniList|154587"
        ))

        try await destination.apply(.present, to: binding)

        let sent = try XCTUnwrap(http.sent.last)
        let query = try XCTUnwrap(sent.json?["query"] as? String)
        XCTAssertTrue(query.contains("SaveMediaListEntry"))
        let variables = try XCTUnwrap(sent.json?["variables"] as? [String: Any])
        XCTAssertEqual(variables["mediaId"] as? Int, 154587)
        XCTAssertEqual(variables["status"] as? String, "PLANNING")
    }

    /// A MAL id is translated through AniList's own index rather than assumed to
    /// be an AniList id — the two catalogues number their works differently, and
    /// guessing would file the wrong show.
    func testMALIdentityIsTranslatedBeforeWriting() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: detail())
        http.stub(pathSuffix: "", json: """
        {"data":{"SaveMediaListEntry":{"id":1,"userId":1,"mediaId":154587,"status":"PLANNING","progress":0}}}
        """)
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(
            destinationID: WatchlistDestinationID(rawValue: "anilist")!,
            opaqueValue: "series|myAnimeList|52991"
        ))

        try await destination.apply(.present, to: binding)

        XCTAssertEqual(http.sent.count, 2, "a lookup, then the write")
        let lookup = try XCTUnwrap(http.sent.first?.json?["variables"] as? [String: Any])
        XCTAssertEqual(lookup["malId"] as? Int, 52991)
        let write = try XCTUnwrap(http.sent.last?.json?["variables"] as? [String: Any])
        XCTAssertEqual(write["mediaId"] as? Int, 154587)
    }

    // MARK: - Dropped

    func testDroppingAndUndroppingFollowsTheEntryProgress() async throws {
        for (current, dropped, expected) in [
            (nil, true, "DROPPED"), ("CURRENT", true, "DROPPED"),
            ("DROPPED", false, "CURRENT"), ("DROPPED", false, "PLANNING")
        ] as [(String?, Bool, String)] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "", json: detail(current, progress: expected == "PLANNING" ? 0 : 3))
            http.stub(pathSuffix: "", json: """
            {"data":{"SaveMediaListEntry":{"id":77,"userId":1,"mediaId":154587,"status":"\(expected)","progress":3}}}
            """)
            let destination = makeDestination(http: http)
            let binding = try XCTUnwrap(WatchlistDestinationBinding(destinationID: destination.id, opaqueValue: "series|aniList|154587"))
            try await destination.applyDropped(dropped, to: binding, expectedReconciliationScope: destination.reconciliationScope)
            let variables = try XCTUnwrap(http.sent.last?.json?["variables"] as? [String: Any])
            XCTAssertEqual(variables["status"] as? String, expected)
        }

        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: detail("DROPPED"))
        let destination = makeDestination(http: http)
        let binding = try XCTUnwrap(WatchlistDestinationBinding(destinationID: destination.id, opaqueValue: "series|aniList|154587"))
        try await destination.applyDropped(true, to: binding, expectedReconciliationScope: destination.reconciliationScope)
        XCTAssertEqual(http.sent.count, 1, "Already dropped: no write")
    }

    func testReadsDroppedEntriesWithTheirDate() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: #"{"data":{"Viewer":{"id":7,"name":"someone"}}}"#)
        http.stub(pathSuffix: "", json: """
        {"data":{"Page":{"pageInfo":{"hasNextPage":false},"mediaList":[
          {"updatedAt":1700000000,"media":{"id":154587,"idMal":52991,"title":{"english":"Frieren"},"seasonYear":2023}}
        ]}}}
        """)
        let dropped = try await makeDestination(http: http).fetchDroppedShows()
        XCTAssertEqual(dropped, [DroppedShowEntry(
            externalIDs: [WatchlistExternalID(namespace: .aniList, value: "154587")!,
                          WatchlistExternalID(namespace: .myAnimeList, value: "52991")!],
            title: "Frieren", year: 2023, droppedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )])
        let query = try XCTUnwrap(http.sent.last?.json?["query"] as? String)
        XCTAssertTrue(query.contains("status: DROPPED"))
    }

    // MARK: - Reading

    func testReadsPlanningEntriesWithBothIdentities() async throws {
        let http = RecordingHTTPClient()
        // The viewer lookup comes first: AniList reads a list BY user id.
        http.stub(pathSuffix: "", json: """
        {"data":{"Viewer":{"id":7,"name":"someone"}}}
        """)
        http.stub(pathSuffix: "", json: """
        {"data":{"Page":{"pageInfo":{"hasNextPage":false},"mediaList":[
          {"media":{"id":154587,"idMal":52991,"seasonYear":2023,
           "title":{"romaji":"Sousou no Frieren","english":"Frieren"}}}
        ]}}}
        """)

        let entries = try await makeDestination(http: http).fetchEntries()

        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].kind, .series)
        XCTAssertEqual(entries[0].presentation?.title, "Frieren")
        XCTAssertEqual(entries[0].presentation?.year, 2023)
        XCTAssertTrue(entries[0].externalIDs.contains {
            $0.namespace == .aniList && $0.value == "154587"
        })
        XCTAssertTrue(entries[0].externalIDs.contains {
            $0.namespace == .myAnimeList && $0.value == "52991"
        })
    }

    func testImportedFilmRemovalRechecksPlanningRegardlessOfLegacySeriesKind() async throws {
        for status in ["PLANNING", "COMPLETED"] {
            let http = RecordingHTTPClient()
            http.stub(pathSuffix: "", json: #"{"data":{"Viewer":{"id":1,"name":"fixture"}}}"#)
            http.stub(pathSuffix: "", json:
                #"{"data":{"Page":{"pageInfo":{"hasNextPage":false},"mediaList":[{"media":{"id":154587}}]}}}"#)
            http.stub(pathSuffix: "", json: detail(status, format: "MOVIE"))
            http.stub(pathSuffix: "", json: #"{"data":{"DeleteMediaListEntry":{"deleted":true}}}"#)
            let destination = makeDestination(http: http)
            let imported = try await destination.fetchEntries()
            let film = try XCTUnwrap(imported.first)
            XCTAssertEqual(film.kind, .series)
            try await destination.apply(.absent, to: film.binding)
            let deletes = http.sent.filter { ($0.json?["query"] as? String)?.contains("DeleteMediaListEntry") == true }
            XCTAssertEqual(deletes.count, status == "PLANNING" ? 1 : 0)
        }
    }

    func testViewerIDCacheChangesWithAccountCredential() async throws {
        let http = RecordingHTTPClient()
        let tokenStore = InMemoryAniListTokenStore()
        tokenStore.setNamespace("a")
        try tokenStore.save(AniListTokens(accessToken: "account-a"))
        tokenStore.setNamespace("b")
        try tokenStore.save(AniListTokens(accessToken: "account-b"))
        tokenStore.setNamespace("a")
        http.stub(pathSuffix: "", json: """
        {"data":{"Viewer":{"id":7,"name":"a"}}}
        """)
        http.stub(pathSuffix: "", json: """
        {"data":{"Page":{"pageInfo":{"hasNextPage":false},"mediaList":[]}}}
        """)
        http.stub(pathSuffix: "", json: """
        {"data":{"Viewer":{"id":8,"name":"b"}}}
        """)
        http.stub(pathSuffix: "", json: """
        {"data":{"Page":{"pageInfo":{"hasNextPage":false},"mediaList":[]}}}
        """)
        let destination = AniListWatchlistDestination(
            config: AniListConfig(clientID: "id", clientSecret: "secret"),
            http: http,
            tokenStore: tokenStore
        )

        _ = try await destination.fetchEntries()
        tokenStore.setNamespace("b")
        _ = try await destination.fetchEntries()

        XCTAssertEqual(http.sent.count, 4)
        let secondListVariables = try XCTUnwrap(
            http.sent.last?.json?["variables"] as? [String: Any]
        )
        XCTAssertEqual(secondListVariables["userId"] as? Int, 8)
    }

    func testReadsEveryPageNewestFirstAndRequestsAddedTimeOrdering() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: """
        {"data":{"Viewer":{"id":7,"name":"someone"}}}
        """)
        http.stub(pathSuffix: "", json: """
        {"data":{"Page":{"pageInfo":{"hasNextPage":true},"mediaList":[
          {"media":{"id":30,"title":{"english":"Newest"}}},
          {"media":{"id":20,"title":{"english":"Middle"}}}
        ]}}}
        """)
        http.stub(pathSuffix: "", json: """
        {"data":{"Page":{"pageInfo":{"hasNextPage":false},"mediaList":[
          {"media":{"id":10,"title":{"english":"Oldest"}}}
        ]}}}
        """)

        let entries = try await makeDestination(http: http).fetchEntries()

        XCTAssertEqual(
            entries.map { $0.presentation?.title },
            ["Newest", "Middle", "Oldest"]
        )
        let listRequests = http.sent.dropFirst()
        XCTAssertEqual(listRequests.count, 2)
        XCTAssertEqual(
            listRequests.compactMap {
                ($0.json?["variables"] as? [String: Any])?["page"] as? Int
            },
            [1, 2]
        )
        let query = try XCTUnwrap(listRequests.first?.json?["query"] as? String)
        XCTAssertTrue(query.contains("ADDED_TIME_DESC"))
        XCTAssertTrue(query.contains("MEDIA_ID_DESC"))
    }

    func testDuplicateMediaAcrossPagesFailsClosed() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: """
        {"data":{"Viewer":{"id":7,"name":"someone"}}}
        """)
        http.stub(pathSuffix: "", json: """
        {"data":{"Page":{"pageInfo":{"hasNextPage":true},"mediaList":[
          {"media":{"id":20,"title":{"english":"First copy"}}}
        ]}}}
        """)
        http.stub(pathSuffix: "", json: """
        {"data":{"Page":{"pageInfo":{"hasNextPage":false},"mediaList":[
          {"media":{"id":20,"title":{"english":"Later duplicate"}}},
          {"media":{"id":10,"title":{"english":"Unique"}}}
        ]}}}
        """)

        do {
            _ = try await makeDestination(http: http).fetchEntries()
            XCTFail("Expected overlapping pages to fail the authoritative read")
        } catch let error as WatchlistDestinationError {
            XCTAssertEqual(error, .transient)
        }
    }

    func testMalformedPlanningEntryFailsClosed() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "", json: """
        {"data":{"Viewer":{"id":7,"name":"someone"}}}
        """)
        http.stub(pathSuffix: "", json: """
        {"data":{"Page":{"pageInfo":{"hasNextPage":false},"mediaList":[
          {"media":null}
        ]}}}
        """)

        do {
            _ = try await makeDestination(http: http).fetchEntries()
            XCTFail("Expected malformed authoritative entry to fail the read")
        } catch {
            // Any failed read is safe; publishing an omission is not.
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

}
