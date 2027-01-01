import CoreModels
import CoreNetworking
import Foundation
import os
import Synchronization
import XCTest
@testable import ProviderIPTV

/// Listing imports of panels whose naming, categories and artwork differ from the usual ones.
final class IPTVListingRefreshTests: XCTestCase {
    private final class Panel: Sendable {
        struct Listing: Sendable {
            var movies = "[]"
            var categories = "[]"
        }
        let listing = Mutex(Listing())
        func withLock(_ change: (inout Listing) -> Void) { listing.withLock { change(&$0) } }
    }

    private let panel = Panel()
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        IPTVFixture.state.reset()
        IPTVFixture.state.handler = { [panel] request in
            let action = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first { $0.name == "action" }?.value
            let current = panel.listing.withLock { $0 }
            let payload: String
            switch action {
            case nil: payload = #"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["m3u8"]}}"#
            case "get_vod_streams": payload = current.movies
            case "get_vod_categories", "get_series_categories": payload = current.categories
            case "get_series", "get_live_categories", "get_live_streams": payload = "[]"
            case "get_vod_info":
                payload = #"{"info":{"plot":"Stored plot"},"movie_data":{"container_extension":"mkv"}}"#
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

    private func makeClient() throws -> IPTVClient {
        try IPTVClient(
            credential: IPTVCredential(
                mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test")),
                username: "fixture-user", password: "fixture-password"
            ),
            directory: root, configuration: IPTVFixture.configuration()
        )
    }

    private func listing(_ names: [String]) -> String {
        "[" + names.enumerated().map { #"{"stream_id":"\#($0.offset + 1)","name":"\#($0.element)"}"# }
            .joined(separator: ",") + "]"
    }

    private func items(_ client: IPTVClient) async throws -> [String: MediaItem] {
        let page = try await client.page(library: "movies", kind: .movie, page: .init(limit: 200)).items
        return Dictionary(uniqueKeysWithValues: page.map { ($0.id, $0) })
    }

    private func detailRequests() -> Int {
        IPTVFixture.state.requests.filter { $0.url?.query?.contains("action=get_vod_info") == true }.count
    }

    func testOnlyAPrefixManyTitlesShareIsReadAsACode() async throws {
        let service = (1...20).map { "QWX - Invented Film \($0) (2020)" }
        panel.withLock {
            $0.movies = listing([
                "RIVER - PART TWO (2024)", "RIVER - PART ONE (2021)", "ZED - Harbour", "NIGHT-MAN - THE RETURN",
                "FR - Le Fleuve (2020)", "4K-ZED - Sharp (2020)", "NB+ - Extra (2020)",
            ] + service)
        }
        let client = try makeClient()
        for _ in 0..<2 {
            let items = try await items(client)
            XCTAssertEqual(items["movie:1"]?.title, "RIVER - PART TWO")
            XCTAssertEqual(items["movie:1"]?.productionYear, 2024)
            XCTAssertNil(items["movie:1"]?.edition)
            XCTAssertEqual(items["movie:2"]?.title, "RIVER - PART ONE")
            XCTAssertEqual(items["movie:3"]?.title, "ZED - Harbour")
            XCTAssertEqual(items["movie:4"]?.title, "NIGHT-MAN - THE RETURN")
            XCTAssertEqual(items["movie:5"]?.title, "Le Fleuve", "A language code needs no other title.")
            XCTAssertEqual(items["movie:6"]?.title, "Sharp", "A quality code marks the whole prefix.")
            XCTAssertEqual(items["movie:7"]?.title, "Extra")
            XCTAssertEqual(items["movie:8"]?.title, "Invented Film 1")
            XCTAssertEqual(items["movie:8"]?.edition, "QWX")
            try await client.ensureCatalog("movies", force: true)
        }
    }

    func testCountryTellsNamesakesWithoutACodeApart() async throws {
        panel.withLock { $0.movies = listing(["The Depot (US)", "The Depot (GB)", "The Depot"]) }
        let items = try await items(makeClient())
        XCTAssertEqual(items["movie:1"]?.title, "The Depot")
        XCTAssertEqual(items["movie:1"]?.edition, "US")
        XCTAssertEqual(items["movie:2"]?.edition, "GB")
        XCTAssertNil(items["movie:3"]?.edition)
    }

    func testLowGradeCopyInAnotherCategoryStaysWhenNamesCarryNoCode() async throws {
        panel.withLock {
            $0.categories = #"[{"category_id":"1","category_name":"English"},{"category_id":"2","category_name":"French"}]"#
            $0.movies = """
            [{"stream_id":"1","name":"Film (2020)","tmdb":"7","category_id":"1","container_extension":"mkv"},
             {"stream_id":"2","name":"Film (2020)","tmdb":"7","category_id":"2","container_extension":"avi"},
             {"stream_id":"3","name":"Film (2020)","tmdb":"7","category_id":"1","container_extension":"avi"},
             {"stream_id":"4","name":"Film (2020) (US)","tmdb":"7","category_id":"2","container_extension":"avi"}]
            """
        }
        let items = try await items(makeClient())
        XCTAssertEqual(Set(items.keys), ["movie:1", "movie:2", "movie:4"])
    }

    func testStoredDetailsFollowANewPosterAndCategoryWithoutAnotherRequest() async throws {
        func movie(poster: String, category: String) -> String {
            #"[{"stream_id":"1","name":"Film (2020)","added":"5","stream_icon":"\#(poster)","category_id":"\#(category)"}]"#
        }
        panel.withLock {
            $0.categories = #"[{"category_id":"1","category_name":"New"},{"category_id":"2","category_name":"Classics"}]"#
            $0.movies = movie(poster: "https://art.fixture.invalid/old.png", category: "1")
        }
        let client = try makeClient()
        _ = try await items(client)
        _ = try await client.record("movie:1", details: true)
        XCTAssertEqual(detailRequests(), 1)

        panel.withLock { $0.movies = movie(poster: "https://art.fixture.invalid/new.png", category: "2") }
        try await client.ensureCatalog("movies", force: true)
        for _ in 0..<2 {
            let updated = try await client.record("movie:1", details: true).item
            XCTAssertEqual(updated.posterURL?.lastPathComponent, "new.png")
            XCTAssertEqual(updated.tags, ["Classics"])
            XCTAssertEqual(updated.overview, "Stored plot")
            XCTAssertEqual(detailRequests(), 1, "The details did not change, so they are not fetched again.")
            try await client.ensureCatalog("movies", force: true)
        }
    }

    func testTitleMatchingSearchesALimitedNumberPerPassAndContinues() async throws {
        final class Matcher: CatalogTitleMatching {
            let asked = Mutex<[String]>([])
            func match(_ query: CatalogTitleQuery) async -> CatalogTitleMatch {
                asked.withLock { $0.append(query.title) }
                return .notFound
            }
        }
        panel.withLock { $0.movies = listing((1...1_050).map { "Invented Film \($0) (2020)" }) }
        let client = try makeClient()
        let matcher = Matcher()
        try await client.matchTitles(matcher)
        XCTAssertEqual(matcher.asked.withLock { $0.count }, 1_000)
        try await client.matchTitles(matcher)
        XCTAssertEqual(matcher.asked.withLock { $0.count }, 1_050)
        XCTAssertEqual(matcher.asked.withLock { Set($0).count }, 1_050)
    }

    func testAChannelKeepsItsIDWhenAnotherOneWithTheSameNameAppears() throws {
        let catalog = try IPTVCatalog(url: root.appendingPathComponent("fixture.sqlite"), key: Data(repeating: 7, count: 32))
        func rows(_ paths: [String]) throws -> [IPTVRecord] {
            var parser = M3UPlaylistParser().makeCatalogStream()
            try parser.append(Data(("#EXTM3U\n" + paths.map {
                "#EXTINF:-1 group-title=\"News\",Aurora News\nhttps://tv.fixture.invalid/\($0)/index.m3u8\n"
            }.joined()).utf8))
            _ = try parser.finish()
            return parser.takeCatalogEntries().flatMap(IPTVMapping.playlistEntry)
        }
        func imported(_ paths: [String]) throws -> [String: String] {
            try catalog.beginImport()
            defer { catalog.discardImport() }
            var collisions = Set<String>()
            for row in try rows(paths) { try catalog.insertPlaylistLive(row, secrets: [], collidedIDs: &collisions) }
            try catalog.commitImport(library: nil, scope: "playlist")
            return Dictionary(uniqueKeysWithValues: try catalog.records(where: "live = 1", values: []).map {
                ($0.streamURL!.pathComponents[1], $0.item.id)
            })
        }
        let saved = try XCTUnwrap(imported(["north"])["north"])
        for order in [["south", "north", "east"], ["north", "east", "south"], ["east", "south", "north"]] {
            let ids = try imported(order)
            XCTAssertEqual(ids["north"], saved, "A favourite keeps pointing at the channel it was made for.")
            XCTAssertEqual(Set(ids.values).count, 3)
        }
    }

    func testFilmSeekRenewsARedirectWhoseServerNoLongerAnswers() async throws {
        let media = Data(repeating: 7, count: 4_096)
        let servers = try (0..<2).map { _ in
            try IPTVTestHTTPServer { _ in .init(data: media, headers: ["Content-Type": "video/x-matroska"]) }
        }
        let first = try await servers[0].start()
        let second = try await servers[1].start()
        addTeardownBlock { for server in servers { await server.stop() } }
        let opens = OSAllocatedUnfairLock(initialState: 0)
        let panel = try IPTVTestHTTPServer { _ in
            let open = opens.withLock { $0 += 1; return $0 }
            return .init(status: 302, headers: [
                "Location": (open == 1 ? first : second).appendingPathComponent("10.mkv").absoluteString
            ])
        }
        let origin = try await panel.start().appendingPathComponent("movie/10.mkv")
        addTeardownBlock { await panel.stop() }
        let proxy = try IPTVPlaybackProxy(origin: origin, headers: [:], content: .onDemand)
        addTeardownBlock { await proxy.stop() }
        let url = try await proxy.start()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        func status(_ range: String) async throws -> Int? {
            var request = URLRequest(url: url)
            request.setValue(range, forHTTPHeaderField: "Range")
            return (try await session.data(for: request).1 as? HTTPURLResponse)?.statusCode
        }
        let start = try await status("bytes=0-")
        XCTAssertEqual(start, 200)
        await servers[0].stop()
        let seek = try await status("bytes=1024-")
        XCTAssertEqual(seek, 200)
        XCTAssertEqual(opens.withLock { $0 }, 2)
    }
}
