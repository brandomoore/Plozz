import XCTest
import CoreModels
import CoreUI
@testable import AppShell

final class HomeRuntimeScopeTests: XCTestCase {
    @MainActor
    func testRetainedResumeModelIsOnlyVisibleInItsOwnScope() {
        let box = LazyViewState<String>()
        XCTAssertNil(box.existingValue(forKey: "alice"))
        _ = box.value(forKey: "alice") { "alice-resume" }
        XCTAssertEqual(box.existingValue(forKey: "alice"), "alice-resume")
        XCTAssertNil(box.existingValue(forKey: "bob"))
        _ = box.value(forKey: "bob") { "bob-resume" }
        XCTAssertNil(box.existingValue(forKey: "alice"))
        XCTAssertEqual(box.existingValue(forKey: "bob"), "bob-resume")
    }

    func testIdentityKeyChangesOnProfileSwitch() {
        let alice = HomeRuntimeScope.identityKey(profileID: "alice", plexPlaybackIdentityKey: "")
        let bob = HomeRuntimeScope.identityKey(profileID: "bob", plexPlaybackIdentityKey: "")
        XCTAssertNotEqual(alice, bob)
    }

    func testIdentityKeyChangesOnPlexHomeUserSwitch() {
        let before = HomeRuntimeScope.identityKey(
            profileID: "alice",
            plexPlaybackIdentityKey: "plex#owner"
        )
        let after = HomeRuntimeScope.identityKey(
            profileID: "alice",
            plexPlaybackIdentityKey: "plex#managed-user"
        )
        XCTAssertNotEqual(before, after)
    }

    func testIdentityKeyIsStableForTheSameScope() {
        XCTAssertEqual(
            HomeRuntimeScope.identityKey(profileID: "alice", plexPlaybackIdentityKey: "plex#owner"),
            HomeRuntimeScope.identityKey(profileID: "alice", plexPlaybackIdentityKey: "plex#owner")
        )
    }

    func testAccountScopeChangesWhenAServerIsToggled() {
        XCTAssertNotEqual(
            HomeRuntimeScope.accountScopeKey([account(id: "a")]),
            HomeRuntimeScope.accountScopeKey([account(id: "a"), account(id: "b")])
        )
    }

    func testApprovedAddressChangesRebuildRetainedProvidersWithoutChangingIdentity() {
        let before = account(id: "a")
        var after = before
        after.server.alternateConnectionURLs = [URL(string: "http://192.168.1.50")!]
        XCTAssertNotEqual(HomeRuntimeScope.accountScopeKey([before]), HomeRuntimeScope.accountScopeKey([after]))
        XCTAssertEqual(before.id, after.id)
        XCTAssertEqual(before.credentialRevision, after.credentialRevision)
    }

    func testAccountScopeIsOrderIndependentAndRevisionSensitive() {
        let first = account(id: "a")
        var rotated = first
        rotated.credentialRevision = CredentialRevision()
        let second = account(id: "b")

        XCTAssertEqual(
            HomeRuntimeScope.accountScopeKey([first, second]),
            HomeRuntimeScope.accountScopeKey([second, first])
        )
        XCTAssertNotEqual(
            HomeRuntimeScope.accountScopeKey([first]),
            HomeRuntimeScope.accountScopeKey([rotated])
        )
    }

    private func account(id: String) -> Account {
        Account(
            id: id,
            server: MediaServer(
                id: "server-\(id)",
                name: id,
                baseURL: URL(string: "https://\(id).example.test")!,
                provider: .jellyfin
            ),
            userID: "user-\(id)",
            userName: id,
            deviceID: "device"
        )
    }

    // MARK: - homeScopeKey (the Home/Search subtree identity)

    func testHomeScopeKeyChangesOnProfileSwitchWithIdenticalAccounts() {
        let accounts = [account(id: "a"), account(id: "b")]
        let alice = HomeRuntimeScope.homeScopeKey(profileID: "alice", accounts: accounts)
        let bob = HomeRuntimeScope.homeScopeKey(profileID: "bob", accounts: accounts)
        XCTAssertNotEqual(alice, bob)
    }

    func testHomeScopeKeyStillChangesWhenAccountsChange() {
        let before = HomeRuntimeScope.homeScopeKey(profileID: "alice", accounts: [account(id: "a")])
        let after = HomeRuntimeScope.homeScopeKey(
            profileID: "alice",
            accounts: [account(id: "a"), account(id: "b")]
        )
        XCTAssertNotEqual(before, after)
    }

    func testHomeScopeKeyIsStableForTheSameInputs() {
        let accounts = [account(id: "a"), account(id: "b")]
        XCTAssertEqual(
            HomeRuntimeScope.homeScopeKey(profileID: "alice", accounts: accounts),
            HomeRuntimeScope.homeScopeKey(profileID: "alice", accounts: accounts)
        )
    }

    func testHomeScopeKeyIgnoresAccountOrder() {
        let accounts = [account(id: "a"), account(id: "b")]
        XCTAssertEqual(
            HomeRuntimeScope.homeScopeKey(profileID: "alice", accounts: accounts),
            HomeRuntimeScope.homeScopeKey(profileID: "alice", accounts: accounts.reversed())
        )
    }

}
