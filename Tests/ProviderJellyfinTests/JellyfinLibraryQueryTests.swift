import CoreModels
import Foundation
import XCTest
@testable import ProviderJellyfin

final class JellyfinLibraryQueryTests: XCTestCase {
    func testRestoredRemuxLibraryUsesExplicitNameOrderAcrossPagesAndAlphabetJumps() async throws {
        let http = StubHTTPClient()
        let apple = #"{"Id":"a","Name":"Apple","Type":"Movie","SortName":"apple","Remux":{}}"#
        let zebra = #"{"Id":"z","Name":"Zebra","Type":"Movie","SortName":"zebra","Remux":{}}"#
        http.stubSequence(pathSuffix: "/Items", jsons: [zebra, apple, zebra, apple, zebra].map {
            #"{"Items":["# + $0 + #"],"TotalRecordCount":2}"#
        })
        let source = provider(http)
        var page = PageRequest(limit: 1, collectionPresentation: .serverDefault)
        let first = try await source.items(in: "movies", kind: .movie, page: page)
        page.startIndex = 1
        let second = try await source.items(in: "movies", kind: .movie, page: page)
        XCTAssertEqual((first.items + second.items).map(\.id), ["a", "z"])
        let jump = try await source.libraryQueryLetterPosition(in: "movies", kind: .movie, letter: "Z", page: page)
        XCTAssertEqual(jump, 1)
        XCTAssertEqual(http.sentQueryItems.map { query in query.first { $0.name == "SortBy" }?.value },
                       ["SortName", "SeriesSortName", "SeriesSortName", "SeriesSortName", "SeriesSortName"])
        XCTAssertEqual(http.sentQueryItems[0].filter { $0.name != "SortBy" },
                       http.sentQueryItems[1].filter { $0.name != "SortBy" })
    }

    func testRemuxViewSelectsTitleKeyBeforeFirstPageWithoutChangingOtherSortsOrServers() async throws {
        for kind: ProviderKind in [.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Views", json: #"{"Items":[{"Id":"tv","CollectionType":"tvshows","Remux":{"CollectionKind":"smart"}}]}"#)
            http.stub(pathSuffix: "/Items", json: #"{"Items":[],"TotalRecordCount":0}"#)
            let source = provider(http, kind: kind)
            _ = try await source.libraries()
            for (type, field, key): (MediaItemKind, SortField, String) in [
                (.series, .name, kind == .jellyfin ? "SeriesSortName" : "SortName"),
                (.episode, .name, "SortName"), (.series, .year, "ProductionYear")
            ] {
                _ = try await source.items(in: "tv", kind: type, page: .init(sort: .init(field: field, direction: .descending)))
                let query = try XCTUnwrap(http.sentQueryItems.last)
                XCTAssertTrue(query.contains(.init(name: "SortBy", value: key)))
                XCTAssertTrue(query.contains(.init(name: "SortOrder", value: "Descending")))
            }
        }
    }

    func testMixedEmbyLibraryUsesOneScopedTitleQueryAndPreservesRawFolders() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Views", json: """
        {"Items":[{"Id":"mixed","Name":"Cinema","Type":"CollectionFolder","CollectionType":"mixed"},
                  {"Id":"unspecified","Type":"CollectionFolder"},{"Id":"folder","Type":"Folder"},
                  {"Id":"music","Type":"CollectionFolder","CollectionType":"music"},
                  {"Id":"other","Type":"CollectionFolder","CollectionType":"other"}]}
        """)
        http.stub(pathSuffix: "/Items", json: """
        {"Items":[{"Id":"film","Name":"Film","Type":"Movie"},{"Id":"show","Name":"Show","Type":"Series"}],"TotalRecordCount":10}
        """)
        let source = provider(http, kind: .emby)
        let libraries = try await source.libraries()
        XCTAssertEqual(libraries.map(\.kind), [.mixedLibrary, .mixedLibrary, .folder, .folder, .folder])
        let library = try XCTUnwrap(libraries.first)
        let page = try await source.items(in: library.id, kind: library.kind, page: .init(startIndex: 2, limit: 2))
        XCTAssertEqual(page.items.map(\.kind), [.movie, .series])
        XCTAssertEqual(page.totalCount, 10)
        let flat = try XCTUnwrap(http.queryItems(forPathSuffix: "/Items"))
        for (name, value) in [("ParentId", "mixed"), ("IncludeItemTypes", "Movie,Series"),
                              ("Recursive", "true"), ("StartIndex", "2"), ("Limit", "2")] {
            XCTAssertTrue(flat.contains(.init(name: name, value: value)))
        }
        _ = try await source.items(in: library.id, kind: .folder, page: .init())
        let folders = try XCTUnwrap(http.queryItems(forPathSuffix: "/Items"))
        XCTAssertTrue(folders.contains(.init(name: "ParentId", value: library.id)))
        XCTAssertFalse(folders.contains { $0.name == "IncludeItemTypes" || ($0.name == "Recursive" && $0.value == "true") })
        let jellyfin = try await provider(http).libraries()
        XCTAssertTrue(jellyfin.allSatisfy { $0.kind == .folder })
    }

    func testHomeRowSourcesExplicitlyRequestReleaseAndSortMetadata() async throws {
        for kind: ProviderKind in [.jellyfin, .emby] {
            let http = StubHTTPClient()
            for path in ["/Items", "/Resume", "/NextUp", "/Recordings"] {
                http.stub(pathSuffix: path, json: #"{"Items":[],"TotalRecordCount":0}"#)
            }
            http.stub(pathSuffix: "/Latest", json: "[]")
            http.stub(pathSuffix: "/Recommendations", json: "[]")
            let client = JellyfinClient(
                baseURL: URL(string: "https://jellyfin.test")!, deviceProfile: .init(deviceID: "device"),
                providerKind: kind, token: "test", http: http
            )
            _ = try await client.items(userID: "user", parentID: "movies", includeItemTypes: ["Movie"],
                                       recursive: true, startIndex: 0, limit: 20,
                                       sort: .init(field: .name, direction: .ascending))
            _ = try await client.items(userID: "user", parentID: "movies", includeItemTypes: ["Movie"],
                                       recursive: true, startIndex: 0, limit: 20,
                                       sort: .init(field: .name, direction: .ascending), fields: "MediaStreams")
            _ = try await client.collectionMembers(userID: "user", collectionID: "collection", page: .init())
            _ = try await client.playlistItems(userID: "user", playlistID: "playlist", start: 0, limit: 20)
            _ = try await client.resumeItems(userID: "user", limit: 20)
            _ = try await client.nextUpItems(userID: "user", limit: 20)
            _ = try await client.latestItems(userID: "user", limit: 20)
            _ = try await client.nativeHomeItems(userID: "user", sectionID: "recommendations", limit: 20, parentID: nil)
            _ = try await client.activeHomeRecordings(userID: "user", limit: 20)
            _ = try await client.movieRecommendations(userID: "user", parentID: "movies", limit: 20)
            _ = try await client.libraryItems(userID: "user", ids: ["movie"])
            XCTAssertEqual(http.sentQueryItems.count, 11)
            for query in http.sentQueryItems {
                let fields = Set(try XCTUnwrap(query.first { $0.name.lowercased() == "fields" }?.value)
                    .split(separator: ",").map(String.init))
                XCTAssertTrue(Set(["ProductionYear", "PremiereDate", "SortName", "DateCreated"]).isSubset(of: fields))
            }
        }
    }

    func testBrowseLeavesCollectionPolicyToEachServerWithoutForcingItOn() async throws {
        for kind: ProviderKind in [.jellyfin, .emby] {
            for serverType in ["BoxSet", "Movie"] {
                let http = StubHTTPClient()
                http.stub(pathSuffix: "/Users/user/Items", json: """
                {"Items":[{"Id":"original-id","Name":"Server result","Type":"\(serverType)"}],"TotalRecordCount":7}
                """)
                let page = try await provider(http, kind: kind).items(
                    in: "library", kind: .movie,
                    page: .init(startIndex: 2, limit: 1, collectionPresentation: .serverDefault)
                )
                XCTAssertEqual(page.items.map(\.id), ["original-id"])
                XCTAssertEqual(page.items.first?.kind, serverType == "BoxSet" ? .collection : .movie)
                XCTAssertEqual(page.totalCount, 7)
                XCTAssertEqual(page.startIndex, 2)
                XCTAssertEqual(http.sentPaths, ["/Users/user/Items"])
                let query = try XCTUnwrap(http.queryItems(forPathSuffix: "/Items"))
                XCTAssertFalse(query.contains {
                    ["CollapseBoxSetItems", "GroupItemsIntoCollections"].contains($0.name)
                }, "Omitting the override follows the server policy; true would force grouping.")
                XCTAssertTrue(query.contains(.init(name: "ParentId", value: "library")))
                XCTAssertTrue(query.contains(.init(name: "IncludeItemTypes", value: "Movie")))
                XCTAssertTrue(query.contains(.init(name: "StartIndex", value: "2")))
            }
        }
    }

    func testInventoriesFiltersOtherSortsAndNonmovieQueriesKeepIndividualItems() async throws {
        for kind: ProviderKind in [.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Users/user/Items", json: #"{"Items":[],"TotalRecordCount":0}"#)
            let source = provider(http, kind: kind)
            let parameter = kind == .emby ? "GroupItemsIntoCollections" : "CollapseBoxSetItems"
            let requests: [(MediaItemKind, PageRequest)] = [
                (.movie, .init()),
                (.movie, .init(sort: .init(field: .year, direction: .descending), collectionPresentation: .serverDefault)),
                (.movie, .init(filters: .init(filter: .unwatched), collectionPresentation: .serverDefault)),
                (.movie, .init(filters: .init(genre: "Drama"), collectionPresentation: .serverDefault)),
                (.movie, .init(filters: .init(year: 2024), collectionPresentation: .serverDefault)),
                (.series, .init(collectionPresentation: .serverDefault)),
                (.episode, .init(collectionPresentation: .serverDefault))
            ]
            for (itemKind, request) in requests {
                _ = try await source.items(in: "library", kind: itemKind, page: request)
                XCTAssertTrue(try XCTUnwrap(http.queryItems(forPathSuffix: "/Items"))
                    .contains(.init(name: parameter, value: "false")))
            }
            _ = try await source.libraryQueryInventory(
                in: "library", kind: .movie, page: .init(collectionPresentation: .serverDefault)
            )
            XCTAssertTrue(try XCTUnwrap(http.queryItems(forPathSuffix: "/Items"))
                .contains(.init(name: parameter, value: "false")))
        }
    }

    func testGroupedAlphabetUsesBoxSetNamesAndOffsetsInsteadOfMemberPredicates() async throws {
        for kind: ProviderKind in [.jellyfin, .emby] {
            for direction: SortDirection in [.ascending, .descending] {
                let http = StubHTTPClient()
                let movie = #"{"Id":"movie","Name":"Apple","Type":"Movie"}"#
                let collection = #"{"Id":"set","Name":"Zebra cuts","Type":"BoxSet"}"#
                let rows = direction == .ascending ? [movie, collection] : [collection, movie]
                http.stubSequence(pathSuffix: "/Users/user/Items", jsons: rows.map {
                    #"{"Items":["# + $0 + #"],"TotalRecordCount":2}"#
                })
                let source = provider(http, kind: kind)
                let request = PageRequest(
                    sort: .init(field: .name, direction: direction), collectionPresentation: .serverDefault
                )
                let entries = try await source.libraryQueryLetterIndex(in: "library", kind: .movie, page: request)
                XCTAssertEqual(entries, LibraryLetterIndex.deferredEntries(direction: direction))
                XCTAssertTrue(http.sentPaths.isEmpty)
                let position = try await source.libraryQueryLetterPosition(
                    in: "library", kind: .movie, letter: "Z", page: request
                )
                XCTAssertEqual(position, direction == .ascending ? 1 : 0)
                XCTAssertTrue(http.sentQueryItems.allSatisfy { query in
                    !query.contains {
                        ["CollapseBoxSetItems", "GroupItemsIntoCollections", "NameLessThan", "NameStartsWith"].contains($0.name)
                    }
                })
            }
        }
    }

    func testRandomFilterInventoryUsesStablePagingOnBothBackends() async throws {
        for kind: ProviderKind in [.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Users/user/Items", json: #"{"Items":[],"TotalRecordCount":0}"#)
            let source = provider(http, kind: kind)
            let random = SortDescriptor(field: .random, direction: .descending)
            for offset in [0, 120] {
                _ = try await source.libraryQueryInventory(
                    in: "library", kind: .movie,
                    page: .init(startIndex: offset, sort: random, filters: .init(filter: .atmos)))
                let query = try XCTUnwrap(http.queryItems(forPathSuffix: "/Items"))
                XCTAssertEqual(query.first { $0.name == "SortBy" }?.value, "SortName")
                XCTAssertEqual(query.first { $0.name == "SortOrder" }?.value, "Ascending")
            }
            _ = try await source.items(in: "library", kind: .movie, page: .init(sort: random))
            let native = try XCTUnwrap(http.queryItems(forPathSuffix: "/Items"))
            XCTAssertEqual(native.first { $0.name == "SortBy" }?.value, "Random")
        }
    }

    func testGenreAndYearFacetsUseTheMatchingScopedEndpointForJellyfinAndEmby() async throws {
        for kind: ProviderKind in [.jellyfin, .emby] {
            for (itemKind, serverType): (MediaItemKind, String) in [(.movie, "Movie"), (.series, "Series")] {
                let http = StubHTTPClient()
                let paths: [String]
                if kind == .emby {
                    paths = ["/Genres", "/Years"]
                    http.stub(pathSuffix: "/Genres", json: #"{"Items":[{"Id":"1","Name":"Drama"},{"Id":"2","Name":"Action"}]}"#)
                    http.stub(pathSuffix: "/Years", json: #"{"Items":[{"Name":"2023"},{"Name":"2024"}]}"#)
                } else {
                    paths = ["/Items/Filters"]
                    http.stub(pathSuffix: "/Items/Filters",
                              json: #"{"Genres":["Drama","Action","Drama"],"Years":[2023,2024,2023]}"#)
                }
                let facets = try await provider(http, kind: kind).libraryQueryFacets(in: "library", kind: itemKind)
                XCTAssertEqual(facets.genres, ["Action", "Drama"])
                XCTAssertEqual(facets.years, [2024, 2023])
                XCTAssertEqual(http.sentPaths.sorted(), paths)
                for path in paths {
                    let query = try XCTUnwrap(http.queryItems(forPathSuffix: path))
                    XCTAssertTrue(query.contains(.init(name: "UserId", value: "user")))
                    XCTAssertTrue(query.contains(.init(name: "ParentId", value: "library")))
                    XCTAssertTrue(query.contains(.init(name: "IncludeItemTypes", value: serverType)))
                    if kind == .emby { XCTAssertTrue(query.contains(.init(name: "Recursive", value: "true"))) }
                }
            }
        }
    }

    func testLiveEmbyGenreAndYearChoicesFilterMoviesAndSeries() async throws {
        let source = try await liveEmbyTestProvider()
        let libraries = try await source.libraries()
        for kind in [MediaItemKind.movie, .series] {
            let library = try XCTUnwrap(libraries.first { $0.kind == kind })
            let facets = try await source.libraryQueryFacets(in: library.id, kind: kind)
            let genre = try XCTUnwrap(facets.genres.first)
            let year = try XCTUnwrap(facets.years.first)
            for filters in [LibraryFilters(genre: genre), LibraryFilters(year: year)] {
                let page = try await source.items(in: library.id, kind: kind, page: .init(limit: 1, filters: filters))
                let item = try XCTUnwrap(page.items.first)
                XCTAssertEqual(item.kind, kind)
                if filters.genre != nil { XCTAssertTrue(item.genres.contains(genre)) }
                if filters.year != nil { XCTAssertEqual(item.productionYear, year) }
            }
        }
    }

    func testEmbyDoesNotReturnPartialFacetsWhenYearsFail() async {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Genres", json: #"{"Items":[{"Name":"Drama"}]}"#)
        http.stub(pathSuffix: "/Years", json: "", status: 403)
        do {
            _ = try await provider(http, kind: .emby).libraryQueryFacets(in: "library", kind: .movie)
            XCTFail("Both facet requests must succeed.")
        } catch {
            XCTAssertEqual(error as? AppError, .unauthorized)
        }
    }

    func testFacetFailureIsNotDisguisedAsAnEmptySuccessfulMenu() async {
        let http = StubHTTPClient()
        http.error = .serverUnreachable
        do {
            _ = try await provider(http).libraryQueryFacets(in: "library", kind: .movie)
            XCTFail("A failed facet request must remain retryable.")
        } catch {
            XCTAssertEqual(error as? AppError, .serverUnreachable)
        }
    }

    private func provider(_ http: StubHTTPClient, kind: ProviderKind = .jellyfin) -> JellyfinProvider {
        JellyfinProvider(session: UserSession(
            server: MediaServer(id: "server", name: "Server", baseURL: URL(string: "https://jellyfin.test")!, provider: kind),
            userID: "user", userName: "User", deviceID: "device", accessToken: "test"
        ), http: http)
    }

    func testUnwatchedMixedLibraryExcludesCompletedRegularSeasonsBeforePaging() async throws {
        let http = StubHTTPClient()
        let movie = #"{"Id":"movie","Name":"B","Type":"Movie","UserData":{"Played":false}}"#
        http.stub(pathSuffix: "/Users/user/Items", requiring: [.init(name: "IncludeItemTypes", value: "Movie,Series")], json: """
        {"TotalRecordCount":2,"Items":[
          {"Id":"show","Name":"A","Type":"Series","RecursiveItemCount":9,"UserData":{"Played":false,"UnplayedItemCount":1}},
          \(movie)]}
        """)
        http.stub(pathSuffix: "/Items", requiring: [.init(name: "IndexNumber", value: "0")], json: """
        {"TotalRecordCount":1,"Items":[{"Id":"bonus","Type":"Season","IndexNumber":0,"SeriesId":"show"}]}
        """)
        http.stub(pathSuffix: "/Users/user/Items", requiring: [.init(name: "Ids", value: "bonus")], json: """
        {"Items":[{"Id":"bonus","Type":"Season","IndexNumber":0,"SeriesId":"show","RecursiveItemCount":1,
                   "UserData":{"UnplayedItemCount":1}}]}
        """)
        http.stub(pathSuffix: "/Users/user/Items", requiring: [.init(name: "Ids", value: "movie")],
                  json: #"{"Items":[\#(movie)]}"#)
        let page = try await provider(http).items(in: "library", kind: .mixedLibrary,
                                                  page: .init(limit: 1, filters: .init(filter: .unwatched)))
        XCTAssertEqual(page.items.map(\.id), ["movie"])
        XCTAssertEqual(page.totalCount, 1)
        XCTAssertFalse(http.sentQueryItems.joined().contains { $0.name == "IsPlayed" || $0.value == "Episode" })
    }

    func testNativeFilterRequestsStaySmallAndIntersectFacets() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Users/user/Items", json: #"{"Items":[],"TotalRecordCount":0}"#)
        _ = try await provider(http).items(in: "library", kind: .movie,
                                          page: .init(filters: .init(filter: .unwatched, genre: "Drama", year: 2024)))
        let query = try XCTUnwrap(http.queryItems(forPathSuffix: "/Items"))
        XCTAssertTrue(query.contains(.init(name: "IsPlayed", value: "false")))
        XCTAssertTrue(query.contains(.init(name: "Genres", value: "Drama")))
        XCTAssertTrue(query.contains(.init(name: "Years", value: "2024")))
        let fields = try XCTUnwrap(query.first { $0.name == "Fields" }?.value)
        XCTAssertFalse(fields.contains("MediaSources"))
        XCTAssertFalse(fields.contains("MediaStreams"))
    }

    func testFormatInventoryIncludesAllAudioTracksAndHistoryFacts() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Users/user/Items", json: """
        {"Items":[{"Id":"movie","Name":"Movie","Type":"Movie","DateCreated":"2024-01-02T00:00:00Z",
        "UserData":{"Played":false,"PlayCount":3},"MediaStreams":[
        {"Index":0,"Type":"Audio","Codec":"aac","IsDefault":true},
        {"Index":1,"Type":"Audio","Codec":"eac3","Profile":"Dolby Atmos"}]}],"TotalRecordCount":1}
        """)
        let page = try await provider(http).libraryQueryInventory(in: "library", kind: .movie,
                                                                 page: .init(filters: .init(filter: .atmos)))
        let item = try XCTUnwrap(page.items.first)
        XCTAssertTrue(item.librarySortValues?.hasAtmos == true)
        XCTAssertEqual(item.librarySortValues?.playCount, 3)
        XCTAssertNotNil(item.librarySortValues?.dateAdded)
    }

    func testEmbySeriesHistoryUsesEpisodeInventoryInsteadOfUnverifiedNativeKey() {
        let source = provider(StubHTTPClient(), kind: .emby)
        XCTAssertTrue(source.libraryQueryCapabilities(in: "library", kind: .series).needsIndex(
            for: .init(sort: .init(field: .lastPlayed, direction: .descending))))
    }
}
