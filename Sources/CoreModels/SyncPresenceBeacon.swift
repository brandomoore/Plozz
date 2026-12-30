import Foundation

// MARK: - Non-secret presence beacon

public struct SyncPresenceBeacon: Codable, Hashable, Sendable {
    public var setupExists: Bool
    public var deviceName: String
    public var serverCount: Int
    public var profileCount: Int
    public var schemaVersion: Int
    public var updatedAt: Date

    public static let currentSchemaVersion = 1

    public init(
        setupExists: Bool,
        deviceName: String,
        serverCount: Int,
        profileCount: Int,
        schemaVersion: Int = SyncPresenceBeacon.currentSchemaVersion,
        updatedAt: Date = Date()
    ) {
        self.setupExists = setupExists
        self.deviceName = deviceName
        self.serverCount = serverCount
        self.profileCount = profileCount
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
    }
}

public protocol PresenceBeaconStoring: Sendable {
    func read() -> SyncPresenceBeacon?
    func write(_ beacon: SyncPresenceBeacon)
    func clear()
}

public final class InMemoryPresenceBeaconStore: PresenceBeaconStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var beacon: SyncPresenceBeacon?
    public init(_ initial: SyncPresenceBeacon? = nil) { self.beacon = initial }
    public func read() -> SyncPresenceBeacon? { lock.lock(); defer { lock.unlock() }; return beacon }
    public func write(_ beacon: SyncPresenceBeacon) { lock.lock(); self.beacon = beacon; lock.unlock() }
    public func clear() { lock.lock(); beacon = nil; lock.unlock() }
}

public final class UbiquitousPresenceBeaconStore: PresenceBeaconStoring, @unchecked Sendable {
    public static let key = "com.plozz.syncSetup.presenceBeacon"
    private let store: NSUbiquitousKeyValueStore

    public init(store: NSUbiquitousKeyValueStore = .default) {
        self.store = store
        self.store.synchronize()
    }

    public func read() -> SyncPresenceBeacon? {
        guard let data = store.data(forKey: Self.key) else { return nil }
        return try? JSONDecoder().decode(SyncPresenceBeacon.self, from: data)
    }

    public func write(_ beacon: SyncPresenceBeacon) {
        guard let data = try? JSONEncoder().encode(beacon) else { return }
        store.set(data, forKey: Self.key)
        store.synchronize()
    }

    public func clear() {
        store.removeObject(forKey: Self.key)
        store.synchronize()
    }
}

public enum PresenceBeaconEvaluator {
    public static func shouldOfferContinue(
        beacon: SyncPresenceBeacon?,
        thisDeviceIsConfigured: Bool
    ) -> Bool {
        guard let beacon, beacon.setupExists, beacon.serverCount > 0 else { return false }
        return !thisDeviceIsConfigured
    }
}
