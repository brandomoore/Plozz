import Foundation

public enum IPTVChannelTag: Hashable, Codable, Sendable {
    case country(String)
    case language(String)
    case hd, fhd, uhd, k4, k8, hdr, raw, backup
    case fps(Int)
    case package(String)

    public var badgeText: String {
        switch self {
        case let .country(code), let .language(code): code
        case .hd: "HD"
        case .fhd: "FHD"
        case .uhd: "UHD"
        case .k4: "4K"
        case .k8: "8K"
        case .hdr: "HDR"
        case .raw: "RAW"
        case .backup: "BK"
        case let .fps(rate): "\(rate)fps"
        case let .package(label): label
        }
    }

    public var isUltraHighDefinition: Bool { self == .uhd || self == .k4 || self == .k8 }

    public static func ultraHighDefinitionBadge(in tags: [IPTVChannelTag]) -> IPTVChannelTag? {
        if tags.contains(.k8) { return .k8 }
        return tags.contains(where: \.isUltraHighDefinition) ? .k4 : nil
    }

    public var country: String? { if case let .country(code) = self { code } else { nil } }
    public var language: String? { if case let .language(code) = self { code } else { nil } }
    public var package: String? { if case let .package(label) = self { label } else { nil } }
}
