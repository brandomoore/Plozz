import Foundation

// MARK: - Language matching

public enum LanguageMatch {
    private static let alpha3ToAlpha2: [String: String] = [
        "eng": "en", "spa": "es", "fra": "fr", "fre": "fr", "deu": "de", "ger": "de",
        "ita": "it", "por": "pt", "jpn": "ja", "kor": "ko", "zho": "zh", "chi": "zh",
        "rus": "ru", "ara": "ar", "nld": "nl", "dut": "nl", "swe": "sv", "nor": "no",
        "dan": "da", "fin": "fi", "pol": "pl", "tur": "tr", "ces": "cs", "cze": "cs",
        "ell": "el", "gre": "el", "heb": "he", "hin": "hi", "tha": "th", "ukr": "uk",
        "hun": "hu", "ron": "ro", "rum": "ro", "ind": "id", "vie": "vi", "cat": "ca"
    ]

    private static let alpha2ToAlpha3: [String: String] = {
        var map: [String: String] = [:]
        let preferred: [String: String] = [
            "fr": "fra", "de": "deu", "nl": "nld", "cs": "ces", "el": "ell", "ro": "ron", "zh": "zho"
        ]
        for (three, two) in alpha3ToAlpha2 where map[two] == nil {
            map[two] = three
        }
        for (two, three) in preferred { map[two] = three }
        return map
    }()

    public static func normalized(_ code: String?) -> String? {
        guard let code, !code.isEmpty else { return nil }
        let base = code.lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .first
            .map(String.init) ?? code.lowercased()
        return alpha3ToAlpha2[base] ?? base
    }

    public static func matches(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let a = normalized(lhs), let b = normalized(rhs) else { return false }
        return a == b
    }

    public static func alpha3(_ code: String) -> String {
        let base = code.lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .first
            .map(String.init) ?? code.lowercased()
        if base.count == 3 { return base }
        return alpha2ToAlpha3[base] ?? base
    }

    public static var deviceLanguageCode: String? {
        if #available(tvOS 16, macOS 13, iOS 16, *) {
            if let code = Locale.current.language.languageCode?.identifier {
                return normalized(code)
            }
        }
        return normalized(Locale.current.identifier)
    }
}

// MARK: - Subtitle selection decision (pure, unit-tested)

public struct SubtitleCandidate: Equatable, Sendable {
    public var id: Int
    public var languageCode: String?
    public var isForced: Bool
    public var isDefault: Bool
    public var isHearingImpaired: Bool

    public init(
        id: Int, languageCode: String?, isForced: Bool = false,
        isDefault: Bool = false, isHearingImpaired: Bool = false
    ) {
        self.id = id
        self.languageCode = languageCode
        self.isForced = isForced
        self.isDefault = isDefault
        self.isHearingImpaired = isHearingImpaired
    }
}

public enum SubtitleDecision: Equatable, Sendable {
    case none
    case select(id: Int)
}

public enum SubtitleSelector {
    public static func decide(
        candidates: [SubtitleCandidate],
        mode: SubtitleMode,
        preferredLanguage: String?,
        hearingImpairedPreference: HearingImpairedPreference? = nil
    ) -> SubtitleDecision {
        let candidates = candidates.filter {
            hearingImpairedPreference?.allows(isHearingImpaired: $0.isHearingImpaired) ?? true
        }
        guard !candidates.isEmpty else { return .none }

        func preferred(in pool: [SubtitleCandidate]) -> SubtitleCandidate? {
            pool.first { hearingImpairedPreference?.rank(isHearingImpaired: $0.isHearingImpaired) == 1 }
                ?? pool.first
        }

        func matchingLanguage(_ candidate: SubtitleCandidate) -> Bool {
            LanguageMatch.matches(candidate.languageCode, preferredLanguage)
        }

        switch mode {
        case .off:
            return .none

        case .forcedOnly:
            let hasPreference = LanguageMatch.normalized(preferredLanguage) != nil
            if let track = preferred(in: candidates.filter { $0.isForced && (!hasPreference || matchingLanguage($0)) }) {
                return .select(id: track.id)
            }
            return .none

        case .all:
            let inLanguage = candidates.filter(matchingLanguage)
            if let full = preferred(in: inLanguage.filter { !$0.isForced }) {
                return .select(id: full.id)
            }
            if let forced = preferred(in: inLanguage) {
                return .select(id: forced.id)
            }
            if let preset = preferred(in: candidates.filter {
                $0.isDefault && !$0.isForced && LanguageMatch.normalized($0.languageCode) == nil
            }) {
                return .select(id: preset.id)
            }
            return .none
        }
    }
}

package struct SubtitleStartupSelection: Sendable {
    private let remembered: RememberedSubtitleSelection?
    private let mode: SubtitleMode
    private let language: String?
    private let hearingImpaired: HearingImpairedPreference

    package init(remembered: RememberedSubtitleSelection?, rule: SubtitlePolicy.Rule?, behavior: SubtitleBehavior) {
        self.remembered = remembered
        mode = rule?.mode ?? behavior.subtitleMode
        language = rule?.preferredLanguage ?? behavior.resolvedPreferredLanguage
        hearingImpaired = behavior.hearingImpairedPreference
    }

    package func configure(_ options: inout StreamingPlaybackOptions) {
        options.hearingImpairedPreference = hearingImpaired
        options.subtitleMode = mode
        options.subtitleLanguage = language
        guard let remembered else { return }
        switch remembered {
        case .off: options.subtitlesOff = true
        case .language(let code, _):
            options.subtitleMode = remembered.mode(over: mode)
            options.subtitleLanguage = code
        }
    }

    package func preferredTrack(select: (SubtitleMode, String?) -> MediaTrack?) -> MediaTrack? {
        if let remembered {
            switch remembered {
            case .off: return nil
            case .language(let code, _):
                let effective = remembered.mode(over: mode)
                let track = select(effective, code)
                if effective == .forcedOnly || LanguageMatch.matches(track?.language, code) { return track }
            }
        }
        return select(mode, language)
    }

    package func preferredTrack(in tracks: [MediaTrack]) -> MediaTrack? {
        preferredTrack {
            tracks.defaultSubtitleSelection(mode: $0, preferredLanguage: $1, hearingImpairedPreference: hearingImpaired)
        }
    }
}

// MARK: - Existing-subtitle suitability (drives auto-download)

public extension Array where Element == MediaTrack {
    func hasSuitableSubtitle(
        forLanguage language: String?,
        mode: SubtitleMode = .all,
        hearingImpairedPreference: HearingImpairedPreference = .preferNonSDH
    ) -> Bool {
        guard mode != .off else { return false }
        let subtitles = filter {
            $0.kind == .subtitle
                && (mode != .forcedOnly || $0.isForced)
                && hearingImpairedPreference.allows(isHearingImpaired: $0.isSDHSubtitle)
        }
        guard !subtitles.isEmpty else { return false }
        guard let language, !language.isEmpty else { return true }
        return subtitles.contains { LanguageMatch.matches($0.language, language) }
    }

    func defaultSubtitleSelection(
        mode: SubtitleMode,
        preferredLanguage: String?,
        hearingImpairedPreference: HearingImpairedPreference? = nil
    ) -> MediaTrack? {
        let subtitles = filter { $0.kind == .subtitle }
        guard !subtitles.isEmpty else { return nil }
        let candidates = subtitles.enumerated().map { index, track in
            SubtitleCandidate(id: index, languageCode: track.language,
                              isForced: track.isForced, isDefault: track.isDefault,
                              isHearingImpaired: track.isSDHSubtitle)
        }
        guard case .select(let id) = SubtitleSelector.decide(
            candidates: candidates, mode: mode, preferredLanguage: preferredLanguage,
            hearingImpairedPreference: hearingImpairedPreference
        ) else { return nil }
        return subtitles[id]
    }

    func defaultSubtitleNeedsHybridEngine(
        mode: SubtitleMode,
        preferredLanguage: String?,
        hearingImpairedPreference: HearingImpairedPreference? = nil
    ) -> Bool {
        guard let chosen = defaultSubtitleSelection(
            mode: mode, preferredLanguage: preferredLanguage,
            hearingImpairedPreference: hearingImpairedPreference
        ),
              chosen.isImageBasedSubtitle else { return false }
        let hasTextEquivalent = contains {
            $0.kind == .subtitle && !$0.isImageBasedSubtitle
                && $0.isForced == chosen.isForced
                && $0.isSDHSubtitle == chosen.isSDHSubtitle
                && LanguageMatch.matches($0.language, chosen.language)
        }
        return !hasTextEquivalent
    }
}

// MARK: - Remote subtitle search results

public struct RemoteSubtitle: Equatable, Sendable, Identifiable {
    public struct OpenSubtitlesFile: Equatable, Sendable {
        public let id: Int
        public let matchesRelease: Bool

        public init(id: Int, matchesRelease: Bool) {
            self.id = id
            self.matchesRelease = matchesRelease
        }
    }

    public var openSubtitlesFile: OpenSubtitlesFile?
    public var id: String
    public var name: String
    public var providerName: String?
    public var language: String?
    public var format: String?
    public var communityRating: Double?
    public var matchScore: Double?
    public var downloadCount: Int?
    public var isForced: Bool
    public var isHearingImpaired: Bool
    public var isHashMatch: Bool

    public init(
        id: String,
        name: String,
        providerName: String? = nil,
        language: String? = nil,
        format: String? = nil,
        communityRating: Double? = nil,
        downloadCount: Int? = nil,
        isForced: Bool = false,
        isHearingImpaired: Bool = false,
        isHashMatch: Bool = false,
        matchScore: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.providerName = providerName
        self.language = language
        self.format = format
        self.communityRating = communityRating
        self.matchScore = matchScore
        self.downloadCount = downloadCount
        self.isForced = isForced
        self.isHearingImpaired = isHearingImpaired
        self.isHashMatch = isHashMatch
    }
}

public extension RemoteSubtitle {
    static func nameSuggestsHearingImpaired(_ name: String?) -> Bool {
        guard let name = name?.lowercased(), !name.isEmpty else { return false }
        if name.contains("hearing impaired") || name.contains("hearing-impaired") { return true }
        let hiTokens: Set<String> = ["sdh", "hi", "cc", "hoh"]
        let tokens = name.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return tokens.contains { hiTokens.contains($0) }
    }
}

public extension Array where Element == RemoteSubtitle {
    func applying(_ preference: SubtitleSearchPreference) -> [RemoteSubtitle] {
        guard !isEmpty else { return [] }
        let pool = Self.filtered(self, preference: preference)
        return pool.sorted { Self.rankKey($0, preference) > Self.rankKey($1, preference) }
    }

    func bestMatch(
        forLanguage language: String?,
        mode: SubtitleMode = .all,
        preference: SubtitleSearchPreference = .default,
        requireLanguageMatch: Bool = false
    ) -> RemoteSubtitle? {
        guard !isEmpty else { return nil }
        let languagePool: [RemoteSubtitle]
        if let language, !language.isEmpty {
            let inLanguage = filter { LanguageMatch.matches($0.language, language) }
            if requireLanguageMatch {
                languagePool = inLanguage
            } else {
                languagePool = inLanguage.isEmpty ? self : inLanguage
            }
        } else {
            languagePool = self
        }
        guard !languagePool.isEmpty else { return nil }

        let effective = preference.resolvedForcedOnly(mode: mode)
        let pool = Self.filtered(languagePool, preference: effective)
        return pool.max { Self.rankKey($0, effective) < Self.rankKey($1, effective) }
    }

    // MARK: - Preference application (shared)

    private static func filtered(_ pool: [RemoteSubtitle], preference: SubtitleSearchPreference) -> [RemoteSubtitle] {
        var result = pool
        if preference.hearingImpaired.isExclusive {
            result = result.filter { preference.hearingImpaired.allows(isHearingImpaired: $0.isHearingImpaired) }
        }
        if preference.forced.isExclusive {
            let f = result.filter { preference.forced.allows(isForced: $0.isForced) }
            if !f.isEmpty { result = f }
        }
        return result
    }

    private static func rankKey(_ s: RemoteSubtitle, _ preference: SubtitleSearchPreference) -> (Int, Int, Double, Double, Double) {
        (
            preference.forced.rank(isForced: s.isForced),
            preference.hearingImpaired.rank(isHearingImpaired: s.isHearingImpaired),
            s.matchScore ?? -1,
            s.communityRating ?? -1,
            Double(s.downloadCount ?? -1)
        )
    }
}
