import CoreSecureStore
import CoreModels
import CoreNetworking
import FeatureSyncCloud
import Foundation
import TraktService

public enum TraktSharedRefreshBootstrap {
    /// Install coordination before creating Trakt services or outboxes. A shared refresh must
    /// stay coordinated even offline or with configuration sync disabled.
    public static func install(containerIdentifier: String = "iCloud.com.thatcube.Plozz") {
        guard CloudTraktRefreshTransport.requiresCoordination(containerIdentifier: containerIdentifier) else { return }
        TraktSharedRefresh.shared.configure(.init(
            transport: CloudTraktRefreshTransport(containerIdentifier: containerIdentifier),
            journal: SecureTraktSharedRefreshJournal(store: KeychainStore(
                service: "com.plozz.trakt.sharedRefreshJournal",
                userIndependent: false, fallbackToPerUser: false, synchronizable: false
            )),
            isLocallySignedOut: { scope in
                let parts = scope.split(separator: "\0", omittingEmptySubsequences: false)
                guard parts.count == 2 else { return false }
                return SyncedTokenRegistry.shared.isSignedOut(.init(
                    service: String(parts[0]), account: String(parts[1])
                ))
            },
            allowsDiscovery: { SyncSetupFeatureFlag().allowsAutomaticSignInSync }
        ))
    }

    static func manages(_ account: SyncedTokenRegistry.Account) -> Bool {
        TraktSharedRefresh.shared.isConfigured
            && (account.account == "trakt.oauth" || account.account.hasPrefix("trakt.oauth.")
                || account.account == "wetrakr.oauth" || account.account.hasPrefix("wetrakr.oauth.")
                || account.account == "mdblist.oauth" || account.account.hasPrefix("mdblist.oauth."))
    }

    static func account(forRecordName name: String) -> SyncedTokenRegistry.Account? {
        if let scope = CloudTraktRefreshTransport.scope(recordName: name) {
            let parts = scope.split(separator: "\0", omittingEmptySubsequences: false)
            return .init(service: String(parts[0]), account: String(parts[1]))
        }
        return TrackerTokenSyncBridge.account(fromRecordName: name)
    }

    public static func synchronizeKnownAccounts() async {
        await synchronize(SyncedTokenRegistry.shared.knownAccounts())
    }

    static func synchronize(_ accounts: [SyncedTokenRegistry.Account]) async {
        var changed = false
        for account in Set(accounts) where manages(account) {
            let store = KeychainTraktTokenStore(service: account.service, account: account.account)
            let previous = store.load()
            do {
                try await TraktSharedRefresh.shared.synchronize(store: store)
            } catch {
                PlozzLog.sync.error("Shared Trakt authorization sync deferred; retaining recoverable state")
            }
            changed = changed || previous != store.load()
        }
        if changed {
            NotificationCenter.default.post(name: .plozzTrackerTokensDidChangeRemotely, object: nil)
        }
    }
}
