import Foundation

/// The origin of an external rating. Provider-agnostic: any backend or
/// enrichment service maps its native sources onto these cases.
public enum RatingSource: String, Codable, Sendable, Hashable, CaseIterable {
    /// IMDb user rating (0–10).
    case imdb
    /// Rotten Tomatoes "Tomatometer" critic score (percentage).
    case rottenTomatoes
    /// Rotten Tomatoes "Audience Score" (percentage).
    case rottenTomatoesAudience
    /// Metacritic Metascore (0–100).
    case metacritic
    /// Letterboxd average rating (0–5).
    case letterboxd
    /// AniList weighted community score (0–100), shown as a percentage. The rating
    /// that actually matters for anime — sourced keyless from the AniList API.
    case anilist
    /// The Movie Database user rating (0–10).
    case tmdb
    /// A backend's generic "community"/audience rating (e.g. Jellyfin
    /// `CommunityRating`, 0–10) when the upstream source is unspecified.
    case community
    /// A backend's generic critic rating when the upstream source is
    /// unspecified.
    case critic
    /// A named service identified by the provider rather than a built-in source.
    case provider

    /// Human-readable label for the badge.
    // Mostly brand/format names (IMDb, Rotten Tomatoes, RT Audience, Metacritic,
    // Letterboxd, AniList, TMDB), never translated; "Community"/"Critics" are
    // generic words folded into the same uniform `String` type for consistency
    // with the brand cases (same judgment call as `ProviderKind.displayName`).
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

    /// A compact caption shown under the score in the badge so sources that
    /// share an icon family (e.g. star-based IMDb vs AniList) stay legible.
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

    /// Stable ordering for consistent UI layout (lower sorts first).
    ///
    /// Leads with the two Rotten Tomatoes scores because they read fastest: a
    /// tomato and a bucket of popcorn are recognisable before any number is,
    /// and the critic/audience pair together says more about a film than any
    /// single figure. IMDb follows as the familiar general-audience number, then
    /// TMDB. AniList sits behind them rather than near the front — it is
    /// anime-only, and on an anime title the western scores are usually absent
    /// anyway, so it still surfaces first exactly when it matters.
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

    /// The kind of icon a badge should render for this source, mirroring its
    /// real-world branding. Kept here (not in the UI layer) so the choice is one
    /// provider-agnostic, testable decision; the UI maps each case to a symbol,
    /// emoji, or chip.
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

    /// Whether this source only makes sense for anime. AniList's community score
    /// is meaningless for a live-action film, so it must never be shown on a
    /// non-anime item — a safety net against stale caches or bad ID matches
    /// attaching an anime score to the wrong title.
    public var isAnimeOnly: Bool {
        switch self {
        case .anilist: return true
        default: return false
        }
    }

    /// Whether this source carries Rotten Tomatoes-style fresh/rotten state, so
    /// the UI can tint the score red (fresh) or green (rotten).
    public var hasFreshness: Bool {
        switch self {
        case .rottenTomatoes, .rottenTomatoesAudience: return true
        default: return false
        }
    }
}

/// Who contributed the score. This is deliberately separate from the named
/// service because some servers expose a cohort without exposing provenance.
public enum RatingCohort: String, Codable, Sendable, Hashable {
    case critics
    case audience
    case community
}

/// An explicit qualitative state supplied by the upstream source.
///
/// Only base states are represented. Certified Fresh and Verified Hot require
/// eligibility facts that media servers do not consistently expose.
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

/// Rotten Tomatoes-style fresh/rotten state derived from a percentage score.
public enum RatingFreshness: String, Sendable, Hashable {
    case fresh
    case rotten
    /// Not a freshness-bearing source (e.g. IMDb, Metacritic, user scores).
    case none
}

/// The visual treatment for a rating source's icon. The UI maps each case to a
/// concrete symbol/emoji/chip; keeping it as an enum lets the choice be unit
/// tested without importing SwiftUI.
public enum RatingIcon: String, Sendable, Hashable {
    /// A filled star for community and unattributed scores.
    case star
    /// Letterboxd's three overlapping dots.
    case letterboxd
    /// IMDb's branded yellow "IMDb" pill.
    case imdb
    /// AniList's branded "A" mark.
    case anilist
    /// TMDB's branded logo + source chip.
    case tmdb
    /// Rotten Tomatoes critic "Tomatometer".
    case tomato
    /// Rotten Tomatoes audience score.
    case popcorn
    /// Metacritic's circular mark.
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
    /// An unrecognized service needs its name alongside the generic mark.
    case custom
    /// A provider-supplied critic aggregate whose originating service is unknown.
    case critic
}

/// The native scale a raw rating value is expressed in.
public enum RatingScale: String, Codable, Sendable, Hashable {
    /// 0...10 (IMDb/TMDB-style).
    case outOfTen
    /// 0...100 (Metacritic-style).
    case outOfHundred
    /// 0...100, rendered as a percentage (Rotten Tomatoes-style).
    case percent
    /// 0...5 (Letterboxd-style).
    case outOfFive

    /// The maximum value this scale can take.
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

/// Shared source identities for direct ratings and server-supplied rating caches.
package struct RatingServiceSource {
    // Ignore this ID before the generic provider fallback can turn it into a custom rating.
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

/// A single rating from an external/critical source, in its native scale.
///
/// Stored in the source's own units (so `displayValue` looks familiar) with a
/// `normalized` 0...1 accessor for cross-source comparison or progress UI.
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
    /// The raw score in `scale`'s units (e.g. `8.8`, `74`).
    public var value: Double
    public var scale: RatingScale
    /// Number of submitted scores contributing to the aggregate, when reported.
    /// This is not a written-review count.
    public var ratingCount: Int?
    /// Upstream-provided verdict, when available.
    public var verdict: RatingVerdict?
    /// A provider's selected source, formatted score and ordering.
    public var providerDisplay: ProviderDisplay?

    public var id: String { providerDisplay?.sourceID ?? source.rawValue }
    public var displayName: String { providerDisplay?.name ?? source.displayName }
    public var shortLabel: String { providerDisplay?.name ?? source.shortLabel }
    public var sortRank: Int { providerDisplay?.order ?? source.sortRank }

    /// Resolve aliases by service ID, never by a server's free-form display name.
    public var icon: RatingIcon {
        guard let providerDisplay else { return source.icon }
        // Keep the established typed marks, including Silo's rt_critic / rt_audience.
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

    /// Localized compact count such as `12K`, or `nil` when unavailable.
    public var ratingCountText: String? {
        guard let ratingCount, ratingCount > 0 else { return nil }
        return ratingCount.formatted(.number.notation(.compactName))
    }

    /// The score normalized to `0...1`, clamped.
    public var normalized: Double {
        guard scale.maximum > 0 else { return 0 }
        return min(max(value / scale.maximum, 0), 1)
    }

    /// Compact score for headers, detail tiles, settings previews and accessibility.
    public var displayValue: String {
        guard let text = providerDisplay?.value else { return scale.displayValue(value) }
        // Cached and server-formatted scores can use different units than the raw value.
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

    /// Rotten Tomatoes-style freshness for this rating: fresh at ≥ 60% (on the
    /// normalized 0…1 scale), rotten below, and `.none` for sources that don't
    /// carry freshness (IMDb, Metacritic, user scores). The 60% cutoff matches
    /// Rotten Tomatoes' own "Fresh" threshold.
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
    /// Parses an OMDb `Ratings` entry value string into an `ExternalRating`.
    ///
    /// OMDb reports values like `"8.8/10"`, `"74%"`, or `"74/100"`. Returns
    /// `nil` when the string can't be parsed.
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
    /// Merges `authoritative` ratings over `self`, keeping one entry per source.
    /// Authoritative entries (e.g. from a dedicated ratings API) replace any
    /// existing entry of the same source. Result is ordered by `sortRank`.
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
