import Foundation
import CoreModels

/// tvOS accepts kSecAttrSynchronizable but does not upload app Keychain items to iCloud, so Apple
/// TV sign-ins need the encrypted CloudKit channel.
public final class SyncedTokenRegistry: @unchecked Sendable {
    public static let shared = SyncedTokenRegistry()

    public struct Account: Hashable, Sendable {
        public let service: String
        public let account: String

        public init(service: String, account: String) {
            self.service = service
            self.account = account
        }
    }

    private let lock = NSLock()
    private var accounts: Set<Account> = []
    private var onChange: (@Sendable () -> Void)?

    private init() {}

    public func register(service: String, account: String) {
        lock.lock()
        accounts.insert(Account(service: service, account: account))
        lock.unlock()
    }

    public func knownAccounts() -> [Account] {
        lock.lock(); defer { lock.unlock() }
        return accounts.sorted {
            $0.service == $1.service ? $0.account < $1.account : $0.service < $1.service
        }
    }

    /// A device that never signed in also has no token. Only an explicit sign-out may clear
    /// credentials on other devices.
    private static let tombstoneDefaultsKey = "com.plozz.app.trackerTokenTombstones"

    private func tombstoneKey(_ account: Account) -> String {
        "\(account.service)|\(account.account)"
    }

    public func markSignedOut(_ account: Account) {
        var stored = Set(
            UserDefaults.standard.stringArray(forKey: Self.tombstoneDefaultsKey) ?? []
        )
        stored.insert(tombstoneKey(account))
        UserDefaults.standard.set(
            Array(stored).sorted(),
            forKey: Self.tombstoneDefaultsKey
        )
    }

    public func clearSignedOut(_ account: Account) {
        var stored = Set(
            UserDefaults.standard.stringArray(forKey: Self.tombstoneDefaultsKey) ?? []
        )
        guard stored.remove(tombstoneKey(account)) != nil else { return }
        UserDefaults.standard.set(
            Array(stored).sorted(),
            forKey: Self.tombstoneDefaultsKey
        )
    }

    public func isSignedOut(_ account: Account) -> Bool {
        let stored = UserDefaults.standard.stringArray(
            forKey: Self.tombstoneDefaultsKey
        ) ?? []
        return stored.contains(tombstoneKey(account))
    }

    public func setChangeHandler(_ handler: (@Sendable () -> Void)?) {
        lock.lock(); onChange = handler; lock.unlock()
    }

    func noteChanged() {
        lock.lock(); let handler = onChange; lock.unlock()
        handler?()
    }

    public static func store(for account: Account) -> KeychainStore {
        #if os(macOS)
        return KeychainStore(service: account.service, userIndependent: false, fallbackToPerUser: false)
        #else
        KeychainStore(
            service: account.service,
            userIndependent: false,
            fallbackToPerUser: false,
            synchronizable: true
        )
        #endif
    }

    public static func preserveDeviceSignIns(_ accounts: [Account]) throws {
        for account in accounts {
            try preserveDeviceSignIn(
                account: account.account, source: store(for: account),
                local: KeychainStore(service: account.service, userIndependent: false, fallbackToPerUser: false),
                signedOut: shared.isSignedOut(account)
            )
        }
    }

    static func preserveDeviceSignIn(
        account: String, source: any SecureStoring, local: any SecureStoring, signedOut: Bool = false
    ) throws {
        if signedOut {
            try local.removeValue(for: account)
        } else if let raw = try source.readString(for: account) {
            try local.setString(raw, for: account)
        }
    }
}
