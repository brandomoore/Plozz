import AppKit
import CoreModels
import FeatureAuthCore
import ProviderPlex
import ProviderSilo
import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacProfileAvatarTests: XCTestCase {
    private func restoredChooser(store: AccountStore, members: [(Profile, Account)]) throws -> MacSession {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let profiles = ProfileStore(defaults: defaults)
        let local = Profile(id: ProfileStore.defaultProfileID, name: "Local")
        profiles.saveProfiles([local] + members.map { $0.0 })
        profiles.setFirstRunProfileSetupComplete(true)
        profiles.setActiveAccountIDs([], forProfile: local.id)
        for (profile, account) in members {
            profiles.setActiveAccountIDs([account.id], forProfile: profile.id)
        }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { store }
        return session
    }

    private func portraitBytes(_ color: Color) throws -> Data {
        try XCTUnwrap(ImageRenderer(content: color.frame(width: 16, height: 16)).nsImage?.tiffRepresentation)
    }

    private func portraitColor(_ image: NSImage?) throws -> NSColor {
        let bytes = try XCTUnwrap(image?.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: bytes))
        return try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    }

    func testEmbyRecoversLegacyAndSyncedPhotosOncePerAccountAndKeepsLastGoodImage() async throws {
        actor Photos {
            var response: LoopbackHTTPServer.Response
            init(_ bytes: Data) { response = .init(body: bytes) }
            func set(_ value: LoopbackHTTPServer.Response) { response = value }
        }
        let photos = try Photos(portraitBytes(.red))
        let server = try LoopbackHTTPServer { request in
            guard request.target.hasPrefix("/Users/viewer/Images/Primary?"),
                  request.headers["authorization"]?.contains("fixture-token") == true,
                  !request.target.contains("api_key") else { return .init(status: 401) }
            return await photos.response
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let avatar = base.appendingPathComponent("Users/viewer/Images/Primary")
        let account = Account(server: .init(id: UUID().uuidString, name: "Cinema", baseURL: base, provider: .emby),
                              userID: "viewer", userName: "Viewer", avatarURL: avatar, deviceID: "test")
        let store = AccountStore(secureStore: InMemorySecureStore())
        try store.add(account, token: "fixture-token")
        let legacy = Profile(name: "Older", avatarImageURL: avatar.absoluteString + "?api_key=old-fixture")
        let synced = Profile(name: "Synced", avatarPhotoSource: .init(accountID: account.mediaLinkSourceID))
        var custom = Profile(name: "Custom")
        MacAvatarChoice.emoji("🌙", color: nil).apply(to: &custom)
        let members = [(legacy, account), (synced, account), (custom, account)]
        let first = try restoredChooser(store: store, members: members)
        await first.portraits.load(first)
        for profile in [legacy, synced] {
            XCTAssertGreaterThan(try portraitColor(first.portraits[profile]).redComponent, 0.8)
        }
        XCTAssertNil(first.portraits[custom])
        let initial = await server.requests
        XCTAssertEqual(initial.count, 1)
        let second = try restoredChooser(store: store, members: members)
        let previous = OfflineMode.shared.isEnabled
        defer { OfflineMode.shared.setEnabled(previous) }
        OfflineMode.shared.setEnabled(true)
        await second.portraits.load(second)
        XCTAssertGreaterThan(try portraitColor(second.portraits[legacy]).redComponent, 0.8)
        let offlineRequests = await server.requests
        XCTAssertEqual(offlineRequests.count, 1)
        OfflineMode.shared.setEnabled(false)
        await photos.set(.init(status: 503))
        await second.portraits.load(second)
        XCTAssertGreaterThan(try portraitColor(second.portraits[synced]).redComponent, 0.8)
        await photos.set(.init(body: try portraitBytes(.blue)))
        await second.portraits.load(second)
        XCTAssertGreaterThan(try portraitColor(second.portraits[legacy]).blueComponent, 0.8)
        await photos.set(.init(status: 404))
        await second.portraits.load(second)
        XCTAssertNil(second.portraits[legacy])
        XCTAssertNil(second.portraits[synced])
        XCTAssertNil(second.viewer)
        XCTAssertNil(second.library)
    }

    func testEmbyPhotoCannotLandAfterMembershipIsRemoved() async throws {
        let store = AccountStore(secureStore: InMemorySecureStore())
        let profile = Profile(name: "Viewer", avatarPhotoSource: .init(accountID: UUID().uuidString))
        let bytes = try portraitBytes(.blue)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfileStore(defaults: defaults)
        let server = try LoopbackHTTPServer { _ in
            profiles.setActiveAccountIDs([], forProfile: profile.id)
            return .init(body: bytes)
        }
        addTeardownBlock { await server.stop() }
        let account = Account(id: try XCTUnwrap(profile.avatarPhotoSource?.accountID),
                              server: .init(id: suite, name: "Cinema", baseURL: try await server.start(), provider: .emby),
                              userID: "viewer", userName: "Viewer", deviceID: "test")
        try store.add(account, token: "fixture")
        profiles.saveProfiles([Profile(id: ProfileStore.defaultProfileID, name: "Local"), profile])
        profiles.setActiveAccountIDs([], forProfile: ProfileStore.defaultProfileID)
        profiles.setActiveAccountIDs([account.id], forProfile: profile.id)
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { store }
        await session.portraits.load(session)
        XCTAssertEqual(try profiles.readActiveAccountIDs(forProfile: profile.id), [])
        XCTAssertNil(session.portraits[profile])
    }

    func testSuggestedJellyfinPhotoNeedsOneExplicitMembershipAndRespectsOptOut() async throws {
        let bytes = try portraitBytes(.red)
        let server = try LoopbackHTTPServer { request in
            guard request.target.hasPrefix("/Users/viewer/Images/Primary?") else { return .init(status: 404) }
            return .init(body: bytes)
        }
        addTeardownBlock { await server.stop() }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let account = Account(server: .init(id: UUID().uuidString, name: "Cinema", baseURL: try await server.start(),
                                            provider: .jellyfin), userID: "viewer", userName: "Viewer", deviceID: "test")
        try store.add(account, token: "fixture")
        var suggested = Profile(name: "Suggested", avatarEmoji: "🎬")
        suggested.avatarPhotoDeclined = false
        var optedOut = Profile(name: "Custom")
        MacAvatarChoice.symbol("star.fill", color: 2).apply(to: &optedOut)
        var ambiguous = Profile(name: "Ambiguous")
        ambiguous.avatarPhotoDeclined = false
        let session = try restoredChooser(store: store, members: [(suggested, account), (optedOut, account), (ambiguous, account)])
        session.profiles.setActiveAccountIDs([account.id, "missing"], forProfile: ambiguous.id)
        await session.portraits.load(session)
        XCTAssertNotNil(session.portraits[suggested])
        XCTAssertNil(session.portraits[optedOut])
        XCTAssertNil(session.portraits[ambiguous])
    }

    func testRestoredChooserLoadsDistinctSiloAndSubsonicPortraitsWithoutActivation() async throws {
        let red = try portraitBytes(.red)
        let blue = try portraitBytes(.blue)
        let server = try LoopbackHTTPServer { request in
            guard let url = URLComponents(string: request.target) else { return .init(status: 400) }
            switch url.path {
            case "/api/v2/profiles":
                guard request.headers["authorization"] == "Bearer silo-fixture",
                      request.headers["x-profile-id"] == "viewer" else { return .init(status: 403) }
                return .json("""
                    {"items":[{"id":"other","name":"Other","has_pin":false,"is_child":false,"avatar_url":"/avatars/other"},
                              {"id":"viewer","name":"Viewer","has_pin":false,"is_child":false,"avatar_url":"/avatars/viewer"}]}
                    """)
            case "/avatars/viewer":
                return .init(headers: ["Content-Type": "image/tiff"], body: red)
            case "/rest/getAvatar.view":
                guard let query = url.queryItems, query.contains(.init(name: "username", value: "listener")),
                      query.contains(.init(name: "apiKey", value: "music-fixture")) else { return .init(status: 403) }
                return .init(headers: ["Content-Type": "image/tiff"], body: blue)
            default: return .init(status: 404)
            }
        }
        addTeardownBlock { await server.stop() }
        let baseURL = try await server.start()
        let store = AccountStore(secureStore: InMemorySecureStore())
        let tokens = try JSONDecoder().decode(SiloTokenPair.self, from: Data("""
            {"access_token":"silo-fixture","refresh_token":"refresh-fixture","expires_in":3600,"user":{"id":"owner","username":"Owner"}}
            """.utf8))
        let viewer = try JSONDecoder().decode(SiloProfile.self, from: Data("""
            {"id":"viewer","name":"Viewer","has_pin":false,"is_child":false}
            """.utf8))
        let silo = try store.registerAuthenticatedSession(.init(
            server: .init(id: UUID().uuidString, name: "Silo", baseURL: baseURL, provider: .silo),
            userID: "owner:viewer", userName: "Viewer", deviceID: "test",
            accessToken: SiloCredential(tokens: tokens, profile: viewer, profileToken: nil).encoded())).account
        let music = try store.registerAuthenticatedSession(.init(
            server: .init(id: UUID().uuidString, name: "Music", baseURL: baseURL, provider: .subsonic),
            userID: "listener", userName: "Listener", deviceID: "test",
            accessToken: #"{"username":"listener","apiKey":"music-fixture"}"#)).account
        let filmProfile = Profile(name: "Viewer", avatarPhotoSource: .init(accountID: silo.id))
        let musicProfile = Profile(name: "Listener", avatarPhotoSource: .init(accountID: music.id))
        let session = try restoredChooser(store: store, members: [(filmProfile, silo), (musicProfile, music)])

        await session.portraits.load(session)

        XCTAssertGreaterThan(try portraitColor(session.portraits[filmProfile]).redComponent, 0.8)
        XCTAssertGreaterThan(try portraitColor(session.portraits[musicProfile]).blueComponent, 0.8)
        XCTAssertNil(session.viewer)
        XCTAssertNil(session.library)
    }

    func testRestoredChooserFindsProtectedPlexHomePortraitWithoutSwitchingUsers() async throws {
        let bytes = try portraitBytes(.blue)
        let server = try LoopbackHTTPServer { request in
            guard request.target == "/avatars/member", request.headers["x-plex-token"] == nil else { return .init(status: 404) }
            return .init(headers: ["Content-Type": "image/tiff"], body: bytes)
        }
        addTeardownBlock { await server.stop() }
        let baseURL = try await server.start()
        let store = AccountStore(secureStore: InMemorySecureStore())
        let ownerURL = baseURL.appendingPathComponent("avatars/owner")
        var login = UserSession(server: .init(id: UUID().uuidString, name: "Cinema", baseURL: baseURL, provider: .plex),
                                userID: "owner", userName: "Owner", avatarURL: ownerURL,
                                deviceID: "test", accessToken: "server-fixture")
        login.plexAccountToken = "home-fixture"
        let owner = try store.registerAuthenticatedSession(login).account
        let member = Profile(name: "Member", linkedAccountID: owner.id, plexHomeUserID: "member",
                             plexHomeUserAccountID: owner.id, plexHomeUserRequiresPIN: true)
        let session = try restoredChooser(store: store, members: [(member, owner)])
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/api/v2/home/users", json: """
            {"users":[{"uuid":"owner","title":"Owner","admin":true,"protected":false,"thumb":"\(ownerURL.absoluteString)"},
                      {"uuid":"member","title":"Member","protected":true,"thumb":"\(baseURL.absoluteString)/avatars/member"}]}
            """)
        session.plexHome.client = { PlexAuthClient(deviceProfile: .init(clientIdentifier: $0), http: http) }

        await session.portraits.load(session)

        XCTAssertNotNil(session.portraits[member])
        XCTAssertEqual(http.sentPaths, ["/api/v2/home/users"])
        XCTAssertTrue(http.sentHeaders.first?["X-Plex-Token"] == "home-fixture")
        let requests = await server.requests
        XCTAssertEqual(requests.map(\.target), ["/avatars/member"])
        XCTAssertNil(session.plexHome.pending)
        XCTAssertNil(session.viewer)
        XCTAssertNil(session.library)
    }

    func testChooserRespectsPhotoChoiceAndNeverSubstitutesPlexOwnerForMember() throws {
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        let account = Account(server: server, userID: "owner", userName: "Owner", deviceID: "fixture")
        var profile = Profile(name: "Viewer", linkedAccountID: account.id, plexHomeUserID: "viewer",
                              plexHomeUserAccountID: account.id)
        XCTAssertEqual(MacProfilePortraits.source(for: profile, members: [account]),
                       .init(accountID: account.id, homeUserID: "viewer"))
        XCTAssertNil(MacProfilePortraits.source(for: profile, members: []))
        MacAvatarChoice.emoji("🍿", color: nil).apply(to: &profile)
        XCTAssertNil(MacProfilePortraits.source(for: profile, members: [account]))
        profile.setAvatarPhoto(nil, source: .init(accountID: account.mediaLinkSourceID, homeUserID: "other"))
        XCTAssertEqual(MacProfilePortraits.source(for: profile, members: [account]),
                       .init(accountID: account.id, homeUserID: "other"))
        profile.avatarPhotoFallbackURL = "https://plex.tv/users/other/avatar?X-Plex-Token=fixture"
        XCTAssertNil(MacProfileAvatar.publicURL(profile))
    }

    func testEmojiAndSymbolEditsSurviveRestoreAndNameOnlyEdit() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults)
        session.restore { store }
        let original = try XCTUnwrap(session.roster.first)
        try session.saveProfile(original, name: "  Movie Night  ", avatar: .emoji("🍿", color: 13))
        let emoji = try XCTUnwrap(session.roster.first)
        XCTAssertEqual(emoji.name, "Movie Night")
        try session.saveProfile(emoji, name: "Screening", symbol: emoji.avatarSymbol)
        let restored = MacSession(defaults: defaults)
        restored.restore { store }
        let current = try XCTUnwrap(restored.roster.first)
        XCTAssertEqual(current.avatarEmoji, "🍿")
        XCTAssertEqual(current.avatarEmojiColorIndex, 13)
        XCTAssertThrowsError(try restored.saveProfile(emoji, name: "Stale", avatar: .emoji("🍕", color: nil)))
        try restored.saveProfile(current, name: current.name, avatar: .symbol(current.avatarSymbol, color: 21))
        let symbol = try XCTUnwrap(ProfileStore(defaults: defaults).readProfiles().first)
        XCTAssertNil(symbol.avatarEmoji)
        XCTAssertNil(symbol.avatarEmojiColorIndex)
        XCTAssertEqual(symbol.colorIndex, 21)
        XCTAssertFalse(symbol.awaitsServerPhoto)
    }

    func testOnlyRealCredentialFreeAccountPhotosAreEligible() throws {
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .plex)
        var account = Account(server: server, userID: "u", userName: "Test", deviceID: "fixture")
        XCTAssertFalse(MacAvatarPhoto.eligible(account))
        for address in ["file:///photo.png", "https://plex.tv/users/u/avatar?X-Plex-Token=fixture",
                        "https://plex.tv/assets/default-avatar.png", "https://gravatar.com/avatar/test?d=mm"] {
            account.avatarURL = try XCTUnwrap(URL(string: address))
            XCTAssertFalse(MacAvatarPhoto.eligible(account))
        }
        account.avatarURL = try XCTUnwrap(URL(string: "https://plex.tv/users/u/avatar"))
        XCTAssertTrue(MacAvatarPhoto.eligible(account))
        account.server.provider = .mediaShare
        XCTAssertFalse(MacAvatarPhoto.eligible(account))
    }

    func testPhotoSaveRechecksMembershipAndPersistsOnlyLocalReference() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let session = MacSession(defaults: defaults)
        session.restore { store }
        session.choosingServer = true
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Me", deviceID: "test", accessToken: "fixture"))
        let account = try XCTUnwrap(session.accounts.first)
        let original = try XCTUnwrap(session.roster.first)
        let source = ProfilePhotoSource(accountID: account.id)
        let cache = ProfilePhotoCache.shared
        let pixels = try XCTUnwrap(ImageRenderer(content: Color.red.frame(width: 8, height: 8)).nsImage?.tiffRepresentation)
        let snapshot = try await cache.prepare(.bytes(pixels), source: source)
        let file = try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
            .appendingPathComponent("ServerProfilePhotos").appendingPathComponent(try XCTUnwrap(snapshot.url.host))
        defer { try? FileManager.default.removeItem(at: file) }
        try cache.save(snapshot)
        XCTAssertThrowsError(try cache.read(snapshot.url, for: .init(accountID: account.id, homeUserID: "other")))
        let choice = MacAvatarChoice.photo(.init(account: account, url: snapshot.url))
        let profiles = ProfileStore(defaults: defaults)
        profiles.setActiveAccountIDs([], forProfile: original.id)
        XCTAssertThrowsError(try session.saveProfile(original, name: "Me", avatar: choice))
        profiles.setActiveAccountIDs([account.id], forProfile: original.id)
        try session.saveProfile(original, name: "Me", avatar: choice)
        let saved = try XCTUnwrap(profiles.readProfiles().first)
        XCTAssertEqual(saved.avatarPhotoSource, source)
        XCTAssertEqual(saved.avatarImageURL, snapshot.url.absoluteString)
        XCTAssertNil(saved.avatarPhotoFallbackURL)
        try session.saveProfile(saved, name: "Me", avatar: .emoji("🦊", color: nil))
        let updated = try XCTUnwrap(profiles.readProfiles().first)
        XCTAssertNil(updated.avatarPhotoSource)
        XCTAssertNil(updated.avatarImageURL)
        XCTAssertTrue(updated.avatarPhotoDeclined == true)
    }
}
