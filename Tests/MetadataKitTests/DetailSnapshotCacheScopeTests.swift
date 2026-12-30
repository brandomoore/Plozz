import XCTest
@testable import MetadataKit

final class DetailSnapshotCacheScopeTests: XCTestCase {
    func testDifferentProfilesProduceDifferentDigests() {
        let a = DetailSnapshotCacheScope(profileID: "alice", identityMaterial: "acct-1")
        let b = DetailSnapshotCacheScope(profileID: "bob", identityMaterial: "acct-1")
        XCTAssertNotEqual(a.digest, b.digest)
        XCTAssertNotEqual(a, b)
    }

    func testDifferentIdentityMaterialProducesDifferentDigests() {
        let base = DetailSnapshotCacheScope(profileID: "p", identityMaterial: "a#r1")
        let rotated = DetailSnapshotCacheScope(profileID: "p", identityMaterial: "a#r2")
        let added = DetailSnapshotCacheScope(profileID: "p", identityMaterial: "a#r1|b#r1")
        XCTAssertNotEqual(base.digest, rotated.digest)
        XCTAssertNotEqual(base.digest, added.digest)
        XCTAssertNotEqual(rotated.digest, added.digest)
    }

    func testEqualInputsProduceEqualDeterministicScope() {
        let first = DetailSnapshotCacheScope(profileID: "p", identityMaterial: "a#r1|b#r2")
        let second = DetailSnapshotCacheScope(profileID: "p", identityMaterial: "a#r1|b#r2")
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.digest, second.digest)
        XCTAssertEqual(first.directoryComponent, second.directoryComponent)
        XCTAssertEqual(first.directoryComponent, "05ecba4b8ac758f8b95605ba407e084c49ce8e5123ffc979668747da43ae1832",
                       "An encoding change must not orphan existing detail snapshots.")
    }

    func testDigestIsFixedLengthLowercaseHex() {
        let scope = DetailSnapshotCacheScope(
            profileID: "profile-with-emoji-🎬",
            identityMaterial: "server/path secret token PIN username"
        )
        XCTAssertEqual(scope.digest.count, 64)
        XCTAssertTrue(scope.digest.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        XCTAssertEqual(scope.directoryComponent, scope.digest)
    }

    func testDigestDoesNotEmbedSecretOrIdentityMaterial() {
        let secretMaterial = "token=SUPER_SECRET_123 user=brandon share=//nas/movies"
        let scope = DetailSnapshotCacheScope(profileID: "brandon", identityMaterial: secretMaterial)
        XCTAssertFalse(scope.digest.contains("SUPER_SECRET_123"))
        XCTAssertFalse(scope.digest.contains("brandon"))
        XCTAssertFalse(scope.digest.contains("nas"))
        XCTAssertFalse(scope.digest.contains("token"))
    }

    func testProfileAndMaterialAreNotIndependentlySwappable() {
        let a = DetailSnapshotCacheScope(profileID: "ab", identityMaterial: "cd")
        let b = DetailSnapshotCacheScope(profileID: "a", identityMaterial: "bcd")
        XCTAssertNotEqual(a.digest, b.digest)
    }
}
