import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// Scores `LiveTVChannelDeduplicator` against rows whose true channel is known, reporting false merges
/// (precision) and missed merges (recall) separately.
///
/// Synthetic channels are rendered in many playlist styles. `heldOut` styles are for reporting only: when one
/// scores badly, fix the general rule and add a new held-out style rather than tuning to the one that failed.
@MainActor
final class LiveTVDeduplicationBenchmarkTests: XCTestCase {
    // MARK: Known channels

    private struct Station {
        let truth: String
        let name: String
        let country: String
        var language = "EN"
        var genre = "Entertainment"
        var stationID: String?
        /// Set for local affiliates, whose parts providers write in different orders.
        var affiliate: (network: String, number: String, call: String, city: String, state: String)?
    }

    private static let stations: [Station] = {
        var list: [Station] = []
        func add(_ country: String, _ genre: String, _ names: [String], language: String = "EN") {
            for name in names {
                let suffix = country == "GB" ? "uk" : country.lowercased()
                let stem = name.filter { $0.isLetter || $0.isNumber }
                list.append(Station(
                    truth: "\(country)/\(language)/\(name)", name: name, country: country, language: language,
                    genre: genre, stationID: "\(stem).\(suffix)"
                ))
            }
        }
        add("US", "Entertainment", [
            "Comedy Central", "A&E", "AMC", "Bravo", "Discovery Channel", "HGTV", "TLC", "Food Network", "History",
            "National Geographic", "Nat Geo Wild", "USA Network", "FX", "FXX", "Paramount Network", "Lifetime"
        ])
        add("US", "Sports", ["ESPN", "ESPN 2", "ESPNU", "Fox Sports 1", "Fox Sports 2", "NFL Network", "Golf Channel"])
        add("US", "News", ["CNN", "Fox News", "MSNBC", "CNBC"])
        add("US", "Movies", ["HBO", "HBO 2", "HBO Comedy", "Starz", "Starz Encore", "HBO East", "HBO West"])
        add("GB", "Entertainment", [
            "BBC One", "BBC Two", "ITV 1", "ITV 2", "Channel 4", "Channel 5", "Film 4", "Sky Atlantic", "Dave", "CBBC",
            "Discovery Channel", "HGTV", "Comedy Central", "Channel 4 +1", "ITV 2 +1"
        ])
        add("GB", "Sports", [
            "Sky Sports Main Event", "Sky Sports News", "Sky Sports F1", "Sky Sports Golf", "TNT Sports 1", "TNT Sports 2"
        ])
        add("CA", "Entertainment", ["CTV Comedy", "Showcase", "HGTV", "Discovery Channel", "W Network", "CP24"])
        add("CA", "Sports", ["TSN 1", "TSN 2", "TSN 3", "Sportsnet One", "Sportsnet Ontario", "Sportsnet Pacific"])
        add("CA", "Sports", ["RDS", "RDS 2", "TVA Sports"], language: "FR")
        add("DE", "Entertainment", ["ProSieben", "RTL", "RTL Zwei", "Sat.1", "VOX", "Das Erste", "ZDF"], language: "DE")
        add("FR", "Entertainment", ["TF1", "France 2", "France 3", "M6", "Canal+", "Canal+ Sport"], language: "FR")
        add("ES", "Entertainment", ["La 1", "La 2", "Antena 3", "Telecinco", "Cuatro"], language: "ES")
        add("IT", "Entertainment", ["Rai 1", "Rai 2", "Canale 5", "Italia 1"], language: "IT")
        for local in [
            ("CBS", "2", "KDKA", "Pittsburgh", "PA"), ("CBS", "2", "WCBS", "New York", "NY"),
            ("CBS", "2", "KCBS", "Los Angeles", "CA"), ("ABC", "7", "WABC", "New York", "NY"),
            ("ABC", "7", "KABC", "Los Angeles", "CA"), ("ABC", "26", "WGNO", "New Orleans", "LA"),
            ("NBC", "4", "WNBC", "New York", "NY"), ("NBC", "5", "WMAQ", "Chicago", "IL"),
            ("FOX", "5", "WNYW", "New York", "NY"), ("FOX", "32", "WFLD", "Chicago", "IL")
        ] {
            list.append(Station(
                truth: "US/EN/\(local.2)", name: "\(local.0) \(local.1) \(local.3)", country: "US", genre: "Locals",
                stationID: "\(local.2).us", affiliate: local
            ))
        }
        return list
    }()

    // MARK: Playlist styles

    private struct Row {
        var name: String
        var groups: [String]
        var guideID: String?
        var country: String?
    }

    private struct Style {
        let id: String
        let heldOut: Bool
        let render: (Station, Int) -> Row
    }

    private static func short(_ country: String) -> String { country == "GB" ? "UK" : country }
    private static func full(_ country: String) -> String {
        [
            "US": "United States", "GB": "United Kingdom", "CA": "Canada", "DE": "Germany", "FR": "France",
            "ES": "Spain", "IT": "Italy"
        ][country] ?? country
    }
    private static func languageName(_ language: String) -> String {
        ["EN": "English", "FR": "French", "DE": "German", "ES": "Spanish", "IT": "Italian"][language] ?? language
    }
    /// Canada's French channels need a language mark in styles that otherwise show only the country.
    private static func marked(_ s: Station) -> String {
        s.country == "CA" && s.language == "FR" ? "CA FR" : short(s.country)
    }
    private static func frenchGroup(_ s: Station) -> String {
        s.country == "CA" && s.language == "FR" ? " French" : ""
    }
    private static func callFirst(_ s: Station) -> String {
        s.affiliate.map { "\($0.network) \($0.number) (\($0.call)) \($0.city)" } ?? s.name
    }
    private static func callLast(_ s: Station) -> String {
        s.affiliate.map { "\($0.network) \($0.number) \($0.city) \($0.state) (\($0.call))" } ?? s.name
    }

    private static let styles: [Style] = [
        Style(id: "colon-code", heldOut: false) { s, i in
            Row(name: "\(marked(s)): \(callFirst(s).uppercased()) \(["HD", "FHD", "4K"][i % 3])",
                groups: ["\(short(s.country))| \(s.genre.uppercased())\(frenchGroup(s).uppercased())"], guideID: s.stationID)
        },
        Style(id: "language-country-bar", heldOut: false) { s, _ in
            Row(name: "\(short(s.country))| \(callLast(s).uppercased()) ᴴᴰ",
                groups: ["\(languageName(s.language).uppercased()) \(short(s.country)) | \(s.genre.uppercased())"])
        },
        Style(id: "package-bar", heldOut: false) { s, _ in
            Row(name: "ZORP| \(callLast(s).uppercased()) ᴿᴬᵂ",
                groups: ["\(languageName(s.language).uppercased()) \(short(s.country)) | ZORP RAW"])
        },
        Style(id: "country-package-hyphen", heldOut: false) { s, _ in
            Row(name: "\(short(s.country))-QUUX| \(callFirst(s)) FHD",
                groups: ["\(languageName(s.language).uppercased()) \(short(s.country)) | QUUX"])
        },
        Style(id: "curated-id", heldOut: false) { s, _ in
            Row(name: "\(callLast(s)) (1080p)", groups: [s.genre], guideID: s.stationID.map { $0 + "@HD" })
        },
        Style(id: "country-name-group", heldOut: false) { s, _ in
            Row(name: "\(callLast(s)) Ⓢ", groups: [full(s.country) + frenchGroup(s)], country: s.country)
        },
        Style(id: "bracket-code", heldOut: true) { s, _ in
            Row(name: "[\(marked(s))] \(callLast(s)) [FHD]", groups: ["\(full(s.country))\(frenchGroup(s)) - \(s.genre)"])
        },
        Style(id: "box-bar", heldOut: false) { s, _ in
            Row(name: "┃\(marked(s))┃ \(callFirst(s).uppercased()) HEVC", groups: ["┃\(short(s.country))┃ \(s.genre.uppercased())"])
        },
        Style(id: "full-name-dash", heldOut: true) { s, _ in
            Row(name: "\(full(s.country))\(frenchGroup(s)) - \(callLast(s)) 1080p", groups: ["TV \(s.genre)"])
        },
        Style(id: "bullet-package", heldOut: true) { s, _ in
            Row(name: "VELTA • \(callFirst(s)) UHD", groups: ["\(short(s.country)) ► \(s.genre)\(frenchGroup(s))"])
        },
        Style(id: "suffix-code", heldOut: true) { s, _ in
            Row(name: "\(callLast(s)) (\(marked(s)))", groups: ["\(s.genre) | \(short(s.country))\(frenchGroup(s))"])
        },
        Style(id: "quality-station-id", heldOut: true) { s, _ in
            let parts = s.stationID?.split(separator: ".").map(String.init) ?? []
            return Row(name: "\(short(s.country)) \u{2605} \(callFirst(s)) HD", groups: ["\(full(s.country))\(frenchGroup(s))"],
                       guideID: parts.count == 2 ? "\(parts[0]).HD.\(parts[1])" : nil)
        },
        Style(id: "flag-emoji", heldOut: true) { s, _ in
            let flag = String(String.UnicodeScalarView(s.country.unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }))
            return Row(name: "\(flag) \(callLast(s)) FHD", groups: ["\(flag) \(s.genre)\(frenchGroup(s))"])
        },
        Style(id: "brace-code", heldOut: true) { s, _ in
            Row(name: "{\(marked(s))} \(callFirst(s)) HD", groups: ["\(s.genre) {\(short(s.country))}"])
        },
        Style(id: "double-dash", heldOut: true) { s, _ in
            Row(name: "\(short(s.country)) - \(s.language) - \(callFirst(s).uppercased()) - FHD", groups: ["General"])
        },
        Style(id: "language-first", heldOut: true) { s, _ in
            Row(name: "\(s.language)/\(short(s.country)): \(callLast(s)) 4K", groups: ["\(languageName(s.language)) / \(full(s.country))"])
        },
        Style(id: "trailing-bar", heldOut: true) { s, _ in
            Row(name: "\(callLast(s)) HD | \(marked(s))", groups: [s.genre])
        }
    ]

    // MARK: Scoring

    private struct Score {
        var truePairs = 0
        var mergedPairs = 0
        var correctPairs = 0
        var falseSamples: [String] = []
        var missedSamples: [String] = []
        /// Wrong by ID, yet the same written name: usually two maintainers' IDs for one channel. Listed apart, never counted as correct.
        var sameNamePairs = 0
        var precision: Double { mergedPairs == 0 ? 1 : Double(correctPairs) / Double(mergedPairs) }
        var recall: Double { truePairs == 0 ? 1 : Double(correctPairs) / Double(truePairs) }

        func line(_ label: String) -> String {
            String(format: "DEDUP_BENCH %@ precision=%.4f recall=%.4f true=%d merged=%d correct=%d sameName=%d differentName=%d",
                   label, precision, recall, truePairs, mergedPairs, correctPairs, sameNamePairs,
                   mergedPairs - correctPairs - sameNamePairs)
        }
    }

    /// Pairwise score over rows from different sources only.
    private func score(_ rows: [LiveTVChannel], truth: [String: String]) -> Score {
        let result = LiveTVDedupSpec.deduplicate(channels: rows)
        var clusterOf: [String: Int] = [:]
        for (index, logical) in result.logicalChannels.enumerated() {
            for channel in logical.backingChannels { clusterOf[channel.id] = index }
        }
        var score = Score()
        func crossPairs(_ group: [LiveTVChannel], _ body: (LiveTVChannel, LiveTVChannel) -> Void) {
            for (index, left) in group.enumerated() {
                for right in group.dropFirst(index + 1) where left.configuredSourceID != right.configuredSourceID { body(left, right) }
            }
        }
        for group in Dictionary(grouping: rows.filter { truth[$0.id] != nil }, by: { truth[$0.id]! }).values {
            crossPairs(group) { left, right in
                score.truePairs += 1
                if clusterOf[left.id] == clusterOf[right.id] { score.correctPairs += 1 }
                else { score.missedSamples.append("\(left.name)  <>  \(right.name)") }
            }
        }
        for logical in result.logicalChannels where logical.backingChannels.count > 1 {
            crossPairs(logical.backingChannels.filter { truth[$0.id] != nil }) { left, right in
                score.mergedPairs += 1
                guard truth[left.id] != truth[right.id] else { return }
                if Self.plainName(left.name) == Self.plainName(right.name) { score.sameNamePairs += 1 }
                else { score.falseSamples.append("\(left.name)  ==  \(right.name)") }
            }
        }
        return score
    }

    /// Deliberately simpler than the matcher's own normalization, so the two do not share mistakes.
    private static func plainName(_ name: String) -> String {
        name.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: "", options: .regularExpression)
            .unicodeScalars.filter { !(0x24B6...0x24E9).contains($0.value) }.map(String.init).joined()
            .replacingOccurrences(of: "&", with: "and")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: #"\s(hd|sd)\s*$"#, with: "", options: .regularExpression)
            .filter { $0.isLetter || $0.isNumber }
    }

    private func report(_ label: String, _ score: Score, samples: Int = 8) {
        print(score.line(label))
        for sample in score.falseSamples.sorted().prefix(samples) { print("DEDUP_BENCH   false  \(sample)") }
        for sample in score.missedSamples.sorted().prefix(samples) { print("DEDUP_BENCH   missed \(sample)") }
    }

    private func render(_ style: Style) -> (rows: [LiveTVChannel], truth: [String: String]) {
        var truth: [String: String] = [:]
        let rows = Self.stations.enumerated().map { index, station in
            let row = style.render(station, index)
            let id = "\(style.id):\(index)"
            truth[id] = station.truth
            return channel(id: id, number: index + 1, source: style.id, row: row)
        }
        return (rows, truth)
    }

    private func channel(id: String, number: Int, source: String, row: Row) -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: number, name: row.name, category: row.groups.first ?? "Live TV", symbol: "tv", accent: 0,
            source: .iptv, tagline: "", guideID: row.guideID, configuredSourceID: source, country: row.country, groups: row.groups
        )
    }

    // MARK: Benchmarks

    func testSyntheticStylesBenchmark() {
        let rendered = Self.styles.map { (style: $0, output: render($0)) }
        var tuned = Score()
        var heldOut = Score()
        for (index, left) in rendered.enumerated() {
            for right in rendered.dropFirst(index + 1) {
                let pair = score(left.output.rows + right.output.rows,
                                 truth: left.output.truth.merging(right.output.truth) { first, _ in first })
                report("pair \(left.style.id) + \(right.style.id)", pair, samples: 3)
                func add(_ total: inout Score) {
                    total.truePairs += pair.truePairs
                    total.mergedPairs += pair.mergedPairs
                    total.correctPairs += pair.correctPairs
                }
                if left.style.heldOut || right.style.heldOut { add(&heldOut) } else { add(&tuned) }
            }
        }
        print(tuned.line("TOTAL tuned"))
        print(heldOut.line("TOTAL held-out"))
        XCTAssertGreaterThan(tuned.truePairs, 0)
        XCTAssertGreaterThan(heldOut.truePairs, 0)
    }

    /// Opt-in: replays playlists captured by `tools/iptv-playlist-corpus.py`, using their station IDs as the answer key.
    /// The key is imperfect (maintainers name IDs differently), so read the samples before trusting a small change.
    func testPublicPlaylistBenchmark() throws {
        let corpus = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/iptv-playlist-corpus", isDirectory: true)
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: corpus.appendingPathComponent("manifest.json").path),
            "Run tools/iptv-playlist-corpus.py to capture the public playlists."
        )
        func load(_ label: String) throws -> [LiveTVChannel] {
            try LiveTVDedupSpec.loadProviderInput(
                label: label, url: corpus.appendingPathComponent(label + ".m3u8"), lineup: nil).channels
        }
        for (left, right) in [("free-tv", "iptv-org-all"), ("kodinerds", "iptv-org-de")] {
            let rows = try load(left) + load(right)
            var truth: [String: String] = [:]
            for row in rows { truth[row.id] = Self.answerKey(row.guideID) }
            report("public \(left) + \(right) ids-visible", score(rows, truth: truth))
            report("public \(left) + \(right) ids-hidden", score(rows.map { hidingID($0) }, truth: truth), samples: 25)
        }
    }

    /// FAST lists have opaque IDs and no country, so there is no answer key: this reports how many names two lists share
    /// exactly and how many of those the matcher joined. It uses the captured public lists when
    /// `PLOZZ_PUBLIC_PLAYLISTS_DIR` points at them, otherwise generated lists of the same sizes.
    func testFastPlaylistBenchmark() throws {
        let labels = ["plex_us", "plutotv_us", "samsungtvplus_us", "roku_all", "tubi_all"]
        let directory = ProcessInfo.processInfo.environment["PLOZZ_PUBLIC_PLAYLISTS_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        if directory == nil { try writeGeneratedFastLists(labels, to: scratch) }
        let fixtures = directory.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? scratch
        let lists = try labels.map {
            try LiveTVDedupSpec.loadProviderInput(label: $0, url: fixtures.appendingPathComponent($0 + ".m3u"), lineup: nil).channels
        }
        XCTAssertEqual(lists.map(\.count), Self.fastListSizes)
        for (index, left) in lists.enumerated() {
            for (offset, right) in lists.enumerated().dropFirst(index + 1) {
                let rows = left + right
                let truth = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.name.lowercased()) })
                let result = score(rows, truth: truth)
                report("fast \(labels[index]) + \(labels[offset])", result, samples: 5)
                if directory == nil {
                    // Every generated list is a prefix of one name sequence, so the shorter list is wholly shared.
                    XCTAssertEqual(result.truePairs, min(left.count, right.count))
                }
            }
        }
    }

    private static let fastListSizes = [705, 464, 590, 255, 176]

    private func writeGeneratedFastLists(_ labels: [String], to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let first = ["Amber", "Birch", "Cobalt", "Dune", "Ember", "Fjord", "Garnet", "Harbor", "Indigo", "Juniper",
                     "Kestrel", "Lagoon", "Meadow", "Nimbus", "Onyx", "Prairie", "Quartz", "Ridge", "Summit", "Tundra",
                     "Umber", "Valley", "Willow", "Yarrow", "Zephyr", "Basalt", "Cinder", "Delta"]
        let second = ["Action", "Bakery", "Comedy", "Drama", "Explorer", "Family", "Gardens", "History", "Island",
                      "Jazz", "Kitchen", "Legends", "Mystery", "Nature", "Outdoors", "Puzzles", "Quest", "Rewind",
                      "Stories", "Travel", "Voyage", "Western", "Cinema", "Sports", "News", "Science"]
        for (label, size) in zip(labels, Self.fastListSizes) {
            var text = "#EXTM3U\n"
            for row in 0..<size {
                let name = "\(first[row % first.count]) \(second[(row / first.count) % second.count])"
                text += "#EXTINF:-1 tvg-id=\"\(label)-\(row)\" group-title=\"\(second[row % 12])\",\(name)\n"
                    + "https://fixture.invalid/\(label)/\(row).m3u8\n"
            }
            try Data(text.utf8).write(to: directory.appendingPathComponent(label + ".m3u"))
        }
    }

    private func hidingID(_ row: LiveTVChannel) -> LiveTVChannel {
        // The country stays: the ID's suffix is often the only place these lists state it.
        let suffix = row.guideID?.split(separator: "@").first?.split(separator: ".").last.map { $0.uppercased() }
        let country = row.country ?? suffix.flatMap { $0.count == 2 ? ($0 == "UK" ? "GB" : $0) : nil }
        return channel(
            id: row.id, number: row.number, source: row.configuredSourceID ?? "",
            row: Row(name: row.name, groups: row.categories, country: country)
        )
    }

    /// `CNN.us@HD` and `CNN.us` are one channel; a non-quality feed (`HBO.us@West`) is its own.
    private static func answerKey(_ guideID: String?) -> String? {
        guard let guideID, !guideID.isEmpty else { return nil }
        let parts = guideID.lowercased().split(separator: "@", maxSplits: 1).map(String.init)
        guard let base = parts.first, base.contains(".") else { return nil }
        guard parts.count == 2, !["sd", "hd", "fhd", "uhd", "4k"].contains(parts[1]) else { return base }
        return base + "@" + parts[1]
    }
}
