#if os(iOS)
import AppRuntime
import Foundation
import CoreModels
import CoreNetworking
import FeatureAuthCore
import FeatureSyncSetup
import SeerService
import CoreSecureStore

// MARK: - Legacy mobile publication and pairing
// Older mobile clients depend on Keychain publication. Legacy Seerr entries are read-only because
// new transfers require CloudKit consent.
extension PlozziOSAppModel {

    nonisolated private static let portableCredService = "com.plozz.portablecred.v1"

    private var portableCredStore: KeychainStore {
        KeychainStore(service: Self.portableCredService, userIndependent: false, synchronizable: true)
    }

    static func makePortableCredentialPublisher() -> SerializedCredentialPublisher {
        let store = KeychainStore(service: portableCredService, userIndependent: false, synchronizable: true)
        return SerializedCredentialPublisher(
            store: store, clearStore: { try store.removeAll() },
            isEnabled: { SyncSetupFeatureFlag().allowsAutomaticSync },
            onFailure: { operation, error in
                if case KeychainError.unexpectedStatus(let status) = error {
                    PlozzLog.auth.error("KeychainSync: \(operation.rawValue) failed, status=\(status)")
                } else {
                    PlozzLog.auth.error("KeychainSync: \(operation.rawValue) failed")
                }
            }
        )
    }

    func currentSecretsBundle() -> SyncSecretsBundle {
        Self.buildSecretsBundle(accounts: accountsProviders.accounts, accountStore: accountStore)
    }

    nonisolated static func buildSecretsBundle(accounts: [Account], accountStore: AccountPersisting) -> SyncSecretsBundle {
        var bundle = SyncSecretsBundle.portable(accounts: accounts, store: accountStore)
        bundle.seerrProfiles = currentSeerrProfiles()
        return bundle
    }

    // MARK: - Shared household Seerr connection

    nonisolated private static let portableSeerrKey = "household.seerr.connection.v1"
    nonisolated private static let portableSeerrProfilesKey = "household.seerr.profiles.v1"

    nonisolated static func seerrAccountConnectionStore() -> SeerAccountConnectionStore {
        SeerAccountConnectionStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
    }

    nonisolated private static func currentSeerrProfiles() -> [String: SeerProfileConnections]? {
        do { return try seerrAccountConnectionStore().exportAPIKeys() }
        catch {
            PlozzLog.auth.error("Seerr pairing could not read profile connections")
            return nil
        }
    }

    nonisolated static func seerrConnectionStore() -> HouseholdSeerConnectionStore {
        HouseholdSeerConnectionStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
    }

    nonisolated static func currentSeerrSecret() -> SeerrSecret? {
        guard let connection = seerrConnectionStore().load() else { return nil }
        return SeerrSecret(baseURL: connection.baseURL.absoluteString, apiKey: connection.apiKey)
    }

    @discardableResult
    static func installSeerrSecretIfAbsent(_ secret: SeerrSecret) -> Bool {
        let store = seerrConnectionStore()
        guard store.load() == nil, let url = URL(string: secret.baseURL) else { return false }
        do {
            try store.save(SeerConnection(baseURL: url, apiKey: secret.apiKey))
            return true
        } catch {
            PlozzLog.auth.error("KeychainSync: Seerr install failed: \(error.localizedDescription)")
            return false
        }
    }

    func publishPortableCredentials() {
        guard !isOfflineMode, applicationIsActive else { return }
        guard SyncSetupFeatureFlag().allowsAutomaticSync else { return }
        let captured = SyncSecretsBundle.portable(accounts: accountsProviders.accounts, store: accountStore)
        let bundle = SyncSecretsBundle(
            accounts: captured.accounts.filter {
                providerCredentialSync.mayPublish(accountID: $0.accountID, credential: $0.token)
            },
            shares: captured.shares.filter {
                providerCredentialSync.mayPublish(accountID: $0.accountID, credential: $0.credentialEnvelope)
            })
        portableCredentialPublisher.publish {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var records: [String: String] = [:]
            for secret in bundle.accounts {
                records[secret.accountID] = String(decoding: try encoder.encode(secret), as: UTF8.self)
            }
            for share in bundle.shares {
                records[share.accountID] = String(decoding: try encoder.encode(share), as: UTF8.self)
            }
            return records
        }
    }

    private func adoptSyncedSeerrConnection(from store: KeychainStore) {
        if portableCredentialPublisher.mayRead(Self.portableSeerrProfilesKey),
           let json = store.string(for: Self.portableSeerrProfilesKey) {
            do {
                let connections = try JSONDecoder().decode([String: SeerProfileConnections].self, from: Data(json.utf8))
                let changed = try Self.seerrAccountConnectionStore().importAPIKeysIfAbsent(
                    connections, allowedProfiles: Set(profiles.profilesForSync.map(\.id))
                )
                if changed.contains(profiles.activeProfileID) {
                    Task { await seerService.reloadConnection() }
                }
            } catch { PlozzLog.auth.error("Seerr synced profile connections could not be restored") }
            return
        }
        guard portableCredentialPublisher.mayRead(Self.portableSeerrKey) else { return }
        guard let json = store.string(for: Self.portableSeerrKey) else {
            PlozzLog.auth.info("KeychainSync: no Seerr connection in iCloud Keychain yet")
            return
        }
        guard let data = json.data(using: .utf8),
              let secret = try? JSONDecoder().decode(SeerrSecret.self, from: data) else {
            PlozzLog.auth.error("KeychainSync: Seerr connection in iCloud Keychain is undecodable")
            return
        }
        guard let url = URL(string: secret.baseURL) else {
            PlozzLog.auth.error("KeychainSync: shared Seerr address is invalid")
            return
        }
        do {
            let legacyStore = Self.seerrConnectionStore()
            guard try legacyStore.read() == nil else { return }
            let connection = SeerConnection(baseURL: url, apiKey: secret.apiKey)
            try Self.seerrAccountConnectionStore().importLegacyIfAbsent(
                connection, profiles: profiles.profilesForSync
            )
            try legacyStore.save(connection)
        } catch {
            PlozzLog.auth.error("KeychainSync: legacy Seerr profile connections could not be restored")
            return
        }
        PlozzLog.auth.info("KeychainSync: adopted shared Seerr connection from iCloud Keychain")
        Task { await seerService.reloadConnection() }
    }

    func removePortableCredential(_ accountID: String) {
        portableCredentialPublisher.removeValue(for: accountID)
    }

    /// Deleting synchronizable credentials propagates to other devices, including for accounts
    /// this device has never held locally.
    func removeAllPortableCredentials() async throws {
        try await withCheckedThrowingContinuation { continuation in
            portableCredentialPublisher.removeAll { continuation.resume(with: $0) }
        }
    }

    func hasPortableCredential(_ accountID: String) -> Bool {
        providerCredentialSync.hasCredential(for: accountID)
    }

    func autoConnectFromSyncedCredentials() {
        guard !isOfflineMode else { return }
        guard SyncSetupFeatureFlag().allowsAutomaticSync else { return }
        providerCredentialSync.reconcile()
        adoptSyncedSeerrConnection(from: portableCredStore)
    }
}
#endif
