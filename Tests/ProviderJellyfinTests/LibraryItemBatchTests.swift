import CoreModels
import XCTest
@testable import ProviderJellyfin

final class LibraryItemBatchTests: XCTestCase {
    private func provider(_ kind: ProviderKind, http: StubHTTPClient) -> JellyfinProvider {
        JellyfinProvider(session: .init(
            server: .init(id: "server", name: "Fixture", baseURL: URL(string: "https://fixture.test")!,
                          provider: kind),
            userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture"
        ), http: http)
    }

    @MainActor
    func testWarmTraktRowsBatchFreshEpisodesAndRecoverRemovedHints() async throws {
        let http = StubHTTPClient()
        let history = TrackerWatchHistory(enabled: true)
        let source = JellyfinProvider(session: provider(.emby, http: http).session,
                                      trackerWatchHistory: history, http: http)
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer", observations: [
            .init(recordID: "watch", kind: .episode, identities: [.external(source: "series-tvdb:s1e1", value: "7")],
                  season: 1, episode: 1, requiresExactEpisodeIdentity: true, fact: .watched(at: Date()))
        ], expectedCount: 1)])
        http.stub(pathSuffix: "/Views", json: #"{"Items":[{"Id":"tv","CollectionType":"tvshows"}]}"#)
        http.stub(pathSuffix: "/Items", requiring: [.init(name: "ParentId", value: "tv")], json: """
        {"Items":[{"Id":"show","Type":"Series","ProviderIds":{"Tvdb":"7"}}],"TotalRecordCount":1}
        """)
        let path = "/Shows/show/Episodes"
        let first = #"{"Id":"a","Type":"Episode","SeriesId":"show","ParentIndexNumber":1,"IndexNumber":1}"#
        func page(_ id: String, _ name: String) -> String {
            """
            {"Items":[\(first),{"Id":"\(id)","Name":"\(name)","Type":"Episode","SeriesId":"show",
                "ParentIndexNumber":1,"IndexNumber":2}],"TotalRecordCount":2}
            """
        }
        http.stubSequence(pathSuffix: path, jsons: [page("b", "Original"), page("c", "Replacement")])
        func load() async throws -> [MediaItem] {
            try await TrackerHistoryFeed(provider: source, accountID: source.accountID).items(.combined)
        }
        let cold = try await load()
        XCTAssertEqual(cold.map(\.id), ["b"])
        XCTAssertEqual(http.sentPaths, ["/Users/viewer/Views", "/Users/viewer/Items", path],
                       "Tracker matching should not wait for an unrelated Collections probe")
        http.stub(pathSuffix: "/Items", requiring: [.init(name: "Ids", value: "a,b")], json: #"{"Items":[]}"#)
        let replaced = try await load()
        XCTAssertEqual(replaced.map(\.id), ["c"])
        XCTAssertTrue(http.sentQueryItems.joined().contains(.init(name: "Ids", value: "a,b")))
        http.stub(pathSuffix: "/Items", requiring: [.init(name: "Ids", value: "a,c")], json: page("c", "Current"))
        let warm = try await load()
        XCTAssertEqual(warm.map(\.title), ["Current"])
        XCTAssertEqual(http.sentPaths.filter { $0 == path }.count, 2)
    }

    @MainActor
    func testTraktTargetsTheActivePauseAndFollowsAFinaleWithoutReadingTheShow() async throws {
        let http = StubHTTPClient()
        let history = TrackerWatchHistory(enabled: true)
        let source = JellyfinProvider(session: provider(.jellyfin, http: http).session,
                                      trackerWatchHistory: history, http: http)
        let date = Date(timeIntervalSince1970: 100)
        func event(_ id: String, _ episode: Int, _ fact: TrackerHistoryObservation.Fact) throws -> TrackerHistoryObservation {
            try .init(recordID: id, kind: .episode,
                      identities: [.external(source: "series-tvdb:s2e\(episode)", value: "7")],
                      season: 2, episode: episode, requiresExactEpisodeIdentity: true, fact: fact)
        }
        let watched = try event("watch", 8, .watched(at: date))
        let stale = try event("old", 8, .pausedPercentage(percent: 20, updatedAt: date.addingTimeInterval(-1)))
        let pause = try event("pause", 4, .pausedPercentage(percent: 25, updatedAt: date.addingTimeInterval(1)))
        http.stub(pathSuffix: "/Views", json: #"{"Items":[{"Id":"tv","CollectionType":"tvshows"}]}"#)
        http.stub(pathSuffix: "/Items", requiring: [.init(name: "ParentId", value: "tv")], json: """
        {"Items":[{"Id":"show","Type":"Series","ProviderIds":{"Tvdb":"7"}}],"TotalRecordCount":1}
        """)
        let path = "/Shows/show/Episodes"
        http.stub(pathSuffix: path, requiring: [.init(name: "Season", value: "2"), .init(name: "StartIndex", value: "3")], json: """
        {"Items":[{"Id":"pause","Type":"Episode","SeriesId":"show","ParentIndexNumber":2,"IndexNumber":4,
                   "RunTimeTicks":36000000000}],"TotalRecordCount":4}
        """)
        let finale = #"{"Id":"finale","Type":"Episode","SeriesId":"show","ParentIndexNumber":2,"IndexNumber":8}"#
        http.stub(pathSuffix: path, requiring: [.init(name: "Season", value: "2"), .init(name: "StartIndex", value: "7")],
                  json: #"{"Items":[\#(finale)],"TotalRecordCount":8}"#)
        http.stub(pathSuffix: path, requiring: [.init(name: "StartItemId", value: "finale")], json: """
        {"Items":[\(finale),{"Id":"next","Type":"Episode","SeriesId":"show","ParentIndexNumber":3,"IndexNumber":1,
                             "UserData":{"Played":true}}],"TotalRecordCount":4000}
        """)
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer",
                                              observations: [pause, watched, stale], expectedCount: 3)])
        let resumed = try await TrackerHistoryFeed(provider: source, accountID: source.accountID).items(.combined)
        XCTAssertEqual(resumed.map(\.id), ["pause"])
        XCTAssertEqual(resumed.first?.resumePosition, 900)
        XCTAssertEqual(http.sentPaths.filter { $0 == path }.count, 1)

        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer",
                                              observations: [watched, stale], expectedCount: 2)])
        let next = try await TrackerHistoryFeed(provider: source, accountID: source.accountID).items(.combined)
        XCTAssertEqual(next.map(\.id), ["next"])
        XCTAssertEqual(next.first?.lastPlayedAt, date)
        let queries = zip(http.sentPaths, http.sentQueryItems).filter { $0.0 == path }.map(\.1)
        XCTAssertEqual(queries.count, 3)
        XCTAssertTrue(queries.allSatisfy { $0.contains(.init(name: "Limit", value: "3")) })
        XCTAssertFalse(try XCTUnwrap(queries.last).contains { $0.name == "StartIndex" })
        XCTAssertFalse(http.sentQueryItems.joined().contains(.init(name: "IncludeItemTypes", value: "Episode")))

        http.stubSequence(pathSuffix: path, jsons: [
            #"{"Items":[\#(finale)],"TotalRecordCount":8}"#,
            #"{"Items":[\#(finale),{"Id":"new","Type":"Episode","SeriesId":"show","ParentIndexNumber":3,"IndexNumber":1}]}"#
        ])
        let completed = try await TrackerHistoryFeed(provider: source, accountID: source.accountID).items(.combined)
        XCTAssertTrue(completed.isEmpty)
        let updated = try await TrackerHistoryFeed(provider: source, accountID: source.accountID).items(.combined)
        XCTAssertEqual(updated.map(\.id), ["new"])
        XCTAssertEqual(http.sentPaths.filter { $0 == path }.count, 5)
    }

    @MainActor
    func testRewatchSkipsCompletedAndUnavailableSuccessorsAndRechecksAccess() async throws {
        let http = StubHTTPClient()
        let history = TrackerWatchHistory(enabled: true)
        let source = JellyfinProvider(session: provider(.jellyfin, http: http).session,
                                      trackerWatchHistory: history, http: http)
        let records = try [1, 2, 3].map { number in
            try TrackerHistoryObservation(recordID: "watch\(number)", kind: .episode,
                identities: [.external(source: "series-tvdb:s1e\(number)", value: "7")],
                season: 1, episode: number, requiresExactEpisodeIdentity: true,
                fact: .watched(at: Date(timeIntervalSince1970: Double(10 - number))))
        }
        history.replace(snapshots: [try .init(trackerID: "trakt", connectionID: "viewer",
                                              observations: records, expectedCount: records.count)])
        http.stub(pathSuffix: "/Views", json: #"{"Items":[{"Id":"tv","CollectionType":"tvshows","Remux":{}}]}"#)
        http.stub(pathSuffix: "/Items", requiring: [.init(name: "ParentId", value: "tv")], json: """
        {"Items":[{"Id":"show","Type":"Series","ProviderIds":{"Tvdb":"7"}}],"TotalRecordCount":1}
        """)
        func episode(_ number: Int, extra: String = "") -> String {
            #"{"Id":"e\#(number)","SeriesId":"show","Type":"Episode","ParentIndexNumber":1,"IndexNumber":\#(number)\#(extra)}"#
        }
        let path = "/Shows/show/Episodes"
        http.stub(pathSuffix: path, requiring: [.init(name: "Season", value: "1")], json: """
        {"Items":[\(episode(1)),\(episode(2)),\(episode(3))],"TotalRecordCount":6}
        """)
        let future = episode(4, extra: #","Remux":{"HasVerifiedSource":false},"PremiereDate":"2099-01-01T00:00:00Z""#)
        let placeholder = episode(5, extra: #","PlayAccess":"None""#)
        http.stub(pathSuffix: path, requiring: [.init(name: "StartItemId", value: "e3")], json: """
        {"Items":[\(episode(3)),\(future),\(placeholder),\(episode(6))],"TotalRecordCount":6}
        """)
        let rows = try await TrackerHistoryFeed(provider: source, accountID: source.accountID).items(.combined)
        XCTAssertEqual(rows.map(\.id), ["e6"])
        http.stub(pathSuffix: "/Items", requiring: [.init(name: "Ids", value: "e1,e2")], json: "{}", status: 403)
        do {
            _ = try await TrackerHistoryFeed(provider: source, accountID: source.accountID).items(.combined)
            XCTFail("A previous match cannot survive lost access")
        } catch AppError.unauthorized {}
    }

    @MainActor
    func testIgnoredContinuationUsesOnlyTheVerifiedShowRoster() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            let history = TrackerWatchHistory(enabled: true)
            let source = JellyfinProvider(session: provider(kind, http: http).session,
                                          trackerWatchHistory: history, http: http)
            history.replace(snapshots: [try .init(trackerID: "simkl", connectionID: "viewer", observations: [
                .init(recordID: "watch", kind: .episode, identities: [.external(source: "series-tvdb:s1e2", value: "7")],
                      season: 1, episode: 2, fact: .watched(at: Date()))
            ], expectedCount: 1)])
            http.stub(pathSuffix: "/Views", json: #"{"Items":[{"Id":"tv","CollectionType":"tvshows"}]}"#)
            http.stub(pathSuffix: "/Items", requiring: [.init(name: "ParentId", value: "tv")], json: """
            {"Items":[{"Id":"show","Type":"Series","ProviderIds":{"Tvdb":"7"}}],"TotalRecordCount":1}
            """)
            let path = "/Shows/show/Episodes"
            let anchor = #"{"Id":"a","Type":"Episode","SeriesId":"show","ParentIndexNumber":1,"IndexNumber":2}"#
            http.stub(pathSuffix: path, requiring: [.init(name: "Season", value: "1")],
                      json: #"{"Items":[\#(anchor)],"TotalRecordCount":2}"#)
            http.stub(pathSuffix: path, requiring: [.init(name: "StartItemId", value: "a")], json: """
            {"Items":[{"Id":"wrong","Type":"Episode","SeriesId":"show","ParentIndexNumber":1,"IndexNumber":1}]}
            """)
            http.stub(pathSuffix: "/Items", requiring: [.init(name: "ParentId", value: "show")], json: """
            {"Items":[\(anchor),{"Id":"next","Type":"Episode","SeriesId":"show","ParentIndexNumber":2,"IndexNumber":1}],
             "TotalRecordCount":2}
            """)
            let rows = try await TrackerHistoryFeed(provider: source, accountID: source.accountID).items(.combined)
            XCTAssertEqual(rows.map(\.id), ["next"])
            XCTAssertEqual(http.sentPaths.filter { $0 == path }.count, 2)
        }
    }

    func testEpisodeWindowRejectsMismatchedShowsAndContinuations() async throws {
        let http = StubHTTPClient()
        let source = provider(.jellyfin, http: http)
        http.stubSequence(pathSuffix: "/Shows/show/Episodes", jsons: [
            #"{"Items":[{"Id":"a","Type":"Episode","SeriesId":"other","ParentIndexNumber":1,"IndexNumber":1}],"TotalRecordCount":1}"#,
            #"{"Items":[{"Id":"wrong","Type":"Episode","SeriesId":"show","ParentIndexNumber":1,"IndexNumber":1}]}"#
        ])
        do {
            _ = try await source.trackerWindow(seriesID: "show", at: .init(season: 1, episode: 1))
            XCTFail("Wrong show")
        } catch AppError.invalidResponse {}
        do {
            _ = try await source.trackerWindow(seriesID: "show", startingAt: "a", extended: false)
            XCTFail("Missing continuation anchor")
        } catch AppError.invalidResponse {}
    }

    func testEmptyOffsetWithZeroTotalDoesNotHideASparseSeason() async throws {
        let http = StubHTTPClient()
        let path = "/Shows/show/Episodes"
        http.stub(pathSuffix: path, requiring: [.init(name: "StartIndex", value: "7")],
                  json: #"{"Items":[],"TotalRecordCount":0}"#)
        http.stub(pathSuffix: path, requiring: [.init(name: "StartIndex", value: "0")], json: """
        {"Items":[{"Id":"only","Type":"Episode","SeriesId":"show","ParentIndexNumber":3,"IndexNumber":8}],
         "TotalRecordCount":1}
        """)
        let rows = try await provider(.emby, http: http).trackerWindow(seriesID: "show", at: .init(season: 3, episode: 8))
        XCTAssertEqual(rows.map(\.id), ["only"])
        XCTAssertEqual(http.sentPaths, [path, path])
    }

    func testSparseSeasonFindsActualEpisodeRatherThanTreatingItsNumberAsAnOffset() async throws {
        let http = StubHTTPClient()
        let path = "/Shows/show/Episodes"
        http.stub(pathSuffix: path, requiring: [.init(name: "StartIndex", value: "182")],
                  json: #"{"Items":[],"TotalRecordCount":35}"#)
        http.stub(pathSuffix: path, requiring: [.init(name: "StartIndex", value: "17")], json: """
        {"Items":[{"Id":"a","Type":"Episode","SeriesId":"show","ParentIndexNumber":30,"IndexNumber":182},
                  {"Id":"b","Type":"Episode","SeriesId":"show","ParentIndexNumber":30,"IndexNumber":183},
                  {"Id":"c","Type":"Episode","SeriesId":"show","ParentIndexNumber":30,"IndexNumber":185}],
         "TotalRecordCount":35}
        """)
        let rows = try await provider(.jellyfin, http: http).trackerWindow(seriesID: "show", at: .init(season: 30, episode: 183))
        XCTAssertEqual(rows.map(\.id), ["b", "c"])
        XCTAssertEqual(http.sentPaths, [path, path])
    }

    @MainActor
    func testVirtualViewConfirmsIndexedResumesAgainstLiveMembership() async throws {
        let http = StubHTTPClient()
        let history = TrackerWatchHistory(enabled: true)
        let source = JellyfinProvider(session: provider(.jellyfin, http: http).session,
                                      trackerWatchHistory: history, http: http)
        let identity = MediaIdentity.external(source: "tmdb", value: "11")
        history.replace(snapshots: [try TrackerHistorySnapshot(
            trackerID: "trakt", connectionID: "viewer", observations: [
                .init(recordID: "pause", kind: .movie, identities: [identity],
                      fact: .pausedPercentage(percent: 25, updatedAt: nil))
            ], expectedCount: 1
        )])
        let index = IdentityIndexSnapshotStore(.init(byIdentity: [
            identity: ["present", "removed"].map {
                .init(accountID: source.accountID, itemID: $0, libraryID: "movies", kind: .movie)
            }
        ]))
        history.libraryIndex = index
        http.stub(pathSuffix: "/Views", json: #"{"Items":[{"Id":"movies","Name":"Movies","CollectionType":"movies"}]}"#)
        let control = [URLQueryItem(name: "Ids", value: "movies,present")]
        http.stub(pathSuffix: "/Items", requiring: control + [.init(name: "ParentId", value: "movies")],
                  json: #"{"Items":[{"Id":"present","Type":"Movie"}]}"#)
        http.stub(pathSuffix: "/Items", requiring: control,
                  json: #"{"Items":[{"Id":"movies","Type":"CollectionFolder"},{"Id":"present","Type":"Movie"}]}"#)
        http.stub(pathSuffix: "/Items", requiring: [
            .init(name: "ParentId", value: "movies"), .init(name: "Ids", value: "present,removed"),
            .init(name: "Recursive", value: "true")
        ], json: """
        {"Items":[{"Id":"present","Name":"Film","Type":"Movie","ProviderIds":{"Tmdb":"11"},
                   "RunTimeTicks":36000000000}],"TotalRecordCount":1}
        """)
        let feed = TrackerHistoryFeed(provider: source, accountID: source.accountID)
        let rows = try await feed.items(.resume)
        XCTAssertEqual(rows.map(\.id), ["present"])
        XCTAssertEqual(rows.first?.resumePosition, 900)
        XCTAssertEqual(rows.first?.libraryID, "movies")
        withExtendedLifetime(index) {}
    }

    func testParentlessTitleCannotBypassIgnoredLibraryFilter() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Items", requiring: [.init(name: "Ids", value: "film")],
                  json: #"{"Items":[{"Id":"film","Type":"Movie"}]}"#)
        http.stub(pathSuffix: "/Items", requiring: [.init(name: "Ids", value: "film,library")],
                  json: #"{"Items":[{"Id":"library","Type":"CollectionFolder"},{"Id":"film","Type":"Movie"}]}"#)
        http.stub(pathSuffix: "/Items/film/Ancestors", json: #"[{"Id":"elsewhere"}]"#)
        let rows = try await provider(.jellyfin, http: http).trackerTitles(ids: ["film"], in: "library")
        XCTAssertTrue(rows.isEmpty)
    }

    func testTrackerMembershipVerifiesNestedTitlesWithoutWalkingTheLibrary() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Users/viewer/Items", requiring: [.init(name: "Ids", value: "1,2,3,4")], json: """
            {"Items":[{"Id":"1","Type":"Movie","Name":"Direct","ParentId":"library"},
                      {"Id":"2","Type":"Movie","Name":"Nested","ParentId":"folder"},
                      {"Id":"3","Type":"Movie","Name":"Sibling","ParentId":"folder"},
                      {"Id":"4","Type":"Movie","Name":"Moved","ParentId":"elsewhere"}]}
            """)
            http.stub(pathSuffix: "/Items/2/Ancestors", requiring: [.init(name: "UserId", value: "viewer")],
                      json: #"[{"Id":"folder"},{"Id":"library"}]"#)
            http.stub(pathSuffix: "/Items/4/Ancestors", requiring: [.init(name: "UserId", value: "viewer")],
                      json: #"[{"Id":"elsewhere"}]"#)
            let rows = try await provider(kind, http: http).trackerTitles(ids: ["1", "2", "3", "4"], in: "library")
            XCTAssertEqual(rows.map(\.id), ["1", "2", "3"])
            XCTAssertTrue(rows.allSatisfy { $0.libraryID == "library" })
            XCTAssertEqual(http.sentPaths.sorted(), ["/Items/2/Ancestors", "/Items/4/Ancestors", "/Users/viewer/Items"])
        }
    }

    func testJellyfinAndEmbyBatchNativeCardsWithoutPlaybackProbes() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Users/viewer/Items", json: """
            {"Items":[
              {"Id":"2","Type":"Series","Name":"Curated series","ProviderIds":{"Tmdb":"22"}},
              {"Id":"1","Type":"Movie","Name":"Curated movie","ProviderIds":{"Tmdb":"11"},
               "ImageTags":{"Primary":"poster"},"RunTimeTicks":1000000000,
               "UserData":{"Played":true,"PlaybackPositionTicks":370000000}}
            ]}
            """)
            let items = try await provider(kind, http: http).libraryItems(ids: ["1", "2", "1"])
            XCTAssertEqual(items.map(\.title), ["Curated series", "Curated movie"])
            let movie = try XCTUnwrap(items.first { $0.id == "1" })
            XCTAssertEqual(movie.providerIDs["Tmdb"], "11")
            XCTAssertFalse(movie.isPlayed)
            XCTAssertTrue(movie.hasBeenPlayed)
            XCTAssertEqual(movie.resumePosition, 37)
            XCTAssertNotNil(movie.posterURL)
            XCTAssertEqual(http.sentPaths, ["/Users/viewer/Items"])
            let query = Dictionary(uniqueKeysWithValues: try XCTUnwrap(http.sentQueryItems.first).map {
                ($0.name, $0.value ?? "")
            })
            XCTAssertEqual(query["Ids"], "1,2")
            XCTAssertEqual(query["Limit"], "2")
            XCTAssertEqual(query["EnableUserData"], "true")
            XCTAssertEqual(query["EnableImages"], "true")
            XCTAssertFalse(query["Fields", default: ""].contains("MediaSources"))
            XCTAssertEqual(query["EnableTotalRecordCount"], "false")
        }
    }

    func testPartialBatchRemainsPartialAndNeverInventsAnItem() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Users/viewer/Items", json: #"{"Items":[{"Id":"2","Type":"Movie","Name":"Native"}]}"#)
            let items = try await provider(kind, http: http).libraryItems(ids: ["1", "2"])
            XCTAssertEqual(items.map(\.id), ["2"])
        }
    }

    func testUnexpectedAndDuplicateResponsesFailExplicitly() async {
        for kind in [ProviderKind.jellyfin, .emby] {
            for body in [
                #"{"Items":[{"Id":"other","Type":"Movie"}]}"#,
                #"{"Items":[{"Id":"1","Type":"Movie"},{"Id":"1","Type":"Movie"}]}"#
            ] {
                let http = StubHTTPClient()
                http.stub(pathSuffix: "/Users/viewer/Items", json: body)
                do {
                    _ = try await provider(kind, http: http).libraryItems(ids: ["1"])
                    XCTFail("Unrequested or ambiguous metadata must be rejected.")
                } catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
            }
        }
    }

    func testInvalidAndOversizedRequestsNeverReachEitherServer() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            let provider = provider(kind, http: http)
            let empty = try await provider.libraryItems(ids: [])
            XCTAssertTrue(empty.isEmpty)
            for ids in [[""], ["1,2"], [" 1"], (0..<51).map(String.init)] {
                do {
                    _ = try await provider.libraryItems(ids: ids)
                    XCTFail("Invalid request must fail before transport.")
                } catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
            }
            XCTAssertTrue(http.sentPaths.isEmpty)
        }
    }
}
