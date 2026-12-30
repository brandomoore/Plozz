import Foundation
import CoreModels
import CoreNetworking
import CoreSecureStore
import TraktService

/// tvOS accepts kSecAttrSynchronizable but does not sync app Keychain items through iCloud. Tracker
/// sign-ins need encrypted CloudKit transport to reach or leave Apple TV.
public enum TrackerTokenSyncBridge {
    static let signedOutValue = Data("Plozz.TrackerSignedOut.v1".utf8)
    public static func preserveLocalSignInsBeforeDisablingSync() throws {
        guard SyncSetupFeatureFlag().usesOnboardingConsent else { return }
        try SyncedTokenRegistry.preserveDeviceSignIns(
            SyncedTokenRegistry.shared.knownAccounts().filter { !TraktSharedRefreshBootstrap.manages($0) }
        )
    }

    public static func erasureStores(profileNamespaces: [String?]) -> [any TraktTokenStoring] {
        var stores: [any TraktTokenStoring] = Set(profileNamespaces + [nil]).flatMap { namespace in
            ["trakt.oauth", "wetrakr.oauth", "mdblist.oauth"].map {
                KeychainTraktTokenStore(account: $0, namespace: namespace)
            }
        }
        let existing = Set(stores.map(\.coordinationID))
        stores += SyncedTokenRegistry.shared.knownAccounts().filter {
            TraktSharedRefreshBootstrap.manages($0)
                && !existing.contains($0.service + "\0" + $0.account)
        }.map { KeychainTraktTokenStore(service: $0.service, account: $0.account) }
        return stores
    }

    public static func eraseLocalTokens() throws {
        for account in SyncedTokenRegistry.shared.knownAccounts() {
            try SyncedTokenBox<String>(service: account.service, account: account.account).clear()
        }
        for synchronizable in [true, false] {
            try KeychainStore(
                service: "com.plozz.app.tokens", userIndependent: false,
                fallbackToPerUser: false, synchronizable: synchronizable
            ).removeAll()
        }
        NotificationCenter.default.post(name: .plozzTrackerTokensDidChangeRemotely, object: nil)
    }

    static func recordName(for account: SyncedTokenRegistry.Account) -> SyncRecordID {
        "trackerToken:\(account.service)|\(account.account)"
    }

    static func account(
        fromRecordName name: SyncRecordID
    ) -> SyncedTokenRegistry.Account? {
        let prefix = "trackerToken:"
        guard name.hasPrefix(prefix) else { return nil }
        let body = name.dropFirst(prefix.count)
        guard let separator = body.firstIndex(of: "|") else { return nil }
        let service = String(body[..<separator])
        let account = String(body[body.index(after: separator)...])
        guard !service.isEmpty, !account.isEmpty else { return nil }
        return SyncedTokenRegistry.Account(service: service, account: account)
    }

    /// A missing local token can mean this device has never signed in. Publishing it as empty
    /// would sign out other devices.
    public static func capture(
        fallback: [SyncRecordID: Data]
    ) -> [SyncRecordID: Data] {
        var records: [SyncRecordID: Data] = [:]
        var signedOut: Set<SyncRecordID> = []
        for account in SyncedTokenRegistry.shared.knownAccounts() {
            guard !TraktSharedRefreshBootstrap.manages(account) else { continue }
            let name = recordName(for: account)
            let local = KeychainStore(
                service: account.service, userIndependent: false,
                fallbackToPerUser: false, synchronizable: false)
            if local.string(for: SyncedTokenBox<String>.localAuthenticationKey(account.account)) != nil,
               let raw = local.string(for: account.account) {
                records[name] = Data(raw.utf8)
                continue
            }
            if SyncedTokenRegistry.shared.isSignedOut(account) {
                records[name] = signedOutValue
                signedOut.insert(name)
                continue
            }
            let store = SyncedTokenRegistry.store(for: account)
            guard let raw = store.string(for: account.account),
                  let data = raw.data(using: .utf8) else { continue }
            records[name] = data
        }
        for (name, value) in fallback where records[name] == nil {
            guard let account = account(fromRecordName: name) else { continue }
            guard !TraktSharedRefreshBootstrap.manages(account) else { continue }
            guard !signedOut.contains(name) else { continue }
            records[name] = value
            let store = SyncedTokenRegistry.store(for: account)
            if value != signedOutValue, store.string(for: account.account) == nil,
               let raw = String(data: value, encoding: .utf8) {
                do {
                    try store.setString(raw, for: account.account)
                    FanoutDiagnostics.emit("keychain.cloudHeal account=\(account.account)")
                } catch {
                    PlozzLog.sync.error("Tracker credential recovery could not save to Keychain")
                }
            }
        }
        return records
    }

    @discardableResult
    public static func apply(_ changes: SyncLocalChanges) -> [SyncedTokenRegistry.Account] {
        var touched: [SyncedTokenRegistry.Account] = []
        var sharedTrakt: Set<SyncedTokenRegistry.Account> = []
        for (name, value) in changes {
            if let account = TraktSharedRefreshBootstrap.account(forRecordName: name),
               TraktSharedRefreshBootstrap.manages(account) {
                SyncedTokenRegistry.shared.register(service: account.service, account: account.account)
                sharedTrakt.insert(account)
                continue
            }
            guard let account = account(fromRecordName: name) else { continue }
            let store = SyncedTokenRegistry.store(for: account)
            guard let value, value != signedOutValue else {
                SyncedTokenRegistry.shared.markSignedOut(account)
                do {
                    try store.removeValue(for: account.account)
                    let local = KeychainStore(
                        service: account.service, userIndependent: false,
                        fallbackToPerUser: false, synchronizable: false
                    )
                    try local.removeValue(for: SyncedTokenBox<String>.localAuthenticationKey(account.account))
                    try local.removeValue(for: account.account)
                    touched.append(account)
                } catch {
                    PlozzLog.sync.error("Remote tracker sign-out could not remove a local credential")
                }
                continue
            }
            guard let raw = String(data: value, encoding: .utf8) else { continue }
            guard store.string(for: account.account) != raw else { continue }
            do { try store.setString(raw, for: account.account) }
            catch {
                PlozzLog.sync.error("Remote tracker sign-in could not be saved to Keychain")
                continue
            }
            SyncedTokenRegistry.shared.clearSignedOut(account)
            SyncedTokenRegistry.shared.register(
                service: account.service,
                account: account.account
            )
            touched.append(account)
        }
        if !sharedTrakt.isEmpty {
            let accounts = Array(sharedTrakt)
            Task { await TraktSharedRefreshBootstrap.synchronize(accounts) }
        }
        if !touched.isEmpty {
            NotificationCenter.default.post(
                name: .plozzTrackerTokensDidChangeRemotely,
                object: nil
            )
            FanoutDiagnostics.emit(
                "keychain.cloudApply accounts=\(touched.map(\.account).sorted().joined(separator: ","))"
            )
        }
        return touched
    }
}


extension Notification.Name {
    public static let plozzTrackerTokensDidChangeRemotely = Notification.Name(
        "com.plozz.app.trackerTokensDidChangeRemotely"
    )
}
