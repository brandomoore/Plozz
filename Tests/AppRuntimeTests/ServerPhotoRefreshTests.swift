#if canImport(UIKit)
import CoreModels
import CoreSecureStore
import CryptoKit
import FeatureAuthCore
import ProviderJellyfin
import ProviderPlex
@testable import AppRuntime
@testable import TestSupportNetworking
import UIKit
import XCTest

@MainActor
final class ServerPhotoRefreshTests: XCTestCase {
    func testSavedPlexThumbsRequireAnUnambiguousPublicAvatarForThatIdentity() throws {
        let base = try XCTUnwrap(URL(string: "https://plex.tv"))
        let account = Account(server: .init(id: "server", name: "Plex", baseURL: base, provider: .plex),
                              userID: "owner", userName: "Owner", deviceID: "test")
        let source = ProfilePhotoSource(accountID: account.id, homeUserID: "child")
        func linked(_ url: String) -> Profile {
            Profile(name: "Child").settingHomeUserBinding(.init(homeUserID: "child", name: "Child", avatarURL: url),
                                                          forPlexAccount: account.id)
        }
        let avatar = base.appendingPathComponent("users/child/avatar")
        let selected = Profile(name: "Viewer", avatarImageURL: avatar.absoluteString, avatarPhotoSource: source)
        XCTAssertEqual(ServerPhotoRefresh.savedPlexPhotos(account: account, profiles: [selected]), [source: avatar])
        XCTAssertEqual(ServerPhotoRefresh.savedPlexPhotos(account: account, profiles: [linked(avatar.absoluteString)]), [source: avatar])
        for invalid in ["https://plex.tv/users/other/avatar", "https://outside.test/users/child/avatar",
                        "https://plex.tv/users/child/avatar?X-Plex-Token=fixture"] {
            XCTAssertTrue(ServerPhotoRefresh.savedPlexPhotos(account: account, profiles: [linked(invalid)]).isEmpty)
        }
        XCTAssertTrue(ServerPhotoRefresh.savedPlexPhotos(account: account, profiles: [
            linked(avatar.absoluteString), linked(avatar.absoluteString + "?v=2")
        ]).isEmpty)
    }

    func testOwnerAndThreeManagedPlaceholdersRecoverTheirOwnPhotosAfterRelaunch() async throws {
        let suite = "ServerPhotoRefreshTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ids = ["owner", "one", "two", "three"]
        let pictures = Dictionary(uniqueKeysWithValues: zip(ids, [UIColor.red, .blue, .green, .yellow].map(image)))
        let images = try LoopbackHTTPServer { request in
            guard let data = pictures[String(request.target.dropFirst())] else { return .init(status: 404) }
            return .init(headers: ["Content-Type": "image/png"], body: data)
        }
        let base = try await images.start()
        addTeardownBlock { await images.stop() }
        let account = Account(server: .init(id: "server", name: "Plex", baseURL: base, provider: .plex),
                              userID: "owner", userName: "Owner", deviceID: "test")
        let store = AccountStore(secureStore: InMemorySecureStore())
        try store.add(account, token: "fixture")
        store.setActiveAccountIDs([account.id])
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        profiles.seedDefaultProfileIdentity(name: "owner", avatarImageURL: base.appendingPathComponent("owner").absoluteString,
                                            photoSource: .init(accountID: account.id))
        for id in ids.dropFirst() {
            profiles.add(name: id, linkedAccountID: account.id, plexHomeImportIdentity: .init(ownerUserID: "owner", homeUserID: id))
        }
        let hub = AccountsProvidersModel(accountStore: store, registry: ProviderRegistry(),
                                         profilesModel: profiles, removedAccountIDs: { [] })
        hub.reloadAccounts()
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/api/v2/user", json: #"{"uuid":"owner","thumb":"\#(base.absoluteString)/owner"}"#)
        let roster = ids.map { ["uuid": $0, "thumb": base.appendingPathComponent($0).absoluteString] }
        let data = try JSONSerialization.data(withJSONObject: ["users": roster])
        http.stub(pathSuffix: "/home/users", json: String(decoding: data, as: UTF8.self))
        let refresh = ServerPhotoRefresh { PlexAuthClient(deviceProfile: .init(clientIdentifier: $0), http: http) }
        for task in refresh.schedule(hub: hub, profiles: profiles, foreground: true) { await task.value }
        let reopened = ProfilesModel(store: ProfileStore(defaults: defaults))
        for (index, id) in ids.enumerated() {
            let p = try XCTUnwrap(reopened.profiles.first { $0.name == id })
            let source = ProfilePhotoSource(accountID: account.id, homeUserID: index == 0 ? nil : id)
            let image = try XCTUnwrap(pictures[id])
            let digest = SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(p.avatarPhotoSource, source)
            let url = try XCTUnwrap(p.avatarImageURL.flatMap(URL.init(string:)))
            XCTAssertEqual(url.scheme, ProfilePhotoSource.cachedPhotoScheme)
            XCTAssertEqual(url.lastPathComponent, digest)
        }
        XCTAssertFalse(http.sentPaths.contains { $0.contains("/switch") })
    }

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
        let suggested = profiles.add(name: "New viewer", activeAccountIDs: [account.id], avatarEmoji: "X", avatarPhotoDeclined: false)
        let ambiguous = profiles.add(name: "Shared viewer", activeAccountIDs: [account.id, "other"], avatarEmoji: "X", avatarPhotoDeclined: false)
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
        XCTAssertEqual(profiles.profiles.first { $0.id == suggested.id }?.avatarImageURL, updated)
        XCTAssertEqual(profiles.profiles.first { $0.id == ambiguous.id }, ambiguous)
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
