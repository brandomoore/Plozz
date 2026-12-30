import Foundation

public struct MetadataCapability: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let externalIDs = Self(rawValue: "externalIDs")
    public static let canonicalText = Self(rawValue: "canonicalText")
    public static let poster = Self(rawValue: "poster")
    public static let backdrop = Self(rawValue: "backdrop")
    public static let logo = Self(rawValue: "logo")
    public static let episodeStill = Self(rawValue: "episodeStill")
    public static let tagline = Self(rawValue: "tagline")
    public static let score = Self(rawValue: "score")
    public static let banner = Self(rawValue: "banner")
    public static let ratings = Self(rawValue: "ratings")
    public static let nextAiringEpisode = Self(rawValue: "nextAiringEpisode")
    public static let cast = Self(rawValue: "cast")
}

public extension MetadataCapability {
    static func covering(_ field: MetadataField) -> MetadataCapability? {
        if let mapped = fieldCapabilities[field] { return mapped }
        if field.rawValue.hasPrefix("providerID.") { return .externalIDs }
        return nil
    }

    var coveredFields: Set<MetadataField> {
        Set(Self.fieldCapabilities.compactMap { $0.value == self ? $0.key : nil })
    }

    private static let fieldCapabilities: [MetadataField: MetadataCapability] = [
        .title: .canonicalText,
        .originalTitle: .canonicalText,
        .originalLanguage: .canonicalText,
        .seriesStatus: .canonicalText,
        .catalogSeasonCount: .canonicalText,
        .catalogEpisodeCount: .canonicalText,
        .sortTitle: .canonicalText,
        .overview: .canonicalText,
        .genres: .canonicalText,
        .studios: .canonicalText,
        .tags: .canonicalText,
        .runtime: .canonicalText,
        .productionYear: .canonicalText,
        .premiereDate: .canonicalText,
        .airDate: .canonicalText,
        .seasonNumber: .canonicalText,
        .episodeNumber: .canonicalText,
        .taglines: .tagline,
        .posterURL: .poster,
        .backdropURL: .backdrop,
        .homeHero: .backdrop,
        .detailBackdrop: .backdrop,
        .logoURL: .logo,
        .episodeThumbnail: .episodeStill,
        .ratings: .ratings,
        .nextAiringEpisode: .nextAiringEpisode,
        .cast: .cast,
        .directors: .cast,
        .writers: .cast,
        .producers: .cast,
        .composers: .cast,
    ]
}
