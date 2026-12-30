import Foundation

public enum UIDensity: String, CaseIterable, Identifiable, Codable, Sendable {
    case micro
    case extraCompact
    case compact
    case standard
    case spacious
    case extraLarge

    public var id: String { rawValue }

    public var displayName: LocalizedStringResource {
        switch self {
        case .micro:
            return LocalizedStringResource(
                "uiDensity.micro",
                defaultValue: "Micro",
                comment: "UI density (size) option in Settings > Appearance."
            )
        case .extraCompact:
            return LocalizedStringResource(
                "uiDensity.extraCompact",
                defaultValue: "Tiny",
                comment: "UI density (size) option in Settings > Appearance."
            )
        case .compact:
            return LocalizedStringResource(
                "uiDensity.compact",
                defaultValue: "Small",
                comment: "UI density (size) option in Settings > Appearance."
            )
        case .standard:
            return LocalizedStringResource(
                "uiDensity.standard",
                defaultValue: "Default",
                comment: "UI density (size) option in Settings > Appearance."
            )
        case .spacious:
            return LocalizedStringResource(
                "uiDensity.spacious",
                defaultValue: "Large",
                comment: "UI density (size) option in Settings > Appearance."
            )
        case .extraLarge:
            return LocalizedStringResource(
                "uiDensity.extraLarge",
                defaultValue: "Huge",
                comment: "UI density (size) option in Settings > Appearance."
            )
        }
    }

    public var detail: LocalizedStringResource {
        switch self {
        case .micro:
            return LocalizedStringResource(
                "uiDensity.detail.micro",
                defaultValue: "Most cards, smallest",
                comment: "One-line explanation shown under each UI density option."
            )
        case .extraCompact:
            return LocalizedStringResource(
                "uiDensity.detail.extraCompact",
                defaultValue: "More cards, smaller",
                comment: "One-line explanation shown under each UI density option."
            )
        case .compact:
            return LocalizedStringResource(
                "uiDensity.detail.compact",
                defaultValue: "Slightly smaller",
                comment: "One-line explanation shown under each UI density option."
            )
        case .standard:
            return LocalizedStringResource(
                "uiDensity.detail.standard",
                defaultValue: "Default size",
                comment: "One-line explanation shown under each UI density option."
            )
        case .spacious:
            return LocalizedStringResource(
                "uiDensity.detail.spacious",
                defaultValue: "Fewer cards, bigger",
                comment: "One-line explanation shown under each UI density option."
            )
        case .extraLarge:
            return LocalizedStringResource(
                "uiDensity.detail.extraLarge",
                defaultValue: "Fewest cards, biggest",
                comment: "One-line explanation shown under each UI density option."
            )
        }
    }

    public var symbolName: String {
        switch self {
        case .micro: return "square.grid.4x3.fill"
        case .extraCompact: return "square.grid.3x3.fill"
        case .compact: return "square.grid.3x2.fill"
        case .standard: return "square.grid.2x2.fill"
        case .spacious: return "rectangle.grid.1x2.fill"
        case .extraLarge: return "square.fill"
        }
    }

    public var scale: Double {
        switch self {
        case .micro: return 0.6
        case .extraCompact: return 0.72
        case .compact: return 0.85
        case .standard: return 1.0
        case .spacious: return 1.18
        case .extraLarge: return 1.4
        }
    }

    public var posterGridColumns: Int {
        switch self {
        case .micro: return 10
        case .extraCompact: return 9
        case .compact: return 8
        case .standard: return 7
        case .spacious: return 6
        case .extraLarge: return 5
        }
    }

    public static let `default`: UIDensity = .standard
}
