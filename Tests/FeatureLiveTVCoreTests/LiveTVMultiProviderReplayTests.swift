import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// Synthetic replay tests and the opt-in local NorthTV M3U + WestTV audit test.
///
/// Ordinary test runs execute the deterministic synthetic NorthTV + WestTV fixture tests
/// with zero network access and verify strict secret redaction in audit reports.
///
/// To evaluate real local NorthTV M3U and WestTV exports, pass either:
/// - Environment variables (plain or `TEST_RUNNER_` prefixed for `xcodebuild`):
///   - `PLOZZ_DEDUP_SOURCES="westtv=/path/to/westtv.m3u,northtv=/path/to/northtv.m3u"`
///     (accepts `.m3u`/`.m3u8`, `LiveTVGuideSnapshot` directory or `.jsonl`, Xtream `.json`, or `.tsv`)
///   - `PLOZZ_DEDUP_LINEUP="standard"` (default: CA/US/GB) or `"all"`
///   - `PLOZZ_DEDUP_REPORT="/path/to/report.md"` (optional; also writes `.json` sibling)
/// - Or place a manifest at `.build/multi-provider-dedup/manifest.json`.
@MainActor
final class LiveTVMultiProviderReplayTests: XCTestCase {
    private var tempDirectory: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("multi-provider-replay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    // MARK: - Deterministic Synthetic Replay Tests (Always Run)

    func testSyntheticNorthTVM3UAndWestTVSnapshotReplayAndSecretRedaction() throws {
        // 1. NorthTV-style M3U playlist with credentials in URLs (must never leak into reports).
        let northtvURL = tempDirectory.appendingPathComponent("northtv.m3u")
        let northtvM3U = """
        #EXTM3U
        #EXTINF:-1 tvg-id="TSN1.ca" group-title="CA| Sports",CA EN: TSN 1 HD
        https://northtv-secret.example/live/alice/supersecretpass/101.m3u8?token=tok_northtv_999
        #EXTINF:-1 tvg-id="ESPN.us" group-title="US| Sports",US: ESPN (1080p)
        https://northtv-secret.example/live/alice/supersecretpass/102.m3u8?token=tok_northtv_999
        #EXTINF:-1 tvg-id="CBCNews.ca" group-title="CA| News",CA EN: CBC News Network HD
        https://northtv-secret.example/live/alice/supersecretpass/103.m3u8?token=tok_northtv_999
        #EXTINF:-1 group-title="US| Lifestyle",US: HGTV HD
        https://northtv-secret.example/live/alice/supersecretpass/104.m3u8?token=tok_northtv_999
        #EXTINF:-1 group-title="CA| Sports",#### CANADA SPORTS ####
        https://northtv-secret.example/live/alice/supersecretpass/999.m3u8
        """
        try northtvM3U.write(to: northtvURL, atomically: true, encoding: .utf8)

        // 2. WestTV-style Xtream JSON export with quality variants, overlap, and a different-country HGTV.
        let westtvURL = tempDirectory.appendingPathComponent("westtv.json")
        let westtvRows: [[String: Any]] = [
            ["stream_id": 1, "num": 1, "name": "CA EN: TSN 1 4K HDR 60FPS", "category_name": "CA| 4K SPORTS", "epg_channel_id": "TSN1.ca"],
            ["stream_id": 2, "num": 2, "name": "CA EN: TSN 1 HD BK", "category_name": "CA| BACKUP", "epg_channel_id": "TSN1.ca"],
            ["stream_id": 3, "num": 3, "name": "US: ESPN ᴿᴬᵂ ⁶⁰ᶠᵖˢ", "category_name": "US| SPORTS RAW", "epg_channel_id": "ESPN.us"],
            ["stream_id": 4, "num": 4, "name": "CA: HGTV HD", "category_name": "CA| LIFESTYLE", "epg_channel_id": ""],
            ["stream_id": 5, "num": 5, "name": "UK: BBC One HD", "category_name": "UK| ENTERTAINMENT", "epg_channel_id": "BBCOne.uk"]
        ]
        let westtvData = try JSONSerialization.data(withJSONObject: westtvRows, options: [.sortedKeys])
        try westtvData.write(to: westtvURL)

        let northtvInput = try LiveTVDedupSpec.loadProviderInput(label: "northtv", url: northtvURL, lineup: .canadaUSAndUK)
        let westtvInput = try LiveTVDedupSpec.loadProviderInput(label: "westtv", url: westtvURL, lineup: .canadaUSAndUK)

        XCTAssertEqual(northtvInput.rawCount, 5)
        XCTAssertEqual(northtvInput.placeholderCount, 1)
        XCTAssertEqual(northtvInput.channels.count, 4)
        XCTAssertEqual(westtvInput.channels.count, 5)

        let (evaluation, report) = LiveTVDedupSpec.buildAuditReport(
            inputs: [westtvInput, northtvInput],
            settings: .init(providerPriority: ["westtv", "northtv"]),
            now: now
        )

        // 9 kept rows across NorthTV (4) + WestTV (5):
        // - TSN 1 merges 2 rows (XQ 4K + NorthTV HD) -> 1 cross-provider cluster; XQ BK stays its own row (1)
        // - ESPN merges 2 rows (XQ RAW + NorthTV 1080p) -> 1 cross-provider cluster
        // - CBC News Network -> NorthTV unique (1)
        // - US HGTV vs CA HGTV -> kept apart (2), flagged as near-miss with reason country(CA vs US)
        // - UK BBC One -> WestTV unique (1)
        // Total logical channels = 7!
        XCTAssertEqual(report.totalRawKept, 9)
        XCTAssertEqual(report.totalLogical, 7)
        XCTAssertEqual(report.collapsedRows, 2)
        XCTAssertEqual(report.crossProviderClusters, 2)
        XCTAssertEqual(report.hybridClusters, 0)
        XCTAssertEqual(report.withinProviderOnlyClusters, 0)
        XCTAssertEqual(report.uniqueByProvider["northtv"], 2)
        XCTAssertEqual(report.uniqueByProvider["westtv"], 3)

        let hgtvMiss = try XCTUnwrap(report.nearMisses.first { $0.baseName == "hgtv" })
        XCTAssertTrue(hgtvMiss.reason.contains("country("), "Expected country separation reason, got: \(hgtvMiss.reason)")

        // Verify strict secret redaction across both Markdown and JSON reports.
        let markdown = report.markdown()
        let encodedJSON = try String(decoding: LiveTVGuideSnapshot.makeEncoder().encode(report), as: UTF8.self)
        for text in [markdown, encodedJSON] {
            for forbidden in ["northtv-secret", "supersecretpass", "tok_northtv_999", "https://", "http://"] {
                XCTAssertFalse(text.lowercased().contains(forbidden), "Audit report must never contain \(forbidden)")
            }
        }

        // Verify no cluster violated safety invariants.
        assertSafetyInvariants(evaluation.logicalChannels)
    }

    func testSnapshotDirectoryInputLoadsChannelsAndProgramsForEPGUplift() throws {
        let snapshotDir = tempDirectory.appendingPathComponent("northtv-snapshot", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)

        let encoder = LiveTVGuideSnapshot.makeEncoder()
        let channelRow = LiveTVGuideSnapshot.Channel(
            stableID: "north-tsn1", number: "10", name: "CA: TSN 1 HD",
            groups: ["CA| Sports"], epgID: "TSN1.ca", tvgName: "TSN 1",
            country: "CA", kind: "linear", isRadio: false, isAdult: false
        )
        let channelLine = try String(decoding: encoder.encode(channelRow), as: UTF8.self)
        try channelLine.write(
            to: snapshotDir.appendingPathComponent(LiveTVGuideSnapshot.channelsFileName),
            atomically: true, encoding: .utf8
        )

        let programmeRow = LiveTVGuideSnapshot.GuideRecord(
            type: "programme", channel: "north-tsn1",
            start: now.addingTimeInterval(-300), end: now.addingTimeInterval(3_300),
            title: "SportsCentre Live"
        )
        let guideLine = try String(decoding: encoder.encode(programmeRow), as: UTF8.self)
        try guideLine.write(
            to: snapshotDir.appendingPathComponent(LiveTVGuideSnapshot.guideFileName),
            atomically: true, encoding: .utf8
        )

        let westtvTSV = tempDirectory.appendingPathComponent("westtv.tsv")
        try "1\tCA EN: TSN 1 4K\tCA| 4K SPORTS\tTSN1.ca\n".write(to: westtvTSV, atomically: true, encoding: .utf8)

        let northtv = try LiveTVDedupSpec.loadProviderInput(label: "northtv", url: snapshotDir, lineup: .canadaUSAndUK)
        let westtv = try LiveTVDedupSpec.loadProviderInput(label: "westtv", url: westtvTSV, lineup: .canadaUSAndUK)

        let (evaluation, report) = LiveTVDedupSpec.buildAuditReport(inputs: [westtv, northtv], now: now)
        XCTAssertEqual(report.totalLogical, 1)
        XCTAssertEqual(report.epgUpliftedCount, 1)
        XCTAssertEqual(evaluation.logicalChannels[0].primary.configuredSourceID, "westtv")
        XCTAssertEqual(evaluation.logicalChannels[0].programs.map(\.title), ["SportsCentre Live"])
    }

    func testXtreamDirectoryJoinsSiblingLiveCategoriesJSON() throws {
        let xtreamDir = tempDirectory.appendingPathComponent("xtream-export", isDirectory: true)
        try FileManager.default.createDirectory(at: xtreamDir, withIntermediateDirectories: true)

        let categories: [[String: Any]] = [
            ["category_id": "10", "category_name": "CANADA | ENGLISH", "parent_id": 0],
            ["category_id": "20", "category_name": "US| SPORTS", "parent_id": 0]
        ]
        let streams: [[String: Any]] = [
            ["stream_id": 101, "num": 1, "name": "CA| TSN 1 HD", "category_id": "10", "category_ids": [10], "epg_channel_id": "TSN1.ca", "stream_type": "live"],
            ["stream_id": 102, "num": 2, "name": "US: ESPN HD", "category_id": "20", "category_ids": [20], "epg_channel_id": "ESPN.us", "stream_type": "live"]
        ]
        try JSONSerialization.data(withJSONObject: categories).write(to: xtreamDir.appendingPathComponent("get_live_categories.json"))
        try JSONSerialization.data(withJSONObject: streams).write(to: xtreamDir.appendingPathComponent("get_live_streams.json"))

        let input = try LiveTVDedupSpec.loadProviderInput(label: "northtv", url: xtreamDir, lineup: .canadaUSAndUK)
        XCTAssertEqual(input.channels.count, 2)
        XCTAssertEqual(input.channels[0].groups, ["CANADA | ENGLISH"])
        XCTAssertEqual(input.channels[1].groups, ["US| SPORTS"])
    }

    // MARK: - Opt-In Real Local Provider Replay (NorthTV M3U + WestTV + N Providers)

    func testReplayOptInLocalMultiProviderCorpus() throws {
        let specs = try resolveOptInProviderSpecs()
        guard specs.count >= 2 else {
            throw XCTSkip(
                "Opt-in local multi-provider replay: set PLOZZ_DEDUP_SOURCES=\"westtv=/path/to/westtv.m3u,northtv=/path/to/northtv.m3u\" "
                    + "(or create .build/multi-provider-dedup/manifest.json). No network is used."
            )
        }

        let lineupMode = environment("PLOZZ_DEDUP_LINEUP")?.lowercased() ?? "standard"
        let lineup: LiveTVLineup? = lineupMode == "all" ? nil : .canadaUSAndUK

        let inputs = try specs.map { spec in
            try LiveTVDedupSpec.loadProviderInput(label: spec.label, url: spec.url, lineup: lineup)
        }
        let (evaluation, report) = LiveTVDedupSpec.buildAuditReport(
            inputs: inputs,
            settings: .init(providerPriority: specs.map(\.label)),
            now: now
        )

        assertSafetyInvariants(evaluation.logicalChannels)

        let markdown = report.markdown()
        let jsonData = try LiveTVGuideSnapshot.makeEncoder().encode(report)
        let jsonText = String(decoding: jsonData, as: UTF8.self)
        for text in [markdown, jsonText] {
            XCTAssertFalse(text.contains("://"), "Real-provider audit report must never contain URLs.")
        }

        if let reportPath = environment("PLOZZ_DEDUP_REPORT"), !reportPath.isEmpty {
            let mdURL = URL(fileURLWithPath: reportPath)
            try FileManager.default.createDirectory(
                at: mdURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try markdown.write(to: mdURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mdURL.path)

            let jsonURL = mdURL.deletingPathExtension().appendingPathExtension("json")
            try jsonData.write(to: jsonURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: jsonURL.path)
            print("DEDUP_AUDIT report=\(mdURL.path)")
        }

        // Every row with its cluster, for checking merges in bulk. Names only: no URLs, IDs or credentials.
        if let rowsPath = environment("PLOZZ_DEDUP_ROWS"), !rowsPath.isEmpty {
            var lines: [String] = []
            for (index, logical) in evaluation.logicalChannels.enumerated() {
                for channel in logical.backingChannels {
                    let kind = channel.eventSlot != nil ? "event" : "\(LiveTVChannelKind.classify(name: channel.name, groups: channel.categories))"
                    lines.append([
                        "\(index)", channel.configuredSourceID ?? "", kind,
                        LiveTVGuideSnapshot.clean(channel.name), channel.categories.first ?? ""
                    ].map { $0.replacingOccurrences(of: "\t", with: " ") }.joined(separator: "\t"))
                }
            }
            try lines.joined(separator: "\n").write(toFile: rowsPath, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rowsPath)
        }
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = LiveTVDedupSpec.deduplicate(channels: inputs.flatMap(\.channels)) }
        print("DEDUP_AUDIT seconds=\(elapsed)")

        print(
            "DEDUP_AUDIT providers=\(inputs.count) kept=\(report.totalRawKept) logical=\(report.totalLogical) "
                + "collapsed=\(report.collapsedRows) crossProvider=\(report.crossProviderClusters) "
                + "withinProvider=\(report.withinProviderOnlyClusters) epgUplifted=\(report.epgUpliftedCount)"
        )
        XCTAssertGreaterThan(report.totalRawKept, 0)
        XCTAssertLessThanOrEqual(report.totalLogical, report.totalRawKept)
    }

    // MARK: - Helpers

    private struct LocalProviderSpec {
        let label: String
        let url: URL
    }

    private func environment(_ name: String) -> String? {
        ProcessInfo.processInfo.environment[name]
            ?? ProcessInfo.processInfo.environment["TEST_RUNNER_" + name]
    }

    private func resolveOptInProviderSpecs() throws -> [LocalProviderSpec] {
        if let raw = environment("PLOZZ_DEDUP_SOURCES"), !raw.isEmpty {
            return raw.split(separator: ",").compactMap { entry -> LocalProviderSpec? in
                let parts = entry.split(separator: "=", maxSplits: 1)
                guard parts.count == 2 else { return nil }
                let label = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let path = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty, !path.isEmpty else { return nil }
                return LocalProviderSpec(label: label, url: URL(fileURLWithPath: path))
            }
        }

        let corpusRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/multi-provider-dedup", isDirectory: true)
        let manifestURL = corpusRoot.appendingPathComponent("manifest.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return [] }

        struct Manifest: Decodable {
            struct Source: Decodable { let label: String; let path: String }
            let sources: [Source]
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        return manifest.sources.map { source in
            let url = source.path.hasPrefix("/")
                ? URL(fileURLWithPath: source.path)
                : corpusRoot.appendingPathComponent(source.path)
            return LocalProviderSpec(label: source.label, url: url)
        }
    }

    /// Safety invariants that must hold on every merged cluster, synthetic or real-provider.
    private func assertSafetyInvariants(_ clusters: [LiveTVDedupSpec.LogicalChannel]) {
        XCTAssertEqual(Set(clusters.map(\.id)).count, clusters.count, "Logical channel IDs must be unique.")
        var classifier = LiveTVLineupClassifier()
        for cluster in clusters where cluster.isCollapsed {
            var countries = Set<String>()
            var kinds = Set<LiveTVChannelKind>()
            var adultFlags = Set<Bool>()
            for channel in cluster.backingChannels {
                let placement = classifier.placement(of: channel)
                // Only the provider's own country or group is authoritative: `CA|` in a US group is California.
                let placementRule = classifier.lastRule
                adultFlags.insert(placement == .adult)
                let kind = channel.symbol == "radio"
                    ? LiveTVChannelKind.radio
                    : LiveTVChannelKind.classify(name: channel.name, groups: channel.categories)
                kinds.insert(kind)
                // A 24/7 loop is its show, whichever country's section lists it. Everything else must stay in one country.
                if kind != .showLoop, case .country(let code) = placement, !placementRule.hasPrefix("name-prefix") { countries.insert(code) }
            }
            XCTAssertLessThanOrEqual(
                countries.count, 1,
                "Cluster \(cluster.id) mixed countries \(countries): \(cluster.backingChannels.map(\.name))"
            )
            XCTAssertEqual(
                adultFlags.count, 1,
                "Cluster \(cluster.id) mixed adult and non-adult rows."
            )
            XCTAssertFalse(
                kinds.contains(.radio) || kinds.contains(.event) || kinds.contains(.sectionMarker),
                "Cluster \(cluster.id) collapsed non-mergeable kind \(kinds)."
            )
            XCTAssertEqual(cluster.backingChannels.first?.id, cluster.primary.id)
        }
    }
}
