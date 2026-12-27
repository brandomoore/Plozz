import CoreModels
import CoreNetworking
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ProviderPlex

final class PlexCollectionBrowsingTests: XCTestCase {
    private func provider(_ http: any HTTPClient) -> PlexProvider {
        PlexProvider(
            session: UserSession(
                server: MediaServer(
                    id: "collections-server", name: "Server",
                    baseURL: URL(string: "https://plex.example")!, provider: .plex
                ),
                userID: "user", userName: "Viewer", deviceID: "device", accessToken: "test-token"
            ),
            accountID: "account", http: http
        )
    }

    func testVideoPlaylistsFollowActualLibraryMembershipAndKeepMemberOrder() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/playlists", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"10","type":"playlist","title":"Mixed","composite":"/playlists/10/composite"},
          {"ratingKey":"11","type":"playlist","title":"Shows Only"}
        ]}}
        """)
        http.stub(pathSuffix: "/playlists/10/items", json: """
        {"MediaContainer":{"totalSize":3,"Metadata":[
          {"ratingKey":"a","type":"episode","title":"First","librarySectionID":2},
          {"ratingKey":"b","type":"movie","title":"Second","librarySectionID":1},
          {"ratingKey":"c","type":"episode","title":"Third","librarySectionID":2}
        ]}}
        """)
        http.stub(pathSuffix: "/playlists/11/items", json: """
        {"MediaContainer":{"totalSize":1,"Metadata":[
          {"ratingKey":"d","type":"episode","title":"Show","librarySectionID":2}
        ]}}
        """)
        let provider = provider(http)
        XCTAssertTrue(provider.capabilities.contains(.videoPlaylists))
        let movies = try await provider.videoPlaylists(in: "1", page: PageRequest(limit: 1))
        XCTAssertEqual(movies.items.map(\.id), ["10"])
        XCTAssertEqual(movies.items.first?.kind, .playlist)
        XCTAssertEqual(movies.items.first?.libraryID, "1")
        XCTAssertNotNil(movies.items.first?.posterURL)
        let shows = try await provider.videoPlaylists(in: "2", page: PageRequest())
        XCTAssertEqual(shows.items.map(\.id), ["10", "11"])
        let members = try await provider.videoPlaylistMembers(
            of: "10", page: PageRequest(sort: .init(field: .name, direction: .descending))
        )
        XCTAssertEqual(members.items.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(members.items.map(\.kind), [.episode, .movie, .episode])
        XCTAssertEqual(members.totalCount, 3)
        let query = try XCTUnwrap(http.queryItems(forPathSuffix: "/playlists"))
        XCTAssertTrue(query.contains(URLQueryItem(name: "playlistType", value: "video")))
        XCTAssertTrue(try XCTUnwrap(http.queryItems(forPathSuffix: "/playlists/10/items"))
            .contains(URLQueryItem(name: "X-Plex-Container-Start", value: "0")))
    }

    func testLibrariesContainOnlyActualServerSections() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections", json: """
        {"MediaContainer":{"Directory":[
          {"key":"1","title":"Movies","type":"movie"},
          {"key":"2","title":"Shows","type":"show"},
          {"key":"3","title":"Music","type":"artist"}
        ]}}
        """)
        let libraries = try await provider(http).libraries()
        XCTAssertEqual(libraries.map(\.id), ["1", "2", "3"])
        XCTAssertEqual(libraries.map(\.title), ["Movies", "Shows", "Music"])
        XCTAssertTrue(libraries.allSatisfy { $0.synthesizedName != .collections })
        XCTAssertEqual(libraries.filter(\.isMusic).count, 1)
        XCTAssertTrue(provider(http).capabilities.contains(.libraryCollections))
    }

    func testLegacyCollectionLibraryIDStillRoutesToDiscovery() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections/2/collections", json: """
        {"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"12","title":"Collection","type":"collection"}]}}
        """)
        let result = try await provider(http).items(
            in: "plex:collections:2", kind: .collection, page: PageRequest()
        )
        XCTAssertEqual(result.items.map(\.id), ["12"])
        XCTAssertEqual(result.items.map(\.libraryID), ["2"])
    }

    func testDiscoveryUsesDedicatedCollectionsEndpointWithoutStreamFilter() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections/2/collections", json: """
        {"MediaContainer":{"size":2,"totalSize":70,"offset":60,
          "librarySectionID":2,"viewGroup":"collection","Metadata":[
          {"ratingKey":"12","key":"/library/collections/12/children",
           "type":"collection","subtype":"movie","title":"Static","smart":0,"childCount":3},
          {"ratingKey":"13","key":"/library/collections/13/children",
           "type":"collection","subtype":"movie","title":"Smart","smart":1,"childCount":5}
        ]}}
        """)
        let result = try await provider(http).collections(
            in: "2",
            page: PageRequest(startIndex: 60, limit: 10)
        )
        XCTAssertEqual(result.items.map(\.id), ["12", "13"])
        XCTAssertEqual(result.items.map(\.kind), [.collection, .collection])
        XCTAssertEqual(result.items.map(\.libraryID), ["2", "2"])
        XCTAssertEqual(result.totalCount, 70)
        XCTAssertEqual(result.startIndex, 60)
        let query = try XCTUnwrap(http.queryItems(forPathSuffix: "/library/sections/2/collections"))
        XCTAssertFalse(query.contains { ["type", "includeElements", "excludeElements"].contains($0.name) })
        XCTAssertTrue(query.contains(URLQueryItem(name: "X-Plex-Container-Start", value: "60")))
        XCTAssertTrue(query.contains(URLQueryItem(name: "X-Plex-Container-Size", value: "10")))
        XCTAssertTrue(query.contains(URLQueryItem(name: "sort", value: "titleSort:asc")))
    }

    func testLegacyCollectionListIDsNeverReachMetadataEndpoints() async {
        let http = StubHTTPClient()
        do {
            _ = try await provider(http).items(
                in: "plex:collections:", kind: .collection, page: PageRequest()
            )
            XCTFail("A malformed cached list ID is not a collection item")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
        do {
            _ = try await provider(http).collectionMembers(
                of: "plex:collections:2", page: PageRequest()
            )
            XCTFail("A cached list ID cannot be used as a member container")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    func testStaticAndSmartCollectionsUseMemberEndpointWithoutTypeOrSortFilter() async throws {
        for id in ["static", "smart"] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/library/collections/\(id)/children", json: """
            {"MediaContainer":{"size":2,"totalSize":64,"Metadata":[
              {"ratingKey":"z","type":"movie","title":"Z","librarySectionID":2},
              {"ratingKey":"a","type":"show","title":"A","librarySectionID":2,"leafCount":12,"viewedLeafCount":0}
            ]}}
            """)
            let result = try await provider(http).collectionMembers(
                of: id, page: PageRequest(startIndex: 60, limit: 2)
            )
            XCTAssertEqual(result.items.map(\.id), ["z", "a"], "Keep server-defined order")
            XCTAssertEqual(result.items.map(\.kind), [.movie, .series])
            XCTAssertEqual(result.items.map(\.libraryID), ["2", "2"])
            XCTAssertEqual(result.totalCount, 64)
            let query = try XCTUnwrap(http.queryItems(forPathSuffix: "/\(id)/children"))
            XCTAssertFalse(query.contains { ["type", "sort"].contains($0.name) })
            XCTAssertTrue(query.contains(URLQueryItem(name: "X-Plex-Container-Start", value: "60")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "X-Plex-Container-Size", value: "2")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "includeGuids", value: "1")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "includeOptionalElements", value: "Stream")))
            XCTAssertFalse(query.contains { ["includeElements", "excludeElements"].contains($0.name) })
        }
    }

    func testSmartCollectionDoesNotAcceptEmptyMetadataChildrenAlias() async throws {
        let http = StubHTTPClient()
        // A real smart collection returns HTTP 200 with zero counts through
        // the metadata alias, even though its collection endpoint has members.
        http.stub(pathSuffix: "/library/metadata/13/children", json: """
        {"MediaContainer":{"size":0,"totalSize":0,"offset":0,
          "identifier":"com.plexapp.plugins.library","viewGroup":"movie"}}
        """)
        http.stub(pathSuffix: "/library/collections/13/children", json: """
        {"MediaContainer":{"size":2,"totalSize":588,"offset":0,"Metadata":[
          {"ratingKey":"z","type":"movie","title":"Z","librarySectionID":2},
          {"ratingKey":"a","type":"movie","title":"A","librarySectionID":2}
        ]}}
        """)
        let page = try await provider(http).collectionMembers(
            of: "13", page: PageRequest(limit: 2)
        )
        XCTAssertEqual(page.items.map(\.id), ["z", "a"])
        XCTAssertEqual(page.totalCount, 588)
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(http.sentPaths, ["/library/collections/13/children"])
    }

    func testSeriesSpecialsUseOneBatchAndNeverCompleteASpecialsOnlyShow() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/collections/set/children", json: """
        {"MediaContainer":{"size":3,"totalSize":3,"Metadata":[
          {"ratingKey":"1","type":"show","title":"Complete","leafCount":12,"viewedLeafCount":10},
          {"ratingKey":"2","type":"show","title":"Partial","leafCount":12,"viewedLeafCount":5},
          {"ratingKey":"3","type":"show","title":"Specials only","leafCount":2,"viewedLeafCount":0}]}}
        """)
        http.stub(pathSuffix: "/library/all", json: """
        {"MediaContainer":{"totalSize":3,"Metadata":[
          {"ratingKey":"11","parentRatingKey":"1","type":"season","index":0},
          {"ratingKey":"12","parentRatingKey":"2","type":"season","index":0},
          {"ratingKey":"13","parentRatingKey":"3","type":"season","index":0}]}}
        """)
        http.stub(pathSuffix: "/library/metadata/11,12,13", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"11","parentRatingKey":"1","type":"season","index":0,"leafCount":2,"viewedLeafCount":0},
          {"ratingKey":"12","parentRatingKey":"2","type":"season","index":0,"leafCount":2,"viewedLeafCount":1},
          {"ratingKey":"13","parentRatingKey":"3","type":"season","index":0,"leafCount":2,"viewedLeafCount":0}]}}
        """)
        let items = try await provider(http).collectionMembers(of: "set", page: PageRequest()).items
        XCTAssertEqual(items.map(\.unwatchedEpisodeCount), [0, 6, 2])
        XCTAssertEqual(items.map(\.isPlayed), [true, false, false])
        XCTAssertEqual(items[1].playedPercentage, 0.4)
        XCTAssertEqual(http.sentPaths.count, 3)
        XCTAssertTrue(http.sentQueryItems[1].contains(.init(name: "season.index", value: "0")))
    }

    func testCollectionHydratesMissingWatchCountsWithoutReplacingMemberMetadata() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/collections/set/children", json: """
        {"MediaContainer":{"size":5,"totalSize":5,"Metadata":[
          {"ratingKey":"seen","type":"show","title":"Seen","librarySectionID":2,"thumb":"/seen.jpg"},
          {"ratingKey":"partial","type":"show","title":"Partial"},
          {"ratingKey":"empty","type":"show","title":"Empty"},
          {"ratingKey":"new","type":"show","title":"New","leafCount":12,"viewedLeafCount":0},
          {"ratingKey":"movie","type":"movie","title":"Movie","viewCount":1}
        ]}}
        """)
        http.stub(pathSuffix: "/library/metadata/empty,partial,seen", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"seen","type":"show","title":"Different metadata title","leafCount":12,"viewedLeafCount":12},
          {"ratingKey":"partial","type":"show","leafCount":12,"viewedLeafCount":5},
          {"ratingKey":"empty","type":"show","leafCount":0,"viewedLeafCount":0}
        ]}}
        """)
        let page = try await provider(http).collectionMembers(of: "set", page: PageRequest())
        XCTAssertEqual(page.items.map(\.id), ["seen", "partial", "empty", "new", "movie"])
        XCTAssertEqual(page.items.map(\.unwatchedEpisodeCount), [0, 7, 0, 12, nil])
        XCTAssertEqual(page.items.map(\.isPlayed), [true, false, false, false, true])
        XCTAssertEqual(page.items[0].title, "Seen")
        XCTAssertEqual(page.items[0].libraryID, "2")
        XCTAssertNotNil(page.items[0].posterURL)
        XCTAssertTrue(page.items[0].hasBeenPlayed)
        XCTAssertEqual(page.items[0].librarySortValues?.watched, true)
        XCTAssertEqual(try XCTUnwrap(page.items[1].playedPercentage), 5.0 / 12, accuracy: 0.001)
        XCTAssertEqual(http.sentPaths.count, 2, "Complete series and movies must not need metadata requests.")
    }

    func testCollectionWatchHydrationUsesBoundedBatches() async throws {
        let http = StubHTTPClient()
        let ids = (0..<51).map { String(format: "show-%02d", $0) }
        func payload(_ records: [[String: Any]]) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: [
                "MediaContainer": ["size": records.count, "totalSize": 51, "Metadata": records]
            ])
            return try XCTUnwrap(String(data: data, encoding: .utf8))
        }
        http.stub(pathSuffix: "/library/collections/set/children", json: try payload(ids.map {
            ["ratingKey": $0, "type": "show", "title": $0]
        }))
        for batch in [Array(ids.prefix(50)), Array(ids.suffix(1))] {
            http.stub(pathSuffix: "/library/metadata/\(batch.joined(separator: ","))", json: try payload(batch.map {
                ["ratingKey": $0, "type": "show", "leafCount": 12, "viewedLeafCount": 12]
            }))
        }
        let page = try await provider(http).collectionMembers(of: "set", page: PageRequest(limit: 60))
        XCTAssertEqual(page.items.map(\.id), ids)
        XCTAssertTrue(page.items.allSatisfy { $0.isPlayed && $0.unwatchedEpisodeCount == 0 })
        XCTAssertEqual(http.sentPaths.count, 3)
    }

    func testMissingWatchHydrationFailsInsteadOfPublishingAnUnwatchedSeries() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/collections/set/children", json: """
        {"MediaContainer":{"size":1,"totalSize":1,"Metadata":[{"ratingKey":"show","type":"show"}]}}
        """)
        http.stub(pathSuffix: "/library/metadata/show", json: #"{"MediaContainer":{"Metadata":[]}}"#)
        do {
            _ = try await provider(http).collectionMembers(of: "set", page: PageRequest())
            XCTFail("Incomplete hydration must surface a collection error, not a false unwatched state.")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
    }

    func testCollectionCombinesComplementaryEpisodeAggregates() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/collections/set/children", json: """
        {"MediaContainer":{"size":2,"totalSize":2,"Metadata":[
          {"ratingKey":"seen","type":"show","viewedLeafCount":12},
          {"ratingKey":"partial","type":"season","leafCount":12}
        ]}}
        """)
        http.stub(pathSuffix: "/library/metadata/partial,seen", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"seen","type":"show","leafCount":12},
          {"ratingKey":"partial","type":"season","viewedLeafCount":5}
        ]}}
        """)
        let page = try await provider(http).collectionMembers(of: "set", page: PageRequest())
        XCTAssertEqual(page.items.map(\.unwatchedEpisodeCount), [0, 7])
        XCTAssertEqual(page.items.map(\.isPlayed), [true, false])
        XCTAssertTrue(page.items.allSatisfy(\.hasBeenPlayed))
        XCTAssertEqual(page.items[0].librarySortValues?.watched, true)
        XCTAssertEqual(try XCTUnwrap(page.items[1].playedPercentage), 5.0 / 12, accuracy: 0.001)
    }

    func testUnresolvedOrInvalidEpisodeAggregatesRejectHydratedPage() async throws {
        for aggregates in [
            "", #","leafCount":12"#, #","viewedLeafCount":12"#,
            #","leafCount":-1,"viewedLeafCount":0"#,
            #","leafCount":12,"viewedLeafCount":-1"#,
            #","leafCount":12,"viewedLeafCount":13"#
        ] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/library/collections/set/children", json: """
            {"MediaContainer":{"size":1,"totalSize":1,"Metadata":[{"ratingKey":"show","type":"show"}]}}
            """)
            http.stub(pathSuffix: "/library/metadata/show", json: """
            {"MediaContainer":{"Metadata":[{"ratingKey":"show","type":"show"\(aggregates)}]}}
            """)
            do {
                _ = try await provider(http).collectionMembers(of: "set", page: PageRequest())
                XCTFail("Unresolved or invalid aggregates must not publish guessed watch state: \(aggregates)")
            } catch {
                XCTAssertEqual(error as? AppError, .invalidResponse)
            }
        }
    }

    func testSmartCollectionMembersSurviveServerElementWhitelisting() async throws {
        let page = try await provider(CollectionWhitelistHTTPClient()).collectionMembers(
            of: "13", page: PageRequest()
        )
        XCTAssertEqual(page.items.map(\.id), ["member"])
        XCTAssertEqual(page.items.map(\.kind), [.movie])
        XCTAssertEqual(page.totalCount, 1)
    }

    func testMembershipRejectsNonemptyEnvelopeWithMissingMembers() async {
        for start in [0, 60] {
            for json in [
                #"{"MediaContainer":{"size":2}}"#,
                #"{"MediaContainer":{"size":2,"Metadata":[]}}"#,
                #"{"MediaContainer":{"size":0,"totalSize":64}}"#,
                #"{"MediaContainer":{"size":0,"Directory":[{"key":"unexpected","title":"Unexpected"}]}}"#
            ] {
                let http = StubHTTPClient()
                http.stub(pathSuffix: "/library/collections/13/children", json: json)
                do {
                    _ = try await provider(http).collectionMembers(
                        of: "13", page: PageRequest(startIndex: start, limit: 2)
                    )
                    XCTFail("Omitted members must produce a retryable error, not an empty collection")
                } catch {
                    XCTAssertEqual(error as? AppError, .invalidResponse)
                }
            }
        }
    }

    func testMembershipAcceptsEmptyCollectionsAndExhaustedPages() async throws {
        for start in [0, 60] {
            for json in [
                #"{"MediaContainer":{"size":0}}"#,
                #"{"MediaContainer":{"size":0,"Metadata":[]}}"#,
                "{\"MediaContainer\":{\"size\":0,\"totalSize\":\(start)}}"
            ] {
                let http = StubHTTPClient()
                http.stub(pathSuffix: "/library/collections/13/children", json: json)
                let page = try await provider(http).collectionMembers(
                    of: "13", page: PageRequest(startIndex: start)
                )
                XCTAssertTrue(page.items.isEmpty)
                XCTAssertEqual(page.startIndex, start)
                XCTAssertEqual(page.totalCount, start)
                XCTAssertFalse(page.hasMore)
            }
        }
    }

    func testNormalMovieLibraryStillUsesMovieType() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections/2/all", json: """
        {"MediaContainer":{"size":0,"totalSize":0}}
        """)
        _ = try await provider(http).items(in: "2", kind: .movie, page: PageRequest())
        XCTAssertTrue(try XCTUnwrap(http.queryItems(forPathSuffix: "/2/all"))
            .contains(URLQueryItem(name: "type", value: "1")))
    }

    func testDirectCollectionPagingDoesNotConfuseMemberIDWithSectionID() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/collections/12/children", json: """
        {"MediaContainer":{"size":1,"totalSize":1,"Metadata":[
          {"ratingKey":"movie","type":"movie","title":"Member"}
        ]}}
        """)
        let result = try await provider(http).items(
            in: "12", kind: .collection, page: PageRequest()
        )
        XCTAssertEqual(result.items.map(\.kind), [.movie])
        XCTAssertFalse(http.sentPaths.contains { $0.contains("/library/sections/") })
    }

    func testMissingTotalDoesNotTruncateAFullMemberPage() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/collections/12/children", json: """
        {"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"a","type":"movie","title":"A"}]}}
        """)
        let page = try await provider(http).collectionMembers(
            of: "12", page: PageRequest(startIndex: 4, limit: 1)
        )
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.totalCount, 6)
    }

    func testDiscoveryMissingTotalUsesFullPageSentinelAtNonzeroOffset() async throws {
        let http = StubHTTPClient()
        http.stubSequence(pathSuffix: "/library/sections/2/collections", jsons: [
            """
            {"MediaContainer":{"size":2,"Metadata":[
              {"ratingKey":"a","type":"collection","title":"A"},
              {"ratingKey":"b","type":"collection","title":"B"}
            ]}}
            """,
            """
            {"MediaContainer":{"size":1,"Metadata":[
              {"ratingKey":"c","type":"collection","title":"C"}
            ]}}
            """
        ])
        let provider = provider(http)
        let full = try await provider.collections(
            in: "2",
            page: PageRequest(startIndex: 60, limit: 2)
        )
        XCTAssertEqual(full.startIndex, 60)
        XCTAssertEqual(full.totalCount, 63)
        XCTAssertTrue(full.hasMore)
        let last = try await provider.collections(
            in: "2",
            page: PageRequest(startIndex: 62, limit: 2)
        )
        XCTAssertEqual(last.totalCount, 63)
        XCTAssertFalse(last.hasMore)
    }

    func testDiscoveryDoesNotSuppressRecordsWithStreamElementWhitelist() async throws {
        let result = try await provider(CollectionWhitelistHTTPClient()).collections(
            in: "2", page: PageRequest()
        )
        XCTAssertEqual(result.items.map(\.id), ["12"])
        XCTAssertEqual(result.totalCount, 1)
    }

    func testDiscoveryRejectsNonemptyEnvelopeWhoseMetadataWasOmitted() async {
        // Plex's documented includeElements whitelist can omit child elements
        // while leaving the successful container and its counts intact.
        for json in [
            #"{"MediaContainer":{"size":2}}"#,
            #"{"MediaContainer":{"size":2,"Metadata":[]}}"#,
            #"{"MediaContainer":{"size":0,"totalSize":2}}"#,
            #"{"MediaContainer":{"size":0,"Directory":[{"ratingKey":"12","type":"collection","title":"Collection"}]}}"#
        ] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/library/sections/2/collections", json: json)
            do {
                _ = try await provider(http).collections(
                    in: "2", page: PageRequest()
                )
                XCTFail("A filtered or unexpected response must not appear as an empty collection list")
            } catch {
                XCTAssertEqual(error as? AppError, .invalidResponse)
            }
        }

    }

    /// Models documented response customization on either discovery route, so
    /// this regression does not depend only on matching a chosen URL.
    private struct CollectionWhitelistHTTPClient: HTTPClient {
        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            guard endpoint.path == "/library/sections/2/all"
                    || endpoint.path == "/library/sections/2/collections"
                    || endpoint.path == "/library/collections/13/children" else {
                throw AppError.notFound
            }
            let json: String
            if endpoint.queryItems.contains(URLQueryItem(name: "includeElements", value: "Stream")) {
                json = """
                {"MediaContainer":{"identifier":"com.plexapp.plugins.library","size":1,"librarySectionID":2}}
                """
            } else if endpoint.path.hasSuffix("/children") {
                json = """
                {"MediaContainer":{"size":1,"totalSize":1,
                  "Metadata":[{"ratingKey":"member","type":"movie","title":"Member","librarySectionID":2}]}}
                """
            } else {
                json = """
                {"MediaContainer":{"identifier":"com.plexapp.plugins.library","size":1,"librarySectionID":2,
                  "Metadata":[{"ratingKey":"12","key":"/library/collections/12/children","type":"collection",
                               "subtype":"movie","title":"Collection","smart":0,"childCount":3}]}}
                """
            }
            return (
                Data(json.utf8),
                HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!
            )
        }
    }

    func testDiscoveryAcceptsGenuinelyEmptyEnvelopeWithoutMetadata() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections/2/collections", json: #"{"MediaContainer":{"size":0}}"#)
        let result = try await provider(http).collections(
            in: "2", page: PageRequest()
        )
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertEqual(result.totalCount, 0)
    }

    func testOrdinaryLibraryRetainsExistingSizeFallback() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections/2/all", json: """
        {"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"a","type":"movie","title":"A"}]}}
        """)
        let page = try await provider(http).items(
            in: "2", kind: .movie, page: PageRequest(startIndex: 4, limit: 1)
        )
        XCTAssertEqual(page.totalCount, 1)
    }

    func testDiscoveryAndMembershipFailuresAreNotEmptySuccesses() async {
        let http = StubHTTPClient()
        http.error = .unauthorized
        do {
            _ = try await provider(http).collections(
                in: "2", page: PageRequest()
            )
            XCTFail("Expected discovery error")
        } catch {
            XCTAssertEqual(error as? AppError, .unauthorized)
        }
        do {
            _ = try await provider(http).collectionMembers(of: "12", page: PageRequest())
            XCTFail("Expected membership error")
        } catch {
            XCTAssertEqual(error as? AppError, .unauthorized)
        }
    }
}
