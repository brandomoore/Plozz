import Foundation
@testable import MetadataKit
import XCTest
@testable import FeatureLiveTVCore

/// How the app reads real playlists: what loads, which country and kind each row gets, the name shown, and where its logo comes
/// from. Skipped unless `PLOZZ_DEDUP_SOURCES` (as `LiveTVMultiProviderReplayTests`) and `PLOZZ_PLAYLIST_ROWS`, a private output
/// directory, are set. `PLOZZ_TMDB_NETWORKS` (TMDB's keyless network export) adds the logo column. Rows hold names, groups and
/// guide ids only, never a URL. Run through `tools/run-tests.sh` with the variables exported as `TEST_RUNNER_PLOZZ_…`.
@MainActor
final class LiveTVPrivatePlaylistReportTests: XCTestCase {
    private func environment(_ name: String) -> String? {
        ProcessInfo.processInfo.environment[name] ?? ProcessInfo.processInfo.environment["TEST_RUNNER_" + name]
    }

    func testReportHowRealPlaylistsAreRead() throws {
        guard let sources = environment("PLOZZ_DEDUP_SOURCES"), let output = environment("PLOZZ_PLAYLIST_ROWS") else {
            throw XCTSkip("Set PLOZZ_DEDUP_SOURCES and PLOZZ_PLAYLIST_ROWS to report on real playlists.")
        }
        let networks = try environment("PLOZZ_TMDB_NETWORKS").map(LiveTVLogoMatchEvaluator.loadNetworks) ?? []
        for source in sources.split(separator: ",") {
            let parts = source.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let input: LiveTVDedupSpec.ProviderInput
            do {
                input = try LiveTVDedupSpec.loadProviderInput(label: parts[0], url: URL(fileURLWithPath: parts[1]), lineup: nil)
            } catch {
                print("PLAYLIST_REPORT source=\(parts[0]) failed=\(error)")
                continue
            }
            try report(input.channels, label: parts[0], networks: networks, output: URL(fileURLWithPath: output, isDirectory: true))
        }
    }

    private func report(
        _ channels: [LiveTVChannel], label: String, networks: [TMDbNetworkEntry], output: URL
    ) throws {
        let kept = Set(LiveTVLineupFilter.apply(.canadaUSAndUK, to: channels).kept.map(\.id))
        let model = LiveTVModel(channels: channels)
        let logos = networks.isEmpty ? [] : LiveTVLogoMatchEvaluator.evaluate(
            rows: channels.map { .init(name: $0.name, groups: $0.categories, logoKey: nil, hasLogo: false, guideID: $0.guideID, country: $0.country) },
            inputs: .init(networks: networks)).results
        var labels = LiveTVChannelLabelParser(channels: channels)
        var classifier = LiveTVLineupClassifier()
        var lines = ["name\tgroup\tguideID\tplacement\tkept\tplaceholder\tevent\tkind\tshown\tparsedName\tparsedCountry\tlogo\tlogoName"]
        for (index, channel) in channels.enumerated() {
            let groups = channel.categories
            let reading = labels.read(channel)
            let event = LiveTVEventSlotClassifier.classify(name: channel.name, groups: groups)
            let fields: [String] = [
                channel.name, groups.first ?? "", channel.guideID ?? "", "\(classifier.placement(of: channel))",
                kept.contains(channel.id) ? "1" : "0",
                LiveTVPlaceholder.isPlaceholder(name: channel.name, groups: groups, eventGroups: groups) ? "1" : "0",
                event.map { $0.isIdle ? "idle" : "live" } ?? "",
                LiveTVChannelKind.classify(name: channel.name, groups: groups).rawValue,
                model.channel(id: channel.id)?.name ?? "", reading.name, reading.country ?? "",
                logos.isEmpty ? "" : logos[index].layer.rawValue, logos.isEmpty ? "" : logos[index].matchedName ?? ""
            ]
            lines.append(fields.map {
                $0.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
            }.joined(separator: "\t"))
        }
        let text = lines.joined(separator: "\n")
        XCTAssertFalse(text.contains("://"), "A report must never contain a URL.")
        let file = output.appendingPathComponent("\(label).tsv")
        try text.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        print("PLAYLIST_REPORT source=\(label) rows=\(channels.count) kept=\(kept.count)")
    }
}
