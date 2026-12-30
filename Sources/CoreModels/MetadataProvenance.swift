import Foundation

public struct MetadataSource: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let server = Self(rawValue: "server")
    public static let filename = Self(rawValue: "filename")
    public static let localNFO = Self(rawValue: "localNFO")
    public static let embedded = Self(rawValue: "embedded")
    public static let localArtwork = Self(rawValue: "localArtwork")
    public static let generated = Self(rawValue: "generated")
    public static let tvdb = Self(rawValue: "tvdb")
    public static let fanart = Self(rawValue: "fanart")
    public static let tmdb = Self(rawValue: "tmdb")
    public static let anilist = Self(rawValue: "anilist")
    public static let tvmaze = Self(rawValue: "tvmaze")
    public static let wikidata = Self(rawValue: "wikidata")
    public static let wikipedia = Self(rawValue: "wikipedia")
    public static let kitsu = Self(rawValue: "kitsu")
    public static let mal = Self(rawValue: "mal")
    public static let omdb = Self(rawValue: "omdb")
    public static let trakt = Self(rawValue: "trakt")
    public static let wetrakr = Self(rawValue: "wetrakr")
    public static let deezer = Self(rawValue: "deezer")
    public static let musicbrainz = Self(rawValue: "musicbrainz")
    public static let legacyUnknown = Self(rawValue: "legacyUnknown")
}

public struct MetadataField: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let title = Self(rawValue: "title")
    public static let overview = Self(rawValue: "overview")
    public static let genres = Self(rawValue: "genres")
    public static let runtime = Self(rawValue: "runtime")
    public static let posterURL = Self(rawValue: "posterURL")
    public static let backdropURL = Self(rawValue: "backdropURL")
    public static let logoURL = Self(rawValue: "logoURL")
    public static let homeHero = Self(rawValue: "homeHero")
    public static let detailBackdrop = Self(rawValue: "detailBackdrop")
    public static let episodeThumbnail = Self(rawValue: "episodeThumbnail")
    public static let seasonPoster = Self(rawValue: "seasonPoster")
    public static let banner = Self(rawValue: "banner")

    // MARK: - NFO / local-sidecar descriptive fields (Step 3)
    public static let originalTitle = Self(rawValue: "originalTitle")
    public static let originalLanguage = Self(rawValue: "originalLanguage")
    public static let seriesStatus = Self(rawValue: "seriesStatus")
    public static let catalogSeasonCount = Self(rawValue: "catalogSeasonCount")
    public static let catalogEpisodeCount = Self(rawValue: "catalogEpisodeCount")
    /// This field affects only the catalog sort projection. The scanner owns assets.sort_title.
    public static let sortTitle = Self(rawValue: "sortTitle")
    public static let studios = Self(rawValue: "studios")
    public static let tags = Self(rawValue: "tags")
    public static let taglines = Self(rawValue: "taglines")
    public static let productionYear = Self(rawValue: "productionYear")
    public static let premiereDate = Self(rawValue: "premiereDate")
    public static let airDate = Self(rawValue: "airDate")
    public static let seasonNumber = Self(rawValue: "seasonNumber")
    public static let episodeNumber = Self(rawValue: "episodeNumber")
    public static let ratings = Self(rawValue: "ratings")
    public static let nextAiringEpisode = Self(rawValue: "nextAiringEpisode")
    public static let cast = Self(rawValue: "cast")
    public static let directors = Self(rawValue: "directors")
    public static let writers = Self(rawValue: "writers")
    public static let producers = Self(rawValue: "producers")
    public static let composers = Self(rawValue: "composers")

    public static func providerID(_ namespace: String) -> Self {
        Self(rawValue: "providerID.\(namespace.lowercased())")
    }
}

public struct MetadataAttribution: Codable, Hashable, Sendable {
    public var source: MetadataSource
    public var sourceURL: URL?

    public init(source: MetadataSource, sourceURL: URL? = nil) {
        self.source = source
        self.sourceURL = sourceURL
    }
}

public struct SourcedValue<Value: Sendable>: Sendable {
    public var value: Value
    public var source: MetadataSource
    public var sourceURL: URL?

    public init(value: Value, source: MetadataSource, sourceURL: URL? = nil) {
        self.value = value
        self.source = source
        self.sourceURL = sourceURL
    }

    public var attribution: MetadataAttribution {
        MetadataAttribution(source: source, sourceURL: sourceURL)
    }

    public func map<Mapped: Sendable>(
        _ transform: (Value) throws -> Mapped
    ) rethrows -> SourcedValue<Mapped> {
        SourcedValue<Mapped>(
            value: try transform(value),
            source: source,
            sourceURL: sourceURL
        )
    }
}

extension SourcedValue: Equatable where Value: Equatable {}
extension SourcedValue: Hashable where Value: Hashable {}
extension SourcedValue: Codable where Value: Codable {}

public struct MetadataProvenance: Codable, Hashable, Sendable {
    private var storage: [MetadataField: MetadataAttribution]

    public init(_ storage: [MetadataField: MetadataAttribution] = [:]) {
        self.storage = storage
    }

    public var isEmpty: Bool { storage.isEmpty }

    public var wetrakrWatchlistURL: URL? {
        guard let attribution = storage[MetadataField(rawValue: "watchlist.wetrakr")],
              attribution.source == .wetrakr, let url = attribution.sourceURL,
              url.scheme == "https", url.host == "wetrakr.com",
              url.port == nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        let components = url.path.split(separator: "/")
        guard components.count == 2, ["movies", "shows"].contains(String(components[0])),
              Int(components[1]).map({ $0 > 0 }) == true else { return nil }
        return url
    }

    public subscript(field: MetadataField) -> MetadataAttribution? {
        get { storage[field] }
        set { storage[field] = newValue }
    }

    public mutating func set<Value>(_ sourced: SourcedValue<Value>?, for field: MetadataField) {
        guard let sourced else { return }
        storage[field] = sourced.attribution
    }

    public mutating func fillMissing(
        _ attribution: MetadataAttribution,
        for fields: some Sequence<MetadataField>
    ) {
        for field in fields where storage[field] == nil {
            storage[field] = attribution
        }
    }

    public mutating func mergeMissing(from other: MetadataProvenance) {
        for (field, attribution) in other.storage where storage[field] == nil {
            storage[field] = attribution
        }
    }

    public mutating func mergeReplacing(from other: MetadataProvenance) {
        for (field, attribution) in other.storage {
            storage[field] = attribution
        }
    }

    private struct DynamicCodingKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }

        init?(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue: Int) {
            return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicCodingKey.self)
        var decoded: [MetadataField: MetadataAttribution] = [:]
        for key in container.allKeys {
            guard let attribution = try? container.decode(MetadataAttribution.self, forKey: key) else {
                continue
            }
            decoded[MetadataField(rawValue: key.stringValue)] = attribution
        }
        storage = decoded
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: DynamicCodingKey.self)
        for (field, attribution) in storage {
            guard let key = DynamicCodingKey(stringValue: field.rawValue) else { continue }
            try container.encode(attribution, forKey: key)
        }
    }

    public func hash(into hasher: inout Hasher) {
        for (field, attribution) in storage.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            hasher.combine(field)
            hasher.combine(attribution)
        }
    }
}

public struct MetadataPriorityContext: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

public struct MetadataPriorityRule: Codable, Hashable, Sendable {
    public var context: MetadataPriorityContext
    public var field: MetadataField
    public var sources: [MetadataSource]

    public init(
        context: MetadataPriorityContext,
        field: MetadataField,
        sources: [MetadataSource]
    ) {
        self.context = context
        self.field = field
        self.sources = sources
    }
}

public struct MetadataPriorityPolicy: Codable, Hashable, Sendable {
    public var rules: [MetadataPriorityRule]

    public init(rules: [MetadataPriorityRule]) {
        self.rules = rules
    }

    public func sources(
        for field: MetadataField,
        context: MetadataPriorityContext
    ) -> [MetadataSource] {
        rules.first { $0.field == field && $0.context == context }?.sources ?? []
    }
}
