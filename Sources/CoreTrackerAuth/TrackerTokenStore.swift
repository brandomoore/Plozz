import Foundation
import CoreSecureStore
#if canImport(Security)
import Security
#endif

public protocol TrackerTokenStoring: Sendable {
    func load() -> TrackerTokens?
    func save(_ tokens: TrackerTokens) throws
    func clear() throws
    /// Pass nil for the primary profile to retain access to tokens stored before profile
    /// namespacing.
    func setNamespace(_ namespace: String?)
    func snapshot() -> any TrackerTokenStoring
    var coordinationID: String { get }
}

#if canImport(Security)
public final class KeychainTrackerTokenStore: TrackerTokenStoring, @unchecked Sendable {
    private let box: SyncedTokenBox<TrackerTokens>
    private let service: String
    private let account: String
    private var namespace: String?
    private let lock = NSLock()

    public init(
        service: String = "com.plozz.app.tokens",
        account: String = "trakt.oauth",
        namespace: String? = nil
    ) {
        self.service = service
        self.account = account
        self.namespace = namespace
        box = SyncedTokenBox(
            service: service,
            account: account,
            namespace: namespace
        )
    }

    public func setNamespace(_ namespace: String?) {
        lock.lock()
        defer { lock.unlock() }
        self.namespace = namespace
        box.setNamespace(namespace)
    }
    public func snapshot() -> any TrackerTokenStoring {
        lock.lock()
        defer { lock.unlock() }
        return KeychainTrackerTokenStore(service: service, account: account, namespace: namespace)
    }
    public var coordinationID: String {
        lock.lock()
        defer { lock.unlock() }
        let suffix = namespace.flatMap { $0.isEmpty ? nil : ".\($0)" } ?? ""
        return "\(service)\u{0}\(account)\(suffix)"
    }
    public func load() -> TrackerTokens? { box.load() }
    public func save(_ tokens: TrackerTokens) throws { try box.save(tokens) }
    public func clear() throws { try box.clear() }
}
#endif

public final class InMemoryTrackerTokenStore: TrackerTokenStoring, @unchecked Sendable {
    private final class Storage: @unchecked Sendable {
        let id = UUID().uuidString
        let lock = NSLock()
        var tokens: [String: TrackerTokens] = [:]
    }
    private let storage: Storage
    private var namespace: String?
    private let lock = NSLock()

    public init(tokens: TrackerTokens? = nil) {
        storage = Storage()
        if let tokens { storage.tokens[""] = tokens }
    }

    private init(storage: Storage, namespace: String?) {
        self.storage = storage
        self.namespace = namespace
    }

    public func snapshot() -> any TrackerTokenStoring {
        lock.lock()
        defer { lock.unlock() }
        return InMemoryTrackerTokenStore(storage: storage, namespace: namespace)
    }

    public var coordinationID: String {
        lock.lock()
        defer { lock.unlock() }
        return "\(storage.id)\u{0}\(namespace ?? "")"
    }

    public func setNamespace(_ namespace: String?) {
        lock.lock(); defer { lock.unlock() }
        self.namespace = namespace
    }

    public func load() -> TrackerTokens? {
        lock.lock(); defer { lock.unlock() }
        storage.lock.lock(); defer { storage.lock.unlock() }
        return storage.tokens[namespace ?? ""]
    }

    public func save(_ tokens: TrackerTokens) throws {
        lock.lock(); defer { lock.unlock() }
        storage.lock.lock(); defer { storage.lock.unlock() }
        storage.tokens[namespace ?? ""] = tokens
    }

    public func clear() throws {
        lock.lock(); defer { lock.unlock() }
        storage.lock.lock(); defer { storage.lock.unlock() }
        storage.tokens[namespace ?? ""] = nil
    }
}
