import Foundation

// MARK: - Colour

public struct SubtitleColor: Codable, Equatable, Sendable, Hashable {
    public var red, green, blue, alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    public static let white = SubtitleColor(red: 1, green: 1, blue: 1)
    public static let black = SubtitleColor(red: 0, green: 0, blue: 0)
    public static let yellow = SubtitleColor(red: 1, green: 0.85, blue: 0)
    public static let lightGray = SubtitleColor(red: 0.78, green: 0.78, blue: 0.78)
    public static let cyan = SubtitleColor(red: 0.25, green: 0.85, blue: 1)
    public static let pink = SubtitleColor(red: 1, green: 0.55, blue: 0.75)
    public static let orange = SubtitleColor(red: 1, green: 0.6, blue: 0.15)
    public static let green = SubtitleColor(red: 0, green: 1, blue: 0)
    public static let clear = SubtitleColor(red: 0, green: 0, blue: 0, alpha: 0)

    public static let presets: [(name: String, color: SubtitleColor)] = [
        ("White", .white),
        ("Yellow", .yellow),
        ("Light Gray", .lightGray),
        ("Cyan", .cyan),
        ("Pink", .pink),
        ("Orange", .orange),
        ("Green", .green),
        ("Black", .black)
    ]

    public var argbArray: [Double] { [alpha, red, green, blue] }
}

// MARK: - Edge style

public enum SubtitleEdgeStyle: String, Codable, CaseIterable, Sendable {
    case none, dropShadow, raised, depressed, uniform

    public var displayName: LocalizedStringResource {
        switch self {
        case .none:
            return LocalizedStringResource(
                "subtitleEdgeStyle.none",
                defaultValue: "None",
                comment: "Subtitle text edge/outline style option in Settings > Playback."
            )
        case .dropShadow:
            return LocalizedStringResource(
                "subtitleEdgeStyle.dropShadow",
                defaultValue: "Shadow",
                comment: "Subtitle text edge/outline style option in Settings > Playback."
            )
        case .raised:
            return LocalizedStringResource(
                "subtitleEdgeStyle.raised",
                defaultValue: "Raised",
                comment: "Subtitle text edge/outline style option in Settings > Playback."
            )
        case .depressed:
            return LocalizedStringResource(
                "subtitleEdgeStyle.depressed",
                defaultValue: "Depressed",
                comment: "Subtitle text edge/outline style option in Settings > Playback."
            )
        case .uniform:
            return LocalizedStringResource(
                "subtitleEdgeStyle.uniform",
                defaultValue: "Outline",
                comment: "Subtitle text edge/outline style option in Settings > Playback."
            )
        }
    }
}

// MARK: - Subtitle mode

public enum SubtitleMode: String, Codable, CaseIterable, Sendable {
    case off
    case all
    case forcedOnly

    public var displayName: LocalizedStringResource {
        switch self {
        case .off:
            return LocalizedStringResource(
                "subtitleMode.off",
                defaultValue: "Off",
                comment: "Subtitle on/off/auto mode option in Settings > Playback."
            )
        case .all:
            return LocalizedStringResource(
                "subtitleMode.all",
                defaultValue: "On",
                comment: "Subtitle on/off/auto mode option in Settings > Playback."
            )
        case .forcedOnly:
            return LocalizedStringResource(
                "subtitleMode.forcedOnly",
                defaultValue: "Forced Only",
                comment: "Subtitle on/off/auto mode option in Settings > Playback."
            )
        }
    }

    public var detail: LocalizedStringResource {
        switch self {
        case .off:
            return LocalizedStringResource(
                "Don't turn subtitles on automatically.",
                comment: "Explanation shown beneath the subtitle mode option in Settings > Playback."
            )
        case .all:
            return LocalizedStringResource(
                "Show full subtitles in your preferred language.",
                comment: "Explanation shown beneath the subtitle mode option in Settings > Playback."
            )
        case .forcedOnly:
            return LocalizedStringResource(
                "Only show forced subtitles for foreign-language passages.",
                comment: "Explanation that only forced (foreign-language-passage) subtitles are shown; used for both the subtitle display mode and the subtitle search preference."
            )
        }
    }
}
