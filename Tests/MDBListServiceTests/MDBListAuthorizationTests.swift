import CoreModels
import CoreNetworking
import CoreTrackerAuth
import Foundation
import XCTest
@testable import MDBListService
@testable import TestSupportNetworking

private let config = MDBListConfig(deviceClientID: "device-app", pkceClientID: "browser-app")
private let tokenReply = #"{"access_token":"access","refresh_token":"refresh+&=","expires_in":2592000,"token_type":"Bearer","scope":"write"}"#
private let deviceReply = #"{"device_code":"device+&=","user_code":"FOUR-CODE","verification_uri":"https://mdblist.com/oauth/device/","expires_in":300,"interval":5}"#
private let accountReply = #"{"username":"viewer"}"#

private func fields(_ request: RecordingHTTPClient.Sent) throws -> [String: String] {
    let body = try XCTUnwrap(request.body)
    var parts = URLComponents()
    parts.percentEncodedQuery = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "+", with: " ")
    return Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
}

final class DeviceClock: @unchecked Sendable {
    private let lock = NSLock()
    private var intervals: [TimeInterval] = []
    var now: Date { lock.withLock { Date(timeIntervalSince1970: intervals.reduce(0, +)) } }
    var sleeps: [TimeInterval] { lock.withLock { intervals } }
    func advance(_ delay: TimeInterval) { lock.withLock { intervals.append(delay) } }
}

final class MDBListAuthorizationTests: XCTestCase {
    func testAuthenticatedPagePreservesMetadataAndRejectsMalformedHeaders() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/lists/search", json: "[1]", headers: ["X-Has-More": "True", "X-Total-Items": "4"])
        http.stub(pathSuffix: "/lists/search", json: "[]")
        http.stub(pathSuffix: "/lists/search", json: "[]", headers: ["X-Total-Items": "-1"])
        let client = MDBListClient(http: http, accessToken: "access")
        let query = [URLQueryItem(name: "query", value: "fixture")]
        typealias Page = (value: [Int], hasMore: Bool?, total: Int?)
        let first: Page = try await client.getPage("/lists/search", query: query)
        XCTAssertEqual(first.value, [1])
        XCTAssertEqual(first.hasMore, true)
        XCTAssertEqual(first.total, 4)
        XCTAssertEqual(http.sent.first?.queryItems, query)
        XCTAssertEqual(http.sent.first?.headers["Authorization"], "Bearer access")
        let second: Page = try await client.getPage("/lists/search", query: query)
        XCTAssertNil(second.hasMore)
        XCTAssertNil(second.total)
        do {
            let _: Page = try await client.getPage("/lists/search", query: query)
            XCTFail("Invalid totals must not be treated as absent")
        } catch AppError.invalidResponse {}
    }

    @MainActor
    func testMissingConfigurationDoesNotReadRemoteDataOrDiscardSavedGrant() async {
        let http = RecordingHTTPClient()
        let saved = TrackerTokens(accessToken: "access", refreshToken: "refresh", expiresAt: .distantFuture)
        let tokens = InMemoryTrackerTokenStore(tokens: saved)
        let service = MDBListService(
            config: .init(deviceClientID: "$(MDBLIST_DEVICE_CLIENT_ID)", pkceClientID: " "),
            http: http, tokenStore: tokens, coordinator: .init()
        )
        await service.refreshStatus()
        service.connect()
        service.connect { _, _ in XCTFail("No configured authorization client"); throw CancellationError() }
        XCTAssertEqual(service.phase, .unavailable)
        XCTAssertNil(service.client)
        XCTAssertTrue(http.sent.isEmpty)
        XCTAssertEqual(tokens.load(), saved)
    }

    func testDeviceGrantPollsAtRequestedIntervalAndBacksOffUntilApproval() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/oauth/device-authorization/", json: deviceReply)
        http.stub(pathSuffix: "/oauth/token/", json: #"{"error":"authorization_pending"}"#, status: 400)
        http.stub(pathSuffix: "/oauth/token/", json: #"{"error":"slow_down"}"#, status: 400)
        http.stub(pathSuffix: "/oauth/token/", json: tokenReply)
        let clock = DeviceClock()
        let auth = MDBListAuthService(config: config, http: http, now: { clock.now }, sleep: { clock.advance($0) })
        let code = try await auth.beginDeviceCode()
        XCTAssertEqual(code.verificationURLComplete?.absoluteString, "https://mdblist.com/oauth/device/?user_code=FOUR-CODE")
        let grant = try await auth.awaitToken(for: code, expiresAt: clock.now.addingTimeInterval(code.expiresIn))
        XCTAssertEqual(grant.clientID, config.deviceClientID)
        XCTAssertEqual(clock.sleeps, [5, 5, 10])
        XCTAssertEqual(try fields(http.sent[0]), ["client_id": "device-app", "scope": "write"])
        for poll in http.sent.dropFirst() {
            XCTAssertEqual(poll.headers["Content-Type"], "application/x-www-form-urlencoded")
            XCTAssertEqual(try fields(poll), [
                "client_id": "device-app", "device_code": "device+&=",
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ])
        }
    }

    func testNetworkInterruptionKeepsTheIssuedCodeAndBacksOffUntilApproval() async throws {
        for failure in [AppError.serverUnreachable, .cancelled] {
            try await checkInterruptedPoll(failure)
        }
    }

    private func checkInterruptedPoll(_ failure: AppError) async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/oauth/device-authorization/", json: deviceReply)
        http.stub(pathSuffix: "/oauth/token/", json: tokenReply)
        let clock = DeviceClock()
        let auth = MDBListAuthService(config: config, http: http, now: { clock.now }, sleep: { interval in
            clock.advance(interval)
            http.error = clock.sleeps.count == 1 ? failure : nil
        })
        let code = try await auth.beginDeviceCode()
        let grant = try await auth.awaitToken(for: code, expiresAt: clock.now.addingTimeInterval(code.expiresIn))
        XCTAssertEqual(grant.accessToken, "access")
        XCTAssertEqual(clock.sleeps, [5, 10])
        XCTAssertEqual(http.sentPaths, ["/oauth/device-authorization/", "/oauth/token/", "/oauth/token/"])
        XCTAssertEqual(http.sent[1].body, http.sent[2].body)
    }

    @MainActor
    func testRepeatedConnectKeepsActiveRequestAndCancelRetiresIt() async throws {
        let http = RecordingHTTPClient()
        let service = MDBListService(config: config, http: http, tokenStore: InMemoryTrackerTokenStore(), coordinator: .init())
        service.connect()
        let task = try XCTUnwrap(service.connectTask)
        service.connect()
        XCTAssertEqual(service.connectTask, task)
        service.cancelConnect()
        await task.value
        XCTAssertTrue(task.isCancelled)
        XCTAssertEqual(service.phase, .disconnected)
        XCTAssertNil(service.verificationURLComplete)
        XCTAssertTrue(http.sent.isEmpty)
    }

    func testReadOnlyApprovalCannotEnableTracking() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/oauth/device-authorization/", json: deviceReply)
        http.stub(pathSuffix: "/oauth/token/", json: tokenReply.replacingOccurrences(of: "write", with: "read"))
        let clock = DeviceClock()
        let auth = MDBListAuthService(config: config, http: http, now: { clock.now }, sleep: { clock.advance($0) })
        let code = try await auth.beginDeviceCode()
        do {
            _ = try await auth.awaitToken(for: code, expiresAt: clock.now.addingTimeInterval(code.expiresIn))
            XCTFail("A read-only grant cannot support tracking or sync")
        } catch MDBListAuthorizationError.insufficientScope {}
        XCTAssertEqual(http.sentPaths, ["/oauth/device-authorization/", "/oauth/token/"])
    }

    @MainActor
    func testUnreachableDeviceEndpointNamesMDBListAndDoesNotEnableTracking() async throws {
        let http = RecordingHTTPClient()
        http.error = .serverUnreachable
        let service = MDBListService(
            config: config, http: http, tokenStore: InMemoryTrackerTokenStore(), coordinator: .init()
        )
        service.connect()
        await service.connectTask?.value
        guard case let .error(message) = service.phase else { return XCTFail("Expected connection failure") }
        XCTAssertTrue(String(localized: message).contains("MDBList"))
        XCTAssertNil(service.client)
        XCTAssertFalse(service.isTrackingEnabled)
        XCTAssertFalse(service.isWatchlistEnabled)
    }

    func testDeviceGrantRejectsUntrustedVerificationLinkAndStopsOnDenial() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/oauth/device-authorization/", json: deviceReply.replacingOccurrences(
            of: "mdblist.com", with: "mdblist.com.example"
        ))
        http.stub(pathSuffix: "/oauth/device-authorization/", json: deviceReply)
        http.stub(pathSuffix: "/oauth/token/", json: #"{"error":"access_denied"}"#, status: 400)
        let clock = DeviceClock()
        let auth = MDBListAuthService(config: config, http: http, now: { clock.now }, sleep: { clock.advance($0) })
        do { _ = try await auth.beginDeviceCode(); XCTFail("Untrusted code entry host") }
        catch AppError.invalidResponse {}
        let code = try await auth.beginDeviceCode()
        do {
            _ = try await auth.awaitToken(for: code, expiresAt: clock.now.addingTimeInterval(6))
            XCTFail("Denied device grant")
        } catch MDBListAuthorizationError.denied {}
        do {
            _ = try await auth.awaitToken(for: code, expiresAt: clock.now.addingTimeInterval(2))
            XCTFail("Expired device grant")
        } catch AppError.quickConnectExpired {}
        XCTAssertEqual(http.sentPaths.filter { $0 == "/oauth/token/" }.count, 1)
    }

    @MainActor
    func testBrowserGrantChecksCallbackAndStartsPlaybackTrackingWithoutWatchlistSync() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/oauth/token/", json: tokenReply)
        http.stub(pathSuffix: "/user", json: accountReply)
        http.stubEmpty(pathSuffix: "/oauth/revoke_token/", status: 200)
        let tokens = InMemoryTrackerTokenStore()
        let service = MDBListService(config: config, http: http, tokenStore: tokens, coordinator: .init(), defaults: defaults)
        service.connect { _, callback in
            try XCTUnwrap(URL(string: callback.absoluteString + "?state=wrong&code=approved"))
        }
        await service.connectTask?.value
        XCTAssertNil(tokens.load())
        XCTAssertFalse(service.isTrackingEnabled)
        XCTAssertTrue(http.sent.isEmpty)
        service.connect { url, callback in
            XCTAssertEqual(callback.absoluteString, "https://plozz.app/auth/mdblist/callback")
            XCTAssertEqual(url.host, "mdblist.com")
            XCTAssertEqual(url.path(percentEncoded: false), "/oauth/authorize/")
            let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(query["client_id"], "browser-app")
            XCTAssertEqual(query["redirect_uri"], callback.absoluteString)
            XCTAssertEqual(query["scope"], "write")
            XCTAssertEqual(query["code_challenge_method"], "S256")
            XCTAssertEqual(query["code_challenge"]?.count, 43)
            let state = try XCTUnwrap(query["state"])
            return try XCTUnwrap(URL(string: callback.absoluteString + "?code=approved&state=" + state))
        }
        await service.connectTask?.value
        XCTAssertEqual(http.sentPaths, ["/oauth/token/", "/user"])
        let exchange = try fields(http.sent[0])
        XCTAssertEqual(Set(exchange.keys), ["grant_type", "code", "code_verifier", "client_id", "redirect_uri"])
        XCTAssertEqual(exchange["grant_type"], "authorization_code")
        XCTAssertEqual(exchange["code_verifier"]?.count, 43)
        XCTAssertEqual(exchange["redirect_uri"], MDBListConfig.redirectURI.absoluteString)
        XCTAssertEqual(http.sent[1].headers["Authorization"], "Bearer access")
        XCTAssertTrue(http.sent[1].queryItems.isEmpty)
        XCTAssertEqual(service.phase, .connected(username: "viewer"))
        XCTAssertTrue(service.isTrackingEnabled)
        XCTAssertFalse(service.isWatchlistEnabled)
        let scrobbler = try XCTUnwrap(service.playbackScrobbler())
        http.stub(pathSuffix: "/scrobble/pause", json: #"{"action":"pause"}"#)
        let movie = MediaItem(id: "movie", title: "Film", kind: .movie, providerIDs: ["Tmdb": "42"])
        await scrobbler.scrobble(item: movie, progress: 25, event: .pause)
        XCTAssertEqual(http.sentPaths.last, "/scrobble/pause")
        XCTAssertNil(service.historyEdit(item: movie, watched: true, at: .distantPast))
        service.setTrackingEnabled(false)
        let restored = MDBListService(config: config, http: http, tokenStore: tokens, coordinator: .init(), defaults: defaults)
        await restored.refreshStatus()
        XCTAssertNotNil(restored.connectionID)
        XCTAssertNil(restored.playbackScrobbler(), "Restoring a saved connection must respect a manual pause.")
        await service.disconnect()
        XCTAssertNil(tokens.load())
        XCTAssertNil(service.client)
        XCTAssertNil(service.connectionID)
        XCTAssertEqual(try fields(XCTUnwrap(http.sent.last)), [
            "token": "refresh+&=", "token_type_hint": "refresh_token", "client_id": "browser-app",
        ])
    }

    @MainActor
    func testRefreshRetainsIssuingAppGrantAndOptInsButReplacedGrantCannotInheritThem() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/user", json: accountReply)
        http.stub(pathSuffix: "/oauth/token/", json: tokenReply)
        http.stub(pathSuffix: "/lists/user", json: "[1]")
        let tokens = InMemoryTrackerTokenStore(tokens: .init(
            accessToken: "before", refreshToken: "before+&=", expiresAt: .distantFuture,
            accountIdentity: "grant", clientID: config.pkceClientID
        ))
        let service = MDBListService(
            config: config, http: http, tokenStore: tokens, coordinator: .init(), defaults: defaults
        )
        await service.refreshStatus()
        let original = try XCTUnwrap(service.connectionID)
        let revision = service.connectionRevision
        let client = try XCTUnwrap(service.client)
        service.setTrackingEnabled(true)
        let admission = try XCTUnwrap(service.trackingAdmissionID)
        XCTAssertFalse(service.isWatchlistEnabled)
        service.setWatchlistEnabled(true)
        let listAdmission = try XCTUnwrap(service.watchlistAdmissionID)
        var expired = try XCTUnwrap(tokens.load())
        expired.expiresAt = .distantPast
        try tokens.save(expired)
        let response: [Int] = try await client.get("/lists/user")
        XCTAssertEqual(response, [1])
        XCTAssertEqual(try fields(http.sent[1]), [
            "grant_type": "refresh_token", "refresh_token": "before+&=", "client_id": "browser-app",
        ])
        XCTAssertEqual(http.sent.last?.headers["Authorization"], "Bearer access")
        await service.refreshStatus()
        XCTAssertEqual(service.connectionID, original)
        XCTAssertEqual(service.connectionRevision, revision)
        XCTAssertEqual(service.trackingAdmissionID, admission)
        XCTAssertEqual(service.watchlistAdmissionID, listAdmission)
        service.setTrackingEnabled(false)
        service.setTrackingEnabled(true)
        XCTAssertNotEqual(service.trackingAdmissionID, admission)
        await service.setActiveProfile(namespace: "other")
        XCTAssertNil(service.client)
        XCTAssertFalse(service.isTrackingEnabled)
        XCTAssertFalse(service.isWatchlistEnabled)
        await service.setActiveProfile(namespace: nil)
        XCTAssertEqual(service.connectionID, original)
        XCTAssertEqual(service.watchlistAdmissionID, listAdmission)
        let count = http.sent.count
        do { try await client.post("/write", body: ["value": 1]); XCTFail("Reused inactive session") }
        catch is CancellationError {}
        XCTAssertEqual(http.sent.count, count)
        let current = try XCTUnwrap(service.client)
        var replacement = try XCTUnwrap(tokens.load())
        replacement.accountIdentity = "another-grant"
        try tokens.save(replacement)
        XCTAssertNil(service.client)
        do { try await current.validateConnection(); XCTFail("Reused a replaced grant") }
        catch is CancellationError {}
        await service.refreshStatus()
        XCTAssertNotEqual(service.connectionID, original)
        XCTAssertFalse(service.isTrackingEnabled)
        XCTAssertFalse(service.isWatchlistEnabled)
    }

    func testRateLimitPausesOtherEndpointsUntilRetryAfterAndDailyReset() async throws {
        let clock = DeviceClock()
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "access", now: { clock.now })
        http.stub(pathSuffix: "/lists/user", json: "{}", status: 429, headers: [
            "Retry-After": "125", "X-RateLimit-Remaining": "400", "X-RateLimit-Reset": "86400"
        ])
        http.stub(pathSuffix: "/lists/user", json: "[1]", headers: [
            "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "86400"
        ])
        http.stubEmpty(pathSuffix: "/sync/ratings")
        do { let _: [Int] = try await client.get("/lists/user"); XCTFail("Expected rate limit") }
        catch { XCTAssertEqual(error as? AppError, .rateLimited(retryAfter: 125)) }
        clock.advance(120)
        do { try await client.post("/sync/ratings", body: [1]); XCTFail("Expected local cooldown") }
        catch { XCTAssertEqual(error as? AppError, .rateLimited(retryAfter: 5)) }
        clock.advance(5)
        let last: [Int] = try await client.get("/lists/user")
        XCTAssertEqual(last, [1])
        do { try await client.post("/sync/ratings", body: [1]); XCTFail("Expected exhausted daily quota") }
        catch { XCTAssertEqual(error as? AppError, .rateLimited(retryAfter: 86_275)) }
        clock.advance(86_275)
        try await client.post("/sync/ratings", body: [1])
        XCTAssertEqual(http.sentPaths, ["/lists/user", "/lists/user", "/sync/ratings"])
    }

    @MainActor
    func testCooldownFollowsKnownAccountAcrossGrantsButNotAnotherAccount() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/user", json: #"{"user_id":1,"username":"viewer"}"#)
        http.stub(pathSuffix: "/user", json: #"{"user_id":1,"username":"viewer"}"#)
        http.stub(pathSuffix: "/user", json: #"{"user_id":2,"username":"other"}"#)
        http.stub(pathSuffix: "/lists/user", json: "{}", status: 429, headers: ["Retry-After": "125"])
        http.stub(pathSuffix: "/lists/user", json: "[2]")
        var tokens = TrackerTokens(accessToken: "access", refreshToken: "refresh", expiresAt: .distantFuture, accountIdentity: "first")
        let store = InMemoryTrackerTokenStore(tokens: tokens)
        let service = MDBListService(config: config, http: http, tokenStore: store, coordinator: .init())
        for grant in ["first", "second"] {
            tokens.accountIdentity = grant
            try store.save(tokens)
            await service.refreshStatus()
            let client = try XCTUnwrap(service.client)
            do { let _: [Int] = try await client.get("/lists/user"); XCTFail("Expected account cooldown") }
            catch AppError.rateLimited {}
        }
        tokens.accountIdentity = "unrelated"
        try store.save(tokens)
        await service.refreshStatus()
        let other = try XCTUnwrap(service.client)
        let lists: [Int] = try await other.get("/lists/user")
        XCTAssertEqual(lists, [2])
        XCTAssertEqual(http.sentPaths, ["/user", "/lists/user", "/user", "/user", "/lists/user"])
    }

    @MainActor
    func testFreeAccountSkipsEpisodeBreakdownAndRejectedBearerRetiresClient() async throws {
        let http = RecordingHTTPClient()
        http.stub(pathSuffix: "/user", json: #"{"username":"viewer","is_supporter":false}"#)
        http.stub(pathSuffix: "/lists/user", json: "{}", status: 401)
        let tokens = InMemoryTrackerTokenStore(tokens: .init(
            accessToken: "access", refreshToken: "refresh", expiresAt: .distantFuture, accountIdentity: "grant"
        ))
        let service = MDBListService(config: config, http: http, tokenStore: tokens, coordinator: .init())
        await service.refreshStatus()
        let client = try XCTUnwrap(service.client)
        let scores = try await client.episodeRatings(series: 7, season: 2, episode: 3)
        XCTAssertTrue(scores.isEmpty)
        do { let _: [Int] = try await client.get("/lists/user"); XCTFail("Expected rejected bearer") }
        catch AppError.unauthorized {}
        XCTAssertNil(service.client)
        XCTAssertTrue(service.hasSavedConnection)
        do { try await client.validateConnection(); XCTFail("Rejected client still usable") }
        catch is CancellationError {}
        XCTAssertEqual(http.sentPaths, ["/user", "/lists/user"])
    }

    @MainActor
    func testInFlightResponseCannotEscapeItsProfileEvenAfterSwitchingBack() async throws {
        let started = expectation(description: "List read started")
        let http = HeldListRead(started: started)
        let tokens = InMemoryTrackerTokenStore(tokens: .init(
            accessToken: "access", refreshToken: "refresh", expiresAt: .distantFuture, accountIdentity: "grant"
        ))
        let service = MDBListService(config: config, http: http, tokenStore: tokens, coordinator: .init())
        await service.refreshStatus()
        let client = try XCTUnwrap(service.client)
        let request = Task<[Int], Error> { try await client.get("/lists/user") }
        await fulfillment(of: [started], timeout: 3)
        await service.setActiveProfile(namespace: "other")
        await service.setActiveProfile(namespace: nil)
        await http.release()
        do { _ = try await request.value; XCTFail("A stale list escaped its activation") }
        catch is CancellationError {}
    }
}

private actor HeldListRead: HTTPClient {
    let started: XCTestExpectation
    private var resume: CheckedContinuation<Void, Never>?
    init(started: XCTestExpectation) { self.started = started }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        XCTAssertEqual(endpoint.redirectPolicy, .doNotFollow)
        XCTAssertTrue(endpoint.redactsURLForLogging)
        let isList = endpoint.path == "/lists/user"
        if isList {
            await withCheckedContinuation { continuation in
                resume = continuation
                started.fulfill()
            }
        }
        return (
            Data((isList ? "[1]" : accountReply).utf8),
            try XCTUnwrap(HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil))
        )
    }

    func release() { resume?.resume(); resume = nil }
}
