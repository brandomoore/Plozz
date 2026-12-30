import Foundation

public enum RatingSource: String, Codable, Sendable, Hashable, CaseIterable {
    case imdb
    case rottenTomatoes
    case rottenTomatoesAudience
    case metacritic
    case letterboxd
    case anilist
    case tmdb
    case community
    case critic
    case provider

    public var displayName: String {  // l10n:content — brand/format names, never translated
        switch self {
        case .imdb: return "IMDb"
        case .rottenTomatoes: return "Rotten Tomatoes"
        case .rottenTomatoesAudience: return "RT Audience"
        case .metacritic: return "Metacritic"
        case .letterboxd: return "Letterboxd"
        case .anilist: return "AniList"
        case .tmdb: return "TMDB"
        case .community: return "Community"
        case .critic: return "Critics"
        case .provider: return "Rating"
        }
    }

    public var shortLabel: String {
        switch self {
        case .imdb: return "IMDb"
        case .rottenTomatoes: return "Critics"
        case .rottenTomatoesAudience: return "Audience"
        case .metacritic: return "Metacritic"
        case .letterboxd: return "Letterboxd"
        case .anilist: return "AniList"
        case .tmdb: return "TMDB"
        case .community: return "Community"
        case .critic: return "Critics"
        case .provider: return "Rating"
        }
    }

    public var sortRank: Int {
        switch self {
        case .rottenTomatoes: return 0
        case .rottenTomatoesAudience: return 1
        case .imdb: return 2
        case .tmdb: return 3
        case .anilist: return 4
        case .metacritic: return 5
        case .letterboxd: return 6
        case .community: return 7
        case .critic: return 8
        case .provider: return 9
        }
    }

    public var icon: RatingIcon {
        switch self {
        case .rottenTomatoes: return .tomato
        case .rottenTomatoesAudience: return .popcorn
        case .tmdb: return .tmdb
        case .imdb: return .imdb
        case .anilist: return .anilist
        case .letterboxd: return .letterboxd
        case .community, .provider: return .star
        case .critic: return .critic
        case .metacritic: return .metacritic
        }
    }

    public var isAnimeOnly: Bool {
        switch self {
        case .anilist: return true
        default: return false
        }
    }

    public var hasFreshness: Bool {
        switch self {
        case .rottenTomatoes, .rottenTomatoesAudience: return true
        default: return false
        }
    }
}

public enum RatingCohort: String, Codable, Sendable, Hashable {
    case critics
    case audience
    case community
}

public enum RatingVerdict: String, Codable, Sendable, Hashable {
    case fresh
    case rotten
    case hot
    case stale
    case positive
    case negative

    public var displayName: String {
        switch self {
        case .fresh: return "Fresh"
        case .rotten: return "Rotten"
        case .hot: return "Hot"
        case .stale: return "Stale"
        case .positive: return "Positive"
        case .negative: return "Negative"
        }
    }
}

public enum RatingFreshness: String, Sendable, Hashable {
    case fresh
    case rotten
    case none
}

public enum RatingIcon: String, Sendable, Hashable {
    case star
    case letterboxd
    case imdb
    case anilist
    case tmdb
    case tomato
    case popcorn
    case metacritic
    case metacriticUser
    case trakt
    case sensCritique
    case betaSeries
    case myAnimeList
    case tvMaze
    case mdbList
    case simkl
    case whatsOn
    case alloCineCritics
    case alloCineUsers
    case rogerEbert
    case publicMetaDB
    case custom
    case critic
}

public enum RatingScale: String, Codable, Sendable, Hashable {
    case outOfTen
    case outOfHundred
    case percent
    case outOfFive

    public var maximum: Double {
        switch self {
        case .outOfTen: return 10
        case .outOfHundred, .percent: return 100
        case .outOfFive: return 5
        }
    }

    fileprivate func displayValue(_ value: Double) -> String {
        switch self {
        case .outOfFive, .outOfTen: String(format: "%.1f", value)
        case .outOfHundred: String(Int(value.rounded()))
        case .percent: "\(Int(value.rounded()))%"
        }
    }
}

package struct RatingServiceSource {
    package static let retiredAverageID = "score_average"

    package let family: String
    package let source: RatingSource
    package let name: String
    let icon: RatingIcon

    package init(_ key: String) {
        switch key {
        case "whatson_imdb", "simkl_imdb": family = "imdb"
        case "whatson_tmdb": family = "tmdb"
        case "whatson_trakt": family = "trakt"
        case "whatson_tomatoes": family = "tomatoes"
        case "whatson_popcorn", "audience": family = "popcorn"
        case "whatson_metacritic": family = "metacritic"
        case "metacriticus", "whatson_metacriticuser": family = "metacriticuser"
        case "whatson_letterboxd": family = "letterboxd"
        case "simkl_mal", "mal": family = "myanimelist"
        case "score": family = "mdblist"
        default: family = key
        }
        switch family {
        case "tomatoes": source = .rottenTomatoes
        case "popcorn": source = .rottenTomatoesAudience
        default: source = RatingSource(rawValue: family) ?? .provider
        }
        let service: (name: String, icon: RatingIcon) = switch family { // l10n:content — rating-service names
        case "trakt": ("Trakt", .trakt)
        case "metacriticuser": ("Metacritic User", .metacriticUser)
        case "senscritique": ("SensCritique", .sensCritique)
        case "betaseries": ("BetaSeries", .betaSeries)
        case "myanimelist": ("MyAnimeList", .myAnimeList)
        case "tvmaze": ("TVmaze", .tvMaze)
        case "mdblist": ("MDBList", .mdbList)
        case "simkl": ("Simkl", .simkl)
        case "whatson": ("WhatsOn", .whatsOn)
        case "allocine_critics": ("AlloCine Critics", .alloCineCritics)
        case "allocine_users": ("AlloCine Users", .alloCineUsers)
        case "rogerebert": ("RogerEbert.com", .rogerEbert)
        case "publicmetadb.overall": ("PublicMetaDB", .publicMetaDB)
        default: source == .provider ? (key, .custom) : (source.displayName, source.icon)
        }
        icon = service.icon
        if key.hasPrefix("whatson_") {
            name = "\(service.name) (WhatsOn)"
        } else if key.hasPrefix("simkl_") {
            name = "\(service.name) (Simkl)"
        } else {
            name = service.name
        }
    }

    package var scale: RatingScale {
        switch source {
        case .imdb, .tmdb: .outOfTen
        case .rottenTomatoes, .rottenTomatoesAudience, .anilist: .percent
        case .letterboxd: .outOfFive
        default: .outOfHundred
        }
    }
}

public struct ExternalRating: Codable, Hashable, Sendable, Identifiable {
    public struct ProviderDisplay: Codable, Hashable, Sendable {
        public var sourceID: String
        public var name: String
        public var value: String
        public var order: Int?

        public init(sourceID: String, name: String, value: String, order: Int? = nil) {
            self.sourceID = sourceID
            self.name = name
            self.value = value
            self.order = order
        }
    }

    public var source: RatingSource
    public var value: Double
    public var scale: RatingScale
    public var ratingCount: Int?
    public var verdict: RatingVerdict?
    public var providerDisplay: ProviderDisplay?

    public var id: String { providerDisplay?.sourceID ?? source.rawValue }
    public var displayName: String { providerDisplay?.name ?? source.displayName }
    public var shortLabel: String { providerDisplay?.name ?? source.shortLabel }
    public var sortRank: Int { providerDisplay?.order ?? source.sortRank }

    public var icon: RatingIcon {
        guard let providerDisplay else { return source.icon }
        if source.hasFreshness || source == .tmdb || source == .letterboxd || source == .metacritic {
            return source.icon
        }
        let service = RatingServiceSource(providerDisplay.sourceID)
        return source == .provider || source == service.source ? service.icon : .custom
    }

    public init(
        source: RatingSource,
        value: Double,
        scale: RatingScale,
        ratingCount: Int? = nil,
        verdict: RatingVerdict? = nil,
        providerDisplay: ProviderDisplay? = nil
    ) {
        self.source = source
        self.value = value
        self.scale = scale
        self.ratingCount = ratingCount
        self.verdict = verdict
        self.providerDisplay = providerDisplay
    }

    public var cohort: RatingCohort {
        switch source {
        case .rottenTomatoes, .metacritic, .critic:
            return .critics
        case .rottenTomatoesAudience:
            return .audience
        case .imdb, .letterboxd, .anilist, .tmdb, .community, .provider:
            return .community
        }
    }

    public var ratingCountText: String? {
        guard let ratingCount, ratingCount > 0 else { return nil }
        return ratingCount.formatted(.number.notation(.compactName))
    }

    public var normalized: Double {
        guard scale.maximum > 0 else { return 0 }
        return min(max(value / scale.maximum, 0), 1)
    }

    public var displayValue: String {
        guard let text = providerDisplay?.value else { return scale.displayValue(value) }
        guard let (score, maximum) = Self.fraction(text), score >= 0, score <= maximum else { return text }
        switch maximum {
        case 5: return RatingScale.outOfFive.displayValue(score)
        case 10: return RatingScale.outOfTen.displayValue(score)
        case 100: return RatingScale.outOfHundred.displayValue(score)
        default: return text
        }
    }

    private static func fraction(_ text: String) -> (score: Double, maximum: Double)? {
        guard let slash = text.firstIndex(of: "/"),
              let score = Double(text[..<slash].trimmingCharacters(in: .whitespaces)),
              let maximum = Double(text[text.index(after: slash)...].trimmingCharacters(in: .whitespaces))
        else { return nil }
        return (score, maximum)
    }

    public var freshness: RatingFreshness {
        switch icon {
        case .tomato, .popcorn: break
        default: return .none
        }
        switch verdict {
        case .fresh, .hot, .positive: return .fresh
        case .rotten, .stale, .negative: return .rotten
        case nil: break
        }
        return normalized >= 0.6 ? .fresh : .rotten
    }
}

public extension ExternalRating {
    static func parseOMDb(source: RatingSource, value rawValue: String) -> ExternalRating? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasSuffix("%") {
            let numberPart = trimmed.dropLast()
            guard let number = Double(numberPart) else { return nil }
            return ExternalRating(source: source, value: number, scale: .percent)
        }

        if let (number, denom) = fraction(trimmed) {
            let scale: RatingScale = denom >= 100 ? .outOfHundred : .outOfTen
            return ExternalRating(source: source, value: number, scale: scale)
        }

        guard let number = Double(trimmed) else { return nil }
        return ExternalRating(source: source, value: number, scale: .outOfTen)
    }
}

public extension Array where Element == ExternalRating {
    func mergedWithAuthoritative(_ authoritative: [ExternalRating]) -> [ExternalRating] {
        var bySource: [String: ExternalRating] = [:]
        for rating in self { bySource[rating.id] = rating }
        for rating in authoritative {
            var enriched = rating
            if let existing = bySource[rating.id] {
                enriched.ratingCount = enriched.ratingCount ?? existing.ratingCount
                enriched.verdict = enriched.verdict ?? existing.verdict
            }
            bySource[rating.id] = enriched
        }
        return bySource.values.sorted { $0.sortRank < $1.sortRank }
    }
}
