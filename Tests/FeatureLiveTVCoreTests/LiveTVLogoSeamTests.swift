import Foundation
import MetadataKit
import Observation
import XCTest
@testable import FeatureLiveTVCore

/// From a store holding a TMDB `network` match and a Wikidata `logo` match, through the model's seam, to the URL a plate draws.
@MainActor
final class LiveTVLogoSeamTests: XCTestCase {
    private final class Access: @unchecked Sendable {
        private let lock = NSLock()
        private var value: TMDbAccess
        init(_ value: TMDbAccess) { self.value = value }
        var current: TMDbAccess { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
    }

    private let source = "server-1"

    private func channel(_ id: String, _ name: String, guide: String? = nil) -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: 1, name: name, category: "News", symbol: "tv", accent: 0, source: .iptv, tagline: "",
            playlistSourceID: source, guideLogoURL: guide.flatMap(URL.init(string:)))
    }

    private func makeService(access: Access, measure: @escaping @Sendable (URL) async -> LiveTVLogoSize? = { _ in nil })
        -> LiveTVChannelLogoService {
        let tmp = FileManager.default.temporaryDirectory
        return LiveTVChannelLogoService(
            store: LiveTVChannelLogoStore(fileURL: tmp.appendingPathComponent("seam-\(UUID().uuidString).json")),
            directory: .init(fileURL: tmp.appendingPathComponent("n-\(UUID().uuidString).json"), fetch: { _ in Data() }),
            wikidata: .init(fileURL: tmp.appendingPathComponent("w-\(UUID().uuidString).json"), fetch: { _ in (Data(), 500) }),
            accessProvider: { access.current }, measureGuideIcon: measure)
    }

    /// AMC has a TMDB network match, E! a Wikidata logo, AMI TV both, and Plain has neither.
    private func seeded(_ service: LiveTVChannelLogoService, _ channels: [LiveTVChannel]) {
        let store = service.store
        store.recordNetwork(TMDbNetworkLogo(networkID: 174, name: "AMC", originCountry: "US", filePath: "/amc.png"))
        store.recordMatches([
            LiveTVChannelLogoIdentity(channel: channels[0]): .network(id: 174, filePath: "/amc.png"),
            LiveTVChannelLogoIdentity(channel: channels[2]): .network(id: 174, filePath: "/amc.png"),
            LiveTVChannelLogoIdentity(channel: channels[3]): .none(directoryDate: Date())
        ])
        store.recordWikidataMatches([
            LiveTVChannelLogoIdentity(channel: channels[1]): .logo(qid: "Q5321347", file: "E! Logo 2012.svg"),
            LiveTVChannelLogoIdentity(channel: channels[2]): .logo(qid: "Q2819269", file: "AMItv.svg")
        ])
    }

    private var lineup: [LiveTVChannel] {
        [channel("amc", "AMC"), channel("e", "E!"), channel("ami", "AMI TV"), channel("plain", "Plain")]
    }

    func testStoredTMDBAndWikidataMatchesReachTheURLThePlateDraws() {
        let access = Access(.directToken("test"))
        let service = makeService(access: access)
        let channels = lineup
        seeded(service, channels)
        let model = LiveTVModel(channels: channels, logoService: service)

        XCTAssertEqual(model.effectiveLogoURL(for: channels[0])?.host, "image.tmdb.org")
        XCTAssertEqual(model.effectiveLogoURL(for: channels[1])?.host, "commons.wikimedia.org")
        XCTAssertEqual(model.effectiveLogoURL(for: channels[1])?.absoluteString.contains("E!%20Logo%202012.svg"), true)
        XCTAssertEqual(model.effectiveLogoURL(for: channels[2])?.host, "image.tmdb.org", "a matched TMDB network logo is never replaced by Wikidata")
        XCTAssertNil(model.effectiveLogoURL(for: channels[3]))
    }

    func testWithoutTMDBAccessTheWikidataLogoStillDrawsAndATMDBOnlyChannelDrawsItsName() {
        let service = makeService(access: Access(.disabled))
        let channels = lineup
        seeded(service, channels)
        let model = LiveTVModel(channels: channels, logoService: service)

        XCTAssertNil(model.effectiveLogoURL(for: channels[0]), "TMDB is off: its match is not drawn")
        XCTAssertEqual(model.effectiveLogoURL(for: channels[1])?.host, "commons.wikimedia.org")
        XCTAssertEqual(model.effectiveLogoURL(for: channels[2])?.host, "commons.wikimedia.org")
        XCTAssertNil(model.effectiveLogoURL(for: channels[3]))
    }

    func testTheSeamSummaryCountsChannelsBySource() {
        let access = Access(.directToken("test"))
        let service = makeService(access: access)
        let channels = lineup + [channel("override", "Override")]
        seeded(service, channels)
        XCTAssertTrue(service.store.setOverride(.url(URL(string: "https://example.com/o.png")!), for: LiveTVChannelLogoKey(channel: channels[4])))

        let counts = service.logoSeamCounts(for: channels)
        XCTAssertEqual(counts, LiveTVLogoSeamCounts(override: 1, tmdb: 2, wikidata: 1, xmltv: 0, text: 1, tmdbAccess: true))
        XCTAssertEqual(counts.line, "LIVE_TV event=logoSeam tmdbAccess=true override=1 tmdb=2 wikidata=1 xmltv=0 text=1")

        access.current = .disabled
        XCTAssertEqual(service.logoSeamCounts(for: channels),
                       LiveTVLogoSeamCounts(override: 1, tmdb: 0, wikidata: 2, xmltv: 0, text: 2, tmdbAccess: false))
    }

    func testOfflineLineupLogoCoverage() throws {
        let env = ProcessInfo.processInfo.environment
        guard let file = env["PLOZZ_ICON_CHANNELS"] else { throw XCTSkip("Set PLOZZ_ICON_CHANNELS to a provider export") }
        var classifier = LiveTVLineupClassifier()
        let service = makeService(access: Access(.disabled))
        var rows: [String: [LiveTVChannel]] = [:]
        for line in try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n") {
            guard let item = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  item["kind"] as? String == "linear", item["isAdult"] as? Bool != true,
                  let name = item["name"] as? String, let id = item["stableID"] as? String,
                  let groups = item["groups"] as? [String] else { continue }
            let row = LiveTVChannel(id: id, number: 0, name: name, category: groups.first ?? "",
                symbol: "tv", accent: 0, source: .iptv, tagline: "", guideID: item["epgID"] as? String, groups: groups)
            if case .country(let code) = classifier.placement(of: row) { rows[code, default: []].append(row) }
        }
        var report = [String]()
        for code in ["CA", "US", "GB"] {
            let lineup = rows[code] ?? []
            let counts = service.logoSeamCounts(for: lineup)
            XCTAssertEqual(counts.text, lineup.count, "\(code): no bundled logos, so a cold store with no TMDB key draws names")
            report.append("\(code) linear=\(lineup.count) cold store, no TMDB key: " + counts.line)
            for row in lineup {
                let source = service.displayedLogoURL(for: row, tmdbEnabled: false)?.absoluteString ?? "missing"
                report.append([code, row.name, row.guideID ?? "-", source].joined(separator: "\t"))
            }
        }
        if let output = env["PLOZZ_ICON_REPORT"] {
            try report.joined(separator: "\n").write(toFile: output, atomically: true, encoding: .utf8)
        }
    }

    func testCanadianSmartGuideFallbacks() {
        let service = makeService(access: Access(.disabled))
        for (name, id, expected) in [
            ("CNBC HD", "", "CNBC.us"), ("CNN HD", "", "CNN.us"), ("FOX NEWS HD", "", "FoxNewsChannel.us"),
            ("CMT SD (CA)", "CMT.ca", "CMT.ca"), ("DISNEY JUNIOR HD", "DisneyJunior.ca", "DisneyJunior.ca"),
            ("FOOD NETWORK HD", "FoodNetwork.ca", "FoodNetwork.ca"),
            ("DISCOVERY VELOCITY HD", "DiscoveryVelocity.ca", "DiscoveryVelocity.ca")
        ] {
            let row = LiveTVChannel(id: name, number: 1, name: "CA EN: " + name, category: "CA| ENTERTAINMENT EN",
                symbol: "tv", accent: 0, source: .iptv, tagline: "", guideID: id.isEmpty ? nil : id)
            XCTAssertEqual(IPTVOrgStationDirectory.shared.logoStationID(for: row)?.channelID, expected, name)
            XCTAssertNil(service.displayedLogoURL(for: row), "no bundled logos: identity alone draws the name, \(name)")
        }
    }

    func testAPlateThatDrewTheNameRedrawsWhenItsLogoArrives() async throws {
        let service = makeService(access: Access(.disabled))
        let channels = lineup
        let model = LiveTVModel(channels: channels, logoService: service)
        XCTAssertNil(model.effectiveLogoURL(for: channels[1]))

        let changed = expectation(description: "the plate's observation fires")
        withObservationTracking { _ = model.effectiveLogoURL(for: channels[1]) } onChange: { changed.fulfill() }
        service.store.recordWikidataMatches([
            LiveTVChannelLogoIdentity(channel: channels[1]): .logo(qid: "Q5321347", file: "E! Logo 2012.svg")
        ])
        model.resolveLogos()
        await fulfillment(of: [changed], timeout: 2)
        XCTAssertEqual(model.effectiveLogoURL(for: channels[1])?.host, "commons.wikimedia.org")
    }

    func testAPlateThatDrewTheNameRedrawsWhenItsGuideIconIsMeasuredCrisp() async throws {
        let service = makeService(access: Access(.disabled)) { _ in .raster(width: 1_000, height: 400) }
        let icon = channel("icon", "Icon", guide: "https://guide.example/icon.png")
        let model = LiveTVModel(channels: [icon], logoService: service)
        for _ in 0..<100 where model.effectiveLogoURL(for: icon) != nil { try await Task.sleep(for: .milliseconds(10)) }

        let changed = expectation(description: "the plate's observation fires")
        withObservationTracking { _ = model.effectiveLogoURL(for: icon) } onChange: { changed.fulfill() }
        model.resolveLogos()
        await fulfillment(of: [changed], timeout: 2)
        XCTAssertEqual(model.effectiveLogoURL(for: icon)?.absoluteString, "https://guide.example/icon.png")
    }
}
