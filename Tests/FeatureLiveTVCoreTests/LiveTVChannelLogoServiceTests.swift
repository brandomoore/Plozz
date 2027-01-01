import CoreModels
import Foundation
import MetadataKit
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVChannelLogoServiceTests: XCTestCase {
    /// Gzip of 13 TMDB networks including CBC, CTV, Global TV and Global News.
    private static let networkExport = Data(base64Encoded: "H4sIAAAAAAAC/6tWykxRslIwMtZRUMpLzE0FspWcnZwVQlJzUssyizPz85RquaohigwNDZBVhYQhpCyNLExwyRkZGKIajiRlamKBS87EwBiniZYGljjlDJFNdM/JT0rMUUBWYGaOZq6CX2p5sYJzRmJeXmoOQp2FhbEJpkkgtUiWISlwRHa8GZKEH4qPTcyM0OUAHmQrsIQBAAA=")!
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveTVChannelLogoServiceTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        var requests: [String] { lock.withLock { paths } }
        func record(_ path: String) { lock.withLock { paths.append(path) } }
    }

    private final class AccessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: TMDbAccess
        init(_ value: TMDbAccess) { self.value = value }
        var current: TMDbAccess { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
    }

    private final class Published: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [LiveTVChannelLogoKey: URL] = [:]
        var urls: [LiveTVChannelLogoKey: URL] { lock.withLock { all } }
        func add(_ urls: [LiveTVChannelLogoKey: URL]) { lock.withLock { all.merge(urls) { $1 } } }
    }

    static let wikidataAnswer = Data(#"""
    {"results":{"bindings":[
      {"item":{"value":"http://www.wikidata.org/entity/Q5"},"itemLabel":{"value":"Citytv"},
       "logoFile":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Citytv%20logo.svg"},"alts":{"value":""}}
    ]}}
    """#.utf8)

    private func makeService(
        access: AccessBox, counter: Counter, failTMDB: Bool = false,
        wikidataStatus: Int = 500, wikidataBody: Data = Data()
    ) -> LiveTVChannelLogoService {
        let store = LiveTVChannelLogoStore(fileURL: directory.appendingPathComponent("logos.json"))
        let networks = TMDbNetworkDirectory(
            fileURL: directory.appendingPathComponent("networks.json"),
            fetch: { _ in
                counter.record("directory")
                return Self.networkExport
            },
            now: { Date(timeIntervalSince1970: 1_794_050_400) }
        )
        let http = MetadataDiscoveryHTTPClient(send: { request in
            let url = request.url!
            counter.record(url.path)
            if failTMDB { throw URLError(.notConnectedToInternet) }
            let body: String
            switch url.path {
            case "/3/network/110": body = #"{"id":110,"name":"CTV","origin_country":"CA"}"#
            case "/3/network/110/images": body = #"{"id":110,"logos":[{"file_path":"/ctv.png","width":1000,"height":500,"file_type":".png","vote_average":1}]}"#
            case "/3/network/9284": body = #"{"id":9284,"name":"CTV","origin_country":""}"#
            case "/3/network/9284/images": body = #"{"id":9284,"logos":[{"file_path":"/other.png","width":10,"height":5,"file_type":".png","vote_average":1}]}"#
            case "/3/network/403": body = #"{"id":403,"name":"CTV","origin_country":"TW"}"#
            case "/3/network/403/images": body = #"{"id":403,"logos":[]}"#
            case "/3/network/2909": body = #"{"id":2909,"name":"CTV","origin_country":"BY"}"#
            case "/3/network/2909/images": body = #"{"id":2909,"logos":[]}"#
            default: body = "{}"
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        })
        return LiveTVChannelLogoService(
            store: store, directory: networks,
            wikidata: WikidataLogoDirectory(
                fileURL: directory.appendingPathComponent("wikidata.json"),
                fetch: { request in
                    counter.record("wikidata")
                    return (wikidataBody, wikidataStatus)
                },
                now: { Date(timeIntervalSince1970: 1_794_050_400) }, sleep: { _ in }
            ),
            accessProvider: { access.current }, http: http
        )
    }

    private func channel(
        id: String = "ch-1", name: String = "CA EN: CTV CALGARY", source: LiveTVSource = .iptv,
        logoURL: URL? = URL(string: "https://provider.example/ctv.png")
    ) -> LiveTVChannel {
        .init(
            id: id, number: 1, name: name, category: "News", symbol: "tv", accent: 0, source: source,
            tagline: "", logoURL: logoURL, playlistSourceID: "playlist-1", groups: ["CA|Local"]
        )
    }

    private func resolve(_ service: LiveTVChannelLogoService, _ channels: [LiveTVChannel]) async -> [LiveTVChannelLogoKey: URL] {
        let published = Published()
        await service.resolve(channels.map(LiveTVLogoRequest.init(channel:))) { published.add($0) }
        return published.urls
    }

    private final class Batches: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [[LiveTVChannelLogoKey: URL]] = []
        var list: [[LiveTVChannelLogoKey: URL]] { lock.withLock { all } }
        func add(_ urls: [LiveTVChannelLogoKey: URL]) { lock.withLock { all.append(urls) } }
    }

    func testVisibleChannelsAreResolvedInTheFirstBatchOfALargeCatalog() async throws {
        let counter = Counter()
        let service = makeService(access: AccessBox(.directToken("token")), counter: counter)
        let visible = (0..<20).map { channel(id: "visible-\($0)", name: "CA EN: CTV CALGARY") }
        let rest = (0..<20_000).map { channel(id: "rest-\($0)", name: "ZZ\($0) UNKNOWN") }
        let ordered = LiveTVModel.logoPriorityOrder(
            channels: rest + visible, visible: visible, favoriteIDs: ["rest-5"]
        )
        XCTAssertEqual(ordered.prefix(20).map(\.id), visible.map(\.id))
        XCTAssertEqual(ordered[20].id, "rest-5")
        XCTAssertEqual(ordered.count, 20_020)

        let batches = Batches()
        let task = Task { await service.resolve(ordered.prefix(300).map(LiveTVLogoRequest.init(channel:))) { batches.add($0) } }
        await task.value
        let first = try XCTUnwrap(batches.list.first)
        XCTAssertEqual(Set(first.keys), Set(visible.map(LiveTVChannelLogoKey.init(channel:))), "the first batch holds the visible rows")
    }

    func testEmptyLineupDoesNotInventArtworkOrFetchMetadata() async {
        let counter = Counter()
        let service = makeService(access: AccessBox(.userToken("t")), counter: counter)
        let results = await resolve(service, [])
        XCTAssertTrue(results.isEmpty)
        XCTAssertTrue(counter.requests.isEmpty)
    }

    func testEquivalentRowsPublishOnlyToInputKeysAndNeverShareAnOverride() async throws {
        let counter = Counter()
        let service = makeService(access: AccessBox(.userToken("t")), counter: counter)
        let rows = (0..<3).map { index in
            LiveTVChannel(id: "shared-number", number: 1,
                                   name: index == 0 ? "CA EN: CTV CALGARY" : "CA EN: CTV CALGARY HD",
                                   category: "Live TV", symbol: "tv", accent: 0, source: .iptv, tagline: "",
                                   playlistSourceID: "fixture-\(index)")
        }
        let keys = rows.map(LiveTVChannelLogoKey.init(channel:))
        let mine = try XCTUnwrap(URL(string: "https://fixture.invalid/mine.png"))
        service.store.setOverride(.url(mine), for: keys[0])
        let results = await resolve(service, rows)
        XCTAssertEqual(Set(results.keys), Set(keys))
        XCTAssertEqual(results[keys[0]], mine)
        XCTAssertEqual(results[keys[1]]?.lastPathComponent, "ctv.png")
        XCTAssertEqual(results[keys[1]], results[keys[2]])
        XCTAssertNil(service.store.match(for: LiveTVChannelLogoIdentity(channel: rows[0])))
        XCTAssertFalse(service.store.hasOverride(keys[1]))
        XCTAssertEqual(counter.requests.filter { $0 == "/3/network/110/images" }.count, 1)
        let onlySecond = await resolve(service, [rows[1]])
        XCTAssertEqual(Set(onlySecond.keys), [keys[1]])
        let empty = await resolve(service, [])
        XCTAssertTrue(empty.isEmpty)
    }

    func testRenamedRowCannotDisplayItsPreviousMatchOrChangeItsPeer() async throws {
        let service = makeService(access: AccessBox(.userToken("t")), counter: Counter())
        let original = channel(), peer = channel(id: "peer")
        let results = await resolve(service, [original, peer])
        let logo = try XCTUnwrap(results[LiveTVChannelLogoKey(channel: original)])
        let renamed = channel(name: "CA EN: Fixture Valley")
        XCTAssertNotEqual(service.displayedLogoURL(for: renamed), logo)
        XCTAssertEqual(service.displayedLogoURL(for: peer), logo)
        let requests = [renamed, peer].map(LiveTVLogoRequest.init(channel:))
        XCTAssertEqual(service.pendingRequests(requests), [requests[0]])
        let mine = try XCTUnwrap(URL(string: "https://fixture.invalid/my.png"))
        service.store.setOverride(.url(mine), for: requests[0].key)
        XCTAssertEqual(service.displayedLogoURL(for: renamed), mine)
        XCTAssertEqual(service.displayedLogoURL(for: peer), logo)
    }

    func testCrossBatchReuseKeepsEveryProviderKeyAndRespectsDisabledAccess() async throws {
        let counter = Counter(), access = AccessBox(.userToken("t"))
        let service = makeService(access: access, counter: counter)
        let rows = (0..<(2 * LiveTVChannelLogoService.batchSize + 1)).map { index in
            LiveTVChannel(id: "same-id", number: 1, name: "CA EN: CTV CALGARY",
                                   category: "Live TV", symbol: "tv", accent: 0, source: .iptv, tagline: "",
                                   playlistSourceID: "fixture-\(index)")
        }
        let requests = rows.map(LiveTVLogoRequest.init(channel:))
        XCTAssertNotNil(requests[0].artworkIdentity)
        let results = await resolve(service, rows)
        XCTAssertEqual(results.count, rows.count)
        XCTAssertEqual(Set(results.keys), Set(requests.map(\.key)))
        XCTAssertEqual(Set(results.values.map(\.lastPathComponent)), ["ctv.png"])
        XCTAssertTrue(service.pendingRequests(requests).isEmpty)
        XCTAssertEqual(counter.requests.filter { $0 == "/3/network/110/images" }.count, 1)
        access.current = .disabled
        let disabled = await resolve(service, Array(rows.suffix(2)))
        XCTAssertFalse(disabled.values.contains { $0.lastPathComponent == "ctv.png" })
        XCTAssertFalse(service.displayedLogoURL(for: rows[0])?.lastPathComponent == "ctv.png")
    }

    func testWikidataSurvivesBatchBoundariesButNotARowRename() async throws {
        let counter = Counter()
        let service = makeService(access: AccessBox(.disabled), counter: counter,
                                  wikidataStatus: 200, wikidataBody: Self.wikidataAnswer)
        let rows = (0...LiveTVChannelLogoService.batchSize).map { channel(id: "row-\($0)", name: "CA EN: Citytv") }
        let result = await resolve(service, rows)
        XCTAssertEqual(Set(result.keys), Set(rows.map(LiveTVChannelLogoKey.init(channel:))))
        let logo = try XCTUnwrap(result.values.first)
        XCTAssertTrue(result.values.allSatisfy { $0 == logo })
        XCTAssertFalse(counter.requests.contains("directory"))
        let renamed = channel(id: rows[0].id, name: "CA EN: Fixture Valley")
        for enabled in [true, false] {
            XCTAssertNotEqual(service.displayedLogoURL(for: renamed, tmdbEnabled: enabled), logo)
            XCTAssertEqual(service.displayedLogoURL(for: rows[1], tmdbEnabled: enabled), logo)
        }
    }

    func testTMDBMatchWinsOverTheProviderLogoAndIsStored() async throws {
        let counter = Counter()
        let service = makeService(access: AccessBox(.userToken("t")), counter: counter)
        let item = channel()
        let urls = await resolve(service, [item])
        XCTAssertEqual(urls[LiveTVChannelLogoKey(channel: item)]?.absoluteString, "https://image.tmdb.org/t/p/original/ctv.png")
        XCTAssertEqual(service.displayedLogoURL(for: item)?.absoluteString, "https://image.tmdb.org/t/p/original/ctv.png")
    }

    func testMatchesAreRequestedOnceAndSurviveRelaunch() async throws {
        let counter = Counter()
        let access = AccessBox(.userToken("t"))
        let first = makeService(access: access, counter: counter)
        let item = channel()
        _ = await resolve(first, [item])
        let requestsAfterFirst = counter.requests.count
        first.store.flush()
        let second = makeService(access: access, counter: counter)
        let urls = await resolve(second, [item])
        XCTAssertEqual(counter.requests.count, requestsAfterFirst, "no repeat TMDB or directory requests")
        XCTAssertNotNil(urls[LiveTVChannelLogoKey(channel: item)])
    }

    func testUserOverrideBeatsTMDBAndTheProviderAndResetRestoresAutomatic() async throws {
        let service = makeService(access: AccessBox(.userToken("t")), counter: Counter())
        let item = channel()
        _ = await resolve(service, [item])
        let chosen = try XCTUnwrap(service.chooseURL("https://example.com/mine.png", for: LiveTVChannelLogoKey(channel: item)))
        XCTAssertEqual(service.displayedLogoURL(for: item), chosen)
        let restored = service.resetOverride(for: LiveTVChannelLogoIdentity(channel: item))
        XCTAssertEqual(restored?.absoluteString, "https://image.tmdb.org/t/p/original/ctv.png")
    }

    func testDisabledAccessMakesNoRequestsAndIgnoresStoredMatches() async throws {
        let counter = Counter()
        let access = AccessBox(.userToken("t"))
        let service = makeService(access: access, counter: counter)
        let item = channel()
        _ = await resolve(service, [item])
        let requests = counter.requests.filter { $0 != "wikidata" }.count
        access.current = .disabled
        let urls = await resolve(service, [item])
        XCTAssertTrue(urls.isEmpty)
        XCTAssertEqual(counter.requests.filter { $0 != "wikidata" }.count, requests, "no TMDB request once access is off")
        XCTAssertNil(service.displayedLogoURL(for: item), "the provider logo is never the fallback; the name is drawn")
    }

    func testOverrideStillAppliesWithoutTMDBAccess() async throws {
        let service = makeService(access: AccessBox(.disabled), counter: Counter())
        let item = channel()
        let chosen = try XCTUnwrap(service.chooseURL("https://example.com/mine.png", for: LiveTVChannelLogoKey(channel: item)))
        let urls = await resolve(service, [item])
        XCTAssertEqual(urls[LiveTVChannelLogoKey(channel: item)], chosen)
    }

    func testTMDBFailureStoresNothingSoTheChannelIsRetried() async throws {
        let counter = Counter()
        let access = AccessBox(.userToken("t"))
        let failing = makeService(access: access, counter: counter, failTMDB: true)
        let item = channel()
        let urls = await resolve(failing, [item])
        XCTAssertTrue(urls.isEmpty)
        XCTAssertNil(failing.store.match(for: LiveTVChannelLogoIdentity(channel: item)))
        let working = makeService(access: access, counter: Counter())
        let retried = await resolve(working, [item])
        XCTAssertNotNil(retried[LiveTVChannelLogoKey(channel: item)])
    }

    func testProviderChannelsOtherThanIPTVAreNotMatchedAutomatically() async {
        let counter = Counter()
        let service = makeService(access: AccessBox(.userToken("t")), counter: counter)
        let urls = await resolve(service, [channel(source: .jellyfin)])
        XCTAssertTrue(urls.isEmpty)
        XCTAssertFalse(counter.requests.contains { $0.hasPrefix("/3/network") })
    }

    func testChoosingAnInvalidURLChangesNothing() {
        let service = makeService(access: AccessBox(.disabled), counter: Counter())
        let item = channel()
        XCTAssertNil(service.chooseURL("file:///etc/passwd", for: LiveTVChannelLogoKey(channel: item)))
        XCTAssertFalse(service.store.hasOverride(LiveTVChannelLogoKey(channel: item)))
    }

    func testSearchNeedsNoKey() async {
        let service = makeService(access: AccessBox(.disabled), counter: Counter())
        let results = await service.searchNetworks("global")
        XCTAssertEqual(Set(results.map(\.entry.name)), ["Global TV", "Global News"])
    }

    func testWikidataLogoIsUsedWithoutAnyTMDBKey() async throws {
        let counter = Counter()
        let service = makeService(access: AccessBox(.disabled), counter: counter, wikidataStatus: 200, wikidataBody: Self.wikidataAnswer)
        let item = channel(name: "CA EN: CITYTV TORONTO")
        let urls = await resolve(service, [item])
        XCTAssertEqual(
            urls[LiveTVChannelLogoKey(channel: item)]?.absoluteString,
            "https://commons.wikimedia.org/wiki/Special:FilePath/Citytv%20logo.svg?width=704"
        )
        XCTAssertFalse(counter.requests.contains { $0.hasPrefix("/3/") }, "no TMDB request without a key")
    }

    func testTMDBMatchTakesPrecedenceOverWikidata() async throws {
        let service = makeService(access: AccessBox(.userToken("t")), counter: Counter(), wikidataStatus: 200, wikidataBody: Self.wikidataAnswer)
        let item = channel()
        let urls = await resolve(service, [item])
        XCTAssertEqual(urls[LiveTVChannelLogoKey(channel: item)]?.absoluteString, "https://image.tmdb.org/t/p/original/ctv.png")
    }

    func testWikidataFailureStoresNothingAndDrawsTheName() async throws {
        let service = makeService(access: AccessBox(.disabled), counter: Counter())
        let item = channel(name: "CA EN: CITYTV TORONTO")
        let urls = await resolve(service, [item])
        XCTAssertTrue(urls.isEmpty)
        XCTAssertNil(service.displayedLogoURL(for: item))
    }

    func testAFailedWikidataQuestionIsAskedOnceInAPassOverManyChannels() async throws {
        let counter = Counter()
        let service = makeService(access: AccessBox(.disabled), counter: counter)
        _ = await resolve(service, [channel(name: "CA EN: CITYTV TORONTO")])
        let once = counter.requests.count
        XCTAssertGreaterThan(once, 0)
        let rows = (0...(2 * LiveTVChannelLogoService.batchSize)).map { channel(id: "row-\($0)", name: "CA EN: CITYTV TORONTO") }
        _ = await resolve(service, rows)
        XCTAssertEqual(counter.requests.count, 2 * once, "the next pass asks again, but once and not per batch")
    }

    static let leagueAnswer = Data(#"""
    {"results":{"bindings":[
      {"item":{"value":"http://www.wikidata.org/entity/Q1215892"},"itemLabel":{"value":"National Hockey League"},
       "logoFile":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/NHL%20shield.svg"},"alts":{"value":""}}
    ]}}
    """#.utf8)

    func testLeagueTaggedEventChannelGetsTheWikidataLeagueBadgeWithoutAKey() async throws {
        let service = makeService(access: AccessBox(.disabled), counter: Counter(), wikidataStatus: 200, wikidataBody: Self.leagueAnswer)
        let event = channel(id: "ev", name: "(Apple) (NHL) 004 |  Toronto vs. Boston  (2026-11-19 21:25:00)")
        let urls = await resolve(service, [event])
        XCTAssertEqual(
            urls[LiveTVChannelLogoKey(channel: event)]?.absoluteString,
            "https://commons.wikimedia.org/wiki/Special:FilePath/NHL%20shield.svg?width=704"
        )
    }

    func testEventChannelKeepsItsGlyphWhenTheLeagueLookupFails() async throws {
        let service = makeService(access: AccessBox(.disabled), counter: Counter())
        let event = channel(id: "ev", name: "(Apple) (NHL) 004 |  Toronto vs. Boston  (2026-11-19 21:25:00)")
        let urls = await resolve(service, [event])
        XCTAssertTrue(urls.isEmpty)
        XCTAssertNil(service.store.wikidataMatch(for: LiveTVChannelLogoIdentity(channel: event)), "a failure stores nothing")
    }

    func testUserOverrideBeatsTheLeagueBadge() async throws {
        let service = makeService(access: AccessBox(.disabled), counter: Counter(), wikidataStatus: 200, wikidataBody: Self.leagueAnswer)
        let event = channel(id: "ev", name: "(Apple) (NHL) 004 |  Toronto vs. Boston  (2026-11-19 21:25:00)")
        let mine = URL(string: "https://example.com/mine.png")!
        service.store.setOverride(.url(mine), for: LiveTVChannelLogoKey(channel: event))
        _ = await resolve(service, [event])
        XCTAssertEqual(service.displayedLogoURL(for: event), mine)
    }

    func testBelarusianCTVDoesNotMatchACanadianChannel() async throws {
        let body = Data(#"""
        {"results":{"bindings":[
          {"item":{"value":"http://www.wikidata.org/entity/Q3918845"},"itemLabel":{"value":"CTV"},
           "logoFile":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Belarus%20CTV.svg"},"alts":{"value":""}}
        ]}}
        """#.utf8)
        // A US-tagged channel must not use the Canadian list, and a country with no list is never matched.
        let service = makeService(access: AccessBox(.disabled), counter: Counter(), wikidataStatus: 200, wikidataBody: body)
        let other = LiveTVChannel(
            id: "by", number: 2, name: "BY: CTV", category: "News", symbol: "tv", accent: 0, source: .iptv,
            tagline: "", logoURL: nil, playlistSourceID: "playlist-1", groups: ["BY|News"]
        )
        let urls = await resolve(service, [other])
        XCTAssertTrue(urls.isEmpty)
    }

    func testCanonicalNameKeyMatchesRawStoreAndSplitLookupAcrossDivergenceClasses() throws {
        let cases: [(name: String, groups: [String], expectedKey: String, diverges: Bool)] = [
            ("CA EN: NORTHWIND 2 HARBOR HD(R)", ["CA| ENGLISH"], "northwind2harbor", true),
            ("US: APEX (KXYZ) RIVERTON, MN (D) ᴿᴬᵂ", ["US| LOCAL"], "apexkxyzrivertonmn", true),
            ("TV: A3 RIVERTON 04 WXYZ APEX RIVERTON ᶜᶦᵗʸ ᴿᴬᵂ", ["US| TV"], "a3riverton04wxyzapexrivertoncity", false),
            ("VIP: HORIZON SPORTS 1 ⁴ᵏ & ³⁸⁴⁰ᴾ", ["US| VIP SPORTS"], "horizonsports1", true),
            ("NBA: RIVERTON KINGS (RVK) SD", ["US| NBA"], "rivertonkingsrvk", true),
            ("AR: OAKTOWN: SOLTV 14 KZZZ-CD ᴿᴬᵂ", ["US| LOCAL"], "oaktownsoltv14kzzzcd", true),
            ("US: BEACON 10 HD [MOBILE]", ["US| LOCAL"], "beacon10", true)
        ]
        let service = makeService(access: AccessBox(.userToken("t")), counter: Counter())
        for (index, item) in cases.enumerated() {
            let id = "div-\(index)"
            let raw = LiveTVChannel(
                id: id, number: index + 1, name: item.name, category: "Live TV", symbol: "tv", accent: 0,
                source: .iptv, tagline: "", logoURL: nil, playlistSourceID: "playlist-1", groups: item.groups
            )
            let splitName = IPTVChannelName.split(item.name, groups: item.groups).name
            let split = LiveTVChannel(
                id: id, number: index + 1, name: splitName, category: "Live TV", symbol: "tv", accent: 0,
                source: .iptv, tagline: "", logoURL: nil, playlistSourceID: "playlist-1", groups: item.groups
            )
            let splitTwiceName = IPTVChannelName.split(splitName, groups: item.groups).name
            let splitTwice = LiveTVChannel(
                id: id, number: index + 1, name: splitTwiceName, category: "Live TV", symbol: "tv", accent: 0,
                source: .iptv, tagline: "", logoURL: nil, playlistSourceID: "playlist-1", groups: item.groups
            )
            let rawKey = LiveTVChannelLogoIdentity.nameKey(for: raw)
            XCTAssertEqual(rawKey, item.expectedKey, item.name)
            if item.diverges {
                XCTAssertNotEqual(LiveTVChannelLogoIdentity.legacyNameKey(for: raw), rawKey, "fixture should diverge from pre-v5 key: \(item.name)")
            }
            XCTAssertEqual(rawKey, LiveTVChannelLogoIdentity.nameKey(for: split), "raw vs split mismatch: \(item.name)")
            XCTAssertEqual(rawKey, LiveTVChannelLogoIdentity.nameKey(for: splitTwice), "split vs splitTwice mismatch: \(item.name)")
            XCTAssertEqual(LiveTVLogoRequest(channel: raw).query.name, item.name, "query must retain raw name for matching")

            service.store.recordMatches([LiveTVChannelLogoIdentity(channel: raw): .network(id: 110, filePath: "/ctv.png")])
            XCTAssertEqual(
                service.displayedLogoURL(for: split, tmdbEnabled: true)?.absoluteString,
                "https://image.tmdb.org/t/p/original/ctv.png",
                "split display row must hit match stored under raw row for \(item.name)"
            )
            XCTAssertTrue(
                service.pendingRequests([LiveTVLogoRequest(channel: raw), LiveTVLogoRequest(channel: split)]).isEmpty,
                "neither raw nor split row should be re-requested for \(item.name)"
            )
            let renamed = LiveTVChannel(
                id: id, number: index + 1, name: "CA EN: WESTBANK TV", category: "Live TV", symbol: "tv", accent: 0,
                source: .iptv, tagline: "", logoURL: nil, playlistSourceID: "playlist-1", groups: item.groups
            )
            XCTAssertNil(service.displayedLogoURL(for: renamed, tmdbEnabled: true), "renamed row must not reuse previous logo")
        }

        // Double-prefixed and group-matching nested prefixes remain idempotent.
        for (name, groups) in [
            ("CA: US: NORTHWIND HD", ["CA| TEST"]),
            ("AR: OAKTOWN: SOLTV 14 KZZZ-CD ᴿᴬᵂ", ["US| OAKTOWN"]),
            ("AR: CL: NORTHWIND HD", ["US| LOCAL"])
        ] {
            let raw = LiveTVChannel(
                id: "idem", number: 1, name: name, category: "Live TV", symbol: "tv", accent: 0,
                source: .iptv, tagline: "", logoURL: nil, playlistSourceID: "playlist-1", groups: groups
            )
            let once = IPTVChannelName.split(name, groups: groups).name
            let twice = IPTVChannelName.split(once, groups: groups).name
            let split1 = LiveTVChannel(
                id: "idem", number: 1, name: once, category: "Live TV", symbol: "tv", accent: 0,
                source: .iptv, tagline: "", logoURL: nil, playlistSourceID: "playlist-1", groups: groups
            )
            let split2 = LiveTVChannel(
                id: "idem", number: 1, name: twice, category: "Live TV", symbol: "tv", accent: 0,
                source: .iptv, tagline: "", logoURL: nil, playlistSourceID: "playlist-1", groups: groups
            )
            XCTAssertEqual(LiveTVChannelLogoIdentity.nameKey(for: raw), LiveTVChannelLogoIdentity.nameKey(for: split1), name)
            XCTAssertEqual(LiveTVChannelLogoIdentity.nameKey(for: split1), LiveTVChannelLogoIdentity.nameKey(for: split2), name)
        }
    }

    func testDomesticWikidataBeatsForeignExactTMDbWhileInternationalFeedFallsBack() async throws {
        let foreignExport = Data(base64Encoded: "H4sIAAAAAAAC/6tWykxRsrI0NDDUUcpLzE1VslJySk1Mzs9T8EstL1aq5aqGKTBCKMgvSk3MUTAyAUoDAGRbRdVAAAAA")!
        let wikidataBody = Data(#"""
        {"results":{"bindings":[
          {"item":{"value":"http://www.wikidata.org/entity/Q999001"},"itemLabel":{"value":"Beacon News"},
           "logoFile":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/Beacon%20News%20US.svg"},"alts":{"value":""}}
        ]}}
        """#.utf8)
        let store = LiveTVChannelLogoStore(fileURL: directory.appendingPathComponent("foreign-order.json"))
        let networks = TMDbNetworkDirectory(
            fileURL: directory.appendingPathComponent("foreign-networks.json"),
            fetch: { _ in foreignExport },
            now: { Date(timeIntervalSince1970: 1_794_050_400) }
        )
        let http = MetadataDiscoveryHTTPClient(send: { request in
            let url = request.url!
            let body: String
            switch url.path {
            case "/3/network/9101": body = #"{"id":9101,"name":"Beacon News","origin_country":"AU"}"#
            case "/3/network/9101/images": body = #"{"id":9101,"logos":[{"file_path":"/beacon-au.png","width":1000,"height":500,"file_type":".png","vote_average":1}]}"#
            case "/3/network/9102": body = #"{"id":9102,"name":"Boreal 24","origin_country":"FR"}"#
            case "/3/network/9102/images": body = #"{"id":9102,"logos":[{"file_path":"/boreal-fr.png","width":1000,"height":500,"file_type":".png","vote_average":1}]}"#
            default: body = "{}"
            }
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        let service = LiveTVChannelLogoService(
            store: store, directory: networks,
            wikidata: WikidataLogoDirectory(
                fileURL: directory.appendingPathComponent("foreign-wd.json"),
                fetch: { _ in (wikidataBody, 200) },
                now: { Date(timeIntervalSince1970: 1_794_050_400) }, sleep: { _ in }
            ),
            accessProvider: { .directToken("offline") }, http: http
        )
        let beacon = LiveTVChannel(
            id: "beacon", number: 1, name: "US: BEACON NEWS", category: "US| NEWS", symbol: "tv", accent: 0,
            source: .iptv, tagline: "", playlistSourceID: "playlist-1", groups: ["US| NEWS"]
        )
        let boreal = LiveTVChannel(
            id: "boreal", number: 2, name: "US: BOREAL 24", category: "US| WORLD", symbol: "tv", accent: 0,
            source: .iptv, tagline: "", playlistSourceID: "playlist-1", groups: ["US| WORLD"]
        )
        let urls = await resolve(service, [beacon, boreal])
        XCTAssertEqual(
            urls[LiveTVChannelLogoKey(channel: beacon)]?.absoluteString,
            "https://commons.wikimedia.org/wiki/Special:FilePath/Beacon%20News%20US.svg?width=704",
            "domestic Wikidata must beat a foreign-origin exact TMDB match"
        )
        XCTAssertEqual(
            service.displayedLogoURL(for: beacon, tmdbEnabled: true)?.absoluteString,
            "https://commons.wikimedia.org/wiki/Special:FilePath/Beacon%20News%20US.svg?width=704"
        )
        if case .none? = service.store.match(for: LiveTVChannelLogoIdentity(channel: beacon)) {
            // Expected: deferred foreign TMDB committed as .none once domestic Wikidata matched.
        } else {
            XCTFail("expected TMDB match for beacon to be .none when domestic Wikidata won")
        }
        XCTAssertEqual(
            urls[LiveTVChannelLogoKey(channel: boreal)]?.absoluteString,
            "https://image.tmdb.org/t/p/original/boreal-fr.png",
            "genuine international feed with no domestic TMDB or Wikidata match still resolves via foreign exact TMDB"
        )
    }

    func testLeaguePackagePrefixAndTeamPPVChannelsDoNotMatchBareLeagueBadge() async throws {
        let leaguesBody = Data(#"""
        {"results":{"bindings":[
          {"item":{"value":"http://www.wikidata.org/entity/Q155223"},"itemLabel":{"value":"NBA"},
           "logoFile":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/NBA%20logo.svg"},"alts":{"value":""}},
          {"item":{"value":"http://www.wikidata.org/entity/Q1215884"},"itemLabel":{"value":"NFL"},
           "logoFile":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/NFL%20logo.svg"},"alts":{"value":""}},
          {"item":{"value":"http://www.wikidata.org/entity/Q1163715"},"itemLabel":{"value":"MLB"},
           "logoFile":{"value":"http://commons.wikimedia.org/wiki/Special:FilePath/MLB%20logo.svg"},"alts":{"value":""}}
        ]}}
        """#.utf8)
        let teamIcon = try XCTUnwrap(URL(string: "https://guide.example/rvk.png"))
        let tvIcon = try XCTUnwrap(URL(string: "https://guide.example/nbatv.png"))
        let store = LiveTVChannelLogoStore(fileURL: directory.appendingPathComponent("league-guard.json"))
        let service = LiveTVChannelLogoService(
            store: store,
            directory: TMDbNetworkDirectory(
                fileURL: directory.appendingPathComponent("league-networks.json"),
                fetch: { _ in Self.networkExport },
                now: { Date(timeIntervalSince1970: 1_794_050_400) }
            ),
            wikidata: WikidataLogoDirectory(
                fileURL: directory.appendingPathComponent("league-wd.json"),
                fetch: { _ in (leaguesBody, 200) },
                now: { Date(timeIntervalSince1970: 1_794_050_400) }, sleep: { _ in }
            ),
            accessProvider: { .disabled },
            measureGuideIcon: { _ in .raster(width: 512, height: 512) }
        )
        _ = await service.guideIconSizes(for: [teamIcon, tvIcon])
        let teamNoIcon = LiveTVChannel(
            id: "rvk-hd", number: 1, name: "NBA: RIVERTON KINGS (RVK) HD", category: "US| NBA CLUB PPV",
            symbol: "tv", accent: 0, source: .iptv, tagline: "", playlistSourceID: "playlist-1",
            groups: ["US| NBA CLUB PPV"]
        )
        let teamWithIcon = LiveTVChannel(
            id: "rvk-sd", number: 2, name: "NBA: RIVERTON KINGS (RVK) SD", category: "US| NBA CLUB PPV",
            symbol: "tv", accent: 0, source: .iptv, tagline: "", playlistSourceID: "playlist-1",
            groups: ["US| NBA CLUB PPV"], guideLogoURL: teamIcon
        )
        let leagueTV = LiveTVChannel(
            id: "nba-tv", number: 3, name: "NBA: NBA TV UHD", category: "US| NBA GAMES PPV",
            symbol: "tv", accent: 0, source: .iptv, tagline: "", playlistSourceID: "playlist-1",
            groups: ["US| NBA GAMES PPV"], guideLogoURL: tvIcon
        )
        let nflTeam = LiveTVChannel(
            id: "nfl-team", number: 4, name: "NFL: HARBOR BEARS HD", category: "US| NFL TEAM PPV",
            symbol: "tv", accent: 0, source: .iptv, tagline: "", playlistSourceID: "playlist-1",
            groups: ["US| NFL TEAM PPV"]
        )
        let bareLeague = LiveTVChannel(
            id: "prime-mlb", number: 5, name: "US: PRIME MLB HD", category: "US| MLB CLUB PPV",
            symbol: "tv", accent: 0, source: .iptv, tagline: "", playlistSourceID: "playlist-1",
            groups: ["US| MLB CLUB PPV"]
        )
        let realEvent = LiveTVChannel(
            id: "nba-event", number: 6, name: "(ESPN+) (NBA) 12 | Riverton vs. Harbor (2026-11-19 19:00:00)",
            category: "US| NBA EVENTS PPV", symbol: "tv", accent: 0, source: .iptv, tagline: "",
            playlistSourceID: "playlist-1", groups: ["US| NBA EVENTS PPV"]
        )
        let urls = await resolve(service, [teamNoIcon, teamWithIcon, leagueTV, nflTeam, bareLeague, realEvent])
        XCTAssertNil(urls[LiveTVChannelLogoKey(channel: teamNoIcon)], "team PPV without icon must not get bare league badge")
        XCTAssertEqual(service.displayedLogoURL(for: teamWithIcon), teamIcon, "team PPV must keep its team XMLTV icon")
        XCTAssertEqual(service.displayedLogoURL(for: leagueTV), tvIcon, "distinct NBA TV channel must keep its XMLTV icon")
        XCTAssertNil(urls[LiveTVChannelLogoKey(channel: nflTeam)], "NFL team PPV must not get bare league badge")
        XCTAssertEqual(
            urls[LiveTVChannelLogoKey(channel: bareLeague)]?.absoluteString,
            "https://commons.wikimedia.org/wiki/Special:FilePath/MLB%20logo.svg?width=704",
            "channel whose cleaned name is literally the bare league name still gets its league badge"
        )
        XCTAssertEqual(
            urls[LiveTVChannelLogoKey(channel: realEvent)]?.absoluteString,
            "https://commons.wikimedia.org/wiki/Special:FilePath/NBA%20logo.svg?width=704",
            "actual sports event slot still gets its league badge"
        )
    }
}
