import Foundation

public struct SubtitleBehavior: Codable, Equatable, Sendable {
    public var subtitleMode: SubtitleMode
    public var preferredSubtitleLanguage: String?
    public var autoDownloadSubtitles: Bool
    public var useOpenSubtitles: Bool
    public var hearingImpairedPreference: HearingImpairedPreference
    public var forcedSearchPreference: ForcedSubtitlePreference

    public init(
        subtitleMode: SubtitleMode = .all,
        preferredSubtitleLanguage: String? = nil,
        autoDownloadSubtitles: Bool = false,
        useOpenSubtitles: Bool = false,
        hearingImpairedPreference: HearingImpairedPreference = .preferNonSDH,
        forcedSearchPreference: ForcedSubtitlePreference = .preferNonForced
    ) {
        self.subtitleMode = subtitleMode
        self.preferredSubtitleLanguage = preferredSubtitleLanguage
        self.autoDownloadSubtitles = autoDownloadSubtitles
        self.useOpenSubtitles = useOpenSubtitles
        self.hearingImpairedPreference = hearingImpairedPreference
        self.forcedSearchPreference = forcedSearchPreference
    }

    public var searchPreference: SubtitleSearchPreference {
        SubtitleSearchPreference(hearingImpaired: hearingImpairedPreference, forced: forcedSearchPreference)
    }

    public var resolvedPreferredLanguage: String? {
        if let preferredSubtitleLanguage, !preferredSubtitleLanguage.isEmpty {
            return preferredSubtitleLanguage
        }
        return LanguageMatch.deviceLanguageCode
    }

    public static let `default` = SubtitleBehavior()
}

// MARK: - Migration from the retired CaptionSettings

public extension SubtitleBehavior {
    init(from legacy: LegacyCaptionSettings) {
        self.init(
            subtitleMode: legacy.subtitleMode,
            preferredSubtitleLanguage: legacy.preferredSubtitleLanguage,
            autoDownloadSubtitles: legacy.autoDownloadSubtitles
        )
    }
}

// MARK: - Tolerant decoding (forward-compatible)

extension SubtitleBehavior {
    private enum CodingKeys: String, CodingKey {
        case subtitleMode, preferredSubtitleLanguage, autoDownloadSubtitles, useOpenSubtitles
        case hearingImpairedPreference, forcedSearchPreference
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SubtitleBehavior.default
        self.init(
            subtitleMode: try c.decodeIfPresent(SubtitleMode.self, forKey: .subtitleMode) ?? d.subtitleMode,
            preferredSubtitleLanguage: try c.decodeIfPresent(String.self, forKey: .preferredSubtitleLanguage),
            autoDownloadSubtitles: try c.decodeIfPresent(Bool.self, forKey: .autoDownloadSubtitles) ?? d.autoDownloadSubtitles,
            useOpenSubtitles: try c.decodeIfPresent(Bool.self, forKey: .useOpenSubtitles) ?? d.useOpenSubtitles,
            hearingImpairedPreference: try c.decodeIfPresent(HearingImpairedPreference.self, forKey: .hearingImpairedPreference) ?? d.hearingImpairedPreference,
            forcedSearchPreference: try c.decodeIfPresent(ForcedSubtitlePreference.self, forKey: .forcedSearchPreference) ?? d.forcedSearchPreference
        )
    }
}
