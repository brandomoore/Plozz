import Foundation

public struct DiagnosticsSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool

    public var homePerformanceOverlayEnabled: Bool

    public init(
        isEnabled: Bool = false,
        homePerformanceOverlayEnabled: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.homePerformanceOverlayEnabled = homePerformanceOverlayEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, homePerformanceOverlayEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        homePerformanceOverlayEnabled = try container.decodeIfPresent(
            Bool.self,
            forKey: .homePerformanceOverlayEnabled
        ) ?? false
    }

    public static let `default` = DiagnosticsSettings()
}
