import CoreModels
import CoreNetworking
import Foundation

extension TMDbAccess {
    var metadataAPIBaseURL: URL {
        switch self {
        case .proxy(let baseURL): return baseURL
        case .directToken, .userToken, .disabled: return URL(string: "https://api.themoviedb.org")!
        }
    }

    var metadataAuthorizationHeaders: [String: String] {
        switch self {
        case .directToken(let token), .userToken(let token):
            return ["Authorization": "Bearer \(token)"]
        case .proxy, .disabled:
            return [:]
        }
    }
}

/// TMDb-backed artwork (backdrops, posters, logos, per-episode stills) reached via
/// the optional ``TMDbAccess`` (application token, proxy, or user-supplied token).
///
/// Plozz ships application authentication where configured; a proxy and BYOK are
/// optional alternatives. JSON metadata calls go through `access`; image bytes
/// come directly from TMDb's CDN. Other providers remain available without TMDb.
public struct TMDbMetadataProvider: ArtworkProvider {
    public let id = "tmdb"
    private let access: TMDbAccess
    private let detailHTTP: MetadataDiscoveryHTTPClient
    private let imagesRequest: @Sendable (URL, [String: String]) async -> ImagesResponse?

    /// API host: the proxy base (which forwards to TMDb, injecting the key) or
    /// TMDb directly when a local token is configured.
    private var apiBase: String {
        let raw = access.metadataAPIBaseURL.absoluteString
        return raw.hasSuffix("/") ? String(raw.dropLast()) : raw
    }

    private let imageBase = "https://image.tmdb.org/t/p"

    /// Auth header for the JSON API: a v4 bearer in direct-token / user BYOK mode;
    /// none in proxy mode (the proxy injects the key server-side).
    private var authHeaders: [String: String] {
        access.metadataAuthorizationHeaders
    }

    public init(access: TMDbAccess, detailHTTP: MetadataDiscoveryHTTPClient = MetadataDiscoveryHTTPClient()) {
        self.init(access: access, detailHTTP: detailHTTP, imagesRequest: { url, headers in
            await MetadataHTTP.get(ImagesResponse.self, url: url, headers: headers)
        })
    }

    init(
        access: TMDbAccess,
        detailHTTP: MetadataDiscoveryHTTPClient = MetadataDiscoveryHTTPClient(),
        imagesRequest: @escaping @Sendable (URL, [String: String]) async -> ImagesResponse?
    ) {
        self.access = access
        self.detailHTTP = detailHTTP
        self.imagesRequest = imagesRequest
    }

    public var isEnabled: Bool { access.isEnabled }

    func seasonOverviews(seriesID: Int, season: Int, language: String) async throws -> [Int: SourcedValue<String>] {
        struct Season: Decodable, Sendable {
            struct Episode: Decodable, Sendable {
                let id, season_number, episode_number: Int
                let overview: String?
            }
            let season_number: Int
            let episodes: [Episode]
        }
        guard isEnabled, seriesID > 0, season >= 0,
              let endpoint = url("/3/tv/\(seriesID)/season/\(season)", language: language),
              let response = try await detailResponse(Season.self, url: endpoint) else { return [:] }
        guard response.season_number == season else { throw MetadataDiscoveryHTTPError.invalidResponse }
        var result: [Int: SourcedValue<String>] = [:]
        var seen = Set<Int>()
        for episode in response.episodes {
            guard episode.season_number == season, episode.id > 0, episode.episode_number > 0,
                  seen.insert(episode.episode_number).inserted else { throw MetadataDiscoveryHTTPError.invalidResponse }
            if let text = episode.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                result[episode.episode_number] = .init(value: text, source: .tmdb, sourceURL: URL(
                    string: "https://www.themoviedb.org/tv/\(seriesID)/season/\(season)/episode/\(episode.episode_number)"
                ))
            }
        }
        return result
    }

    /// Exact catalog evidence, not a playable server item or permission to change its numbering.
    public func episodeIdentity(seriesID: Int, season: Int, episode: Int) async throws -> MediaItem? {
        guard seriesID > 0, season >= 0, episode > 0 else { throw AppError.invalidResponse }
        guard isEnabled else { return nil }
        try Task.checkCancellation()
        guard let episodeURL = url("/3/tv/\(seriesID)/season/\(season)/episode/\(episode)?append_to_response=external_ids"),
              let seriesURL = url("/3/tv/\(seriesID)/external_ids") else { throw AppError.invalidResponse }
        guard let child = try await detailResponse(EpisodeIdentityResponse.self, url: episodeURL) else { return nil }
        guard child.id > 0, child.season_number == season, child.episode_number == episode else {
            throw MetadataDiscoveryHTTPError.invalidResponse
        }
        guard let parent = try await detailResponse(IdentityExternalIDs.self, url: seriesURL) else { return nil }
        guard parent.id == seriesID else { throw MetadataDiscoveryHTTPError.invalidResponse }
        try Task.checkCancellation()
        var ids = ["Tmdb": String(child.id), "SeriesTmdb": String(seriesID)]
        for (prefix, value) in [("", child.external_ids), ("Series", parent)] {
            if let imdb = value.imdb_id, !imdb.isEmpty { ids[prefix + "Imdb"] = imdb }
            if let tvdb = value.tvdb_id {
                guard tvdb > 0 else { throw MetadataDiscoveryHTTPError.invalidResponse }
                ids[prefix + "Tvdb"] = String(tvdb)
            }
        }
        return MediaItem(
            id: "tmdb:episode:\(child.id)", title: "", kind: .episode,
            seasonNumber: season, episodeNumber: episode, episodeOrdering: .tmdb,
            providerIDs: ids, availability: .unknown, locallyValidatedPlayableSource: false
        )
    }

    private struct EpisodeIdentityResponse: Decodable, Sendable {
        let id: Int
        let season_number: Int
        let episode_number: Int
        let external_ids: IdentityExternalIDs
    }

    private struct IdentityExternalIDs: Decodable, Sendable {
        let id: Int?
        let imdb_id: String?
        let tvdb_id: Int?
    }

    /// Trailer links from TMDB's documented videos API; no YouTube requests or media extraction.
    public func trailerVideoIDs(for query: MetadataQuery, limit: Int = 6) async throws -> [String] {
        guard isEnabled, limit > 0,
              [.movie, .video, .series].contains(query.kind),
              let id = try await detailID(for: query),
              let url = url("/3/\(query.isTV ? "tv" : "movie")/\(id)/videos") else { return [] }
        try Task.checkCancellation()
        guard let response = try await detailResponse(TrailerVideos.self, url: url) else { return [] }
        try Task.checkCancellation()
        return Self.trailerVideoIDs(from: response, limit: limit)
    }

    struct TrailerVideos: Decodable, Sendable {
        let results: [TrailerVideo]
    }

    struct TrailerVideo: Decodable, Sendable {
        let key: String?
        let site: String?
        let type: String?
        let official: Bool?
    }

    static func trailerVideoIDs(from response: TrailerVideos, limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        let candidates = response.results.enumerated().filter {
            $0.element.site == "YouTube"
                && ($0.element.type == "Trailer" || $0.element.type == "Teaser")
        }.sorted {
            let lhs = ($0.element.type == "Trailer" ? 2 : 0) + ($0.element.official == true ? 1 : 0)
            let rhs = ($1.element.type == "Trailer" ? 2 : 0) + ($1.element.official == true ? 1 : 0)
            return lhs == rhs ? $0.offset < $1.offset : lhs > rhs
        }
        var seen = Set<String>()
        return candidates.compactMap { candidate in
            guard let key = candidate.element.key,
                  MediaItem.youTubeVideoID(fromURL: key) == key,
                  seen.insert(key).inserted else { return nil }
            return key
        }.prefix(limit).map { $0 }
    }

    /// The work's original spoken language (ISO-639-1), when TMDb knows it.
    ///
    /// This is not a cosmetic metadata lookup. Playback's "Original" audio
    /// preference needs a real language: deferring to the container default is
    /// only a proxy, and real files can carry contradictory defaults. One
    /// Futurama episode reported both Portuguese and English as default; with no
    /// language requested, the demuxer picked the first one (Portuguese).
    ///
    /// A stamped TMDb id takes the exact details endpoint. Without one, the
    /// normal title/year matcher supplies the search result's `original_language`.
    public func originalLanguage(for query: MetadataQuery) async -> String? {
        guard access.isEnabled, query.contentType != .music else { return nil }
        if let id = stampedID(for: query),
           let url = url("/3/\(query.isTV ? "tv" : "movie")/\(id)"),
           let details = await MetadataHTTP.get(
               OriginalLanguageResponse.self,
               url: url,
               headers: authHeaders
           ) {
            return Self.normalizedLanguage(details.original_language)
        }
        return Self.normalizedLanguage(
            await search(query)?.original_language
        )
    }

    /// Regional release events and current watch offers for an external-title
    /// detail page. Best-effort and empty when TMDb is unavailable.
    public func externalAvailability(
        for query: MetadataQuery,
        regionCode: String
    ) async -> ExternalTitleAvailability {
        let region = regionCode.uppercased()
        guard access.isEnabled,
              query.contentType != .music,
              let id = await resolveID(for: query) else {
            return ExternalTitleAvailability(regionCode: region, releaseDatesAvailable: false)
        }

        async let offers = watchOffers(
            id: id,
            isTV: query.isTV,
            regionCode: region
        )
        if query.isTV {
            let resolvedOffers = await offers
            return ExternalTitleAvailability(
                regionCode: region,
                watchOffers: resolvedOffers.offers,
                watchProvidersURL: resolvedOffers.link
            )
        }

        async let releaseDates = movieReleaseDates(id: id, regionCode: region)
        let (events, resolvedOffers) = await (releaseDates, offers)
        return ExternalTitleAvailability(
            regionCode: region,
            releaseEvents: events ?? [],
            watchOffers: resolvedOffers.offers,
            watchProvidersURL: resolvedOffers.link,
            releaseDatesAvailable: events != nil
        )
    }

    /// Ordered wide-backdrop URLs (best first), up to `limit`. Retaining a *set*
    /// (not just the single best) lets one response serve both the home hero and a
    /// distinct detail backdrop without a second search.
    public func backdropURLs(for query: MetadataQuery, limit: Int = 4) async -> [URL] {
        guard access.isEnabled, query.contentType != .music,
              let id = await resolveID(for: query) else { return [] }
        let images = await images(forID: id, isTV: query.isTV)
        return Self.rankedImagePaths(images?.backdrops, preferNeutral: true, limit: limit, fullWidthBackdrop: true)
            .compactMap { URL(string: "\(imageBase)/original\($0)") }
    }

    /// Wide backdrops are the one kind this provider holds several of, and the
    /// ranking already prefers **textless** art (`preferNeutral`) — a backdrop with
    /// no language attached, i.e. no title burned into it, which is exactly what a
    /// hero wants under its logo. Every other kind falls back to the protocol's
    /// single answer.
    public func artworkURLs(
        _ kind: ArtworkKind,
        for query: MetadataQuery,
        limit: Int
    ) async -> [URL] {
        guard limit > 0 else { return [] }
        guard kind == .hero else {
            guard let url = await artworkURL(kind, for: query) else { return [] }
            return [url]
        }
        return await backdropURLs(for: query, limit: limit)
    }

    public func artworkURL(_ kind: ArtworkKind, for query: MetadataQuery) async -> URL? {
        guard access.isEnabled, query.contentType != .music else { return nil }
        switch kind {
        case .hero:
            guard let path = await backdropPath(for: query) else { return nil }
            return URL(string: "\(imageBase)/original\(path)")
        case .poster:
            guard let path = await posterPath(for: query) else { return nil }
            return URL(string: "\(imageBase)/w500\(path)")
        case .logo:
            guard let path = await logoPath(for: query) else { return nil }
            return URL(string: "\(imageBase)/w500\(path)")
        case .thumbnail:
            guard let season = query.seasonNumber, let episode = query.episodeNumber,
                  let seriesID = await resolveID(for: query, forceTV: true),
                  let path = await stillPath(seriesID: seriesID, season: season, episode: episode)
            else { return nil }
            return URL(string: "\(imageBase)/w1280\(path)")
        }
    }

    // MARK: - Lookups

    public func landscapeCardURL(for query: MetadataQuery) async -> URL? {
        guard access.isEnabled, query.contentType != .music,
              let id = await resolveID(for: query),
              let images = await images(forID: id, isTV: query.isTV),
              let path = Self.landscapeCardPath(images.backdrops, preferredLanguage: query.artworkLanguage)
        else { return nil }
        return URL(string: "\(imageBase)/w1280\(path)")
    }

    static func landscapeCardPath(_ images: [Image]?, preferredLanguage: String) -> String? {
        let language = MetadataQuery.normalizedArtworkLanguage(preferredLanguage)
        let titled = (images ?? []).filter {
            $0.file_path?.isEmpty == false
                && ($0.iso_639_1 == language || $0.iso_639_1 == "en")
        }
        return titled.enumerated().min {
            let left = $0.element.iso_639_1 == language ? 0 : 1
            let right = $1.element.iso_639_1 == language ? 0 : 1
            if left != right { return left < right }
            let leftScore = $0.element.vote_average ?? 0
            let rightScore = $1.element.vote_average ?? 0
            if leftScore != rightScore { return leftScore > rightScore }
            return $0.offset < $1.offset
        }?.element.file_path
    }

    public func portraitHeroURL(for query: MetadataQuery) async -> URL? {
        guard access.isEnabled, query.contentType != .music,
              let id = await resolveID(for: query),
              let images = await images(forID: id, isTV: query.isTV),
              let path = Self.portraitHeroPath(posters: images.posters, backdrops: images.backdrops)
        else { return nil }
        let size = images.posters?.contains(where: { $0.file_path == path }) == true ? "w500" : "original"
        return URL(string: "\(imageBase)/\(size)\(path)")
    }

    static func portraitHeroPath(posters: [Image]?, backdrops: [Image]?) -> String? {
        func bestNeutral(_ images: [Image]?) -> String? {
            images?.filter {
                $0.file_path?.isEmpty == false && ($0.iso_639_1 ?? "").isEmpty
            }.max { ($0.vote_average ?? 0) < ($1.vote_average ?? 0) }?.file_path
        }
        return bestNeutral(posters) ?? bestNeutral(backdrops)
            ?? bestImagePath(posters, preferNeutral: false)
            ?? bestImagePath(backdrops, preferNeutral: true)
    }

    private func backdropPath(for query: MetadataQuery) async -> String? {
        guard let id = await resolveID(for: query) else { return nil }
        let images = await images(forID: id, isTV: query.isTV)
        return Self.rankedImagePaths(images?.backdrops, preferNeutral: true, limit: 1, fullWidthBackdrop: true).first
    }

    private func logoPath(for query: MetadataQuery) async -> String? {
        guard let id = await resolveID(for: query) else { return nil }
        let images = await images(forID: id, isTV: query.isTV)
        return Self.bestLogoPath(images?.logos, preferredLanguage: query.artworkLanguage)
    }

    private func posterPath(for query: MetadataQuery) async -> String? {
        // Prefer an id the item already carries, exactly as backdrop and logo do.
        //
        // This used to go straight to a title search, which threw away a known
        // TMDb id and asked TMDb to re-find the title from its name and year.
        // Those are the two things least likely to match: a library's name can
        // carry a season suffix ("… Season 2") and its year can be the season's,
        // not the show's, so a title TMDb knows perfectly well returned nothing
        // and the card stayed blank. The search is still the fallback for items
        // with no id at all.
        if let id = await resolveID(for: query) {
            if let poster = await images(forID: id, isTV: query.isTV)?.posters,
               let path = Self.rankedImagePaths(poster, preferNeutral: false, limit: 1,
                                                preferredLanguage: query.artworkLanguage).first {
                return path
            }
            if let detail = await details(forID: id, isTV: query.isTV, language: query.artworkLanguage)?.poster_path {
                return detail
            }
        }
        return await search(query, language: query.artworkLanguage)?.poster_path
    }

    /// The primary record for a title, used for the poster TMDb itself considers
    /// canonical when the images endpoint has nothing usable.
    private func details(forID id: String, isTV: Bool, language: String) async -> SearchResult? {
        guard let url = url("/3/\(isTV ? "tv" : "movie")/\(id)", language: language) else { return nil }
        return await MetadataHTTP.get(SearchResult.self, url: url, headers: authHeaders)
    }

    private func stillPath(seriesID: String, season: Int, episode: Int) async -> String? {
        guard let url = url("/3/tv/\(seriesID)/season/\(season)/episode/\(episode)/images") else { return nil }
        let response = await MetadataHTTP.get(StillsResponse.self, url: url, headers: authHeaders)
        return Self.bestImagePath(response?.stills, preferNeutral: true)
    }

    /// Resolves a TMDb id, preferring a stamped id (`Tmdb`, or `SeriesTmdb` for
    /// episodes/seasons) over a title search.
    /// Billed cast, best-first, or `[]`.
    ///
    /// Series use aggregate credits; seasons and episodes use their own credits.
    public func cast(for query: MetadataQuery, limit: Int = 40) async -> [MediaPerson] {
        guard isEnabled, limit > 0 else { return [] }
        do {
            try Task.checkCancellation()
            guard let id = try await detailID(for: query),
                  let path = Self.creditsPath(id: id, query: query), let url = url(path),
                  let credits = try await detailResponse(CreditsResponse.self, url: url) else { return [] }
            return Self.cast(from: credits, limit: limit)
        } catch is CancellationError {
            return []
        } catch {
            PlozzLog.networking.error("TMDB cast enrichment failed; retaining available server credits.")
            return []
        }
    }

    static func cast(from response: CreditsResponse, limit: Int = 40) -> [MediaPerson] {
        var seen = Set<Int>()
        let billed = (response.cast ?? []).enumerated().sorted {
            let left = $0.element.order.flatMap { $0 >= 0 ? $0 : nil } ?? Int.max
            let right = $1.element.order.flatMap { $0 >= 0 ? $0 : nil } ?? Int.max
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
        return (billed + (response.guest_stars ?? [])).compactMap { entry -> MediaPerson? in
            guard let name = entry.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, let personID = entry.id, seen.insert(personID).inserted
            else { return nil }
            let rawRole = (entry.roles?.first?.character ?? entry.character)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let role = (rawRole?.isEmpty ?? true) ? nil : rawRole
            return MediaPerson(
                id: "tmdb:person:\(personID)",
                name: name,
                role: role,
                kind: "Actor",
                imageURL: entry.profile_path.flatMap { URL(string: "https://image.tmdb.org/t/p/w342\($0)") }
            )
        }.prefix(limit).map { $0 }
    }

    static func creditsPath(id: String, query: MetadataQuery) -> String? {
        switch query.kind {
        case .movie, .video: return "/3/movie/\(id)/credits"
        case .series: return "/3/tv/\(id)/aggregate_credits"
        case .season:
            guard let season = query.seasonNumber, season >= 0 else { return nil }
            return "/3/tv/\(id)/season/\(season)/credits"
        case .episode:
            guard let season = query.seasonNumber, season >= 0,
                  let episode = query.episodeNumber, episode > 0 else { return nil }
            return "/3/tv/\(id)/season/\(season)/episode/\(episode)/credits"
        default: return nil
        }
    }

    public func detailMetadata(
        for query: MetadataQuery,
        missing: Set<MetadataField>
    ) async throws -> MetadataEnrichment {
        try Task.checkCancellation()
        guard isEnabled, query.contentType != .music,
              let id = try await detailID(for: query) else { return MetadataEnrichment() }
        var result = MetadataEnrichment()
        if !missing.isDisjoint(with: [.cast, .directors, .writers, .producers, .composers]),
           let path = Self.creditsPath(id: id, query: query),
           let url = url(path, language: query.metadataLanguage),
           let credits = try await detailResponse(CreditsResponse.self, url: url) {
            result = Self.creditMetadata(credits, missing: missing, sourceURL: url)
        }
        try Task.checkCancellation()
        if !missing.isDisjoint(with: [
            .title, .genres, .studios, .taglines, .overview,
            .originalLanguage, .seriesStatus, .catalogSeasonCount, .catalogEpisodeCount
        ]) {
            let base = "/3/\(query.isTV ? "tv" : "movie")/\(id)"
            if let url = url(base, language: query.metadataLanguage),
               let facts = try await detailResponse(DetailFacts.self, url: url) {
                if missing.contains(.genres), let values = Self.names(facts.genres) {
                    result.genres = SourcedValue(value: values, source: .tmdb, sourceURL: url)
                }
                if missing.contains(.studios), let values = Self.names(facts.production_companies) {
                    result.studios = SourcedValue(value: values, source: .tmdb, sourceURL: url)
                }
                if query.kind == .movie || query.kind == .series || query.kind == .video {
                    if missing.contains(.title), let title = (facts.title ?? facts.name)?.tmdbNonEmpty {
                        result.title = SourcedValue(value: title, source: .tmdb, sourceURL: url)
                    }
                    if missing.contains(.originalLanguage),
                       let language = facts.original_language?.tmdbNonEmpty,
                       !["xx", "und", "zxx", "mul"].contains(language.lowercased()),
                       Locale(identifier: "en").localizedString(forLanguageCode: language) != nil {
                        result.originalLanguage = SourcedValue(value: language, source: .tmdb, sourceURL: url)
                    }
                    if missing.contains(.overview), let text = facts.overview?.tmdbNonEmpty {
                        result.overview = SourcedValue(value: text, source: .tmdb, sourceURL: url)
                    }
                    if query.kind == .series {
                        if missing.contains(.seriesStatus),
                           let status = facts.status.flatMap(MediaSeriesStatus.init(providerValue:)) {
                            result.seriesStatus = SourcedValue(value: status, source: .tmdb, sourceURL: url)
                        }
                        if missing.contains(.catalogSeasonCount), let count = facts.number_of_seasons, count > 0 {
                            result.catalogSeasonCount = SourcedValue(value: count, source: .tmdb, sourceURL: url)
                        }
                        if missing.contains(.catalogEpisodeCount), let count = facts.number_of_episodes, count > 0 {
                            result.catalogEpisodeCount = SourcedValue(value: count, source: .tmdb, sourceURL: url)
                        }
                    }
                    if missing.contains(.taglines), let text = facts.tagline?.tmdbNonEmpty {
                        result.tagline = SourcedValue(value: text, source: .tmdb, sourceURL: url)
                    }
                }
            }
            if missing.contains(.overview), query.kind == .episode || query.kind == .season,
               let creditsPath = Self.creditsPath(id: id, query: query),
               let url = url(String(creditsPath.dropLast("/credits".count)), language: query.metadataLanguage),
               let facts = try await detailResponse(DetailFacts.self, url: url),
               let text = facts.overview?.tmdbNonEmpty {
                result.overview = SourcedValue(value: text, source: .tmdb, sourceURL: url)
            }
        }
        return result
    }

    static func creditMetadata(
        _ response: CreditsResponse,
        missing: Set<MetadataField>,
        sourceURL: URL? = nil
    ) -> MetadataEnrichment {
        var result = MetadataEnrichment()
        let cast = Self.cast(from: response, limit: .max)
        var references = cast
        if missing.contains(.cast), !cast.isEmpty {
            result.cast = SourcedValue(value: Array(cast.prefix(40)), source: .tmdb, sourceURL: sourceURL)
        }
        for (field, kind, jobs) in [
            (MetadataField.directors, "Director", Set(["Director"])),
            (MetadataField.writers, "Writer", Set(["Writer", "Screenplay", "Story", "Teleplay"])),
            (MetadataField.producers, "Producer", Set(["Producer", "Executive Producer"])),
            (MetadataField.composers, "Composer", Set(["Original Music Composer", "Composer"]))
        ] {
            var seen = Set<Int>()
            let people = (response.crew ?? []).compactMap { credit -> MediaPerson? in
                let reportedJobs = (credit.jobs ?? []).compactMap(\.job) + [credit.job].compactMap { $0 }
                guard !jobs.isDisjoint(with: reportedJobs),
                      let id = credit.id, let name = credit.name?.tmdbNonEmpty,
                      seen.insert(id).inserted else { return nil }
                return MediaPerson(
                    id: "tmdb:person:\(id)", name: name,
                    kind: field == .producers && !reportedJobs.contains("Producer") ? "Executive Producer" : kind,
                    imageURL: credit.profile_path.flatMap { URL(string: "https://image.tmdb.org/t/p/w342\($0)") }
                )
            }
            references.append(contentsOf: people)
            if missing.contains(field), !people.isEmpty {
                let sourced = SourcedValue(value: people, source: MetadataSource.tmdb, sourceURL: sourceURL)
                switch field {
                case .directors: result.directors = sourced
                case .writers: result.writers = sourced
                case .producers: result.producers = sourced
                case .composers: result.composers = sourced
                default: preconditionFailure("Unsupported crew field")
                }
            }
        }
        if !result.isEmpty {
            result.creditReferences = SourcedValue(value: references, source: .tmdb, sourceURL: sourceURL)
        }
        return result
    }

    private static func names(_ entries: [NamedFact]?) -> [String]? {
        var seen = Set<String>()
        let names = (entries ?? []).compactMap { $0.name?.tmdbNonEmpty }.filter { seen.insert($0).inserted }
        return names.isEmpty ? nil : names
    }

    /// Rich credits must not attach to a popular near-match or reinterpret a child's ID as a show's.
    private func detailID(for query: MetadataQuery) async throws -> String? {
        if let id = stampedID(for: query) { return Int(id).flatMap { $0 > 0 ? id : nil } }
        let scoped = query.seriesScoped
        for (namespace, source) in [(ProviderIDNamespace.imdb, "imdb_id"), (.tvdb, "tvdb_id")] {
            guard let externalID = scoped.providerIDs.providerID(namespace) else { continue }
            guard let escaped = externalID.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                  let url = url("/3/find/\(escaped)?external_source=\(source)", language: query.metadataLanguage),
                  let response = try await detailResponse(FindResponse.self, url: url),
                  let result = (query.isTV ? response.tv_results : response.movie_results)?.first,
                  let id = result.id, id > 0 else { return nil }
            return String(id)
        }
        guard !query.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let escaped = metadataEscaped(query.title) else { return nil }
        var path = "/3/search/\(query.isTV ? "tv" : "movie")?query=\(escaped)&include_adult=false"
        if let year = query.year { path += "&\(query.isTV ? "first_air_date_year" : "year")=\(year)" }
        // Identity can be an English release alias even when neither the localized
        // display title nor the original-language title matches it.
        let languages = query.metadataLanguage == "en" ? ["en"] : [query.metadataLanguage, "en"]
        for language in languages {
            try Task.checkCancellation()
            guard let url = url(path, language: language),
                  let results = try await detailResponse(SearchResponse.self, url: url)?.results,
                  let match = Self.bestMatch(for: query, among: results),
                  match.matches(normalizedTitle: MediaItemIdentity.normalizedTitle(query.title)),
                  query.year == nil || match.year == query.year,
                  let id = match.id, id > 0 else { continue }
            return String(id)
        }
        return nil
    }

    private func detailResponse<Value: Decodable & Sendable>(_ type: Value.Type, url: URL) async throws -> Value? {
        var request = URLRequest(url: url)
        for (name, value) in authHeaders { request.setValue(value, forHTTPHeaderField: name) }
        do {
            return try await detailHTTP.decode(type, from: request)
        } catch MetadataDiscoveryHTTPError.status(404, _) {
            return nil
        }
    }

    /// Titles TMDb considers related, best-first.
    ///
    /// Prefers `/recommendations` (personalised-style, curated from user behaviour)
    /// and falls back to `/similar` (genre/keyword overlap), which is what a title
    /// too obscure for recommendations still has.
    public func relatedTitles(for query: MetadataQuery, limit: Int) async -> [RelatedTitle] {
        guard isEnabled, limit > 0, let id = await resolveID(for: query) else { return [] }
        let isTV = query.isTV
        let path = "/3/\(isTV ? "tv" : "movie")/\(id)"
        for endpoint in ["recommendations", "similar"] {
            guard let url = url("\(path)/\(endpoint)") else { continue }
            let page = await MetadataHTTP.get(RelatedResponse.self, url: url, headers: authHeaders)
            let mapped = (page?.results ?? []).compactMap { result -> RelatedTitle? in
                guard let name = (result.name ?? result.title)?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                    let tmdbID = result.id
                else { return nil }
                return RelatedTitle(
                    title: name,
                    year: Self.year(from: result.first_air_date ?? result.release_date),
                    kind: isTV ? .series : .movie,
                    relation: .recommendation,
                    providerIDs: [ProviderIDNamespace.tmdb.canonicalKey: String(tmdbID)],
                    posterURL: result.poster_path.flatMap { URL(string: "\(imageBase)/w500\($0)") },
                    source: .tmdb
                )
            }
            if !mapped.isEmpty { return Array(mapped.prefix(limit)) }
        }
        return []
    }

    static func year(from date: String?) -> Int? {
        guard let date, date.count >= 4 else { return nil }
        return Int(date.prefix(4))
    }

    private func resolveID(for query: MetadataQuery, forceTV: Bool = false) async -> String? {
        if let stamped = stampedID(for: query, forceTV: forceTV) { return stamped }
        return await search(query, forceTV: forceTV)?.id.map(String.init)
    }

    /// Exact TMDb id already carried by the item/query, if any.
    ///
    /// An episode/season's own `Tmdb` id names the child rather than the show, so
    /// TV queries prefer `SeriesTmdb` and only trust plain `Tmdb` on a series.
    private func stampedID(
        for query: MetadataQuery,
        forceTV: Bool = false
    ) -> String? {
        let isTV = forceTV || query.isTV
        if isTV,
           let series = query.providerIDs.providerID(.seriesTmdb),
           !series.isEmpty {
            return series
        }
        switch query.kind {
        case .movie, .video, .series:
            if let own = query.providerIDs.providerID(.tmdb), !own.isEmpty {
                return own
            }
        default:
            break
        }
        return nil
    }

    static func normalizedLanguage(_ language: String?) -> String? {
        guard let language else { return nil }
        let normalized = language
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return normalized.isEmpty ? nil : normalized
    }

    private func search(_ query: MetadataQuery, forceTV: Bool = false, language: String? = nil) async -> SearchResult? {
        let isTV = forceTV || query.isTV
        guard let escaped = metadataEscaped(query.title) else { return nil }
        var path = "/3/search/\(isTV ? "tv" : "movie")?query=\(escaped)&include_adult=false"
        if let year = query.year {
            path += "&\(isTV ? "first_air_date_year" : "year")=\(year)"
        }
        guard let url = url(path, language: language) else { return nil }
        let results = await MetadataHTTP.get(
            SearchResponse.self, url: url, headers: authHeaders
        )?.results ?? []
        return Self.bestMatch(for: query, among: results)
    }

    /// The result that is actually the title asked for.
    ///
    /// TMDb ranks search results by POPULARITY, not by how well they match — so
    /// taking the first one silently returns the most famous title containing
    /// the words. Searching "The Circle" (2017) returns Kingsman: The Golden
    /// Circle above it, and the page then showed one film under the other's
    /// name. The wrong answer is worse than none here, because nothing on screen
    /// says it was a guess.
    ///
    /// An exact title match wins, preferring one whose year also agrees; failing
    /// that, TMDb's own order stands, since a title the viewer's server spells
    /// differently is still usually the popular one.
    static func bestMatch(for query: MetadataQuery, among results: [SearchResult]) -> SearchResult? {
        let wanted = MediaItemIdentity.normalizedTitle(query.title)
        guard !wanted.isEmpty else { return results.first }
        let exact = results.filter { $0.matches(normalizedTitle: wanted) }
        if query.isTV, let year = query.year {
            return exact.first { $0.year == year }
        }
        guard !exact.isEmpty else { return results.first }
        if let year = query.year, let dated = exact.first(where: { $0.year == year }) {
            return dated
        }
        return exact.first
    }

    private func images(forID id: String, isTV: Bool) async -> ImagesResponse? {
        guard let url = url("/3/\(isTV ? "tv" : "movie")/\(id)/images") else { return nil }
        return await imagesRequest(url, authHeaders)
    }

    private func movieReleaseDates(
        id: String,
        regionCode: String
    ) async -> [TitleReleaseEvent]? {
        guard let url = url("/3/movie/\(id)/release_dates"),
              let response = await MetadataHTTP.get(
                  ReleaseDatesResponse.self,
                  url: url,
                  headers: authHeaders
              ) else { return nil }
        guard let region = response.results.first(where: {
                  $0.iso_3166_1?.uppercased() == regionCode
              }) else { return [] }

        var seen = Set<String>()
        return region.release_dates.compactMap { release in
            guard let kind = Self.releaseKind(release.type),
                  let date = Self.releaseDate(release.release_date) else {
                return nil
            }
            let key = "\(kind.rawValue)|\(date.timeIntervalSinceReferenceDate)"
            guard seen.insert(key).inserted else { return nil }
            return TitleReleaseEvent(
                kind: kind,
                date: date,
                regionCode: regionCode,
                certification: release.certification?.tmdbNonEmpty,
                note: release.note?.tmdbNonEmpty
            )
        }
        .sorted { $0.date < $1.date }
    }

    private func watchOffers(
        id: String,
        isTV: Bool,
        regionCode: String
    ) async -> (offers: [TitleWatchOffer], link: URL?) {
        guard let url = url("/3/\(isTV ? "tv" : "movie")/\(id)/watch/providers"),
              let response = await MetadataHTTP.get(
                  WatchProvidersResponse.self,
                  url: url,
                  headers: authHeaders
              ),
              let region = response.results[regionCode] else {
            return ([], nil)
        }

        let groups: [(TitleWatchOffer.Kind, [WatchProvider]?)] = [
            (.subscription, region.flatrate),
            (.free, region.free),
            (.ads, region.ads),
            (.rent, region.rent),
            (.buy, region.buy),
        ]
        var seen = Set<String>()
        let offers = groups.flatMap { kind, providers in
            (providers ?? []).compactMap { provider -> TitleWatchOffer? in
                guard let providerID = provider.provider_id,
                      let name = provider.provider_name?.tmdbNonEmpty else {
                    return nil
                }

                let key = "\(kind.rawValue)|\(providerID)"
                guard seen.insert(key).inserted else { return nil }
                return TitleWatchOffer(
                    providerID: providerID,
                    providerName: name,
                    kind: kind,
                    regionCode: regionCode,
                    logoURL: provider.logo_path.flatMap {
                        URL(string: "\(imageBase)/w92\($0)")
                    }
                )
            }
        }

        return (offers, region.link.flatMap(URL.init(string:)))
    }

    static func releaseDate(_ value: String?) -> Date? {
        guard let value, value.count >= 10 else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // TMDb release records are civil dates. Parse in the viewer's timezone
        // instead of treating midnight UTC as an instant (which displays the
        // previous day in the Americas).
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: String(value.prefix(10)))
    }

    static func releaseKind(_ raw: Int?) -> TitleReleaseEvent.Kind? {
        switch raw {
        case 1: .premiere
        case 2: .theatricalLimited
        case 3: .theatrical
        case 4: .digital
        case 5: .physical
        case 6: .television
        default: nil
        }
    }

    /// Builds a TMDb API URL against `apiBase`, attaching the bearer token only in
    /// direct-token mode (the proxy injects auth itself).
    private func url(_ path: String, language: String? = nil) -> URL? {
        guard var components = URLComponents(string: apiBase + path) else { return nil }
        if let language {
            components.queryItems = (components.queryItems ?? []) + [
                URLQueryItem(name: "language", value: language)
            ]
        }
        return components.url
    }

    // MARK: - Selection (pure, shared with the legacy resolver's logic)

    static func bestImagePath(_ images: [Image]?, preferNeutral: Bool) -> String? {
        rankedImagePaths(images, preferNeutral: preferNeutral, limit: 1).first
    }

    /// The usable image paths ranked best-first (neutral/preferred language first,
    /// then by vote average), capped at `limit`. Wide heroes rank source width up
    /// to the hero decode cap before votes; cards and posters keep their own order.
    static func rankedImagePaths(_ images: [Image]?, preferNeutral: Bool, limit: Int,
                                 preferredLanguage: String = "en", fullWidthBackdrop: Bool = false) -> [String] {
        guard let images, limit > 0 else { return [] }
        let usable = images.filter { ($0.file_path?.isEmpty == false) }
        guard !usable.isEmpty else { return [] }
        func rank(_ image: Image) -> Int {
            switch image.iso_639_1 {
            case nil, "": return preferNeutral ? 0 : 1
            case preferredLanguage: return preferNeutral ? 1 : 0
            case "en": return 2
            default: return 3
            }
        }
        return usable.sorted {
            let (lr, rr) = (rank($0), rank($1))
            if lr != rr { return lr < rr }
            if fullWidthBackdrop {
                let lhsWidth = min($0.width ?? 0, 2_000)
                let rhsWidth = min($1.width ?? 0, 2_000)
                if lhsWidth != rhsWidth { return lhsWidth > rhsWidth }
            }
            return ($0.vote_average ?? 0) > ($1.vote_average ?? 0)
        }.prefix(limit).compactMap(\.file_path)
    }

    static func bestLogoPath(
        _ logos: [Image]?, preferredLanguage: String = Locale.current.identifier
    ) -> String? {
        guard let logos else { return nil }
        let preferred = MetadataQuery.normalizedArtworkLanguage(preferredLanguage)
        func rank(_ image: Image) -> Int {
            guard let language = image.iso_639_1, !language.isEmpty else { return 1 }
            let normalized = MetadataQuery.normalizedArtworkLanguage(language)
            if normalized == preferred { return 0 }
            return normalized == "en" ? 2 : 3
        }
        guard let path = logos.lazy.filter({ $0.file_path?.isEmpty == false && rank($0) < 3 }).min(by: {
            let (lr, rr) = (rank($0), rank($1))
            if lr != rr { return lr < rr }
            return ($0.vote_average ?? 0) > ($1.vote_average ?? 0)
        })?.file_path else { return nil }
        // TMDb rasterizes SVG originals at the normal CDN size. Keep one image
        // request and the existing bitmap decoder instead of fetching variants.
        return path.lowercased().hasSuffix(".svg")
            ? String(path.dropLast(4)) + ".png"
            : path
    }

    // MARK: - DTOs

    struct SearchResponse: Decodable, Sendable {
        let results: [SearchResult]
    }
    struct SearchResult: Decodable, Sendable {
        let id: Int?
        let poster_path: String?
        /// Films carry `title`, series carry `name`.
        let title: String?
        let name: String?
        let release_date: String?
        let first_air_date: String?
        let original_language: String?
        var original_title: String? = nil
        var original_name: String? = nil

        var displayTitle: String? { title ?? name }
        var year: Int? { Int((release_date ?? first_air_date)?.prefix(4) ?? "") }

        func matches(normalizedTitle: String) -> Bool {
            [title, name, original_title, original_name].compactMap { $0 }.contains {
                MediaItemIdentity.normalizedTitle($0) == normalizedTitle
            }
        }
    }
    struct OriginalLanguageResponse: Decodable {
        let original_language: String?
    }
    struct ReleaseDatesResponse: Decodable {
        let results: [ReleaseRegion]
    }
    struct ReleaseRegion: Decodable {
        let iso_3166_1: String?
        let release_dates: [ReleaseDate]
    }
    struct ReleaseDate: Decodable {
        let certification: String?
        let note: String?
        let release_date: String?
        let type: Int?
    }
    struct WatchProvidersResponse: Decodable {
        let results: [String: WatchProviderRegion]
    }
    struct WatchProviderRegion: Decodable {
        let link: String?
        let flatrate: [WatchProvider]?
        let free: [WatchProvider]?
        let ads: [WatchProvider]?
        let rent: [WatchProvider]?
        let buy: [WatchProvider]?
    }
    struct WatchProvider: Decodable {
        let provider_id: Int?
        let provider_name: String?
        let logo_path: String?
    }
    struct CreditsResponse: Decodable, Sendable {
        let cast: [CreditEntry]?
        let guest_stars: [CreditEntry]?
        let crew: [CrewEntry]?
    }
    struct CrewEntry: Decodable, Sendable {
        let id: Int?
        let name: String?
        let job: String?
        let jobs: [CrewJob]?
        let profile_path: String?
    }
    struct CrewJob: Decodable, Sendable {
        let job: String?
    }
    struct DetailFacts: Decodable, Sendable {
        let title: String?
        let name: String?
        let overview: String?
        let tagline: String?
        let genres: [NamedFact]?
        let production_companies: [NamedFact]?
        let original_language: String?
        let status: String?
        let number_of_seasons: Int?
        let number_of_episodes: Int?
    }
    struct NamedFact: Decodable, Sendable {
        let name: String?
    }
    struct FindResponse: Decodable, Sendable {
        let movie_results: [FoundTitle]?
        let tv_results: [FoundTitle]?
    }
    struct FoundTitle: Decodable, Sendable {
        let id: Int?
    }
    struct CreditEntry: Decodable, Sendable {
        let id: Int?
        let name: String?
        let character: String?
        let profile_path: String?
        let roles: [CreditRole]?
        let order: Int?
    }
    struct CreditRole: Decodable, Sendable {
        let character: String?
    }
    struct RelatedResponse: Decodable {
        let results: [RelatedResult]?
    }
    struct RelatedResult: Decodable {
        let id: Int?
        let name: String?
        let title: String?
        let poster_path: String?
        let first_air_date: String?
        let release_date: String?
    }
    struct ImagesResponse: Decodable, Sendable {
        let backdrops: [Image]?
        let logos: [Image]?
        let posters: [Image]?
    }
    struct StillsResponse: Decodable {
        let stills: [Image]?
    }
    struct Image: Decodable, Sendable {
        let file_path: String?
        let iso_639_1: String?
        let vote_average: Double?
        var width: Int? = nil
    }
}

private extension String {
    var tmdbNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
