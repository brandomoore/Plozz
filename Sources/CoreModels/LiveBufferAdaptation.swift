import CryptoKit
import Foundation

public struct LiveBufferAdaptation: Codable, Equatable, Sendable {
    public static let steps: [TimeInterval?] = [nil, 4, 8, 15, 30]
    public static let growthDebounceSeconds: TimeInterval = 60
    public static let stableSecondsPerDecay: TimeInterval = 600
    public static let minimumStallSeconds: TimeInterval = 1.5

    public private(set) var stepIndex = 0
    public private(set) var lastGrowthAt: Date?
    public private(set) var stableSeconds: TimeInterval = 0

    public init() {}

    public var targetSeconds: TimeInterval? { Self.steps[stepIndex] }

    public mutating func recordStall(at date: Date) {
        stableSeconds = 0
        if let lastGrowthAt, date.timeIntervalSince(lastGrowthAt) < Self.growthDebounceSeconds,
           date >= lastGrowthAt { return }
        guard stepIndex < Self.steps.count - 1 else { return }
        stepIndex += 1
        lastGrowthAt = date
    }

    public mutating func recordStablePlayback(seconds: TimeInterval) {
        guard seconds.isFinite, seconds > 0, stepIndex > 0 else { return }
        stableSeconds += seconds
        while stableSeconds >= Self.stableSecondsPerDecay, stepIndex > 0 {
            stableSeconds -= Self.stableSecondsPerDecay
            stepIndex -= 1
        }
        if stepIndex == 0 { stableSeconds = 0 }
    }
}

public struct LiveBufferAdaptationStore {
    public static let storageKey = "com.plozz.liveBufferAdaptation"
    public static let capacity = 64
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public static func key(namespace: String?, sourceID: String) -> String {
        let digest = SHA256.hash(data: Data("plozz.liveBuffer.v1|\(namespace ?? "")|\(sourceID)".utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    public func targetSeconds(namespace: String?, sourceID: String) -> TimeInterval? {
        entries()[Self.key(namespace: namespace, sourceID: sourceID)]?.adaptation.targetSeconds
    }

    public func recordStall(namespace: String?, sourceID: String, at date: Date = Date()) {
        update(namespace: namespace, sourceID: sourceID, at: date) { $0.recordStall(at: date) }
    }

    public func recordStablePlayback(namespace: String?, sourceID: String, seconds: TimeInterval, at date: Date = Date()) {
        update(namespace: namespace, sourceID: sourceID, at: date) { $0.recordStablePlayback(seconds: seconds) }
    }

    private struct Entry: Codable {
        var adaptation: LiveBufferAdaptation
        var updatedAt: Date
    }

    private func entries() -> [String: Entry] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return decoded
    }

    private func update(
        namespace: String?, sourceID: String, at date: Date, _ change: (inout LiveBufferAdaptation) -> Void
    ) {
        var all = entries()
        let key = Self.key(namespace: namespace, sourceID: sourceID)
        var entry = all[key] ?? Entry(adaptation: LiveBufferAdaptation(), updatedAt: date)
        change(&entry.adaptation)
        entry.updatedAt = date
        if entry.adaptation.stepIndex == 0, entry.adaptation.stableSeconds == 0 {
            guard all.removeValue(forKey: key) != nil else { return }
        } else {
            all[key] = entry
        }
        if all.count > Self.capacity {
            let stale = all.sorted { $0.value.updatedAt < $1.value.updatedAt }.prefix(all.count - Self.capacity)
            for (staleKey, _) in stale { all[staleKey] = nil }
        }
        guard let data = try? JSONEncoder().encode(all) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

public struct LiveBufferAdaptationScope {
    public let namespace: String?
    public let sourceID: String
    private let store: LiveBufferAdaptationStore

    public init(namespace: String?, sourceID: String, store: LiveBufferAdaptationStore = .init()) {
        self.namespace = namespace
        self.sourceID = sourceID
        self.store = store
    }

    public func targetSeconds() -> TimeInterval? {
        store.targetSeconds(namespace: namespace, sourceID: sourceID)
    }

    public func recordStall() {
        store.recordStall(namespace: namespace, sourceID: sourceID)
    }

    public func recordStablePlayback(seconds: TimeInterval) {
        store.recordStablePlayback(namespace: namespace, sourceID: sourceID, seconds: seconds)
    }
}
