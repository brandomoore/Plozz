import Foundation

// MARK: - Content category (CoreModels-local)

public enum SubtitleContentCategory: String, Codable, CaseIterable, Sendable, Hashable {
    case anime
    case movie
    case tvShow
    case other

    public var displayName: LocalizedStringResource {
        switch self {
        case .anime:
            return LocalizedStringResource(
                "subtitlePolicy.category.anime",
                defaultValue: "Anime",
                comment: "Content-type label for the per-type subtitle rules in Settings."
            )
        case .movie:
            return LocalizedStringResource(
                "subtitlePolicy.category.movies",
                defaultValue: "Movies",
                comment: "Content-type label for the per-type subtitle rules in Settings."
            )
        case .tvShow:
            return LocalizedStringResource(
                "subtitlePolicy.category.tvShows",
                defaultValue: "TV Shows",
                comment: "Content-type label for the per-type subtitle rules in Settings."
            )
        case .other:
            return LocalizedStringResource(
                "subtitlePolicy.category.other",
                defaultValue: "Other",
                comment: "Content-type label covering music/mixed content in the per-type subtitle rules."
            )
        }
    }

    public var separateSettingTitle: LocalizedStringResource {
        guard self == .other else { return displayName }
        return LocalizedStringResource(
            "contentCategory.separateSetting.other",
            defaultValue: "Everything else",
            comment: "Settings row for content that isn't a movie, TV show or anime, shown when subtitles or audio are set separately for each."
        )
    }

    public var separateSettingHint: LocalizedStringResource? {
        guard self == .other else { return nil }
        return LocalizedStringResource(
            "contentCategory.separateSetting.other.hint",
            defaultValue: "Home videos, music videos and the rest",
            comment: "Explains the Everything else row in per-type subtitle and audio settings."
        )
    }
}

// MARK: - Policy

public struct SubtitlePolicy: Codable, Equatable, Sendable {

    public struct Rule: Codable, Equatable, Sendable {
        public var mode: SubtitleMode
        public var preferredLanguages: [String]
        public var autoDownloadIfMissing: Bool
        public var secondaryLanguage: String?

        public init(
            mode: SubtitleMode = .all,
            preferredLanguages: [String] = [],
            autoDownloadIfMissing: Bool = false,
            secondaryLanguage: String? = nil
        ) {
            self.mode = mode
            self.preferredLanguages = preferredLanguages
            self.autoDownloadIfMissing = autoDownloadIfMissing
            self.secondaryLanguage = secondaryLanguage
        }

        public var preferredLanguage: String? { preferredLanguages.first }

        public func decision(
            candidates: [SubtitleCandidate],
            hearingImpairedPreference: HearingImpairedPreference? = nil
        ) -> SubtitleDecision {
            SubtitleSelector.decide(
                candidates: candidates,
                mode: mode,
                preferredLanguage: preferredLanguage,
                hearingImpairedPreference: hearingImpairedPreference
            )
        }
    }

    public var basePolicy: Rule
    public var overrides: [SubtitleContentCategory: Rule]

    public init(basePolicy: Rule = Rule(), overrides: [SubtitleContentCategory: Rule] = [:]) {
        self.basePolicy = basePolicy
        self.overrides = overrides
    }

    public func effectiveRule(for category: SubtitleContentCategory) -> Rule {
        overrides[category] ?? basePolicy
    }

    // MARK: Seeds

    public static func inheriting(from behavior: SubtitleBehavior) -> SubtitlePolicy {
        let languages = behavior.resolvedPreferredLanguage.map { [$0] } ?? []
        return SubtitlePolicy(
            basePolicy: Rule(
                mode: behavior.subtitleMode,
                preferredLanguages: languages,
                autoDownloadIfMissing: behavior.autoDownloadSubtitles
            )
        )
    }

    /// Category settings edit mode, not language. The stored language is a snapshot, so use the
    /// current profile preference.
    public static func resolved(
        behavior: SubtitleBehavior,
        overrides: [SubtitleContentCategory: Rule]
    ) -> SubtitlePolicy {
        var policy = inheriting(from: behavior)
        let baseLanguages = policy.basePolicy.preferredLanguages
        policy.overrides = overrides.mapValues { rule in
            var refreshed = rule
            refreshed.preferredLanguages = baseLanguages
            return refreshed
        }
        return policy
    }

    public static func smartDefaultOverrides(base: Rule) -> [SubtitleContentCategory: Rule] {
        let languages = base.preferredLanguages.isEmpty ? ["en"] : base.preferredLanguages
        return [
            .anime: Rule(mode: .all, preferredLanguages: languages, autoDownloadIfMissing: true),
            .movie: Rule(mode: .forcedOnly, preferredLanguages: languages, autoDownloadIfMissing: false),
            .tvShow: Rule(mode: .all, preferredLanguages: languages, autoDownloadIfMissing: false)
        ]
    }
}
