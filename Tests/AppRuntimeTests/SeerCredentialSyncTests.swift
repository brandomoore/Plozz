import CoreModels
import CoreSecureStore
import FeatureAuthCore
import FeatureSyncCloud
import Foundation
import Observation
import SeerService
import Synchronization
import XCTest
@testable import CloudSyncRuntime

@MainActor
final class SeerCredentialSyncTests: XCTestCase {
    private let viewer = Profile(id: "viewer", name: "Viewer")
    private let directory = URL(fileURLWithPath: "/unused")

    private func install(_ store: SeerAccountConnectionStore, profile: Profile) throws {
        try store.importLegacyIfAbsent(
            .init(baseURL: XCTUnwrap(URL(string: "https://requests.example.test")), apiKey: UUID().uuidString),
            profiles: [profile])
    }

    private func snapshot(_ records: [String: Data], account: String = "A", sequence: UInt64 = 1) -> SyncChannelSnapshot {
        .init(sequence: sequence, authority: "", records: records, cloudAccountID: account)
    }

    func testPeriodicCaptureOnlyInvalidatesThePermissionPresenterForNewConsent() async throws {
        let secure = InMemorySecureStore()
        let sync = SeerCredentialSync(secure: secure, enabled: { true }, roster: { [viewer] in [viewer] }, restored: { _ in })
        let channel = sync.channel(in: directory)
        let capture = try XCTUnwrap(channel.captureSnapshot)
        try await channel.onAccountVerified("A", "")
        let changed = Mutex(false)
        withObservationTracking {
            XCTAssertNil(sync.permission)
        } onChange: {
            changed.withLock { $0 = true }
        }

        _ = try await capture(snapshot([:]))
        XCTAssertFalse(changed.withLock { $0 })
        try install(SeerAccountConnectionStore(secureStore: secure), profile: viewer)
        _ = try await capture(snapshot([:]))
        XCTAssertTrue(changed.withLock { $0 })
        XCTAssertNotNil(sync.permission)
    }

    func testConsentIsBoundToExactSignInAndCloudAccount() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secure = InMemorySecureStore()
        let store = SeerAccountConnectionStore(secureStore: secure)
        try install(store, profile: viewer)
        let provider = ProviderCredentialSync(accounts: AccountStore(secureStore: InMemorySecureStore()),
            storage: InMemorySecureStore(), ownership: InMemorySecureStore(), defaults: defaults,
            enabled: { true }, didRestore: {})
        let sync = SeerCredentialSync(secure: secure, enabled: { true }, roster: { [viewer] in [viewer] }, restored: { _ in })
        let channel = provider.seerChannel(sync, in: directory)
        let capture = try XCTUnwrap(channel.captureSnapshot)
        try provider.accountVerified("A", authority: provider.snapshotAuthority)
        try await channel.onAccountVerified("A", "")
        let unapproved = try await capture(snapshot([:]))
        XCTAssertTrue(unapproved.isEmpty)
        let stale = try XCTUnwrap(provider.publicationPermission)
        XCTAssertEqual(stale.sourceNames, "Seerr — Viewer")
        try store.save(.init(), profileID: viewer.id)
        try install(store, profile: viewer)
        XCTAssertFalse(provider.resolvePublicationPermission(stale, allow: true))
        _ = try await capture(snapshot([:]))
        XCTAssertTrue(provider.resolvePublicationPermission(try XCTUnwrap(provider.publicationPermission), allow: false))
        let declined = try await capture(snapshot([:]))
        XCTAssertTrue(declined.isEmpty)
        XCTAssertNil(provider.publicationPermission)
        try store.save(.init(), profileID: viewer.id)
        try install(store, profile: viewer)
        _ = try await capture(snapshot([:]))
        XCTAssertTrue(provider.resolvePublicationPermission(try XCTUnwrap(provider.publicationPermission), allow: true))
        let approved = try await capture(snapshot([:]))
        XCTAssertEqual(approved.count, 1)
        provider.cancel()
        try provider.accountVerified("B", authority: provider.snapshotAuthority)
        try await channel.onAccountVerified("B", "")
        let switched = try await capture(snapshot([:], account: "B"))
        XCTAssertTrue(switched.isEmpty)
        XCTAssertNil(provider.publicationPermission)
    }

    func testRotationAndDisconnectFollowOnlyUnchangedCopies() async throws {
        let source = InMemorySecureStore()
        let publisher = SeerAccountConnectionStore(secureStore: source)
        try install(publisher, profile: viewer)
        try install(publisher, profile: .init(id: "unknown", name: "Unknown"))
        let sync = SeerCredentialSync(secure: source, enabled: { true }, roster: { [viewer] in [viewer] }, restored: { _ in })
        let channel = sync.channel(in: directory)
        try await channel.onAccountVerified("A", "")
        let capture = try XCTUnwrap(channel.captureSnapshot)
        _ = try await capture(snapshot([:]))
        XCTAssertTrue(sync.resolve(id: try XCTUnwrap(sync.permission).id, allow: true))
        let first = try await capture(snapshot([:]))
        XCTAssertEqual(first.count, 1)
        await channel.applySnapshot?(snapshot(first))

        let target = InMemorySecureStore()
        let receiver = SeerAccountConnectionStore(secureStore: target)
        var changes: [Set<String>] = []
        var allowed = false
        let receiving = SeerCredentialSync(secure: target, enabled: { allowed }, roster: { [viewer] in [viewer] },
            restored: { changes.append($0) }).channel(in: directory)
        try await receiving.onAccountVerified("A", "")
        let apply = try XCTUnwrap(receiving.applySnapshot)
        await apply(snapshot(first))
        XCTAssertTrue(try receiver.load(profileID: viewer.id).connections.isEmpty)
        allowed = true
        await apply(snapshot(first))
        XCTAssertEqual(changes, [[viewer.id]])
        let original = try receiver.load(profileID: viewer.id)
        XCTAssertEqual(original, try publisher.load(profileID: viewer.id))
        XCTAssertFalse(original.connections.isEmpty)
        var rotated = original
        var replacement = try XCTUnwrap(original.selected)
        replacement.credential = .apiKey(key: UUID().uuidString, userID: nil, userName: nil)
        rotated.connections = [replacement]
        try publisher.save(rotated, profileID: viewer.id)
        let second = try await capture(snapshot(first))
        await apply(snapshot(second, sequence: 2))
        XCTAssertEqual(try receiver.load(profileID: viewer.id), rotated)
        await apply(snapshot(first))
        XCTAssertEqual(try receiver.load(profileID: viewer.id), rotated)
        await channel.applySnapshot?(snapshot(second))
        var disconnected = SeerProfileConnections()
        disconnected.configured = true
        try publisher.save(disconnected, profileID: viewer.id)
        let removed = try await capture(snapshot(second))
        await apply(snapshot(removed, sequence: 3))
        XCTAssertEqual(try receiver.load(profileID: viewer.id), disconnected)
        XCTAssertEqual(changes.count, 3)
        try receiver.save(original, profileID: viewer.id)
        await apply(snapshot(second, sequence: 4))
        XCTAssertEqual(try receiver.load(profileID: viewer.id), original)
        await receiving.onAccountSwitch()
        try await receiving.onAccountVerified("B", "")
        let other = try await XCTUnwrap(receiving.captureSnapshot)(snapshot([:], account: "B"))
        XCTAssertTrue(other.isEmpty)
    }
}
