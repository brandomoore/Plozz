import Foundation

public enum MediaItemKind: String, Codable, Sendable {
    case movie
    case series
    case season
    case episode
    case video
    case folder
    case mixedLibrary
    case collection
    case playlist
    case unknown
}

public extension MediaItemKind {
    var needsPlaybackTargetResolution: Bool {
        self == .series || self == .season
    }
}

/// The integer values are Seerr MediaStatus wire codes and must not be renumbered.
public enum MediaAvailabilityStatus: Int, Codable, Sendable, Equatable, CaseIterable {
    case unknown = 1
    case pending = 2
    case processing = 3
    case partiallyAvailable = 4
    case available = 5
    case deleted = 6

    public var reportsLibraryCopy: Bool { self == .available || self == .partiallyAvailable }

    public var isRequestable: Bool {
        switch self {
        case .unknown, .deleted: return true
        case .pending, .processing, .partiallyAvailable, .available: return false
        }
    }
}

public struct MediaPerson: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var role: String?
    public var kind: String?
    public var imageURL: URL?
    public var biography: String?
    /// Plex credit filters require a section-local tag ID, but biographies resolve only through
    /// the account-wide person GUID.
    public var externalID: String?
    public var creditIdentity: String?
    public var lifeSummary: String?

    public init(
        id: String,
        name: String,
        role: String? = nil,
        kind: String? = nil,
        imageURL: URL? = nil,
        biography: String? = nil,
        externalID: String? = nil,
        lifeSummary: String? = nil,
        creditIdentity: String? = nil
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.kind = kind
        self.imageURL = imageURL
        self.biography = biography
        self.externalID = externalID
        self.lifeSummary = lifeSummary
        self.creditIdentity = creditIdentity
    }

    public var isCast: Bool {
        switch kind?.lowercased() {
        case "actor", "gueststar", nil: return true
        default: return false
        }
    }
}

public struct MediaItemSourceIdentity: Hashable, Sendable {
    public var accountID: String
    public var itemID: String

    public init(accountID: String, itemID: String) {
        self.accountID = accountID
        self.itemID = itemID
    }

    public func matches(_ item: MediaItem) -> Bool {
        item.sourceAccountID == accountID && item.id == itemID
    }
}

public struct ArtworkLookupSubject: Codable, Hashable, Sendable {
    public let id: String
    public let kind: MediaItemKind
    public let title: String // l10n:content - catalog media title, not application copy
    public let parentTitle: String?
    public let productionYear: Int?
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    public let seriesID: String?
    public let providerIDs: [String: String]
    public let genres: [String]
    public let tags: [String]
    public let allowsTitleBasedMetadataMatching: Bool

    public init?(catalog item: MediaItem) {
        guard [.movie, .video, .series, .season, .episode].contains(item.kind) else { return nil }
        id = item.id
        kind = item.kind
        title = item.title
        parentTitle = item.parentTitle
        productionYear = item.productionYear
        seasonNumber = item.seasonNumber
        episodeNumber = item.episodeNumber
        seriesID = item.seriesID
        providerIDs = item.providerIDs
        genres = item.genres
        tags = item.tags
        allowsTitleBasedMetadataMatching = item.allowsTitleBasedMetadataMatching
    }

    fileprivate var isSupported: Bool {
        [.movie, .video, .series, .season, .episode].contains(kind)
    }
}

public struct MediaItem: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var watchlistAliasID: MediaAliasID?
    public var watchlistAddedAt: Date?
    public var fileBrowserContainerID: String?
    public var artworkLookupSubject: ArtworkLookupSubject?
    public var stablePresentationID: String {
        if let watchlistAliasID {
            return "watchlist:\(watchlistAliasID)"
        }
        if let sourceAccountID {
            return "account:\(sourceAccountID):\(id)"
        }
        return id
    }
    public var title: String  // l10n:content — media title (server/provider content)
    public var originalTitle: String?
    public var originalLanguage: String?
    public var seriesStatus: MediaSeriesStatus?
    public var catalogSeasonCount: Int?
    public var catalogEpisodeCount: Int?
    public var kind: MediaItemKind
    public var isTrailer: Bool = false
    public var isExtra: Bool = false
    public var isPersonalVideo: Bool = false
    public var overview: String?
    public var seriesSynopsis: MediaSeriesSynopsis?

    public var parentTitle: String?
    public var seasonNumber: Int?
    public var episodeNumber: Int?
    public var episodeNumberEnd: Int?
    public var episodeOrdering: EpisodeOrdering?
    public var productionYear: Int?

    /// Providers supply a calendar day stored at UTC midnight. Format it in UTC or viewers west
    /// of Greenwich see the previous day.
    public var releaseDate: Date?
    public var librarySortValues: LibrarySortValues?

    public var officialRating: String?
    public var familyGuidance: FamilyGuidanceSummary?

    public var genres: [String]

    public var people: [MediaPerson]

    public var studios: [String]

    public var tags: [String]

    public var taglines: [String]

    public var seriesID: String?

    public var seasonID: String?

    public var runtime: TimeInterval?
    public var resumePosition: TimeInterval?
    public var isServerWatchHistoryMember = false
    public var usesPlaybackOriginForHistory = false
    public var playedPercentage: Double?
    public var unwatchedEpisodeCount: Int?
    public var isPlayed: Bool
    public var hasBeenPlayed: Bool

    public var posterURL: URL?
    public var primaryImageAspectRatio: Double?
    public var seriesPosterURL: URL?
    public var backdropURL: URL?
    public var heroBackdropURL: URL?
    public var fallbackArtworkURL: URL?
    public var logoURL: URL?

    public var ratings: [ExternalRating]
    public var usesProviderRatings: Bool

    public var providerIDs: [String: String]
    public var catalogIdentityIsComplete = false
    public var discoverySources: [HeroDiscoverySource]
    public var discoveryURLs: [String: URL]
    public var allowsTitleBasedMetadataMatching: Bool
    public var metadataProvenance: MetadataProvenance
    public var artworkSelections: [ArtworkSelection]

    public var availability: MediaAvailabilityStatus?
    /// Account metadata and synced bindings do not prove a playable copy exists. Only a library
    /// read or locally validated source can establish ownership.
    public var locallyValidatedPlayableSource: Bool

    public var isMetadataOnlyEpisode: Bool {
        kind == .episode && !locallyValidatedPlayableSource
    }

    public var scheduledAirDate: Date?
    public var scheduledAirDateHasTime: Bool
    public var showsScheduledReleaseTime: Bool

    public var downloadProgress: Double?
    public var hasRequestDownloadActivity: Bool?

    public var mediaInfo: MediaSourceMetadata?

    public enum FilePresentationEvidence: Codable, Hashable, Sendable {
        case catalog(String)
        case streamPointer(String?)
        case resolved(String)
    }
    public var filePresentationEvidence: FilePresentationEvidence?

    public var sourceAccountID: String?
    public var artworkSourceAccountIDsByURL: [String: String]

    public var artworkMetadataSourcesByURL: [String: MetadataSource] = [:]

    public var artworkSourceAccountID: String? {
        let accounts = Set(artworkSourceAccountIDsByURL.values)
        return accounts.count == 1 ? accounts.first : nil
    }

    public var additionalSourceAccountIDs: [String]

    public var libraryID: String?

    public var allSourceAccountIDs: [String] {
        if !sources.isEmpty {
            var seen = Set<String>()
            return sources.compactMap { seen.insert($0.accountID).inserted ? $0.accountID : nil }
        }
        return (sourceAccountID.map { [$0] } ?? []) + additionalSourceAccountIDs
    }

    public var versions: [MediaVersion]

    public var edition: String?

    public var isMergedTitle: Bool

    public var editionOpeningSource: MediaItemSourceIdentity?

    public var isFavorite: Bool

    public var watchlistSubject: MediaItem {
        guard kind == .episode || kind == .season, let seriesID else { return self }
        return MediaItem(id: seriesID, title: parentTitle ?? title, kind: .series, sourceAccountID: sourceAccountID)
    }

    /// Include the version choice in equality to trigger a fresh play request, but omit it from
    /// storage because it applies to one play only.
    public var selectedVersionID: String?

    public var discPlaybackOverride: DiscPlaybackBehavior? = nil
    public var externalPlayerOverride: ExternalPlayer? = nil

    public var sources: [MediaSourceRef]

    public var rejectedSourceIDs: Set<String>

    public var lastPlayedAt: Date?

    public var selectedSourceAccountID: String?

    public var explicitSourceSelection: Bool
    public var explicitVersionSelection: Bool = false
    public init(
        id: String,
        title: String,  // l10n:content — media title (server/provider content)
        originalTitle: String? = nil,
        originalLanguage: String? = nil,
        seriesStatus: MediaSeriesStatus? = nil,
        catalogSeasonCount: Int? = nil,
        catalogEpisodeCount: Int? = nil,
        kind: MediaItemKind,
        isTrailer: Bool = false,
        isExtra: Bool = false,
        isPersonalVideo: Bool = false,
        watchlistAliasID: MediaAliasID? = nil,
        watchlistAddedAt: Date? = nil,
        fileBrowserContainerID: String? = nil,
        overview: String? = nil,
        parentTitle: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        episodeNumberEnd: Int? = nil,
        episodeOrdering: EpisodeOrdering? = nil,
        productionYear: Int? = nil,
        releaseDate: Date? = nil,
        officialRating: String? = nil,
        familyGuidance: FamilyGuidanceSummary? = nil,
        genres: [String] = [],
        people: [MediaPerson] = [],
        studios: [String] = [],
        tags: [String] = [],
        taglines: [String] = [],
        seriesID: String? = nil,
        seasonID: String? = nil,
        runtime: TimeInterval? = nil,
        resumePosition: TimeInterval? = nil,
        playedPercentage: Double? = nil,
        unwatchedEpisodeCount: Int? = nil,
        isPlayed: Bool = false,
        hasBeenPlayed: Bool? = nil,
        posterURL: URL? = nil,
        primaryImageAspectRatio: Double? = nil,
        seriesPosterURL: URL? = nil,
        backdropURL: URL? = nil,
        heroBackdropURL: URL? = nil,
        fallbackArtworkURL: URL? = nil,
        logoURL: URL? = nil,
        ratings: [ExternalRating] = [],
        usesProviderRatings: Bool = false,
        providerIDs: [String: String] = [:],
        discoverySources: [HeroDiscoverySource] = [],
        discoveryURLs: [String: URL] = [:],
        allowsTitleBasedMetadataMatching: Bool = true,
        metadataProvenance: MetadataProvenance = MetadataProvenance(),
        artworkSelections: [ArtworkSelection] = [],
        availability: MediaAvailabilityStatus? = nil,
        locallyValidatedPlayableSource: Bool = true,
        downloadProgress: Double? = nil,
        hasRequestDownloadActivity: Bool? = nil,
        mediaInfo: MediaSourceMetadata? = nil,
        sourceAccountID: String? = nil,
        artworkSourceAccountID: String? = nil,
        artworkSourceAccountIDsByURL: [String: String] = [:],
        additionalSourceAccountIDs: [String] = [],
        libraryID: String? = nil,
        edition: String? = nil,
        isMergedTitle: Bool = false,
        versions: [MediaVersion] = [],
        isFavorite: Bool = false,
        selectedVersionID: String? = nil,
        sources: [MediaSourceRef] = [],
        rejectedSourceIDs: Set<String> = [],
        lastPlayedAt: Date? = nil,
        selectedSourceAccountID: String? = nil,
        explicitSourceSelection: Bool = false,
        scheduledAirDate: Date? = nil,
        scheduledAirDateHasTime: Bool = false,
        showsScheduledReleaseTime: Bool = false,
        librarySortValues: LibrarySortValues? = nil
    ) {
        self.scheduledAirDate = scheduledAirDate
        self.scheduledAirDateHasTime = scheduledAirDateHasTime
        self.showsScheduledReleaseTime = showsScheduledReleaseTime
        self.id = id
        self.watchlistAliasID = watchlistAliasID
        self.watchlistAddedAt = watchlistAddedAt
        self.fileBrowserContainerID = fileBrowserContainerID
        self.title = title
        self.originalTitle = originalTitle
        self.originalLanguage = originalLanguage
        self.seriesStatus = seriesStatus
        self.catalogSeasonCount = catalogSeasonCount
        self.catalogEpisodeCount = catalogEpisodeCount
        self.kind = kind
        self.isTrailer = isTrailer
        self.isExtra = isExtra || isTrailer
        self.isPersonalVideo = isPersonalVideo
        self.overview = overview
        self.parentTitle = parentTitle
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.episodeNumberEnd = episodeNumberEnd
        self.episodeOrdering = episodeOrdering
        self.productionYear = productionYear
        self.releaseDate = releaseDate
        self.librarySortValues = librarySortValues
        self.officialRating = officialRating
        self.familyGuidance = familyGuidance
        self.genres = genres
        self.people = people
        self.studios = studios
        self.tags = tags
        self.taglines = taglines
        self.seriesID = seriesID
        self.seasonID = seasonID
        self.runtime = runtime
        self.resumePosition = resumePosition
        self.playedPercentage = playedPercentage
        self.unwatchedEpisodeCount = unwatchedEpisodeCount
        self.isPlayed = isPlayed
        self.hasBeenPlayed = hasBeenPlayed ?? isPlayed
        self.posterURL = posterURL
        self.primaryImageAspectRatio = primaryImageAspectRatio
        self.seriesPosterURL = seriesPosterURL
        self.backdropURL = backdropURL
        self.heroBackdropURL = heroBackdropURL
        self.fallbackArtworkURL = fallbackArtworkURL
        self.logoURL = logoURL
        self.ratings = ratings
        self.usesProviderRatings = usesProviderRatings
        self.providerIDs = providerIDs
        self.discoverySources = HeroDiscoverySource.normalized(discoverySources)
        self.discoveryURLs = HeroDiscoverySource.validatedURLs(discoveryURLs)
        self.allowsTitleBasedMetadataMatching = allowsTitleBasedMetadataMatching && !isPersonalVideo
        self.metadataProvenance = metadataProvenance
        self.artworkSelections = artworkSelections
        self.availability = availability
        self.locallyValidatedPlayableSource = locallyValidatedPlayableSource
        self.downloadProgress = downloadProgress
        self.hasRequestDownloadActivity = hasRequestDownloadActivity
        self.mediaInfo = mediaInfo
        self.sourceAccountID = sourceAccountID
        self.artworkSourceAccountIDsByURL = artworkSourceAccountIDsByURL
        self.additionalSourceAccountIDs = additionalSourceAccountIDs
        self.libraryID = libraryID
        self.edition = edition
        self.isMergedTitle = isMergedTitle
        self.editionOpeningSource = nil
        self.versions = versions
        self.isFavorite = isFavorite
        self.selectedVersionID = selectedVersionID
        self.sources = sources
        self.rejectedSourceIDs = rejectedSourceIDs
        self.lastPlayedAt = lastPlayedAt
        self.selectedSourceAccountID = selectedSourceAccountID
        self.explicitSourceSelection = explicitSourceSelection
        if let artworkSourceAccountID {
            recordArtworkSource(
                accountID: artworkSourceAccountID,
                for: remoteArtworkURLs
            )
        } else if let sourceAccountID {
            recordArtworkSource(
                accountID: sourceAccountID,
                for: remoteArtworkURLs
            )
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, watchlistAliasID, title, kind, overview, parentTitle, seasonNumber, episodeNumber, episodeNumberEnd, episodeOrdering
        case watchlistAddedAt
        case fileBrowserContainerID, artworkLookupSubject
        case originalTitle, seriesSynopsis
        case originalLanguage, seriesStatus, catalogSeasonCount, catalogEpisodeCount
        case isTrailer
        case isExtra
        case isPersonalVideo
        case productionYear, releaseDate, officialRating, genres, people, studios, tags, taglines
        case librarySortValues
        case familyGuidance
        case seriesID, seasonID, runtime, resumePosition, playedPercentage, unwatchedEpisodeCount, isPlayed, hasBeenPlayed
        case isServerWatchHistoryMember
        case posterURL, primaryImageAspectRatio, seriesPosterURL, backdropURL, heroBackdropURL
        case fallbackArtworkURL, logoURL, ratings, providerIDs, metadataProvenance
        case usesProviderRatings
        case discoverySources
        case discoveryURLs
        case allowsTitleBasedMetadataMatching
        case artworkSelections, mediaInfo, filePresentationEvidence
        case availability, locallyValidatedPlayableSource
        case downloadProgress, hasRequestDownloadActivity
        case sourceAccountID, artworkSourceAccountIDsByURL, artworkMetadataSourcesByURL
        case additionalSourceAccountIDs, versions, edition, isMergedTitle, isFavorite
        case sources, rejectedSourceIDs, lastPlayedAt, libraryID
        case scheduledAirDate, scheduledAirDateHasTime, showsScheduledReleaseTime
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        watchlistAliasID = try container.decodeIfPresent(
            MediaAliasID.self,
            forKey: .watchlistAliasID
        )
        watchlistAddedAt = try container.decodeIfPresent(Date.self, forKey: .watchlistAddedAt)
        fileBrowserContainerID = try container.decodeIfPresent(
            String.self,
            forKey: .fileBrowserContainerID
        )
        title = try container.decode(String.self, forKey: .title)
        originalTitle = try container.decodeIfPresent(String.self, forKey: .originalTitle)
        originalLanguage = try container.decodeIfPresent(String.self, forKey: .originalLanguage)
        seriesStatus = try container.decodeIfPresent(String.self, forKey: .seriesStatus)
            .flatMap(MediaSeriesStatus.init(rawValue:))
        catalogSeasonCount = try container.decodeIfPresent(Int.self, forKey: .catalogSeasonCount)
        catalogEpisodeCount = try container.decodeIfPresent(Int.self, forKey: .catalogEpisodeCount)
        kind = try container.decode(MediaItemKind.self, forKey: .kind)
        isTrailer = try container.decodeIfPresent(Bool.self, forKey: .isTrailer) ?? false
        isExtra = (try container.decodeIfPresent(Bool.self, forKey: .isExtra) ?? false) || isTrailer
        isPersonalVideo = try container.decodeIfPresent(Bool.self, forKey: .isPersonalVideo) ?? false
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        seriesSynopsis = try container.decodeIfPresent(MediaSeriesSynopsis.self, forKey: .seriesSynopsis)
        parentTitle = try container.decodeIfPresent(String.self, forKey: .parentTitle)
        seasonNumber = try container.decodeIfPresent(Int.self, forKey: .seasonNumber)
        episodeNumber = try container.decodeIfPresent(Int.self, forKey: .episodeNumber)
        episodeNumberEnd = try container.decodeIfPresent(Int.self, forKey: .episodeNumberEnd)
        episodeOrdering = try container.decodeIfPresent(String.self, forKey: .episodeOrdering)
            .map { EpisodeOrdering(rawValue: $0) ?? .unknown }
        productionYear = try container.decodeIfPresent(Int.self, forKey: .productionYear)
        releaseDate = try container.decodeIfPresent(Date.self, forKey: .releaseDate)
        librarySortValues = try container.decodeIfPresent(LibrarySortValues.self, forKey: .librarySortValues)
        officialRating = try container.decodeIfPresent(String.self, forKey: .officialRating)
        familyGuidance = try container.decodeIfPresent(FamilyGuidanceSummary.self, forKey: .familyGuidance)
        genres = try container.decodeIfPresent([String].self, forKey: .genres) ?? []
        people = try container.decodeIfPresent([MediaPerson].self, forKey: .people) ?? []
        studios = try container.decodeIfPresent([String].self, forKey: .studios) ?? []
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        taglines = try container.decodeIfPresent([String].self, forKey: .taglines) ?? []
        seriesID = try container.decodeIfPresent(String.self, forKey: .seriesID)
        seasonID = try container.decodeIfPresent(String.self, forKey: .seasonID)
        runtime = try container.decodeIfPresent(TimeInterval.self, forKey: .runtime)
        resumePosition = try container.decodeIfPresent(TimeInterval.self, forKey: .resumePosition)
        isServerWatchHistoryMember = try container.decodeIfPresent(Bool.self, forKey: .isServerWatchHistoryMember) ?? false
        playedPercentage = try container.decodeIfPresent(Double.self, forKey: .playedPercentage)
        unwatchedEpisodeCount = try container.decodeIfPresent(Int.self, forKey: .unwatchedEpisodeCount)
        isPlayed = try container.decodeIfPresent(Bool.self, forKey: .isPlayed) ?? false
        hasBeenPlayed = try container.decodeIfPresent(Bool.self, forKey: .hasBeenPlayed) ?? isPlayed
        posterURL = try container.decodeIfPresent(URL.self, forKey: .posterURL)
        primaryImageAspectRatio = try container.decodeIfPresent(Double.self, forKey: .primaryImageAspectRatio)
        seriesPosterURL = try container.decodeIfPresent(URL.self, forKey: .seriesPosterURL)
        backdropURL = try container.decodeIfPresent(URL.self, forKey: .backdropURL)
        heroBackdropURL = try container.decodeIfPresent(URL.self, forKey: .heroBackdropURL)
        fallbackArtworkURL = try container.decodeIfPresent(URL.self, forKey: .fallbackArtworkURL)
        logoURL = try container.decodeIfPresent(URL.self, forKey: .logoURL)
        ratings = try container.decodeIfPresent([ExternalRating].self, forKey: .ratings) ?? []
        ratings.removeAll { $0.providerDisplay?.sourceID == RatingServiceSource.retiredAverageID }
        usesProviderRatings = try container.decodeIfPresent(Bool.self, forKey: .usesProviderRatings) ?? false
        providerIDs = try container.decodeIfPresent([String: String].self, forKey: .providerIDs) ?? [:]
        discoverySources = HeroDiscoverySource.normalized(
            (try container.decodeIfPresent([String].self, forKey: .discoverySources) ?? [])
                .compactMap(HeroDiscoverySource.init(rawValue:))
        )
        discoveryURLs = HeroDiscoverySource.validatedURLs(
            try container.decodeIfPresent([String: URL].self, forKey: .discoveryURLs) ?? [:]
        )
        allowsTitleBasedMetadataMatching = try container.decodeIfPresent(
            Bool.self,
            forKey: .allowsTitleBasedMetadataMatching
        ) ?? true
        let repairedLegacyAnimeContamination: Bool
        if LegacyAnimeIdentityRepair.containsAnimeIDs(in: providerIDs),
           let repairedYear = LegacyAnimeIdentityRepair.expectedYear(
               providerIDs: providerIDs,
               kind: kind
           ) {
            repairedLegacyAnimeContamination = true
            providerIDs.removeProviderIDs(
                in: LegacyAnimeIdentityRepair.animeNamespaces
            )
            // Episodes and seasons may inherit a series' external IDs but not its
            // production year.
            if kind == .movie || kind == .series {
                productionYear = repairedYear
            }
        } else {
            repairedLegacyAnimeContamination = false
        }
        metadataProvenance = (try? container.decodeIfPresent(
            MetadataProvenance.self,
            forKey: .metadataProvenance
        )) ?? MetadataProvenance()
        artworkSelections = (try? container.decodeIfPresent(
            [ArtworkSelection].self,
            forKey: .artworkSelections
        )) ?? []
        availability = try container.decodeIfPresent(MediaAvailabilityStatus.self, forKey: .availability)
        if let persistedValidation = try container.decodeIfPresent(
            Bool.self,
            forKey: .locallyValidatedPlayableSource
        ) {
            locallyValidatedPlayableSource = persistedValidation
        } else {
            let guidTail = providerIDs["PlexGuid"]?
                .split(separator: "/").last.map(String.init)
            let isBareDiscoverID = id.allSatisfy(\.isHexDigit)
                && id.contains(where: \.isLetter)
            locallyValidatedPlayableSource =
                !(guidTail == id || (guidTail != nil && isBareDiscoverID))
        }
        downloadProgress = try container.decodeIfPresent(Double.self, forKey: .downloadProgress)
        hasRequestDownloadActivity = try container.decodeIfPresent(Bool.self, forKey: .hasRequestDownloadActivity)
        mediaInfo = try container.decodeIfPresent(MediaSourceMetadata.self, forKey: .mediaInfo)
        filePresentationEvidence = try container.decodeIfPresent(FilePresentationEvidence.self, forKey: .filePresentationEvidence)
        sourceAccountID = try container.decodeIfPresent(String.self, forKey: .sourceAccountID)
        artworkLookupSubject = try container.decodeIfPresent(ArtworkLookupSubject.self, forKey: .artworkLookupSubject)
        artworkSourceAccountIDsByURL = try container.decodeIfPresent(
            [String: String].self,
            forKey: .artworkSourceAccountIDsByURL
        ) ?? [:]
        artworkMetadataSourcesByURL = try container.decodeIfPresent(
            [String: MetadataSource].self,
            forKey: .artworkMetadataSourcesByURL
        ) ?? [:]
        additionalSourceAccountIDs = try container.decodeIfPresent([String].self, forKey: .additionalSourceAccountIDs) ?? []
        scheduledAirDate = try container.decodeIfPresent(Date.self, forKey: .scheduledAirDate)
        scheduledAirDateHasTime = try container.decodeIfPresent(Bool.self, forKey: .scheduledAirDateHasTime) ?? false
        showsScheduledReleaseTime =
            try container.decodeIfPresent(Bool.self, forKey: .showsScheduledReleaseTime) ?? false
        libraryID = try container.decodeIfPresent(String.self, forKey: .libraryID)
        versions = try container.decodeIfPresent([MediaVersion].self, forKey: .versions) ?? []
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        sources = try container.decodeIfPresent([MediaSourceRef].self, forKey: .sources) ?? []
        rejectedSourceIDs = try container.decodeIfPresent(Set<String>.self, forKey: .rejectedSourceIDs) ?? []
        edition = try container.decodeIfPresent(String.self, forKey: .edition)
        isMergedTitle = try container.decodeIfPresent(Bool.self, forKey: .isMergedTitle)
            ?? (sources.count > 1)
        editionOpeningSource = nil
        lastPlayedAt = try container.decodeIfPresent(Date.self, forKey: .lastPlayedAt)
        selectedVersionID = nil
        selectedSourceAccountID = nil
        explicitSourceSelection = false
        if repairedLegacyAnimeContamination {
            ratings.removeAll { $0.source == .anilist }
            if metadataProvenance[.ratings]?.source == .anilist {
                metadataProvenance[.ratings] = nil
            }
        }
    }

    public func artworkReferences(
        for placement: ArtworkPlacement,
        preferringLibrarySelection: Bool = false
    ) -> [ArtworkReference] {
        var references = artworkSelections
            .first(where: { $0.placement == placement })?
            .references ?? []
        let legacy = legacyArtworkURLs(for: placement)
            .filter { metadataArtworkSource(for: $0) == nil }
            .map(ArtworkReference.remote)
        references = libraryArtworkReferences(references)
        if placement == .homeHero || placement == .detailBackdrop {
            if preferringLibrarySelection {
                let primaryLocal = artworkSelections.first { $0.placement == .homeHero }?
                    .references.filter { if case .networkFile = $0 { true } else { false } } ?? []
                let local = references.filter { if case .networkFile = $0 { true } else { false } }
                references = primaryLocal + local + legacy + references
            }
            references = references.filter { reference in
                guard case .networkFile(let network) = reference else { return true }
                guard let dimensions = network.dimensions else { return false }
                return dimensions.aspectRatio <= 3
            }
            let cardsWithTitle = artworkSelections.first { $0.placement == .landscapeCard }?.references ?? []
            references = references.filter { !cardsWithTitle.contains($0) } + references.filter(cardsWithTitle.contains)
        }
        references.append(contentsOf: legacy)
        if placement == .landscapeCard {
            references = references.filter {
                guard case .networkFile(let file) = $0 else { return true }
                guard let dimensions = file.dimensions else { return false }
                return (4.0 / 3.0...3).contains(dimensions.aspectRatio)
            }
        }
        var seen = Set<ArtworkReference>()
        return references.filter { seen.insert($0).inserted }
    }

    public var artworkLookupItem: MediaItem {
        guard kind == .folder, let subject = artworkLookupSubject, subject.isSupported else { return self }
        var copy = self
        copy.artworkLookupSubject = nil
        copy.id = subject.id
        copy.kind = subject.kind
        copy.title = subject.title
        copy.parentTitle = subject.parentTitle
        copy.productionYear = subject.productionYear
        copy.seasonNumber = subject.seasonNumber
        copy.episodeNumber = subject.episodeNumber
        copy.seriesID = subject.seriesID
        copy.providerIDs = subject.providerIDs
        copy.genres = subject.genres
        copy.tags = subject.tags
        copy.allowsTitleBasedMetadataMatching = subject.allowsTitleBasedMetadataMatching
        return copy
    }

    public var supportsExternalArtworkLookup: Bool {
        guard !isPersonalVideo else { return false }
        return switch kind {
        case .folder: artworkLookupSubject?.isSupported == true
        case .mixedLibrary, .collection, .unknown: false
        default: true
        }
    }

    package mutating func fillMissingSeriesArtwork(from series: MediaItem) {
        guard kind == .episode, series.kind == .series, seriesID == series.id else { return }
        if seriesPosterURL == nil { seriesPosterURL = series.libraryArtworkURL(series.posterURL) }
        if fallbackArtworkURL == nil { fallbackArtworkURL = series.libraryArtworkURL(series.backdropURL) }
        if logoURL == nil { logoURL = series.libraryArtworkURL(series.logoURL) }
    }

    public func seriesArtworkReferences(prefersPortrait: Bool = false) -> [ArtworkReference] {
        let local = artworkSelections
            .first(where: { $0.placement == .seriesPoster })?
            .references ?? []
        let urls = prefersPortrait
            ? [seriesPosterURL, fallbackArtworkURL]
            : [fallbackArtworkURL, seriesPosterURL]
        let remote = urls.compactMap(libraryArtworkURL).map(ArtworkReference.remote)
        let sidecars = local.filter { if case .networkFile = $0 { true } else { false } }
        let ordered = prefersPortrait ? local + remote : sidecars + remote + local
        var seen = Set<ArtworkReference>()
        return libraryArtworkReferences(ordered).filter { seen.insert($0).inserted }
    }

    package func featuredArtworkReferences(spoilers: SpoilerSettings, includePoster: Bool = false) -> [ArtworkReference] {
        guard !spoilers.shouldHideThumbnail(for: self) else { return protectedSeriesArtworkReferences() }
        return artworkReferences(for: .homeHero) + (includePoster ? artworkReferences(for: .poster) : [])
    }

    package func protectedSeriesArtworkReferences(prefersPortrait: Bool = false) -> [ArtworkReference] {
        excludingEpisodeStills(from: seriesArtworkReferences(prefersPortrait: prefersPortrait))
    }

    /// A server can label a resized episode still as parent artwork, so compare resource
    /// identities rather than exact URLs.
    package func excludingEpisodeStills(from references: [ArtworkReference]) -> [ArtworkReference] {
        guard kind == .episode, !references.isEmpty else { return references }
        func resource(_ url: URL?) -> URL? {
            guard let url, url.query != nil, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let query = parts.queryItems else { return url }
            let remaining = query.filter { !["width", "height", "maxwidth", "maxheight", "size"].contains($0.name.lowercased()) }
            parts.queryItems = remaining.isEmpty ? nil : remaining
            return parts.url ?? url
        }
        let still = resource(posterURL)
        let backdrop = resource(backdropURL)
        let hero = resource(heroBackdropURL)
        return references.filter { reference in
            guard case .remote(let candidate) = reference else { return true }
            guard let identity = resource(candidate), identity != still else { return false }
            // Plex can use the same series fallback for both parent artwork and the
            // episode backdrop.
            return candidate == fallbackArtworkURL || (identity != backdrop && identity != hero)
        }
    }

    public func libraryArtworkURL(_ url: URL?) -> URL? {
        guard let url, metadataArtworkSource(for: url) == nil else { return nil }
        return url
    }

    public func libraryArtworkReferences(_ references: [ArtworkReference]) -> [ArtworkReference] {
        references.filter {
            guard case .remote(let url) = $0 else { return true }
            return metadataArtworkSource(for: url) == nil
        }
    }

    public func metadataArtworkURLs(for placement: ArtworkPlacement) -> [SourcedValue<URL>] {
        let explicit: [URL] = artworkSelections.first { $0.placement == placement }?.references.compactMap {
            if case .remote(let url) = $0 { return url }
            return nil
        } ?? []
        var seen = Set<URL>()
        return (explicit + legacyArtworkURLs(for: placement)).filter { seen.insert($0).inserted }.compactMap { url in
            metadataArtworkSource(for: url).map { SourcedValue(value: url, source: $0) }
        }
    }

    public func artworkMetadataSource(for url: URL) -> MetadataSource? {
        if !artworkMetadataSourcesByURL.isEmpty,
           let source = artworkMetadataSourcesByURL[SyncURLSanitizer.sanitize(url).absoluteString] {
            return source
        }
        guard !metadataProvenance.isEmpty else { return nil }
        let fields: [(URL?, MetadataField)] = [
            (posterURL, .posterURL), (seriesPosterURL, .posterURL),
            (backdropURL, .backdropURL), (heroBackdropURL, .backdropURL),
            (fallbackArtworkURL, .backdropURL), (logoURL, .logoURL)
        ]
        return fields.compactMap { candidate, field -> MetadataSource? in
            candidate == url ? metadataProvenance[field]?.source : nil
        }.first
    }

    public mutating func recordArtworkMetadataSource(_ source: MetadataSource, for url: URL) {
        artworkMetadataSourcesByURL[SyncURLSanitizer.sanitize(url).absoluteString] = source
    }

    private func metadataArtworkSource(for url: URL) -> MetadataSource? {
        let librarySources: Set<MetadataSource> = [
            .server, .localNFO, .localArtwork, .embedded, .filename, .generated
        ]
        guard let source = artworkMetadataSource(for: url), !librarySources.contains(source) else { return nil }
        return source
    }

    private func legacyArtworkURLs(for placement: ArtworkPlacement) -> [URL] {
        switch placement {
        case .homeHero:
            return [heroBackdropURL, backdropURL, fallbackArtworkURL].compactMap { $0 }
        case .detailBackdrop:
            let parent = fallbackArtworkURL == posterURL ? nil : fallbackArtworkURL
            return [heroBackdropURL, backdropURL, parent].compactMap { $0 }
        case .poster:
            return [posterURL, fallbackArtworkURL].compactMap { $0 }
        case .seriesPoster:
            return [seriesPosterURL, posterURL, fallbackArtworkURL].compactMap { $0 }
        case .logo:
            return [logoURL].compactMap { $0 }
        case .episodeThumbnail:
            return [posterURL, backdropURL].compactMap { $0 }
        case .seasonPoster:
            return [posterURL, seriesPosterURL].compactMap { $0 }
        case .seasonBanner, .banner:
            return []
        default:
            return []
        }
    }

    package func belongsToHomeAccounts(_ ids: Set<String>, allowingUntagged: Bool = false) -> Bool {
        (sourceAccountID.map(ids.contains) ?? allowingUntagged)
            && (selectedSourceAccountID.map(ids.contains) ?? true)
            && additionalSourceAccountIDs.allSatisfy(ids.contains)
            && sources.allSatisfy { ids.contains($0.accountID) }
            && artworkSourceAccountIDsByURL.values.allSatisfy(ids.contains)
            && versions.allSatisfy { $0.sourceAccountID.map(ids.contains) ?? true }
    }

    public func taggingSource(_ accountID: String) -> MediaItem {
        var copy = self
        if let sourceAccountID, sourceAccountID != accountID {
            copy.isServerWatchHistoryMember = false
            copy.usesPlaybackOriginForHistory = false
        }
        copy.sourceAccountID = accountID
        copy.recordArtworkSource(
            accountID: accountID,
            for: copy.remoteArtworkURLs
        )
        return copy
    }

    public func artworkSourceAccountID(for url: URL) -> String? {
        artworkSourceAccountIDsByURL[
            SyncURLSanitizer.sanitize(url).absoluteString
        ]
    }

    public mutating func recordArtworkSource(
        accountID: String,
        for urls: some Sequence<URL>
    ) {
        for url in urls {
            artworkSourceAccountIDsByURL[
                SyncURLSanitizer.sanitize(url).absoluteString
            ] = accountID
        }
    }

    public func taggingArtworkSource(_ accountID: String) -> MediaItem {
        var copy = self
        copy.recordArtworkSource(
            accountID: accountID,
            for: copy.remoteArtworkURLs
        )
        return copy
    }

    var remoteArtworkURLs: [URL] {
        let direct = [
            posterURL,
            seriesPosterURL,
            backdropURL,
            heroBackdropURL,
            fallbackArtworkURL,
            logoURL
        ].compactMap { $0 }
        let selected = artworkSelections.flatMap(\.references).compactMap {
            reference -> URL? in
            guard case .remote(let url) = reference else { return nil }
            return url
        }
        return direct + selected + people.compactMap(\.imageURL)
    }

    public func taggingLibrary(_ libraryID: String?) -> MediaItem {
        guard let libraryID else { return self }
        var copy = self
        copy.libraryID = libraryID
        return copy
    }

    public var homeVisibilityLibraryKeys: Set<String> {
        var keys = Set<String>()
        for source in sources {
            if let libraryID = source.libraryID {
                keys.insert("\(source.accountID):\(libraryID)")
            }
        }
        if let libraryID, let accountID = sourceAccountID {
            keys.insert("\(accountID):\(libraryID)")
        }
        return keys
    }

    public func isVisibleOnHome(isLibraryVisible: (String) -> Bool) -> Bool {
        var hasAnyKey = false
        for source in sources {
            guard let libraryID = source.libraryID else { continue }
            hasAnyKey = true
            if isLibraryVisible("\(source.accountID):\(libraryID)") { return true }
        }
        if let libraryID, let accountID = sourceAccountID {
            hasAnyKey = true
            if isLibraryVisible("\(accountID):\(libraryID)") { return true }
        }
        return !hasAnyKey
    }

    public func selectingVersion(_ versionID: String?) -> MediaItem {
        var copy = self
        copy.selectedVersionID = versionID
        if versionID == nil { copy.explicitVersionSelection = false }
        return copy
    }

    public var selectedVersion: MediaVersion? {
        guard let selectedVersionID else { return nil }
        return versions.first { $0.id == selectedVersionID }
    }

    public var hasMultipleVersions: Bool { versions.count > 1 }

    public var hasMultipleSources: Bool {
        Set(sources.map(\.accountID)).count > 1
    }

    public func source(forAccountID accountID: String) -> MediaSourceRef? {
        sources.first { $0.accountID == accountID }
    }

    public var selectedSource: MediaSourceRef? {
        if let selectedSourceAccountID, let match = source(forAccountID: selectedSourceAccountID) {
            return match
        }
        return sources.first
    }

    public func selectingSource(_ source: MediaSourceRef, versionID: String? = nil, explicit: Bool = false) -> MediaItem {
        if let sourceKind = source.kind, sourceKind != kind {
            return self
        }
        var copy = self
        let sameItem = source.accountID == sourceAccountID && source.itemID == id
        if !sameItem {
            copy.isServerWatchHistoryMember = false
            copy.usesPlaybackOriginForHistory = false
        }
        copy.libraryID = sameItem ? (libraryID ?? source.libraryID) : source.libraryID
        copy.id = source.itemID
        copy.sourceAccountID = source.accountID
        copy.selectedSourceAccountID = source.accountID
        copy.locallyValidatedPlayableSource = true
        copy.explicitSourceSelection = explicit
        if copy.editionOpeningSource?.matches(copy) != true {
            copy.editionOpeningSource = nil
        }
        copy.edition = source.edition
            ?? source.versions.compactMap(\.edition).first
            ?? ((id == source.itemID && sourceAccountID == source.accountID) ? edition : nil)
        // Home and Search references can report membership without listing versions.
        // Treating an empty list as authoritative discards the remembered version choice.
        if !source.versions.isEmpty {
            copy.versions = source.versions.map { version in
                var providerVersion = version
                if let id = version.playbackMediaSourceID { providerVersion.id = id }
                return providerVersion
            }
        }
        copy.resumePosition = source.resumePosition
        copy.playedPercentage = source.playedPercentage
        copy.unwatchedEpisodeCount = source.unwatchedEpisodeCount
        copy.isPlayed = source.isPlayed
        copy.hasBeenPlayed = source.hasBeenPlayed
        copy.isFavorite = source.isFavorite
        copy.lastPlayedAt = source.lastPlayedAt
        if let versionID,
           let selected = source.selectableVersions.first(where: {
               $0.id == versionID || $0.playbackMediaSourceID == versionID
           }) {
            copy.selectedVersionID = selected.playbackMediaSourceID
            copy.explicitVersionSelection = explicit
            if let metadata = selected.sourceMetadata { copy.mediaInfo = metadata }
        } else {
            copy.selectedVersionID = nil
            copy.explicitVersionSelection = false
        }
        if explicit, !copy.sources.contains(where: { $0.id == source.id }) {
            var selected = source
            selected.kind = kind
            copy.sources.append(selected)
        }
        return copy
    }

    public static func retargetedForPlayback(
        item: MediaItem,
        sources: [MediaSourceRef],
        activeAccountID: String?,
        versionID: String?,
        explicit: Bool = false
    ) -> MediaItem {
        var routed = routedForPlayback(item: item, sources: sources, activeAccountID: activeAccountID, versionID: versionID, explicit: explicit)
        if item.usesPlaybackOriginForHistory {
            routed.resumePosition = item.resumePosition
            return routed
        }
        return routed.reconcilingPlaybackResume(acrossSources: sources)
    }

    private static func routedForPlayback(
        item: MediaItem,
        sources: [MediaSourceRef],
        activeAccountID: String?,
        versionID: String?,
        explicit: Bool
    ) -> MediaItem {
        let compatible = MediaSourceRef.retainingKindCompatible(
            sources,
            itemKind: item.kind,
            selfIDs: Set([item.sourceAccountID.map { "\($0):\(item.id)" }].compactMap { $0 })
        )
        let candidates = sources.filter {
            ($0.kind == nil || $0.kind == item.kind)
                && (activeAccountID == nil || $0.accountID == activeAccountID)
        }.flatMap { source -> [MediaVersion] in
            if source.versions.isEmpty,
               source.itemID == item.id, source.accountID == item.sourceAccountID {
                return item.versions.map {
                    $0.qualified(accountID: source.accountID, itemID: source.itemID, edition: item.edition)
                }
            }
            return source.selectableVersions
        }.filter {
            activeAccountID == nil || $0.sourceAccountID == activeAccountID
        }
        let version = versionID.flatMap { id -> MediaVersion? in
            if let exact = candidates.first(where: { $0.id == id }) { return exact }
            let legacy = candidates.filter {
                $0.playbackMediaSourceID == id
                    || ($0.playbackMediaSourceID == nil && $0.sourceItemID.map { "synth:\($0)" } == id)
            }
            guard Set(legacy.map(\.id)).count == 1 else { return nil }
            return legacy.first
        }
        if let version,
           let backingID = version.sourceItemID,
           let backingAccountID = version.sourceAccountID {
            let isExplicit = explicit || item.editionOpeningSource == MediaItemSourceIdentity(
                accountID: backingAccountID, itemID: backingID
            )
            if var backingSource = sources.first(where: {
                $0.accountID == backingAccountID && $0.itemID == backingID
            }) {
                guard backingSource.kind == nil || backingSource.kind == item.kind else { return item }
                if !backingSource.selectableVersions.contains(where: { $0.id == version.id }) {
                    backingSource.versions.append(version)
                }
                return item.selectingSource(backingSource, versionID: version.id, explicit: isExplicit)
            }
            let fallback = MediaSourceRef(
                accountID: backingAccountID,
                itemID: backingID,
                kind: item.kind,
                versions: [version],
                edition: version.edition
            )
            return item.selectingSource(fallback, versionID: version.id, explicit: isExplicit)
        }
        if let activeAccountID,
           let primary = compatible.first(where: {
               $0.accountID == activeAccountID && $0.itemID == item.id
           }) ?? compatible.first(where: { $0.accountID == activeAccountID })
                ?? sources.first(where: { $0.accountID == activeAccountID && $0.kind == nil }) {
            return item.selectingSource(
                primary, versionID: nil,
                explicit: explicit || item.editionOpeningSource == MediaItemSourceIdentity(
                    accountID: primary.accountID, itemID: primary.itemID
                )
            )
        }
        let copy = item.selectingVersion(
            versionID.flatMap { id in item.versions.first(where: { $0.id == id })?.playbackMediaSourceID }
        )
        if explicit || item.editionOpeningSource?.matches(item) == true,
           let account = copy.sourceAccountID {
            let own = MediaSourceRef(
                accountID: account, itemID: copy.id, libraryID: copy.libraryID,
                kind: copy.kind, versions: copy.versions, edition: copy.edition,
                resumePosition: copy.resumePosition, playedPercentage: copy.playedPercentage,
                unwatchedEpisodeCount: copy.unwatchedEpisodeCount,
                isPlayed: copy.isPlayed, hasBeenPlayed: copy.hasBeenPlayed,
                isFavorite: copy.isFavorite, lastPlayedAt: copy.lastPlayedAt
            )
            return copy.selectingSource(own, versionID: copy.selectedVersionID, explicit: true)
        }
        return copy
    }

    func reconcilingPlaybackResume(acrossSources sources: [MediaSourceRef]) -> MediaItem {
        let compatible = sources.filter { $0.kind == nil || $0.kind == kind }
        guard !compatible.isEmpty else { return self }
        var copy = self
        copy.resumePosition = MediaItemMerger.playbackResumePosition(from: compatible)
        return copy
    }

    public var subtitle: String? {  // l10n:content — "S"/"E" abbreviations are hand-built formatting, not copy; parentTitle/year are content
        if let season = seasonNumber, let episode = episodeNumber {
            return "S\(season) · E\(episode)"
        }
        if let parentTitle { return parentTitle }
        if let productionYear { return String(productionYear) }
        return nil
    }

    public var releaseDateLabel: String? {  // l10n:content — date-format output, already locale-aware
        MediaItem.releaseDateLabel(for: releaseDate)
    }

    public static func releaseDateLabel(for date: Date?) -> String? {  // l10n:content — date-format output, already locale-aware
        guard let date else { return nil }
        return date.formatted(
            Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)
        )
    }

    public static func calendarDayReleaseDate(from raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              trimmed.count >= 10
        else { return nil }
        return try? calendarDayStyle.parse(String(trimmed.prefix(10)))
    }

    private static let calendarDayStyle = Date.ISO8601FormatStyle(
        dateSeparator: .dash,
        timeZone: .gmt
    ).year().month().day()

    /// Jellyfin sends date-only premieres as server-local midnight converted to UTC. Round only
    /// these dates, never actual broadcast times; noon ties favor UTC+12.
    public static func calendarDayReleaseDate(snapping instant: Date?) -> Date? {
        guard let instant else { return nil }
        let day: TimeInterval = 24 * 60 * 60
        let seconds = instant.timeIntervalSince1970
        let dayStart = (seconds / day).rounded(.down) * day
        return Date(
            timeIntervalSince1970: (seconds - dayStart) >= day / 2 ? dayStart + day : dayStart
        )
    }

    public var seasonEpisodeLabel: String? {  // l10n:content — "S"/"E" abbreviations are hand-built formatting, not copy
        guard let season = seasonNumber, let episode = episodeNumber else { return nil }
        return "S\(season) E\(episode)"
    }

    public var cast: [MediaPerson] {
        people.filter(\.isCast)
    }

    public var tagline: String? {
        taglines.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

public struct MediaLibrary: Codable, Hashable, Identifiable, Sendable {
    public enum SynthesizedName: String, Codable, Hashable, Sendable {
        case movies, tvShows, anime, browseFiles, collections, generic

        public var title: LocalizedStringResource {
            switch self {
            case .movies:  return "Movies"
            case .tvShows: return "TV Shows"
            case .anime:   return "Anime"
            case .browseFiles: return "Browse Files"
            case .collections: return "Collections"
            case .generic: return "Library"
            }
        }
    }

    public var id: String
    public var title: String  // l10n:content — library name from the server; see synthesizedName
    public var synthesizedName: SynthesizedName?
    public var collectionSourceTitle: String?

    public var isServerCollectionDirectory: Bool {
        kind == .collection && synthesizedName == .collections && collectionSourceTitle == nil
    }

    public var supportsUpcomingReleases: Bool {
        !isMusic && [.movie, .series, .mixedLibrary, .folder, .unknown].contains(kind)
    }

    public var localizedTitle: LocalizedStringResource? {
        if synthesizedName == .collections, let collectionSourceTitle {
            return "Collections in \(collectionSourceTitle)"
        }
        return synthesizedName?.title
    }
    public var kind: MediaItemKind
    public var imageURL: URL?

    public var hasCollections: Bool?

    public var isMusic: Bool

    public var sourceAccountID: String?

    public var additionalSourceAccountIDs: [String]

    public var sourceContainerIDByAccount: [String: String]

    public init(
        id: String,
        title: String,  // l10n:content — library name from the server; see synthesizedName
        kind: MediaItemKind,
        synthesizedName: SynthesizedName? = nil,
        collectionSourceTitle: String? = nil,
        imageURL: URL? = nil,
        hasCollections: Bool? = nil,
        isMusic: Bool = false,
        sourceAccountID: String? = nil,
        additionalSourceAccountIDs: [String] = [],
        sourceContainerIDByAccount: [String: String] = [:]
    ) {
        self.id = id
        self.title = title
        self.synthesizedName = synthesizedName
        self.collectionSourceTitle = collectionSourceTitle
        self.kind = kind
        self.imageURL = imageURL
        self.hasCollections = hasCollections
        self.isMusic = isMusic
        self.sourceAccountID = sourceAccountID
        self.additionalSourceAccountIDs = additionalSourceAccountIDs
        self.sourceContainerIDByAccount = sourceContainerIDByAccount
        if let sourceAccountID, self.sourceContainerIDByAccount[sourceAccountID] == nil {
            self.sourceContainerIDByAccount[sourceAccountID] = id
        }
    }

    public var allSourceAccountIDs: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for accountID in (sourceAccountID.map { [$0] } ?? []) + additionalSourceAccountIDs
        where seen.insert(accountID).inserted {
            result.append(accountID)
        }
        return result
    }

    public func containerID(forSourceAccountID accountID: String) -> String? {
        if let mapped = sourceContainerIDByAccount[accountID] { return mapped }
        if sourceAccountID == accountID { return id }
        return nil
    }

    public func taggingSource(_ accountID: String) -> MediaLibrary {
        var copy = self
        copy.sourceAccountID = accountID
        copy.sourceContainerIDByAccount[accountID] = id
        return copy
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, kind, imageURL, isMusic, sourceAccountID
        case additionalSourceAccountIDs, sourceContainerIDByAccount
        case synthesizedName, collectionSourceTitle, hasCollections
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        synthesizedName = try container.decodeIfPresent(SynthesizedName.self, forKey: .synthesizedName)
        collectionSourceTitle = try container.decodeIfPresent(String.self, forKey: .collectionSourceTitle)
        kind = try container.decode(MediaItemKind.self, forKey: .kind)
        imageURL = try container.decodeIfPresent(URL.self, forKey: .imageURL)
        hasCollections = try container.decodeIfPresent(Bool.self, forKey: .hasCollections)
        isMusic = try container.decodeIfPresent(Bool.self, forKey: .isMusic) ?? false
        sourceAccountID = try container.decodeIfPresent(String.self, forKey: .sourceAccountID)
        additionalSourceAccountIDs = try container.decodeIfPresent([String].self, forKey: .additionalSourceAccountIDs) ?? []
        sourceContainerIDByAccount = try container.decodeIfPresent([String: String].self, forKey: .sourceContainerIDByAccount) ?? [:]
        if let sourceAccountID, sourceContainerIDByAccount[sourceAccountID] == nil {
            sourceContainerIDByAccount[sourceAccountID] = id
        }
    }
}
