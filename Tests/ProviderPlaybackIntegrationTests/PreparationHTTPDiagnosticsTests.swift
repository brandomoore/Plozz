import AppRuntime
import CoreModels
import CoreNetworking
import Foundation
import ProviderPlex
import XCTest
@testable import TestSupportNetworking

@MainActor
final class PreparationHTTPDiagnosticsTests: XCTestCase {
    func testPlayJoinsStartedInventoryAfterDetailDisappears() async throws {
        var inventory = LoopbackHTTPServer.Response.json(#"{"MediaSources":[{"Id":"a"},{"Id":"b"}]}"#)
        inventory.delay = .milliseconds(500)
        let (provider, server) = try await fixture(.jellyfin, inventory: inventory)
        let preparer = try XCTUnwrap(provider as? any PlaybackInventoryPreparing)
        let preparation = Task {
            try await preparer.preparePlaybackInventory(id: "private-item", kind: .movie)
        }
        defer { preparation.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await server.requests.contains { $0.target.contains("/PlaybackInfo") }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let started = await server.requests.contains { $0.target.contains("/PlaybackInfo") }
        XCTAssertTrue(started)
        preparation.cancel()
        do { try await preparation.value; XCTFail("The detail reader must cancel.") }
        catch is CancellationError {}
        let result = try await provider.playbackItem(id: "private-item")
        XCTAssertEqual(result.versions.map(\.id), ["a", "b"])
        let requests = await server.requests.filter { $0.target.contains("/PlaybackInfo") }
        XCTAssertEqual(requests.map(\.method), ["GET"])
    }

    func testRealInventoryHTTPFailureCapturesTimingAndStatusWithoutChangingRequests() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let (provider, server) = try await fixture(kind, inventory: .init(
                status: 503, headers: ["Content-Type": "text/html"],
                body: Data("<html>private-server-response</html>".utf8), delay: .milliseconds(200)
            ))
            let before = Set(PlozzLog.recentEntries(limit: 500).map(\.id))
            do {
                _ = try await PlaybackPreparationDiagnostics.capture(provider: kind, operation: .versions) {
                    try await provider.playbackItem(id: "private-item")
                }
                XCTFail("The HTTP failure must reach the caller.")
            } catch {
                XCTAssertEqual(error as? AppError, .invalidResponse)
            }
            let text = try XCTUnwrap(PlozzLog.recentEntries(limit: 500).first {
                !before.contains($0.id) && $0.message.hasPrefix("format=plozz-preparation-1")
            }?.message)
            for field in [
                "provider=\(kind.rawValue)", "request_0.route=itemDetail", "request_0.http_status=200",
                "request_1.route=playbackInventory", "request_1.http_status=503",
                "request_1.format=html", "request_1.request_timeout_ms=\(kind == .jellyfin ? 60000 : 10000)",
                "request_1.resource_timeout_ms=\(kind == .jellyfin ? 60000 : 12000)"
            ] { XCTAssertTrue(text.contains(field), text) }
            let durationField = try XCTUnwrap(text.split(separator: " ").first { $0.hasPrefix("request_1.elapsed_ms=") })
            let milliseconds = try XCTUnwrap(Int(durationField.split(separator: "=").last ?? ""))
            XCTAssertGreaterThanOrEqual(milliseconds, 150)
            for value in ["private", "127.0.0.1", "<html>", "Authorization", "http://"] {
                XCTAssertFalse(text.contains(value))
            }
            let requests = await server.requests
            let inventory = requests.filter { $0.target.contains("/PlaybackInfo") }
            XCTAssertEqual(inventory.count, 1)
            if kind == .emby {
                let request = try XCTUnwrap(inventory.first)
                XCTAssertEqual(request.method, "POST")
                XCTAssertEqual(try JSONDecoder().decode([String: Bool].self, from: request.body),
                               ["IsPlayback": false, "AutoOpenLiveStream": false])
            }
            for request in requests where kind != .emby || !request.target.contains("/PlaybackInfo") {
                XCTAssertEqual(request.method, "GET")
                XCTAssertTrue(request.body.isEmpty)
            }
        }
    }

    func testSuccessfulHTTPResponseStillCapturesDecodeAndSourceValidationFailures() async throws {
        for (json, field, expected) in [
            (#"{"MediaSources":[{"Id":false}]}"#, "decode_0.path=MediaSources.[0].Id", AppError.decoding),
            (#"{"MediaSources":[{"Id":"private-source"},{"Id":"private-source"}]}"#,
             "validation_0.reason=duplicateSourceID", .invalidResponse)
        ] {
            let (provider, server) = try await fixture(.jellyfin, inventory: .json(json))
            let before = Set(PlozzLog.recentEntries(limit: 500).map(\.id))
            do {
                _ = try await PlaybackPreparationDiagnostics.capture(provider: .jellyfin, operation: .detailVersions) {
                    try await provider.playbackItem(id: "private-item")
                }
                XCTFail("The validation failure must reach the caller.")
            } catch {
                XCTAssertEqual(error as? AppError, expected)
            }
            let text = try XCTUnwrap(PlozzLog.recentEntries(limit: 500).first {
                !before.contains($0.id) && $0.message.hasPrefix("format=plozz-preparation-1")
            }?.message)
            XCTAssertTrue(text.contains(field), text)
            XCTAssertTrue(text.contains("request_1.http_status=200"), text)
            XCTAssertTrue(text.contains("operation=detailVersions"), text)
            XCTAssertFalse(text.contains("private"))
            let requests = await server.requests
            XCTAssertEqual(requests.filter { $0.target.contains("/PlaybackInfo") }.count, 1)
        }
    }

    func testPlexMetadataDecodeFailureUsesTheSameSecretSafeReport() async throws {
        let server = try LoopbackHTTPServer { request in
            if request.target.hasPrefix("/library/metadata/1") {
                return .json(#"{"MediaContainer":{"Metadata":[{"ratingKey":false}]}}"#)
            }
            return .json("{}", status: 404)
        }
        addTeardownBlock { await server.stop() }
        let url = try await server.start()
        let provider = PlexProvider(session: UserSession(
            server: MediaServer(id: UUID().uuidString, name: "private-server", baseURL: url, provider: .plex),
            userID: "private-user", userName: "private-user", deviceID: "device", accessToken: "private-token"
        ), interactiveHTTP: URLSessionHTTPClient(session: .plozzInteractive))
        let before = Set(PlozzLog.recentEntries(limit: 500).map(\.id))
        do {
            _ = try await PlaybackPreparationDiagnostics.capture(provider: .plex, operation: .versions) {
                try await provider.playbackItem(id: "1")
            }
            XCTFail("The Plex decode failure must still reach the caller.")
        } catch {
            XCTAssertEqual(error as? AppError, .decoding)
        }
        let text = try XCTUnwrap(PlozzLog.recentEntries(limit: 500).first {
            !before.contains($0.id) && $0.message.hasPrefix("format=plozz-preparation-1")
        }?.message)
        XCTAssertTrue(text.contains("provider=plex"))
        XCTAssertTrue(text.contains("decode_0.route=itemDetail"))
        XCTAssertTrue(text.contains("decode_0.path=MediaContainer.Metadata.[0].ratingKey"))
        XCTAssertFalse(text.contains("private"))
    }

    private func fixture(
        _ kind: ProviderKind, inventory: LoopbackHTTPServer.Response
    ) async throws -> (any MediaProvider, LoopbackHTTPServer) {
        // Separate fixtures must not inherit the shared coordinator's per-server backoff.
        let serverID = UUID().uuidString
        let item = #"{"Id":"private-item","Name":"private-title","Type":"Movie","Etag":"v1"}"#
        let server = try LoopbackHTTPServer { request in
            let components = URLComponents(string: request.target)
            switch components?.path {
            case "/System/Info/Public": return .json(#"{"Id":"\#(serverID)"}"#)
            case "/Users/private-user/Items" where kind == .jellyfin &&
                components?.queryItems?.contains(URLQueryItem(name: "Ids", value: "private-item")) == true:
                return .json(#"{"Items":[\#(item)]}"#)
            case "/Users/private-user/Items/private-item" where kind == .emby:
                return .json(item)
            case "/Items/private-item/PlaybackInfo": return inventory
            default: return .json("{}", status: 404)
            }
        }
        addTeardownBlock { await server.stop() }
        let url = try await server.start()
        let session = UserSession(
            server: MediaServer(id: serverID, name: "private-server", baseURL: url, provider: kind),
            userID: "private-user", userName: "private-user", deviceID: "device", accessToken: "private-token"
        )
        let registry = ManagedProviderRegistry.make()
        return (try registry.provider(for: .init(
            session: session, accountID: "private-account", credentialRevision: CredentialRevision()
        )), server)
    }
}
