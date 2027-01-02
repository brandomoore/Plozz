import CoreModels
import CoreNetworking
import FeatureAuthCore
import Foundation
import ProviderJellyfin
import ProviderPlex
import ProviderSilo
import XCTest
#if os(iOS)
import UIKit
#endif

@MainActor
final class ServerClientIdentityTests: XCTestCase {
    private let deviceID = "fixture-install"
    private let progress = PlaybackProgress(itemID: "42", playSessionID: "play", positionSeconds: 1, isPaused: false)

    private var expected: (device: String, platform: String, form: String) {
        #if os(macOS) || targetEnvironment(macCatalyst)
        return ("Mac", "macOS", "desktop")
        #elseif os(tvOS)
        return ("Apple TV", "tvOS", "tv")
        #elseif os(iOS)
        if ProcessInfo.processInfo.isiOSAppOnMac { return ("Mac", "macOS", "desktop") }
        return (UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone", "iOS", "mobile")
        #endif
    }

    private var expectedClient: String {
        "Plozz for \(expected.device == "Mac" ? "macOS" : expected.device)"
    }

    func testPlexPINAndTimelineUseTheSameDevice() async throws {
        let http = IdentityHTTP()
        let profile = PlexDeviceProfile(clientIdentifier: deviceID)
        _ = try await PlexAuthClient(deviceProfile: profile, http: http).createPin()
        let server = MediaServer(id: "s", name: "Library", baseURL: try XCTUnwrap(URL(string: "https://plex.test")), provider: .plex)
        let session = UserSession(server: server, userID: "u", userName: "Viewer", deviceID: deviceID, accessToken: "fixture")
        try await PlexProvider(session: session, http: http, probe: http).reportPlayback(progress, event: .start)
        let requests = await http.requests
        for path in ["/api/v2/pins", "/:/timeline"] {
            let headers = try XCTUnwrap(requests.first { $0.path == path }?.headers)
            XCTAssertEqual(headers["X-Plex-Product"], expectedClient)
            XCTAssertEqual(headers["X-Plex-Platform"], expected.platform)
            XCTAssertEqual(headers["X-Plex-Device"], ClientDevice.modelName)
            XCTAssertTrue(ClientDevice.modelName.contains(expected.device))
            XCTAssertEqual(headers["X-Plex-Device-Name"], DeviceDisplayName.serverName)
            XCTAssertFalse(profile.deviceName.isEmpty)
            XCTAssertEqual(headers["X-Plex-Version"], AppVersionIdentity.current.marketingVersion)
            XCTAssertEqual(headers["X-Plex-Client-Identifier"], deviceID)
        }
    }

    func testMediaBrowserLoginAndPlaybackReportTheSameDevice() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let http = IdentityHTTP()
            let server = MediaServer(id: "s", name: "Library", baseURL: try XCTUnwrap(URL(string: "https://media.test")), provider: kind)
            let session = try await PasswordSignInService(server: server, deviceID: deviceID, http: http)
                .signIn(username: "Viewer", password: "fixture")
            try await JellyfinProvider(session: session, http: http, addressProbe: http).reportPlayback(progress, event: .start)
            let requests = await http.requests
            for path in ["/Users/AuthenticateByName", "/Sessions/Playing"] {
                let header = try XCTUnwrap(requests.first { $0.path == path }?.headers["Authorization"])
                if kind == .emby && path == "/Sessions/Playing" {
                    XCTAssertFalse(header.contains("Client="), "Emby playback must reuse the control socket's session")
                } else {
                    XCTAssertTrue(header.contains("Client=\"\(expectedClient)\""), "\(kind) \(path)")
                }
                let device = try XCTUnwrap(header.components(separatedBy: "Device=\"").dropFirst().first?
                    .prefix(while: { $0 != "\"" }).removingPercentEncoding)
                XCTAssertTrue(device.contains(DeviceDisplayName.serverName))
                XCTAssertTrue(device.contains(ClientDevice.modelName))
                XCTAssertTrue(header.contains("Version=\"\(AppVersionIdentity.current.marketingVersion)\""))
                XCTAssertTrue(header.contains("DeviceId=\"\(deviceID)\""))
            }
        }
    }

    func testSiloApprovalAndPlaybackIdentifyTheClientNotTheServer() async throws {
        let http = IdentityHTTP()
        let auth = SiloAuthentication(baseURL: try XCTUnwrap(URL(string: "https://silo.example.test")), http: http)
        let challenge = try await auth.beginPairing()
        let poll = try await auth.poll(challenge, deviceID: deviceID)
        let tokens = try XCTUnwrap(poll.tokens)
        let profiles = try await auth.profiles(token: tokens.access_token)
        let session = try await auth.makeSession(tokens: tokens, profile: XCTUnwrap(profiles.first), profileToken: nil, deviceID: deviceID)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let account = try store.registerAuthenticatedSession(session).account
        let context = ProviderResolutionContext(session: session, accountID: account.id, credentialRevision: account.credentialRevision)
        let provider = try SiloProvider(context: context, credentials: store, http: http)
        _ = try await provider.playbackInfo(for: "movie:1")
        let requests = await http.requests
        func body(_ path: String) throws -> [String: Any] {
            let data = try XCTUnwrap(requests.first { $0.path == path }?.body)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let start = try body("/api/v2/auth/device/start")
        let name = "Plozz for \(expected.device)"
        XCTAssertEqual(start["device_name"] as? String, name)
        XCTAssertEqual(start["device_platform"] as? String, expected.platform)
        for path in ["/api/v2/auth/device/poll", "/api/v2/playback/start"] {
            let headers = try XCTUnwrap(requests.first { $0.path == path }?.headers)
            XCTAssertEqual(headers["X-Silo-Device-Id"], deviceID)
            XCTAssertEqual(headers["X-Silo-Device-Name"], name)
            XCTAssertEqual(headers["X-Silo-Device-Platform"], expected.platform)
        }
        let playback = try body("/api/v2/playback/start")
        XCTAssertEqual(playback["installation_id"] as? String, session.server.id)
        XCTAssertNotEqual(session.server.id, deviceID)
        let client = try XCTUnwrap(playback["client_playback_context"] as? [String: Any])
        let device = try XCTUnwrap(client["device"] as? [String: Any])
        XCTAssertEqual(device["platform"] as? String, expected.platform.lowercased())
        XCTAssertEqual(client["form_factor"] as? String, expected.form)
        let headers = try XCTUnwrap(requests.first { $0.path == "/api/v2/playback/start" }?.headers)
        XCTAssertEqual(headers["X-Silo-Client"], "Plozz")
        XCTAssertEqual(headers["X-Silo-Client-Version"], AppVersionIdentity.current.marketingVersion)
        XCTAssertEqual(headers["X-Silo-Client-Build"], AppVersionIdentity.current.build)
    }
}

private actor IdentityHTTP: HTTPClient {
    private let silo = OnboardingPreviewHTTP(approved: true)
    private(set) var requests: [Endpoint] = []

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        requests.append(endpoint)
        let body: String
        switch endpoint.path {
        case "/api/v2/pins": body = #"{"id":1,"code":"ABCD"}"#
        case "/:/timeline", "/Sessions/Playing": body = "{}"
        case "/Users/AuthenticateByName": body = #"{"User":{"Id":"u","Name":"Viewer"},"AccessToken":"fixture","ServerId":"s"}"#
        case "/System/Info/Public": body = #"{"Id":"s","ServerName":"Library"}"#
        case "/api/v2/catalog/items/movie:1":
            body = """
            {"content_id":"movie:1","type":"movie","title":"Movie","versions":[{"file_id":"42","resolution":"1080p",
             "codec_video":"h264","codec_audio":"aac","container":"mp4","file_size":100,"duration":60,"bitrate":12000}]}
            """
        case "/api/v2/playback/capabilities":
            body = #"{"installation_id":"server","protocol_versions":[3],"features":[],"deliveries":["original_http"],"state":"available","allowed":true}"#
        case "/api/v2/playback/start":
            body = """
            {"protocol_version":3,"outcome":"playable","session_id":"play",
             "playback_plan":{"protocol_version":3,"delivery":"original_http","effective_media_file_id":"42",
             "stream":{"url":"https://silo.example.test/api/v2/stream/play?st=fixture","headers":{},"header_refresh":"none"},
             "timeline":{"source_start_seconds":0,"player_start_seconds":0,"timeline_offset_seconds":0,"can_seek_anywhere":true},
             "subtitle":{"mode":"none","inventory":[]}}}
            """
        default: return try await silo.send(endpoint, baseURL: baseURL)
        }
        let response = try XCTUnwrap(HTTPURLResponse(url: baseURL.appendingPathComponent(endpoint.path),
                                                    statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }
}
