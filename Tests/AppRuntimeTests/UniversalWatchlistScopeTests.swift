import XCTest
@testable import AppRuntime
@testable import TrackerRuntime

final class UniversalWatchlistScopeTests: XCTestCase {
    func testPersistentScopeDoesNotContainARuntimeGeneration() {
        let firstLaunch = UniversalWatchlistScope.persistent(
            profileID: "profile",
            accountsKey: "plex-account",
            plexIdentityKey: "plex-account#owner"
        )
        let nextLaunch = UniversalWatchlistScope.persistent(
            profileID: "profile",
            accountsKey: "plex-account",
            plexIdentityKey: "plex-account#owner"
        )
        XCTAssertEqual(firstLaunch, nextLaunch)
    }

    func testLiveScopeChangesWithIdentityGeneration() {
        let before = UniversalWatchlistScope.live(
            profileID: "profile",
            identityGeneration: 0,
            accountsKey: "plex-account"
        )
        let after = UniversalWatchlistScope.live(
            profileID: "profile",
            identityGeneration: 1,
            accountsKey: "plex-account"
        )
        XCTAssertNotEqual(before, after)
    }

    func testPersistentScopeChangesWithPlexHomeUser() {
        let owner = UniversalWatchlistScope.persistent(
            profileID: "profile",
            accountsKey: "plex-account",
            plexIdentityKey: "plex-account#owner"
        )
        let managed = UniversalWatchlistScope.persistent(
            profileID: "profile",
            accountsKey: "plex-account",
            plexIdentityKey: "plex-account#managed-user"
        )
        XCTAssertNotEqual(owner, managed)
    }

    func testPersistentScopeChangesWithServerSet() {
        let both = UniversalWatchlistScope.persistent(
            profileID: "profile",
            accountsKey: "a,b",
            plexIdentityKey: "a#owner|b#owner"
        )
        let one = UniversalWatchlistScope.persistent(
            profileID: "profile",
            accountsKey: "a",
            plexIdentityKey: "a#owner"
        )
        XCTAssertNotEqual(both, one)
    }
}
