import Foundation

public struct SpoilerSettings: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        case blur
        case placeholder

        public var displayName: LocalizedStringResource {
            switch self {
            case .blur:
                return LocalizedStringResource(
                    "spoilerMode.blur",
                    defaultValue: "Blur Thumbnail",
                    comment: "Spoiler-protection style option in Settings."
                )
            case .placeholder:
                return LocalizedStringResource(
                    "spoilerMode.placeholder",
                    defaultValue: "Placeholder Art",
                    comment: "Spoiler-protection style option in Settings."
                )
            }
        }
    }

    public var isEnabled: Bool
    public var mode: Mode
    public var hideRatingsUntilWatched: Bool

    public init(
        isEnabled: Bool = false,
        mode: Mode = .blur,
        hideRatingsUntilWatched: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.mode = mode
        self.hideRatingsUntilWatched = hideRatingsUntilWatched
    }

    public static let `default` = SpoilerSettings()
}

// MARK: - Codable (tolerant of older persisted payloads)

public extension SpoilerSettings {
    private enum CodingKeys: String, CodingKey {
        case isEnabled, mode, hideRatingsUntilWatched
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = SpoilerSettings.default
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? defaults.isEnabled
        self.mode = try container.decodeIfPresent(Mode.self, forKey: .mode) ?? defaults.mode
        self.hideRatingsUntilWatched = try container.decodeIfPresent(Bool.self, forKey: .hideRatingsUntilWatched) ?? defaults.hideRatingsUntilWatched
    }
}

// MARK: - Decision logic (pure, unit-tested)

public extension SpoilerSettings {
    private static func isInProgress(_ item: MediaItem) -> Bool {
        guard !item.isPlayed, item.hasVisiblePlaybackProgress else { return false }
        if let percentage = item.playedPercentage, percentage > 0.01 { return true }
        if let resume = item.resumePosition, resume > 0 { return true }
        return false
    }

    private static func isSpoilerCandidate(_ item: MediaItem) -> Bool {
        item.kind == .episode && !item.isPlayed
    }

    func shouldHideThumbnail(for item: MediaItem) -> Bool {
        guard isEnabled else { return false }
        guard Self.isSpoilerCandidate(item) else { return false }
        return !Self.isInProgress(item)
    }

    func shouldHideText(for item: MediaItem) -> Bool {
        guard isEnabled else { return false }
        return Self.isSpoilerCandidate(item)
    }

    func maskedTitle(for item: MediaItem) -> LocalizedStringResource {
        if let number = item.episodeNumber {
            return LocalizedStringResource(
                "Episode \(number)",
                comment: "Placeholder title shown instead of the real title for a spoiler-protected (unwatched) episode, giving only its episode number."
            )
        }
        return LocalizedStringResource(
            "Episode",
            comment: "Placeholder title shown instead of the real title for a spoiler-protected (unwatched) episode whose episode number isn't known."
        )
    }

    func shouldHideRatings(for item: MediaItem) -> Bool {
        guard hideRatingsUntilWatched else { return false }
        switch item.kind {
        case .movie, .episode, .series, .season, .video:
            return !item.isPlayed
        default:
            return false
        }
    }
}
