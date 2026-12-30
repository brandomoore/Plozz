import Foundation

/// Memory alone cannot distinguish the A10X and A12 Apple TVs. Both have 3 GB, but only the A12
/// handles these full-screen compositing passes in time.
public enum HardwarePerformanceTier: String, Sendable, Equatable, CaseIterable {
    case standard
    case legacy            // AppleTV5,3 (A8), AppleTV6,2 (A10X)

    public static let legacyModels: Set<String> = ["AppleTV5,3", "AppleTV6,2"]

    public static let launchOverride: HardwarePerformanceTier? = parseOverride(
        arguments: ProcessInfo.processInfo.arguments,
        environment: ProcessInfo.processInfo.environment
    )

    public static func resolve(
        modelIdentifier: String = DiagnosticsReport.machineIdentifier,
        override: HardwarePerformanceTier? = HardwarePerformanceTier.launchOverride
    ) -> HardwarePerformanceTier {
        override ?? (legacyModels.contains(modelIdentifier) ? .legacy : .standard)
    }

    public var isLegacy: Bool { self == .legacy }

    static func parseOverride(
        arguments: [String],
        environment: [String: String]
    ) -> HardwarePerformanceTier? {
        for (index, argument) in arguments.enumerated() {
            if argument == "-PlozzHardwareTier", index + 1 < arguments.count {
                if let parsed = parseTier(arguments[index + 1]) { return parsed }
            } else if argument.hasPrefix("-PlozzHardwareTier=") {
                let value = String(argument.dropFirst("-PlozzHardwareTier=".count))
                if let parsed = parseTier(value) { return parsed }
            }
        }
        return environment["PLOZZ_HARDWARE_TIER"].flatMap(parseTier)
    }

    private static func parseTier(_ raw: String) -> HardwarePerformanceTier? {
        HardwarePerformanceTier(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}
