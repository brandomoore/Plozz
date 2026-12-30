import Foundation

public enum CardFocusStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case highlight
    case outlined

    public var id: String { rawValue }

    public var drawsFocusOutline: Bool { self == .outlined }
    public var usesSystemEffect: Bool { self == .system }

    public var displayName: LocalizedStringResource {
        switch self {
        case .system:
            return LocalizedStringResource(
                "cardFocusStyle.system",
                defaultValue: "System",
                comment: "Card focus-style option using the native tvOS focus effect, rather than Plozz's custom effects."
            )
        case .outlined:
            return LocalizedStringResource(
                "cardFocusStyle.outlined",
                defaultValue: "Outline",
                comment: "Card focus-style option in Settings > Appearance: the focused card is framed by a glass outline."
            )
        case .highlight:
            return LocalizedStringResource(
                "cardFocusStyle.highlight",
                defaultValue: "Highlight",
                comment: "Card focus-style option in Settings > Appearance: the focused card grows and catches the light instead of being outlined."
            )
        }
    }

    public var detail: LocalizedStringResource {
        switch self {
        case .system:
            return LocalizedStringResource(
                "cardFocusStyle.detail.system",
                defaultValue: "Native Apple TV focus.",
                comment: "One-line explanation shown under the System card focus-style option. No claim of improved performance."
            )
        case .outlined:
            return LocalizedStringResource(
                "cardFocusStyle.detail.outlined",
                defaultValue: "Outlined in glass.",
                comment: "One-line explanation shown under the card focus-style picker."
            )
        case .highlight:
            return LocalizedStringResource(
                "cardFocusStyle.detail.highlight",
                defaultValue: "Grows and catches the light.",
                comment: "One-line explanation shown under the card focus-style picker."
            )
        }
    }

    public static let `default`: CardFocusStyle = .system
}
