import CoreModels
import Foundation
import XCTest
@testable import ProviderIPTV

/// Panels describe no movie files and not every episode, so what playback reads from a file is kept beside the
/// catalogue and shown with the title from then on, through listing refreshes and relaunches, for the 8,192 files
/// played most recently.
final class IPTVPlayedStreamFactsTests: XCTestCase {
    private final class Listing: @unchecked Sendable {
        private let lock = NSLock()
        private var added = "1700000000"
        var movieAdded: String { get { lock.withLock { added } } set { lock.withLock { added = newValue } } }
    }

    private static let played = PlayedStreamFacts(
        probe: ProbedStreamFacts(videoWidth: 3840, videoHeight: 1600, videoRangeType: "DOVI",
                                 audioCodec: "eac3", audioChannels: 6),
        audioLanguage: "deu", audioLanguages: ["deu", "eng"]
    )

    private var root: URL!
    private var credential: IPTVCredential!
    private var listing: Listing!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        credential = try! IPTVCredential(
            mode: .xtream, address: URL(string: "https://provider.test")!,
            username: "fixture-user", password: "fixture-password"
        )
        listing = Listing()
        let listing = listing!
        IPTVFixture.state.reset()
        IPTVFixture.state.handler = { request in
            let action = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first { $0.name == "action" }?.value
            let payload: String
            switch action {
            case nil: payload = #"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["m3u8"]}}"#
            case "get_vod_streams":
                payload = """
                [{"stream_id":"1","name":"DE - Geklaute Weihnachten (2024)","added":"\(listing.movieAdded)","container_extension":"mkv"},
                 {"stream_id":"2","name":"4K-EN - Other (2024)","added":"1700000000","container_extension":"mkv"}]
                """
            case "get_vod_info": payload = #"{"info":{"bitrate":20344},"movie_data":{"container_extension":"mkv"}}"#
            case "get_series": payload = #"[{"series_id":30,"name":"EN - Show (2024)","last_modified":"100"}]"#
            case "get_series_info":
                payload = #"{"info":{"plot":"Plot"},"episodes":{"1":[{"id":31,"episode_num":1,"title":"Pilot","container_extension":"mkv","info":{"bitrate":4285}}]}}"#
            case "get_vod_categories", "get_series_categories", "get_live_categories", "get_live_streams": payload = "[]"
            default: throw URLError(.unsupportedURL)
            }
            return (200, ["Content-Type": "application/json"], Data(payload.utf8))
        }
    }

    override func tearDown() {
        IPTVFixture.state.reset()
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func makeProvider() async throws -> IPTVProvider {
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Fixture", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        return try IPTVProvider(
            context: .init(session: session, accountID: "account", credentialRevision: .init(),
                           localMediaContext: .init(accountID: "account", profileID: "fixture", profileNamespace: nil)),
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
    }

    private func movies(_ provider: IPTVProvider) async throws -> [String: MediaItem] {
        let page = try await provider.items(in: "movies", kind: .movie, page: .init(limit: 50))
        return Dictionary(uniqueKeysWithValues: page.items.map { ($0.id, $0) })
    }

    func testPlayedFactsShowWithTheTitleAfterARelaunch() async throws {
        let provider = try await makeProvider()
        var listed = try await movies(provider)
        XCTAssertNil(listed["movie:1"]?.mediaInfo, "Nothing is known before the movie is played.")
        XCTAssertEqual(listed["movie:2"]?.technicalBadges.map(\.label), ["4K"])

        await provider.recordPlayedStreamFacts(Self.played, itemID: "movie:1")
        listed = try await movies(provider)
        let info = try XCTUnwrap(listed["movie:1"]?.mediaInfo)
        XCTAssertEqual(info.video?.width, 3840)
        XCTAssertEqual(info.audio?.codec, "eac3")
        XCTAssertEqual(info.audio?.language, "deu")
        XCTAssertEqual(info.audioLanguages, ["deu", "eng"])
        XCTAssertEqual(listed["movie:1"]?.technicalBadges.first?.label, "4K")
        let detail = try await provider.item(id: "movie:1")
        XCTAssertEqual(detail.mediaInfo?.video?.height, 1600, "The detail page shows them too.")
        XCTAssertEqual(detail.mediaInfo?.bitrate, 20_344_000, "Beside what the panel's details list.")
        let request = try await provider.playbackInfo(for: "movie:1")
        XCTAssertEqual(request.item.mediaInfo?.video?.videoRangeType, "DOVI")
        await provider.teardown()

        let relaunched = try await makeProvider()
        let again = try await movies(relaunched)
        XCTAssertEqual(again["movie:1"]?.mediaInfo?.video?.width, 3840, "Kept across a relaunch.")
        XCTAssertNil(again["movie:2"]?.mediaInfo?.video)
        await relaunched.teardown()
    }

    func testPlayedEpisodeFactsShowInItsSeason() async throws {
        let provider = try await makeProvider()
        let seasons = try await provider.children(of: "series:30")
        let season = try XCTUnwrap(seasons.first)
        var episodes = try await provider.children(of: season.id)
        XCTAssertEqual(episodes.map(\.id), ["episode:30:31"])
        XCTAssertNil(episodes.first?.mediaInfo?.video, "The panel listed only the episode's bitrate.")

        await provider.recordPlayedStreamFacts(
            PlayedStreamFacts(probe: ProbedStreamFacts(videoWidth: 1920, videoHeight: 1080, videoRangeType: "SDR"),
                              audioLanguages: ["tur"]),
            itemID: "episode:30:31"
        )
        await provider.recordPlayedStreamFacts(Self.played, itemID: "series:30")
        episodes = try await provider.children(of: season.id)
        XCTAssertEqual(episodes.first?.technicalBadges.first?.label, "1080p")
        XCTAssertEqual(episodes.first?.mediaInfo?.bitrate, 4_285_000)
        XCTAssertEqual(episodes.first?.mediaInfo?.audioLanguages, ["tur"])
        let series = try await provider.item(id: "series:30")
        XCTAssertNil(series.mediaInfo?.video, "A series is not a file; nothing is kept for it.")
        await provider.teardown()
    }

    func testAFileThePanelAddsAgainIsLearnedAfresh() async throws {
        let client = try IPTVClient(credential: credential, directory: root, configuration: IPTVFixture.configuration())
        let listed = try await client.page(library: "movies", kind: .movie, page: .init(limit: 50)).items
        try await client.recordPlayedFacts(Self.played, itemID: "movie:1")
        let kept = try await client.playedFacts(for: listed)
        XCTAssertEqual(Array(kept.keys), ["movie:1"])

        try await client.ensureCatalog("movies", force: true)
        let unchanged = try await client.page(library: "movies", kind: .movie, page: .init(limit: 50)).items
        let stillKept = try await client.playedFacts(for: unchanged)
        XCTAssertEqual(Array(stillKept.keys), ["movie:1"], "An unchanged listing keeps them.")

        listing.movieAdded = "1800000000"
        try await client.ensureCatalog("movies", force: true)
        let replaced = try await client.page(library: "movies", kind: .movie, page: .init(limit: 50)).items
        let afterReplacement = try await client.playedFacts(for: replaced)
        XCTAssertTrue(afterReplacement.isEmpty, "Facts of the replaced file are not shown for the new one.")
    }

    func testOnlyTheMostRecentlyPlayedFilesAreKept() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let catalog = try IPTVCatalog(url: root.appendingPathComponent("catalog.sqlite"), key: Data(repeating: 7, count: 32))
        XCTAssertEqual(IPTVCatalog.maximumPlayedFacts, 8_192)
        for id in ["a", "b", "c", "d"] { try catalog.storePlayedFacts("{}", id: id, revision: "", limit: 3) }
        XCTAssertEqual(Set(try catalog.playedFacts(ids: ["a", "b", "c", "d"]).keys), ["b", "c", "d"])
        try catalog.storePlayedFacts(#"{"x":1}"#, id: "b", revision: "r", limit: 3)
        try catalog.storePlayedFacts("{}", id: "e", revision: "", limit: 3)
        let kept = try catalog.playedFacts(ids: ["a", "b", "c", "d", "e"])
        XCTAssertEqual(Set(kept.keys), ["b", "d", "e"], "Playing b again made it recent; c was the oldest.")
        XCTAssertEqual(kept["b"]?.revision, "r")
        XCTAssertEqual(kept["b"]?.payload, #"{"x":1}"#)
        let many = (0..<1_200).map { "movie:\($0)" } + ["e"]
        XCTAssertEqual(Array(try catalog.playedFacts(ids: many).keys), ["e"], "Lookups are batched under SQLite's limit.")
    }
}
