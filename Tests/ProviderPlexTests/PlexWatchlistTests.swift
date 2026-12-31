import XCTest
import CoreModels
import CoreNetworking
@testable import ProviderPlex

final class PlexWatchlistTests: XCTestCase {
    private func makeSession() -> UserSession {
        UserSession(
            server: MediaServer(id: "srv", name: "Home", baseURL: URL(string: "https://plex.host:32400")!, provider: .plex),
            userID: "u1", userName: "Alice", deviceID: "d1", accessToken: "TOKEN"
        )
    }

    // MARK: - guid keying

    func testWatchlistMetadataIDExtractsGuidTail() {
        XCTAssertEqual(PlexClient.watchlistMetadataID(fromGuid: "plex://movie/5d776b9a"), "5d776b9a")
        XCTAssertEqual(PlexClient.watchlistMetadataID(fromGuid: "plex://show/abc123"), "abc123")
        XCTAssertNil(PlexClient.watchlistMetadataID(fromGuid: "imdb://tt0083658"))
        XCTAssertNil(PlexClient.watchlistMetadataID(fromGuid: nil))
        XCTAssertNil(PlexClient.watchlistMetadataID(fromGuid: "plex://movie/"))
    }

    func testProviderIDsStashesPlexGuid() {
        let json = """
        {"ratingKey":"101","type":"movie","title":"Dune","guid":"plex://movie/xyz",
         "Guid":[{"id":"imdb://tt1160419"}]}
        """
        let dto = try! JSONDecoder.plozz.decode(PlexMetadata.self, from: Data(json.utf8))
        let ids = PlexProvider.providerIDs(from: dto)
        XCTAssertEqual(ids["PlexGuid"], "plex://movie/xyz")
        XCTAssertEqual(ids["Imdb"], "tt1160419")
    }

    // MARK: - setWatchlisted via Discover

    func testSetWatchlistedThrowsWithoutGuid() async {
        let stub = StubHTTPClient()
        let provider = PlexProvider(session: makeSession(), http: stub)
        let item = MediaItem(id: "101", title: "m", kind: .movie)
        do {
            try await provider.setWatchlisted(true, item: item)
            XCTFail("expected throw")
        } catch {
            XCTAssertEqual(error as? AppError, .notFound)
        }
    }

    func testSetWatchlistedAddsViaDiscover() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/actions/addToWatchlist", json: "{}")
        let provider = PlexProvider(session: makeSession(), http: stub)
        var item = MediaItem(id: "101", title: "m", kind: .movie)
        item.providerIDs = ["PlexGuid": "plex://movie/abc123"]

        try await provider.setWatchlisted(true, item: item)

        XCTAssertEqual(stub.method(forPathSuffix: "/actions/addToWatchlist"), .put)
        let query = stub.queryItems(forPathSuffix: "/actions/addToWatchlist") ?? []
        XCTAssertTrue(query.contains { $0.name == "ratingKey" && $0.value == "abc123" })
    }

    func testSetWatchlistedRemoveUsesRemoveAction() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/actions/removeFromWatchlist", json: "{}")
        let provider = PlexProvider(session: makeSession(), http: stub)
        var item = MediaItem(id: "101", title: "m", kind: .movie)
        item.providerIDs = ["PlexGuid": "plex://movie/abc123"]

        try await provider.setWatchlisted(false, item: item)

        XCTAssertEqual(stub.method(forPathSuffix: "/actions/removeFromWatchlist"), .put)
    }

    // MARK: - watchlist() read

    func testWatchlistDatesReachDestinationWithoutUsingLibraryAddedAt() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections/watchlist/all", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"g1","guid":"plex://movie/g1","type":"movie","title":"Movie",
           "watchlistedAt":"1800000000","addedAt":1600000000,"originallyAvailableAt":"2023-11-14"}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let destination = try XCTUnwrap(PlexWatchlistDestination(provider: provider))
        let entries = try await destination.fetchEntries()
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.addedAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(entry.presentation?.releaseDate, Date(timeIntervalSince1970: 1_699_920_000))
        let fields = stub.queryItems(forPathSuffix: "/library/sections/watchlist/all")?
            .first { $0.name == "includeFields" }?.value?.split(separator: ",") ?? []
        XCTAssertTrue(fields.contains("watchlistedAt"))
        XCTAssertTrue(fields.contains("originallyAvailableAt"))
    }

    func testExternalPlexAddSortsAheadOfOlderDatedItem() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections/watchlist/all", json: """
        {"MediaContainer":{"size":2,"Metadata":[
          {"ratingKey":"abc1","type":"movie","title":"External add"},
          {"ratingKey":"abc2","type":"movie","title":"Earlier Plex add"}]}}
        """)
        stub.stub(pathSuffix: "/library/metadata/abc1,abc2/userState", json: """
        {"MediaContainer":{"UserState":[
          {"ratingKey":"abc2","watchlistedAt":1600000000},
          {"ratingKey":"abc1","watchlistedAt":1800000000}]}}
        """)
        let external = try await PlexProvider(session: makeSession(), http: stub).watchlist()
        let older = MediaItem(id: "old", title: "Older add", kind: .movie,
                              watchlistAddedAt: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(WatchlistBrowsePreferences.default.items(from: [older] + external).map(\.title),
                       ["External add", "Older add", "Earlier Plex add"])
    }

    func testWatchlistMapsItemsAsFavorited() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections/watchlist/all", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"g1","type":"movie","title":"Dune","year":2021}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let items = try await provider.watchlist()
        XCTAssertEqual(items.map(\.title), ["Dune"])
        XCTAssertTrue(items.first?.isFavorite ?? false)
        XCTAssertFalse(
            items.first?.locallyValidatedPlayableSource ?? true
        )
        XCTAssertNil(items.first?.watchlistAddedAt)
    }

    func testWatchlistReadUsesDiscoverHost() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections/watchlist/all", json: """
        {"MediaContainer":{"size":0,"Metadata":[]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        _ = try await provider.watchlist()

        let host = stub.baseURL(forPathSuffix: "/library/sections/watchlist/all")?.host
        XCTAssertEqual(host, "discover.provider.plex.tv")
    }

    func testWatchlistReadAsksForExternalIDs() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections/watchlist/all", json: """
        {"MediaContainer":{"size":0,"Metadata":[]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        _ = try await provider.watchlist()

        let query = stub.queryItems(forPathSuffix: "/library/sections/watchlist/all")
        XCTAssertEqual(
            query?.first { $0.name == "includeGuids" }?.value,
            "1"
        )
        // Plex omits `Guid` if it is absent from `includeFields`, even when the request
        // asks for inline GUIDs.
        let fields = query?.first { $0.name == "includeFields" }?.value ?? ""
        XCTAssertTrue(
            fields.split(separator: ",").contains("Guid"),
            "includeFields must name Guid, or includeGuids is dropped: \(fields)"
        )
    }

    func testWatchlistCarriesExternalIDsOntoItems() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections/watchlist/all", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"g1","type":"movie","title":"Dune","year":2021,
           "guid":"plex://movie/5d776b9a",
           "Guid":[{"id":"imdb://tt1160419"},{"id":"tmdb://438631"}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let items = try await provider.watchlist()

        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.providerID(.imdb), "tt1160419")
        XCTAssertEqual(item.providerID(.tmdb), "438631")
        XCTAssertEqual(item.providerIDs["PlexGuid"], "plex://movie/5d776b9a")
    }

    func testLibraryScanAsksForExternalIDs() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections/1/all", json: """
        {"MediaContainer":{"size":0,"totalSize":0,"Metadata":[]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        _ = try? await provider.items(
            in: "1",
            kind: .movie,
            page: PageRequest(startIndex: 0, limit: 10, sort: .default)
        )

        let query = stub.queryItems(forPathSuffix: "/library/sections/1/all")
        XCTAssertEqual(
            query?.first { $0.name == "includeGuids" }?.value,
            "1"
        )
    }

    func testWatchlistReadsEveryPage() async throws {
        let stub = StubHTTPClient()
        let full = (0..<100).map {
            """
            {"ratingKey":"k\($0)","type":"movie","title":"Film \($0)","year":2020}
            """
        }.joined(separator: ",")
        stub.stubSequence(pathSuffix: "/library/sections/watchlist/all", jsons: [
            """
            {"MediaContainer":{"size":100,"totalSize":103,"Metadata":[\(full)]}}
            """,
            """
            {"MediaContainer":{"size":3,"totalSize":103,"Metadata":[
              {"ratingKey":"k100","type":"movie","title":"Film 100","year":2020},
              {"ratingKey":"k101","type":"movie","title":"Film 101","year":2020},
              {"ratingKey":"k102","type":"movie","title":"Film 102","year":2020}
            ]}}
            """
        ])
        let provider = PlexProvider(session: makeSession(), http: stub)

        let items = try await provider.watchlist()

        XCTAssertEqual(items.count, 103)
        XCTAssertEqual(items.last?.title, "Film 102")
    }

    func testWatchlistContinuesAfterShortPageWhenTotalReportsMore() async throws {
        let stub = StubHTTPClient()
        let remainder = (4..<104).map {
            """
            {"ratingKey":"k\($0)","type":"movie","title":"Film \($0)","year":2020}
            """
        }.joined(separator: ",")
        stub.stubSequence(pathSuffix: "/library/sections/watchlist/all", jsons: [
            """
            {"MediaContainer":{"size":4,"totalSize":104,"Metadata":[
              {"ratingKey":"k0","type":"movie","title":"Film 0","year":2020},
              {"ratingKey":"k1","type":"movie","title":"Film 1","year":2020},
              {"ratingKey":"k2","type":"movie","title":"Film 2","year":2020},
              {"ratingKey":"k3","type":"movie","title":"Film 3","year":2020}
            ]}}
            """,
            """
            {"MediaContainer":{"size":100,"totalSize":104,"Metadata":[\(remainder)]}}
            """
        ])

        let items = try await PlexProvider(
            session: makeSession(),
            http: stub
        ).watchlist()

        XCTAssertEqual(items.count, 104)
        XCTAssertEqual(items.last?.title, "Film 103")
        XCTAssertEqual(
            stub.sentQueryItems.compactMap {
                $0.first { $0.name == "X-Plex-Container-Start" }?.value
            },
            ["0", "4"]
        )
    }

    func testWatchlistRejectsOverlappingPages() async throws {
        let stub = StubHTTPClient()
        stub.stubSequence(pathSuffix: "/library/sections/watchlist/all", jsons: [
            """
            {"MediaContainer":{"size":2,"totalSize":3,"Metadata":[
              {"ratingKey":"k0","guid":"plex://movie/k0","type":"movie","title":"First"},
              {"ratingKey":"k1","guid":"plex://movie/k1","type":"movie","title":"Second"}
            ]}}
            """,
            """
            {"MediaContainer":{"size":1,"totalSize":3,"Metadata":[
              {"ratingKey":"k1","guid":"plex://movie/k1","type":"movie","title":"Repeated"}
            ]}}
            """
        ])

        do {
            _ = try await PlexProvider(
                session: makeSession(),
                http: stub
            ).watchlist()
            XCTFail("Expected overlapping pages to fail")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
    }

    func testWatchlistRejectsIncompleteEmptyPage() async throws {
        let stub = StubHTTPClient()
        let firstPage = (0..<100).map {
            """
            {"ratingKey":"k\($0)","type":"movie","title":"Film \($0)","year":2020}
            """
        }.joined(separator: ",")
        stub.stubSequence(pathSuffix: "/library/sections/watchlist/all", jsons: [
            """
            {"MediaContainer":{"size":100,"totalSize":500,"Metadata":[\(firstPage)]}}
            """,
            """
            {"MediaContainer":{"size":0,"totalSize":500,"Metadata":[]}}
            """
        ])

        do {
            _ = try await PlexProvider(
                session: makeSession(),
                http: stub
            ).watchlist()
            XCTFail("Expected an incomplete response to fail")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
    }

    func testWatchlistRejectsIncompleteReadAtRequestCap() async throws {
        let stub = StubHTTPClient()
        let pages = (0..<100).map { page in
            let start = page * 4
            let items = (start..<(start + 4)).map {
                """
                {"ratingKey":"k\($0)","type":"movie","title":"Film \($0)","year":2020}
                """
            }.joined(separator: ",")
            return """
            {"MediaContainer":{"size":4,"totalSize":500,"Metadata":[\(items)]}}
            """
        }
        stub.stubSequence(
            pathSuffix: "/library/sections/watchlist/all",
            jsons: pages
        )

        do {
            _ = try await PlexProvider(
                session: makeSession(),
                http: stub
            ).watchlist()
            XCTFail("Expected a capped partial response to fail")
        } catch {
            XCTAssertEqual(error as? AppError, .invalidResponse)
        }
        XCTAssertEqual(stub.sentPaths.count, 100)
    }

    func testWatchlistWriteUsesDiscoverHost() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/actions/addToWatchlist", json: "{}")
        let provider = PlexProvider(session: makeSession(), http: stub)
        var item = MediaItem(id: "101", title: "m", kind: .movie)
        item.providerIDs = ["PlexGuid": "plex://movie/abc123"]

        try await provider.setWatchlisted(true, item: item)

        let host = stub.baseURL(forPathSuffix: "/actions/addToWatchlist")?.host
        XCTAssertEqual(host, "discover.provider.plex.tv")
    }

    /// Plex Discover sends `Media`, `Part` and `Stream` IDs as strings, while Plex Media Server
    /// sends integers.
    func testWatchlistDecodesDiscoverStringPartIDs() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections/watchlist/all", json: """
        {"MediaContainer":{"librarySectionID":"watchlist","totalSize":2,"size":2,"Metadata":[
          {"ratingKey":"g1","type":"movie","title":"Dune","year":2021,
           "Media":[{"id":"m-abc","Part":[{"id":"p-xyz","Stream":[{"id":"s-1"}]}]}]},
          {"ratingKey":"g2","type":"show","title":"Severance"}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let items = try await provider.watchlist()

        XCTAssertEqual(items.map(\.title), ["Dune", "Severance"])
        XCTAssertTrue(items.allSatisfy(\.isFavorite))
    }

    func testUniversalDestinationResolvesPlexGuidButNeverTitleOrExternalSearch() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/actions/addToWatchlist", json: "{}")
        let provider = PlexProvider(session: makeSession(), http: stub)
        let destination = try XCTUnwrap(
            PlexWatchlistDestination(provider: provider)
        )
        var item = MediaItem(id: "local", title: "Dune", kind: .movie)
        item.providerIDs["PlexGuid"] = "plex://movie/abc123"
        let alias = MediaAliasID()
        let resolved = try await destination.resolve(
            WatchlistMutationTarget(aliasID: alias, item: item)!
        )
        let binding = try XCTUnwrap(resolved)
        try await destination.apply(.present, to: binding)
        XCTAssertEqual(
            stub.method(forPathSuffix: "/actions/addToWatchlist"),
            .put
        )

        let unresolved = WatchlistMutationTarget(
            aliasID: MediaAliasID(),
            kind: .movie,
            externalIDs: [
                WatchlistExternalID(namespace: .imdb, value: "tt1160419")!
            ]
        )!
        let unresolvedBinding = try await destination.resolve(unresolved)
        XCTAssertNil(unresolvedBinding)
    }

    private struct AccountOnlyHTTP: HTTPClient {
        let accountToken: String

        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            let (data, response) = try await sendRaw(endpoint, baseURL: baseURL)
            guard response.statusCode == 200 else { throw AppError.unauthorized }
            return (data, response)
        }

        func sendRaw(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            let query = endpoint.queryItems.first { $0.name == "X-Plex-Token" }?.value
            let accepted = endpoint.headers["X-Plex-Token"] == accountToken && (query == nil || query == accountToken)
            let body: String
            if endpoint.path.hasSuffix("/commonsensemedia") {
                body = #"{"MediaContainer":{"CommonSenseMedia":[{"parentsNeedToKnow":"Fixture"}]}}"#
            } else if endpoint.path.hasSuffix("/userState") {
                body = #"{"MediaContainer":{"UserState":[{"ratingKey":"0123456789abcdef01234567","watchlistedAt":1800000000}]}}"#
            } else {
                body = """
                {"MediaContainer":{"size":1,"totalSize":1,"Metadata":[
                  {"ratingKey":"0123456789abcdef01234567","guid":"plex://movie/0123456789abcdef01234567",
                   "type":"movie","title":"Movie","thumb":"/library/metadata/1/thumb/1"}]}}
                """
            }
            return (Data(body.utf8), HTTPURLResponse(
                url: baseURL, statusCode: accepted ? 200 : 401, httpVersion: nil, headerFields: nil
            )!)
        }
    }

    func testSharedServerUsesTheAccountTokenForEveryPlexAccountRequest() async throws {
        let id = "0123456789abcdef01234567"
        let provider = PlexProvider(
            session: makeSession(), cloudTokenResolver: { "ACCOUNT" }, http: AccountOnlyHTTP(accountToken: "ACCOUNT")
        )
        let destination = try XCTUnwrap(PlexWatchlistDestination(provider: provider))

        let entries = try await destination.fetchEntries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.addedAt, Date(timeIntervalSince1970: 1_800_000_000))
        let listed = try await provider.watchlist()
        XCTAssertTrue(listed.first?.posterURL?.query?.contains("X-Plex-Token=ACCOUNT") == true)

        var item = MediaItem(id: "local", title: "Movie", kind: .movie)
        item.providerIDs["PlexGuid"] = "plex://movie/\(id)"
        let resolved = try await destination.resolve(WatchlistMutationTarget(aliasID: MediaAliasID(), item: item)!)
        let binding = try XCTUnwrap(resolved)
        try await destination.apply(.present, to: binding)
        try await destination.apply(.absent, to: binding)

        let detail = try await provider.item(id: id)
        XCTAssertTrue(detail.posterURL?.query?.contains("X-Plex-Token=ACCOUNT") == true)
        guard case .available = try await provider.familyGuidance(for: item, accountToken: nil) else {
            return XCTFail("Guidance needs the account token too.")
        }
    }

    func testPendingHomeUserNeverFallsBackToTheAccountToken() async throws {
        let provider = PlexProvider(
            session: makeSession(), cloudTokenResolver: { "OWNER" }, http: AccountOnlyHTTP(accountToken: "OWNER")
        )
        let destination = try XCTUnwrap(PlexWatchlistDestination(
            provider: provider, requiresHomeUserToken: true, discoverToken: { nil }
        ))
        do {
            _ = try await destination.fetchEntries()
            XCTFail("A pending Home user must not read the owner's Watchlist.")
        } catch let error as WatchlistDestinationError {
            XCTAssertEqual(error, .transient)
        }
    }

    func testHomeUserTokenChangeInvalidatesDestinationScope() throws {
        let token = MutablePlexDiscoverToken("home-user-a")
        let provider = PlexProvider(session: makeSession())
        let destination = try XCTUnwrap(PlexWatchlistDestination(
            provider: provider,
            requiresHomeUserToken: true,
            reconciliationScope: "profile#home-user",
            discoverToken: { token.value }
        ))
        let firstScope = destination.reconciliationScope
        let cacheScope = destination.cacheIdentityScope

        token.value = "home-user-b"

        XCTAssertNotEqual(destination.reconciliationScope, firstScope)
        XCTAssertEqual(destination.cacheIdentityScope, cacheScope)
    }

    func testUniversalDestinationImportProducesCorroboratedAliasEvidence() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections/watchlist/all", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"abc123","type":"movie","title":"Dune","year":2021,
           "guid":"plex://movie/abc123","Guid":[{"id":"imdb://tt1160419"}]}
        ]}}
        """)
        let provider = PlexProvider(
            session: makeSession(),
            accountID: "plex-account",
            http: stub
        )
        let destination = try XCTUnwrap(
            PlexWatchlistDestination(provider: provider)
        )

        let imported = try await destination.fetchEntries()
        let entry = try XCTUnwrap(imported.first)
        let evidence = try XCTUnwrap(entry.mediaAliasEvidence)

        XCTAssertEqual(entry.presentationAccountID, "plex-account")
        XCTAssertEqual(evidence.strong.first?.value, "tt1160419")
        XCTAssertEqual(
            evidence.locallyValidatedBindings.first?.providerItemID,
            "abc123"
        )
        let rebound = WatchlistMutationTarget(
            aliasID: MediaAliasID(),
            kind: .movie,
            validatedBindings: Array(evidence.locallyValidatedBindings)
        )!
        let reboundResolution = try await destination.resolve(rebound)
        XCTAssertNotNil(reboundResolution)
    }

    func testUniversalDestinationFailsClosedWhenEntryCannotMap() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections/watchlist/all", json: """
        {"MediaContainer":{"size":1,"totalSize":1,"Metadata":[
          {"ratingKey":"abc123","type":"movie","title":"Missing global guid"}
        ]}}
        """)
        let destination = try XCTUnwrap(PlexWatchlistDestination(
            provider: PlexProvider(session: makeSession(), http: stub)
        ))

        do {
            _ = try await destination.fetchEntries()
            XCTFail("Expected malformed authoritative input to fail")
        } catch let error as WatchlistDestinationError {
            XCTAssertEqual(error, .transient)
        }
    }

    private final class MutablePlexDiscoverToken: @unchecked Sendable {
        private let lock = NSLock()
        private var storedValue: String

        init(_ value: String) {
            storedValue = value
        }

        var value: String {
            get {
                lock.lock()
                defer { lock.unlock() }
                return storedValue
            }
            set {
                lock.lock()
                storedValue = newValue
                lock.unlock()
            }
        }
    }

    func testUniversalDestinationRemovesSeriesUsingShowGuid() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/actions/removeFromWatchlist", json: "{}")
        let provider = PlexProvider(session: makeSession(), http: stub)
        let destination = try XCTUnwrap(
            PlexWatchlistDestination(provider: provider)
        )
        var show = MediaItem(id: "local-show", title: "Andor", kind: .series)
        show.providerIDs["PlexGuid"] = "plex://show/5d9c0874"

        let resolved = try await destination.resolve(
            WatchlistMutationTarget(aliasID: MediaAliasID(), item: show)!
        )
        let binding = try XCTUnwrap(resolved)
        XCTAssertEqual(binding.opaqueValue, "5d9c0874")
        try await destination.apply(.absent, to: binding)

        XCTAssertEqual(
            stub.method(forPathSuffix: "/actions/removeFromWatchlist"),
            .put
        )
        let query = stub.queryItems(forPathSuffix: "/actions/removeFromWatchlist") ?? []
        XCTAssertTrue(query.contains { $0.name == "ratingKey" && $0.value == "5d9c0874" })
        XCTAssertEqual(
            stub.baseURL(forPathSuffix: "/actions/removeFromWatchlist")?.host,
            "discover.provider.plex.tv"
        )
    }

    func testMutationTargetKeepsPlexGuidFromAliasRecord() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/actions/removeFromWatchlist", json: "{}")
        let provider = PlexProvider(session: makeSession(), http: stub)
        let destination = try XCTUnwrap(
            PlexWatchlistDestination(provider: provider)
        )
        let record = try XCTUnwrap(
            MediaAliasRecord(
                kind: .series,
                strongEvidence: [
                    MediaAliasStrongEvidence(
                        kind: .series,
                        namespace: .plexGuid,
                        value: "plex://show/5d9c0874"
                    )!
                ]
            )
        )
        let target = try XCTUnwrap(
            WatchlistMutationTarget(aliasID: record.id, aliasRecord: record)
        )
        XCTAssertTrue(target.externalIDs.contains {
            $0.namespace == .plex && $0.value == "plex://show/5d9c0874"
        })

        let resolved = try await destination.resolve(target)
        let binding = try XCTUnwrap(resolved)
        XCTAssertEqual(binding.opaqueValue, "5d9c0874")
        try await destination.apply(.absent, to: binding)

        let query = stub.queryItems(forPathSuffix: "/actions/removeFromWatchlist") ?? []
        XCTAssertTrue(query.contains { $0.name == "ratingKey" && $0.value == "5d9c0874" })
    }

    func testUniversalDestinationRemovesSeriesFromCorroboratedBinding() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/sections/watchlist/all", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"5d9c0874","type":"show","title":"Andor","year":2022,
           "guid":"plex://show/5d9c0874","Guid":[{"id":"tvdb://371980"}]}
        ]}}
        """)
        stub.stub(pathSuffix: "/actions/removeFromWatchlist", json: "{}")
        let provider = PlexProvider(
            session: makeSession(),
            accountID: "plex-account",
            http: stub
        )
        let destination = try XCTUnwrap(
            PlexWatchlistDestination(provider: provider)
        )

        let entries = try await destination.fetchEntries()
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.kind, .series)
        let evidence = try XCTUnwrap(entry.mediaAliasEvidence)
        let target = try XCTUnwrap(
            WatchlistMutationTarget(
                aliasID: MediaAliasID(),
                kind: .series,
                validatedBindings: Array(evidence.locallyValidatedBindings)
            )
        )

        let resolvedBinding = try await destination.resolve(target)
        let binding = try XCTUnwrap(resolvedBinding)
        XCTAssertEqual(binding.opaqueValue, "5d9c0874")
        try await destination.apply(.absent, to: binding)

        let query = stub.queryItems(forPathSuffix: "/actions/removeFromWatchlist") ?? []
        XCTAssertTrue(query.contains { $0.name == "ratingKey" && $0.value == "5d9c0874" })
    }

    func testDiscoverDetailRemainsUnownedDespiteAccountOrigin() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/abc123", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"abc123","type":"movie","title":"The Legend of Hei",
           "guid":"plex://movie/abc123"}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        var item = try await provider.item(id: "abc123")
        item.sourceAccountID = "plex-account"

        XCTAssertFalse(item.locallyValidatedPlayableSource)
        XCTAssertFalse(item.hasPlayableLibraryTarget())
    }
}

final class PlexWatchlistOrderTests: XCTestCase {
    private func makeSession() -> UserSession {
        UserSession(
            server: MediaServer(id: "srv", name: "Home", baseURL: URL(string: "https://plex.host:32400")!, provider: .plex),
            userID: "u1", userName: "Alice", deviceID: "d1", accessToken: "TOKEN"
        )
    }

    private func sortValue(_ stub: StubHTTPClient) -> String? {
        stub.queryItems(forPathSuffix: "/library/sections/watchlist/all")?
            .first { $0.name == "sort" }?
            .value
    }

    func testTheReadAsksForWatchlistOrderNewestFirst() async throws {
        let stub = StubHTTPClient()
        stub.stub(
            pathSuffix: "/library/sections/watchlist/all",
            json: #"{"MediaContainer":{"size":1,"totalSize":1,"Metadata":[{"ratingKey":"k1","type":"movie","title":"A","year":2020}]}}"#
        )

        _ = try await PlexProvider(session: makeSession(), http: stub).watchlist()

        XCTAssertEqual(
            sortValue(stub),
            "watchlistedAt:desc",
            "watchlistedAt is when the title was watchlisted; addedAt answers a different question — when it reached a library"
        )
    }

    func testTheReturnedOrderIsPreserved() async throws {
        let stub = StubHTTPClient()
        stub.stub(
            pathSuffix: "/library/sections/watchlist/all",
            json: """
            {"MediaContainer":{"size":3,"totalSize":3,"Metadata":[
              {"ratingKey":"k1","type":"movie","title":"Newest","year":2024},
              {"ratingKey":"k2","type":"movie","title":"Middle","year":2022},
              {"ratingKey":"k3","type":"movie","title":"Oldest","year":2020}
            ]}}
            """
        )

        let items = try await PlexProvider(session: makeSession(), http: stub).watchlist()

        XCTAssertEqual(items.map(\.title), ["Newest", "Middle", "Oldest"])
    }

    func testARefusedSortFallsBackToAnUnorderedReadRatherThanFailing() async throws {
        let stub = StubHTTPClient()
        stub.stubSequence(pathSuffix: "/library/sections/watchlist/all", responses: [
            (json: #"{"error":"unsupported sort"}"#, status: 400),
            (json: #"{"MediaContainer":{"size":1,"totalSize":1,"Metadata":[{"ratingKey":"k1","type":"movie","title":"Kept","year":2020}]}}"#, status: 200)
        ])

        let items = try await PlexProvider(session: makeSession(), http: stub).watchlist()

        XCTAssertEqual(items.map(\.title), ["Kept"], "An unordered watchlist beats no watchlist")
        XCTAssertNil(sortValue(stub), "The retry drops the sort rather than sending an empty one")
    }

    func testMalformedSortedResponseDoesNotFallBack() async throws {
        let stub = StubHTTPClient()
        stub.stubSequence(pathSuffix: "/library/sections/watchlist/all", jsons: [
            "{}",
            #"{"MediaContainer":{"size":0,"totalSize":0,"Metadata":[]}}"#
        ])

        do {
            _ = try await PlexProvider(
                session: makeSession(),
                http: stub
            ).watchlist()
            XCTFail("Expected malformed JSON to propagate")
        } catch {
            XCTAssertEqual(error as? AppError, .decoding)
        }
        XCTAssertEqual(stub.sentPaths.count, 1)
    }

    func testAuthenticationErrorDoesNotFallBack() async throws {
        let stub = StubHTTPClient()
        stub.stubSequence(pathSuffix: "/library/sections/watchlist/all", responses: [
            (json: #"{"error":"unauthorized"}"#, status: 401),
            (json: #"{"MediaContainer":{"size":0,"totalSize":0,"Metadata":[]}}"#, status: 200)
        ])

        do {
            _ = try await PlexProvider(
                session: makeSession(),
                http: stub
            ).watchlist()
            XCTFail("Expected authentication failure to propagate")
        } catch {
            XCTAssertEqual(error as? AppError, .unauthorized)
        }
        XCTAssertEqual(stub.sentPaths.count, 1)
    }
}

final class PlexWatchlistSortFallbackPagingTests: XCTestCase {
    private func makeSession() -> UserSession {
        UserSession(
            server: MediaServer(id: "srv", name: "Home", baseURL: URL(string: "https://plex.host:32400")!, provider: .plex),
            userID: "u1", userName: "Alice", deviceID: "d1", accessToken: "TOKEN"
        )
    }

    func testARefusedSortRestartsTheReadRatherThanResumingIt() async throws {
        let stub = StubHTTPClient()
        let firstPage = (0..<100).map {
            #"{"ratingKey":"k\#($0)","type":"movie","title":"Film \#($0)","year":2020}"#
        }.joined(separator: ",")
        stub.stubSequence(pathSuffix: "/library/sections/watchlist/all", responses: [
            (json: "{\"MediaContainer\":{\"size\":100,\"totalSize\":102,\"Metadata\":[\(firstPage)]}}", status: 200),
            (json: #"{"error":"unsupported sort"}"#, status: 400),
            (json: "{\"MediaContainer\":{\"size\":100,\"totalSize\":102,\"Metadata\":[\(firstPage)]}}", status: 200),
            (json: #"""
            {"MediaContainer":{"size":2,"totalSize":102,"Metadata":[
              {"ratingKey":"k100","type":"movie","title":"Film 100","year":2020},
              {"ratingKey":"k101","type":"movie","title":"Film 101","year":2020}
            ]}}
            """#, status: 200)
        ])

        let items = try await PlexProvider(session: makeSession(), http: stub).watchlist()

        XCTAssertEqual(items.count, 102, "Every title exactly once — no page banked under the old ordering")
        XCTAssertEqual(Set(items.map(\.id)).count, 102, "and none of them duplicated")
    }

    func testSortFallbackResetsTheAbandonedReadTotal() async throws {
        let stub = StubHTTPClient()
        let firstPage = (0..<100).map {
            #"{"ratingKey":"k\#($0)","type":"movie","title":"Film \#($0)","year":2020}"#
        }.joined(separator: ",")
        stub.stubSequence(pathSuffix: "/library/sections/watchlist/all", responses: [
            (json: "{\"MediaContainer\":{\"size\":100,\"totalSize\":500,\"Metadata\":[\(firstPage)]}}", status: 200),
            (json: #"{"error":"unsupported sort"}"#, status: 400),
            (json: #"""
            {"MediaContainer":{"size":4,"totalSize":4,"Metadata":[
              {"ratingKey":"u0","type":"movie","title":"Unsorted 0","year":2020},
              {"ratingKey":"u1","type":"movie","title":"Unsorted 1","year":2020},
              {"ratingKey":"u2","type":"movie","title":"Unsorted 2","year":2020},
              {"ratingKey":"u3","type":"movie","title":"Unsorted 3","year":2020}
            ]}}
            """#, status: 200)
        ])

        let items = try await PlexProvider(
            session: makeSession(),
            http: stub
        ).watchlist()

        XCTAssertEqual(
            items.map(\.title),
            ["Unsorted 0", "Unsorted 1", "Unsorted 2", "Unsorted 3"]
        )
        XCTAssertEqual(stub.sentPaths.count, 3)
    }
}
