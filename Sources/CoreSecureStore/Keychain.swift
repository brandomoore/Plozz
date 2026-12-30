import Foundation
#if canImport(Security)
import Security
#endif
import CoreModels

public protocol SecureStore: SecureStoring {
    func setString(_ value: String, for key: String) throws
    func insertStringIfAbsent(_ value: String, for key: String) throws -> Bool
    func string(for key: String) -> String?
    func removeValue(for key: String) throws
}

#if canImport(Security)
public enum KeychainError: Error, Equatable {
    case unexpectedStatus(OSStatus)
    case encodingFailed
}

final class KeychainReadCache: @unchecked Sendable {
    struct Key: Hashable {
        let service: String
        let userIndependent: Bool
        let fallbackToPerUser: Bool
        let account: String
    }

    static let defaultMaxEntries = 128
    static let shared = KeychainReadCache()

    private let lock = NSLock()
    private let maxEntries: Int
    private var values: [Key: String?] = [:]
    private var generation: UInt64 = 0

    init(maxEntries: Int = defaultMaxEntries) {
        self.maxEntries = max(1, maxEntries)
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return values.count
    }

    func lookup(_ key: Key) -> (hit: Bool, value: String?, generation: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        if let value = values[key] {
            return (true, value, generation)
        }
        return (false, nil, generation)
    }

    func store(_ value: String?, for key: Key, ifGeneration expectedGeneration: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard generation == expectedGeneration else { return }
        if values.count >= maxEntries, values[key] == nil {
            values.removeAll(keepingCapacity: true)
        }
        values[key] = value
    }

    func invalidate(service: String, account: String) {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        values = values.filter { !($0.key.service == service && $0.key.account == account) }
    }

    func invalidate(service: String) {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        values = values.filter { $0.key.service != service }
    }
}

public struct KeychainStore: SecureStore {
    private let service: String
    private let userIndependent: Bool
    private let fallbackToPerUser: Bool
    private let synchronizable: Bool
    static let liveTVCatalogService = "com.plozz.liveTV.catalog"
    private var isLocalCatalog: Bool { !synchronizable && service == Self.liveTVCatalogService }

    public init(
        service: String = "com.plozz.app.tokens",
        userIndependent: Bool = true,
        fallbackToPerUser: Bool = true,
        synchronizable: Bool = false
    ) {
        self.service = service
        self.userIndependent = userIndependent
        self.fallbackToPerUser = fallbackToPerUser
        self.synchronizable = synchronizable
    }

    /// iCloud Keychain cannot synchronize items with a ThisDeviceOnly accessibility class.
    private var accessible: CFString {
        synchronizable ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    }

    private func baseQuery(for key: String? = nil, userIndependent: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        if let key { query[kSecAttrAccount as String] = key }
        #if os(macOS)
        if !synchronizable { MacKeychainScope.current.apply(to: &query, service: service) }
        #endif
        if synchronizable {
            // Keychain queries without kSecAttrSynchronizable do not match synced
            // items, including when updating or deleting them.
            query[kSecAttrSynchronizable as String] = kCFBooleanTrue
        }
        #if os(tvOS)
        if userIndependent {
            query[kSecUseUserIndependentKeychain as String] = kCFBooleanTrue
        }
        #endif
        return query
    }

    private func shouldFallBack(_ status: OSStatus) -> Bool {
        userIndependent
            && fallbackToPerUser
            && (status == errSecMissingEntitlement || status == errSecParam)
    }

    private func cacheKey(for key: String) -> KeychainReadCache.Key {
        KeychainReadCache.Key(
            service: service,
            userIndependent: userIndependent,
            fallbackToPerUser: fallbackToPerUser,
            account: key
        )
    }

    public func setString(_ value: String, for key: String) throws {
        guard let data = value.data(using: .utf8) else { throw KeychainError.encodingFailed }
        if isLocalCatalog {
            KeychainReadCache.shared.invalidate(service: service, account: key)
        }
        defer {
            if isLocalCatalog {
                KeychainReadCache.shared.invalidate(service: service, account: key)
            }
        }

        func upsert(useUserIndependent: Bool) -> OSStatus {
            let query = baseQuery(for: key, userIndependent: useUserIndependent)
            var status = SecItemUpdate(
                query as CFDictionary,
                [kSecValueData as String: data] as CFDictionary
            )
            defer { recordSourceStatus(.keychainWrite, key: key, status: status, shared: useUserIndependent) }
            guard status == errSecItemNotFound else { return status }

            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = accessible
            status = SecItemAdd(addQuery as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(
                    query as CFDictionary,
                    [kSecValueData as String: data] as CFDictionary
                )
            }
            return status
        }

        var status = upsert(useUserIndependent: userIndependent)
        if shouldFallBack(status) { status = upsert(useUserIndependent: false) }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    }

    public func insertStringIfAbsent(_ value: String, for key: String) throws -> Bool {
        guard let data = value.data(using: .utf8) else { throw KeychainError.encodingFailed }
        if isLocalCatalog {
            KeychainReadCache.shared.invalidate(service: service, account: key)
        }
        defer {
            if isLocalCatalog {
                KeychainReadCache.shared.invalidate(service: service, account: key)
            }
        }

        func add(useUserIndependent: Bool) -> OSStatus {
            var query = baseQuery(for: key, userIndependent: useUserIndependent)
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = accessible
            return SecItemAdd(query as CFDictionary, nil)
        }

        var status = add(useUserIndependent: userIndependent)
        if shouldFallBack(status) { status = add(useUserIndependent: false) }
        switch status {
        case errSecSuccess:
            return true
        case errSecDuplicateItem:
            return false
        default:
            throw KeychainError.unexpectedStatus(status)
        }
    }

    public func readString(for key: String) throws -> String? {
        let keyForCache = cacheKey(for: key)
        var cacheGeneration: UInt64?
        if isLocalCatalog && userIndependent {
            let cached = KeychainReadCache.shared.lookup(keyForCache)
            if cached.hit {
                return cached.value
            }
            cacheGeneration = cached.generation
        }

        func copy(useUserIndependent: Bool) -> (OSStatus, AnyObject?) {
            var query = baseQuery(for: key, userIndependent: useUserIndependent)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            recordSourceStatus(.keychainRead, key: key, status: status, shared: useUserIndependent)
            return (status, result)
        }

        let (status, result) = copy(useUserIndependent: userIndependent)
        if status == errSecSuccess {
            guard let data = result as? Data else {
                throw KeychainError.encodingFailed
            }
            guard let value = String(data: data, encoding: .utf8) else {
                throw KeychainError.encodingFailed
            }
            if let cacheGeneration {
                KeychainReadCache.shared.store(value, for: keyForCache, ifGeneration: cacheGeneration)
            }
            return value
        }

        guard userIndependent, fallbackToPerUser else {
            if status == errSecItemNotFound {
                if let cacheGeneration {
                    KeychainReadCache.shared.store(nil, for: keyForCache, ifGeneration: cacheGeneration)
                }
                return nil
            }
            throw KeychainError.unexpectedStatus(status)
        }
        guard status == errSecItemNotFound
                || status == errSecMissingEntitlement
                || status == errSecParam else {
            throw KeychainError.unexpectedStatus(status)
        }
        let (fallbackStatus, fallbackResult) = copy(useUserIndependent: false)
        if fallbackStatus == errSecItemNotFound {
            return nil
        }
        guard fallbackStatus == errSecSuccess, let data = fallbackResult as? Data else {
            throw KeychainError.unexpectedStatus(fallbackStatus)
        }
        guard let value = String(data: data, encoding: .utf8) else {
            throw KeychainError.encodingFailed
        }
        if status == errSecItemNotFound {
            try? setString(value, for: key) // best-effort self-heal into the shared partition
        }
        return value
    }

    public func string(for key: String) -> String? {
        try? readString(for: key)
    }

    public func removeValue(for key: String) throws {
        if isLocalCatalog {
            KeychainReadCache.shared.invalidate(service: service, account: key)
        }
        defer {
            if isLocalCatalog {
                KeychainReadCache.shared.invalidate(service: service, account: key)
            }
        }
        let status = delete(key, shared: userIndependent)
        recordSourceStatus(.keychainRemove, key: key, status: status, shared: userIndependent)
        if userIndependent, fallbackToPerUser {
            // Delete the per-user copy too or read-time recovery can restore the
            // removed secret.
            let perUser = delete(key, shared: false)
            recordSourceStatus(.keychainRemove, key: key, status: perUser, shared: false)
            let sharedSucceeded = status == errSecSuccess
                || status == errSecItemNotFound
                || status == errSecMissingEntitlement
                || status == errSecParam
            guard sharedSucceeded else {
                throw KeychainError.unexpectedStatus(status)
            }
            guard perUser == errSecSuccess || perUser == errSecItemNotFound else {
                throw KeychainError.unexpectedStatus(perUser)
            }
            return
        }
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    /// For a synchronizable store, this deletes the service's items from iCloud Keychain and
    /// other devices too.
    public func removeAll() throws {
        if isLocalCatalog {
            KeychainReadCache.shared.invalidate(service: service)
        }
        defer {
            if isLocalCatalog {
                KeychainReadCache.shared.invalidate(service: service)
            }
        }
        let status = delete(nil, shared: userIndependent)
        recordSourceStatus(.sourceErase, status: status, shared: userIndependent)
        let sharedOK = status == errSecSuccess || status == errSecItemNotFound
            || status == errSecMissingEntitlement || status == errSecParam
        guard sharedOK else { throw KeychainError.unexpectedStatus(status) }
        if userIndependent, fallbackToPerUser {
            let perUser = delete(nil, shared: false)
            recordSourceStatus(.sourceErase, status: perUser, shared: false)
            guard perUser == errSecSuccess || perUser == errSecItemNotFound else {
                throw KeychainError.unexpectedStatus(perUser)
            }
        }

    }

    private func delete(_ key: String?, shared: Bool) -> OSStatus {
        let query = baseQuery(for: key, userIndependent: shared)
        return SecItemDelete(query as CFDictionary)
    }

    private func recordSourceStatus(
        _ event: LiveTVSourceDiagnostics.Event, key: String? = nil, status: OSStatus, shared: Bool
    ) {
        guard service == LiveTVSourcesStore.baseKey else { return }
        #if os(tvOS)
        let sharedPartition = shared
        #else
        let sharedPartition = false
        #endif
        var identities: [LiveTVSourceDiagnostics.Identity: String] = [:]
        identities[.storageKey] = key
        LiveTVSourceDiagnostics.shared.record(
            event, identities: identities,
            flags: [.sharedPartition: sharedPartition, .present: status == errSecSuccess],
            stage: .completed, error: NSError(domain: NSOSStatusErrorDomain, code: Int(status)),
            deduplicate: event == .keychainRead
        )
    }
}
#endif

#if canImport(Security)
public enum DurableLocalStateStoreFactory {
    public static func userIndependent(
        maximumPayloadBytes: Int = DurableLocalStateStore.defaultMaximumPayloadBytes
    ) throws -> DurableLocalStateStore {
        try DurableLocalStateStore(
            secureStore: KeychainStore(
                service: DurableLocalStateStore.keychainService,
                userIndependent: true,
                fallbackToPerUser: false
            ),
            maximumPayloadBytes: maximumPayloadBytes
        )
    }
}
#endif

public final class InMemorySecureStore: SecureStore, @unchecked Sendable {
    private var storage: [String: String] = [:]
    private let lock = NSLock()

    public init() {}

    public func setString(_ value: String, for key: String) throws {
        lock.lock(); defer { lock.unlock() }
        storage[key] = value
    }

    public func insertStringIfAbsent(_ value: String, for key: String) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard storage[key] == nil else { return false }
        storage[key] = value
        return true
    }

    public func string(for key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return storage[key]
    }

    public func readString(for key: String) throws -> String? {
        string(for: key)
    }

    public func removeValue(for key: String) throws {
        lock.lock(); defer { lock.unlock() }
        storage[key] = nil
    }
}
