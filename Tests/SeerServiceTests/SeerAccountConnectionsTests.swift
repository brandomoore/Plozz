import CoreModels
import CoreNetworking
import XCTest
@testable import SeerService

final class SeerAccountConnectionsTests: XCTestCase {
    private let url = URL(string: "https://requests.example.test/seerr")!

    @MainActor
    func testNativeOnlySupportsSearchCoverageAndSeasonSubmissionWithoutSeerr() async throws {
        let profile = Profile(id: UUID().uuidString, name: "Viewer")
        let native = RequestProvider()
        let scope = MediaRequestServers(profile: profile, accounts: [native.resolved])
        let http = SeerRecordingHTTPClient()
        let service = configuredService(profile: profile, http: http)
        await service.refreshRequestServers(scope) { scope }
        XCTAssertFalse(service.isConfigured)
        XCTAssertTrue(service.hasRequestDestination)
        XCTAssertFalse(service.needsAdminConfirmation)
        let items = try await service.searchWithPeople(native.title.title).items
        let item = try XCTUnwrap(items.first)
        let availability = await service.requestAvailability(for: item)
        XCTAssertEqual(availability?.requestableSeasonNumbers, [2])
        let updates = await service.availabilityUpdates(for: items)
        XCTAssertEqual(updates.first?.availability, .partiallyAvailable)
        let outcome = await service.request(item, seasons: [2])
        XCTAssertEqual(outcome, .success(.pending))
        let submissions = await native.submissions
        XCTAssertEqual(submissions, [[2]])
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    @MainActor
    func testMixedServersRememberFirstChoiceAllowAskingAndNeverFailOver() async throws {
        let profile = Profile(id: UUID().uuidString, name: "Viewer")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: profile.id))
        defer { defaults.removePersistentDomain(forName: profile.id) }
        let native = RequestProvider()
        let scope = MediaRequestServers(profile: profile, accounts: [native.resolved])
        let http = SeerRecordingHTTPClient()
        let store = InMemorySeerAccountConnectionStore()
        func makeService() -> SeerService {
            let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http, requestDefaults: defaults)
            service.configureProfiles(store: store, profiles: [profile], current: { profile })
            return service
        }
        let service = makeService()
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        await service.refreshRequestServers(scope) { scope }
        let item = native.title
        let first = Task { await service.request(item, seasons: [2]) }
        try await waitForDestination(service)
        let prompt = SeerChoiceStep(seer: service, locale: Locale(identifier: "en"), id: try XCTUnwrap(service.pendingDestination))
        XCTAssertEqual(prompt.options.map(\.label), ["Seerr", "Silo · Viewer", "Ask each time"])
        service.chooseDestination(prompt.options[1].id)
        let result = await first.value
        XCTAssertEqual(result, .success(.pending))
        let restored = makeService()
        await restored.refreshRequestServers(scope) { scope }
        XCTAssertEqual(restored.preferredRequestDestination?.label, "Silo · Viewer")
        await native.deny()
        let refused = await restored.request(item, seasons: [2])
        XCTAssertEqual(refused, .failure(.mediaServer(.unauthorized)))
        XCTAssertTrue(http.sentPaths.isEmpty)
        restored.setRequestDestination(nil, expectedRevision: restored.connectionRevision)
        let next = Task { await restored.request(item, seasons: [2]) }
        try await waitForDestination(restored)
        XCTAssertNil(restored.pendingAskEachTime)
        restored.chooseDestination(nil)
        let cancelled = await next.value
        XCTAssertEqual(cancelled, .failure(.cancelled))
        XCTAssertNil(restored.preferredRequestDestination)
        XCTAssertTrue(http.sentPaths.isEmpty)
    }

    @MainActor
    func testNativePickerCancellationDuringPreflightDoesNotSubmitOrSave() async throws {
        let profile = Profile(id: UUID().uuidString, name: "Viewer")
        let service = configuredService(profile: profile, http: SeerRecordingHTTPClient())
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let native = RequestProvider()
        let scope = MediaRequestServers(profile: profile, accounts: [native.resolved])
        await service.refreshRequestServers(scope) { scope }
        await native.beforeDelivery { service.chooseDestination(nil) }
        let request = Task { await service.request(native.title, seasons: [2]) }
        try await waitForDestination(service)
        service.chooseDestination(try XCTUnwrap(service.pendingRequestServers.last?.id))
        let outcome = await request.value
        XCTAssertEqual(outcome, .failure(.cancelled))
        let sent = await native.submissions
        XCTAssertTrue(sent.isEmpty)
        XCTAssertNil(service.preferredRequestDestination)
    }

    @MainActor
    func testMixedServerCoverageAndFirstUseAskEachTime() async throws {
        let profile = Profile(id: UUID().uuidString, name: "Viewer")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/movie/42", json: #"{"mediaInfo":{"status":2}}"#)
        http.stub(pathSuffix: "/tv/123", json: #"{"seasons":[{"seasonNumber":2}],"mediaInfo":{"status":5,"seasons":[{"seasonNumber":2,"status":5}]}}"#)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: profile.id))
        defer { defaults.removePersistentDomain(forName: profile.id) }
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http, requestDefaults: defaults)
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let native = RequestProvider()
        let scope = MediaRequestServers(profile: profile, accounts: [native.resolved])
        await service.refreshRequestServers(scope) { scope }
        let movie = MediaItem(id: "seer:movie:42", title: "Movie", kind: .movie)
        let result = await service.requestAvailability(for: movie)
        XCTAssertEqual(result?.status, .unknown)
        let series = await service.requestAvailability(for: native.title)
        XCTAssertEqual(series?.requestableSeasonNumbers, [2])
        let request = Task { await service.request(native.title, seasons: [2]) }
        try await waitForDestination(service)
        service.chooseDestination(try XCTUnwrap(service.pendingAskEachTime))
        try await waitForDestination(service)
        XCTAssertNil(service.pendingAskEachTime)
        service.chooseDestination(try XCTUnwrap(service.pendingRequestServers.last?.id))
        let outcome = await request.value
        guard case .successElsewhere = outcome else { return XCTFail("Expected a destination-specific receipt") }
        XCTAssertEqual(service.requestPreference, SeerService.askForDestination)
        service.setRequestDestination("seerr", expectedRevision: service.connectionRevision)
        let preferred = await service.requestAvailability(for: movie)
        XCTAssertEqual(preferred?.status, .pending)
    }

    @MainActor
    func testRequestServerAccessEndsOnProfileChangeOrRestriction() async throws {
        let profile = Profile(id: UUID().uuidString, name: "Viewer")
        let native = RequestProvider()
        let scope = MediaRequestServers(profile: profile, accounts: [native.resolved])
        let service = configuredService(profile: profile, http: SeerRecordingHTTPClient())
        let current = RequestScopeBox()
        current.scope = scope
        await service.refreshRequestServers(scope) { current.scope }
        current.scope = nil
        let revoked = await service.request(native.title, seasons: [2])
        XCTAssertEqual(revoked, .failure(.cancelled))
        let submissions = await native.submissions
        XCTAssertTrue(submissions.isEmpty)
        await service.refreshRequestServers(nil) { nil }
        XCTAssertFalse(service.hasRequestDestination)
        var child = profile
        child.replaceKidsProfile(with: true)
        XCTAssertTrue(MediaRequestServers(profile: child, accounts: [native.resolved]).sources.isEmpty)
        await native.deny()
        await service.refreshRequestServers(scope) { scope }
        XCTAssertFalse(service.hasRequestDestination)
    }

    @MainActor
    func testCardMarksUseSelectedViewerRightsWithoutFetchingPerItem() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        let service = configuredService(profile: profile, http: http)
        let movie = MediaItem(id: "seer:movie:17", title: "Movie", kind: .movie, availability: .unknown,
                              locallyValidatedPlayableSource: false)
        var show = MediaItem(id: "seer:tv:18", title: "Series", kind: .series, availability: .deleted,
                             locallyValidatedPlayableSource: false)
        XCTAssertFalse(service.showsRequestMark(for: movie))
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        XCTAssertFalse(service.showsRequestMark(for: movie))
        XCTAssertFalse(service.showsRequestMark(for: show))
        show.availability = .processing
        XCTAssertTrue(service.showsRequestMark(for: show))
        XCTAssertTrue(http.sentPaths.isEmpty)

        http.stub(pathSuffix: "/status", json: #"{"version":"3.5.2"}"#)
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":4096}"#)
        await service.refreshStatus()
        show.availability = .unknown
        XCTAssertTrue(service.showsRequestMark(for: show))
        XCTAssertFalse(service.showsRequestMark(for: movie))
        let selected = try XCTUnwrap(service.profileConnections.selected)
        try service.saveAccount(account(userID: 20), expectedProfileID: profile.id,
                                expectedRevision: service.connectionRevision, replacing: selected.id)
        XCTAssertFalse(service.showsRequestMark(for: show))
        XCTAssertEqual(http.sentPaths.count, 2)
    }

    @MainActor
    func testRevokedWindowCannotSubmitEvenWhenItsSeerrAccountIsStillSelected() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":32}"#)
        http.suspend(pathSuffix: "/auth/me")
        let service = configuredService(profile: profile, http: http)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        var authorized = true
        let request = Task {
            await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie),
                                  isCurrent: { authorized })
        }
        defer { http.resume(pathSuffix: "/auth/me"); request.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while http.lastSent(pathSuffix: "/auth/me") == nil {
            guard ContinuousClock.now < deadline else { return XCTFail("No request permission lookup") }
            try await Task.sleep(for: .milliseconds(10))
        }
        authorized = false
        http.resume(pathSuffix: "/auth/me")
        let result = await request.value
        XCTAssertEqual(result, .failure(.cancelled))
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
        XCTAssertTrue(service.isConfigured)
    }

    @MainActor
    func testSettingsPreparationSharesThePageLoadAndInvalidatesOnAccountChange() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8224}"#)
        http.stub(pathSuffix: "/service/sonarr", json: "[]")
        http.stub(pathSuffix: "/service/radarr", json: #"[{"id":1,"isDefault":true}]"#)
        http.stub(pathSuffix: "/radarr/1", json: """
        {"server":{"id":1,"activeProfileId":2},"profiles":[{"id":1,"name":"Compact"},{"id":2,"name":"Original"}]}
        """)
        let service = configuredService(profile: profile, http: http)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let id = try XCTUnwrap(service.profileConnections.defaultID)
        http.suspend(pathSuffix: "/radarr/1")
        let preparation = Task { await service.prepareRequestSettings() }
        await http.waitUntilSuspended(pathSuffix: "/radarr/1")
        let opening = Task { try await service.requestOptions(for: id) }
        http.resume(pathSuffix: "/radarr/1")
        await preparation.value
        let options = try await opening.value
        let cached = try XCTUnwrap(service.preparedRequestOptions(for: id))
        XCTAssertEqual(cached.movies.profiles.map(\.profileName), ["Compact", "Original"])
        XCTAssertEqual(options.movies.profiles.map(\.id), cached.movies.profiles.map(\.id))
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/auth/me") }.count, 1)
        try service.saveAccount(account(userID: 20), expectedProfileID: profile.id,
                                expectedRevision: service.connectionRevision, replacing: id)
        XCTAssertNil(service.preparedRequestOptions(for: id))
    }

    @MainActor
    func testSettingsPreparationSkipsUnselectedAccountsAndRetriesPartialResults() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        let service = configuredService(profile: profile, http: http)
        for user in [10, 20] {
            try service.saveAccount(account(userID: user), expectedProfileID: profile.id,
                                    expectedRevision: service.connectionRevision)
        }
        await service.prepareRequestSettings()
        XCTAssertTrue(http.sentPaths.isEmpty)
        let id = try XCTUnwrap(service.profileConnections.defaultID)
        try service.setRequestAccount(id, expectedRevision: service.connectionRevision)
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8224}"#)
        http.stub(pathSuffix: "/service/radarr", json: "[]")
        http.stub(pathSuffix: "/service/sonarr", json: "{}", status: 503)
        await service.prepareRequestSettings()
        XCTAssertNil(service.preparedRequestOptions(for: id))
        http.stub(pathSuffix: "/service/sonarr", json: "[]")
        let retry = try await service.requestOptions(for: id)
        XCTAssertFalse(retry.tv.failed)
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/service/sonarr") }.count, 2)
    }

    @MainActor
    func testCancellingBetweenServerAndQualityCannotReopenOrSubmit() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8224}"#)
        http.stub(pathSuffix: "/service/radarr", json: #"[{"id":1,"name":"Main"},{"id":2,"name":"Archive"}]"#)
        http.stub(pathSuffix: "/radarr/1", json: """
        {"server":{"id":1,"activeProfileId":2},"profiles":[{"id":1,"name":"Compact"},{"id":2,"name":"Original"}]}
        """)
        let service = configuredService(profile: profile, http: http)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        try enableQualityChoice(service)
        http.suspend(pathSuffix: "/radarr/1")
        let request = Task { await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie)) }
        defer { request.cancel() }
        try await waitForDestination(service)
        let picker = try XCTUnwrap(service.requestPickerID)
        service.chooseDestination(try XCTUnwrap(service.pendingQualities.first?.id))
        await http.waitUntilSuspended(pathSuffix: "/radarr/1")
        XCTAssertEqual(service.requestPickerID, picker)
        XCTAssertNil(service.pendingDestination)
        service.chooseDestination(nil)
        http.resume(pathSuffix: "/radarr/1")
        let outcome = await request.value
        XCTAssertEqual(outcome, .failure(.cancelled))
        XCTAssertNil(service.requestPickerID)
        XCTAssertNil(service.pendingDestination)
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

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
        let second = try XCTUnwrap(service.profileConnections.connections.last?.id)
        try service.setRequestAccount(second, expectedRevision: service.connectionRevision)
        XCTAssertFalse(service.profileConnections.offersChoice)
        XCTAssertEqual(service.requestIdentity.userID, 20)
        try service.setRequestAccount(nil, expectedRevision: service.connectionRevision)
        XCTAssertTrue(service.profileConnections.offersChoice)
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

    @MainActor
    func testEmbySetupConfirmsOneDestinationAndConsumesPasswordOnce() async throws {
        let http = SeerRecordingHTTPClient()
        let service = configuredService(profile: Profile(id: "first", name: "First"), http: http)
        service.authentication = { SeerAuthentication(baseURL: $0, http: http) }
        let server = MediaServer(id: "media", name: "Media", baseURL: URL(string: "https://media.example")!, provider: .emby)
        let session = UserSession(server: server, userID: "fixture-user", userName: "Pat", deviceID: "tv", accessToken: "fixture")
        let account = Account(from: session)
        service.setupSources = { [.init(scopeID: account.connectionScopeKey, urls: [server.baseURL], mediaServerType: 3)] }
        service.prepareEmbySignIn(session, password: "fixture-password", accounts: [account])
        let option = try XCTUnwrap(service.embySetupOption(for: url))
        do {
            _ = try await option.authenticate(URL(string: "https://other.example")!)
            XCTFail("Changing the destination requires new consent")
        } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
        XCTAssertTrue(http.sentPaths.isEmpty)
        http.stub(pathSuffix: "/settings/public", json: #"{"initialized":true,"mediaServerType":3,"mediaServerLogin":true}"#)
        http.stub(pathSuffix: "/auth/jellyfin", json: "{}", headers: ["Set-Cookie": "connect.sid=fixture; Path=/seerr/api"])
        http.stub(pathSuffix: "/auth/me", json: #"{"id":18,"displayName":"Pat","permissions":8,"jellyfinUserId":"fixture-user"}"#)
        let result = try await option.authenticate(url)
        XCTAssertEqual(result.mediaUserID, session.userID)
        let request = try XCTUnwrap(http.lastSent(pathSuffix: "/auth/jellyfin"))
        XCTAssertEqual(request.json?["username"] as? String, "Pat")
        XCTAssertEqual(request.json?["password"] as? String, "fixture-password")
        XCTAssertNil(service.embySetupOption(for: url))
        do {
            _ = try await option.authenticate(url)
            XCTFail("An old option cannot reuse the password")
        } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
        XCTAssertEqual(http.sentPaths.count, 3)
    }

    @MainActor
    func testEmbySetupRejectsChangedProviderAndRevokedAccess() async throws {
        let http = SeerRecordingHTTPClient()
        let service = configuredService(profile: Profile(id: "first", name: "First"), http: http)
        service.authentication = { SeerAuthentication(baseURL: $0, http: http) }
        let server = MediaServer(id: "media", name: "Media", baseURL: url, provider: .emby)
        let session = UserSession(server: server, userID: "user", userName: "Pat", deviceID: "tv", accessToken: "fixture")
        let account = Account(from: session)
        let source = SeerSetupDiscovery.Source(scopeID: account.connectionScopeKey, urls: [url], mediaServerType: 3)
        service.prepareEmbySignIn(session, password: "fixture-password", accounts: [account])
        service.setupSources = { [source, source] }
        XCTAssertNil(service.embySetupOption(for: url))
        service.setupSources = { [source] }
        let option = try XCTUnwrap(service.embySetupOption(for: url))
        http.stub(pathSuffix: "/settings/public", json: #"{"initialized":true,"mediaServerType":2,"mediaServerLogin":true}"#)
        do {
            _ = try await option.authenticate(url)
            XCTFail("Never submit an Emby password to Jellyfin")
        } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
        service.setupSources = { [] }
        do {
            _ = try await option.authenticate(url)
            XCTFail("A removed account cannot authorize sign-in")
        } catch { XCTAssertEqual(error as? AppError, .unauthorized) }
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
        XCTAssertFalse(decoded.offersChoice)

        let store = SeerAccountConnectionStore(secureStore: SeerFixtureSecureStore())
        let first = Profile(id: "first", name: "First")
        let second = Profile(id: "second", name: "Second")
        var current = first
        let service = SeerService(connectionStore: InMemorySeerConnectionStore())
        service.configureProfiles(store: store, profiles: [first, second], current: { current })
        try service.saveAccount(account(), expectedProfileID: first.id, expectedRevision: service.connectionRevision)
        let firstAccount = try XCTUnwrap(service.profileConnections.selected)
        XCTAssertEqual(decoded.requestDefaults(for: firstAccount, isTV: false), .init())
        try enableQualityChoice(service)
        XCTAssertFalse(service.profileConnections.offersChoice)
        current = second
        service.synchronizeProfile()
        try service.saveAccount(account(), expectedProfileID: second.id, expectedRevision: service.connectionRevision)
        XCTAssertEqual(service.profileConnections.requestDefaults(for: try XCTUnwrap(service.profileConnections.selected),
                                                                  isTV: false), .init())
        current = first
        service.synchronizeProfile()
        let restored = try XCTUnwrap(service.profileConnections.selected)
        XCTAssertEqual(service.profileConnections.requestDefaults(for: restored, isTV: false), .init(server: .ask, quality: .ask))
        try service.setRequestDefaults(.init(), connectionID: firstAccount.id, isTV: false,
                                       expectedRevision: service.connectionRevision)
        let saved = try store.load(profileID: first.id)
        XCTAssertEqual(saved.requestDefaults(for: try XCTUnwrap(saved.selected), isTV: false), .init())
        XCTAssertEqual(saved.requestDefaults(for: try XCTUnwrap(saved.selected), isTV: true), .init(server: .ask, quality: .ask))
    }

    @MainActor
    func testSavedAccountAndMovieProfileSkipBothPickersAndCannotDriftToAnotherServer() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":20,"permissions":8224}"#)
        http.stub(pathSuffix: "/service/radarr", json: #"[{"id":0,"name":"Home","isDefault":true},{"id":4,"name":"Archive"}]"#)
        http.stub(pathSuffix: "/service/sonarr", json: "[]")
        http.stub(pathSuffix: "/radarr/4", json: """
        {"server":{"id":4,"activeProfileId":2},"profiles":[{"id":1,"name":"Remux"},{"id":2,"name":"1080p"}]}
        """)
        http.stub(pathSuffix: "/request", json: #"{"id":17}"#)
        let store = SeerAccountConnectionStore(secureStore: SeerFixtureSecureStore())
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http)
        service.configureProfiles(store: store, profiles: [profile], current: { profile })
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        try service.saveAccount(account(userID: 20), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let id = try XCTUnwrap(service.profileConnections.connections.last?.id)
        try service.setRequestAccount(id, expectedRevision: service.connectionRevision)
        let server = SeerRequestSelection.fixed(serverID: 4, is4k: false, profileID: nil)
        try service.setRequestDefaults(.init(server: server), connectionID: id, isTV: false, expectedRevision: service.connectionRevision)
        let options = try await service.requestOptions(for: id)
        XCTAssertEqual(options.movies.servers.map(\.serverName), ["Home", "Archive"])
        XCTAssertEqual(options.movies.profiles.map(\.profileName), ["Remux", "1080p"])
        XCTAssertTrue(options.tv.servers.isEmpty)
        XCTAssertFalse(http.sentPaths.contains("/api/v1/service/radarr/0"))
        let quality = try XCTUnwrap(options.movies.profiles.first?.selection)
        try service.setRequestDefaults(.init(server: server, quality: quality), connectionID: id, isTV: false,
                                       expectedRevision: service.connectionRevision)
        let restored = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http)
        restored.configureProfiles(store: store, profiles: [profile], current: { profile })
        XCTAssertFalse(restored.profileConnections.offersChoice)
        XCTAssertEqual(restored.requestIdentity.userID, 20)
        let movie = MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie)
        let success = await restored.request(movie)
        XCTAssertEqual(success, .success(.pending))
        let body = try XCTUnwrap(http.lastSent(pathSuffix: "/request")?.json)
        XCTAssertEqual(body["serverId"] as? Int, 4)
        XCTAssertEqual(body["profileId"] as? Int, 1)
        let tv = await restored.request(MediaItem(id: "seer:series:18", title: "Fixture", kind: .series))
        XCTAssertEqual(tv, .success(.pending))
        XCTAssertNil(http.lastSent(pathSuffix: "/request")?.json?["serverId"])
        http.stub(pathSuffix: "/radarr/4", json: #"{"server":{"id":4},"profiles":[{"id":2,"name":"1080p"}]}"#)
        let missingProfile = await restored.request(movie)
        XCTAssertEqual(missingProfile, .failure(.unavailableSelection))
        http.stub(pathSuffix: "/service/radarr", json: #"[{"id":0,"isDefault":true}]"#)
        let missingServer = await restored.request(movie)
        XCTAssertEqual(missingServer, .failure(.unavailableSelection))
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/request") }.count, 2)
    }

    @MainActor
    func testRequestDefaultsStayWithAccountAndAreClearedWhenItsIdentityChanges() throws {
        let profile = Profile(id: "first", name: "First")
        let service = configuredService(profile: profile, http: SeerRecordingHTTPClient())
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let first = try XCTUnwrap(service.profileConnections.defaultID)
        try service.saveAccount(account(userID: 20), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let second = try XCTUnwrap(service.profileConnections.connections.last?.id)
        let defaults = SeerRequestDefaults(server: .fixed(serverID: 0, is4k: false, profileID: nil), quality: .ask)
        try service.setRequestDefaults(defaults, connectionID: first, isTV: true, expectedRevision: service.connectionRevision)
        try service.setRequestAccount(second, expectedRevision: service.connectionRevision)
        XCTAssertEqual(service.profileConnections.requestDefaults(for: try XCTUnwrap(service.profileConnections.selected),
                                                                  isTV: true), .init())
        try service.setRequestAccount(first, expectedRevision: service.connectionRevision)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision, replacing: first)
        XCTAssertFalse(service.profileConnections.offersChoice)
        XCTAssertEqual(service.profileConnections.requestDefaults(for: try XCTUnwrap(service.profileConnections.selected),
                                                                  isTV: true), defaults)
        let revision = service.connectionRevision
        try service.saveAccount(account(userID: 30), expectedProfileID: profile.id, expectedRevision: revision, replacing: first)
        XCTAssertTrue(service.profileConnections.offersChoice)
        XCTAssertThrowsError(try service.setRequestDefaults(defaults, connectionID: first, isTV: true, expectedRevision: revision))
        XCTAssertEqual(service.profileConnections.requestDefaults(for: try XCTUnwrap(service.profileConnections.selected),
                                                                  isTV: true), .init())
    }

    @MainActor
    func testSaved4KTierHonorsLivePermissionsWithoutSendingAnAdvancedOverride() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":2080}"#)
        http.stub(pathSuffix: "/service/radarr", json: #"[{"id":0,"isDefault":true},{"id":4,"isDefault":true,"is4k":true}]"#)
        http.stub(pathSuffix: "/request", json: #"{"id":17}"#)
        let service = configuredService(profile: profile, http: http)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let id = try XCTUnwrap(service.profileConnections.defaultID)
        let options = try await service.requestOptions(for: id)
        XCTAssertTrue(options.movies.tiersOnly)
        let fourK = try XCTUnwrap(options.movies.servers.first(where: \.is4k))
        try service.setRequestDefaults(.init(server: fourK.selection), connectionID: id, isTV: false,
                                       expectedRevision: service.connectionRevision)
        let movie = MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie)
        guard case .successElsewhere = await service.request(movie) else { return XCTFail("Expected 4K receipt") }
        let body = try XCTUnwrap(http.lastSent(pathSuffix: "/request")?.json)
        XCTAssertEqual(body["is4k"] as? Bool, true)
        XCTAssertNil(body["serverId"])
        XCTAssertNil(body["profileId"])
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":32}"#)
        let revoked = await service.request(movie)
        XCTAssertEqual(revoked, .failure(.unavailableSelection))
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/request") }.count, 1)
    }

    @MainActor
    func testAskOnlyForServerUsesItsDefaultAndAskOnlyForQualityUsesDefaultServer() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8224}"#)
        http.stub(pathSuffix: "/service/radarr", json: #"[{"id":4,"name":"Archive"},{"id":0,"name":"Home","isDefault":true}]"#)
        for id in [0, 4] {
            http.stub(pathSuffix: "/radarr/\(id)", json: """
            {"server":{"id":\(id),"activeProfileId":2},"profiles":[{"id":1,"name":"Remux"},{"id":2,"name":"1080p"}]}
            """)
        }
        http.stub(pathSuffix: "/request", json: #"{"id":17}"#)
        let service = configuredService(profile: profile, http: http)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let id = try XCTUnwrap(service.profileConnections.defaultID)
        for askServer in [true, false] {
            let defaults = askServer ? SeerRequestDefaults(server: .ask) : .init(quality: .ask)
            try service.setRequestDefaults(defaults, connectionID: id, isTV: false, expectedRevision: service.connectionRevision)
            let request = Task { await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie)) }
            defer { request.cancel() }
            try await waitForDestination(service)
            let choice = try XCTUnwrap(service.pendingQualities.first)
            XCTAssertEqual(choice.serverName ?? choice.profileName, askServer ? "Archive" : "Remux")
            service.chooseDestination(choice.id)
            let outcome = await request.value
            XCTAssertEqual(outcome, .success(.pending))
            let body = try XCTUnwrap(http.lastSent(pathSuffix: "/request")?.json)
            XCTAssertEqual(body["serverId"] as? Int, askServer ? 4 : 0)
            if askServer {
                XCTAssertNil(body["profileId"], "A server choice must not override Seerr's quality rules.")
            } else {
                XCTAssertEqual(body["profileId"] as? Int, 1)
            }
        }
    }

    @MainActor
    func testRequestIntroductionIsOncePerProfileAndContentTypeNotPerConnection() async throws {
        var current = Profile(id: "one", name: "One")
        let other = Profile(id: "two", name: "Two")
        let store = SeerAccountConnectionStore(secureStore: SeerFixtureSecureStore())
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8224}"#)
        for service in ["radarr", "sonarr"] {
            http.stub(pathSuffix: "/service/\(service)", json: #"[{"id":1,"isDefault":true}]"#)
            http.stub(pathSuffix: "/\(service)/1", json: """
            {"server":{"id":1,"activeProfileId":2},"profiles":[{"id":1,"name":"Compact"},{"id":2,"name":"Original"}]}
            """)
        }
        http.stub(pathSuffix: "/request", json: #"{"id":17}"#)
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http)
        service.configureProfiles(store: store, profiles: [current, other], current: { current })
        try service.saveAccount(account(), expectedProfileID: current.id, expectedRevision: service.connectionRevision)
        let movie = MediaItem(id: "seer:movie:17", title: "Film", kind: .movie)
        let first = Task { await service.request(movie) }
        defer { first.cancel() }
        try await waitForDestination(service)
        let introduction = try XCTUnwrap(service.pendingIntroduction)
        XCTAssertFalse(introduction.isTV)
        XCTAssertEqual(introduction.scope, .quality)
        service.chooseDestination(introduction.ask)
        try await waitForDestination(service)
        service.chooseDestination(try XCTUnwrap(service.pendingQualities.first?.id))
        let outcome = await first.value
        XCTAssertEqual(outcome, .success(.pending))
        XCTAssertEqual(try store.load(profileID: current.id).requestMode(isTV: false), .ask)

        try service.saveAccount(account(userID: 20), expectedProfileID: current.id, expectedRevision: service.connectionRevision)
        let id = try XCTUnwrap(service.profileConnections.connections.last?.id)
        try service.setRequestAccount(id, expectedRevision: service.connectionRevision)
        http.stub(pathSuffix: "/auth/me", json: #"{"id":20,"permissions":8224}"#)
        let second = Task { await service.request(movie) }
        try await waitForDestination(service)
        XCTAssertNil(service.pendingIntroduction)
        XCTAssertEqual(service.pendingQualities.map(\.profileName), ["Compact", "Original"])
        service.chooseDestination(nil)
        _ = await second.value

        let tv = Task { await service.request(MediaItem(id: "seer:series:22", title: "Show", kind: .series), seasons: [3]) }
        try await waitForDestination(service)
        XCTAssertEqual(service.pendingIntroduction?.isTV, true)
        service.chooseDestination(nil)
        _ = await tv.value
        XCTAssertNil(try store.load(profileID: current.id).requestMode(isTV: true))

        current = other
        service.synchronizeProfile()
        try service.saveAccount(account(userID: 20), expectedProfileID: other.id, expectedRevision: service.connectionRevision)
        let anotherProfile = Task { await service.request(movie) }
        try await waitForDestination(service)
        XCTAssertEqual(service.pendingIntroduction?.isTV, false)
        service.chooseDestination(nil)
        _ = await anotherProfile.value
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/request") }.count, 1)
    }

    @MainActor
    func testUnavailableFirstUseProfilesOfferOneTimeDefaultWithoutSavingOrGuessing() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8224}"#)
        http.stub(pathSuffix: "/service/radarr", json: #"[{"id":1,"isDefault":true}]"#)
        http.stub(pathSuffix: "/radarr/1", json: "{}", status: 503)
        http.stub(pathSuffix: "/request", json: #"{"id":17}"#)
        let service = configuredService(profile: profile, http: http)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let item = MediaItem(id: "seer:movie:17", title: "Film", kind: .movie)
        let request = Task { await service.request(item) }
        defer { request.cancel() }
        try await waitForDestination(service)
        let prompt = try XCTUnwrap(service.pendingIntroduction)
        XCTAssertEqual(prompt.scope, .unavailable)
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
        service.chooseDestination(prompt.seerr)
        let outcome = await request.value
        XCTAssertEqual(outcome, .success(.pending))
        XCTAssertNil(service.profileConnections.requestMode(isTV: false))
        let body = try XCTUnwrap(http.lastSent(pathSuffix: "/request")?.json)
        XCTAssertNil(body["serverId"])
        XCTAssertNil(body["profileId"])

        http.stub(pathSuffix: "/radarr/1", json: "{}", status: 401)
        let denied = await service.request(item)
        XCTAssertEqual(denied, .failure(.signInRequired))
        XCTAssertEqual(http.sentPaths.filter { $0.hasSuffix("/request") }.count, 1)
    }

    @MainActor
    func testFirstTVRequestNamesOnlyServersWhenEachOffersOneQuality() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8224}"#)
        http.stub(pathSuffix: "/service/sonarr", json: #"[{"id":1,"name":"Home"},{"id":2,"name":"Archive"}]"#)
        for id in [1, 2] {
            http.stub(pathSuffix: "/sonarr/\(id)", json: """
            {"server":{"id":\(id)},"profiles":[{"id":7,"name":"Standard"}]}
            """)
        }
        let service = configuredService(profile: profile, http: http)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let request = Task { await service.request(MediaItem(id: "seer:series:17", title: "Show", kind: .series)) }
        defer { request.cancel() }
        try await waitForDestination(service)
        XCTAssertEqual(service.pendingIntroduction?.isTV, true)
        XCTAssertEqual(service.pendingIntroduction?.scope, .server)
        service.chooseDestination(nil)
        let result = await request.value
        XCTAssertEqual(result, .failure(.cancelled))
        XCTAssertNil(http.lastSent(pathSuffix: "/request"))
    }

    @MainActor
    func testChooseDefaultSavesOnlyCompletedSelectionsAndReusesThemAfterRelaunch() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":8224}"#)
        http.stub(pathSuffix: "/service/radarr", json: #"[{"id":1,"name":"Main"},{"id":4,"name":"Archive"}]"#)
        http.stub(pathSuffix: "/radarr/1", json: #"{"server":{"id":1},"profiles":[{"id":1,"name":"Original"}]}"#)
        http.stub(pathSuffix: "/radarr/4", json: """
        {"server":{"id":4},"profiles":[{"id":1,"name":"Compact"},{"id":2,"name":"Original"}]}
        """)
        http.stub(pathSuffix: "/request", json: #"{"id":17}"#)
        let store = SeerAccountConnectionStore(secureStore: SeerFixtureSecureStore())
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http)
        service.configureProfiles(store: store, profiles: [profile], current: { profile })
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        let movie = MediaItem(id: "seer:movie:17", title: "Film", kind: .movie)
        for cancelled in [true, false] {
            let request = Task { await service.request(movie) }
            defer { request.cancel() }
            try await waitForDestination(service)
            XCTAssertEqual(service.pendingIntroduction?.scope, .serverAndQuality)
            service.chooseDestination(try XCTUnwrap(service.pendingIntroduction?.chooseDefault))
            try await waitForDestination(service)
            XCTAssertTrue(service.choosingRequestDefault)
            service.chooseDestination(try XCTUnwrap(service.pendingQualities.last?.id))
            try await waitForDestination(service)
            XCTAssertNil(http.lastSent(pathSuffix: "/request"))
            service.chooseDestination(cancelled ? nil : try XCTUnwrap(service.pendingQualities.first?.id))
            let outcome = await request.value
            XCTAssertEqual(outcome, cancelled ? .failure(.cancelled) : .success(.pending))
            if cancelled {
                XCTAssertNil(service.profileConnections.requestMode(isTV: false))
                XCTAssertNil(service.profileConnections.selected?.movieRequests)
            }
        }
        let restored = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http)
        restored.configureProfiles(store: store, profiles: [profile], current: { profile })
        let outcome = await restored.request(movie)
        XCTAssertEqual(outcome, .success(.pending))
        let bodies = http.sent.filter { $0.path.hasSuffix("/request") }.compactMap(\.json)
        XCTAssertEqual(bodies.compactMap { $0["serverId"] as? Int }, [4, 4])
        XCTAssertEqual(bodies.compactMap { $0["profileId"] as? Int }, [1, 1])
    }

    @MainActor
    func testDefaultQualitySkipsDiscoveryEvenWithAdvancedAnd4KPermissions() async throws {
        let profile = Profile(id: "first", name: "First")
        let http = SeerRecordingHTTPClient()
        http.stub(pathSuffix: "/auth/me", json: #"{"id":10,"permissions":9248}"#)
        http.stub(pathSuffix: "/request", json: #"{"id":17}"#)
        let service = configuredService(profile: profile, http: http)
        try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        try service.setRequestDefaults(.init(), connectionID: XCTUnwrap(service.profileConnections.defaultID),
                                       isTV: false, expectedRevision: service.connectionRevision)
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
        let first = Task { await service.request(item) }
        defer { first.cancel() }
        try await waitForDestination(service)
        XCTAssertEqual(service.pendingIntroduction?.scope, .quality)
        service.chooseDestination(try XCTUnwrap(service.pendingIntroduction?.seerr))
        let initial = await first.value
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
        let first = await service.request(MediaItem(id: "seer:movie:16", title: "First", kind: .movie))
        XCTAssertEqual(first, .success(.pending))
        XCTAssertNil(service.profileConnections.requestMode(isTV: false))
        XCTAssertNil(http.lastSent(pathSuffix: "/request")?.json?["profileId"])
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
        try service.setRequestAccount(nil, expectedRevision: service.connectionRevision)
        XCTAssertFalse(service.profileConnections.offersChoice)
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
        try service.saveAccount(account(userID: 30), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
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
            let store = InMemorySeerAccountConnectionStore()
            var legacy = SeerProfileConnections()
            legacy.rememberLastUsed = true
            try store.save(legacy, profileID: profile.id)
            let service = SeerService(connectionStore: InMemorySeerConnectionStore(), http: http)
            service.configureProfiles(store: store, profiles: [profile], current: { profile })
            try service.saveAccount(account(), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
            try service.saveAccount(account(userID: 20), expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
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
        let id = try XCTUnwrap(service.profileConnections.defaultID)
        for isTV in [false, true] {
            try service.setRequestDefaults(.init(server: .ask, quality: .ask), connectionID: id, isTV: isTV,
                                           expectedRevision: service.connectionRevision)
        }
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

@MainActor
private final class RequestScopeBox {
    var scope: MediaRequestServers?
}

private actor RequestProvider: MediaRequestProviding {
    let kind: ProviderKind = .silo
    let session = UserSession(
        server: MediaServer(id: "silo", name: "Silo", baseURL: URL(string: "https://silo.example.test")!, provider: .silo),
        userID: "user:viewer", userName: "Viewer", deviceID: "device", accessToken: "fixture"
    )
    let title = MediaItem(id: "seer:series:123", title: "Series", kind: .series, availability: .unknown,
                          locallyValidatedPlayableSource: false)
    nonisolated var resolved: ResolvedAccount { .init(account: Account(from: session), provider: self) }
    private var allowed = true
    private var onPreflight: (@MainActor @Sendable () -> Void)?
    func beforeDelivery(_ action: @escaping @MainActor @Sendable () -> Void) { onPreflight = action }
    private(set) var submissions: [[Int]] = []
    func deny() { allowed = false }
    func mediaRequestsAllowed() async throws -> Bool { allowed }
    func searchRequestMedia(_ query: String) async throws -> [MediaItem] { [title] }
    func mediaRequestAvailability(for item: MediaItem) async throws -> MediaRequestAvailability {
        if item.kind == .movie { return .init(status: .unknown) }
        return .init(status: .partiallyAvailable, seasons: [.init(number: 2, title: "Season 2", status: .unknown)])
    }
    func submitMediaRequest(for item: MediaItem, seasons: [Int]?,
                            isCurrent: @escaping @MainActor @Sendable () -> Bool) async throws -> MediaAvailabilityStatus {
        await onPreflight?()
        guard await isCurrent(), allowed else { throw AppError.unauthorized }
        submissions.append(seasons ?? [])
        return .pending
    }
    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    nonisolated func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}
