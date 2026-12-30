import Foundation

// MARK: - Subtitle search accessibility preferences

public enum HearingImpairedPreference: Int, Codable, CaseIterable, Sendable {
    case preferNonSDH = 0
    case preferSDH = 1
    case onlySDH = 2
    case onlyNonSDH = 3

    public var plexParameterValue: Int { rawValue }

    public var displayName: LocalizedStringResource {
        switch self {
        case .preferNonSDH:
            return LocalizedStringResource(
                "Prefer Non-SDH",
                comment: "Subtitle playback and search preference for subtitles for the deaf or hard of hearing (SDH)."
            )
        case .preferSDH:
            return LocalizedStringResource(
                "Prefer SDH",
                comment: "Subtitle playback and search preference for subtitles for the deaf or hard of hearing (SDH)."
            )
        case .onlySDH:
            return LocalizedStringResource(
                "Only SDH",
                comment: "Subtitle playback and search preference for subtitles for the deaf or hard of hearing (SDH)."
            )
        case .onlyNonSDH:
            return LocalizedStringResource(
                "Only Non-SDH",
                comment: "Subtitle playback and search preference for subtitles for the deaf or hard of hearing (SDH)."
            )
        }
    }

    public var detail: LocalizedStringResource {
        switch self {
        case .preferNonSDH:
            return LocalizedStringResource(
                "Use regular subtitles when available.",
                comment: "Prefer regular subtitles over SDH when automatically selecting or searching; SDH remains a fallback."
            )
        case .preferSDH:
            return LocalizedStringResource(
                "Use SDH when available; otherwise use regular subtitles.",
                comment: "SDH playback and search preference. SDH includes speaker identification and sound descriptions."
            )
        case .onlySDH:
            return LocalizedStringResource(
                "Use only SDH. Leave subtitles off if unavailable.",
                comment: "Strict automatic SDH selection; the viewer can still manually select any available track."
            )
        case .onlyNonSDH:
            return LocalizedStringResource(
                "Use only regular subtitles. Leave subtitles off if unavailable.",
                comment: "Strict automatic non-SDH selection; the viewer can still manually select any available track."
            )
        }
    }

    public var isExclusive: Bool { self == .onlySDH || self == .onlyNonSDH }

    public func allows(isHearingImpaired: Bool) -> Bool {
        switch self {
        case .onlySDH: return isHearingImpaired
        case .onlyNonSDH: return !isHearingImpaired
        case .preferSDH, .preferNonSDH: return true
        }
    }

    public func rank(isHearingImpaired: Bool) -> Int {
        switch self {
        case .preferSDH, .onlySDH: return isHearingImpaired ? 1 : 0
        case .preferNonSDH, .onlyNonSDH: return isHearingImpaired ? 0 : 1
        }
    }
}

public enum ForcedSubtitlePreference: Int, Codable, CaseIterable, Sendable {
    case preferNonForced = 0
    case preferForced = 1
    case onlyForced = 2
    case onlyNonForced = 3

    public var plexParameterValue: Int { rawValue }

    public var displayName: LocalizedStringResource {
        switch self {
        case .preferNonForced:
            return LocalizedStringResource(
                "Prefer Non-Forced",
                comment: "Subtitle search preference option for forced (foreign-passage-only) subtitles."
            )
        case .preferForced:
            return LocalizedStringResource(
                "Prefer Forced",
                comment: "Subtitle search preference option for forced (foreign-passage-only) subtitles."
            )
        case .onlyForced:
            return LocalizedStringResource(
                "Only Forced",
                comment: "Subtitle search preference option for forced (foreign-passage-only) subtitles."
            )
        case .onlyNonForced:
            return LocalizedStringResource(
                "Only Non-Forced",
                comment: "Subtitle search preference option for forced (foreign-passage-only) subtitles."
            )
        }
    }

    public var detail: LocalizedStringResource {
        switch self {
        case .preferNonForced:
            return LocalizedStringResource(
                "Show forced (foreign-passage-only) subtitles lower in the list.",
                comment: "Explanation shown under the Prefer Non-Forced subtitle search option."
            )
        case .preferForced:
            return LocalizedStringResource(
                "Show forced (foreign-passage-only) subtitles at the top of the list.",
                comment: "Explanation shown under the Prefer Forced subtitle search option."
            )
        case .onlyForced:
            return LocalizedStringResource(
                "Only show forced subtitles for foreign-language passages.",
                comment: "Explanation that only forced (foreign-language-passage) subtitles are shown; used for both the subtitle display mode and the subtitle search preference."
            )
        case .onlyNonForced:
            return LocalizedStringResource(
                "Never show forced subtitles.",
                comment: "Explanation shown under the Only Non-Forced subtitle search option."
            )
        }
    }

    public var isExclusive: Bool { self == .onlyForced || self == .onlyNonForced }

    public func allows(isForced: Bool) -> Bool {
        switch self {
        case .onlyForced: return isForced
        case .onlyNonForced: return !isForced
        case .preferForced, .preferNonForced: return true
        }
    }

    public func rank(isForced: Bool) -> Int {
        switch self {
        case .preferForced, .onlyForced: return isForced ? 1 : 0
        case .preferNonForced, .onlyNonForced: return isForced ? 0 : 1
        }
    }
}

public struct SubtitleSearchPreference: Codable, Equatable, Sendable {
    public var hearingImpaired: HearingImpairedPreference
    public var forced: ForcedSubtitlePreference

    public init(
        hearingImpaired: HearingImpairedPreference = .preferNonSDH,
        forced: ForcedSubtitlePreference = .preferNonForced
    ) {
        self.hearingImpaired = hearingImpaired
        self.forced = forced
    }

    public static let `default` = SubtitleSearchPreference()

    public func resolvedForcedOnly(mode: SubtitleMode) -> SubtitleSearchPreference {
        guard mode == .forcedOnly else { return self }
        return SubtitleSearchPreference(hearingImpaired: hearingImpaired, forced: .onlyForced)
    }
}
