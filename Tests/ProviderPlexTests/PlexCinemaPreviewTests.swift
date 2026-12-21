import CoreModels
import CoreNetworking
import XCTest
@testable import ProviderPlex

final class PlexCinemaPreviewTests: XCTestCase {
    private let feature = MediaItem(id: "42", title: "Feature", kind: .movie)
    private let movie = #"{"type":"movie","ratingKey":"42","key":"/library/metadata/42"}"#
    private let bumper = """
    {"type":"clip","subtype":"preroll","ratingKey":"10","title":"Custom intro",
     "Media":[{"Part":[{"key":"/library/parts/500/file.mp4"}]}]}
    """
    private let trailer = """
    {"type":"clip","subtype":"trailer","ratingKey":"11","key":"/library/metadata/11",
     "parentRatingKey":"81","title":"Local trailer","playQueueItemID":701,
     "Media":[{"id":8,"container":"mp4","videoCodec":"h264","audioCodec":"aac",
               "Part":[{"id":501,"key":"/library/parts/501/123/file.mp4","file":"/media/local.mp4"}]}]}
    """
    private let hostedTrailer = """
    {"type":"clip","ratingKey":"21","key":"/library/metadata/21","guid":"iva://provider/123",
     "subtype":"trailer","extraType":1,"title":"Preview",
     "Media":[{"id":9,"container":"mp4","videoCodec":"h264","audioCodec":"aac",
               "Part":[{"key":"/services/iva/assets/123/video.mp4?bitrate=1500&fmt=4"}]}]}
    """

    private func provider(http: StubHTTPClient) -> PlexProvider {
        PlexProvider(session: .init(
            server: .init(id: "server", name: "Fixture", baseURL: URL(string: "https://fixture.test")!, provider: .plex),
            userID: "viewer", userName: "Viewer", deviceID: "device", accessToken: "fixture"
        ), accountID: "account", http: http)
    }

    func testQueueIsBoundToViewerAndRequestedFeatureAndPlaysTheClipItself() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/playQueues", json: """
        {"MediaContainer":{"playQueueSelectedItemID":701,"playQueueSelectedMetadataItemID":11,
          "Metadata":[\(trailer),\(bumper),
                      {"ratingKey":"12","type":"clip","extraType":1,"title":"Advertised",
                       "Media":[{"Part":[{"key":"/library/parts/502/file.mp4"}]}]},
                      \(movie),\(trailer)]}}
        """)
        http.stub(pathSuffix: "/library/metadata/81", json: """
        {"MediaContainer":{"Metadata":[{"type":"movie","ratingKey":"81","title":"Advertised","viewCount":1}]}}
        """)
        let provider = provider(http: http)
        let previews = try await (provider as any MediaProvider).cinemaPreviews(for: feature, trailerCount: 2)
        XCTAssertEqual(http.sentPaths, ["/playQueues", "/library/metadata/81"])
        XCTAssertEqual(http.sentMethods.first, .post)
        XCTAssertEqual(http.sentHeaders.first?["X-Plex-Token"], "fixture")
        XCTAssertEqual(http.sentHeaders.first?["X-Plex-Client-Identifier"], "device")
        let query = try XCTUnwrap(http.sentQueryItems.first)
        XCTAssertTrue(query.contains(.init(name: "type", value: "video")))
        XCTAssertTrue(query.contains(.init(name: "extrasPrefixCount", value: "2")))
        XCTAssertTrue(query.contains(.init(name: "uri", value: "server://server/com.plexapp.plugins.library/library/metadata/42")))
        XCTAssertEqual(previews.map(\.clip.id), ["11", "10", "12"])
        XCTAssertEqual(previews.map(\.isTrailer), [true, false, true])
        XCTAssertTrue(previews.allSatisfy { $0.clip.isExtra && $0.clip.sourceAccountID == "account" })
        XCTAssertEqual(previews.map { $0.advertised?.id }, ["81", nil, nil])
        let first = try XCTUnwrap(previews.first)
        XCTAssertEqual(first.advertised?.sourceAccountID, "account")
        XCTAssertEqual(first.advertised?.hasBeenPlayed, true)

        http.stub(pathSuffix: "/library/metadata/11", json: #"{"MediaContainer":{"Metadata":[\#(trailer)]}}"#)
        var options = StreamingPlaybackOptions(quality: .original)
        options.isCinemaPreview = true
        let request = try await provider.playbackInfo(
            for: first.clip.id, mediaSourceID: nil, forceTranscode: false, streaming: options
        )
        guard case .authenticatedHTTP(let locator) = request.playbackSource else {
            return XCTFail("Expected a viewer-bound clip resource")
        }
        XCTAssertEqual(request.item.id, "11")
        XCTAssertEqual(locator.itemID, "11")
        XCTAssertEqual(locator.accountID, "account")
        XCTAssertEqual(locator.resource.path, "library/parts/501/123/file.mp4")
    }

    func testTheatricalPromotionRequiresMatchingAssetAndUsesNoServerCredentials() async throws {
        let url = "https://video.internetvideoarchive.net/video.mp4?cmd=6&publishedid=123&customerid=1&fmt=4&videokbrate=1500&e=1&h=test"
        let row = hostedTrailer.replacingOccurrences(of: "iva://provider/123", with: url)
        let wrong = row.replacingOccurrences(of: "publishedid=123", with: "publishedid=456")
        let foreign = row.replacingOccurrences(of: "video.internetvideoarchive.net", with: "other.example")
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/playQueues", json: """
        {"MediaContainer":{"Metadata":[\(wrong),\(foreign),\(row),\(movie)]}}
        """)
        http.stub(pathSuffix: "/library/metadata/21", json: #"{"MediaContainer":{"Metadata":[\#(row)]}}"#)
        let provider = provider(http: http)
        let previews = try await provider.cinemaPreviews(for: feature, trailerCount: 2)
        XCTAssertEqual(previews.map(\.historyID), ["iva:123"])
        XCTAssertNil(previews.first?.clip.providerIDs["PlexGuid"])
        var options = StreamingPlaybackOptions(quality: .original)
        options.isCinemaPreview = true
        options.promotionalAssetID = previews.first?.promotionalAssetID
        let request = try await provider.playbackInfo(for: "21", mediaSourceID: nil, forceTranscode: false, streaming: options)
        XCTAssertEqual(request.streamURL?.absoluteString, url)
        XCTAssertNil(request.playbackSource)
        XCTAssertTrue(request.suppressOrdinaryWatchReporting)
        XCTAssertEqual(http.sentPaths, ["/playQueues", "/library/metadata/21"])
        options.promotionalAssetID = "iva:456"
        do {
            _ = try await provider.playbackInfo(for: "21", mediaSourceID: nil, forceTranscode: false, streaming: options)
            XCTFail("A refreshed clip must still match the queued asset")
        } catch StreamingQualityError.sourceUnavailable {}
    }

    func testEpisodeDoesNotCreateANativeCinemaQueue() async throws {
        let http = StubHTTPClient()
        let episode = MediaItem(id: "42", title: "Episode", kind: .episode)
        let previews = try await provider(http: http).cinemaPreviews(for: episode, trailerCount: 2)
        XCTAssertTrue(previews.isEmpty)
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    func testZeroRequestsPreRollAndCannotAccidentallyIncludeTrailers() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/playQueues", json: """
        {"MediaContainer":{"Metadata":[\(trailer),\(bumper),\(movie)]}}
        """)
        let previews = try await provider(http: http).cinemaPreviews(for: feature, trailerCount: 0)
        XCTAssertTrue(http.sentQueryItems.first?.contains(.init(name: "extrasPrefixCount", value: "0")) == true)
        XCTAssertEqual(previews.map(\.clip.id), ["10"])
        XCTAssertEqual(http.sentPaths, ["/playQueues"])
    }

    func testMissingOrWrongFeatureNeverAuthorizesAQueuePrefix() async throws {
        for rows in [
            trailer,
            #"\#(trailer),{"type":"movie","ratingKey":"9"},\#(movie)"#,
            #"\#(trailer),{"type":"episode","ratingKey":"42"}"#,
            #"\#(trailer),{"type":"movie","ratingKey":"42","key":"/library/metadata/9"}"#
        ] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/playQueues", json: #"{"MediaContainer":{"Metadata":[\#(rows)]}}"#)
            let previews = try await provider(http: http).cinemaPreviews(for: feature, trailerCount: 1)
            XCTAssertTrue(previews.isEmpty)
            XCTAssertEqual(http.sentPaths, ["/playQueues"])
        }
    }

    func testPlexPassTrailersUseOnlyTheViewerBoundServerTranscode() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/playQueues", json: #"{"MediaContainer":{"Metadata":[\#(hostedTrailer),\#(movie)]}}"#)
        http.stub(pathSuffix: "/library/metadata/81/extras", json: """
        {"MediaContainer":{"Metadata":[\(hostedTrailer),\(trailer)]}}
        """)
        http.stub(pathSuffix: "/library/metadata/21", json: #"{"MediaContainer":{"Metadata":[\#(hostedTrailer)]}}"#)
        http.stub(pathSuffix: "/video/:/transcode/universal/decision", json: """
        {"MediaContainer":{"transcodeDecisionCode":1001,"Metadata":[{"Media":[{"container":"mp4","videoCodec":"h264"}]}]}}
        """)
        http.stub(pathSuffix: "/video/:/transcode/universal/stop", json: "{}")
        let provider = provider(http: http)
        let queue = try await provider.cinemaPreviews(for: feature, trailerCount: 1)
        XCTAssertEqual(queue.map(\.clip.id), ["21"])
        XCTAssertNil(queue.first?.advertised)
        let attached = try await (provider as any MediaProvider).cinemaTrailers(for: "81")
        XCTAssertEqual(attached.map(\.id), ["11", "21"])

        var options = StreamingPlaybackOptions(quality: .original)
        options.isCinemaPreview = true
        let request = try await provider.playbackInfo(
            for: "21", mediaSourceID: nil, forceTranscode: false, streaming: options
        )
        guard case let .authenticatedHTTP(locator) = request.playbackSource else {
            return XCTFail("Expected authenticated Plex streaming")
        }
        XCTAssertEqual(locator.resource.path, "video/:/transcode/universal/start.m3u8")
        XCTAssertEqual(locator.deliveryMode, .serverTranscode)
        XCTAssertEqual(locator.accountID, "account")
        XCTAssertEqual(locator.itemID, "21")
        XCTAssertNil(request.originalFileSource)
        XCTAssertNil(request.localRemuxSource)
        XCTAssertNil(request.scrubStillSource)
        let decision = try XCTUnwrap(http.queryItems(forPathSuffix: "/decision"))
        XCTAssertTrue(decision.contains(.init(name: "path", value: "/library/metadata/21")))
        XCTAssertTrue(decision.contains(.init(name: "directPlay", value: "0")))
        await provider.releaseStreamingSession(request)
        XCTAssertEqual(http.sentPaths.last, "/video/:/transcode/universal/stop")
        XCTAssertFalse(http.sentPaths.contains { $0.contains("/services/iva/") })
    }

    func testAttachedTrailersRejectWrongParentsAndMixedOrExternalRenditions() async throws {
        let http = StubHTTPClient()
        let external = hostedTrailer.replacingOccurrences(of: "/services/iva/", with: "https://outside.test/services/iva/")
        let mixed = hostedTrailer.replacingOccurrences(of: #""Media":["#, with: #""Media":[{"Part":[{"key":"/library/parts/9/file.mp4"}]},"#)
        http.stub(pathSuffix: "/library/metadata/82/extras", json: """
        {"MediaContainer":{"Metadata":[\(trailer),\(external),\(mixed)]}}
        """)
        let attached = try await provider(http: http).cinemaTrailers(for: "82")
        XCTAssertTrue(attached.isEmpty)
    }

    func testRejectsUnverifiedHostedMissingAndAmbiguousPartsIncludingWhenMetadataChangesAtPlayback() async throws {
        let http = StubHTTPClient()
        let hosted = """
        {"type":"clip","ratingKey":"11","guid":"iva://provider/123","subtype":"trailer",
         "Media":[{"Part":[{"key":"/services/iva/assets/123?format=mp4"}]}]}
        """
        http.stub(pathSuffix: "/playQueues", json: """
        {"MediaContainer":{"Metadata":[\(hosted),
          {"type":"clip","ratingKey":"99"},
          {"type":"clip","ratingKey":"98","Media":[{"Part":[{"key":"https://outside.test/file.mp4"}]}]},
          {"type":"clip","ratingKey":"97","Media":[{"Part":[{"key":"/library/parts/3/../file.mp4"}]}]},
          {"type":"clip","ratingKey":"96","Media":[{"Part":[{"key":"/library/parts/4/file.mp4","exists":false}]}]},
          {"type":"clip","ratingKey":"95","Media":[{"Part":[{"key":"/library/parts/5/file.mp4","accessible":"0"}]}]},
          {"type":"clip","ratingKey":"94","key":"/library/metadata/42","Media":[{"Part":[{"key":"/library/parts/6/file.mp4"}]}]},
          \(bumper),\(movie)]}}
        """)
        let provider = provider(http: http)
        let previews = try await provider.cinemaPreviews(for: feature, trailerCount: 1)
        XCTAssertEqual(previews.map(\.clip.id), ["10"])
        var options = StreamingPlaybackOptions(quality: .original)
        options.isCinemaPreview = true
        http.stubSequence(pathSuffix: "/library/metadata/11", jsons: [movie, hosted].map {
            #"{"MediaContainer":{"Metadata":[\#($0)]}}"#
        })
        for _ in 0..<2 {
            do {
                _ = try await provider.playbackInfo(for: "11", mediaSourceID: nil, forceTranscode: false, streaming: options)
                XCTFail("Preview playback must revalidate the current metadata and media part")
            } catch {
                XCTAssertEqual(error as? StreamingQualityError, .sourceUnavailable)
            }
        }
    }
}
