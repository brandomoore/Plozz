import CoreModels
import CoreSecureStore
import FeatureAuthCore
import Foundation
import XCTest
@testable import CloudSyncRuntime

@MainActor
final class ProviderReconciliationTests: XCTestCase {
    func testAlreadySignedInHouseholdDoesNotReopenVaultForEachDeviceRecord() async throws {
        let suite = "ProviderReconciliation.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vault = CountingVault()
        let accounts = AccountStore(secureStore: vault)
        var pending = PendingSyncedServersStore(defaults: defaults)
        var records: [String: Data] = [:]
        for index in 0..<4 {
            let server = MediaServer(id: "server-\(index)", name: "Library",
                                     baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")), provider: .jellyfin)
            let account = Account(id: "account-\(index)", server: server, userID: "viewer",
                                  userName: "Viewer", deviceID: "local")
            try accounts.add(account, token: "fixture")
            pending.upsertSynced(SyncedAccountDescriptor(account: account))
            for device in 0..<16 {
                let record = ProviderCredentialRecord(version: 1, sourceDeviceID: "source-\(device)",
                                                      account: account, token: "fixture", share: nil, silo: nil)
                records[record.recordName] = try JSONEncoder().encode(record)
            }
        }
        let sync = ProviderCredentialSync(accounts: accounts, storage: InMemorySecureStore(),
                                          ownership: InMemorySecureStore(), defaults: defaults,
                                          enabled: { true }, didRestore: { XCTFail("Already signed in") })
        try sync.accountVerified("fixture", authority: sync.snapshotAuthority)
        sync.apply(.init(sequence: 1, authority: sync.snapshotAuthority, records: records, cloudAccountID: "fixture"))
        await sync.finishPendingRestoration()
        XCTAssertEqual(records.count, 64)
        let before = vault.counts
        let start = ContinuousClock.now
        for _ in 0..<5 {
            sync.reconcile()
            await sync.finishPendingRestoration()
        }
        let elapsed = start.duration(to: .now)
        let after = vault.counts
        print("PROVIDER_RECONCILE records=\(records.count) passes=5 reads=\(after.total - before.total) main=\(after.main - before.main) elapsed=\(elapsed)")
        XCTAssertEqual(after.main, before.main)
        XCTAssertLessThanOrEqual(after.total - before.total, 5)
        XCTAssertTrue(sync.isReadyForManualSetup)
        XCTAssertEqual(accounts.loadAccounts().count, 4)
    }

    private final class CountingVault: SecureStore, @unchecked Sendable {
        private let store = InMemorySecureStore()
        private let lock = NSLock()
        private var reads = (total: 0, main: 0)
        var counts: (total: Int, main: Int) { lock.withLock { reads } }

        func readString(for key: String) throws -> String? {
            lock.withLock {
                reads.total += 1
                if Thread.isMainThread { reads.main += 1 }
            }
            return try store.readString(for: key)
        }

        func string(for key: String) -> String? { store.string(for: key) }
        func setString(_ value: String, for key: String) throws { try store.setString(value, for: key) }
        func insertStringIfAbsent(_ value: String, for key: String) throws -> Bool {
            try store.insertStringIfAbsent(value, for: key)
        }
        func removeValue(for key: String) throws { try store.removeValue(for: key) }
    }
}
