import Foundation

public enum WatchIndicatorColor: String, CaseIterable, Identifiable, Codable, Sendable {
    case white, blue, green, yellow, orange, red, pink, purple

    public var id: String { rawValue }

    public var displayName: LocalizedStringResource {
        switch self {
        case .white: "White"
        case .blue: "Blue"
        case .green: "Green"
        case .yellow: "Yellow"
        case .orange: "Orange"
        case .red: LocalizedStringResource(
            "Red",
            comment: "Color name for the watched-indicator color option in Settings > Appearance > Cards. Refers to the plain red color."
        )
        case .pink: "Pink"
        case .purple: "Purple"
        }
    }

    public static let `default`: WatchIndicatorColor = .white
}
