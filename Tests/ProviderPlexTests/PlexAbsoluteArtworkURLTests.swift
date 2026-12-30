import XCTest
import CoreModels
import CoreNetworking
@testable import ProviderPlex

final class PlexAbsoluteArtworkURLTests: XCTestCase {
    func testOtherVideosUseTheirOwnFramesAcrossBrowseRecommendedAndRecentlyAdded() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections", json: """
        {"MediaContainer":{"Directory":[
          {"key":"7","type":"movie","title":"Concerts","agent":"com.plexapp.agents.none","scanner":"Plex Video Files Scanner"},
          {"key":"8","type":"movie","title":"Other Videos","agent":"tv.plex.agents.movie","scanner":"Plex Movie"}]}}
        """)
        let records = (1...3).map { id in
            let thumb = id == 1 ? #""thumb":"https://art.example/selected.jpg","# : ""
            return """
            {"ratingKey":"\(id)","type":"movie","title":"Set \(id)",\(thumb)
             "Image":[{"type":"coverPoster","url":"https://art.example/cover.jpg"},
                      {"type":"snapshot","url":"https://art.example/\(id).jpg"}]}
            """
        }.joined(separator: ",")
        http.stub(pathSuffix: "/library/sections/7/all", json: """
        {"MediaContainer":{"totalSize":3,"Metadata":[\(records)]}}
        """)
        http.stub(pathSuffix: "/hubs/sections/7", json: """
        {"MediaContainer":{"Hub":[
          {"hubIdentifier":"curated","title":"Picks","Metadata":[\(records)]},
          {"hubIdentifier":"movie.recentlyadded","Metadata":[\(records)]}]}}
        """)
        let provider = PlexProvider(session: makeProvider().session, http: http)
        let browse = try await provider.items(in: "7", kind: .movie, page: .init())
        let recommended = try await provider.libraryHubs(libraryID: "7", kind: .movie, limit: 3)
        let recent = try await provider.libraryRecentlyAddedPage(in: "7", kind: .movie, startIndex: 0, limit: 3)
        XCTAssertTrue(provider.libraryQueryCapabilities(in: "7", kind: .movie).isPersonalVideoLibrary)
        XCTAssertFalse(provider.libraryQueryCapabilities(in: "8", kind: .movie).isPersonalVideoLibrary)
        for items in [browse.items, try XCTUnwrap(recommended.first).items, recent.items] {
            XCTAssertEqual(items.map(\.posterURL?.lastPathComponent), ["selected.jpg", "2.jpg", "3.jpg"])
            XCTAssertTrue(items.allSatisfy { $0.isPersonalVideo && !$0.allowsTitleBasedMetadataMatching })
            let restored = try JSONDecoder().decode([MediaItem].self, from: JSONEncoder().encode(items))
            XCTAssertTrue(restored.allSatisfy { !$0.supportsExternalArtworkLookup && $0.kind == .movie })
            var sameName = try XCTUnwrap(restored.first)
            sameName.productionYear = 2025
            XCTAssertTrue(MediaItemIdentity.identities(for: sameName).isEmpty)
        }
        let movie = try JSONDecoder().decode(PlexMetadata.self, from: Data("""
        {"ratingKey":"11","type":"movie","guid":"local://11","librarySectionID":8}
        """.utf8))
        XCTAssertFalse(provider.map(metadata: movie, libraryID: "7").isPersonalVideo)
        XCTAssertTrue(provider.map(metadata: movie).allowsTitleBasedMetadataMatching)
        XCTAssertEqual(http.sentPaths.filter { $0 == "/library/sections" }.count, 1)
    }

    func testPersonalAgentGUIDsIdentifyFramesWithoutASectionOrCatalogMatch() throws {
        let provider = makeProvider()
        for scheme in ["tv.plex.agents.none", "com.plexapp.agents.none", "local", "plex"] {
            let json = """
            {"ratingKey":"42","type":"movie","guid":"\(scheme)://movie/42","Image":[{"type":"snapshot","url":"/still"}]}
            """
            let dto = try JSONDecoder().decode(PlexMetadata.self, from: Data(json.utf8))
            let item = provider.map(metadata: dto)
            let isPersonal = scheme.hasSuffix(".none")
            XCTAssertEqual(item.isPersonalVideo, isPersonal, scheme)
            XCTAssertEqual(item.posterURL != nil, isPersonal, scheme)
        }
    }

    func testLibraryCardsKeepTypedPostersAndEpisodeStillsWhenThumbIsMissing() throws {
        let provider = makeProvider()
        let thumb = "https://art.example/selected.jpg"
        let poster = "https://art.example/cover.jpg"
        let snapshot = "https://art.example/still.jpg"
        for (kind, topLevel, expected) in [
            ("movie", "", poster), ("show", "", poster), ("episode", "", snapshot),
            ("movie", thumb, thumb), ("episode", thumb, thumb)
        ] {
            let json = """
            {"ratingKey":"42","type":"\(kind)","thumb":"\(topLevel)",
             "grandparentThumb":"https://art.example/series.jpg",
             "Image":[{"type":"clearLogo","url":"https://art.example/logo.png"},
                      {"type":"coverPoster","url":"\(poster)"},{"type":"snapshot","url":"\(snapshot)"}]}
            """
            let item = provider.map(metadata: try JSONDecoder().decode(PlexMetadata.self, from: Data(json.utf8)))
            let placement: ArtworkPlacement = kind == "episode" ? .episodeThumbnail : .poster
            XCTAssertEqual(item.artworkReferences(for: placement).first, .remote(try XCTUnwrap(URL(string: expected))))
        }
    }

    func testSelectedSquareBackgroundIsSeparateFromPosterAndLandscapeArtwork() async throws {
        for path in [
            "/library/metadata/42/squareArt/123",
            "https://metadata-static.plex.tv/square.jpg"
        ] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/library/metadata/42", json: """
            {"MediaContainer":{"Metadata":[{
              "ratingKey":"42","type":"movie","title":"Movie",
              "thumb":"/library/metadata/42/thumb/1","art":"/library/metadata/42/art/2",
              "Image":[
                {"type":"coverPoster","url":"/library/metadata/42/thumb/1"},
                {"type":"backgroundSquare","url":"\(path)"},
                {"type":"clearLogo","url":"/library/metadata/42/clearLogo/3"}
              ]
            }]}}
            """)
            let provider = PlexProvider(session: makeProvider().session, http: http)
            let item = try await provider.item(id: "42")
            let references = item.artworkReferences(for: .squareHero)
            XCTAssertEqual(references.count, 1)
            guard case .remote(let url) = try XCTUnwrap(references.first) else {
                return XCTFail("Expected remote square artwork")
            }
            XCTAssertNotEqual(url, item.posterURL)
            XCTAssertNotEqual(url, item.backdropURL)
            XCTAssertFalse(item.artworkReferences(for: .homeHero).contains(.remote(url)))
            XCTAssertNotNil(item.logoURL)
            if path.hasPrefix("https://") {
                XCTAssertEqual(url.absoluteString, path)
                XCTAssertNil(URLComponents(url: url, resolvingAgainstBaseURL: false)?.query)
            } else {
                XCTAssertEqual(url.host, "plex.host")
                let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                let inner = try XCTUnwrap(query.first { $0.name == "url" }?.value)
                let source = try XCTUnwrap(URLComponents(string: inner))
                XCTAssertEqual(source.path, path)
                XCTAssertEqual(source.queryItems?.first { $0.name == "X-Plex-Token" }?.value, "SERVER-TOKEN")
                XCTAssertEqual(query.first { $0.name == "X-Plex-Token" }?.value, "SERVER-TOKEN")
            }
            let restored = try JSONDecoder().decode(MediaItem.self, from: JSONEncoder().encode(item))
            XCTAssertEqual(restored.artworkReferences(for: .squareHero), references)
        }
    }

    func testAbsentOrEmptySquareArtDoesNotPromotePosters() async throws {
        for images in ["[]", #"[{"type":"backgroundSquare","url":""},{"type":"coverPoster","url":"/poster"}]"#] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/library/metadata/42", json: """
            {"MediaContainer":{"Metadata":[{
              "ratingKey":"42","type":"movie","title":"Movie",
              "art":"/library/metadata/42/art/2","Image":\(images)
            }]}}
            """)
            let provider = PlexProvider(session: makeProvider().session, http: http)
            let item = try await provider.item(id: "42")
            XCTAssertTrue(item.artworkReferences(for: .squareHero).isEmpty)
            XCTAssertFalse(item.artworkReferences(for: .homeHero).isEmpty)
        }
    }

    private func makeClient(
        baseURL: URL = URL(string: "https://plex.host:32400")!
    ) -> PlexClient {
        PlexClient(
            baseURL: baseURL,
            deviceProfile: PlexDeviceProfile(clientIdentifier: "dev1"),
            token: "SERVER-TOKEN",
            http: StubHTTPClient()
        )
    }

    private func makeProvider(
        baseURL: URL = URL(string: "https://plex.host:32400")!,
        serverID: String = "server",
        connectionURLs: [URL]? = nil
    ) -> PlexProvider {
        PlexProvider(
            session: UserSession(
                server: MediaServer(
                    id: serverID,
                    name: "Plex",
                    baseURL: baseURL,
                    provider: .plex,
                    connectionURLs: connectionURLs
                ),
                userID: "user",
                userName: "Viewer",
                deviceID: "device",
                accessToken: "SERVER-TOKEN"
            ),
            http: StubHTTPClient()
        )
    }

    func testAbsoluteArtworkURLIsNotSentThroughTheTranscoder() throws {
        let discover = "https://metadata-static.plex.tv/9/gracenote/9abc.jpg"
        let url = try XCTUnwrap(makeClient().imageURL(path: discover, maxWidth: 500))

        XCTAssertEqual(url.absoluteString, discover)
        XCTAssertFalse(url.absoluteString.contains("/photo/:/transcode"))
        XCTAssertFalse(url.absoluteString.contains("SERVER-TOKEN"))
    }

    func testTwoAbsoluteArtworkURLsStayDistinct() throws {
        let client = makeClient()
        let first = try XCTUnwrap(
            client.imageURL(path: "https://metadata-static.plex.tv/9/gracenote/aaa.jpg", maxWidth: 500)
        )
        let second = try XCTUnwrap(
            client.imageURL(path: "https://metadata-static.plex.tv/9/gracenote/bbb.jpg", maxWidth: 500)
        )
        XCTAssertNotEqual(first, second)
    }

    func testServerRelativeArtworkStillUsesTheTranscoder() throws {
        let url = try XCTUnwrap(
            makeClient().imageURL(path: "/library/metadata/12/thumb/1700000000", maxWidth: 500)
        )
        XCTAssertTrue(url.absoluteString.contains("/photo/:/transcode"))
        XCTAssertTrue(url.absoluteString.contains("width=500"))
        XCTAssertEqual(url.host, "plex.host")
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query.first { $0.name == "height" }?.value, "750")
        XCTAssertEqual(query.first { $0.name == "minSize" }?.value, "0")
        XCTAssertEqual(query.first { $0.name == "upscale" }?.value, "0")
    }

    func testProviderRehydratesArtworkFromItemIDWithoutMetadataRequest() throws {
        let url = try XCTUnwrap(
            makeProvider().imageURL(
                itemID: "4407",
                kind: .primary,
                maxWidth: 500
            )
        )
        let components = try XCTUnwrap(
            URLComponents(url: url, resolvingAgainstBaseURL: false)
        )
        let inner = try XCTUnwrap(
            components.queryItems?.first { $0.name == "url" }?.value
        )

        XCTAssertEqual(url.host, "plex.host")
        XCTAssertEqual(url.path, "/photo/:/transcode")
        XCTAssertTrue(inner.contains("/library/metadata/4407/thumb"))
        XCTAssertTrue(
            components.queryItems?.contains {
                $0.name == "X-Plex-Token"
            } == true
        )
    }

    func testTranscodedCompositePreservesQueryAndReplacesExistingTokens() throws {
        let token = "fixture+&=%"
        let client = PlexClient(
            baseURL: URL(string: "https://plex.host:32400/plex")!,
            deviceProfile: PlexDeviceProfile(clientIdentifier: "dev1"), token: token, http: StubHTTPClient()
        )
        let path = "/library/collections/123/composite"
        let parameters = "width=400&height=600&label=A%2BB%26C&label=other"
        for suffix in ["", "&x-plex-token=old&X-Plex-Token=older"] {
            let url = try XCTUnwrap(client.imageURL(path: "\(path)?\(parameters)\(suffix)", maxWidth: 500))
            let outer = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(outer.path, "/plex/photo/:/transcode")
            let items = try XCTUnwrap(outer.queryItems)
            XCTAssertEqual(items.first { $0.name == "width" }?.value, "500")
            XCTAssertEqual(items.first { $0.name == "X-Plex-Token" }?.value, token)
            let inner = try XCTUnwrap(items.first { $0.name == "url" }?.value.flatMap(URLComponents.init(string:)))
            XCTAssertEqual(inner.path, path)
            XCTAssertEqual(inner.queryItems, [
                .init(name: "width", value: "400"), .init(name: "height", value: "600"),
                .init(name: "label", value: "A+B&C"), .init(name: "label", value: "other"),
                .init(name: "X-Plex-Token", value: token)
            ])
            XCTAssertTrue(inner.percentEncodedQuery?.contains("label=A%2BB%26C") == true)
        }
    }

    func testProviderReauthenticatesPersistedTranscodeAndKeepsRevision() throws {
        let live = try XCTUnwrap(
            makeClient().imageURL(
                path: "/library/metadata/4407/thumb/1785747598",
                maxWidth: 500
            )
        )
        let persisted = SyncURLSanitizer.sanitize(live)
        XCTAssertFalse(
            persisted.absoluteString.contains("SERVER-TOKEN")
        )

        let signed = try XCTUnwrap(
            makeProvider().reauthenticatedImageURL(
                persisted,
                maxWidth: 500
            )
        )
        let components = try XCTUnwrap(
            URLComponents(url: signed, resolvingAgainstBaseURL: false)
        )
        let inner = try XCTUnwrap(
            components.queryItems?.first { $0.name == "url" }?.value
        )

        XCTAssertTrue(
            inner.contains(
                "/library/metadata/4407/thumb/1785747598"
            )
        )
        XCTAssertTrue(inner.contains("SERVER-TOKEN"))
        XCTAssertTrue(
            components.queryItems?.contains {
                $0.name == "X-Plex-Token"
                    && $0.value == "SERVER-TOKEN"
            } == true
        )
    }

    func testProviderDoesNotReauthenticateDiscoverArtworkAsLocal() throws {
        let discover = URL(
            string:
                "https://discover.provider.plex.tv"
                + "/library/metadata/5d9c08/thumb/1700000000"
        )!

        XCTAssertNil(
            makeProvider().reauthenticatedImageURL(
                discover,
                maxWidth: 500
            )
        )
    }

    func testProviderDoesNotOwnTranscodedExternalArtwork() throws {
        var components = URLComponents(
            string: "https://plex.host:32400/photo/:/transcode"
        )!
        components.queryItems = [
            URLQueryItem(name: "width", value: "500"),
            URLQueryItem(
                name: "url",
                value:
                    "https://discover.provider.plex.tv"
                    + "/library/metadata/arcane/thumb/1"
            )
        ]
        let persisted = try XCTUnwrap(components.url)
        let provider = makeProvider()

        XCTAssertFalse(provider.ownsPersistedImageURL(persisted))
        XCTAssertNil(
            provider.reauthenticatedImageURL(
                persisted,
                maxWidth: 500
            )
        )
    }

    func testHistoricalArtworkOriginsRemainLiveAndServerScoped() throws {
        let serverID = UUID().uuidString
        let key = "plex.artwork-origins.\(serverID)"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let current = URL(string: "https://current.test/plex")!
        let previous = URL(string: "https://previous.test/old-proxy")!
        let provider = makeProvider(baseURL: current, serverID: serverID)
        let other = makeProvider(baseURL: current, serverID: UUID().uuidString)
        let direct = previous.appendingPathComponent("library/metadata/42/thumb/123")
        var transcode = URLComponents(url: previous.appendingPathComponent("photo/:/transcode"),
                                      resolvingAgainstBaseURL: false)!
        transcode.queryItems = [URLQueryItem(name: "url", value: direct.absoluteString)]
        let saved = [direct, try XCTUnwrap(transcode.url)]

        for url in saved {
            XCTAssertFalse(provider.ownsPersistedImageURL(url))
            XCTAssertNil(provider.reauthenticatedImageURL(url, maxWidth: 500))
        }
        UserDefaults.standard.set([previous.absoluteString], forKey: key)
        for url in saved {
            XCTAssertTrue(provider.ownsPersistedImageURL(url))
            let signed = try XCTUnwrap(provider.reauthenticatedImageURL(url, maxWidth: 500))
            XCTAssertEqual(signed.host, current.host)
            XCTAssertTrue(signed.absoluteString.contains("SERVER-TOKEN"))
            XCTAssertFalse(other.ownsPersistedImageURL(url))
            XCTAssertNil(other.reauthenticatedImageURL(url, maxWidth: 500))
        }
        UserDefaults.standard.removeObject(forKey: key)
        for url in saved {
            XCTAssertFalse(provider.ownsPersistedImageURL(url))
            XCTAssertNil(provider.reauthenticatedImageURL(url, maxWidth: 500))
        }
    }

    func testProviderReauthenticatesDiscoverArtworkWithDiscoverToken() throws {
        let live = try XCTUnwrap(
            PlexClient(
                baseURL: URL(string: "https://plex.host:32400")!,
                deviceProfile: PlexDeviceProfile(clientIdentifier: "dev1"),
                token: "SERVER-TOKEN",
                discoverToken: "OLD-DISCOVER-TOKEN",
                http: StubHTTPClient()
            ).discoverImageURL(
                path: "/library/metadata/arcane/thumb/1"
            )
        )
        let persisted = SyncURLSanitizer.sanitize(live)
        let signed = try XCTUnwrap(
            makeProvider().reauthenticatedDiscoverImageURL(
                persisted,
                discoverToken: "CURRENT-DISCOVER-TOKEN"
            )
        )
        let query = try XCTUnwrap(
            URLComponents(url: signed, resolvingAgainstBaseURL: false)?
                .queryItems
        )

        XCTAssertEqual(signed.host, "discover.provider.plex.tv")
        XCTAssertEqual(signed.path, "/library/metadata/arcane/thumb/1")
        XCTAssertTrue(
            query.contains {
                $0.name == "X-Plex-Token"
                    && $0.value == "CURRENT-DISCOVER-TOKEN"
            }
        )
        XCTAssertFalse(signed.absoluteString.contains("OLD-DISCOVER-TOKEN"))
    }

    func testProviderStripsReverseProxyBasePathFromDirectArtwork() throws {
        let baseURL = URL(string: "https://plex.host/plex")!
        let persisted = URL(
            string:
                "https://plex.host/plex"
                + "/library/metadata/4407/thumb/1785747598"
        )!
        let signed = try XCTUnwrap(
            makeProvider(
                baseURL: baseURL,
                serverID: "reverse-proxy-test"
            ).reauthenticatedImageURL(
                persisted,
                maxWidth: 500
            )
        )
        let components = try XCTUnwrap(
            URLComponents(url: signed, resolvingAgainstBaseURL: false)
        )
        let inner = try XCTUnwrap(
            components.queryItems?.first { $0.name == "url" }?.value
        )

        XCTAssertEqual(signed.path, "/plex/photo/:/transcode")
        XCTAssertTrue(
            inner.hasPrefix(
                "/library/metadata/4407/thumb/1785747598?"
            )
        )
        XCTAssertFalse(inner.hasPrefix("/plex/plex/"))
        XCTAssertFalse(inner.hasPrefix("/plex/library/"))
    }

    func testLibraryNamedProxyDoesNotStripProviderLibraryPath() throws {
        let baseURL = URL(string: "https://plex.host/library")!
        let live = try XCTUnwrap(
            makeClient(baseURL: baseURL).imageURL(
                path: "/library/metadata/4407/thumb/1785747598",
                maxWidth: 500
            )
        )
        let signed = try XCTUnwrap(
            makeProvider(
                baseURL: baseURL,
                serverID: "library-proxy-test"
            ).reauthenticatedImageURL(
                SyncURLSanitizer.sanitize(live),
                maxWidth: 500
            )
        )
        let inner = try XCTUnwrap(
            URLComponents(url: signed, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "url" }?.value
        )

        XCTAssertEqual(signed.path, "/library/photo/:/transcode")
        XCTAssertTrue(
            inner.hasPrefix(
                "/library/metadata/4407/thumb/1785747598?"
            )
        )
    }

    func testProviderReauthenticatesArtworkFromKnownPreviousOrigin() throws {
        let current = URL(string: "http://192.168.1.10:32400")!
        let previous = URL(string: "https://relay.plex.direct")!
        let provider = makeProvider(
            baseURL: current,
            serverID: "failover-artwork-test",
            connectionURLs: [current, previous]
        )
        let persisted = URL(
            string:
                "https://relay.plex.direct"
                + "/library/metadata/4407/thumb/1"
        )!
        let signed = try XCTUnwrap(
            provider.reauthenticatedImageURL(
                persisted,
                maxWidth: 500
            )
        )

        XCTAssertTrue(provider.ownsPersistedImageURL(persisted))
        XCTAssertEqual(signed.host, provider.authenticatedHTTPOrigin.host)
        XCTAssertNotEqual(signed.host, persisted.host)
    }

    func testAbsoluteArtworkIsUntouchedWithoutAWidth() throws {
        let discover = "https://metadata-static.plex.tv/9/gracenote/9abc.jpg"
        let url = try XCTUnwrap(makeClient().imageURL(path: discover, maxWidth: nil))
        XCTAssertEqual(url.absoluteString, discover)
    }

    // MARK: Discover artwork

    func testDiscoverArtworkResolvesAgainstTheDiscoverHost() throws {
        let url = try XCTUnwrap(
            makeClient().discoverImageURL(path: "/library/metadata/5d9c08/thumb/1700000000")
        )
        XCTAssertEqual(url.host, "discover.provider.plex.tv")
        XCTAssertEqual(url.path, "/library/metadata/5d9c08/thumb/1700000000")
        XCTAssertFalse(url.absoluteString.contains("/photo/:/transcode"))
    }

    func testTwoDiscoverArtworkPathsStayDistinct() throws {
        let client = makeClient()
        let first = try XCTUnwrap(client.discoverImageURL(path: "/library/metadata/aaa/thumb/1"))
        let second = try XCTUnwrap(client.discoverImageURL(path: "/library/metadata/bbb/thumb/1"))
        XCTAssertNotEqual(first, second)
    }

    func testAbsoluteDiscoverArtworkIsLeftAlone() throws {
        let absolute = "https://metadata-static.plex.tv/9/gracenote/9abc.jpg"
        let url = try XCTUnwrap(makeClient().discoverImageURL(path: absolute))
        XCTAssertEqual(url.absoluteString, absolute)
    }

    func testEmptyDiscoverPathIsNil() {
        XCTAssertNil(makeClient().discoverImageURL(path: ""))
        XCTAssertNil(makeClient().discoverImageURL(path: nil))
    }

    func testEmptyPathIsStillNil() {
        XCTAssertNil(makeClient().imageURL(path: "", maxWidth: 500))
        XCTAssertNil(makeClient().imageURL(path: nil, maxWidth: 500))
    }
}
