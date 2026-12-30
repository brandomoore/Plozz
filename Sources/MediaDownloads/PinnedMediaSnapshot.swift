import CoreModels
import Foundation

/// Store only artwork filenames relative to the pinned folder. Library paths expose private details
/// and server URLs can contain credentials or expire.
public struct PinnedMediaSnapshot: Codable, Sendable, Hashable {
    public enum ArtworkRole: CaseIterable, Sendable {
        case landscape, poster, logo

        public func placements(for item: MediaItem) -> [ArtworkPlacement] {
            if self == .poster { return [.poster] }
            if self == .logo { return [.logo] }
            return switch item.kind {
            case .episode: [.detailBackdrop, .episodeThumbnail, .poster, .seriesPoster]
            case .season: [.detailBackdrop, .poster, .seriesPoster]
            default: [.detailBackdrop, .poster]
            }
        }
    }

    public var title: String  // l10n:content — server-supplied media title
    public var kind: MediaItemKind
    public var year: Int?
    public var sourceAccountID: String?
    public var sourceItemID: String?
    public var sourceUserID: String?
    public var artworkFileName: String?
    public var posterArtworkFileName: String?
    public var logoArtworkFileName: String?

    public func artworkFileName(for role: ArtworkRole) -> String? {
        switch role {
        case .landscape: artworkFileName
        case .poster: posterArtworkFileName
        case .logo: logoArtworkFileName
        }
    }
    public var seriesTitle: String?
    public var seriesID: String?
    public var seasonNumber: Int?
    public var episodeNumber: Int?
    public var runtime: TimeInterval?
    public var providerIDs: [String: String]
    public var libraryID: String?
    public var seasonID: String?
    public var overview: String?
    public var officialRating: String?
    public var genres: [String]?
    public var resumePosition: TimeInterval?
    public var isPlayed: Bool?

    public init(
        title: String,  // l10n:content — server-supplied media title
        kind: MediaItemKind,
        year: Int? = nil,
        sourceAccountID: String? = nil,
        sourceItemID: String? = nil,
        sourceUserID: String? = nil,
        artworkFileName: String? = nil,
        posterArtworkFileName: String? = nil,
        logoArtworkFileName: String? = nil,
        seriesTitle: String? = nil,
        seriesID: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        runtime: TimeInterval? = nil,
        providerIDs: [String: String] = [:],
        libraryID: String? = nil,
        seasonID: String? = nil,
        overview: String? = nil,
        officialRating: String? = nil,
        genres: [String]? = nil,
        resumePosition: TimeInterval? = nil,
        isPlayed: Bool? = nil
    ) {
        self.title = title
        self.kind = kind
        self.year = year
        self.sourceAccountID = sourceAccountID
        self.sourceItemID = sourceItemID
        self.sourceUserID = sourceUserID
        self.artworkFileName = artworkFileName
        self.posterArtworkFileName = posterArtworkFileName
        self.logoArtworkFileName = logoArtworkFileName
        self.seriesTitle = seriesTitle
        self.seriesID = seriesID
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.runtime = runtime
        self.providerIDs = providerIDs
        self.libraryID = libraryID
        self.seasonID = seasonID
        self.overview = overview
        self.officialRating = officialRating
        self.genres = genres
        self.resumePosition = resumePosition
        self.isPlayed = isPlayed
    }

    private enum CodingKeys: String, CodingKey {
        case title, kind, year, sourceAccountID, sourceItemID, sourceUserID, artworkFileName
        case posterArtworkFileName, logoArtworkFileName
        case seriesTitle, seriesID, seasonNumber, episodeNumber, runtime, providerIDs
        case libraryID, seasonID, overview, officialRating, genres, resumePosition, isPlayed
    }

    /// Older snapshots omit `providerIDs`. Requiring it during decoding makes the entire
    /// downloads catalog unreadable.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        kind = try container.decode(MediaItemKind.self, forKey: .kind)
        year = try container.decodeIfPresent(Int.self, forKey: .year)
        sourceAccountID = try container.decodeIfPresent(
            String.self, forKey: .sourceAccountID
        )
        sourceItemID = try container.decodeIfPresent(
            String.self, forKey: .sourceItemID
        )
        sourceUserID = try container.decodeIfPresent(String.self, forKey: .sourceUserID)
        artworkFileName = try container.decodeIfPresent(
            String.self, forKey: .artworkFileName
        )
        posterArtworkFileName = try container.decodeIfPresent(String.self, forKey: .posterArtworkFileName)
        logoArtworkFileName = try container.decodeIfPresent(String.self, forKey: .logoArtworkFileName)
        seriesTitle = try container.decodeIfPresent(
            String.self, forKey: .seriesTitle
        )
        seriesID = try container.decodeIfPresent(String.self, forKey: .seriesID)
        seasonNumber = try container.decodeIfPresent(
            Int.self, forKey: .seasonNumber
        )
        episodeNumber = try container.decodeIfPresent(
            Int.self, forKey: .episodeNumber
        )
        runtime = try container.decodeIfPresent(
            TimeInterval.self, forKey: .runtime
        )
        providerIDs = try container.decodeIfPresent(
            [String: String].self, forKey: .providerIDs
        ) ?? [:]
        libraryID = try container.decodeIfPresent(String.self, forKey: .libraryID)
        seasonID = try container.decodeIfPresent(String.self, forKey: .seasonID)
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        officialRating = try container.decodeIfPresent(String.self, forKey: .officialRating)
        genres = try container.decodeIfPresent([String].self, forKey: .genres)
        resumePosition = try container.decodeIfPresent(TimeInterval.self, forKey: .resumePosition)
        isPlayed = try container.decodeIfPresent(Bool.self, forKey: .isPlayed)
    }
}

public extension PinnedMediaSnapshot {
    init(item: MediaItem, sourceUserID: String? = nil) {
        self.init(
            title: item.title,
            kind: item.kind,
            year: item.productionYear,
            sourceAccountID: item.sourceAccountID,
            sourceItemID: item.id,
            sourceUserID: sourceUserID,
            artworkFileName: nil,
            seriesTitle: item.parentTitle,
            seriesID: item.seriesID,
            seasonNumber: item.seasonNumber,
            episodeNumber: item.episodeNumber,
            runtime: item.runtime,
            providerIDs: item.providerIDs,
            libraryID: item.libraryID, seasonID: item.seasonID,
            overview: item.overview, officialRating: item.officialRating, genres: item.genres,
            resumePosition: item.resumePosition, isPlayed: item.isPlayed
        )
    }
}
