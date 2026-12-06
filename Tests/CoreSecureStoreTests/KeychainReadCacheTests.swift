import XCTest
@testable import CoreSecureStore

#if canImport(Security)
final class KeychainReadCacheTests: XCTestCase {
    private func makeKey(
        service: String = "com.plozz.test",
        userIndependent: Bool = true,
        fallbackToPerUser: Bool = true,
        account: String = "token"
    ) -> KeychainReadCache.Key {
        KeychainReadCache.Key(
            service: service,
            userIndependent: userIndependent,
            fallbackToPerUser: fallbackToPerUser,
            account: account
        )
    }

    func testHitAndMiss() {
        let cache = KeychainReadCache()
        let key = makeKey()

        let miss = cache.lookup(key)
        XCTAssertFalse(miss.hit)
        XCTAssertNil(miss.value)

        cache.store("secret-value", for: key, ifGeneration: miss.generation)

        let hit = cache.lookup(key)
        XCTAssertTrue(hit.hit)
        XCTAssertEqual(hit.value, "secret-value")
        XCTAssertEqual(cache.count, 1)
    }

    func testCredentialAndPerUserReadsIgnoreProcessCachedValues() {
        for (service, shared) in [("com.plozz.app.tokens", true), (KeychainStore.liveTVCatalogService, false)] {
            let key = makeKey(service: service, userIndependent: shared, account: UUID().uuidString)
            let cache = KeychainReadCache.shared
            cache.store("previous-user", for: key, ifGeneration: cache.lookup(key).generation)
            defer { cache.invalidate(service: service, account: key.account) }
            let store = KeychainStore(service: service, userIndependent: shared)
            XCTAssertNil(store.string(for: key.account))
        }
    }

    func testNegativeCachingNilForMissingItem() {
        let cache = KeychainReadCache()
        let key = makeKey(account: "absent-key")

        let miss = cache.lookup(key)
        XCTAssertFalse(miss.hit)

        cache.store(nil, for: key, ifGeneration: miss.generation)

        let hit = cache.lookup(key)
        XCTAssertTrue(hit.hit)
        XCTAssertNil(hit.value)
    }

    func testGenerationFencedInvalidationRejectsStaleStore() {
        let cache = KeychainReadCache()
        let key = makeKey(account: "race-key")

        // Reader 1 observes a miss at generation G0.
        let reader1 = cache.lookup(key)
        XCTAssertFalse(reader1.hit)

        // Concurrent writer invalidates (bumps generation to G1) while Reader 1 is in flight.
        cache.invalidate(service: key.service, account: key.account)

        // Reader 1 finishes its stale SecItemCopyMatching and tries to populate with G0.
        cache.store("stale-value", for: key, ifGeneration: reader1.generation)
        XCTAssertFalse(cache.lookup(key).hit, "Stale read must not populate cache after invalidation")

        // Reader 2 starts after invalidation (generation G1) and succeeds.
        let reader2 = cache.lookup(key)
        XCTAssertNotEqual(reader2.generation, reader1.generation)
        cache.store("fresh-value", for: key, ifGeneration: reader2.generation)
        let after = cache.lookup(key)
        XCTAssertTrue(after.hit)
        XCTAssertEqual(after.value, "fresh-value")
    }

    func testInvalidateServiceAndAccountClearsAllPartitionVariants() {
        let cache = KeychainReadCache()
        let variants = [
            makeKey(service: "svc-a", userIndependent: true, fallbackToPerUser: true, account: "k1"),
            makeKey(service: "svc-a", userIndependent: true, fallbackToPerUser: false, account: "k1"),
            makeKey(service: "svc-a", userIndependent: false, fallbackToPerUser: true, account: "k1"),
            makeKey(service: "svc-a", userIndependent: false, fallbackToPerUser: false, account: "k1")
        ]
        let otherAccount = makeKey(service: "svc-a", account: "k2")
        let otherService = makeKey(service: "svc-b", account: "k1")

        let gen = cache.lookup(variants[0]).generation
        for (index, key) in variants.enumerated() {
            cache.store("v-\(index)", for: key, ifGeneration: gen)
        }
        cache.store("other-account", for: otherAccount, ifGeneration: gen)
        cache.store("other-service", for: otherService, ifGeneration: gen)

        cache.invalidate(service: "svc-a", account: "k1")

        for key in variants {
            XCTAssertFalse(cache.lookup(key).hit)
        }
        XCTAssertEqual(cache.lookup(otherAccount).value, "other-account")
        XCTAssertTrue(cache.lookup(otherAccount).hit)
        XCTAssertEqual(cache.lookup(otherService).value, "other-service")
        XCTAssertTrue(cache.lookup(otherService).hit)
    }

    func testInvalidateServiceClearsAllAccountsAndVariantsForServiceOnly() {
        let cache = KeychainReadCache()
        let k1 = makeKey(service: "svc-a", userIndependent: true, fallbackToPerUser: true, account: "k1")
        let k2 = makeKey(service: "svc-a", userIndependent: false, fallbackToPerUser: false, account: "k2")
        let otherService = makeKey(service: "svc-b", userIndependent: true, fallbackToPerUser: true, account: "k1")

        let gen = cache.lookup(k1).generation
        cache.store("v1", for: k1, ifGeneration: gen)
        cache.store("v2", for: k2, ifGeneration: gen)
        cache.store("other", for: otherService, ifGeneration: gen)

        cache.invalidate(service: "svc-a")

        XCTAssertFalse(cache.lookup(k1).hit)
        XCTAssertFalse(cache.lookup(k2).hit)
        XCTAssertTrue(cache.lookup(otherService).hit)
        XCTAssertEqual(cache.lookup(otherService).value, "other")
    }

    func testMaxEntryBoundingEvictsOnOverflowAndAllowsInPlaceUpdate() {
        let cache = KeychainReadCache(maxEntries: 3)
        let k1 = makeKey(account: "k1")
        let k2 = makeKey(account: "k2")
        let k3 = makeKey(account: "k3")
        let k4 = makeKey(account: "k4")

        let gen = cache.lookup(k1).generation
        cache.store("v1", for: k1, ifGeneration: gen)
        cache.store("v2", for: k2, ifGeneration: gen)
        cache.store("v3", for: k3, ifGeneration: gen)
        XCTAssertEqual(cache.count, 3)

        // Updating an existing key at capacity does not trigger overflow eviction.
        cache.store("v2-updated", for: k2, ifGeneration: gen)
        XCTAssertEqual(cache.count, 3)
        XCTAssertEqual(cache.lookup(k1).value, "v1")
        XCTAssertEqual(cache.lookup(k2).value, "v2-updated")
        XCTAssertEqual(cache.lookup(k3).value, "v3")

        // Adding a fourth distinct key clears previous entries and stores the new one.
        cache.store("v4", for: k4, ifGeneration: gen)
        XCTAssertEqual(cache.count, 1)
        XCTAssertFalse(cache.lookup(k1).hit)
        XCTAssertFalse(cache.lookup(k2).hit)
        XCTAssertFalse(cache.lookup(k3).hit)
        XCTAssertTrue(cache.lookup(k4).hit)
        XCTAssertEqual(cache.lookup(k4).value, "v4")
    }
}
#endif
