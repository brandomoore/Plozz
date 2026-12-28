import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import ProviderSilo

private actor RestartingSiloHTTP: HTTPClient {
    private var online = false
    private let provenUndelivered: Bool
    private let refusal: (status: Int, type: String, retryAfter: String?)?
    private(set) var refreshCount = 0

    init(provenUndelivered: Bool = true, refusal: (Int, String, String?)? = nil) {
        self.provenUndelivered = provenUndelivered
        self.refusal = refusal
    }
    func recover() { online = true }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let result = try await sendRaw(endpoint, baseURL: baseURL)
        try result.1.validateSuccessStatus()
        return result
    }

    func sendRaw(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let json: String
        if endpoint.path == "/api/v2/auth/refresh" {
            refreshCount += 1
            XCTAssertTrue(endpoint.reportsUndeliveredRequests)
            if !online {
                if let refusal {
                    let body = try JSONEncoder().encode(["type": refusal.type])
                    return (body, try XCTUnwrap(HTTPURLResponse(
                        url: baseURL, statusCode: refusal.status, httpVersion: nil,
                        headerFields: refusal.retryAfter.map { ["Retry-After": $0] }
                    )))
                }
                if provenUndelivered { throw HTTPRequestNotSentError(underlying: .serverUnreachable) }
                throw AppError.serverUnreachable
            }
            json = #"{"access_token":"new-access","refresh_token":"new-refresh","expires_in":3600}"#
        } else {
            XCTAssertTrue(online)
            json = #"{"items":[{"id":"movies","name":"Movies","type":"movie"}]}"#
        }
        return (Data(json.utf8), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private final class SiloCooldownClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_800_000_000)

    func now() -> Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date.addTimeInterval(seconds) } }
}

private actor RateLimitedSiloHTTP: HTTPClient {
    private(set) var requests: [Endpoint] = []
    let headers: [String: String]

    init(headers: [String: String]) { self.headers = headers }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        requests.append(endpoint)
        return (
            Data(#"{"items":[{"id":"movies","name":"Movies","type":"movie"}]}"#.utf8),
            try XCTUnwrap(HTTPURLResponse(
                url: baseURL, statusCode: requests.count == 1 ? 429 : 200,
                httpVersion: nil, headerFields: headers
            ))
        )
    }
}

private actor PacedSiloHTTP: HTTPClient {
    private(set) var requests: [(path: String, instant: ContinuousClock.Instant, background: Bool)] = []

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        requests.append((endpoint.path, .now, IdentityEnrichment.isBackgroundScan))
        return (
            Data(),
            try XCTUnwrap(HTTPURLResponse(
                url: baseURL, statusCode: endpoint.path.hasSuffix("/blocked") ? 429 : 204,
                httpVersion: nil, headerFields: ["Retry-After": "120"]
            ))
        )
    }
}

private actor LockedProfileHTTP: HTTPClient {
    let problem: String
    let verification: String
    private(set) var paths: [String] = []

    init(problem: String = "https://siloserver.org/docs/api/v2/problems/profile_verification_required",
         verification: String = #"{"valid":true,"profile_token":"new-proof"}"#) {
        self.problem = problem
        self.verification = verification
    }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        paths.append(endpoint.path)
        XCTAssertEqual(endpoint.headers["Authorization"], "Bearer access-secret")
        let body: Data
        let status: Int
        switch endpoint.path {
        case "/api/v2/user/libraries":
            XCTAssertEqual(endpoint.headers["X-Profile-Id"], "profile1")
            if endpoint.headers["X-Profile-Token"] == "new-proof" {
                status = 200
                body = Data(#"{"items":[{"id":"movies","name":"Movies","type":"movie"}]}"#.utf8)
            } else {
                status = 403
                body = try JSONEncoder().encode(["type": problem])
            }
        case "/api/v2/profiles/profile1/verify-pin":
            XCTAssertEqual(endpoint.method, .post)
            XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: XCTUnwrap(endpoint.body)), ["pin": "1234"])
            status = 200
            body = Data(verification.utf8)
        default: throw AppError.notFound
        }
        return (body, try XCTUnwrap(HTTPURLResponse(url: baseURL, statusCode: status, httpVersion: nil, headerFields: nil)))
    }
}

extension SiloProviderTests {
    func testLockedLibraryCanReopenWithNewProofWithoutPairingOrReplacingTheLogin() async throws {
        let original = try credential(profileToken: "old-proof")
        let raw = try original.encoded()
        let context = context(raw)
        let http = LockedProfileHTTP()
        let store = SiloCredentialStub(raw)
        let provider = try SiloProvider(context: context, credentials: store, http: http)
        do {
            _ = try await provider.libraries()
            XCTFail("Locked libraries must request the scoped profile PIN")
        } catch {
            XCTAssertEqual(error as? AppError, .profilePINRequired(accountID: context.accountID, revision: context.credentialRevision))
        }
        let commit = try await provider.verifyProfilePIN("1234")
        XCTAssertEqual(try store.credential(accountID: context.accountID, revision: context.credentialRevision), raw)
        try commit()
        let saved = try store.credential(accountID: context.accountID, revision: context.credentialRevision)
        let updated = try SiloCredential.decode(saved)
        XCTAssertEqual(updated.loginID, original.loginID)
        XCTAssertEqual(updated.refreshToken, original.refreshToken)
        let reopened = try SiloProvider(context: context, credentials: store, http: http)
        let libraries = try await reopened.libraries()
        XCTAssertEqual(libraries.map(\.id), ["movies"])
        let paths = await http.paths
        XCTAssertEqual(paths, ["/api/v2/user/libraries", "/api/v2/profiles/profile1/verify-pin", "/api/v2/user/libraries"])
    }

    func testProfileProofCannotOverwriteAConcurrentRotationOrRelabelAnUnrelatedForbidden() async throws {
        let raw = try credential().encoded()
        let context = context(raw)
        let store = SiloCredentialStub(raw)
        let provider = try SiloProvider(context: context, credentials: store,
                                        http: LockedProfileHTTP(problem: "https://proxy.invalid/profile_verification_required"))
        do { _ = try await provider.libraries(); XCTFail("Expected forbidden") }
        catch { XCTAssertEqual(error as? AppError, .unauthorized) }
        let commit = try await provider.verifyProfilePIN("1234")
        let replacement = try credential().encoded()
        try store.rotateCredential(accountID: context.accountID, revision: context.credentialRevision, expected: raw, replacement: replacement)
        XCTAssertThrowsError(try commit()) { XCTAssertEqual($0 as? AppError, .conflict) }
        do { _ = try await provider.verifyProfilePIN("1234"); XCTFail("A replaced login cannot be unlocked") }
        catch { XCTAssertEqual(error as? AppError, .conflict) }
        XCTAssertEqual(try store.credential(accountID: context.accountID, revision: context.credentialRevision), replacement)
    }

    func testRejectedPINAndMalformedProofDoNotWriteCredentialsOrReplayPIN() async throws {
        for valid in [false, true] {
            let raw = try credential().encoded()
            let context = context(raw)
            let store = SiloCredentialStub(raw)
            let http = LockedProfileHTTP(verification: valid ? #"{"valid":true}"# : #"{"valid":false}"#)
            let provider = try SiloProvider(context: context, credentials: store, http: http)
            do { _ = try await provider.verifyProfilePIN("1234"); XCTFail("Unexpected proof") }
            catch SiloAuthenticationError.incorrectPIN { XCTAssertFalse(valid) }
            catch { XCTAssertTrue(valid); XCTAssertEqual(error as? AppError, .invalidResponse) }
            XCTAssertEqual(try store.credential(accountID: context.accountID, revision: context.credentialRevision), raw)
            let paths = await http.paths
            XCTAssertEqual(paths, ["/api/v2/profiles/profile1/verify-pin"])
        }
    }

    func testBackgroundCatalogReadsArePacedAcrossConcurrentEnrichmentTasks() async throws {
        let raw = try credential().encoded()
        let http = PacedSiloHTTP()
        let client = try SiloClient(context: context(raw), store: SiloCredentialStub(raw), http: http)
        try await IdentityEnrichment.$isBackgroundScan.withValue(true) {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for id in 0..<6 {
                    group.addTask { _ = try await client.send("/catalog/items/\(id)") }
                }
                try await group.waitForAll()
            }
        }
        let requests = await http.requests
        XCTAssertEqual(requests.count, 6)
        XCTAssertEqual(Set(requests.map(\.path)).count, 6)
        XCTAssertTrue(requests.allSatisfy(\.background))
        let first = try XCTUnwrap(requests.first?.instant)
        let last = try XCTUnwrap(requests.last?.instant)
        XCTAssertGreaterThanOrEqual(first.duration(to: last), .milliseconds(950))
        for pair in zip(requests, requests.dropFirst()) {
            XCTAssertGreaterThanOrEqual(pair.0.instant.duration(to: pair.1.instant), .milliseconds(180))
        }
        XCTAssertFalse(IdentityEnrichment.isBackgroundScan)
    }

    func testInteractiveReadsAndWritesDoNotQueueBehindBackgroundScan() async throws {
        let raw = try credential().encoded()
        let http = PacedSiloHTTP()
        let client = try SiloClient(
            context: context(raw), store: SiloCredentialStub(raw), http: http,
            backgroundReadInterval: .seconds(30)
        )
        _ = try await IdentityEnrichment.$isBackgroundScan.withValue(true) {
            try await client.send("/catalog/items/first")
        }
        let pending = Task {
            try await IdentityEnrichment.$isBackgroundScan.withValue(true) {
                try await client.send("/catalog/items/pending")
            }
        }
        defer { pending.cancel() }
        let completed = expectation(description: "Interactive work bypasses background pacing")
        let interactive = Task {
            defer { completed.fulfill() }
            _ = try await client.send("/catalog")
            _ = try await client.send("/playback/start", method: .post)
        }
        defer { interactive.cancel() }
        await fulfillment(of: [completed], timeout: 2)
        interactive.cancel()
        try await interactive.value
        pending.cancel()
        do { _ = try await pending.value; XCTFail("Cancelled background work must not transmit") }
        catch { XCTAssertTrue(error is CancellationError) }
        let requests = await http.requests
        XCTAssertEqual(requests.map(\.path), [
            "/api/v2/catalog/items/first", "/api/v2/catalog", "/api/v2/playback/start"
        ])
        XCTAssertEqual(requests.map(\.background), [true, false, false])
    }

    func testBackgroundReadRechecksAuthorizationAfterPacing() async throws {
        let raw = try credential().encoded()
        let http = PacedSiloHTTP()
        let store = SiloCredentialStub(raw)
        let client = try SiloClient(context: context(raw), store: store, http: http)
        _ = try await IdentityEnrichment.$isBackgroundScan.withValue(true) {
            try await client.send("/catalog/items/first")
        }
        let pending = Task {
            try await IdentityEnrichment.$isBackgroundScan.withValue(true) {
                try await client.send("/catalog/items/pending")
            }
        }
        defer { pending.cancel() }
        try await Task.sleep(for: .milliseconds(50))
        store.remove()
        do { _ = try await pending.value; XCTFail("The login was removed while waiting") }
        catch { XCTAssertEqual(error as? AppError, .unauthorized) }
        let requests = await http.requests
        XCTAssertEqual(requests.map(\.path), ["/api/v2/catalog/items/first"])
    }

    func testBackgroundReadRechecksServerCooldownAfterPacing() async throws {
        let raw = try credential().encoded()
        let http = PacedSiloHTTP()
        let client = try SiloClient(context: context(raw), store: SiloCredentialStub(raw), http: http)
        _ = try await IdentityEnrichment.$isBackgroundScan.withValue(true) {
            try await client.send("/catalog/items/first")
        }
        let pending = Task {
            try await IdentityEnrichment.$isBackgroundScan.withValue(true) {
                try await client.send("/catalog/items/pending")
            }
        }
        defer { pending.cancel() }
        do { _ = try await client.send("/blocked"); XCTFail("Expected the real server refusal") }
        catch { XCTAssertEqual(error as? AppError, .rateLimited(retryAfter: 120)) }
        do { _ = try await pending.value; XCTFail("Queued reads must respect the new cooldown") }
        catch {
            guard case .rateLimited(let remaining) = error as? AppError else {
                return XCTFail("Expected cooldown, got \(error)")
            }
            XCTAssertGreaterThan(try XCTUnwrap(remaining), 110)
        }
        let requests = await http.requests
        XCTAssertEqual(requests.map(\.path), ["/api/v2/catalog/items/first", "/api/v2/blocked"])
    }

    func testRateLimitStopsPendingReadsAndWritesUntilExplicitRetryAfterCooldown() async throws {
        let clock = SiloCooldownClock()
        let raw = try credential().encoded()
        let http = RateLimitedSiloHTTP(headers: ["Retry-After": "120"])
        let client = try SiloClient(
            context: context(raw), store: SiloCredentialStub(raw), http: http,
            now: { clock.now() }, uptime: { clock.now().timeIntervalSinceReferenceDate }
        )
        do { _ = try await client.send("/catalog/items/movie1"); XCTFail("Expected rate limiting") }
        catch { XCTAssertEqual(error as? AppError, .rateLimited(retryAfter: 120)) }
        clock.advance(30)
        for _ in 0..<50 {
            do { _ = try await client.send("/catalog/items/movie2"); XCTFail("The connection is cooling down") }
            catch { XCTAssertEqual(error as? AppError, .rateLimited(retryAfter: 90)) }
        }
        do { _ = try await client.send("/watched/movie1", method: .post); XCTFail("Do not transmit during cooldown") }
        catch { XCTAssertEqual(error as? AppError, .rateLimited(retryAfter: 90)) }
        let blockedRequests = await http.requests
        XCTAssertEqual(blockedRequests.count, 1)

        let independent = try SiloProvider(
            context: context(raw), credentials: SiloCredentialStub(raw),
            http: SiloHTTPStub(["/api/v2/user/libraries": #"{"items":[]}"#])
        )
        let independentLibraries = try await independent.libraries()
        XCTAssertTrue(independentLibraries.isEmpty, "A connection's cooldown must not block other connections")

        clock.advance(90)
        let beforeRetry = await http.requests
        XCTAssertEqual(beforeRetry.count, 1, "Expiry must not automatically replay the refused read or write")
        let libraries: SiloCollection<SiloLibrary> = try await client.request("/user/libraries")
        XCTAssertEqual(libraries.items.map(\.id), ["movies"])
        let finishedRequests = await http.requests
        XCTAssertEqual(finishedRequests.map(\.path), ["/api/v2/catalog/items/movie1", "/api/v2/user/libraries"])
        XCTAssertTrue(finishedRequests.allSatisfy { $0.method == .get })
    }

    func testRateLimitCooldownUsesServerDateAndSafeMissingHeaderFallback() async throws {
        let clock = SiloCooldownClock()
        let serverDate = clock.now().addingTimeInterval(-3600)
        for headers in [
            ["Date": HTTPDate.string(from: serverDate),
             "Retry-After": HTTPDate.string(from: serverDate.addingTimeInterval(60))],
            ["Retry-After": "nan"],
            [:]
        ] {
            let raw = try credential().encoded()
            let http = RateLimitedSiloHTTP(headers: headers)
            let client = try SiloClient(
                context: context(raw), store: SiloCredentialStub(raw), http: http,
                now: { clock.now() }, uptime: { clock.now().timeIntervalSinceReferenceDate }
            )
            do { _ = try await client.send("/user/libraries"); XCTFail("Expected rate limiting") }
            catch {
                XCTAssertEqual(error as? AppError, .rateLimited(retryAfter: headers["Date"] == nil ? nil : 60))
            }
            clock.advance(59)
            do { _ = try await client.send("/user/libraries"); XCTFail("Honor the entire cooldown") }
            catch { XCTAssertEqual(error as? AppError, .rateLimited(retryAfter: 1)) }
            clock.advance(1)
            _ = try await client.send("/user/libraries")
            let requests = await http.requests
            XCTAssertEqual(requests.count, 2)
        }
    }

    func testNASOutageBeforeRefreshTransmissionCanRecoverWithoutLosingLogin() async throws {
        var login = try credential()
        login.expiresAt = .distantPast
        let raw = try login.encoded()
        let store = SiloCredentialStub(raw)
        let ctx = context(raw)
        let http = RestartingSiloHTTP()
        let first = try SiloProvider(context: ctx, credentials: store, http: http)
        do {
            _ = try await first.libraries()
            XCTFail("The NAS is offline.")
        } catch { XCTAssertEqual(error as? AppError, .serverUnreachable) }
        XCTAssertEqual(try store.credential(accountID: ctx.accountID, revision: ctx.credentialRevision), raw)
        await http.recover()
        let reopened = try SiloProvider(context: ctx, credentials: store, http: http)
        let libraries = try await reopened.libraries()
        XCTAssertEqual(libraries.map(\.id), ["movies"])
        let updated = try SiloCredential.decode(store.credential(accountID: ctx.accountID, revision: ctx.credentialRevision))
        XCTAssertEqual(updated.loginID, login.loginID)
        XCTAssertEqual(updated.refreshToken, "new-refresh")
        XCTAssertEqual(updated.refreshPending, false)
        let count = await http.refreshCount
        XCTAssertEqual(count, 2, "Only the proven-undelivered attempt may be retried.")
    }

    func testAmbiguousNetworkFailureStillCannotReplayARotatingRefresh() async throws {
        var login = try credential()
        login.expiresAt = .distantPast
        let raw = try login.encoded()
        let store = SiloCredentialStub(raw)
        let ctx = context(raw)
        let http = RestartingSiloHTTP(provenUndelivered: false)
        let first = try SiloProvider(context: ctx, credentials: store, http: http)
        do { _ = try await first.libraries(); XCTFail("The connection failed.") }
        catch { XCTAssertEqual(error as? AppError, .serverUnreachable) }
        await http.recover()
        let reopened = try SiloProvider(context: ctx, credentials: store, http: http)
        do { _ = try await reopened.libraries(); XCTFail("The first refresh might have consumed its token.") }
        catch { XCTAssertEqual(error as? AppError, .unauthorized) }
        let count = await http.refreshCount
        XCTAssertEqual(count, 1)
    }

    func testTemporaryRefreshRefusalSurvivesReopeningAndRenewsAfterRetryAfter() async throws {
        for (type, retryAfter, delay): (String, String?, TimeInterval) in [
            ("provider_unavailable", nil, 60), ("dependency_unavailable", "30", 30)
        ] {
            let clock = SiloCooldownClock()
            var login = try credential()
            login.expiresAt = .distantPast
            let raw = try login.encoded()
            let ctx = context(raw)
            let store = SiloCredentialStub(raw)
            let http = RestartingSiloHTTP(refusal: (503, "https://siloserver.org/docs/api/v2/problems/\(type)", retryAfter))
            let first = try SiloClient(context: ctx, store: store, http: http, now: clock.now)
            do { _ = try await first.send("/user/libraries"); XCTFail("Renewal should wait") }
            catch { XCTAssertEqual(error as? AppError, .rateLimited(retryAfter: delay)) }

            clock.advance(5)
            await http.recover()
            let reopened = try SiloClient(context: ctx, store: store, http: http, now: clock.now)
            do { _ = try await reopened.send("/user/libraries"); XCTFail("Do not renew early") }
            catch { XCTAssertEqual(error as? AppError, .rateLimited(retryAfter: delay - 5)) }
            let attempts = await http.refreshCount
            XCTAssertEqual(attempts, 1)
            clock.advance(delay - 5)
            let libraries: SiloCollection<SiloLibrary> = try await reopened.request("/user/libraries")
            XCTAssertEqual(libraries.items.map(\.id), ["movies"])
            let updated = try SiloCredential.decode(store.credential(accountID: ctx.accountID, revision: ctx.credentialRevision))
            XCTAssertEqual(updated.loginID, login.loginID)
            XCTAssertEqual(updated.refreshToken, "new-refresh")
            let total = await http.refreshCount
            XCTAssertEqual(total, 2)
        }
    }

    func testUnknownRefreshFailureOrRejectedTokenDoesNotRetry() async throws {
        for refusal in [(503, "https://proxy.test/provider_unavailable"),
                        (401, "https://siloserver.org/docs/api/v2/problems/invalid_token")] {
            var login = try credential()
            login.expiresAt = .distantPast
            let raw = try login.encoded()
            let ctx = context(raw)
            let store = SiloCredentialStub(raw)
            let http = RestartingSiloHTTP(refusal: (refusal.0, refusal.1, "30"))
            let client = try SiloClient(context: ctx, store: store, http: http)
            do { _ = try await client.send("/user/libraries"); XCTFail("Expected refresh refusal") }
            catch { XCTAssertEqual(error as? AppError, refusal.0 == 401 ? .unauthorized : .invalidResponse) }
            let reopened = try SiloClient(context: ctx, store: store, http: http)
            do { _ = try await reopened.send("/user/libraries"); XCTFail("Do not replay this refresh") }
            catch { XCTAssertEqual(error as? AppError, .unauthorized) }
            do { _ = try await reopened.verifyProfilePIN("1234"); XCTFail("A PIN cannot repair this login") }
            catch { XCTAssertEqual(error as? AppError, .unauthorized) }
            let count = await http.refreshCount
            XCTAssertEqual(count, 1)
        }
    }
}
