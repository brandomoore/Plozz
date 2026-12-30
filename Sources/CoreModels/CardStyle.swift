import Foundation

public enum CardStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case borderless
    case framed

    public var id: String { rawValue }

    public var displayName: LocalizedStringResource {
        switch self {
        case .framed:
            return LocalizedStringResource(
                "cardStyle.framed",
                defaultValue: "Cards",
                comment: "Artwork card-style option in Settings > Appearance."
            )
        case .borderless:
            return LocalizedStringResource(
                "cardStyle.borderless",
                defaultValue: "Posters",
                comment: "Artwork card-style option in Settings > Appearance."
            )
        }
    }

    public var detail: LocalizedStringResource {
        switch self {
        case .framed:
            return LocalizedStringResource(
                "cardStyle.detail.framed",
                defaultValue: "Framed in a card.",
                comment: "One-line explanation shown under the card-style picker."
            )
        case .borderless:
            return LocalizedStringResource(
                "cardStyle.detail.borderless",
                defaultValue: "Just the artwork.",
                comment: "One-line explanation shown under the card-style picker."
            )
        }
    }

    public static let `default`: CardStyle = .borderless
}
