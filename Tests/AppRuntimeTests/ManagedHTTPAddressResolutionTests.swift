@testable import AppRuntime
import CoreModels
import CoreSecureStore
import FeatureAuthCore
import Foundation
import MediaTransportCore
import ProviderIPTV
import ProviderJellyfin
import ProviderSilo
@testable import TestSupportNetworking
import XCTest

@MainActor
final class ManagedHTTPAddressResolutionTests: XCTestCase {
    func testIPTVLineupOwnerSurvivesAccountRefreshButNotViewerChange() throws {
        let address = URL(string: "https://iptv.test/list.m3u")!
        let account = Account(id: "iptv", server: MediaServer(id: "playlist", name: "TV", baseURL: address, provider: .iptv),
                              userID: "viewer", userName: "Viewer", deviceID: "device")
        let store = AccountStore(secureStore: InMemorySecureStore())
        try store.add(account, token: IPTVCredential(mode: .playlist, address: address).encoded())
        let suite = "IPTVLineupRefresh.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        let first = profiles.add(name: "First", activeAccountIDs: [account.id])
        profiles.select(first.id)
        let model = AccountsProvidersModel(accountStore: store, registry: ManagedProviderRegistry.make(),
                                           profilesModel: profiles, removedAccountIDs: { [] })
        model.tokenResolver = { store.token(for: $0) }
        func lineupOwner() throws -> IPTVProvider {
            try XCTUnwrap(model.liveTVProviderResolver()(account.id)?.provider as? IPTVProvider)
        }
        model.reloadAccounts()
        let original = try lineupOwner()
        model.reloadAccounts()
        XCTAssertTrue(try lineupOwner() === original)
        let second = profiles.add(name: "Second", activeAccountIDs: [account.id])
        profiles.select(second.id)
        model.reloadAccounts()
        XCTAssertFalse(try lineupOwner() === original)
    }

    func testSharedEmbyRegistrationUsesConnectionCredential() async throws {
        let server = MediaServer(id: "server", name: "Emby", baseURL: URL(string: "https://emby.test")!, provider: .emby)
        let session = UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "device", accessToken: "old")
        let context = ProviderResolutionContext(session: session, accountID: "account", credentialRevision: .init(),
                                                embyConnectionToken: { "renewed" })
        let provider = try ManagedProviderRegistry.make().provider(for: context)
        let origin = try XCTUnwrap(provider as? any AuthenticatedHTTPOriginProviding)
        let token = try await origin.resolveAuthenticatedHTTPToken(stored: session.accessToken)
        XCTAssertEqual(token, "renewed")
    }

    func testRestoredEmbyConnectionExchangesOnceForBrowsingAndPlayback() async throws {
        let address = URL(string: "https://emby.test/emby")!
        let server = MediaServer(id: "server", name: "Emby", baseURL: address, provider: .emby)
        var saved = UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "device", accessToken: "expired")
        saved.embyConnectGrant = .init(serverID: server.id, localUserID: saved.userID, addresses: [address],
                                      connectUserID: "cloud", accessKey: "grant")
        let secure = InMemorySecureStore()
        let account = try AccountStore(secureStore: secure).registerAuthenticatedSession(saved).account
        let store = AccountStore(secureStore: secure)
        let suite = "EmbyRestoration.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hub = AccountsProvidersModel(accountStore: store, registry: ProviderRegistry(),
            profilesModel: ProfilesModel(store: ProfileStore(defaults: defaults)), removedAccountIDs: { [] })
        let http = RecordingHTTPClient()
        let probe = RecordingHTTPClient()
        probe.stub(pathSuffix: "/System/Info/Public", json: #"{"Id":"server"}"#)
        http.stub(pathSuffix: "/System/Info/Public", json: #"{"Id":"server"}"#)
        http.stub(pathSuffix: "/Connect/Exchange", json: #"{"LocalUserId":"viewer","AccessToken":"fresh"}"#)
        http.stub(pathSuffix: "/Users/viewer", json: #"{"Id":"viewer","Name":"Viewer"}"#)
        http.stub(pathSuffix: "/Views", json: #"{"Items":[]}"#)
        hub.embyConnectService = { .init(deviceID: $0, http: http) }
        hub.registry.register(.emby) { context in
            JellyfinProvider(session: context.session, accountID: context.accountID, credentialRevision: context.credentialRevision,
                             http: http, embyConnectionToken: context.embyConnectionToken, addressProbe: probe)
        }
        hub.tokenResolver = { store.token(for: $0) }
        hub.reloadAccounts()
        let provider = try XCTUnwrap(hub.provider(forAccountID: account.id))
        let resolver = ManagedAuthenticatedHTTPResolver()
        hub.configureAuthenticatedHTTP(resolver)
        let locator = try AuthenticatedHTTPPlaybackLocator(provider: .emby, accountID: account.id,
            credentialRevision: account.credentialRevision, itemID: "movie", deliveryMode: .directFile,
            resource: .init(pathBase: .configuredBaseURL, path: "Videos/movie/stream"))
        async let playback = resolver.resolve(locator)
        _ = try await provider.libraries()
        let url = try await playback
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "api_key" })?.value, "fresh")
        XCTAssertEqual(http.sent.filter { $0.path == "/Connect/Exchange" }.count, 1)
        let views = try XCTUnwrap(http.sent.first { $0.path.hasSuffix("/Views") })
        XCTAssertTrue(views.headers["Authorization"]?.contains("Token=\"fresh\"") == true)

        let alias = URL(string: "https://alias.test/emby")!
        try store.updateServerAddresses(expected: account, alternatives: [alias])
        hub.reloadAccounts(updatingServerAddressesFor: account.id)
        try store.updateServerAddresses(expected: XCTUnwrap(hub.accounts.first), alternatives: [])
        hub.reloadAccounts(updatingServerAddressesFor: account.id)
        probe.error = .conflict
        let art = address.appendingPathComponent("Items/movie/Images/Primary")
        XCTAssertNil(provider.reauthenticatedImageURL(art, maxWidth: nil))
        do {
            _ = try await resolver.resolve(locator)
            XCTFail("A retained token must not authorize an unverified single route.")
        } catch { XCTAssertEqual(error as? AppError, .serverUnreachable) }
        do {
            _ = try await provider.libraries()
            XCTFail("Browsing must also verify the remaining route.")
        } catch { XCTAssertEqual(error as? AppError, .serverUnreachable) }
        XCTAssertEqual(http.sent.filter { $0.path.hasSuffix("/Views") }.count, 1)
    }

    func testUnlockRefreshesActiveSiloLibrariesWithoutPublishingANewSignIn() async throws {
        let account = Account(id: "silo", server: .init(id: "server", name: "Silo",
            baseURL: URL(string: "https://silo.test")!, provider: .silo),
            userID: "user:viewer", userName: "Viewer", deviceID: "device")
        let store = AccountStore(secureStore: InMemorySecureStore())
        let saved = try JSONDecoder().decode(SiloCredential.self, from: Data("""
            {"loginID":"\(UUID())","accountID":"user","profileID":"viewer","accessToken":"fixture",
             "refreshToken":"refresh","expiresAt":2000000000}
            """.utf8))
        try store.add(account, token: saved.encoded())
        store.setActiveAccountIDs([account.id])
        let suite = "SiloUnlock.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        let hub = AccountsProvidersModel(accountStore: store, registry: ProviderRegistry(),
                                         profilesModel: profiles, removedAccountIDs: { [] })
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/verify-pin", json: #"{"valid":true,"profile_token":"fresh"}"#)
        http.stub(pathSuffix: "/user/libraries", json: #"{"items":[{"id":"movies","name":"Movies","type":"movie"}]}"#)
        hub.registry.register(.silo) { try SiloProvider(context: $0, credentials: store, http: http) }
        hub.tokenResolver = { store.token(for: $0) }
        hub.reloadAccounts()
        hub.onLocalAccountAuthentication = { _ in XCTFail("Unlock is not a new account sign-in") }
        XCTAssertNil(hub.profileUnlockAccount(for: .profilePINRequired(accountID: account.id, revision: CredentialRevision())))
        let target = try XCTUnwrap(hub.profileUnlockAccount(for: .profilePINRequired(accountID: account.id, revision: account.credentialRevision)))
        let generation = hub.activeSignInGeneration
        let recovery = hub.makeAccountReauthentication(account: target, profilePINOnly: true, isAuthorized: { true }, onComplete: {})
        let submitted = try XCTUnwrap(recovery.submitProfilePIN("1234"))
        await submitted.value
        XCTAssertGreaterThan(hub.activeSignInGeneration, generation)
        XCTAssertEqual(store.loadAccounts(), [account])
        XCTAssertEqual(hub.activeAccountIDs, [account.id])
        let provider = try XCTUnwrap(hub.homeAccounts.first?.provider)
        let libraries = try await provider.libraries()
        XCTAssertEqual(libraries.map(\.id), ["movies"])
        XCTAssertEqual(http.sent.last?.headers["X-Profile-Token"], "fresh")
    }

    func testSiloResumeGrantSurvivesOnlySameViewerAndLoginRefreshes() async throws {
        let account = Account(id: "a", server: MediaServer(id: "server1", name: "Silo",
            baseURL: URL(string: "https://silo.test")!, provider: .silo),
            userID: "user:viewer", userName: "Viewer", deviceID: "device")
        func newLogin() throws -> String {
            try JSONDecoder().decode(SiloCredential.self, from: Data("""
                {"loginID":"\(UUID())","accountID":"user","profileID":"viewer","accessToken":"fixture",
                 "refreshToken":"refresh","expiresAt":2000000000}
                """.utf8)).encoded()
        }
        let store = AccountStore(secureStore: InMemorySecureStore())
        try store.add(account, token: newLogin())
        store.setActiveAccountIDs([account.id])
        let suite = "SiloResumeGrant.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        let model = AccountsProvidersModel(accountStore: store, registry: ProviderRegistry(),
                                          profilesModel: profiles, removedAccountIDs: { [] })
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/catalog/items/movie:1", json: """
            {"content_id":"movie:1","type":"movie","title":"Movie","position_seconds":125,
             "versions":[{"file_id":"42","resolution":"1080p","codec_video":"h264","codec_audio":"aac",
             "container":"mkv","duration":600,"file_size":100,"bitrate":1000}]}
            """)
        http.stub(pathSuffix: "/playback/capabilities", json: """
            {"installation_id":"server1","protocol_versions":[3],"features":["fixed_media_file_v1"],
             "deliveries":["original_http"],"state":"available","allowed":true}
            """)
        http.stub(pathSuffix: "/playback/start", json: """
            {"protocol_version":3,"outcome":"playable","session_id":"s1","playback_plan":{
             "protocol_version":3,"delivery":"original_http","effective_media_file_id":"42",
             "stream":{"url":"https://silo.test/api/v2/stream/s1","headers":{},"header_refresh":"none"},
             "timeline":{"source_start_seconds":0,"player_start_seconds":0,"timeline_offset_seconds":0,"can_seek_anywhere":true},
             "subtitle":{"mode":"none","inventory":[]}}}
            """)
        model.registry.register(.silo) { try SiloProvider(context: $0, credentials: store, http: http) }
        model.tokenResolver = { store.token(for: $0) }
        model.reloadAccounts()
        let retained = try XCTUnwrap(model.homeAccounts.first?.provider)
        model.reloadAccounts()
        func resumeGrant(from provider: any MediaProvider) async throws -> AuthenticatedHTTPPlaybackLocator {
            let request = try await provider.playbackInfo(for: "movie:1")
            XCTAssertEqual(request.startPosition, 125)
            guard case .authenticatedHTTP(let locator) = request.playbackSource else {
                XCTFail("Expected an opaque Silo grant")
                throw AppError.invalidResponse
            }
            return locator
        }
        let locator = try await resumeGrant(from: retained)
        let resolver = ManagedAuthenticatedHTTPResolver()
        resolver.configure { locator in
            guard let current = model.provider(forAccountID: locator.accountID) as? SiloProvider else {
                throw AppError.unauthorized
            }
            return .init(provider: current.kind, accountID: current.accountID,
                         credentialRevision: current.credentialRevision, baseURL: current.session.server.baseURL,
                         token: current.session.accessToken, resourceResolver: current)
        }
        model.reloadAccounts()
        let url = try await resolver.resolve(locator)
        XCTAssertEqual(url.path, "/api/v2/stream/s1")
        let other = profiles.add(name: "Other", activeAccountIDs: [account.id])
        profiles.select(other.id)
        model.reloadAccounts()
        do {
            _ = try await resolver.resolve(locator)
            XCTFail("A different Plozz profile must not inherit the first viewer's stream")
        } catch { XCTAssertEqual(error as? AppError, .notFound) }
        let next = try XCTUnwrap(model.homeAccounts.first?.provider)
        let previousLogin = try await resumeGrant(from: next)
        try store.replaceAuthenticatedSession(account.session(token: newLogin()), expected: XCTUnwrap(model.accounts.first))
        model.reloadAccounts()
        do {
            _ = try await resolver.resolve(previousLogin)
            XCTFail("Replacing a login must retire its grants")
        } catch {
            guard case .authentication = error as? MediaTransportError else {
                return XCTFail("Expected the credential revision check to reject the old grant")
            }
        }
        let signedIn = try XCTUnwrap(model.homeAccounts.first?.provider)
        let currentLogin = try await resumeGrant(from: signedIn)
        try store.remove(id: account.id)
        model.reloadAccounts()
        do {
            _ = try await resolver.resolve(currentLogin)
            XCTFail("Removing an account must retire its grants")
        } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
    }

    func testOnlyJellyfinOriginalVideoLeavesThePlaybackSessionOutOfItsAddress() async throws {
        func address(_ provider: ProviderKind, path: String = "Videos/movie/stream.mkv",
                     staticName: String = "static", session: String?) async throws -> URL {
            let resolver = ManagedAuthenticatedHTTPResolver()
            let revision = CredentialRevision()
            resolver.configure { _ in
                .init(provider: provider, accountID: "account", credentialRevision: revision,
                      baseURL: URL(string: "https://server.test")!, token: "credential")
            }
            return try await resolver.resolve(AuthenticatedHTTPPlaybackLocator(
                provider: provider, accountID: "account", credentialRevision: revision,
                itemID: "movie", deliveryMode: .directFile,
                resource: AuthenticatedHTTPResource(
                    pathBase: .configuredBaseURL, path: path,
                    queryItems: [AuthenticatedHTTPQueryItem(name: staticName, value: "true")]
                ),
                playSessionID: session
            ))
        }
        let prepared = try await address(.jellyfin, session: nil)
        let played = try await address(.jellyfin, session: "fresh")
        XCTAssertEqual(prepared, played)
        let live = try await address(.jellyfin, staticName: "Static", session: "fresh")
        let audio = try await address(.jellyfin, path: "Audio/song/stream", session: "fresh")
        let emby = try await address(.emby, session: "fresh")
        for url in [live, audio, emby] { XCTAssertTrue(url.absoluteString.contains("fresh"), url.path) }
    }

    func testResolvedOriginUsesItsBasePathAndRejectsAnAddressEditDuringSuspension() async throws {
        for changeDuringResolution in [false, true] {
            let resolver = ManagedAuthenticatedHTTPResolver()
            let origin = HeldHTTPOrigin()
            let revision = CredentialRevision()
            var scope = "before"
            resolver.configure { _ in
                .init(provider: .jellyfin, accountID: "account", credentialRevision: revision,
                      baseURL: URL(string: "https://original.test/old")!, token: "credential",
                      originProvider: origin, connectionScopeKey: scope)
            }
            let locator = try AuthenticatedHTTPPlaybackLocator(
                provider: .jellyfin, accountID: "account", credentialRevision: revision,
                itemID: "movie", deliveryMode: .directFile,
                resource: AuthenticatedHTTPResource(pathBase: .configuredBaseURL, path: "Videos/movie/stream")
            )
            let task = Task { try await resolver.resolve(locator) }
            await origin.waitUntilResolving()
            if changeDuringResolution { scope = "after" }
            await origin.release()
            do {
                let result = try await task.value
                XCTAssertFalse(changeDuringResolution)
                XCTAssertEqual(result.host, "192.168.1.50")
                XCTAssertEqual(result.path, "/local/Videos/movie/stream")
            } catch {
                XCTAssertTrue(changeDuringResolution)
            }
        }
    }
}

private actor HeldHTTPOrigin: AuthenticatedHTTPOriginProviding {
    nonisolated let authenticatedHTTPOrigin = URL(string: "http://192.168.1.50/local")!
    private var pending: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    func resolveAuthenticatedHTTPOrigin() async throws -> URL {
        await withCheckedContinuation {
            pending = $0
            observer?.resume()
            observer = nil
        }
        return authenticatedHTTPOrigin
    }
    func waitUntilResolving() async {
        if pending != nil { return }
        await withCheckedContinuation { observer = $0 }
    }
    func release() { pending?.resume(); pending = nil }
}
