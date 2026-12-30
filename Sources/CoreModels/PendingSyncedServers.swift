import Foundation

// MARK: - Pending synced servers (device-local)

public struct PendingSyncedServersStore: Sendable {
    public static let storageKey = "com.plozz.syncSetup.pendingServers.v1"
    public static let ignoredKey = "com.plozz.syncSetup.ignoredServers.v1"
    public static let promptedKey = "com.plozz.syncSetup.promptedServers.v1"
    public static let deferredSetupKey = "com.plozz.syncSetup.deferredSetup.v1"

    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var pending: [SyncedAccountDescriptor] {
        let ignored = ignoredIDs
        return storedDescriptors.filter { !ignored.contains($0.id) }
    }

    public var all: [SyncedAccountDescriptor] { storedDescriptors }

    public var ignoredIDs: Set<String> {
        Set(defaults.stringArray(forKey: Self.ignoredKey) ?? [])
    }

    @discardableResult
    public mutating func reconcile(
        syncedDescriptors: [SyncedAccountDescriptor],
        localAccountIDs: Set<String>
    ) -> [SyncedAccountDescriptor] {
        let unauthorized = syncedDescriptors.filter { !localAccountIDs.contains($0.id) }
        let syncedIDs = Set(syncedDescriptors.map(\.id))
        var kept = unauthorized
        kept.sort { $0.id < $1.id }
        store(kept)

        pruneSets(toKeep: syncedIDs)

        let ignored = ignoredIDs
        let prompted = promptedIDs
        return kept.filter { !ignored.contains($0.id) && !prompted.contains($0.id) }
    }

    public mutating func ignore(_ id: String) {
        var ids = ignoredIDs
        ids.insert(id)
        defaults.set(Array(ids), forKey: Self.ignoredKey)
    }

    public mutating func upsertSynced(_ descriptor: SyncedAccountDescriptor) {
        var all = Dictionary(uniqueKeysWithValues: storedDescriptors.map { ($0.id, $0) })
        all[descriptor.id] = descriptor
        store(all.values.sorted { $0.id < $1.id })
    }

    public mutating func removeSynced(_ id: String) {
        var all = Dictionary(uniqueKeysWithValues: storedDescriptors.map { ($0.id, $0) })
        all[id] = nil
        store(all.values.sorted { $0.id < $1.id })
        unignore(id)
        clearSetupDeferral(id)
    }

    public func pending(excludingLocal localAccountIDs: Set<String>) -> [SyncedAccountDescriptor] {
        let ignored = ignoredIDs
        return storedDescriptors
            .filter { !localAccountIDs.contains($0.id) && !ignored.contains($0.id) }
            .sorted { $0.id < $1.id }
    }

    public func newlyPending(excludingLocal localAccountIDs: Set<String>) -> [SyncedAccountDescriptor] {
        let prompted = promptedIDs
        return pending(excludingLocal: localAccountIDs).filter { !prompted.contains($0.id) }
    }

    public mutating func unignore(_ id: String) {
        var ids = ignoredIDs
        ids.remove(id)
        defaults.set(Array(ids), forKey: Self.ignoredKey)
    }

    public mutating func markPrompted(_ ids: [String]) {
        var set = promptedIDs
        ids.forEach { set.insert($0) }
        defaults.set(Array(set), forKey: Self.promptedKey)
    }

    public func setupOffers(from candidates: [SyncedAccountDescriptor]) -> [SyncedAccountDescriptor] {
        let deferred = deferredSetupIDs
        return candidates.filter { !deferred.contains($0.id) }
    }

    public mutating func deferSetup(_ ids: [String]) {
        var deferred = deferredSetupIDs
        deferred.formUnion(ids)
        defaults.set(Array(deferred), forKey: Self.deferredSetupKey)
        markPrompted(ids)
    }

    private var deferredSetupIDs: Set<String> {
        Set(defaults.stringArray(forKey: Self.deferredSetupKey) ?? [])
    }

    private mutating func clearSetupDeferral(_ id: String) {
        var deferred = deferredSetupIDs
        deferred.remove(id)
        defaults.set(Array(deferred), forKey: Self.deferredSetupKey)
    }

    public mutating func forget(_ id: String) {
        store(storedDescriptors.filter { $0.id != id })
        unignore(id)
        clearSetupDeferral(id)
    }

    /// Clear pending descriptors when iCloud accounts change so one household's servers cannot
    /// be published under another Apple ID.
    public mutating func removeAll() {
        store([])
        defaults.set([String](), forKey: Self.ignoredKey)
        defaults.set([String](), forKey: Self.promptedKey)
        defaults.set([String](), forKey: Self.deferredSetupKey)
    }

    public var promptedIDs: Set<String> {
        Set(defaults.stringArray(forKey: Self.promptedKey) ?? [])
    }

    // MARK: Storage

    private var storedDescriptors: [SyncedAccountDescriptor] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([SyncedAccountDescriptor].self, from: data)
        else { return [] }
        return decoded
    }

    private func store(_ descriptors: [SyncedAccountDescriptor]) {
        if let data = try? JSONEncoder().encode(descriptors) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    private mutating func pruneSets(toKeep: Set<String>) {
        let prunedIgnored = ignoredIDs.intersection(toKeep)
        defaults.set(Array(prunedIgnored), forKey: Self.ignoredKey)
        let prunedPrompted = promptedIDs.intersection(toKeep)
        defaults.set(Array(prunedPrompted), forKey: Self.promptedKey)
        defaults.set(Array(deferredSetupIDs.intersection(toKeep)), forKey: Self.deferredSetupKey)
    }
}
