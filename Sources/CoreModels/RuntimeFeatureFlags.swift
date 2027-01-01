import Foundation

public enum RuntimeFeatureFlag: String, CaseIterable, Codable, Hashable, Sendable {
    case universalWatchlist
    case wetrakr
    case offlineMode
    case schedulesDirect
}

public struct RuntimeFeatureFlags: Codable, Hashable, Sendable {
    private var enabled: Set<RuntimeFeatureFlag>

    public init(enabled: Set<RuntimeFeatureFlag> = []) {
        self.enabled = enabled
    }

    public func isEnabled(_ flag: RuntimeFeatureFlag) -> Bool {
        enabled.contains(flag)
    }

    public mutating func set(_ flag: RuntimeFeatureFlag, enabled: Bool) {
        if enabled {
            self.enabled.insert(flag)
        } else {
            self.enabled.remove(flag)
        }
    }

    public static let productionDefault = RuntimeFeatureFlags(
        enabled: [.universalWatchlist, .wetrakr, .offlineMode]
    )

    #if DEBUG
    public static let buildDefault = RuntimeFeatureFlags(
        enabled: productionDefault.enabled.union([.schedulesDirect])
    )
    #else
    public static let buildDefault = productionDefault
    #endif
}
