import Foundation

// MARK: - Same-Apple-ID pairing rendezvous (CloudKit-brokered key authentication)

public struct SyncPairingRendezvous: Codable, Hashable, Sendable, Identifiable {
    public var serviceName: String
    /// Pin the ephemeral public key from the same Apple ID's offer so a LAN peer cannot
    /// substitute its own key.
    public var publicKeyData: Data
    public var deviceName: String
    public var deviceID: String
    public var expiresAtEpoch: Int
    public var protocolVersion: Int
    /// A nil account ID requests whole-device setup. Otherwise transfer only the named account.
    public var requestedAccountID: String?
    public var requestedServerName: String?

    public static let currentProtocolVersion = 1

    public init(
        serviceName: String,
        publicKeyData: Data,
        deviceName: String,
        deviceID: String,
        expiresAtEpoch: Int,
        protocolVersion: Int = SyncPairingRendezvous.currentProtocolVersion,
        requestedAccountID: String? = nil,
        requestedServerName: String? = nil
    ) {
        self.serviceName = serviceName
        self.publicKeyData = publicKeyData
        self.deviceName = deviceName
        self.deviceID = deviceID
        self.expiresAtEpoch = expiresAtEpoch
        self.protocolVersion = protocolVersion
        self.requestedAccountID = requestedAccountID
        self.requestedServerName = requestedServerName
    }

    public init(
        serviceName: String,
        publicKeyData: Data,
        deviceName: String,
        deviceID: String,
        ttlSeconds: Int,
        now: Date = Date(),
        requestedAccountID: String? = nil,
        requestedServerName: String? = nil
    ) {
        self.init(
            serviceName: serviceName,
            publicKeyData: publicKeyData,
            deviceName: deviceName,
            deviceID: deviceID,
            expiresAtEpoch: Int(now.timeIntervalSince1970) + ttlSeconds,
            requestedAccountID: requestedAccountID,
            requestedServerName: requestedServerName
        )
    }

    public var id: String { "rendezvous:\(deviceID)" }

    public func isExpired(now: Date = Date()) -> Bool {
        Int(now.timeIntervalSince1970) > expiresAtEpoch
    }

    public func isUsable(now: Date = Date()) -> Bool {
        protocolVersion == SyncPairingRendezvous.currentProtocolVersion
            && !isExpired(now: now)
            && !serviceName.isEmpty
            && !publicKeyData.isEmpty
    }
}

// MARK: - Matcher (pure target-selection logic)

public enum PairingRendezvousMatcher {

    public static func target(
        from rendezvous: [SyncPairingRendezvous],
        thisDeviceID: String,
        now: Date = Date()
    ) -> SyncPairingRendezvous? {
        rendezvous
            .filter { $0.deviceID != thisDeviceID && $0.isUsable(now: now) }
            .sorted { lhs, rhs in
                if lhs.expiresAtEpoch != rhs.expiresAtEpoch {
                    return lhs.expiresAtEpoch > rhs.expiresAtEpoch
                }
                return lhs.deviceID < rhs.deviceID
            }
            .first
    }

    public static func targets(
        from rendezvous: [SyncPairingRendezvous],
        thisDeviceID: String,
        now: Date = Date()
    ) -> [SyncPairingRendezvous] {
        rendezvous
            .filter { $0.deviceID != thisDeviceID && $0.isUsable(now: now) }
            .sorted { lhs, rhs in
                if lhs.expiresAtEpoch != rhs.expiresAtEpoch {
                    return lhs.expiresAtEpoch > rhs.expiresAtEpoch
                }
                return lhs.deviceID < rhs.deviceID
            }
    }
}

// MARK: - Rendezvous store (iCloud KVS, per-device keys)

public protocol PairingRendezvousStoring: Sendable {
    func publish(_ rendezvous: SyncPairingRendezvous)
    func withdraw(deviceID: String)
    func all() -> [SyncPairingRendezvous]
}

public final class InMemoryPairingRendezvousStore: PairingRendezvousStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var byDevice: [String: SyncPairingRendezvous] = [:]
    public init(_ initial: [SyncPairingRendezvous] = []) {
        for r in initial { byDevice[r.deviceID] = r }
    }
    public func publish(_ rendezvous: SyncPairingRendezvous) {
        lock.lock(); byDevice[rendezvous.deviceID] = rendezvous; lock.unlock()
    }
    public func withdraw(deviceID: String) {
        lock.lock(); byDevice[deviceID] = nil; lock.unlock()
    }
    public func all() -> [SyncPairingRendezvous] {
        lock.lock(); defer { lock.unlock() }; return Array(byDevice.values)
    }
}

public final class UbiquitousPairingRendezvousStore: PairingRendezvousStoring, @unchecked Sendable {
    public static let keyPrefix = "com.plozz.syncSetup.rendezvous."
    private let store: NSUbiquitousKeyValueStore

    public init(store: NSUbiquitousKeyValueStore = .default) {
        self.store = store
        self.store.synchronize()
    }

    private func key(for deviceID: String) -> String { Self.keyPrefix + deviceID }

    public func publish(_ rendezvous: SyncPairingRendezvous) {
        guard let data = try? JSONEncoder().encode(rendezvous) else { return }
        store.set(data, forKey: key(for: rendezvous.deviceID))
        store.synchronize()
    }

    public func withdraw(deviceID: String) {
        store.removeObject(forKey: key(for: deviceID))
        store.synchronize()
    }

    public func all() -> [SyncPairingRendezvous] {
        store.synchronize()
        var out: [SyncPairingRendezvous] = []
        for (k, v) in store.dictionaryRepresentation where k.hasPrefix(Self.keyPrefix) {
            if let data = v as? Data,
               let r = try? JSONDecoder().decode(SyncPairingRendezvous.self, from: data) {
                out.append(r)
            }
        }
        return out
    }
}
