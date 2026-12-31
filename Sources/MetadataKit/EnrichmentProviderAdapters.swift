import Foundation
import CoreModels
import CoreNetworking

func requestsBackdrop(_ missing: Set<MetadataField>) -> Bool {
    missing.contains(.backdropURL) || missing.contains(.homeHero) || missing.contains(.detailBackdrop)
}

// MARK: - Generic single-URL artwork adapter

public struct ArtworkEnrichmentAdapter: MetadataEnrichmentProvider {
    public let id: MetadataSource
    public let capabilities: Set<MetadataCapability>
    public let policy: ProviderPolicy
    private let provider: any ArtworkProvider

    public init(
        id: MetadataSource,
        capabilities: Set<MetadataCapability>,
        policy: ProviderPolicy = ProviderPolicy(),
        provider: any ArtworkProvider
    ) {
        self.id = id
        self.capabilities = capabilities
        self.policy = policy
        self.provider = provider
    }

    public func enrich(_ query: MetadataQuery, missing: Set<MetadataField>) async -> MetadataEnrichment {
        var out = MetadataEnrichment()
        if capabilities.contains(.poster), missing.contains(.posterURL),
           let url = await provider.artworkURL(.poster, for: query) {
            out.posterURL = SourcedValue(value: url, source: id)
        }
        if capabilities.contains(.backdrop), requestsBackdrop(missing),
           let url = await provider.artworkURL(.hero, for: query) {
            out.backdropCandidates = [SourcedValue(value: url, source: id)]
        }
        if capabilities.contains(.logo), missing.contains(.logoURL),
           let url = await provider.artworkURL(.logo, for: query) {
            out.logoURL = SourcedValue(value: url, source: id)
        }
        if capabilities.contains(.episodeStill), missing.contains(.episodeThumbnail),
           let url = await provider.artworkURL(.thumbnail, for: query) {
            out.episodeStillURL = SourcedValue(value: url, source: id)
        }
        return out
    }
}

// MARK: - TheTVDB (canonical: ids, text, poster, backdrop)

public protocol TVDBEnriching: Sendable {
    func resolve(byTVDBID id: String, isMovie: Bool) async -> TVDBMetadata?
    func resolve(titles: [String], year: Int?, isMovie: Bool, episodeHints: [SeriesEpisodeHint]) async -> TVDBMetadata?
    func resolve(byTVDBID id: String, isMovie: Bool, language: String) async -> TVDBMetadata?
    func resolve(titles: [String], year: Int?, isMovie: Bool, episodeHints: [SeriesEpisodeHint], language: String) async -> TVDBMetadata?
    func backdropURL(title: String, year: Int?, isMovie: Bool, tvdbID: String?) async -> URL?  // l10n:content — media title used as a TheTVDB lookup key
    func nextAired(byTVDBID id: String) async -> ProviderNextEpisode?
    func upcomingEpisodes(byTVDBID id: String, limit: Int) async -> TVDBUpcomingSchedule?
    func scheduledEpisodes(byTVDBID id: String, from start: Date, limit: Int) async -> TVDBUpcomingSchedule?
}

public extension TVDBEnriching {
    func resolve(byTVDBID id: String, isMovie: Bool, language: String) async -> TVDBMetadata? {
        guard LanguageMatch.matches(language, "en") else { return nil }
        return await resolve(byTVDBID: id, isMovie: isMovie)
    }

    func resolve(titles: [String], year: Int?, isMovie: Bool, episodeHints: [SeriesEpisodeHint], language: String) async -> TVDBMetadata? {
        guard LanguageMatch.matches(language, "en") else { return nil }
        return await resolve(titles: titles, year: year, isMovie: isMovie, episodeHints: episodeHints)
    }

    func scheduledEpisodes(byTVDBID id: String, from start: Date, limit: Int) async -> TVDBUpcomingSchedule? {
        await upcomingEpisodes(byTVDBID: id, limit: limit)
    }
}

extension TVDBClient: TVDBEnriching {
    public func resolve(byTVDBID id: String, isMovie: Bool) async -> TVDBMetadata? {
        await resolve(byTVDBID: id, isMovie: isMovie, language: "en")
    }

    public func resolve(titles: [String], year: Int?, isMovie: Bool, episodeHints: [SeriesEpisodeHint]) async -> TVDBMetadata? {
        await resolve(titles: titles, year: year, isMovie: isMovie, episodeHints: episodeHints, language: "en")
    }
}

public struct TVDBEnrichmentProvider: MetadataEnrichmentProvider {
    public let id: MetadataSource = .tvdb
    public let capabilities: Set<MetadataCapability> = [.externalIDs, .canonicalText, .poster, .backdrop, .nextAiringEpisode]
    public let policy: ProviderPolicy
    private let client: any TVDBEnriching

    public init(
        client: any TVDBEnriching,
        policy: ProviderPolicy = ProviderPolicy(version: 5)
    ) {
        self.client = client
        self.policy = policy
    }

    public func enrich(_ query: MetadataQuery, missing: Set<MetadataField>) async -> MetadataEnrichment {
        guard query.contentType != .music else { return MetadataEnrichment() }
        let isMovie = !query.isTV
        let knownTVDB = query.providerIDs.providerID(.tvdb).flatMap { $0.isEmpty ? nil : $0 }

        let wantsResolveFields = missing.contains(.title) || missing.contains(.overview)
            || missing.contains(.genres) || missing.contains(.posterURL) || requestsBackdrop(missing)
            || missing.contains { $0.rawValue.hasPrefix("providerID.") }

        var out = MetadataEnrichment()
        var meta: TVDBMetadata?
        if wantsResolveFields {
            if let known = knownTVDB, let byID = await client.resolve(byTVDBID: known, isMovie: isMovie, language: query.metadataLanguage) {
                meta = byID
            } else if knownTVDB == nil {
                meta = await client.resolve(
                    titles: query.titleAlternates + [query.title],
                    year: query.year,
                    isMovie: isMovie,
                    episodeHints: query.episodeHints,
                    language: query.metadataLanguage
                )
            }
        }

        if let meta {
            let sourceURL = Self.sourceURL(tvdbID: meta.tvdbID, isMovie: isMovie)
            if let t = meta.tvdbID, !t.isEmpty {
                out.externalIDs["Tvdb"] = SourcedValue(value: t, source: .tvdb, sourceURL: sourceURL)
            }
            if let i = meta.imdbID, !i.isEmpty {
                out.externalIDs["Imdb"] = SourcedValue(value: i, source: .tvdb, sourceURL: sourceURL)
            }
            if let m = meta.tmdbID, !m.isEmpty {
                out.externalIDs["Tmdb"] = SourcedValue(value: m, source: .tvdb, sourceURL: sourceURL)
            }
            if missing.contains(.title), let title = meta.title, !title.isEmpty {
                out.title = SourcedValue(value: title, source: .tvdb, sourceURL: sourceURL)
            }
            if missing.contains(.overview), let overview = meta.overview, !overview.isEmpty {
                out.overview = SourcedValue(value: overview, source: .tvdb, sourceURL: sourceURL)
            }
            if missing.contains(.genres), !meta.genres.isEmpty {
                out.genres = SourcedValue(value: meta.genres, source: .tvdb, sourceURL: sourceURL)
            }
            if missing.contains(.posterURL), let poster = meta.posterURL {
                out.posterURL = SourcedValue(value: poster, source: .tvdb, sourceURL: sourceURL)
            }
            if requestsBackdrop(missing),
               let backdrop = await client.backdropURL(
                   title: meta.title ?? query.title, year: meta.year ?? query.year,
                   isMovie: isMovie, tvdbID: meta.tvdbID
               ) {
                out.backdropCandidates = [SourcedValue(value: backdrop, source: .tvdb, sourceURL: sourceURL)]
            }
        }

        if missing.contains(.nextAiringEpisode), query.isTV,
           let tvdbID = meta?.tvdbID ?? knownTVDB {
            let identity = MediaIdentity.external(source: "tvdb", value: tvdbID)
            let now = Date()
            let schedule: TVDBUpcomingSchedule?
            if let start = query.scheduleStartDate {
                schedule = await client.scheduledEpisodes(byTVDBID: tvdbID, from: start, limit: .max)
                out.calendarScheduleAvailable = schedule != nil
                out.calendarScheduleComplete = schedule != nil
            } else {
                schedule = await client.upcomingEpisodes(byTVDBID: tvdbID, limit: 24)
            }
            if let schedule,
               query.scheduleStartDate != nil || !schedule.episodes.isEmpty {
                let mapped = schedule.episodes.map {
                    $0.upcomingEpisode(seriesIdentity: identity, source: .tvdb, refreshedAt: now)
                }
                out.upcomingEpisodes = mapped
                out.upcomingEpisode = mapped.first
                out.cadence = schedule.cadence
            } else if query.scheduleStartDate == nil, let next = await client.nextAired(byTVDBID: tvdbID) {
                out.upcomingEpisode = next.upcomingEpisode(
                    seriesIdentity: identity,
                    source: .tvdb,
                    refreshedAt: now
                )
            }
        }
        return out
    }

    static func sourceURL(tvdbID: String?, isMovie: Bool) -> URL? {
        guard let tvdbID, !tvdbID.isEmpty else { return nil }
        return URL(string: "https://api4.thetvdb.com/v4/\(isMovie ? "movies" : "series")/\(tvdbID)/extended")
    }
}

// MARK: - TMDb (primary artwork: poster, backdrop candidate set, logo, still)

public protocol TMDbEnriching: Sendable {
    var isEnabled: Bool { get }
    func backdropURLs(for query: MetadataQuery, limit: Int) async -> [URL]
    func artworkURL(_ kind: ArtworkKind, for query: MetadataQuery) async -> URL?
    func cast(for query: MetadataQuery, limit: Int) async -> [MediaPerson]
    func detailMetadata(for query: MetadataQuery, missing: Set<MetadataField>) async throws -> MetadataEnrichment
}

extension TMDbMetadataProvider: TMDbEnriching {}

public struct TMDbEnrichmentProvider: MetadataEnrichmentProvider {
    public let id: MetadataSource = .tmdb
    public let capabilities: Set<MetadataCapability> = [.poster, .backdrop, .logo, .episodeStill, .cast, .canonicalText, .tagline]
    public let policy: ProviderPolicy
    private let provider: any TMDbEnriching
    private let backdropLimit: Int

    public init(
        provider: any TMDbEnriching,
        backdropLimit: Int = 4,
        policy: ProviderPolicy = ProviderPolicy(version: 6)
    ) {
        self.provider = provider
        self.backdropLimit = backdropLimit
        self.policy = policy
    }

    public func enrich(_ query: MetadataQuery, missing: Set<MetadataField>) async -> MetadataEnrichment {
        await enrichReporting(query, missing: missing).enrichment
    }

    public func enrichReporting(_ query: MetadataQuery, missing: Set<MetadataField>) async -> ProviderResponse {
        guard provider.isEnabled else { return ProviderResponse(enrichment: MetadataEnrichment(), health: .empty) }
        var out = MetadataEnrichment()
        if requestsBackdrop(missing) {
            let urls = await provider.backdropURLs(for: query, limit: backdropLimit)
            out.backdropCandidates = urls.map { SourcedValue(value: $0, source: .tmdb) }
        }
        if missing.contains(.posterURL), let url = await provider.artworkURL(.poster, for: query) {
            out.posterURL = SourcedValue(value: url, source: .tmdb)
        }
        if missing.contains(.logoURL), let url = await provider.artworkURL(.logo, for: query) {
            out.logoURL = SourcedValue(value: url, source: .tmdb)
        }
        if missing.contains(.episodeThumbnail), let url = await provider.artworkURL(.thumbnail, for: query) {
            out.episodeStillURL = SourcedValue(value: url, source: .tmdb)
        }
        let detailFields = missing.intersection([
            .title, .cast, .directors, .writers, .producers, .composers, .studios, .genres, .overview, .taglines,
            .originalLanguage, .seriesStatus, .catalogSeasonCount, .catalogEpisodeCount
        ])
        if !detailFields.isEmpty {
            do {
                out.fillMissing(from: try await provider.detailMetadata(for: query, missing: detailFields))
            } catch {
                let failure: ProviderFailureKind
                switch error {
                case MetadataDiscoveryHTTPError.status(401, _), MetadataDiscoveryHTTPError.status(403, _):
                    failure = .unauthorized
                case MetadataDiscoveryHTTPError.status(429, let retryAfter):
                    failure = .rateLimited(retryAfter: retryAfter)
                default: failure = .transient
                }
                if !Task.isCancelled {
                    PlozzLog.networking.error("TMDB detail enrichment failed; retaining available metadata.")
                }
                return ProviderResponse(enrichment: out, health: .failure(failure))
            }
        }
        return ProviderResponse(enrichment: out, health: out.isEmpty ? .empty : .ok)
    }
}

// MARK: - AniList (anime ids, score, poster, banner)

public protocol AniListEnriching: Sendable {
    func fetchMedia(for query: MetadataQuery) async -> AniListArtworkProvider.Media?
}

extension AniListArtworkProvider: AniListEnriching {}

public struct AniListEnrichmentProvider: MetadataEnrichmentProvider {
    public let id: MetadataSource = .anilist
    public let capabilities: Set<MetadataCapability> = [.externalIDs, .score, .poster, .banner, .backdrop, .nextAiringEpisode]
    public let policy: ProviderPolicy
    private let client: any AniListEnriching

    public init(client: any AniListEnriching, policy: ProviderPolicy = ProviderPolicy()) {
        self.client = client
        self.policy = policy
    }

    public func enrich(_ query: MetadataQuery, missing: Set<MetadataField>) async -> MetadataEnrichment {
        guard query.contentType == .anime else { return MetadataEnrichment() }
        var out = MetadataEnrichment()
        let response = await client.fetchMedia(for: query)
        guard !Task.isCancelled else { return out }
        guard let media = response else {
            if missing.contains(.nextAiringEpisode), query.scheduleStartDate != nil {
                out.calendarScheduleAvailable = false
            }
            return out
        }
        if query.scheduleStartDate != nil, media.contradictsSeries(query) {
            PlozzLog.networking.debug("AniList calendar rejected a conflicting series title and year.")
            out.calendarScheduleNotFound = true
            return out
        }
        let sourceURL = media.id.flatMap { URL(string: "https://anilist.co/anime/\($0)") }
        if let anilist = media.id {
            out.externalIDs["AniList"] = SourcedValue(value: String(anilist), source: .anilist, sourceURL: sourceURL)
        }
        if let mal = media.idMal {
            out.externalIDs["Mal"] = SourcedValue(value: String(mal), source: .anilist, sourceURL: sourceURL)
        }
        if let score = media.averageScore {
            out.score = SourcedValue(value: Double(score) / 10.0, source: .anilist, sourceURL: sourceURL)
        }
        if missing.contains(.posterURL), let raw = media.coverImage?.extraLarge ?? media.coverImage?.large,
           let url = URL(string: raw) {
            out.posterURL = SourcedValue(value: url, source: .anilist, sourceURL: sourceURL)
        }
        if let banner = media.bannerImage, let url = URL(string: banner) {
            out.bannerURL = SourcedValue(value: url, source: .anilist, sourceURL: sourceURL)
            if requestsBackdrop(missing) {
                out.backdropCandidates = [SourcedValue(value: url, source: .anilist, sourceURL: sourceURL)]
            }
        }
        guard missing.contains(.nextAiringEpisode), let anilistID = media.id else { return out }
        if query.scheduleStartDate != nil { out.calendarScheduleAvailable = true }
        do {
            out.upcomingEpisode = try await nextEpisode(
                for: media, id: anilistID, calendarStart: query.scheduleStartDate
            )
        } catch is CancellationError {
            return MetadataEnrichment()
        } catch {
            out.calendarScheduleAvailable = false
        }
        return out
    }

    private func nextEpisode(
        for media: AniListArtworkProvider.Media, id anilistID: Int, calendarStart: Date?
    ) async throws -> UpcomingEpisode? {
        var schedule = media.nextAiringEpisode
        var mediaID = anilistID
        if let start = calendarStart, schedule == nil {
            var current = media
            var visited = Set([anilistID])
            let maximumHops = 3
            for hop in 1...maximumHops {
                try Task.checkCancellation()
                guard let sequels = current.relations?.series("SEQUEL"), sequels.count == 1,
                      let sequel = sequels.first, visited.insert(sequel.id).inserted else { return nil }
                if let airing = sequel.nextAiringEpisode {
                    guard sequel.status == "RELEASING" || sequel.status == "NOT_YET_RELEASED" else { return nil }
                    schedule = airing
                    mediaID = sequel.id
                    break
                }
                guard sequel.status == "FINISHED", hop < maximumHops else { return nil }
                let next = MetadataQuery(
                    contentType: .anime, kind: .series, title: "", alternateTitle: nil, year: nil,
                    seasonNumber: nil, episodeNumber: nil, animeIDs: AnimeIDs(anilist: sequel.id),
                    providerIDs: ["AniList": String(sequel.id)], scheduleStartDate: start
                )
                let response = await client.fetchMedia(for: next)
                try Task.checkCancellation()
                guard let linked = response, linked.id == sequel.id else {
                    throw AppError.invalidResponse
                }
                current = linked
            }
        }
        guard let schedule, let airingAt = schedule.airingAt else { return nil }
        let returning = calendarStart != nil
            && (mediaID != anilistID || media.relations?.series("PREQUEL").isEmpty == false)
        var episode = UpcomingEpisode(
            seriesIdentity: .external(source: "anilist", value: String(anilistID)),
            episodeNumber: returning ? schedule.episode : nil,
            absoluteEpisodeNumber: returning ? nil : schedule.episode,
            airDate: Date(timeIntervalSince1970: TimeInterval(airingAt)),
            datePrecision: .dateAndTime,
            source: .anilist,
            sourceURL: URL(string: "https://anilist.co/anime/\(mediaID)"),
            refreshedAt: Date()
        )
        if calendarStart != nil, let id = schedule.id, id > 0 { episode.aniListAiringID = id }
        return episode
    }
}
