import CoreModels
import CoreNetworking
import CryptoKit
import Foundation
@testable import ProviderIPTV
@testable import TestSupportPerformance
import XCTest

/// Private exports are opt-in host files, never package resources or network sources.
final class IPTVPrivateCorpusTests: XCTestCase {
    func testOptInPrivateXtreamCorpus() async throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath()
        let control = repository.appendingPathComponent(".build/iptv-private-corpus.json")
        guard FileManager.default.fileExists(atPath: control.path) else {
            throw XCTSkip("Private Xtream capture not configured; no provider requests are made.")
        }
        do {
            let configuration = try JSONDecoder().decode(Control.self, from: Data(contentsOf: control))
            let directory = URL(fileURLWithPath: configuration.directory).resolvingSymlinksInPath()
            guard directory.path != repository.path, !directory.path.hasPrefix(repository.path + "/"),
                  try permissions(directory) == 0o700 else {
                XCTFail("Private corpus must be in an owner-only directory outside the checkout.")
                return
            }
            try await validateCapture(directory)
        } catch {
            // Decoder/transport error descriptions can contain private record values.
            XCTFail("Private corpus validation failed; error details withheld.")
        }
    }

    @MainActor
    func testPerformancePrivateXtreamLive() async throws {
        try PerformanceProbe.requireEnabled()
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath()
        let control = repository.appendingPathComponent(".build/iptv-private-corpus.json")
        guard FileManager.default.fileExists(atPath: control.path) else {
            throw XCTSkip("Private live benchmark requires an external capture.")
        }
        do {
            let configuration = try JSONDecoder().decode(Control.self, from: Data(contentsOf: control))
            let directory = URL(fileURLWithPath: configuration.directory).resolvingSymlinksInPath()
            guard directory.path != repository.path, !directory.path.hasPrefix(repository.path + "/"),
                  try permissions(directory) == 0o700 else { throw CocoaError(.fileReadNoPermission) }
            let live = try privateData(directory.appendingPathComponent("get_live_streams.json"))
            let categories = try privateData(directory.appendingPathComponent("get_live_categories.json"))
            let oracle = try JSONDecoder().decode(
                Oracle.self, from: privateData(directory.appendingPathComponent("expected-live.json"))
            )
            let expectedIDs = Set(oracle.records.map(\.id))
            XCTAssertEqual(expectedIDs.count, oracle.sourceRecords)
            XCTAssertEqual(oracle.excludedRecords, 0)
            let chunks = stride(from: 0, to: live.count, by: 65_536).map {
                live.subdata(in: $0..<min($0 + 65_536, live.count))
            }
            let auth = Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["ts"]}}"#.utf8)
            IPTVFixture.state.reset()
            defer { IPTVFixture.state.reset() }
            IPTVFixture.state.handler = { request in
                guard request.url?.host == "provider.test", request.url?.path == "/player_api.php" else {
                    throw URLError(.unsupportedURL)
                }
                let action = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                    .queryItems?.first { $0.name == "action" }?.value
                switch action {
                case nil: return (200, [:], auth)
                case "get_live_categories": return (200, [:], categories)
                case "get_live_streams": return (200, [:], live)
                default: throw URLError(.unsupportedURL)
                }
            }
            try await PerformanceProbe.measure(self, scenario: "xtream-live-json") {
                var parser = IPTVJSONArrayStream()
                var count = 0
                for chunk in chunks {
                    // Match bounded transport chunks rather than retaining a whole
                    // synchronous replay's autoreleased decoder intermediates.
                    try autoreleasepool {
                        try parser.append(chunk) { bytes in
                            let object = try JSONDecoder().decode(IPTVObject.self, from: bytes)
                            XCTAssertNotNil(object.text("stream_id"))
                            count += 1
                        }
                    }
                }
                try parser.finish()
                XCTAssertEqual(count, expectedIDs.count)
                return ["channels": count, "records": count, "requests": 0, "bytes": live.count]
            }
            // A host-side bounded sampler can attribute the import without recording
            // any private values. This marker contains only this test process's PID.
            let marker = repository.appendingPathComponent(".build/xtream-profile-ready.json")
            try JSONSerialization.data(withJSONObject: ["pid": ProcessInfo.processInfo.processIdentifier])
                .write(to: marker, options: .atomic)
            defer {
                do { try FileManager.default.removeItem(at: marker) }
                catch { XCTFail("Could not remove the owned profiling marker.") }
            }
            try await PerformanceProbe.measure(self, scenario: "xtream-live-import") {
                let root = directory.appendingPathComponent("benchmark-" + UUID().uuidString)
                try FileManager.default.createDirectory(
                    at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
                )
                defer {
                    do { try FileManager.default.removeItem(at: root) }
                    catch { XCTFail("Could not remove the owned benchmark catalogue.") }
                }
                let credential = try IPTVCredential(
                    mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test")),
                    username: "fixture", password: "fixture"
                )
                let requestsBefore = IPTVFixture.state.requests.count
                let client = try IPTVClient(credential: credential, directory: root, configuration: IPTVFixture.configuration())
                do {
                    let channels = try await client.liveChannels()
                    XCTAssertEqual(channels.count, expectedIDs.count)
                    XCTAssertTrue(Set(channels.map(\.id)) == expectedIDs, "Live identities differ (values withheld)")
                    await client.cancel()
                    let requests = IPTVFixture.state.requests.count - requestsBefore
                    XCTAssertEqual(requests, 3)
                    return ["channels": channels.count, "records": channels.count,
                            "requests": requests, "bytes": live.count + categories.count + auth.count]
                } catch {
                    await client.cancel()
                    throw error
                }
            }
            let root = directory.appendingPathComponent("benchmark-" + UUID().uuidString)
            try FileManager.default.createDirectory(
                at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
            defer {
                do { try FileManager.default.removeItem(at: root) }
                catch { XCTFail("Could not remove the owned cached-read catalogue.") }
            }
            let credential = try IPTVCredential(
                mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test")),
                username: "fixture", password: "fixture"
            )
            let client = try IPTVClient(credential: credential, directory: root, configuration: IPTVFixture.configuration())
            do {
                let verified = try await client.liveChannels()
                XCTAssertTrue(Set(verified.map(\.id)) == expectedIDs, "Live identities differ (values withheld)")
                try await PerformanceProbe.measure(self, scenario: "xtream-live-cached") {
                    let requestsBefore = IPTVFixture.state.requests.count
                    var records = 0
                    for _ in 0..<20 {
                        let channels = try await client.liveChannels()
                        XCTAssertEqual(channels.count, expectedIDs.count)
                        XCTAssertTrue(channels.first?.id == verified.first?.id && channels.last?.id == verified.last?.id)
                        records += channels.count
                    }
                    let requests = IPTVFixture.state.requests.count - requestsBefore
                    XCTAssertEqual(requests, 0)
                    XCTAssertEqual(records, expectedIDs.count * 20)
                    return ["channels": expectedIDs.count, "records": records, "requests": requests, "bytes": 0]
                }
                await client.cancel()
            } catch {
                await client.cancel()
                throw error
            }
        } catch {
            XCTFail("Private live benchmark failed; error details withheld.")
        }
    }

    private func validateCapture(_ directory: URL) async throws {
        let manifest = try JSONDecoder().decode(
            Manifest.self, from: privateData(directory.appendingPathComponent("capture.json"))
        )
        let sources = [
            Source(library: "live", action: "get_live_streams", categories: "get_live_categories"),
            Source(library: "movies", action: "get_vod_streams", categories: "get_vod_categories"),
            Source(library: "series", action: "get_series", categories: "get_series_categories")
        ]
        let actions = Set(sources.flatMap { [$0.action, $0.categories] })
        // The real authentication response is deliberately never replayed. Only the
        // unmodified catalogue/category bodies enter the production import path.
        let authentication = Data(#"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["ts"]}}"#.utf8)
        IPTVFixture.state.reset()
        defer { IPTVFixture.state.reset() }
        IPTVFixture.state.handler = { request in
            guard request.url?.host == "provider.test", request.url?.path == "/player_api.php" else {
                throw URLError(.unsupportedURL)
            }
            let action = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first { $0.name == "action" }?.value
            guard let action else { return (200, [:], authentication) }
            guard actions.contains(action) else { throw URLError(.unsupportedURL) }
            return (200, ["Content-Type": "application/json"],
                    try Data(contentsOf: directory.appendingPathComponent(action + ".json"), options: .mappedIfSafe))
        }
        let root = directory.appendingPathComponent("validation-" + UUID().uuidString)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { XCTFail("Could not remove the owned private validation catalogue.") }
        }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test")),
            username: "fixture", password: "fixture"
        )
        let client = try IPTVClient(credential: credential, directory: root, configuration: IPTVFixture.configuration())
        do {
            try await client.authenticate()
            for source in sources {
                for action in [source.categories, source.action] {
                    let name = action + ".json"
                    let data = try privateData(directory.appendingPathComponent(name))
                    guard let artifact = manifest.artifacts.first(where: { $0.file == name }) else {
                        XCTFail("Capture manifest is incomplete.")
                        await client.cancel()
                        return
                    }
                    XCTAssertEqual(data.count, artifact.bytes)
                    XCTAssertTrue(DigestHex.encode(SHA256.hash(data: data)) == artifact.sha256, "Capture hash mismatch")
                    try validateJSONStream(data, count: artifact.records)
                }
                try await client.ensureCatalog(source.library)
            }
            await client.cancel()
        } catch {
            await client.cancel()
            throw error
        }
        XCTAssertEqual(IPTVFixture.state.requests.count, 7, "One authentication and six metadata requests only")
        // Reopen the persisted catalogue, not an in-memory list from the import.
        let catalog = try IPTVCatalog(
            url: root.appendingPathComponent(credential.identity.uuidString + ".sqlite"), key: credential.catalogKey
        )
        defer {
            do { try catalog.closeForSuspension() }
            catch { XCTFail("Could not close the private validation catalogue.") }
        }
        for source in sources {
            let oracle = try JSONDecoder().decode(
                Oracle.self, from: privateData(directory.appendingPathComponent("expected-" + source.library + ".json"))
            )
            var expected: [String: ExpectedRecord] = [:]
            for record in oracle.records { expected[record.id] = record }
            XCTAssertEqual(expected.count, oracle.records.count, "Oracle contains duplicate identities")
            XCTAssertEqual(oracle.records.count + oracle.excludedRecords, oracle.sourceRecords)
            let stored = try catalog.count(where: "library = ?", values: [source.library])
            XCTAssertEqual(stored, expected.count)
            var lastID = ""
            var inspected = 0
            var mismatches = 0
            while true {
                let page = try catalog.records(
                    where: "library = ? AND id > ?", values: [source.library, lastID], order: "id", limit: 2_000
                )
                guard let last = page.last else { break }
                for record in page {
                    inspected += 1
                    guard let value = expected.removeValue(forKey: record.item.id) else {
                        mismatches += 1
                        continue
                    }
                    let name = source.library == "live" ? record.item.title : record.listingName
                    if record.streamID != value.nativeID || name != value.name
                        || record.guideID != value.guideID || record.container != value.container
                        || record.item.tags != value.tags || record.isLive != (source.library == "live") {
                        mismatches += 1
                    }
                }
                lastID = last.item.id
            }
            XCTAssertEqual(mismatches, 0, "Private catalogue metadata mismatches (values withheld)")
            XCTAssertEqual(expected.count, 0, "Private catalogue missing identities (values withheld)")
            XCTAssertEqual(inspected, stored)
            print("IPTV_PRIVATE_CORPUS library=\(source.library) parsed=\(oracle.sourceRecords) retained=\(inspected) policy_excluded=\(oracle.excludedRecords) mismatches=\(mismatches)")
        }
        XCTAssertEqual(IPTVFixture.state.requests.count, 7, "Reopening must not fetch more data")
    }

    private func validateJSONStream(_ data: Data, count: Int?) throws {
        guard let expected = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            XCTFail("Private catalogue must be a JSON object array.")
            return
        }
        XCTAssertEqual(expected.count, count)
        for chunkSize in [4_096, 65_536] {
            var stream = IPTVJSONArrayStream()
            var index = 0
            var mismatches = 0
            for start in stride(from: 0, to: data.count, by: chunkSize) {
                try stream.append(data.subdata(in: start..<min(start + chunkSize, data.count))) { bytes in
                    guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
                        mismatches += 1
                        index += 1
                        return
                    }
                    if index >= expected.count || !NSDictionary(dictionary: expected[index]).isEqual(to: object) {
                        mismatches += 1
                    }
                    index += 1
                }
            }
            try stream.finish()
            XCTAssertEqual(index, expected.count)
            XCTAssertEqual(mismatches, 0, "Private streaming JSON mismatches (values withheld)")
        }
    }

    private func permissions(_ url: URL) throws -> Int {
        try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func privateData(_ url: URL) throws -> Data {
        guard try permissions(url) == 0o600 else { throw CocoaError(.fileReadNoPermission) }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    private struct Control: Decodable { let directory: String }
    private struct Manifest: Decodable { let artifacts: [Artifact] }
    private struct Artifact: Decodable {
        let file: String
        let bytes: Int
        let sha256: String
        let records: Int?
    }
    private struct Source {
        let library: String
        let action: String
        let categories: String
    }
    private struct Oracle: Decodable {
        let sourceRecords: Int
        let excludedRecords: Int
        let records: [ExpectedRecord]
    }
    private struct ExpectedRecord: Decodable {
        let id: String
        let nativeID: String
        let name: String
        let guideID: String?
        let container: String?
        let tags: [String]
    }
}
