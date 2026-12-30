import XCTest
import CoreModels
import CoreNetworking
@testable import ProviderPlex

/// Phase 1: Plex on-demand subtitle search/download parity with Jellyfin. The
/// keyless, server-proxied search maps `<Stream>` results to `RemoteSubtitle`,
/// and the download PUTs the chosen result's `key` back to the item.
final class PlexRemoteSubtitleTests: XCTestCase {
    func testSubtitleDiscoveryUsesRequestedVersionAndRejectsMissingVersion() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/rk1", json: """
        {"MediaContainer":{"Metadata":[{"ratingKey":"rk1","type":"movie","Media":[
          {"id":1,"Part":[{"id":11,"Stream":[{"id":21,"streamType":3,"codec":"srt","key":"/library/streams/21"}]}]},
          {"id":2,"Part":[{"id":12,"Stream":[{"id":22,"streamType":3,"codec":"ass","languageTag":"fr","forced":1,"hearingImpaired":1,"key":"/library/streams/22"}]}]}
        ]}]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let tracks = try await provider.subtitleTracks(context: .init(itemID: "rk1", mediaSourceID: "2"))
        XCTAssertEqual(tracks.map(\.id), [22])
        XCTAssertTrue(tracks[0].isForced)
        XCTAssertTrue(tracks[0].isHearingImpaired)
        guard case .authenticatedHTTP(let source)? = tracks[0].deliverySource else { return XCTFail("Missing delivery source") }
        XCTAssertEqual(source.mediaSourceID, "2")
        do {
            _ = try await provider.subtitleTracks(context: .init(itemID: "rk1", mediaSourceID: "missing"))
            XCTFail("Never fall back to another version")
        } catch { XCTAssertEqual(error as? AppError, .notFound) }
        XCTAssertTrue(stub.sentPaths.allSatisfy { $0.hasSuffix("/library/metadata/rk1") })
    }

    private func makeSession() -> UserSession {
        UserSession(
            server: MediaServer(id: "srv", name: "Home", baseURL: URL(string: "https://plex.host:32400")!, provider: .plex),
            userID: "u1", userName: "Alice", deviceID: "d1", accessToken: "TOKEN"
        )
    }

    private func searchStub(episode: Bool = false) -> StubHTTPClient {
        let stub = StubHTTPClient()
        let item = episode
            ? #"{"type":"episode","grandparentTitle":"The Hidden Power","parentIndex":3,"index":1}"#
            : #"{"type":"movie"}"#
        stub.stub(pathSuffix: "/library/metadata/rk1", json: #"{"MediaContainer":{"Metadata":[\#(item)]}}"#)
        return stub
    }

    func testWrongSeriesTriggersTitleRetryThatRejectsOtherEpisodesAndAmbiguousNames() async throws {
        let stub = searchStub(episode: true)
        let suffix = "/library/metadata/rk1/subtitles"
        stub.stubSequence(pathSuffix: suffix, jsons: [
            #"{"MediaContainer":{"Stream":[{"title":"Power (2014) 3x01"},{"title":"Power.2014.S03E01"}]}}"#,
            #"{"MediaContainer":{"Stream":[{"title":"The.Hidden.Power.S03E02"},{"title":"The.Hidden.Power.S02E01"},{"title":"S03E01"},{"title":"Unidentified"},{"title":"Power.S03E01"},{"title":"The.Hidden.Power.S03E01","key":"right"}]}}"#
        ])
        let provider = PlexProvider(session: makeSession(), http: stub)
        let results = try await provider.remoteSubtitleSearch(itemID: "rk1", language: "eng")
        XCTAssertEqual(results.map(\.id), ["right"])
        let queries = zip(stub.sentPaths, stub.sentQueryItems).filter { $0.0 == suffix }.map(\.1)
        XCTAssertEqual(queries.count, 2)
        XCTAssertNil(queries.first?.first { $0.name == "title" })
        XCTAssertEqual(queries.last?.first { $0.name == "title" }?.value, "The Hidden Power")
        XCTAssertEqual(queries.first, queries.last?.filter { $0.name != "title" })
    }

    func testItemSearchRetainsCorrectEpisodeWithoutRetryingAcrossTheSeries() async throws {
        let stub = searchStub(episode: true)
        let suffix = "/library/metadata/rk1/subtitles"
        stub.stub(pathSuffix: suffix, json: #"{"MediaContainer":{"Stream":[{"title":"Power 3x01"},{"title":"The Hidden Power (2024) 3x01","key":"one"},{"title":"The Hidden Power 3x02"}]}}"#)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let results = try await provider.remoteSubtitleSearch(itemID: "rk1", language: "en")
        XCTAssertEqual(results.map(\.id), ["one"])
        XCTAssertEqual(stub.sentPaths.filter { $0 == suffix }.count, 1)
    }

    func testEpisodeSearchAllowsElidedOrSeparatedApostrophesButRejectsOtherTitlesAndEpisodes() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/rk1", json: #"{"MediaContainer":{"Metadata":[{"type":"episode","grandparentTitle":"Schitt’s Creek","parentIndex":1,"index":1}]}}"#)
        stub.stub(pathSuffix: "/library/metadata/rk1/subtitles", json: """
        {"MediaContainer":{"Stream":[
          {"title":"Schitts.Creek.2015.S01E01","key":"elided"},
          {"title":"Schitt.s.Creek.S01E01","key":"separated"},
          {"title":"Schitt's Creek S01E01","key":"straight"},
          {"title":"Schitts.Creek.S01E02","key":"wrong-episode"},
          {"title":"Schitts.Creekside.S01E01","key":"wrong-series"}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let results = try await provider.remoteSubtitleSearch(itemID: "rk1", language: "en")
        XCTAssertEqual(results.map(\.id), ["elided", "separated", "straight"])
    }

    func testRemoteSubtitleSearchMapsResultsAndPassesLanguage() async throws {
        let stub = searchStub()
        stub.stub(pathSuffix: "/library/metadata/rk1/subtitles", json: """
        {"MediaContainer":{"Stream":[
          {"key":"/subtitles/opensubtitles/12345","title":"Movie.2020.en.srt",
           "language":"English","languageCode":"en","format":"srt",
           "providerTitle":"OpenSubtitles","score":1200,"forced":0,"hearingImpaired":1}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let results = try await provider.remoteSubtitleSearch(itemID: "rk1", language: "en")
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].id, "/subtitles/opensubtitles/12345")
        XCTAssertEqual(results[0].name, "Movie.2020.en.srt")
        XCTAssertEqual(results[0].providerName, "OpenSubtitles")
        XCTAssertEqual(results[0].language, "en")
        XCTAssertEqual(results[0].format, "srt")
        XCTAssertEqual(results[0].downloadCount, 1200)
        XCTAssertFalse(results[0].isForced)
        XCTAssertTrue(results[0].isHearingImpaired, "HI flag maps from Plex hearingImpaired")
        XCTAssertFalse(results[0].isHashMatch)

        XCTAssertTrue(stub.sentPaths.contains { $0.hasSuffix("/library/metadata/rk1/subtitles") })
        let query = stub.queryItems(forPathSuffix: "/library/metadata/rk1/subtitles") ?? []
        XCTAssertTrue(query.contains { $0.name == "language" && $0.value == "en" })
    }

    func testRemoteSubtitleSearchNormalisesLanguageToAlpha2() async throws {
        let stub = searchStub()
        stub.stub(pathSuffix: "/library/metadata/rk1/subtitles", json: #"{"MediaContainer":{"Stream":[]}}"#)
        let provider = PlexProvider(session: makeSession(), http: stub)

        // Plex wants ISO-639-1; a 3-letter code must be folded to 2-letter.
        _ = try await provider.remoteSubtitleSearch(itemID: "rk1", language: "eng")
        let query = stub.queryItems(forPathSuffix: "/library/metadata/rk1/subtitles") ?? []
        XCTAssertTrue(query.contains { $0.name == "language" && $0.value == "en" })
    }

    func testRemoteSubtitleSearchEmptyWhenNoSource() async throws {
        let stub = searchStub()
        stub.stub(pathSuffix: "/library/metadata/rk1/subtitles", json: #"{"MediaContainer":{}}"#)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let results = try await provider.remoteSubtitleSearch(itemID: "rk1", language: "en")
        XCTAssertTrue(results.isEmpty)
    }

    func testRelevanceScoreAndFilenameDoNotClaimAHashMatch() async throws {
        let stub = searchStub()
        stub.stub(pathSuffix: "/library/metadata/rk1/subtitles", json: """
        {"MediaContainer":{"Stream":[
          {"key":"/subtitles/opensubtitles/12345","title":"Exact.Hash.Match.en.srt",
           "languageCode":"en","score":99999}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let results = try await provider.remoteSubtitleSearch(itemID: "rk1", language: "en")

        XCTAssertEqual(results.count, 1)
        XCTAssertFalse(results[0].isHashMatch)
    }

    func testDownloadRemoteSubtitlePUTsKeyToSubtitlesPath() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/rk1/subtitles", json: #"{"MediaContainer":{}}"#)
        let provider = PlexProvider(session: makeSession(), http: stub)

        try await provider.downloadRemoteSubtitle(itemID: "rk1", subtitleID: "/subtitles/opensubtitles/9")
        XCTAssertEqual(stub.method(forPathSuffix: "/library/metadata/rk1/subtitles"), .put)
        let query = stub.queryItems(forPathSuffix: "/library/metadata/rk1/subtitles") ?? []
        XCTAssertTrue(query.contains { $0.name == "key" && $0.value == "/subtitles/opensubtitles/9" })
    }

    func testPlexAdvertisesRemoteSubtitlesCapability() {
        let provider = PlexProvider(session: makeSession(), http: StubHTTPClient())
        XCTAssertTrue(provider.capabilities.contains(.remoteSubtitles))
        XCTAssertTrue(provider.capabilities.contains(.music), "must not drop the Music capability")
        XCTAssertTrue(provider.capabilities.contains(.video))
    }

    func testDownloadedSRTIsMarkedExternalAndKeepsItsOriginalDeliveryFormat() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/rk1", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"rk1","title":"Episode","type":"episode","Media":[
            {"id":1,"Part":[{"id":2,"Stream":[
              {"id":20,"index":3,"streamType":3,"codec":"pgs","languageCode":"en"},
              {"id":21,"index":4,"streamType":3,"codec":"srt","languageCode":"en",
               "key":"/library/streams/21/subtitle.srt"}
            ]}]}
          ]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)
        let tracks = try await provider.subtitleTracks(forItemID: "rk1")
        XCTAssertEqual(tracks.count, 2)
        XCTAssertFalse(tracks[0].isExternal)
        XCTAssertTrue(tracks[0].isImageBasedSubtitle)
        XCTAssertTrue(tracks[1].isExternal)
        XCTAssertFalse(tracks[1].isImageBasedSubtitle)
        XCTAssertEqual(tracks[1].language, "en")
        guard case .authenticatedHTTP(let locator)? = tracks[1].deliverySource else {
            return XCTFail("Expected the downloaded subtitle's delivery source")
        }
        XCTAssertTrue(locator.resource.path.hasSuffix("/library/streams/21/subtitle.srt")
                      || locator.resource.path == "library/streams/21/subtitle.srt")
        XCTAssertEqual(locator.formatHint.container, "srt")
    }
}
