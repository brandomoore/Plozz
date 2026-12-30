import Foundation

// MARK: - Household device presence registry

public struct HouseholdDeviceEntry: Codable, Hashable, Sendable {
    public var deviceID: String
    public var deviceName: String
    public var lastSeenEpoch: Int

    public init(deviceID: String, deviceName: String, lastSeenEpoch: Int) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.lastSeenEpoch = lastSeenEpoch
    }
}

public final class HouseholdDevicesStore: @unchecked Sendable {
    public static let keyPrefix = "com.plozz.syncSetup.device."
    public static let freshnessSeconds = 45 * 24 * 60 * 60

    private let store: NSUbiquitousKeyValueStore
    public init(store: NSUbiquitousKeyValueStore = .default) {
        self.store = store
        self.store.synchronize()
    }

    private func key(for deviceID: String) -> String { Self.keyPrefix + deviceID }

    public func heartbeat(deviceID: String, deviceName: String, now: Date = Date()) {
        let entry = HouseholdDeviceEntry(
            deviceID: deviceID, deviceName: deviceName,
            lastSeenEpoch: Int(now.timeIntervalSince1970))
        guard let data = try? JSONEncoder().encode(entry) else { return }
        store.set(data, forKey: key(for: deviceID))
        store.synchronize()
    }

    public func all() -> [HouseholdDeviceEntry] {
        store.synchronize()
        var out: [HouseholdDeviceEntry] = []
        for (k, v) in store.dictionaryRepresentation where k.hasPrefix(Self.keyPrefix) {
            if let data = v as? Data,
               let entry = try? JSONDecoder().decode(HouseholdDeviceEntry.self, from: data) {
                out.append(entry)
            }
        }
        return out
    }

    public func otherDevices(excluding selfID: String, now: Date = Date()) -> [HouseholdDeviceEntry] {
        let cutoff = Int(now.timeIntervalSince1970) - Self.freshnessSeconds
        return all().filter { $0.deviceID != selfID && $0.lastSeenEpoch >= cutoff }
    }

    public func remove(deviceID: String) {
        store.removeObject(forKey: key(for: deviceID))
        store.synchronize()
    }

    public func removeAll() {
        for k in store.dictionaryRepresentation.keys where k.hasPrefix(Self.keyPrefix) {
            store.removeObject(forKey: k)
        }
        store.synchronize()
    }
}
