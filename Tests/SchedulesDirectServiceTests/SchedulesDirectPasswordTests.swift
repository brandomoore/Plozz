import CoreModels
import Foundation
import XCTest
@testable import SchedulesDirectService

/// A saved session never stands in for the password.
final class SchedulesDirectPasswordTests: XCTestCase {
    private let wrongPassword = "{\"code\":4003,\"message\":\"Invalid user.\"}"

    func testAWrongPasswordIsRefusedWhileASessionIsStored() async throws {
        let fixture = SchedulesDirectFixture()
        fixture.stubLogin()
        let owner = fixture.service()
        try await owner.signIn(username: "alice", password: "secret-pw")

        fixture.http.replace("/token", wrongPassword)
        let other = fixture.service(namespace: "kid")
        do {
            try await other.signIn(username: "alice", password: "guess")
            XCTFail("The password was not checked.")
        } catch SchedulesDirectError.needsAttention(let attention) {
            XCTAssertEqual(attention.reason, .invalidCredentials)
        }
        let refused = await other.state()
        XCTAssertFalse(refused.isSignedIn)

        // The profile that is signed in keeps working on its session.
        let state = await owner.state()
        XCTAssertNil(state.attention)
        fixture.http.stub("/lineups", "{\"code\":0,\"lineups\":[]}")
        let requests = fixture.http.count(suffix: "/token")
        _ = try await owner.refreshLineups()
        XCTAssertEqual(fixture.http.count(suffix: "/token"), requests)
    }

    func testAChangedPasswordIsCheckedAndSaved() async throws {
        let fixture = SchedulesDirectFixture()
        fixture.stubLogin()
        let service = fixture.service()
        try await service.signIn(username: "alice", password: "secret-pw")
        try await service.signIn(username: "alice", password: "new-secret")
        XCTAssertEqual(fixture.http.count(suffix: "/token"), 2)
        let body = try XCTUnwrap(fixture.http.bodies(suffix: "/token").last)
        XCTAssertTrue(String(decoding: body, as: UTF8.self).contains(SchedulesDirectCredentials.sha1Hex("new-secret")))
        // The same password again needs no new session, also after a relaunch.
        fixture.relaunch()
        try await fixture.service(namespace: "kid").signIn(username: "alice", password: "new-secret")
        XCTAssertEqual(fixture.http.count(suffix: "/token"), 2)
    }

    func testDeletingAProfileRemovesOnlyItsLogin() async throws {
        let fixture = SchedulesDirectFixture()
        fixture.stubLogin()
        try await fixture.service().signIn(username: "alice", password: "secret-pw")
        let deleted = fixture.service(namespace: "kid")
        try await deleted.signIn(username: "bob", password: "other-pw")
        await deleted.purgeProfile()
        let removed = await deleted.state(), kept = await fixture.service().state()
        XCTAssertFalse(removed.isSignedIn)
        XCTAssertEqual(kept.username, "alice")
        XCTAssertFalse(fixture.secure.values.keys.contains { $0.contains("kid") })
    }

    func testPurgingSharedAccountPreservesCacheAndTokenUntilLastProfileIsPurgedEvenWithFlagOff() async throws {
        let fixture = SchedulesDirectFixture()
        fixture.stubLogin()
        let owner = fixture.service()
        let kid = fixture.service(namespace: "kid")
        try await owner.signIn(username: "alice", password: "secret-pw")
        try await kid.signIn(username: "alice", password: "secret-pw")

        let accountKey = SchedulesDirectCredentials(username: "alice", password: "secret-pw").accountKey
        let accountDir = fixture.root.appendingPathComponent(accountKey)
        XCTAssertTrue(FileManager.default.fileExists(atPath: accountDir.appendingPathComponent("account.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: accountDir.appendingPathComponent("governor.json").path))

        // Delete kid while feature flag is OFF: kid credentials go, shared account stays for owner.
        fixture.flags = RuntimeFeatureFlags(enabled: [])
        await fixture.service(namespace: "kid").purgeProfile()
        XCTAssertFalse(fixture.secure.values.keys.contains { $0.contains("kid") })
        XCTAssertNotNil(fixture.secure.values["schedulesdirect.token.\(accountKey)"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: accountDir.appendingPathComponent("account.json").path))

        // Owner still has credentials and shared state when re-enabled.
        fixture.flags = RuntimeFeatureFlags(enabled: [.schedulesDirect])
        let ownerState = await fixture.service().state()
        XCTAssertEqual(ownerState.username, "alice")

        // Delete the last profile with flag OFF: credentials, token, cache, governor.json and directory are removed.
        fixture.flags = RuntimeFeatureFlags(enabled: [])
        await fixture.service().purgeProfile()
        XCTAssertTrue(fixture.secure.values.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: accountDir.path))
    }
}
