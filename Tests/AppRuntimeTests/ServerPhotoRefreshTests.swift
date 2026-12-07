#if canImport(UIKit)
import CoreModels
import CoreSecureStore
import FeatureAuthCore
import ProviderJellyfin
import ProviderPlex
@testable import AppRuntime
@testable import TestSupportNetworking
import UIKit
import XCTest

@MainActor
final class ServerPhotoRefreshTests: XCTestCase {
    func testExistingEmbyProfileLoadsReplacementFromTheSameAuthenticatedURL() async throws {
        actor Photos {
            var bytes: Data
            init(_ bytes: Data) { self.bytes = bytes }
            func replace(with bytes: Data) { self.bytes = bytes }
        }
        let photos = Photos(image(.red))
        let server = try LoopbackHTTPServer { request in
            guard request.target.hasPrefix("/Users/viewer/Images/Primary?") else { return .init(status: 404) }
            guard request.headers["authorization"]?.contains("fixture-token") == true else { return .init(status: 401) }
            return await .init(headers: ["Content-Type": "image/png", "Cache-Control": "public, max-age=86400"], body: photos.bytes)
        }
        let base = try await server.start()
        addTeardownBlock { await server.stop() }
        let legacy = base.appendingPathComponent("Users/viewer/Images/Primary").appending(queryItems: [
            URLQueryItem(name: "maxWidth", value: "120"), URLQueryItem(name: "api_key", value: "fixture-token")
        ])
        let account = Account(server: .init(id: "server", name: "Emby", baseURL: base, provider: .emby),
                              userID: "viewer", userName: "Viewer", avatarURL: legacy, deviceID: "test")
        let store = AccountStore(secureStore: InMemorySecureStore())
        try store.add(account, token: "fixture-token")
        store.setActiveAccountIDs([account.id])
        let suite = "ServerPhotoRefreshTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        profiles.seedDefaultProfileIdentity(name: "Viewer", avatarImageURL: legacy.absoluteString)
        let hub = AccountsProvidersModel(accountStore: store, registry: ProviderRegistry(),
                                         profilesModel: profiles, removedAccountIDs: { [] })
        hub.tokenResolver = { store.token(for: $0) }
        hub.registry.register(.emby) { JellyfinProvider(session: $0.session) }
        hub.reloadAccounts()
        let refresh = ServerPhotoRefresh()
        for task in refresh.schedule(hub: hub, profiles: profiles, foreground: true) { await task.value }
        let initial = try XCTUnwrap(profiles.activeProfile.avatarImageURL)
        XCTAssertEqual(URL(string: initial)?.scheme, "plozz-profile-photo")
        await photos.replace(with: image(.blue))
        for task in refresh.schedule(hub: hub, profiles: profiles, foreground: true) { await task.value }
        let updated = try XCTUnwrap(profiles.activeProfile.avatarImageURL)
        XCTAssertNotEqual(initial, updated)
        XCTAssertEqual(store.loadAccounts().first?.displayPhotoURL?.absoluteString, updated)
        XCTAssertEqual(profiles.activeProfile.avatarPhotoSource, .init(accountID: account.id))
        let requests = await server.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.first?.target, requests.last?.target)
    }

    func testPlexMovedThumbRefreshesBorrowedPhotoWithoutSwitchingViewer() async throws {
        let suite = "ServerPhotoRefreshTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let red = image(.red), blue = image(.blue)
        let images = try LoopbackHTTPServer { request in
            XCTAssertNil(request.headers["x-plex-token"])
            return .init(headers: ["Content-Type": "image/png"], body: request.target == "/new" ? blue : red)
        }
        let base = try await images.start()
        addTeardownBlock { await images.stop() }
        let account = Account(server: .init(id: "server", name: "Plex", baseURL: base, provider: .plex),
                              userID: "owner", userName: "Owner", deviceID: "test")
        let store = AccountStore(secureStore: InMemorySecureStore())
        try store.add(account, token: "fixture")
        store.setActiveAccountIDs([account.id])
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        let source = ProfilePhotoSource(accountID: account.id, homeUserID: "kid")
        profiles.seedDefaultProfileIdentity(name: "Viewer", avatarImageURL: base.appendingPathComponent("old").absoluteString,
                                            photoSource: source)
        let hub = AccountsProvidersModel(accountStore: store, registry: ProviderRegistry(),
                                        profilesModel: profiles, removedAccountIDs: { [] })
        hub.reloadAccounts()
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/api/v2/user", json: #"{"uuid":"owner","thumb":"\#(base.absoluteString)/owner"}"#)
        for path in ["old", "new", "broken", "none", "old"] {
            let thumb = path == "none" ? "null" : "\"\(base.appendingPathComponent(path).absoluteString)\""
            http.stub(pathSuffix: "/home/users", json: #"{"users":[{"uuid":"kid","protected":true,"thumb":\#(thumb)}]}"#,
                      status: path == "broken" ? 503 : 200)
        }
        let refresh = ServerPhotoRefresh { PlexAuthClient(deviceProfile: .init(clientIdentifier: $0), http: http) }
        func run() async {
            let requests = refresh.schedule(hub: hub, profiles: profiles, foreground: true)
            XCTAssertEqual(requests.count, 1)
            for task in requests { await task.value }
        }
        await run()
        let first = try XCTUnwrap(profiles.activeProfile.avatarImageURL)
        XCTAssertNotEqual(first, base.appendingPathComponent("old").absoluteString)
        let ownerPhoto = try XCTUnwrap(store.loadAccounts().first?.displayPhotoURL)
        XCTAssertNotEqual(ownerPhoto.absoluteString, first)
        await run()
        let second = try XCTUnwrap(profiles.activeProfile.avatarImageURL)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(store.loadAccounts().first?.homePhotoURL(userID: "kid", fallback: nil)?.absoluteString, second)
        await run()
        XCTAssertEqual(profiles.activeProfile.avatarImageURL, second, "An unavailable roster is not removal")
        await run()
        XCTAssertNil(profiles.activeProfile.avatarImageURL)
        XCTAssertEqual(profiles.activeProfile.avatarPhotoSource, source)
        XCTAssertNil(store.loadAccounts().first?.homePhotoURL(userID: "kid", fallback: ownerPhoto))
        await run()
        XCTAssertEqual(profiles.activeProfile.avatarImageURL, first)
        hub.localProviders = [:]
        XCTAssertTrue(refresh.schedule(hub: hub, profiles: profiles, foreground: true).isEmpty)
        XCTAssertEqual(profiles.activeProfile.avatarImageURL, first)
        XCTAssertNil(profiles.activeProfile.homeUserBinding(forPlexAccount: account.id))
        XCTAssertFalse(http.sentPaths.contains { $0.contains("/switch") })
    }

    func testCredentialReplacementDuringDownloadDiscardsOldPhoto() async throws {
        let suite = "ServerPhotoRefreshTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = Account(server: .init(id: "server", name: "Plex", baseURL: URL(string: "https://plex.test")!, provider: .plex),
                              userID: "owner", userName: "Owner", deviceID: "test")
        let store = AccountStore(secureStore: InMemorySecureStore())
        try store.add(account, token: "old")
        store.setActiveAccountIDs([account.id])
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        let original = "https://fixture.test/original"
        profiles.seedDefaultProfileIdentity(name: "Viewer", avatarImageURL: original, photoSource: .init(accountID: account.id))
        let hub = AccountsProvidersModel(accountStore: store, registry: ProviderRegistry(),
                                         profilesModel: profiles, removedAccountIDs: { [] })
        hub.reloadAccounts()
        let bytes = image(.blue)
        let images = try LoopbackHTTPServer { _ in
            do { try store.replaceAuthenticatedSession(account.session(token: "replacement"), expected: account) }
            catch { XCTFail("Could not replace the test credential: \(error)") }
            return .init(headers: ["Content-Type": "image/png"], body: bytes)
        }
        let base = try await images.start()
        addTeardownBlock { await images.stop() }
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/api/v2/user", json: #"{"uuid":"owner","thumb":"\#(base.absoluteString)/photo"}"#)
        let refresh = ServerPhotoRefresh { PlexAuthClient(deviceProfile: .init(clientIdentifier: $0), http: http) }
        for task in refresh.schedule(hub: hub, profiles: profiles, foreground: true) { await task.value }
        XCTAssertEqual(store.token(for: account.id), "replacement")
        XCTAssertNil(store.loadAccounts().first?.displayPhotoURL)
        XCTAssertEqual(profiles.activeProfile.avatarImageURL, original)
    }

    private func image(_ color: UIColor) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
    }
}
#endif
