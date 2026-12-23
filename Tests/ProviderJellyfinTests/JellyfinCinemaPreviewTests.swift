import CoreModels
import CoreNetworking
import XCTest
@testable import ProviderJellyfin

final class JellyfinCinemaPreviewTests: XCTestCase {
    private let feature = MediaItem(id: "42", title: "Feature", kind: .movie)

    private func provider(_ kind: ProviderKind, http: StubHTTPClient) -> JellyfinProvider {
        JellyfinProvider(session: .init(
            server: .init(id: "server", name: "Fixture", baseURL: URL(string: "https://fixture.test")!, provider: kind),
            userID: "viewer", userName: "Viewer", deviceID: "device", accessToken: "fixture"
        ), accountID: "account", http: http, playbackRequests: PlaybackInfoRequestCoordinator())
    }

    func testViewerIntrosKeepServerOrderAndPlayClipInsteadOfAdvertisedMovie() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            let path = kind == .emby ? "/Users/viewer/Items/42/Intros" : "/Items/42/Intros"
            let trailer = """
            {"Id":"12","Type":"Video","ExtraType":"Trailer","Name":"Local trailer","ParentId":"81",
             "LocationType":"FileSystem","MediaSources":[{"Id":"source","Protocol":"File","Container":"mp4"}]}
            """
            http.stub(pathSuffix: path, json: """
            {"Items":[{"Id":"11","Type":"Video","Name":"Custom intro"},\(trailer),
                      {"Id":"13","Type":"Video","Name":"Codec clip","ExtraType":"CodecIntro"},
                      {"Id":"14","Type":"Trailer","Name":"Same name","ParentId":"82"}]}
            """)
            http.stub(pathSuffix: "/Users/viewer/Items", requiring: [.init(name: "Ids", value: "81,82")], json: """
            {"Items":[{"Id":"82","Type":"Folder","Name":"Same name"},
                      {"Id":"81","Type":"Movie","Name":"Advertised","UserData":{"Played":true}}]}
            """)
            let provider = provider(kind, http: http)
            let previews = try await (provider as any MediaProvider).cinemaPreviews(for: feature, trailerCount: 0)
            XCTAssertEqual(http.sentPaths, [path, "/Users/viewer/Items"])
            XCTAssertEqual(http.sentMethods.first, .get)
            XCTAssertTrue(http.sentHeaders.first?["Authorization"]?.contains(#"Token="fixture""#) == true)
            let query = try XCTUnwrap(http.sentQueryItems.first)
            if kind == .emby {
                XCTAssertTrue(query.contains { $0.name == "Fields" && $0.value?.contains("ParentId") == true })
            } else {
                XCTAssertEqual(query, [.init(name: "userId", value: "viewer")])
            }
            XCTAssertEqual(previews.map(\.clip.id), ["11", "12", "13", "14"])
            XCTAssertEqual(previews.map(\.isTrailer), [false, true, false, true])
            XCTAssertTrue(previews.allSatisfy { $0.clip.isExtra && $0.clip.sourceAccountID == "account" })
            XCTAssertEqual(previews.map { $0.advertised?.id }, [nil, "81", nil, nil])
            let local = try XCTUnwrap(previews.first { $0.clip.id == "12" })
            XCTAssertEqual(local.advertised?.sourceAccountID, "account")
            XCTAssertEqual(local.advertised?.hasBeenPlayed, true)

            http.stub(pathSuffix: "/Users/viewer/Items/12", json: trailer)
            http.stub(pathSuffix: "/Items/12/PlaybackInfo", json: """
            {"MediaSources":[{"Id":"source","Container":"mp4","SupportsDirectPlay":true}]}
            """)
            var options = StreamingPlaybackOptions(quality: .original)
            options.isCinemaPreview = true
            let request = try await provider.playbackInfo(
                for: local.clip.id, mediaSourceID: nil, forceTranscode: false, streaming: options
            )
            guard case .authenticatedHTTP(let locator) = request.playbackSource else {
                return XCTFail("Expected a viewer-bound clip resource")
            }
            XCTAssertEqual(request.item.id, "12")
            XCTAssertEqual(locator.accountID, "account")
            XCTAssertEqual(locator.itemID, "12")
            XCTAssertEqual(locator.resource.path, "Videos/12/stream.mp4")
        }
    }

    func testSparseFeatureRequiresExactlyOneViewerLibrary() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Users/viewer/Views", json: """
            {"Items":[{"Id":"movies","Type":"CollectionFolder"},{"Id":"other","Type":"CollectionFolder"}]}
            """)
            let provider = provider(kind, http: http)
            for (id, ancestors, expected) in [
                ("42", #"[{"Id":"folder"},{"Id":"movies"}]"#, "movies"),
                ("43", #"[{"Id":"folder"}]"#, nil),
                ("44", #"[{"Id":"movies"},{"Id":"other"}]"#, nil)
            ] {
                http.stub(pathSuffix: "/Items/\(id)/Ancestors", requiring: [.init(name: "UserId", value: "viewer")],
                          json: ancestors)
                let library = try await provider.cinemaFeatureLibraryID(for: id)
                XCTAssertEqual(library, expected)
            }
        }
    }

    func testRestrictedProfilesRequireOneVerifiedMovieLibraryForNativeTrailers() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Intros", json: """
            {"Items":[{"Id":"11","Type":"Trailer","ParentId":"81"},
                      {"Id":"12","Type":"Trailer","ParentId":"82"},
                      {"Id":"13","Type":"Trailer","ParentId":"83"}]}
            """)
            http.stub(pathSuffix: "/Users/viewer/Items", json: """
            {"Items":[{"Id":"81","Type":"Movie","ParentId":"folder"},
                      {"Id":"82","Type":"Movie","ParentId":"hidden"},
                      {"Id":"83","Type":"Movie"}]}
            """)
            http.stub(pathSuffix: "/Users/viewer/Views", json: """
            {"Items":[{"Id":"movies","Type":"CollectionFolder"},{"Id":"hidden","Type":"CollectionFolder"}]}
            """)
            http.stub(pathSuffix: "/Items/81/Ancestors", requiring: [.init(name: "UserId", value: "viewer")],
                      json: #"[{"Id":"folder"},{"Id":"movies"}]"#)
            http.stub(pathSuffix: "/Items/83/Ancestors", json: #"[{"Id":"movies"},{"Id":"hidden"}]"#)
            let result = try await provider(kind, http: http).cinemaPreviews(
                for: feature, trailerCount: 2, requiresLibraryID: true
            )
            XCTAssertEqual(result.map { $0.advertised?.libraryID }, ["movies", "hidden", nil])
        }
    }

    func testLocalTrailerCanIdentifyAnUnavailableMovieOnlyThroughItsExactParent() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/Intros", json: """
        {"Items":[{"Id":"11","Type":"Trailer","ParentId":"81","ProviderIds":{"Tmdb":"123"}},
                  {"Id":"12","Type":"Trailer","ParentId":"82"}]}
        """)
        http.stub(pathSuffix: "/Users/viewer/Items", json: """
        {"Items":[{"Id":"81","Type":"Movie","Name":"Advertised","LocationType":"Virtual","ProviderIds":{"Tmdb":"456"}},
                  {"Id":"82","Type":"Movie","Name":"Unknown","LocationType":"Virtual"}]}
        """)
        let previews = try await provider(.emby, http: http).cinemaPreviews(for: feature, trailerCount: 2)
        XCTAssertEqual(previews.map { $0.advertised?.requestTMDbID }, [456, nil])
        XCTAssertEqual(previews.first?.advertised?.locallyValidatedPlayableSource, false)
    }

    func testRejectsUnavailableAndExternalRowsWithoutGuessingOrFollowingLinks() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Intros", json: """
            {"Items":[{"Id":"1","Type":"Movie"},{"Id":"2","Type":"Audio"},
                      {"Id":"3","Type":"Video","MediaType":"Audio"},
                      {"Id":"4","Type":"Video","LocationType":"Virtual"},
                      {"Id":"5","Type":"Trailer","Path":"https://outside.test/trailer"},
                      {"Id":"6","Type":"Trailer","MediaSources":[{"Protocol":"Http"}]},
                      {"Id":"7","Type":"Video","MediaSources":[{"IsRemote":true}]},
                      {"Id":"8","Type":"Video","MediaSources":[]},
                      {"Id":"../9","Type":"Trailer"},{"Id":"10","Type":"Video","PlayAccess":"None"},
                      {"Id":"11","Type":"Video","Path":"/media/clip.strm"},
                      {"Id":"12","Type":"Trailer","Name":"Feature","ProviderIds":{"Tmdb":"123"}},
                      {"Id":"42","Type":"Video"},{"Id":"13","Type":"Video"}]}
            """)
            let previews = try await provider(kind, http: http).cinemaPreviews(for: feature, trailerCount: 2)
            XCTAssertEqual(previews.map(\.clip.id), ["12"])
            XCTAssertNil(previews.first?.advertised)
            XCTAssertEqual(http.sentPaths.count, 1)
        }
    }

    func testChangedDetailOrRemoteNegotiationRejectsClipAndReleasesSession() async throws {
        for (id, remote) in [("42", false), ("12", true)] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/Users/viewer/Items/12", json: #"{"Id":"\#(id)","Type":"Video"}"#)
            http.stub(pathSuffix: "/Items/12/PlaybackInfo", json: """
            {"PlaySessionId":"preview","MediaSources":[{"Id":"file","IsRemote":\(remote),"Container":"mp4"}]}
            """)
            http.stub(pathSuffix: "/Videos/ActiveEncodings", json: "{}")
            var options = StreamingPlaybackOptions(quality: .original)
            options.isCinemaPreview = true
            do {
                _ = try await provider(.jellyfin, http: http).playbackInfo(
                    for: "12", mediaSourceID: nil, forceTranscode: false, streaming: options
                )
                XCTFail("Preview negotiation must not substitute a different item or a remote source")
            } catch {
                XCTAssertEqual(error as? StreamingQualityError, .sourceUnavailable)
            }
            XCTAssertEqual(http.method(forPathSuffix: "/Videos/ActiveEncodings"), .delete)
        }
    }
}
