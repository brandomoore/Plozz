import XCTest
import CoreModels
import FeatureAuth
@testable import AppRuntime
@testable import AppShell

final class LegacyPlexHomeTokens {
    private let storage = InMemorySecureStore()
    var cache: PlexHomeUserTokenCache { PlexHomeUserTokenCache(store: storage) }

    func token(account: String, homeUser: String) -> String? {
        storage.string(for: "\(account)\u{1F}\(homeUser)")
    }

    func discoverToken(account: String, homeUser: String) -> String? {
        storage.string(for: "\(account)\u{1F}\(homeUser)\u{1F}discover")
    }

    func seed(account: String, homeUser: String, server: String? = nil, cloud: String? = nil) throws {
        let key = "\(account)\u{1F}\(homeUser)"
        if let server { try storage.setString(server, for: key) }
        if let cloud { try storage.setString(cloud, for: key + "\u{1F}discover") }
        let raw = storage.string(for: "__index__") ?? "{}"
        var index = try JSONDecoder().decode([String: Set<String>].self, from: Data(raw.utf8))
        index[account, default: []].insert(homeUser)
        try storage.setString(String(decoding: JSONEncoder().encode(index), as: UTF8.self), for: "__index__")
    }
}

final class PlexHomeUserTokenCacheTests: XCTestCase {
    func testRemoveSingleEntryLeavesOthers() throws {
        let tokens = LegacyPlexHomeTokens()
        try tokens.seed(account: "acctA", homeUser: "user1", server: "tok-1")
        try tokens.seed(account: "acctA", homeUser: "user2", server: "tok-2")

        tokens.cache.remove(account: "acctA", homeUser: "user1")

        XCTAssertNil(tokens.token(account: "acctA", homeUser: "user1"))
        XCTAssertEqual(tokens.token(account: "acctA", homeUser: "user2"), "tok-2")
    }

    func testRemoveAllForAccountPurgesEveryHomeUser() throws {
        let tokens = LegacyPlexHomeTokens()
        try tokens.seed(account: "acctA", homeUser: "user1", server: "tok-1")
        try tokens.seed(account: "acctA", homeUser: "user2", server: "tok-2")
        try tokens.seed(account: "acctB", homeUser: "user1", server: "tok-B")

        tokens.cache.removeAll(account: "acctA")

        XCTAssertNil(tokens.token(account: "acctA", homeUser: "user1"))
        XCTAssertNil(tokens.token(account: "acctA", homeUser: "user2"))
        XCTAssertEqual(tokens.token(account: "acctB", homeUser: "user1"), "tok-B",
                       "Other accounts are untouched")
    }

    func testRemoveAllPurgesEverything() throws {
        let tokens = LegacyPlexHomeTokens()
        try tokens.seed(account: "acctA", homeUser: "user1", server: "tok-1")
        try tokens.seed(account: "acctB", homeUser: "user1", server: "tok-B")

        tokens.cache.removeAll()

        XCTAssertNil(tokens.token(account: "acctA", homeUser: "user1"))
        XCTAssertNil(tokens.token(account: "acctB", homeUser: "user1"))
    }

    func testCloudOnlyCredentialIsIndexedForAccountAndGlobalRemoval() throws {
        let tokens = LegacyPlexHomeTokens()
        try tokens.seed(account: "acctA", homeUser: "userA", cloud: "cloud-A")
        try tokens.seed(account: "acctB", homeUser: "userB", cloud: "cloud-B")
        tokens.cache.removeAll(account: "acctA")
        XCTAssertNil(tokens.discoverToken(account: "acctA", homeUser: "userA"))
        XCTAssertEqual(tokens.discoverToken(account: "acctB", homeUser: "userB"), "cloud-B")
        tokens.cache.removeAll()
        XCTAssertNil(tokens.discoverToken(account: "acctB", homeUser: "userB"))
    }
}
