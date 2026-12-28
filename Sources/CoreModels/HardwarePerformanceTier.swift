import Foundation

/// Performance tier for Apple TV hardware, separate from accessibility / user
/// Reduce Transparency preferences (`plozzReduceTransparency` never reads this).
///
/// Legacy Apple TV models (`AppleTV5,3` / A8 and `AppleTV6,2` / A10X) replace
/// expensive full-screen offscreen compositing passes with flat equivalents.
/// Memory is not the proxy: the A12 model shares the A10X's 3 GB and composites
/// these passes in time.
public enum HardwarePerformanceTier: String, Sendable, Equatable, CaseIterable {
    case standard
    case legacy            // AppleTV5,3 (A8), AppleTV6,2 (A10X)

    public static let legacyModels: Set<String> = ["AppleTV5,3", "AppleTV6,2"]

    /// `-PlozzHardwareTier legacy|standard` launch argument or
    /// `PLOZZ_HARDWARE_TIER` env; nil otherwise. Read once, cached.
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
