#if DEBUG
import Foundation
import XCTest
@testable import FeatureLiveTVCore

final class IPTVOrgRealDataReportTests: XCTestCase {
    func testRealDataCoverageGainAndCountryNonRegression() throws {
        let environment = ProcessInfo.processInfo.environment
        func value(_ name: String) -> String? { environment[name] ?? environment["TEST_RUNNER_" + name] }
        guard let lineupPath = value("PLOZZ_COVERAGE_CHANNELS"), let guidePath = value("PLOZZ_GUIDE_JSONL") else {
            throw XCTSkip("Set PLOZZ_COVERAGE_CHANNELS and PLOZZ_GUIDE_JSONL for the saved-snapshot report.")
        }
        var channels: [LiveTVChannel] = []
        for line in try String(contentsOfFile: lineupPath, encoding: .utf8).split(separator: "\n") {
            guard let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = row["stableID"] as? String, let name = row["name"] as? String else { continue }
            let groups = row["groups"] as? [String] ?? []
            channels.append(.init(id: id, number: 0, name: name, category: groups.first ?? "", symbol: "tv",
                                  accent: 0, source: .iptv, tagline: "", guideID: row["epgID"] as? String, groups: groups))
        }
        var stations: [String: [String]] = [:], listed = Set<String>()
        for line in try String(contentsOfFile: guidePath, encoding: .utf8).split(separator: "\n") {
            guard let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if row["type"] as? String == "channel", let id = row["id"] as? String {
                stations[id] = row["displayNames"] as? [String] ?? []
            } else if row["type"] as? String == "programme", let id = row["channel"] as? String { listed.insert(id) }
        }
        let kept = LiveTVLineupFilter.apply(.canadaUSAndUK, to: channels).kept
        let old = IPTVOrgStationDirectory(stations: [])
        let baseline = LiveTVGuideCoverage.measure(channels: kept, stations: stations, stationsWithListings: listed, stationDirectory: old)
        let current = LiveTVGuideCoverage.measure(channels: kept, stations: stations, stationsWithListings: listed)
        let usGain = (current.byCountry["US"]?.matched ?? 0) - (baseline.byCountry["US"]?.matched ?? 0)
        XCTAssertGreaterThanOrEqual(usGain, 0, "Bundled identity must not reduce existing US matches")
        for country in ["CA", "GB"] {
            XCTAssertGreaterThanOrEqual(current.byCountry[country]?.matched ?? 0, baseline.byCountry[country]?.matched ?? 0,
                                        "Bundled identity must not reduce existing \(country) matches")
        }
        var countryClassifier = LiveTVLineupClassifier()
        let usStillUnmatched = current.unmatched.filter { row in
            if case .country(let code) = countryClassifier.placement(of: row) { return code == "US" }
            return false
        }
        let identifiedStillUnmatched = usStillUnmatched.compactMap { row -> (IPTVOrgStationID, IPTVOrgStationDirectory.Station)? in
            guard let id = IPTVOrgStationDirectory.shared.stationID(for: row),
                  let station = IPTVOrgStationDirectory.shared.station(for: id) else { return nil }
            return (id, station)
        }
        let unmatchedStationIDs = Set(identifiedStillUnmatched.map { $0.0.channelID.lowercased() })
        var apiGuideSites: [String: Set<String>] = [:]
        if let corpus = value("PLOZZ_IPTV_ORG_CORPUS"),
           let data = try? Data(contentsOf: URL(fileURLWithPath: corpus).appendingPathComponent("api_guides.json")),
           let guideRows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for guide in guideRows {
                guard let station = (guide["channel"] as? String)?.lowercased(), unmatchedStationIDs.contains(station),
                      let site = guide["site"] as? String else { continue }
                apiGuideSites[station, default: []].insert(site)
            }
        }
        let topSites = Dictionary(apiGuideSites.values.flatMap { $0 }.map { ($0, 1) }, uniquingKeysWith: +)
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(12)
        let started = Date()
        var report = ["baseline \(baseline.logLine)", "after \(current.logLine)", "US gain \(usGain)",
                      "US identified rows still unmatched \(identifiedStillUnmatched.count)",
                      "distinct unmatched identified stations \(unmatchedStationIDs.count)",
                      "unmatched stations with any api_guides site \(apiGuideSites.count), without site \(unmatchedStationIDs.count - apiGuideSites.count)",
                      "top api_guides sites for unmatched identified stations \(Array(topSites))"]
        if let corpus = value("PLOZZ_IPTV_ORG_CORPUS") {
            var extra: [String: [String]] = [:], extraListed = Set<String>()
            var kanyaStations: [String: [String]] = [:], kanyaListed = Set<String>()
            let guideFiles = ["i.mjh.nz_Plex_us.xml.gz", "i.mjh.nz_PlutoTV_us.xml.gz",
                              "i.mjh.nz_SamsungTVPlus_us.xml.gz", "kanya_us.xml.gz",
                              "epgshare01.online_epgshare01_epg_ripper_US2.xml.gz",
                              "epgshare01.online_epgshare01_epg_ripper_PLEX1.xml.gz"]
            for filename in guideFiles {
                // Decompressed copies (`gunzip -k`): the simulator test host cannot spawn gzip.
                let url = URL(fileURLWithPath: corpus).appendingPathComponent(String(filename.dropLast(3)))
                guard let data = try? Data(contentsOf: url) else { continue }
                let parser = XMLTVStationCollector()
                let xml = XMLParser(data: data); xml.delegate = parser
                XCTAssertTrue(xml.parse(), "Could not parse local corpus guide \(filename)")
                extra.merge(parser.stations) { first, _ in first }
                extraListed.formUnion(parser.listed)
                if filename == "kanya_us.xml.gz" {
                    kanyaStations = parser.stations
                    kanyaListed = parser.listed
                }
            }
            let supplemented = LiveTVGuideCoverage.measure(
                channels: kept, stations: stations, stationsWithListings: listed,
                extraStations: extra, extraStationsWithListings: extraListed
            )
            for country in ["US", "CA", "GB"] {
                XCTAssertGreaterThanOrEqual(supplemented.byCountry[country]?.matched ?? 0,
                                            current.byCountry[country]?.matched ?? 0,
                                            "Additional local XMLTV sources must not lower \(country) coverage")
            }
            report.append("with public corpus \(supplemented.logLine)")
            report.append("public corpus incremental matches by country " + ["US", "CA", "GB"].map { code in
                let gain = (supplemented.byCountry[code]?.matched ?? 0) - (current.byCountry[code]?.matched ?? 0)
                return "\(code):+\(gain)"
            }.joined(separator: ","))
            let kanyaIndex = LiveTVGuideStationIndex(guideChannels: kanyaStations.filter { kanyaListed.contains($0.key) })
            let kanyaStationMatches = Set(identifiedStillUnmatched.compactMap { _, station in
                ([station.name] + station.altNames).compactMap { kanyaIndex.resolution(name: $0, country: "US") }
                    .first(where: { kanyaListed.contains($0.id) })?.id
            }).count
            report.append("identified-unmatched station names with Kanya programmes \(kanyaStationMatches)")
            XCTAssertFalse(extra.isEmpty, "The configured public corpus must parse at least one station")
        }
        report.append("elapsed seconds \(Int(Date().timeIntervalSince(started)))")
        if let output = value("PLOZZ_COVERAGE_REPORT") {
            try report.joined(separator: "\n").write(toFile: output + ".iptv-org", atomically: true, encoding: .utf8)
        }
        XCTAssertGreaterThanOrEqual(current.matched, baseline.matched)
    }
}

private final class XMLTVStationCollector: NSObject, XMLParserDelegate {
    private var channelID: String?
    private var displayName = ""
    private var names: [String] = []
    private var captureName = false
    var stations: [String: [String]] = [:]
    var listed = Set<String>()

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        if name == "channel" { channelID = attributes["id"]; names = [] }
        else if name == "programme", let id = attributes["channel"] { listed.insert(id) }
        else if name == "display-name", channelID != nil { displayName = ""; captureName = true }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if captureName { displayName += string } }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        if name == "display-name", captureName {
            let value = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { names.append(value) }
            captureName = false
        } else if name == "channel", let id = channelID {
            stations[id] = names; channelID = nil
        }
    }
}
#endif
