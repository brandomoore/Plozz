import Foundation

public enum WatchStatusIndicator: String, CaseIterable, Identifiable, Codable, Sendable {
    case watched
    case unwatched
    case hidden

    public var id: String { rawValue }

    public var displayName: LocalizedStringResource {
        switch self {
        case .watched:
            return LocalizedStringResource(
                "watchIndicator.watched",
                defaultValue: "Watched",
                comment: "Watch-status badge style option in Settings > Appearance."
            )
        case .unwatched:
            return LocalizedStringResource(
                "watchIndicator.unwatched",
                defaultValue: "Unwatched",
                comment: "Watch-status badge style option in Settings > Appearance."
            )
        case .hidden:
            return "Hidden"
        }
    }

    public var detail: LocalizedStringResource {
        switch self {
        case .watched:
            return LocalizedStringResource(
                "watchIndicator.detail.watched",
                defaultValue: "Check badge on watched items.",
                comment: "One-line explanation shown under the watch-indicator picker."
            )
        case .unwatched:
            return LocalizedStringResource(
                "watchIndicator.detail.unwatched",
                defaultValue: "Corner flag on unwatched items.",
                comment: "One-line explanation shown under the watch-indicator picker."
            )
        case .hidden:
            return "Episode counts and progress are unchanged."
        }
    }

    public static let `default`: WatchStatusIndicator = .unwatched
}
