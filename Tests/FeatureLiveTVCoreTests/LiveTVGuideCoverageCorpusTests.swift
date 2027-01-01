import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// Developer-only entry point. Ordinary test runs never acquire live inputs.
final class LiveTVGuideCoverageCorpusTests: XCTestCase {
    private typealias Audit = LiveTVGuideCoverageAudit

    func testReplayOptInOfflineCorpus() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/guide-coverage-audit")
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("manifest.json").path) else {
            throw XCTSkip("No offline guide corpus. See docs/guide-coverage-audit.md; no network is used.")
        }
        let result = try Self.replay(root: root)
        let output = try Self.write(result, root: root)
        print("GUIDE_COVERAGE streams=\(result.audit.summary.streams) current=\(result.audit.summary.withCurrentListings) unresolved=\(result.audit.summary.unresolvedMissingNow)")
        print("GUIDE_COVERAGE report=\(output.path)")
    }

    func testReplayOptInProviderGuideSearchCorpus() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/guide-coverage-audit")
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("provider-search-manifest.json").path) else {
            throw XCTSkip("No captured manual-search corpus; no network is used.")
        }
        struct Input: Decodable { let evaluatedAt: Date; let guide: Snapshot; let queries: Snapshot }
        struct Query: Decodable { let ordinal: Int; let query: String }
        struct Row: Encodable { let ordinal: Int; let candidateStationKeys: [String] }
        struct Report: Encodable { let inputSHA256: String; let queries: Int; let withCandidates: Int; let rows: [Row] }
        let raw = try Self.localData(file: "provider-search-manifest.json", root: root, maximum: 1_048_576)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let input = try decoder.decode(Input.self, from: raw)
        let queries = try decoder.decode([Query].self, from: Self.verified(input.queries, root: root, maximum: 1_048_576))
        guard queries.count <= 10_000, Set(queries.map(\.ordinal)).count == queries.count else {
            throw InputError.invalidSnapshot
        }
        let guide = try Self.verified(input.guide, root: root, maximum: 256 * 1_024 * 1_024)
        let fixture = try CacheFixture()
        defer { fixture.removeOwnedFiles() }
        _ = try await fixture.cache.importGuide(
            data: guide, sourceID: "local-guide", channels: [], provider: nil,
            now: input.evaluatedAt, preferredLanguage: nil
        )
        var rows: [Row] = []
        for query in queries {
            try Task.checkCancellation()
            let options = try await fixture.cache.guideChannels(sourceID: "local-guide", query: query.query)
            rows.append(Row(ordinal: query.ordinal, candidateStationKeys: options.map {
                Audit.fingerprint(Data(("local-guide\u{0}" + $0.id).utf8))
            }))
        }
        let report = Report(inputSHA256: Audit.fingerprint(raw), queries: queries.count,
                            withCandidates: rows.filter { !$0.candidateStationKeys.isEmpty }.count, rows: rows)
        let directory = root.appendingPathComponent("reports/search-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                              attributes: [.posixPermissions: 0o700])
        let output = directory.appendingPathComponent("report.json")
        try Self.encode(report).write(to: output)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
        print("GUIDE_SEARCH queries=\(report.queries) withCandidates=\(report.withCandidates) report=\(output.path)")
    }

    func testSyntheticCanadianPlaylistReplayWritesDeterministicPrivateReports() throws {
        let root = try fixture()
        let first = try Self.replay(root: root)
        let second = try Self.replay(root: root)
        XCTAssertEqual(try Self.encode(first), try Self.encode(second))
        XCTAssertEqual(first.market, "CA")
        XCTAssertEqual(first.lineup.entryCount, 3)
        XCTAssertEqual(first.lineup.skippedEntryCount, 0)
        XCTAssertEqual(first.audit.summary.withCurrentListings, 1)
        XCTAssertEqual(first.audit.summary.unresolvedMissingNow, 2)
        XCTAssertEqual(first.audit.channels.map { $0.sources[0].outcome }, [.listings, .matchedNoListings, .unmatched])
        let output = try Self.write(first, root: root)
        let written = try Data(contentsOf: output.appendingPathComponent("report.json"))
        XCTAssertEqual(written, try Self.encode(first))
        let markdown = try String(contentsOf: output.appendingPathComponent("report.md"), encoding: .utf8)
        XCTAssertTrue(markdown.contains("Missing current listings"))
        XCTAssertFalse(String(decoding: written, as: UTF8.self).contains("private-token"))
        XCTAssertFalse(String(decoding: written, as: UTF8.self).contains("https://"))
        let attributes = try FileManager.default.attributesOfItem(atPath: output.appendingPathComponent("report.json").path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testProviderLineupReplayUsesExplicitSameAccountPolicy() throws {
        let root = try fixture()
        let inventory = Data("""
        [{"id":"native:7","name":"Maple Toronto HD","guideID":" toronto.ca ","country":"CA","language":"en"}]
        """.utf8)
        try inventory.write(to: root.appendingPathComponent("channels.json"))
        try changeManifest(root) { manifest in
            var lineup = try XCTUnwrap(manifest["lineup"] as? [String: Any])
            lineup["kind"] = "channels"
            lineup["snapshot"] = self.snapshot("channels.json", inventory)
            manifest["lineup"] = lineup
            var sources = try XCTUnwrap(manifest["sources"] as? [[String: Any]])
            sources[0]["matchingPolicy"] = "sameAccount"
            manifest["sources"] = sources
        }
        let report = try Self.replay(root: root)
        XCTAssertEqual(report.audit.summary.streams, 1)
        XCTAssertEqual(report.audit.summary.withCurrentListings, 1)
        XCTAssertEqual(report.audit.sources[0].matchingPolicy, .sameAccount)
    }

    func testTamperedMissingOversizedAndLinkedSnapshotsFailClosed() throws {
        for mutation in ["hash", "missing", "size", "traversal", "symlink"] {
            let root = try fixture()
            switch mutation {
            case "hash": try Data("tampered".utf8).write(to: root.appendingPathComponent("lineup.m3u"))
            case "missing": try FileManager.default.removeItem(at: root.appendingPathComponent("lineup.m3u"))
            case "symlink":
                try FileManager.default.moveItem(at: root.appendingPathComponent("lineup.m3u"), to: root.appendingPathComponent("other.m3u"))
                try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("lineup.m3u").path, withDestinationPath: "other.m3u")
            default:
                try changeManifest(root) { manifest in
                    var lineup = try XCTUnwrap(manifest["lineup"] as? [String: Any])
                    var reference = try XCTUnwrap(lineup["snapshot"] as? [String: Any])
                    if mutation == "size" { reference["bytes"] = 1_000_000_000 }
                    else { reference["file"] = "../lineup.m3u" }
                    lineup["snapshot"] = reference
                    manifest["lineup"] = lineup
                }
            }
            XCTAssertThrowsError(try Self.replay(root: root), mutation)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("reports").path))
        }
    }

    func testFailedAndUncapturedSourcesAreRecordedNotDropped() throws {
        let root = try fixture()
        try changeManifest(root) { manifest in
            manifest["sources"] = [
                ["id": "provider", "state": "failed", "failure": "rateLimited", "capturedAt": "2026-01-01T00:00:00Z", "matchingPolicy": "sameAccount"],
                ["id": "pending", "state": "notCaptured", "matchingPolicy": "independent"]
            ]
        }
        let report = try Self.replay(root: root)
        XCTAssertEqual(report.audit.summary.incompleteEvidence, 3)
        XCTAssertEqual(report.audit.sources[0].failure, .rateLimited)
        XCTAssertEqual(report.audit.channels[0].sources.map(\.outcome), [.failed, .notCaptured])
    }

    func testCombinedSnapshotBudgetRejectsOversizedManifest() throws {
        let root = try fixture()
        try changeManifest(root) { manifest in
            manifest["sources"] = (1...2).map { index -> [String: Any] in
                ["id": "guide-\(index)", "state": "captured", "capturedAt": "2026-01-01T00:00:00Z",
                 "matchingPolicy": "independent", "snapshot": [
                    "file": "missing-\(index).xml", "bytes": 134_217_729,
                    "sha256": String(repeating: "0", count: 64)
                 ]]
            }
        }
        XCTAssertThrowsError(try Self.replay(root: root)) { error in
            XCTAssertEqual(error as? InputError, .snapshotBudget, "Reject the aggregate before opening any snapshot")
        }
    }

    func testContradictorySourceReceiptIsNotAcceptedAsCapturedEvidence() throws {
        let root = try fixture()
        try changeManifest(root) { manifest in
            var sources = try XCTUnwrap(manifest["sources"] as? [[String: Any]])
            sources[0]["failure"] = "authentication"
            manifest["sources"] = sources
        }
        XCTAssertThrowsError(try Self.replay(root: root))
    }

    private struct Snapshot: Codable {
        let file: String
        let bytes: Int
        let sha256: String
    }

    private struct Manifest: Decodable {
        let schemaVersion: Int
        let evaluatedAt: Date
        let market: String
        let preferredLanguage: String?
        let lineup: Lineup
        let sources: [Source]

        struct Lineup: Decodable {
            let kind: Kind
            let capturedAt: Date
            let snapshot: Snapshot
            let baseURL: URL?
            enum Kind: String, Codable { case playlist, channels }
        }

        struct Source: Decodable {
            let id: String
            let state: State
            let capturedAt: Date?
            let snapshot: Snapshot?
            let failure: Audit.Failure?
            let matchingPolicy: Audit.MatchingPolicy
            let provider: LiveTVGuideProvider?
            enum State: String, Decodable { case captured, failed, notCaptured }
        }
    }

    private struct Channel: Decodable {
        let id: String
        let name: String
        let guideID: String?
        let guideName: String?
        let country: String?
        let language: String?
        let streamURL: URL?

        var channel: LiveTVChannel {
            LiveTVChannel(
                id: id, number: 0, name: name, category: "Audit", symbol: "tv", accent: 0,
                source: .iptv, tagline: "", streamURL: streamURL, guideID: guideID,
                guideName: guideName, language: language, country: country
            )
        }
    }

    private struct Replay: Codable {
        let manifestSHA256: String
        let market: String
        let lineup: LineupReceipt
        let audit: Audit.Report
    }

    private struct LineupReceipt: Codable {
        let kind: Manifest.Lineup.Kind
        let capturedAt: Date
        let sha256: String
        let bytes: Int
        let entryCount: Int
        let skippedEntryCount: Int
    }

    private enum InputError: Error, Equatable { case invalidSnapshot, snapshotBudget }

    private static func replay(root: URL) throws -> Replay {
        do {
            let raw = try localData(file: "manifest.json", root: root, maximum: 1_048_576)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let manifest = try decoder.decode(Manifest.self, from: raw)
            guard manifest.schemaVersion == 1, manifest.market.count == 2,
                  manifest.market.utf8.allSatisfy({ (65...90).contains($0) }),
                  manifest.sources.count <= 32 else { throw InputError.invalidSnapshot }
            // The parser's document limit is not an aggregate capture-memory budget.
            var remainingBytes = 256 * 1_024 * 1_024
            for snapshot in [manifest.lineup.snapshot] + manifest.sources.compactMap(\.snapshot) {
                guard snapshot.bytes >= 0, snapshot.bytes <= remainingBytes else { throw InputError.snapshotBudget }
                remainingBytes -= snapshot.bytes
            }
            let data = try verified(manifest.lineup.snapshot, root: root, maximum: LiveTVPlaylistParser.maximumBytes)
            let channels: [LiveTVChannel]
            let entryCount: Int, skipped: Int
            switch manifest.lineup.kind {
            case .playlist:
                let playlist = try LiveTVPlaylistParser(baseURL: manifest.lineup.baseURL).parse(data)
                channels = playlist.channels
                entryCount = playlist.entryCount
                skipped = playlist.skippedEntryCount
            case .channels:
                guard manifest.lineup.baseURL == nil else { throw InputError.invalidSnapshot }
                let input = try decoder.decode([Channel].self, from: data)
                guard input.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty }) else { throw InputError.invalidSnapshot }
                channels = input.map(\.channel)
                entryCount = channels.count
                skipped = 0
            }
            let sources: [Audit.Source] = try manifest.sources.map { source in
                let observation: Audit.Observation
                switch source.state {
                case .captured:
                    guard let snapshot = source.snapshot, source.capturedAt != nil, source.failure == nil else {
                        throw InputError.invalidSnapshot
                    }
                    observation = .captured(try verified(snapshot, root: root, maximum: LiveTVXMLTVParser.maximumExpandedBytes))
                case .failed:
                    guard let failure = source.failure, source.capturedAt != nil, source.snapshot == nil else {
                        throw InputError.invalidSnapshot
                    }
                    observation = .failed(failure)
                case .notCaptured:
                    guard source.snapshot == nil, source.failure == nil, source.capturedAt == nil else {
                        throw InputError.invalidSnapshot
                    }
                    observation = .notCaptured
                }
                return Audit.Source(
                    id: source.id, capturedAt: source.capturedAt, observation: observation,
                    matchingPolicy: source.matchingPolicy, provider: source.provider
                )
            }
            let audit = try Audit.evaluate(
                channels: channels, sources: sources, at: manifest.evaluatedAt,
                preferredLanguage: manifest.preferredLanguage
            )
            return Replay(
                manifestSHA256: Audit.fingerprint(raw), market: manifest.market,
                lineup: LineupReceipt(
                    kind: manifest.lineup.kind, capturedAt: manifest.lineup.capturedAt,
                    sha256: manifest.lineup.snapshot.sha256, bytes: data.count,
                    entryCount: entryCount, skippedEntryCount: skipped
                ), audit: audit
            )
        } catch is CancellationError { throw CancellationError() }
        catch let error as LiveTVSourceImportError where error == .cancelled { throw error }
        catch let error as InputError { throw error }
        catch { throw InputError.invalidSnapshot } // Never expose decoded strings, URLs or filesystem error text.
    }

    private static func localData(file: String, root: URL, maximum: Int) throws -> Data {
        guard !file.isEmpty, file != ".", file != "..", file.utf8.count <= 128,
              file.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                  || (48...57).contains($0) || [45, 46, 95].contains($0) }) else {
            throw InputError.invalidSnapshot
        }
        let url = root.appendingPathComponent(file)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= maximum else { throw InputError.invalidSnapshot }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximum + 1) ?? Data()
        guard data.count <= maximum else { throw InputError.invalidSnapshot }
        return data
    }

    private static func verified(_ snapshot: Snapshot, root: URL, maximum: Int) throws -> Data {
        guard (0...maximum).contains(snapshot.bytes), snapshot.sha256.utf8.count == 64,
              snapshot.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw InputError.invalidSnapshot
        }
        let data = try localData(file: snapshot.file, root: root, maximum: snapshot.bytes)
        guard data.count == snapshot.bytes, Audit.fingerprint(data) == snapshot.sha256 else {
            throw InputError.invalidSnapshot
        }
        return data
    }

    private static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    private static func write(_ result: Replay, root: URL) throws -> URL {
        let reports = root.appendingPathComponent("reports")
        if FileManager.default.fileExists(atPath: reports.path) {
            let values = try reports.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw InputError.invalidSnapshot }
        }
        let output = reports.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (name, data) in [("report.json", try encode(result)), ("report.md", Data(result.audit.markdown.utf8))] {
            let file = output.appendingPathComponent(name)
            guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw InputError.invalidSnapshot
            }
        }
        return output
    }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let playlist = Data("""
        #EXTM3U
        #EXTINF:-1 tvg-id="Toronto.ca" tvg-country="CA" tvg-language="English",Maple Toronto
        https://stream.example.invalid/toronto?token=private-token
        #EXTINF:-1 tvg-id="Montreal.ca" tvg-country="CA" tvg-language="French",Érable Montréal
        https://stream.example.invalid/montreal
        #EXTINF:-1 tvg-id="Vancouver.ca" tvg-country="CA",Maple Vancouver
        https://stream.example.invalid/vancouver
        """.utf8)
        let guide = Data("""
        <tv>
        <channel id="Toronto.ca"><display-name>Maple Toronto</display-name></channel>
        <channel id="Montreal.ca"><display-name>Érable Montréal</display-name></channel>
        <programme channel="Toronto.ca" start="20260101000000 +0000" stop="20260101010000 +0000"><title>News</title></programme>
        </tv>
        """.utf8)
        try playlist.write(to: root.appendingPathComponent("lineup.m3u"))
        try guide.write(to: root.appendingPathComponent("guide.xml"))
        let manifest: [String: Any] = [
            "schemaVersion": 1, "market": "CA", "evaluatedAt": "2026-01-01T00:00:00Z", "preferredLanguage": "en",
            "lineup": ["kind": "playlist", "capturedAt": "2026-01-01T00:00:00Z", "snapshot": snapshot("lineup.m3u", playlist)],
            "sources": [["id": "local", "state": "captured", "capturedAt": "2026-01-01T00:00:00Z",
                         "matchingPolicy": "independent", "snapshot": snapshot("guide.xml", guide)]]
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(to: root.appendingPathComponent("manifest.json"))
        return root
    }

    private func snapshot(_ file: String, _ data: Data) -> [String: Any] {
        ["file": file, "bytes": data.count, "sha256": Audit.fingerprint(data)]
    }

    private func changeManifest(_ root: URL, _ change: (inout [String: Any]) throws -> Void) throws {
        let url = root.appendingPathComponent("manifest.json")
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        try change(&manifest)
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(to: url)
    }
}
