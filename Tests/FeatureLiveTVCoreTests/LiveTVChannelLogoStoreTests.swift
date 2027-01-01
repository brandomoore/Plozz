import Foundation
import MetadataKit
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVChannelLogoStoreTests: XCTestCase {
    private var directory: URL!
    private var fileURL: URL { directory.appendingPathComponent("channel-logos.json") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveTVChannelLogoStoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let key = LiveTVChannelLogoKey(sourceID: "playlist-1", channelID: "ch-1")
    private lazy var identity = LiveTVChannelLogoIdentity(key: key, nameKey: "ctvcalgary")

    func testRoundTripsOverridesMatchesAndNetworksAcrossLaunches() throws {
        let store = LiveTVChannelLogoStore(fileURL: fileURL)
        let other = LiveTVChannelLogoKey(sourceID: "playlist-1", channelID: "ch-2")
        let url = try XCTUnwrap(URL(string: "https://example.com/logo.png"))
        XCTAssertTrue(store.setOverride(.url(url), for: key))
        XCTAssertTrue(store.setOverride(.tmdbNetwork(110), for: other))
        XCTAssertTrue(store.recordMatches([
            identity: .network(id: 110, filePath: "/ctv.png"),
            .init(key: .init(sourceID: "playlist-1", channelID: "ch-3"), nameKey: "x"): .none(directoryDate: Date(timeIntervalSince1970: 5))
        ]))
        let network = TMDbNetworkLogo(networkID: 110, name: "CTV", originCountry: "CA", filePath: "/ctv.png")
        XCTAssertTrue(store.recordNetwork(network))

        store.flush()
        let reopened = LiveTVChannelLogoStore(fileURL: fileURL)
        XCTAssertEqual(reopened.override(for: key), .url(url))
        XCTAssertEqual(reopened.override(for: other), .tmdbNetwork(110))
        XCTAssertEqual(reopened.match(for: identity), .network(id: 110, filePath: "/ctv.png"))
        XCTAssertEqual(reopened.network(id: 110), network)
        XCTAssertEqual(
            reopened.match(for: .init(key: .init(sourceID: "playlist-1", channelID: "ch-3"), nameKey: "x")),
            .none(directoryDate: Date(timeIntervalSince1970: 5))
        )
    }

    func testServiceMatcherUpgradeRetiresStaleFamiliesAndMissesButKeepsUserChoices() throws {
        let store = LiveTVChannelLogoStore(fileURL: fileURL)
        func row(_ name: String) -> LiveTVChannelLogoIdentity {
            .init(key: .init(sourceID: "fixture", channelID: name), nameKey: name)
        }
        let news = row("spectrumnews13"), regional = row("foxsportsohio"), national = row("foxsports")
        let missed = row("fixturevalleyppv1")
        let nationalLogo = LiveTVWikidataLogoMatch.logo(qid: "Q75776", file: "National.svg")
        store.recordWikidataMatches([news: .logo(qid: "Q8045983", file: "One.svg"),
                                     regional: nationalLogo, national: nationalLogo])
        store.recordMatches([missed: .none(directoryDate: .distantPast), identity: .network(id: 110, filePath: "/ctv.png")])
        store.setOverride(.tmdbNetwork(110), for: news.key)
        store.flush()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        object["matcherVersion"] = 3
        try JSONSerialization.data(withJSONObject: object).write(to: fileURL)
        let reopened = LiveTVChannelLogoStore(fileURL: fileURL)
        XCTAssertNil(reopened.wikidataMatch(for: news))
        XCTAssertNil(reopened.wikidataMatch(for: regional))
        XCTAssertNil(reopened.match(for: missed))
        XCTAssertEqual(reopened.wikidataMatch(for: national), nationalLogo)
        XCTAssertEqual(reopened.match(for: identity), .network(id: 110, filePath: "/ctv.png"))
        XCTAssertEqual(reopened.override(for: news.key), .tmdbNetwork(110))
    }

    func testMatchAppliesOnlyWhileTheChannelNameIsUnchanged() {
        let store = LiveTVChannelLogoStore(fileURL: fileURL)
        store.recordMatches([identity: .network(id: 1, filePath: "/a.png")])
        XCTAssertNil(store.match(for: .init(key: key, nameKey: "renamed")))
        XCTAssertEqual(store.match(for: key, nameKey: nil), .network(id: 1, filePath: "/a.png"))
    }

    func testFileIsVersionedAndAnUnknownVersionIsIgnored() throws {
        let store = LiveTVChannelLogoStore(fileURL: fileURL)
        XCTAssertTrue(store.setOverride(.tmdbNetwork(7), for: key))
        store.flush()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, LiveTVChannelLogoStore.version)
        object["version"] = LiveTVChannelLogoStore.version + 1
        try JSONSerialization.data(withJSONObject: object).write(to: fileURL)
        XCTAssertNil(LiveTVChannelLogoStore(fileURL: fileURL).override(for: key))
    }

    func testCorruptFileStartsEmptyAndIsReplacedOnTheNextWrite() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{broken".utf8).write(to: fileURL)
        let store = LiveTVChannelLogoStore(fileURL: fileURL)
        XCTAssertNil(store.override(for: key))
        XCTAssertTrue(store.setOverride(.tmdbNetwork(1), for: key))
        store.flush()
        XCTAssertEqual(LiveTVChannelLogoStore(fileURL: fileURL).override(for: key), .tmdbNetwork(1))
    }

    func testWritesAreAtomicAndLeaveNoTemporaryFiles() throws {
        let store = LiveTVChannelLogoStore(fileURL: fileURL)
        for index in 0..<20 {
            XCTAssertTrue(store.setOverride(.tmdbNetwork(index), for: key))
        }
        store.flush()
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(names, ["channel-logos.json"])
        XCTAssertNoThrow(try JSONDecoder().decode(
            [String: AnyDecodable].self, from: Data(contentsOf: fileURL)
        ))
    }

    func testRemovingASourceRemovesItsEntriesOnly() {
        let store = LiveTVChannelLogoStore(fileURL: fileURL)
        let kept = LiveTVChannelLogoKey(sourceID: "playlist-2", channelID: "ch-1")
        store.setOverride(.tmdbNetwork(1), for: key)
        store.setOverride(.tmdbNetwork(2), for: kept)
        store.recordMatches([
            identity: .network(id: 1, filePath: "/a.png"),
            .init(key: kept, nameKey: "n"): .none(directoryDate: Date())
        ])
        XCTAssertTrue(store.removeSource("playlist-1"))
        store.flush()
        let reopened = LiveTVChannelLogoStore(fileURL: fileURL)
        XCTAssertNil(reopened.override(for: key))
        XCTAssertNil(reopened.match(for: identity))
        XCTAssertEqual(reopened.override(for: kept), .tmdbNetwork(2))
        XCTAssertNotNil(reopened.match(for: .init(key: kept, nameKey: "n")))
    }

    func testURLValidation() {
        XCTAssertNotNil(LiveTVChannelLogoStore.validatedURL("https://example.com/a.png"))
        XCTAssertNotNil(LiveTVChannelLogoStore.validatedURL("  http://example.com/a.png  "))
        XCTAssertNil(LiveTVChannelLogoStore.validatedURL("ftp://example.com/a.png"))
        XCTAssertNil(LiveTVChannelLogoStore.validatedURL("file:///etc/passwd"))
        XCTAssertNil(LiveTVChannelLogoStore.validatedURL("javascript:alert(1)"))
        XCTAssertNil(LiveTVChannelLogoStore.validatedURL("https://user:pass@example.com/a.png"))
        XCTAssertNil(LiveTVChannelLogoStore.validatedURL("https://user@example.com/a.png"))
        XCTAssertNil(LiveTVChannelLogoStore.validatedURL("https:///a.png"))
        XCTAssertNil(LiveTVChannelLogoStore.validatedURL(""))
        let long = "https://example.com/" + String(repeating: "a", count: LiveTVChannelLogoStore.maximumURLLength)
        XCTAssertNil(LiveTVChannelLogoStore.validatedURL(long))
        let limit = "https://example.com/" + String(repeating: "a", count: LiveTVChannelLogoStore.maximumURLLength - 20)
        XCTAssertNotNil(LiveTVChannelLogoStore.validatedURL(limit))
    }

    func testStoreRefusesAnInvalidURLOverride() throws {
        let store = LiveTVChannelLogoStore(fileURL: fileURL)
        XCTAssertFalse(store.setOverride(.url(try XCTUnwrap(URL(string: "file:///tmp/a.png"))), for: key))
        XCTAssertNil(store.override(for: key))
    }

    func testNegativeResultsClearOnDirectoryRefreshOrWhenAccessBecomesEnabled() {
        let store = LiveTVChannelLogoStore(fileURL: fileURL)
        let positive = LiveTVChannelLogoIdentity(key: .init(sourceID: "s", channelID: "p"), nameKey: "p")
        let negative = LiveTVChannelLogoIdentity(key: .init(sourceID: "s", channelID: "n"), nameKey: "n")
        store.recordMatches([positive: .network(id: 1, filePath: "/a.png"), negative: .none(directoryDate: Date())])
        XCTAssertEqual(store.clearNegativeMatches(), 1)
        XCTAssertNil(store.match(for: negative))
        XCTAssertNotNil(store.match(for: positive))

        store.recordMatches([negative: .none(directoryDate: Date())])
        XCTAssertTrue(store.noteAccess(enabled: true), "disabled to enabled")
        XCTAssertNil(store.match(for: negative))
        store.recordMatches([negative: .none(directoryDate: Date())])
        XCTAssertFalse(store.noteAccess(enabled: true), "already enabled")
        XCTAssertNotNil(store.match(for: negative))
        XCTAssertFalse(store.noteAccess(enabled: false))
        XCTAssertTrue(store.noteAccess(enabled: true))
        XCTAssertNotNil(store.match(for: positive))
    }

    func testAccessStateSurvivesRelaunch() {
        let store = LiveTVChannelLogoStore(fileURL: fileURL)
        store.noteAccess(enabled: true)
        store.flush()
        XCTAssertFalse(LiveTVChannelLogoStore(fileURL: fileURL).noteAccess(enabled: true))
    }

    func testStoreLivesInApplicationSupportNotCaches() {
        let path = LiveTVChannelLogoStore.defaultFileURL().path
        XCTAssertTrue(path.contains("Application Support"), path)
    }

    func testMatcherVersion4MigrationReKeysRawNameKeysInPlaceAndPreservesRenameProtection() throws {
        let northwindKey = LiveTVChannelLogoKey(sourceID: "playlist-1", channelID: "nw-1")
        let apexKey = LiveTVChannelLogoKey(sourceID: "playlist-1", channelID: "ap-1")
        let renamedKey = LiveTVChannelLogoKey(sourceID: "playlist-1", channelID: "rn-1")
        let writer = LiveTVChannelLogoStore(fileURL: fileURL)
        writer.recordMatches([
            .init(key: northwindKey, nameKey: "northwind2harborr"): .network(id: 110, filePath: "/northwind.png"),
            .init(key: renamedKey, nameKey: "oldstationr"): .network(id: 110, filePath: "/old.png")
        ])
        writer.recordWikidataMatches([
            .init(key: apexKey, nameKey: "apexkxyzrivertonmnd"): .logo(qid: "Q102", file: "Apex Logo.svg")
        ])
        writer.flush()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        object["matcherVersion"] = 4
        try JSONSerialization.data(withJSONObject: object).write(to: fileURL)

        let migrated = LiveTVChannelLogoStore(fileURL: fileURL, writeDelay: 3, batchDelay: 30)
        XCTAssertTrue(migrated.needsNameKeyMigration)
        let service = LiveTVChannelLogoService(
            store: migrated,
            directory: TMDbNetworkDirectory(fileURL: directory.appendingPathComponent("networks.json"), fetch: { _ in Data() }),
            wikidata: WikidataLogoDirectory(fileURL: directory.appendingPathComponent("wikidata.json"), fetch: { _ in (Data(), 500) }),
            accessProvider: { .userToken("t") }
        )
        let northwind = LiveTVChannel(
            id: "nw-1", number: 1, name: "CA EN: NORTHWIND 2 HARBOR HD(R)", category: "Live TV", symbol: "tv",
            accent: 0, source: .iptv, tagline: "", playlistSourceID: "playlist-1", groups: ["CA| ENGLISH"]
        )
        let apex = LiveTVChannel(
            id: "ap-1", number: 2, name: "US: APEX (KXYZ) RIVERTON, MN (D) ᴿᴬᵂ", category: "Live TV", symbol: "tv",
            accent: 0, source: .iptv, tagline: "", playlistSourceID: "playlist-1", groups: ["US| LOCAL"]
        )
        let renamed = LiveTVChannel(
            id: "rn-1", number: 3, name: "CA EN: WESTBANK TV", category: "Live TV", symbol: "tv",
            accent: 0, source: .iptv, tagline: "", playlistSourceID: "playlist-1", groups: ["CA| ENGLISH"]
        )
        XCTAssertEqual(
            service.displayedLogoURL(for: northwind, tmdbEnabled: true)?.absoluteString,
            "https://image.tmdb.org/t/p/original/northwind.png"
        )
        XCTAssertEqual(
            service.displayedLogoURL(for: apex, tmdbEnabled: true)?.absoluteString,
            "https://commons.wikimedia.org/wiki/Special:FilePath/Apex%20Logo.svg?width=704"
        )
        let keylessService = LiveTVChannelLogoService(
            store: migrated,
            directory: TMDbNetworkDirectory(fileURL: directory.appendingPathComponent("networks.json"), fetch: { _ in Data() }),
            wikidata: WikidataLogoDirectory(fileURL: directory.appendingPathComponent("wikidata.json"), fetch: { _ in (Data(), 500) }),
            accessProvider: { .disabled }
        )
        XCTAssertTrue(service.pendingRequests([LiveTVLogoRequest(channel: northwind)]).isEmpty)
        XCTAssertTrue(keylessService.pendingRequests([LiveTVLogoRequest(channel: apex)]).isEmpty)
        XCTAssertNil(service.displayedLogoURL(for: renamed, tmdbEnabled: true))
        XCTAssertEqual(migrated.writeCount, 0, "migration re-keys via batched markDirty, never an urgent write")

        migrated.flush()
        let savedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        XCTAssertEqual(savedObject["matcherVersion"] as? Int, LiveTVChannelLogoStore.matcherVersion)

        let reopened = LiveTVChannelLogoStore(fileURL: fileURL)
        XCTAssertFalse(reopened.needsNameKeyMigration)
        XCTAssertEqual(reopened.match(for: northwindKey, nameKey: "northwind2harbor"), .network(id: 110, filePath: "/northwind.png"))
        XCTAssertNil(reopened.match(for: northwindKey, nameKey: "northwind2harborr"))
        XCTAssertEqual(reopened.wikidataMatch(for: apexKey, nameKey: "apexkxyzrivertonmn"), .logo(qid: "Q102", file: "Apex Logo.svg"))
        XCTAssertNil(reopened.wikidataMatch(for: apexKey, nameKey: "apexkxyzrivertonmnd"))
        XCTAssertNil(reopened.match(for: renamedKey, nameKey: "westbanktv"))
    }

    func testMatcherVersion4PendingRequestsAloneMigratesWithoutRefetch() throws {
        let northwindKey = LiveTVChannelLogoKey(sourceID: "playlist-1", channelID: "nw-1")
        let writer = LiveTVChannelLogoStore(fileURL: fileURL)
        writer.recordMatches([
            .init(key: northwindKey, nameKey: "northwind2harborr"): .network(id: 110, filePath: "/northwind.png")
        ])
        writer.flush()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        object["matcherVersion"] = 4
        try JSONSerialization.data(withJSONObject: object).write(to: fileURL)

        let migrated = LiveTVChannelLogoStore(fileURL: fileURL)
        let service = LiveTVChannelLogoService(
            store: migrated,
            directory: TMDbNetworkDirectory(fileURL: directory.appendingPathComponent("networks.json"), fetch: { _ in Data() }),
            wikidata: WikidataLogoDirectory(fileURL: directory.appendingPathComponent("wikidata.json"), fetch: { _ in (Data(), 500) }),
            accessProvider: { .userToken("t") }
        )
        let northwind = LiveTVChannel(
            id: "nw-1", number: 1, name: "CA EN: NORTHWIND 2 HARBOR HD(R)", category: "Live TV", symbol: "tv",
            accent: 0, source: .iptv, tagline: "", playlistSourceID: "playlist-1", groups: ["CA| ENGLISH"]
        )
        XCTAssertTrue(service.pendingRequests([LiveTVLogoRequest(channel: northwind)]).isEmpty)
        migrated.flush()
        let reopened = LiveTVChannelLogoStore(fileURL: fileURL)
        XCTAssertEqual(reopened.match(for: northwindKey, nameKey: "northwind2harbor"), .network(id: 110, filePath: "/northwind.png"))
    }

    private struct AnyDecodable: Decodable {
        init(from decoder: Decoder) throws {}
    }
}
