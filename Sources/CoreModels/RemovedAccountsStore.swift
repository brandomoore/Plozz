import Foundation

// MARK: - Removed-account tombstones (household-wide "Remove Everywhere")
// Deleting the iCloud descriptor alone lets another signed-in device publish it again. Keep the
// removal marker until the account is added back.

public struct AccountRemovalDTO: Codable, Hashable, Sendable {
    public var accountID: String
    public var removedAtEpoch: Int

    public init(accountID: String, removedAtEpoch: Int) {
        self.accountID = accountID
        self.removedAtEpoch = removedAtEpoch
    }
}

public struct RemovedAccountsStore: Sendable {
    public static let storageKey = "com.plozz.syncSetup.removedAccounts.v1"

    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var all: [String: Int] {
        (defaults.dictionary(forKey: Self.storageKey) as? [String: Int]) ?? [:]
    }

    public var removedIDs: Set<String> { Set(all.keys) }

    public func isRemoved(_ id: String) -> Bool { all[id] != nil }

    /// Store the incoming epoch seconds verbatim. Taking the minimum or maximum can change the
    /// next capture's bytes and overwrite the peer's record.
    public mutating func markRemoved(_ id: String, at epoch: Int) {
        var map = all
        map[id] = epoch
        defaults.set(map, forKey: Self.storageKey)
    }

    public mutating func clear(_ id: String) {
        var map = all
        guard map[id] != nil else { return }
        map[id] = nil
        defaults.set(map, forKey: Self.storageKey)
    }

    public mutating func removeAll() {
        defaults.removeObject(forKey: Self.storageKey)
    }
}
