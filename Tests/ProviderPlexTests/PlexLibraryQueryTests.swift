import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import ProviderPlex

final class PlexLibraryQueryTests: XCTestCase {
    func testIdentityScanKeepsMovieIDsWithoutRequestingPlaybackStreams() async throws {
        let http = StubHTTPClient()
        let page = #"{"MediaContainer":{"totalSize":1,"Metadata":[{"ratingKey":"7","type":"movie","title":"Moon","Guid":[{"id":"tmdb://17431"}]}]}}"#
        http.stubSequence(pathSuffix: "/library/sections/1/all", jsons: [page, page])
        let source = provider(http)
        let scan = try await IdentityEnrichment.$isBackgroundScan.withValue(true) {
            try await source.items(in: "1", kind: .movie, page: .init())
        }
        XCTAssertEqual(scan.items.first?.id, "7")
        XCTAssertEqual(scan.items.first?.providerIDs["Tmdb"], "17431")
        _ = try await source.items(in: "1", kind: .movie, page: .init())
        XCTAssertEqual(http.sentQueryItems.count, 2)
        let background = try XCTUnwrap(http.sentQueryItems.first)
        XCTAssertTrue(background.contains(.init(name: "includeGuids", value: "1")))
        XCTAssertFalse(background.contains { $0.value == "Stream" })
        XCTAssertTrue(try XCTUnwrap(http.sentQueryItems.last).contains(.init(name: "includeElements", value: "Stream")))
    }

    func testLastEpisodeDateAddedReversesTheGlobalSeriesOrderAcrossPages() async throws {
        let http = StubHTTPClient()
        func response(_ ids: [String], offset: Int) -> String {
            let rows = ids.map { #"{"ratingKey":"\#($0)","type":"show","title":"\#($0)"}"# }
            return #"{"MediaContainer":{"totalSize":3,"offset":\#(offset),"Metadata":[\#(rows.joined(separator: ","))]}}"#
        }
        let newest = response(["A"], offset: 0)
        http.stubSequence(pathSuffix: "/library/sections/1/all", jsons: [
            response(["A", "B"], offset: 0), newest, response(["B", "C"], offset: 1), newest
        ])
        let source = provider(http)
        XCTAssertTrue(source.supportedSortFields(in: "1", kind: .series).contains(.lastEpisodeDateAdded))
        XCTAssertFalse(source.supportedSortFields(in: "1", kind: .movie).contains(.lastEpisodeDateAdded))
        var page = PageRequest(limit: 2, sort: .init(field: .lastEpisodeDateAdded, direction: .descending),
                               filters: .init(year: 2020))
        let desc = try await source.items(in: "1", kind: .series, page: page)
        page.sort.direction = .ascending
        let asc = try await source.items(in: "1", kind: .series, page: page)
        let tail = try await source.items(in: "1", kind: .series, page: page.next())
        XCTAssertEqual(desc.items.map(\.id), ["A", "B"])
        XCTAssertEqual(asc.items.map(\.id) + tail.items.map(\.id), ["C", "B", "A"])
        XCTAssertEqual(tail.totalCount, 3)
        XCTAssertEqual(tail.startIndex, 2)
        for (index, query) in http.sentQueryItems.enumerated() {
            XCTAssertTrue(query.contains(.init(name: "type", value: "2")))
            XCTAssertTrue(query.contains(.init(name: "sort", value: "episode.addedAt:desc")))
            XCTAssertTrue(query.contains(.init(name: "year", value: "2020")))
            XCTAssertTrue(query.contains(.init(name: "X-Plex-Container-Start", value: index == 2 ? "1" : "0")))
            XCTAssertFalse(query.contains { $0.name == "includeElements" })
        }
    }

    func testBrowseFollowsServerCollectionPolicyWithoutRebuildingMembership() async throws {
        let http = StubHTTPClient()
        http.stubSequence(pathSuffix: "/library/sections/1/all", jsons: [
            #"{"MediaContainer":{"totalSize":2,"Metadata":[{"ratingKey":"set","type":"collection","title":"Cuts","childCount":2}]}}"#,
            #"{"MediaContainer":{"totalSize":2,"Metadata":[{"ratingKey":"movie","type":"movie","title":"Standalone","viewOffset":12000}]}}"#
        ])
        let source = provider(http)
        let request = PageRequest(limit: 1, collectionPresentation: .serverDefault)
        let first = try await source.items(in: "1", kind: .movie, page: request)
        let second = try await source.items(in: "1", kind: .movie, page: request.next())
        XCTAssertEqual(first.items.map(\.kind), [.collection])
        XCTAssertEqual(first.items.map(\.id), ["set"])
        XCTAssertEqual(second.items.map(\.id), ["movie"])
        XCTAssertEqual(second.items.first?.resumePosition, 12)
        XCTAssertEqual(first.totalCount, 2)
        XCTAssertEqual(second.startIndex, 1)
        XCTAssertEqual(second.totalCount, 2)
        XCTAssertEqual(http.sentPaths, Array(repeating: "/library/sections/1/all", count: 2))
        for query in http.sentQueryItems {
            XCTAssertTrue(query.contains(.init(name: "includeCollections", value: "1")))
            XCTAssertFalse(query.contains { ["includeElements", "includeOptionalElements"].contains($0.name) })
            XCTAssertTrue(query.contains(.init(name: "type", value: "1")))
            XCTAssertTrue(query.contains(.init(name: "includeGuids", value: "1")))
        }
    }

    func testGroupedBrowseRetainsReplacementCardsWhenStreamEnrichmentSilentlyDropsThem() async throws {
        let http = StreamSensitiveBrowseHTTPClient()
        let source = provider(http)
        let request = PageRequest(limit: 1, collectionPresentation: .serverDefault)
        let first = try await source.items(in: "1", kind: .movie, page: request)
        let second = try await source.items(in: "1", kind: .movie, page: request.next())

        XCTAssertEqual(first.items.map(\.id), ["cuts"])
        XCTAssertEqual(first.items.map(\.kind), [.collection])
        XCTAssertEqual(first.totalCount, 2)
        XCTAssertTrue(first.hasMore)
        XCTAssertEqual(second.items.map(\.id), ["visible-member"])
        XCTAssertEqual(second.items.first?.resumePosition, 12)
        XCTAssertEqual(second.startIndex, 1)
        XCTAssertEqual(second.totalCount, 2)
        XCTAssertFalse(second.hasMore)
        let queries = await http.queries
        XCTAssertEqual(queries.count, 2, "Do not retry HTTP 200 or scan collection membership.")
        for (offset, query) in queries.enumerated() {
            XCTAssertTrue(query.contains(.init(name: "X-Plex-Container-Start", value: String(offset))))
            XCTAssertTrue(query.contains(.init(name: "X-Plex-Container-Size", value: "1")))
            XCTAssertTrue(query.contains(.init(name: "sort", value: "titleSort:asc")))
            XCTAssertTrue(query.contains(.init(name: "includeCollections", value: "1")))
            XCTAssertTrue(query.contains(.init(name: "includeGuids", value: "1")))
            XCTAssertTrue(query.contains(.init(name: "type", value: "1")))
        }
    }

    private actor StreamSensitiveBrowseHTTPClient: HTTPClient {
        private(set) var queries: [[URLQueryItem]] = []

        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            guard endpoint.path == "/library/sections/1/all" else { throw AppError.notFound }
            queries.append(endpoint.queryItems)
            let start = Int(endpoint.queryItems.first { $0.name == "X-Plex-Container-Start" }?.value ?? "") ?? 0
            let size = Int(endpoint.queryItems.first { $0.name == "X-Plex-Container-Size" }?.value ?? "") ?? 1
            // The library hides collections by default; "cuts" overrides this to hide its members.
            var rows = [
                #"{"ratingKey":"cuts","type":"collection","title":"Cuts","childCount":2}"#,
                #"{"ratingKey":"visible-member","type":"movie","title":"Visible member","viewOffset":12000}"#
            ]
            if endpoint.queryItems.contains(where: {
                ["includeOptionalElements", "includeElements"].contains($0.name) && $0.value == "Stream"
            }) {
                rows.removeFirst()
            }
            let page = rows.dropFirst(start).prefix(size)
            let json = """
            {"MediaContainer":{"size":\(page.count),"totalSize":\(rows.count),"offset":\(start),
            "Metadata":[\(page.joined(separator: ","))]}}
            """
            return (Data(json.utf8), HTTPURLResponse(
                url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil
            )!)
        }
    }

    func testOnlyUnfilteredNameSortedMovieBrowseIncludesCollections() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections/1/all",
                  json: #"{"MediaContainer":{"totalSize":0,"Metadata":[]}}"#)
        http.stub(pathSuffix: "/library/sections/1/genre",
                  json: #"{"MediaContainer":{"Directory":[{"key":"42","title":"Drama"}]}}"#)
        let source = provider(http)
        let requests: [(MediaItemKind, PageRequest, String)] = [
            (.movie, .init(), "0"),
            (.movie, .init(collectionPresentation: .serverDefault), "1"),
            (.movie, .init(sort: .init(field: .name, direction: .descending), collectionPresentation: .serverDefault), "1"),
            (.movie, .init(sort: .init(field: .dateAdded, direction: .descending), collectionPresentation: .serverDefault), "0"),
            (.movie, .init(filters: .init(filter: .unwatched), collectionPresentation: .serverDefault), "0"),
            (.movie, .init(filters: .init(genre: "Drama"), collectionPresentation: .serverDefault), "0"),
            (.movie, .init(filters: .init(year: 2024), collectionPresentation: .serverDefault), "0"),
            (.series, .init(collectionPresentation: .serverDefault), "0"),
            (.series, .init(sort: .init(field: .random, direction: .ascending)), "0"),
            (.episode, .init(collectionPresentation: .serverDefault), "0")
        ]
        for (kind, request, expected) in requests {
            _ = try await source.items(in: "1", kind: kind, page: request)
            let query = try XCTUnwrap(http.queryItems(forPathSuffix: "/all"))
            XCTAssertEqual(query.first { $0.name == "includeCollections" }?.value, expected)
            XCTAssertEqual(
                query.contains(.init(name: "includeElements", value: "Stream")), expected == "0" && kind != .series
            )
            XCTAssertFalse(query.contains { $0.name == "includeOptionalElements" })
        }
        _ = try await source.libraryQueryInventory(
            in: "1", kind: .movie, page: .init(collectionPresentation: .serverDefault)
        )
        XCTAssertTrue(try XCTUnwrap(http.queryItems(forPathSuffix: "/all"))
            .contains(.init(name: "includeCollections", value: "0")))
    }

    func testGroupedAlphabetResolvesActualMixedPagePositionsInBothDirections() async throws {
        for direction: SortDirection in [.ascending, .descending] {
            let http = StubHTTPClient()
            let movie = #"{"ratingKey":"movie","type":"movie","title":"Apple"}"#
            let collection = #"{"ratingKey":"set","type":"collection","title":"Zebra cuts"}"#
            let rows = direction == .ascending ? [movie, collection] : [collection, movie]
            http.stubSequence(pathSuffix: "/library/sections/1/all", jsons: rows.map {
                #"{"MediaContainer":{"totalSize":2,"Metadata":["# + $0 + "]}}"
            })
            let source = provider(http)
            let request = PageRequest(
                sort: .init(field: .name, direction: direction), collectionPresentation: .serverDefault
            )
            let entries = try await source.libraryQueryLetterIndex(in: "1", kind: .movie, page: request)
            XCTAssertEqual(entries, LibraryLetterIndex.deferredEntries(direction: direction))
            XCTAssertTrue(http.sentPaths.isEmpty, "Do not scan a library just to show its alphabet rail.")
            let position = try await source.libraryQueryLetterPosition(
                in: "1", kind: .movie, letter: "Z", page: request
            )
            XCTAssertEqual(position, direction == .ascending ? 1 : 0)
            XCTAssertFalse(http.sentPaths.contains { $0.hasSuffix("/firstCharacter") })
            XCTAssertTrue(http.sentQueryItems.allSatisfy {
                $0.contains(.init(name: "includeCollections", value: "1"))
            })
        }
    }

    func testGroupedBrowseRejectsMissingNonemptyMetadata() async {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections/1/all", json: #"{"MediaContainer":{"size":1,"totalSize":1}}"#)
        do {
            _ = try await provider(http).items(
                in: "1", kind: .movie, page: .init(collectionPresentation: .serverDefault)
            )
            XCTFail("Missing rows cannot become an empty grouped library.")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
    }

    func testEpisodeInventoryRequestsPlexEpisodeType() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections/1/all", json: """
        {"MediaContainer":{"totalSize":1,"Metadata":[{
        "ratingKey":"episode","type":"episode","title":"Episode 3",
        "grandparentRatingKey":"show","grandparentTitle":"Show","parentIndex":2,"index":3
        }]}}
        """)
        let source = provider(http)
        let page = try await source.libraryQueryEpisodeInventory(
            in: "1", page: .init(filters: .init(filter: .atmos)))
        let query = try XCTUnwrap(http.queryItems(forPathSuffix: "/all"))
        XCTAssertEqual(query.first { $0.name == "type" }?.value, "4")
        let item = try XCTUnwrap(page.items.first)
        XCTAssertEqual(item.kind, .episode)
        XCTAssertEqual(item.seriesID, "show")
        XCTAssertEqual(item.seasonNumber, 2)
        XCTAssertEqual(item.episodeNumber, 3)
        XCTAssertEqual(page.totalCount, 1)
    }

    func testRandomFilterInventoryUsesStablePagingWithoutChangingNativeRandomBrowse() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections/1/all",
                  json: #"{"MediaContainer":{"totalSize":0,"Metadata":[]}}"#)
        let source = provider(http)
        let random = SortDescriptor(field: .random, direction: .descending)
        for offset in [0, 120] {
            _ = try await source.libraryQueryInventory(
                in: "1", kind: .movie,
                page: .init(startIndex: offset, sort: random, filters: .init(filter: .atmos)))
            let query = try XCTUnwrap(http.queryItems(forPathSuffix: "/all"))
            XCTAssertEqual(query.first { $0.name == "sort" }?.value, "titleSort:asc")
        }
        _ = try await source.items(in: "1", kind: .movie, page: .init(sort: random))
        let native = try XCTUnwrap(http.queryItems(forPathSuffix: "/all"))
        XCTAssertEqual(native.first { $0.name == "sort" }?.value, "random")
    }

    func testGenreAndYearFacetsRemainNativeAndLibraryScoped() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections/1/genre",
                  json: #"{"MediaContainer":{"Directory":[{"key":"42","title":"Drama"}]}}"#)
        http.stub(pathSuffix: "/library/sections/1/year",
                  json: #"{"MediaContainer":{"Directory":[{"key":"2024","title":"2024"},{"key":"2023","title":"2023"}]}}"#)
        let facets = try await provider(http).libraryQueryFacets(in: "1", kind: .movie)
        XCTAssertEqual(facets.genres, ["Drama"])
        XCTAssertEqual(facets.years, [2024, 2023])
        XCTAssertEqual(Set(http.sentPaths), ["/library/sections/1/genre", "/library/sections/1/year"])
        for suffix in ["/genre", "/year"] {
            XCTAssertTrue(try XCTUnwrap(http.queryItems(forPathSuffix: suffix)).contains(.init(name: "type", value: "1")))
        }
    }

    private func provider(_ http: any HTTPClient, history: TrackerWatchHistory? = nil) -> PlexProvider {
        PlexProvider(session: UserSession(
            server: MediaServer(id: "plex", name: "Plex", baseURL: URL(string: "https://plex.test")!, provider: .plex),
            userID: "user", userName: "User", deviceID: "device", accessToken: "test"
        ), trackerWatchHistory: history, http: http)
    }

    func testTrackerOnlyUnwatchedAndProgressSortNeverUsePlexWatchState() async throws {
        let stub = StubHTTPClient()
        let serverWatched = #"{"ratingKey":"1","type":"movie","title":"A","viewCount":2,"viewOffset":80000,"duration":600000,"Guid":[{"id":"tmdb://123"}]}"#
        let trackerWatched = #"{"ratingKey":"2","type":"movie","title":"B","duration":600000,"Guid":[{"id":"tmdb://456"}]}"#
        stub.stub(pathSuffix: "/library/sections/1/all", json: """
        {"MediaContainer":{"totalSize":2,"Metadata":[\(serverWatched),\(trackerWatched)]}}
        """)
        stub.stub(pathSuffix: "/library/metadata/1", json: #"{"MediaContainer":{"Metadata":[\#(serverWatched)]}}"#)
        let history = TrackerWatchHistory(enabled: true)
        let snapshot = try TrackerHistorySnapshot(trackerID: "trakt", connectionID: "viewer", observations: [
            TrackerHistoryObservation(recordID: "seen", kind: .movie, identities: [.external(source: "tmdb", value: "456")],
                                      fact: .watched(at: nil))
        ], expectedCount: 1)
        await history.replace(snapshots: [snapshot])
        let source = provider(stub, history: history)
        let page = try await source.items(in: "1", kind: .movie, page: .init(
            sort: .init(field: .progress, direction: .descending), filters: .init(filter: .unwatched)
        ))
        XCTAssertEqual(page.items.map(\.id), ["1"])
        XCTAssertFalse(try XCTUnwrap(page.items.first).hasBeenPlayed)
        let query = try XCTUnwrap(stub.queryItems(forPathSuffix: "/all"))
        XCTAssertFalse(query.contains { $0.name == "unwatched" || $0.value?.contains("viewOffset") == true })
    }

    func testSeriesWatchFiltersExcludeShowsWithOnlyUnplayedSpecials() async throws {
        let http = StubHTTPClient()
        let series = """
        {"MediaContainer":{"totalSize":1,"Metadata":[
          {"ratingKey":"1","type":"show","title":"Show","leafCount":2,"viewedLeafCount":1}]}}
        """
        http.stub(pathSuffix: "/library/all", json: """
        {"MediaContainer":{"totalSize":1,"Metadata":[
          {"ratingKey":"11","type":"season","index":0,"parentRatingKey":"1"}]}}
        """)
        http.stub(pathSuffix: "/library/metadata/11", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"11","type":"season","index":0,"parentRatingKey":"1","leafCount":1,"viewedLeafCount":0}]}}
        """)
        let episodes = """
        {"MediaContainer":{"totalSize":2,"Metadata":[
          {"ratingKey":"21","type":"episode","grandparentRatingKey":"1","parentIndex":1,"index":1,"viewCount":1},
          {"ratingKey":"22","type":"episode","grandparentRatingKey":"1","parentIndex":0,"index":1,"viewCount":0}]}}
        """
        http.stubSequence(pathSuffix: "/library/sections/1/all", jsons: [series, series, episodes])
        let source = provider(http)
        for filter in [LibraryFilter.unwatched, .inProgress] {
            let page = try await source.items(in: "1", kind: .series, page: .init(filters: .init(filter: filter)))
            XCTAssertTrue(page.items.isEmpty)
            XCTAssertEqual(page.totalCount, 0)
            if filter == .unwatched {
                XCTAssertFalse(http.sentQueryItems.joined().contains(.init(name: "type", value: "4")))
            }
        }
        XCTAssertFalse(http.sentQueryItems.joined().contains { $0.name == "unwatched" || $0.name == "inProgress" })
    }

    func testNativePredicatesUseProviderGenreIDsAndCacheTheirResolution() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections/1/genre",
                  json: #"{"MediaContainer":{"Directory":[{"key":"42","title":"Drama"}]}}"#)
        http.stub(pathSuffix: "/library/sections/1/all",
                  json: #"{"MediaContainer":{"totalSize":0,"Metadata":[]}}"#)
        let source = provider(http)
        let request = PageRequest(filters: .init(filter: .unwatched, genre: "Drama", year: 2024))
        _ = try await source.items(in: "1", kind: .movie, page: request)
        _ = try await source.items(in: "1", kind: .movie, page: request.next())
        let query = try XCTUnwrap(http.queryItems(forPathSuffix: "/all"))
        XCTAssertTrue(query.contains(.init(name: "unwatched", value: "1")))
        XCTAssertTrue(query.contains(.init(name: "genre", value: "42")))
        XCTAssertTrue(query.contains(.init(name: "year", value: "2024")))
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/genre") }.count, 1)
    }

    func testInventoryRejectsAnUnverifiedTotal() async {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections/1/all",
                  json: #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"1","title":"Movie","type":"movie"}]}}"#)
        do {
            _ = try await provider(http).libraryQueryInventory(in: "1", kind: .movie, page: .init())
            XCTFail("Missing total must not look like a complete one-item library")
        } catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
    }

    func testInventoryRecognizesAtmosOnANondefaultAudioTrack() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections/1/all", json: """
        {"MediaContainer":{"totalSize":1,"Metadata":[{"ratingKey":"1","title":"Movie","type":"movie",
        "Media":[{"id":1,"Part":[{"Stream":[{"streamType":2,"codec":"aac","selected":true},
        {"streamType":2,"codec":"eac3","displayTitle":"English (Dolby Atmos)"}]}]}]}]}}
        """)
        let page = try await provider(http).libraryQueryInventory(in: "1", kind: .movie,
                                                                 page: .init(filters: .init(filter: .atmos)))
        XCTAssertTrue(try XCTUnwrap(page.items.first).librarySortValues?.hasAtmos == true)
    }
}
