import CoreModels
import CoreNetworking
import XCTest
@testable import SeerService

final class SeerAccountConnectionsTests: XCTestCase {
    private let url = URL(string: "https://requests.example.test/seerr")!

    func testMigrationKeepsMappedUserAndDoesNotEnrollLaterProfiles() throws {
        let store = InMemorySeerAccountConnectionStore()
        var existing = Profile(id: "existing", name: "Existing")
        existing.seerrUserID = 42
        existing.seerrUserName = "Saved user"
        existing.seerrServerIdentity = SeerServerIdentity(baseURL: url)
        let key = SeerConnection(baseURL: url, apiKey: "fixture-api-key")
        try store.migrateLegacy(key, profiles: [existing])
        let state = try store.load(profileID: existing.id)
        XCTAssertEqual(state.connections.count, 1)
        XCTAssertEqual(state.selected?.config.userId, 42)
        XCTAssertEqual(state.selected?.accountName, "Saved user")
        XCTAssertFalse(state.offersChoice)
        let later = Profile(id: "later", name: "Later")
        try store.migrateLegacy(key, profiles: [existing, later])
        XCTAssertTrue(try store.load(profileID: later.id).connections.isEmpty)
    }

    @MainActor
    func testLateLegacyImportAfterEmptyMigrationReloadsOnlyEligibleProfiles() async throws {
        let store = SeerAccountConnectionStore(secureStore: SeerFixtureSecureStore())
        var profile = Profile(id: "waiting", name: "Waiting")
        profile.seerrUserID = 42
        profile.seerrServerIdentity = SeerServerIdentity(baseURL: url)
        let disconnected = Profile(id: "disconnected", name: "Disconnected")
        let configured = Profile(id: "configured", name: "Configured")
        let profiles = [profile, disconnected, configured]
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: SeerRecordingHTTPClient())
        service.configureProfiles(store: store, profiles: profiles, current: { profile })
        var empty = SeerProfileConnections()
        empty.configured = true
        try store.save(empty, profileID: disconnected.id)
        var existing = SeerProfileConnections()
        existing.configured = true
        existing.connections = [.init(id: UUID(), baseURL: url, name: "", credential: .session(credential(userID: 10)))]
        existing.defaultID = existing.connections.first?.id
        try store.save(existing, profileID: configured.id)

        try store.importLegacyIfAbsent(.init(baseURL: url, apiKey: "fixture-api-key"), profiles: profiles)
        await service.reloadConnection()

        XCTAssertTrue(service.isConfigured)
        XCTAssertEqual(service.requestIdentity, .user(id: 42, server: SeerServerIdentity(baseURL: url)))
        XCTAssertTrue(try store.load(profileID: disconnected.id).connections.isEmpty)
        XCTAssertEqual(try store.load(profileID: configured.id), existing)
        try store.importLegacyIfAbsent(.init(baseURL: url, apiKey: "replacement"), profiles: profiles)
        XCTAssertEqual(try store.load(profileID: profile.id).selected?.config.apiKey, "fixture-api-key")
    }

    @MainActor
    func testSetupServerSurvivesServiceRecreationWithoutConfiguringRequests() throws {
        let secure = SeerFixtureSecureStore()
        let profile = Profile(id: "first", name: "First")
        func makeService() -> SeerService {
            let service = SeerService(connectionStore: InMemorySeerConnectionStore())
            service.configureProfiles(store: SeerAccountConnectionStore(secureStore: secure),
                                      profiles: [profile], current: { profile })
            return service
        }
        let selected = URL(string: "https://plex.example.test:15056/seerr")!
        let original = makeService()
        let revision = original.connectionRevision
        try original.rememberSetupServer(selected, expectedProfileID: profile.id)
        XCTAssertEqual(original.connectionRevision, revision)

        let restored = makeService()
        XCTAssertEqual(restored.profileConnections.setupServer?.canonicalURL, selected.absoluteString)
        XCTAssertFalse(restored.isConfigured)
        XCTAssertTrue(restored.profileConnections.connections.isEmpty)
        try restored.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: restored.connectionRevision)
        XCTAssertNil(makeService().profileConnections.setupServer)
    }

    @MainActor
    func testSetupServerRejectsCrossProfileWritesAndSecretBearingAddresses() throws {
        let first = Profile(id: "first", name: "First")
        let second = Profile(id: "second", name: "Second")
        var current = first
        let service = SeerService(connectionStore: InMemorySeerConnectionStore())
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(),
                                  profiles: [first, second], current: { current })
        try service.rememberSetupServer(url, expectedProfileID: first.id)
        current = second
        XCTAssertThrowsError(try service.rememberSetupServer(url, expectedProfileID: first.id))
        XCTAssertNil(service.profileConnections.setupServer)
        XCTAssertThrowsError(try service.rememberSetupServer(
            URL(string: "https://fixture:secret@example.test")!, expectedProfileID: second.id
        ))
        XCTAssertNil(service.profileConnections.setupServer)
        current = first
        service.synchronizeProfile()
        XCTAssertEqual(service.profileConnections.setupServer, SeerServerIdentity(baseURL: url))
    }

    @MainActor
    func testProfileSwitchRejectsLateSignInAndDoesNotBorrowConnection() throws {
        let first = Profile(id: "first", name: "First")
        let second = Profile(id: "second", name: "Second")
        var current = first
        let service = SeerService(connectionStore: InMemorySeerConnectionStore())
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [first, second], current: { current })
        let revision = service.connectionRevision
        let generation = service.requestAuthorizationGeneration
        current = second
        XCTAssertThrowsError(try service.saveAccount(
            account(), expectedProfileID: first.id, expectedRevision: revision
        ))
        XCTAssertFalse(service.isConfigured)
        XCTAssertNotEqual(service.requestAuthorizationGeneration, generation)
        XCTAssertTrue(service.profileConnections.connections.isEmpty)
    }

    @MainActor
    func testExplicitAccountsKeepDefaultAndDirectoryUsersAreNotConnections() throws {
        let profile = Profile(id: "first", name: "First")
        let service = SeerService(connectionStore: InMemorySeerConnectionStore())
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
        try service.saveAccount(account(userID: 10), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let savedDefault = service.profileConnections.defaultID
        XCTAssertFalse(service.profileConnections.offersChoice)
        try service.saveAccount(account(userID: 20), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        XCTAssertEqual(service.profileConnections.defaultID, savedDefault)
        XCTAssertEqual(service.profileConnections.selected?.config.session?.userID, 10)
        XCTAssertTrue(service.profileConnections.offersChoice)
        XCTAssertFalse(service.profileConnections.askEachTime)
    }

    func testSessionStripsKeyAndActingUserAndRefusesCrossOriginRedirects() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/request", json: #"{"id":17,"status":1}"#)
        var config = SeerConfig(baseURL: url, session: credential())
        config.apiKey = "must-not-be-sent"
        config.userId = 999
        let client = SeerClient(config: config, http: http)
        _ = try await client.createRequest(SeerRequestBody(mediaType: "movie", mediaId: 17), actingUserID: 999)
        let sent = try XCTUnwrap(http.lastSent(pathSuffix: "/request"))
        XCTAssertNil(sent.headers["X-Api-Key"])
        XCTAssertNil(sent.headers["X-API-User"])
        XCTAssertEqual(sent.headers["Cookie"], "connect.sid=fixture-session")
        XCTAssertEqual(sent.redirectPolicy, .sameOrigin)
    }

    func testLocalSignInPrimesCSRFAndVerifiesRealUser() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/settings/public", json: #"{"initialized":true,"localLogin":true}"#,
                  headers: ["Set-Cookie": "XSRF-TOKEN=csrf-token; Path=/"])
        http.stub(pathSuffix: "/auth/local", json: #"{"id":18}"#,
                  headers: ["Set-Cookie": "connect.sid=fixture-session; Path=/seerr/api; HttpOnly"])
        http.stub(pathSuffix: "/auth/me", json: #"{"id":18,"displayName":"Pat","permissions":8}"#)
        let result = try await SeerAuthentication(baseURL: url, http: http).password(
            username: "pat@example.test", password: "fixture-password", local: true
        )
        XCTAssertEqual(result.user.id, 18)
        XCTAssertEqual(http.lastSent(pathSuffix: "/auth/local")?.headers["X-XSRF-TOKEN"], "csrf-token")
        XCTAssertTrue(http.lastSent(pathSuffix: "/auth/me")?.headers["Cookie"]?.contains("connect.sid=fixture-session") == true)
        guard case let .session(session) = result.credential else { return XCTFail("Expected user session") }
        XCTAssertEqual(session.userID, 18)
        XCTAssertEqual(session.permissions, 8)
    }

    func testPublicStatusCannotValidateAnAPIKey() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/settings/public", json: #"{"initialized":true}"#)
        http.stub(pathSuffix: "/auth/me", json: #"{"message":"Unauthorized"}"#, status: 401)
        do {
            _ = try await SeerAuthentication(baseURL: url, http: http).apiKey("invalid-fixture-key")
            XCTFail("An invalid key must not connect")
        } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
    }

    func testUninitializedServerCannotBeConfiguredBySignIn() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/settings/public", json: #"{"initialized":false}"#)
        do {
            _ = try await SeerAuthentication(baseURL: url, http: http).password(
                username: "fixture", password: "fixture", local: false
            )
            XCTFail("Initial server setup is not a login")
        } catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
        XCTAssertEqual(http.sentPaths, ["/api/v1/settings/public"])
    }

    func testQuickConnectApprovesOnlyTheIssuedCodeAndChecksTheUser() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/settings/public", json: #"{"initialized":true,"mediaServerType":2,"mediaServerLogin":true}"#)
        http.stub(pathSuffix: "/quickconnect/initiate", json: #"{"code":"654321","secret":"fixture-secret"}"#)
        http.stub(pathSuffix: "/quickconnect/authenticate", json: #"{"id":18}"#,
                  headers: ["Set-Cookie": "connect.sid=fixture-jellyfin; Path=/seerr/api"])
        http.stub(pathSuffix: "/auth/me", json: #"{"id":18,"displayName":"Pat","permissions":8,"jellyfinUserId":"fixture-user"}"#)
        let result = try await SeerAuthentication(baseURL: url, http: http).jellyfin { code in
            XCTAssertEqual(code, "654321")
        }
        XCTAssertEqual(result.mediaUserID, "fixture-user")
        XCTAssertEqual(http.lastSent(pathSuffix: "/quickconnect/authenticate")?.json?["secret"] as? String, "fixture-secret")
        XCTAssertFalse(http.sent.contains { $0.headers["X-Emby-Token"] != nil })
    }

    func testSetupChecksQuickConnectWithoutCreatingOrApprovingALogin() async throws {
        for (status, supported) in [(400, true), (404, false)] {
            let http = SeerRecordingHTTPClient()
            http.stub(pathSuffix: "/settings/public", json: #"{"initialized":true,"mediaServerType":2,"mediaServerLogin":true}"#)
            http.stub(pathSuffix: "/quickconnect/check", json: "{}", status: status)
            let methods = try await SeerAuthentication(baseURL: url, http: http).setupMethods()
            XCTAssertEqual(methods.jellyfinQuickConnect, supported)
            let probe = try XCTUnwrap(http.lastSent(pathSuffix: "/quickconnect/check"))
            XCTAssertEqual(probe.method, .get)
            XCTAssertNil(probe.body)
            XCTAssertTrue(probe.queryItems.isEmpty)
            XCTAssertTrue(probe.headers.isEmpty)
            XCTAssertEqual(probe.redirectPolicy, .sameOrigin)
            XCTAssertFalse(probe.allowsAutomaticAddressRetry)
            XCTAssertEqual(http.sentPaths, ["/api/v1/settings/public", "/api/v1/auth/jellyfin/quickconnect/check"])
        }
    }

    func testFailedCapabilityCheckIsNotClassifiedAsAnOlderServer() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/settings/public", json: #"{"initialized":true,"mediaServerType":2,"mediaServerLogin":true}"#)
        http.stub(pathSuffix: "/quickconnect/check", json: "{}", status: 500)
        do {
            _ = try await SeerAuthentication(baseURL: url, http: http).setupMethods()
            XCTFail("A failing server must remain an explicit error, not a password-only capability")
        } catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
    }

    func testNewLoginNeverUsesAnotherLoginCookie() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/settings/public", json: #"{"initialized":true,"localLogin":true}"#)
        http.stub(pathSuffix: "/auth/local", json: #"{"id":18}"#,
                  headers: ["Set-Cookie": "connect.sid=first-session; Path=/seerr/api"])
        http.stub(pathSuffix: "/auth/me", json: #"{"id":18,"permissions":8}"#)
        _ = try await SeerAuthentication(baseURL: url, http: http).password(username: "first", password: "fixture", local: true)
        _ = try await SeerAuthentication(baseURL: url, http: http).methods()
        XCTAssertEqual(http.lastSent(pathSuffix: "/settings/public")?.headers["Cookie"], "")
    }

    func testMissingQuickConnectRouteRequestsPasswordWithoutApprovingACode() async throws {
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/settings/public", json: #"{"initialized":true,"mediaServerType":2,"mediaServerLogin":true}"#)
        http.stub(pathSuffix: "/quickconnect/initiate", json: "{}", status: 404)
        do {
            _ = try await SeerAuthentication(baseURL: url, http: http).jellyfin { _ in
                XCTFail("An unavailable Quick Connect route must not authorize a media login")
            }
            XCTFail("An older server must require explicit password entry")
        } catch {
            XCTAssertEqual(error as? SeerAuthentication.Failure, .quickConnectUnavailable)
        }
        XCTAssertFalse(http.sentPaths.contains { $0.hasSuffix("/quickconnect/authenticate") })
    }

    @MainActor
    func testExpiredSessionNeverFallsBackToHouseholdKey() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        let service = configuredService(profile: profile, http: http)
        var expired = account()
        var session = credential()
        session.expiresAt = .distantPast
        expired = .init(baseURL: url, credential: .session(session), user: expired.user)
        try service.saveAccount(expired, expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let result = await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie))
        XCTAssertEqual(result, .failure(.signInRequired))
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    @MainActor
    func testRequestRechecksKidsPermissionsWithoutSendingMutation() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":2}"#)
        let service = configuredService(profile: profile, http: http)
        service.refusesAdminRequests = { true }
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let revision = service.personalRequestsRevision
        let result = await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie))
        XCTAssertEqual(result, .failure(.noPermission))
        XCTAssertEqual(http.sentPaths, ["/api/v1/auth/me"])
        XCTAssertEqual(service.personalRequestsRevision, revision)
    }

    @MainActor
    func testSessionConflictDoesNotDeleteOrRetryAnExistingRequest() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8}"#)
        http.stub(pathSuffix: "/request", json: #"{"message":"Already requested"}"#, status: 409)
        let service = configuredService(profile: profile, http: http)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let revision = service.personalRequestsRevision
        let result = await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie))
        XCTAssertEqual(result, .failure(.alreadyRequested))
        XCTAssertEqual(http.sentPaths, ["/api/v1/auth/me", "/api/v1/request"])
        XCTAssertEqual(service.personalRequestsRevision, revision)
        XCTAssertNil(service.profileConnections.lastSuccessfulID)
    }

    @MainActor
    func testRequestQualityOptInIsProfileScopedAndIndependentOfAccountChoice() throws {
        let legacy = Data(#"{"connections":[],"rememberLastUsed":false,"askEachTime":true,"configured":true}"#.utf8)
        let decoded = try JSONDecoder().decode(SeerProfileConnections.self, from: legacy)
        XCTAssertFalse(decoded.asksForQuality)
        XCTAssertTrue(decoded.askEachTime)

        let store = SeerAccountConnectionStore(secureStore: SeerFixtureSecureStore())
        let first = Profile(id: "first", name: "First")
        let second = Profile(id: "second", name: "Second")
        var current = first
        let service = SeerService(connectionStore: InMemorySeerConnectionStore())
        service.configureProfiles(store: store, profiles: [first, second], current: { current })
        try service.saveAccount(account(), expectedProfileID: first.id, expectedRevision: service.connectionRevision)
        try enableQualityChoice(service)
        XCTAssertFalse(service.profileConnections.offersChoice)
        current = second
        service.synchronizeProfile()
        XCTAssertFalse(service.profileConnections.asksForQuality)
        current = first
        service.synchronizeProfile()
        XCTAssertTrue(service.profileConnections.asksForQuality)
        try service.updateSelection(defaultID: service.profileConnections.defaultID, rememberLastUsed: false,
                                    askEachTime: true, askForQuality: false)
        let saved = try store.load(profileID: first.id)
        XCTAssertFalse(saved.asksForQuality)
        XCTAssertTrue(saved.offersChoice)
    }

    @MainActor
    func testDefaultQualitySkipsDiscoveryEvenWithAdvancedAnd4KPermissions() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":9248}"#)
        http.stub(pathSuffix: "/request", json: #"{"id":17}"#)
        let service = configuredService(profile: profile, http: http)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let outcome = await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie))
        XCTAssertEqual(outcome, .success(.pending))
        XCTAssertFalse(http.sentPaths.contains { $0.contains("/service/") })
        let body = try XCTUnwrap(http.lastSent(pathSuffix: "/request")?.json)
        XCTAssertNil(body["serverId"])
        XCTAssertNil(body["profileId"])
        XCTAssertEqual(body["is4k"] as? Bool, false)
    }

    @MainActor
    func testAdminDefaultAndExplicit4KChoiceSkipUnneededProfileLookups() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":1,"permissions":2}"#)
        http.stub(pathSuffix: "/service/radarr", json: """
        [{"id":2,"isDefault":true,"is4k":true},{"id":0,"isDefault":true,"activeProfileId":6}]
        """)
        http.stub(pathSuffix: "/radarr/2", json: """
        {"server":{"id":2,"is4k":true},"profiles":[{"id":7,"name":"UHD"}]}
        """)
        http.stub(pathSuffix: "/request", json: #"{"id":17}"#)
        let service = configuredService(profile: profile, http: http)
        let admin = SeerAuthenticatedAccount(baseURL: url, credential: .apiKey(key: "fixture", userID: nil, userName: nil),
                                             user: SeerUser(id: 1, name: "Admin"))
        try service.saveAccount(admin, expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let item = MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie)
        let initial = await service.request(item)
        XCTAssertEqual(initial, .success(.pending))
        let body = try XCTUnwrap(http.lastSent(pathSuffix: "/request")?.json)
        XCTAssertEqual(body["serverId"] as? Int, 0)
        XCTAssertEqual(body["profileId"] as? Int, 6)
        XCTAssertFalse(http.sentPaths.contains { $0.contains("/radarr/") })

        try enableQualityChoice(service)
        let request = Task { await service.request(item) }
        defer { request.cancel() }
        try await waitForDestination(service)
        XCTAssertEqual(service.pendingQualities.map(\.is4k), [true, false])
        XCTAssertTrue(service.pendingQualities.allSatisfy { $0.serverName == nil })
        service.chooseDestination(try XCTUnwrap(service.pendingQualities.first?.id))
        let outcome = await request.value
        guard case .successElsewhere = outcome else { return XCTFail("Expected separate 4K receipt") }
        let chosen = try XCTUnwrap(http.lastSent(pathSuffix: "/request")?.json)
        XCTAssertEqual(chosen["serverId"] as? Int, 2)
        XCTAssertEqual(chosen["profileId"] as? Int, 7)
        XCTAssertEqual(chosen["is4k"] as? Bool, true)
        XCTAssertEqual(http.sentPaths.filter { $0.contains("/radarr/") }, ["/api/v1/service/radarr/2"])
    }

    @MainActor
    func testOnlyOneAllowedProfileKeepsUserDefaultsAndSkipsPicker() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8224}"#)
        http.stub(pathSuffix: "/service/radarr", json: """
        [{"id":0,"isDefault":true,"activeProfileId":4},{"id":1,"isDefault":true,"is4k":true}]
        """)
        http.stub(pathSuffix: "/radarr/0", json: """
        {"server":{"id":0,"isDefault":true,"activeProfileId":4},"profiles":[{"id":4,"name":"Any"}]}
        """)
        http.stub(pathSuffix: "/request", json: #"{"id":17}"#)
        let service = configuredService(profile: profile, http: http)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        try enableQualityChoice(service)
        let result = await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie))
        XCTAssertEqual(result, .success(.pending))
        XCTAssertTrue(http.sentPaths.contains("/api/v1/service/radarr/0"))
        XCTAssertFalse(http.sentPaths.contains("/api/v1/service/radarr/1"))
        let body = try XCTUnwrap(http.lastSent(pathSuffix: "/request")?.json)
        XCTAssertEqual(body["is4k"] as? Bool, false)
        XCTAssertNil(body["serverId"])
        XCTAssertNil(body["profileId"])
        XCTAssertNil(body["rootFolder"])
    }

    @MainActor
    func testMappedUserSelectsProfileOnServerZeroAndCannotSubmitRemovedProfile() async throws {
        for removed in [false, true] {
            var profile = Profile(id: "first", name: "First")
            profile.seerrUserID = 42
            profile.seerrServerIdentity = SeerServerIdentity(baseURL: url)
            let http = SeerRecordingHTTPClient()
            http.stub(pathSuffix: "/auth/me", json: #"{"id":42,"permissions":8224}"#)
            http.stub(pathSuffix: "/service/radarr", json: #"[{"id":0,"isDefault":true}]"#)
            http.stub(pathSuffix: "/radarr/0", json: """
            {"server":{"id":0,"activeDirectory":"/admin","activeProfileId":2},
             "profiles":[{"id":1,"name":"720p"},{"id":2,"name":"1080p"}]}
            """)
            http.stub(pathSuffix: "/request", json: #"{"id":17}"#)
            let store = InMemorySeerConnectionStore(connection: .init(baseURL: url, apiKey: "fixture"))
            let service = SeerService(connectionStore: store, http: http)
            service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
            try enableQualityChoice(service)
            let request = Task { await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie)) }
            defer { request.cancel() }
            try await waitForDestination(service)
            if removed {
                http.stub(pathSuffix: "/radarr/0", json: #"{"server":{"id":0},"profiles":[{"id":2,"name":"1080p"}]}"#)
            }
            service.chooseDestination(try XCTUnwrap(service.pendingQualities.first { $0.profileName == "720p" }?.id))
            let result = await request.value
            XCTAssertTrue(http.sent.allSatisfy { $0.headers["X-API-User"] == "42" })
            if removed {
                XCTAssertEqual(result, .failure(.noDefaults))
                XCTAssertNil(http.lastSent(pathSuffix: "/request"))
            } else {
                XCTAssertEqual(result, .success(.pending))
                let body = try XCTUnwrap(http.lastSent(pathSuffix: "/request")?.json)
                XCTAssertEqual(body["serverId"] as? Int, 0)
                XCTAssertEqual(body["profileId"] as? Int, 1)
                XCTAssertNil(body["rootFolder"])
            }
        }
    }

    @MainActor
    func testSelectedSonarrProfileUsesItsServerAndKeepsSeasonSelection() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":1,"permissions":2}"#)
        http.stub(pathSuffix: "/service/sonarr", json: """
        [{"id":3,"name":"Other","is4k":true},{"id":0,"isDefault":true},{"id":1,"name":"Main","is4k":true,"isDefault":true}]
        """)
        http.stub(pathSuffix: "/sonarr/1", json: """
        {"server":{"id":1,"is4k":true,"activeDirectory":"/tv","activeProfileId":8,"activeLanguageProfileId":2},
         "profiles":[{"id":4,"name":"Compact"},{"id":8,"name":"Remux"}]}
        """)
        http.stub(pathSuffix: "/request", json: #"{"id":17,"media":{"status":5,"status4k":2}}"#)
        let service = configuredService(profile: profile, http: http)
        let admin = SeerAuthenticatedAccount(baseURL: url, credential: .apiKey(key: "fixture", userID: nil, userName: nil),
                                             user: SeerUser(id: 1, name: "Admin"))
        try service.saveAccount(admin, expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        try enableQualityChoice(service)
        let item = MediaItem(id: "seer:series:17", title: "Fixture", kind: .series)
        let request = Task { await service.request(item, seasons: [3, 1, 3]) }
        defer { request.cancel() }
        try await waitForDestination(service)
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
        XCTAssertEqual(service.pendingQualities.map(\.serverName), ["Other", nil, "Main"])
        XCTAssertFalse(http.sentPaths.contains { $0.contains("/sonarr/") })
        service.chooseDestination(try XCTUnwrap(service.pendingQualities.last?.id))
        try await waitForDestination(service)
        XCTAssertEqual(service.pendingQualities.map(\.profileName), ["Compact", "Remux"])
        service.chooseDestination(try XCTUnwrap(service.pendingQualities.first { $0.profileName == "Compact" }?.id))
        let result = await request.value
        guard case .successElsewhere = result else { return XCTFail("4K must not overwrite standard status: \(result)") }
        let body = try XCTUnwrap(http.lastSent(pathSuffix: "/request")?.json)
        XCTAssertEqual(body["seasons"] as? [Int], [1, 3])
        XCTAssertEqual(body["is4k"] as? Bool, true)
        XCTAssertEqual(body["serverId"] as? Int, 1)
        XCTAssertEqual(body["profileId"] as? Int, 4)
        XCTAssertEqual(body["rootFolder"] as? String, "/tv")
        XCTAssertEqual(body["languageProfileId"] as? Int, 2)
        XCTAssertFalse(http.sentPaths.contains { $0.hasSuffix("/sonarr/0") || $0.hasSuffix("/sonarr/3") })
    }

    @MainActor
    func testMovieQualityChoiceNeedsNoAdvancedRightsAndRechecksBeforeSending() async throws {
        for action in ["select", "cancel", "revoke", "replace"] {
            let profile = Profile(id: "first", name: "First")
            let http = SeerRecordingHTTPClient()
            http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":2080}"#)
            http.stub(pathSuffix: "/service/radarr", json: """
            [{"id":1,"is4k":true,"isDefault":true},{"id":0,"isDefault":true},{"id":2,"is4k":true}]
            """)
            http.stub(pathSuffix: "/request", json: #"{"id":17}"#)
            let service = configuredService(profile: profile, http: http)
            try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
            try enableQualityChoice(service)
            let request = Task { await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie)) }
            defer { request.cancel() }
            try await waitForDestination(service)
            XCTAssertEqual(service.pendingQualities.map(\.is4k), [true, false])
            XCTAssertTrue(service.pendingQualities.allSatisfy { $0.server == nil })
            let choice = try XCTUnwrap(service.pendingQualities.first?.id)
            if action == "revoke" { http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":32}"#) }
            if action == "replace" {
                try service.saveAccount(account(userID: 20), expectedProfileID: profile.id,
                                        expectedRevision: service.connectionRevision, replacing: service.profileConnections.defaultID)
            } else {
                service.chooseDestination(action == "cancel" ? nil : choice)
            }
            let outcome = await request.value
            XCTAssertNil(service.pendingDestination)
            XCTAssertTrue(service.pendingQualities.isEmpty)
            if action == "select" {
                guard case .successElsewhere = outcome else { return XCTFail("Wrong 4K receipt") }
                let sent = try XCTUnwrap(http.lastSent(pathSuffix: "/request"))
                XCTAssertEqual(sent.json?["is4k"] as? Bool, true)
                XCTAssertNil(sent.json?["serverId"])
                XCTAssertNil(sent.json?["profileId"])
                XCTAssertNil(sent.headers["X-Api-Key"])
            } else {
                XCTAssertEqual(outcome, .failure(action == "revoke" ? .noPermission : .cancelled))
                XCTAssertNil(http.lastSent(pathSuffix: "/request"))
            }
        }
    }

    @MainActor
    func testAlternativeRequestKeepsDefaultAndReturnsDestinationScopedSuccess() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":20,"permissions":8}"#)
        http.stub(pathSuffix: "/movie/17", json: #"{"mediaInfo":{"status":1}}"#)
        http.stub(pathSuffix: "/request", json: #"{"id":17,"status":1}"#)
        let service = configuredService(profile: profile, http: http)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let defaultID = service.profileConnections.defaultID
        try service.saveAccount(account(userID: 20), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let alternative = try XCTUnwrap(service.profileConnections.connections.last)
        let task = Task { await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie)) }
        let deadline = ContinuousClock.now + .seconds(3)
        while service.pendingDestination == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(service.pendingDestination)
        service.chooseDestination(alternative.id)
        let result = await task.value
        guard case .successElsewhere = result else { return XCTFail("Wrong destination result: \(result)") }
        XCTAssertEqual(service.profileConnections.defaultID, defaultID)
        XCTAssertEqual(service.profileConnections.lastSuccessfulID, alternative.id)
        XCTAssertEqual(service.profileConnections.selected?.config.session?.userID, 10)
        XCTAssertEqual(http.sentPaths, ["/api/v1/auth/me", "/api/v1/movie/17", "/api/v1/request"])
    }

    @MainActor
    func testProfileChangeDuringPermissionCheckCancelsBeforeMutation() async throws {
        let first = Profile(id: "first", name: "First")
        var current = first
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8}"#)
        http.suspend(pathSuffix: "/auth/me")
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http)
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [first], current: { current })
        try service.saveAccount(account(), expectedProfileID: first.id, expectedRevision: service.connectionRevision)
        let task = Task { await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie)) }
        await http.waitUntilSuspended(pathSuffix: "/auth/me")
        current = Profile(id: "second", name: "Second")
        service.synchronizeProfile()
        http.resume(pathSuffix: "/auth/me")
        let result = await task.value
        XCTAssertEqual(result, .failure(.cancelled))
        XCTAssertFalse(http.sentPaths.contains("/api/v1/request"))
    }

    func testSecureStoreReadFailureCannotBecomeAnEmptyLedger() throws {
        let secure = SeerFixtureSecureStore()
        secure.failReads = true
        let store = SeerAccountConnectionStore(secureStore: secure)
        XCTAssertThrowsError(try store.save(.init(), profileID: "first"))
        XCTAssertTrue(secure.values.isEmpty)
    }

    @MainActor
    func testUnreadableHouseholdKeyDoesNotCompleteProfileMigration() throws {
        let secure = SeerFixtureSecureStore()
        let household = HouseholdSeerConnectionStore(secureStore: secure)
        try household.save(.init(baseURL: url, apiKey: "fixture"))
        let store = InMemorySeerAccountConnectionStore()
        let profile = Profile(id: "first", name: "First")
        let service = SeerService(connectionStore: household)
        secure.failReads = true
        service.configureProfiles(store: store, profiles: [profile], current: { profile })
        XCTAssertNotNil(service.storageFailure)
        XCTAssertTrue(try store.load(profileID: profile.id).connections.isEmpty)
        secure.failReads = false
        service.configureProfiles(store: store, profiles: [profile], current: { profile })
        XCTAssertNil(service.storageFailure)
        XCTAssertEqual(service.profileConnections.selected?.config.apiKey, "fixture")
    }

    func testTransferExcludesSessionsAndCannotOverwriteLocalChoice() throws {
        let secure = SeerFixtureSecureStore()
        let store = SeerAccountConnectionStore(secureStore: secure)
        let key = SeerAccountConnection(id: UUID(), baseURL: url, name: "", credential: .apiKey(key: "fixture", userID: 18, userName: "Pat"))
        let session = SeerAccountConnection(id: UUID(), baseURL: url, name: "", credential: .session(credential()))
        var state = SeerProfileConnections()
        state.connections = [key, session]
        state.defaultID = session.id
        state.configured = true
        state.setupServer = SeerServerIdentity(baseURL: URL(string: "https://unfinished.example.test")!)
        try store.save(state, profileID: "first")
        let exported = try store.exportAPIKeys()
        XCTAssertNil(exported["first"]?.setupServer)
        XCTAssertEqual(exported["first"]?.connections, [key])
        XCTAssertEqual(exported["first"]?.defaultID, key.id)
        XCTAssertTrue(try store.importAPIKeysIfAbsent(exported, allowedProfiles: ["first"]).isEmpty)
        XCTAssertEqual(try store.load(profileID: "first"), state)
        XCTAssertThrowsError(try store.importAPIKeysIfAbsent(["second": state], allowedProfiles: ["second"]))
        XCTAssertTrue(try store.load(profileID: "second").connections.isEmpty)
        var incoming = try XCTUnwrap(exported["first"])
        incoming.setupServer = state.setupServer
        try store.importAPIKeysIfAbsent(["second": incoming], allowedProfiles: ["second"])
        XCTAssertNil(try store.load(profileID: "second").setupServer)
    }

    @MainActor
    func testRemovingDefaultSelectsRemainingAccountAndReaddingItDoesNotCreateAChoice() throws {
        let profile = Profile(id: "first", name: "First")
        let service = configuredService(profile: profile, http: SeerRecordingHTTPClient())
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let first = try XCTUnwrap(service.profileConnections.defaultID)
        try service.saveAccount(account(userID: 20), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        try service.removeConnection(first)
        XCTAssertTrue(service.isConfigured)
        XCTAssertEqual(service.requestIdentity.userID, 20)
        XCTAssertFalse(service.needsAdminConfirmation)
        try service.saveAccount(account(userID: 20), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        XCTAssertEqual(service.profileConnections.connections.count, 1)
        XCTAssertFalse(service.profileConnections.offersChoice)
        try service.updateSelection(defaultID: service.profileConnections.defaultID, rememberLastUsed: false, askEachTime: true)
        XCTAssertTrue(service.profileConnections.offersChoice)
    }

    @MainActor
    func testAPIKeyReconnectPreservesMappedUserAndRelinkRequirement() throws {
        var profile = Profile(id: "first", name: "First")
        profile.seerrUserID = 42
        profile.seerrUserName = "Pat"
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(
            connection: .init(baseURL: url, apiKey: "old-fixture-key")
        ))
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
        let id = try XCTUnwrap(service.profileConnections.defaultID)
        XCTAssertTrue(try XCTUnwrap(service.profileConnections.selected).requiresRelink)
        let replacement = SeerAuthenticatedAccount(
            baseURL: url, credential: .apiKey(key: "new-fixture-key", userID: nil, userName: "Admin"),
            user: SeerUser(id: 1, name: "Admin")
        )
        try service.saveAccount(replacement, expectedProfileID: profile.id, expectedRevision: service.connectionRevision, replacing: id)
        let saved = try XCTUnwrap(service.profileConnections.selected)
        XCTAssertEqual(saved.config.apiKey, "new-fixture-key")
        XCTAssertEqual(saved.config.userId, 42)
        XCTAssertEqual(saved.accountName, "Pat")
        XCTAssertTrue(saved.requiresRelink)
    }

    @MainActor
    func testUnchangedReloadDoesNotInvalidatePendingAuthentication() async throws {
        let profile = Profile(id: "first", name: "First")
        let service = configuredService(profile: profile, http: SeerRecordingHTTPClient())
        let revision = service.connectionRevision
        await service.reloadConnection()
        XCTAssertEqual(service.connectionRevision, revision)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: revision)
        XCTAssertEqual(service.requestAccountName, "User 10")
    }

    @MainActor
    func testReplacingAccountAfterChoosingCannotSendAsTheReplacementUser() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":20,"permissions":8}"#)
        http.stub(pathSuffix: "/request", json: #"{"id":17,"status":1}"#)
        let service = configuredService(profile: profile, http: http)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let id = try XCTUnwrap(service.profileConnections.defaultID)
        try service.updateSelection(defaultID: id, rememberLastUsed: false, askEachTime: true)
        let request = Task { await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie)) }
        try await choose(id, service: service)
        try service.saveAccount(account(userID: 20), expectedProfileID: profile.id,
                                expectedRevision: service.connectionRevision, replacing: id)
        let outcome = await request.value
        XCTAssertEqual(outcome, .failure(.cancelled))
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    @MainActor
    func testKidsRestrictionAddedDuringAlternateLookupPreventsAdminMutation() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":20,"permissions":2}"#)
        http.stub(pathSuffix: "/movie/17", json: #"{"mediaInfo":{"status":1}}"#)
        http.suspend(pathSuffix: "/movie/17")
        let service = configuredService(profile: profile, http: http)
        var isKids = false
        service.refusesAdminRequests = { isKids }
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        try service.saveAccount(account(userID: 20), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let alternate = try XCTUnwrap(service.profileConnections.connections.last?.id)
        let task = Task { await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie)) }
        try await choose(alternate, service: service)
        await http.waitUntilSuspended(pathSuffix: "/movie/17")
        isKids = true
        http.resume(pathSuffix: "/movie/17")
        let outcome = await task.value
        XCTAssertEqual(outcome, .failure(.noPermission))
        XCTAssertFalse(http.sentPaths.contains("/api/v1/request"))
    }

    @MainActor
    func testRememberedAlternateAndDuplicateKeepDestinationScopedResults() async throws {
        for status in [200, 409] {
            let profile = Profile(id: "first", name: "First")
            let http = SeerRecordingHTTPClient()
            http.stub(pathSuffix: "/auth/me", json: #"{"id":20,"permissions":8}"#)
            http.stub(pathSuffix: "/movie/17", json: #"{"mediaInfo":{"status":1}}"#)
            http.stub(pathSuffix: "/request", json: status == 200 ? #"{"id":17,"status":1}"# : #"{"message":"Already requested"}"#, status: status)
            let service = configuredService(profile: profile, http: http)
            try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
            try service.saveAccount(account(userID: 20), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
            try service.updateSelection(defaultID: service.profileConnections.defaultID, rememberLastUsed: true, askEachTime: false)
            let alternate = try XCTUnwrap(service.profileConnections.connections.last?.id)
            let generation = service.requestAuthorizationGeneration
            let task = Task { await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie)) }
            try await choose(alternate, service: service)
            let outcome = await task.value
            guard case .successElsewhere = outcome else { return XCTFail("Lost destination scope: \(outcome)") }
            XCTAssertEqual(service.profileConnections.selected?.id, status == 200 ? alternate : service.profileConnections.defaultID)
            XCTAssertEqual(service.requestAuthorizationGeneration, generation)
        }
    }

    func testSessionCookiesOutsideServerScopeCannotAuthenticate() async throws {
        for cookie in [
            "connect.sid=fixture; Domain=other.example.test; Path=/",
            "connect.sid=fixture; Path=/another-app",
            "connect.sid=fixture; Path=/; Max-Age=0"
        ] {
            let http = SeerRecordingHTTPClient()
            http.stub(pathSuffix: "/settings/public", json: #"{"initialized":true,"localLogin":true}"#)
            http.stub(pathSuffix: "/auth/local", json: #"{"id":10}"#, headers: ["Set-Cookie": cookie])
            http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8}"#)
            do {
                _ = try await SeerAuthentication(baseURL: url, http: http).password(username: "fixture", password: "fixture", local: true)
                XCTFail("Unusable cookie must not authenticate")
            } catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
        }
    }

    @MainActor
    private func choose(_ id: UUID, service: SeerService) async throws {
        try await waitForDestination(service)
        service.chooseDestination(id)
    }

    @MainActor
    private func enableQualityChoice(_ service: SeerService) throws {
        try service.updateSelection(defaultID: service.profileConnections.defaultID, rememberLastUsed: false,
                                    askEachTime: false, askForQuality: true)
    }

    @MainActor
    private func waitForDestination(_ service: SeerService) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while service.pendingDestination == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard service.pendingDestination != nil else {
            XCTFail("Request did not offer its destination")
            throw CancellationError()
        }
    }

    @MainActor
    private func configuredService(profile: Profile, http: SeerRecordingHTTPClient) -> SeerService {
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http)
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
        return service
    }

    private func credential(userID: Int = 10) -> SeerSessionCredential {
        .init(cookie: "connect.sid=fixture-session", csrfToken: "fixture-csrf",
              userID: userID, name: "User \(userID)", permissions: 8, expiresAt: .distantFuture)
    }

    private final class SeerFixtureSecureStore: SecureStoring, @unchecked Sendable {
        var values: [String: String] = [:]
        var failReads = false
        func setString(_ value: String, for key: String) throws { values[key] = value }
        func string(for key: String) -> String? { values[key] }
        func readString(for key: String) throws -> String? {
            if failReads { throw AppError.unauthorized }
            return values[key]
        }
        func removeValue(for key: String) throws { values.removeValue(forKey: key) }
    }
    private func account(userID: Int = 10) -> SeerAuthenticatedAccount {
        .init(baseURL: url, credential: .session(credential(userID: userID)),
              user: SeerUser(id: userID, name: "User \(userID)"))
    }
}
