import Foundation
import CoreModels
import CoreNetworking
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct TVDBMetadata: Sendable, Equatable {
    public var tvdbID: String?
    public var imdbID: String?
    public var tmdbID: String?
    public var overview: String?
    public var posterURL: URL?
    public var genres: [String]
    public var year: Int?
    public var title: String?  // l10n:content — media title from TheTVDB

    public init(tvdbID: String? = nil, imdbID: String? = nil, tmdbID: String? = nil,
                overview: String? = nil, posterURL: URL? = nil, genres: [String] = [], year: Int? = nil,
                title: String? = nil) {  // l10n:content — media title from TheTVDB
        self.tvdbID = tvdbID
        self.imdbID = imdbID
        self.tmdbID = tmdbID
        self.overview = overview
        self.posterURL = posterURL
        self.genres = genres
        self.year = year
        self.title = title
    }
}

public struct SeriesEpisodeHint: Sendable, Equatable {
    public let season: Int
    public let episode: Int
    public let title: String  // l10n:content — episode title parsed from the local library, used to disambiguate a title collision
    public init(season: Int, episode: Int, title: String) {  // l10n:content — episode title parsed from the local library
        self.season = season
        self.episode = episode
        self.title = title
    }
}

public struct TVDBUpcomingSchedule: Sendable, Equatable {
    public var episodes: [ProviderNextEpisode]
    public var cadence: AirCadence?
    public var seriesStatus: String?

    public init(
        episodes: [ProviderNextEpisode],
        cadence: AirCadence? = nil,
        seriesStatus: String? = nil
    ) {
        self.episodes = episodes
        self.cadence = cadence
        self.seriesStatus = seriesStatus
    }
}

public actor TVDBClient {
    private let config: TVDBConfig
    private let discoveryHTTP: MetadataDiscoveryHTTPClient
    private var token: String?

    public init(
        config: TVDBConfig = .resolved(),
        http: MetadataDiscoveryHTTPClient = .init()
    ) {
        self.config = config
        self.discoveryHTTP = http
    }

    public var isConfigured: Bool { config.isConfigured }

    public func resolve(
        title: String,  // l10n:content — media title used as a TheTVDB lookup key
        year: Int?,
        isMovie: Bool,
        episodeHints: [SeriesEpisodeHint] = [],
        language: String = "en"
    ) async -> TVDBMetadata? {
        await resolve(titles: [title], year: year, isMovie: isMovie, episodeHints: episodeHints, language: language)
    }

    public func resolve(
        titles: [String],
        year: Int?,
        isMovie: Bool,
        episodeHints: [SeriesEpisodeHint] = [],
        language: String = "en"
    ) async -> TVDBMetadata? {
        guard config.isConfigured else { return nil }
        var seen = Set<String>()
        for raw in titles {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = trimmed.lowercased()
            guard !trimmed.isEmpty, seen.insert(key).inserted else { continue }
            if let result = await search(query: trimmed, year: year, isMovie: isMovie,
                                         episodeHints: episodeHints, language: language, allowRelogin: true) {
                return result
            }
        }
        return nil
    }

    public func resolve(byTVDBID id: String, isMovie: Bool, language: String = "en") async -> TVDBMetadata? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard config.isConfigured, !trimmed.isEmpty, let token = await ensureToken() else { return nil }
        let type = isMovie ? "movies" : "series"
        guard let url = URL(string: "\(config.apiBaseURL.absoluteString)/\(type)/\(trimmed)/extended") else { return nil }
        let (response, reachable) = await MetadataHTTP.getWithStatus(
            SeriesExtendedResponse.self, url: url, headers: ["Authorization": "Bearer \(token)"]
        )
        guard let data = response?.data else {
            if !reachable { self.token = nil }   // likely-expired token; re-login next time
            return nil
        }
        var imdb: String?
        var tmdb: String?
        for r in data.remoteIds ?? [] {
            guard let source = r.sourceName?.lowercased(), let v = r.id, !v.isEmpty else { continue }
            if source.contains("imdb") { imdb = v }
            else if source.contains("themoviedb") || source == "tmdb" { tmdb = v }
        }
        let localized = await translatedText(id: trimmed, isMovie: isMovie, language: language)
        let isEnglish = LanguageMatch.matches(language, "en")
        let overview = (localized?.overview ?? (isEnglish ? data.overview : nil))?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        let name = (localized?.title ?? (isEnglish ? data.name : nil))?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        return TVDBMetadata(
            tvdbID: data.id.map(String.init) ?? trimmed,
            imdbID: imdb,
            tmdbID: tmdb,
            overview: overview,
            posterURL: data.image.flatMap(Self.imageURL),
            genres: isEnglish ? (data.genres ?? []).compactMap { $0.name?.nonEmpty } : [],
            year: data.year.flatMap { Int($0) },
            title: name
        )
    }

    func translatedText(id: String, isMovie: Bool, language: String) async -> TVDBMetadata? {
        guard let numericID = Int(id), numericID > 0 else { return nil }
        let code = TVDBLocale.languageIdentifier(language)
        guard (2...4).contains(code.utf8.count), code.utf8.allSatisfy({ (97...122).contains($0) }) else { return nil }
        let type = isMovie ? "movies" : "series"
        do {
            let data = try await discoveryData(path: "\(type)/\(numericID)/translations/\(code)")
            let response = try JSONDecoder().decode(TranslationResponse.self, from: data)
            guard let text = response.data else { return nil }
            if let returnedLanguage = text.language, !LanguageMatch.matches(returnedLanguage, code) {
                PlozzLog.networking.error("TheTVDB returned text in a different language; trying another source.")
                return nil
            }
            return TVDBMetadata(tvdbID: id,
                                overview: text.overview?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
                                title: text.name?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty)
        } catch is CancellationError {
            return nil
        } catch MetadataDiscoveryHTTPError.status(404, _) {
            return nil
        } catch {
            PlozzLog.networking.error("TheTVDB translation lookup failed; retaining available metadata.")
            return nil
        }
    }

    public func nextAired(byTVDBID id: String) async -> ProviderNextEpisode? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard config.isConfigured, !trimmed.isEmpty, let token = await ensureToken() else { return nil }
        guard let url = URL(string: "\(config.apiBaseURL.absoluteString)/series/\(trimmed)/extended") else { return nil }
        let (response, reachable) = await MetadataHTTP.getWithStatus(
            SeriesExtendedResponse.self, url: url, headers: ["Authorization": "******"]
        )
        guard let data = response?.data else {
            if !reachable { self.token = nil }
            return nil
        }
        guard let raw = data.nextAired?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
              let airDate = ScheduleDateParsing.calendarDate(raw) else { return nil }

        let match = await episodeAiring(on: raw, seriesID: trimmed, token: token)
        return ProviderNextEpisode(
            seasonNumber: match?.season,
            episodeNumber: match?.number,
            title: match?.name,
            airDate: airDate,
            datePrecision: .dateOnly,
            sourceURL: URL(string: "\(config.apiBaseURL.absoluteString)/series/\(trimmed)/extended")
        )
    }

    public func upcomingEpisodes(byTVDBID id: String, limit: Int = 24) async -> TVDBUpcomingSchedule? {
        await schedule(
            byTVDBID: id, from: Calendar.current.startOfDay(for: Date()), limit: limit, calendar: false
        )
    }

    public func scheduledEpisodes(
        byTVDBID id: String, from start: Date, limit: Int
    ) async -> TVDBUpcomingSchedule? {
        await schedule(byTVDBID: id, from: start, limit: limit, calendar: true)
    }

    private func schedule(
        byTVDBID id: String, from start: Date, limit: Int, calendar: Bool
    ) async -> TVDBUpcomingSchedule? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard config.isConfigured, !trimmed.isEmpty, let token = await ensureToken() else { return nil }

        async let seriesTask = seriesRecord(id: trimmed, token: token)
        async let episodesTask = calendar
            ? calendarEpisodes(seriesID: trimmed, token: token)
            : trailingEpisodes(seriesID: trimmed, token: token)
        let (series, episodes) = await (seriesTask, episodesTask)
        if calendar, episodes == nil { return nil }

        let today = start
        let sourceURL = URL(string: "\(config.apiBaseURL.absoluteString)/series/\(trimmed)/extended")
        let upcoming = (episodes ?? [])
            .compactMap { ep -> ProviderNextEpisode? in
                guard ScheduleEntryPolicy.isRegularEpisode(seasonNumber: ep.seasonNumber),
                      let day = ScheduleDateParsing.calendarDate(ep.aired), day >= today
                else { return nil }
                return ProviderNextEpisode(
                    seasonNumber: ep.seasonNumber,
                    episodeNumber: ep.number,
                    title: ep.name?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
                    airDate: day,
                    datePrecision: .dateOnly,
                    sourceURL: sourceURL
                )
            }
            .sorted { $0.airDate < $1.airDate }
            .prefix(limit)

        let cadence = AirCadence(
            weekdays: series?.airsDays?.weekdayIndices ?? [],
            airsTime: series?.airsTime?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        )
        guard calendar || !upcoming.isEmpty || !cadence.isEmpty else { return nil }
        return TVDBUpcomingSchedule(
            episodes: Array(upcoming),
            cadence: cadence.isEmpty ? nil : cadence,
            seriesStatus: series?.status?.name
        )
    }

    private func seriesRecord(id: String, token: String) async -> SeriesExtended? {
        guard let url = URL(string: "\(config.apiBaseURL.absoluteString)/series/\(id)/extended") else { return nil }
        let (response, reachable) = await MetadataHTTP.getWithStatus(
            SeriesExtendedResponse.self, url: url, headers: ["Authorization": "Bearer \(token)"]
        )
        if response == nil, !reachable { self.token = nil }
        return response?.data
    }

    /// TheTVDB lists episodes oldest first. Read the previous page too because an upcoming run
    /// can straddle the final page boundary.
    private func trailingEpisodes(seriesID: String, token: String) async -> [EpisodesResponse.Episode]? {
        guard let first = await episodePage(seriesID: seriesID, page: 0, token: token) else { return nil }
        guard let last = first.links?.lastPageIndex, last > 0 else {
            return first.data?.episodes
        }
        async let lastPageTask = episodePage(seriesID: seriesID, page: last, token: token)
        async let penultimateTask: EpisodesResponse? = last > 1
            ? episodePage(seriesID: seriesID, page: last - 1, token: token)
            : nil
        let (lastPage, penultimate) = await (lastPageTask, penultimateTask)
        return (last == 1 ? first.data?.episodes ?? [] : penultimate?.data?.episodes ?? [])
            + (lastPage?.data?.episodes ?? [])
    }

    private func calendarEpisodes(seriesID: String, token: String) async -> [EpisodesResponse.Episode]? {
        guard let first = await episodePage(seriesID: seriesID, page: 0, token: token),
              var episodes = first.data?.episodes else { return nil }
        let last = first.links?.lastPageIndex ?? 0
        if last > 0 {
            for page in 1...last {
                guard !Task.isCancelled,
                      let response = await episodePage(seriesID: seriesID, page: page, token: token),
                      let entries = response.data?.episodes else { return nil }
                episodes.append(contentsOf: entries)
            }
        }
        return episodes
    }

    private func episodePage(seriesID: String, page: Int, token: String) async -> EpisodesResponse? {
        guard let url = URL(string: "\(config.apiBaseURL.absoluteString)/series/\(seriesID)/episodes/default?page=\(page)") else {
            return nil
        }
        let (response, _) = await MetadataHTTP.getWithStatus(
            EpisodesResponse.self, url: url, headers: ["Authorization": "Bearer \(token)"]
        )
        return response
    }

    private func episodeAiring(on day: String, seriesID: String, token: String)
        async -> (season: Int, number: Int, name: String?)? {
        guard let url = URL(string: "\(config.apiBaseURL.absoluteString)/series/\(seriesID)/episodes/default?page=0") else { return nil }
        let (response, _) = await MetadataHTTP.getWithStatus(
            EpisodesResponse.self, url: url, headers: ["Authorization": "******"]
        )
        guard let episodes = response?.data?.episodes else { return nil }
        for ep in episodes {
            guard ep.aired == day, let s = ep.seasonNumber, let n = ep.number else { continue }
            return (s, n, ep.name?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty)
        }
        return nil
    }

    private func translation(type: String, id: String, language: String, token: String)
        async -> (name: String?, overview: String?)? {
        guard let url = URL(string: "\(config.apiBaseURL.absoluteString)/\(type)/\(id)/translations/\(language)") else { return nil }
        let (response, _) = await MetadataHTTP.getWithStatus(
            TranslationResponse.self, url: url, headers: ["Authorization": "Bearer \(token)"]
        )
        guard let t = response?.data else { return nil }
        return (t.name?.nonEmpty, t.overview?.nonEmpty)
    }

    public func backdropURL(title: String, year: Int?, isMovie: Bool, tvdbID: String?) async -> URL? {  // l10n:content — media title used as a TheTVDB lookup key
        await backdropURL(title: title, year: year, isMovie: isMovie, tvdbID: tvdbID, prefersPortrait: false)
    }

    func backdropURL(title: String, year: Int?, isMovie: Bool, tvdbID: String?, prefersPortrait: Bool) async -> URL? {  // l10n:content — media title used as a TheTVDB lookup key
        guard config.isConfigured else { return nil }
        let id: String?
        if let tvdbID, !tvdbID.isEmpty {
            id = tvdbID
        } else {
            id = await resolve(title: title, year: year, isMovie: isMovie)?.tvdbID
        }
        guard let id, let record = await artworkRecord(id: id, isMovie: isMovie) else { return nil }
        let artworks = record.artworks ?? []
        return prefersPortrait ? Self.bestPortraitHero(artworks) : Self.bestBackdrop(artworks)
    }

    func posterURL(
        title: String,  // l10n:content — media title used as a TheTVDB lookup key
        year: Int?, isMovie: Bool, tvdbID: String?, language: String
    ) async -> URL? {
        guard config.isConfigured else { return nil }
        let match = tvdbID?.nonEmpty == nil ? await resolve(title: title, year: year, isMovie: isMovie) : nil
        guard let id = tvdbID?.nonEmpty ?? match?.tvdbID,
              let record = await artworkRecord(id: id, isMovie: isMovie) else { return match?.posterURL }
        return Self.preferredPoster(record.artworks ?? [], isMovie: isMovie, language: language)
            ?? record.image?.nonEmpty.flatMap(Self.imageURL) ?? match?.posterURL
    }

    static func preferredPoster(_ artworks: [Artwork], isMovie: Bool, language: String) -> URL? {
        let code = TVDBLocale.languageIdentifier(language)
        let posters = artworks.filter { $0.type == (isMovie ? 14 : 2) && $0.image?.isEmpty == false }
        let localized = posters.filter { $0.language == code }
        let preferred = localized.isEmpty ? posters.filter(\.isLanguageNeutral) : localized
        return preferred.max { $0.pixelArea < $1.pixelArea }?.image.flatMap(Self.imageURL)
    }

    private func artworkRecord(id: String, isMovie: Bool) async -> ExtendedResponse.DataField? {
        guard let token = await ensureToken() else { return nil }
        let type = isMovie ? "movies" : "series"
        guard let url = URL(string: "\(config.apiBaseURL.absoluteString)/\(type)/\(id)/extended") else { return nil }
        let (response, reachable) = await MetadataHTTP.getWithStatus(
            ExtendedResponse.self, url: url, headers: ["Authorization": "Bearer \(token)"]
        )
        guard let response else {
            if !reachable { self.token = nil }   // likely-expired token; re-login next time
            return nil
        }
        return response.data
    }

    static func bestPortraitHero(_ artworks: [Artwork]) -> URL? {
        let usable = artworks.filter { $0.image?.isEmpty == false }
        let portraits = usable.filter {
            guard let width = $0.width, let height = $0.height, width > 0, height > 0,
                  $0.image?.isEmpty == false else { return false }
            return (0.45...0.9).contains(Double(width) / Double(height))
        }
        func bestPortrait(_ candidates: [Artwork]) -> URL? {
            candidates.max { $0.pixelArea < $1.pixelArea }?.image.flatMap(Self.imageURL)
        }
        return bestPortrait(portraits.filter(\.isLanguageNeutral))
            ?? bestBackdrop(usable.filter(\.isLanguageNeutral))
            ?? bestPortrait(portraits)
            ?? bestBackdrop(usable)
    }

    /// The upper aspect limit excludes wide banners with titles baked in. Untagged TVDB
    /// backgrounds can still contain text.
    static func bestBackdrop(_ artworks: [Artwork]) -> URL? {
        let landscape = artworks.filter { art in
            guard let w = art.width, let h = art.height, h > 0, w > 0 else { return false }
            let ratio = Double(w) / Double(h)
            return ratio >= 1.4 && ratio <= 3.0
        }
        let best = landscape.max { lhs, rhs in
            let (lu, ru) = (lhs.isLanguageNeutral, rhs.isLanguageNeutral)
            if lu != ru { return ru }
            return lhs.pixelArea < rhs.pixelArea
        }
        guard let image = best?.image, !image.isEmpty else { return nil }
        return Self.imageURL(image)
    }

    private static func imageURL(_ raw: String) -> URL? {
        if raw.hasPrefix("http") { return URL(string: raw) }
        return URL(string: "https://artworks.thetvdb.com" + (raw.hasPrefix("/") ? raw : "/" + raw))
    }

    // MARK: - Auth

    private func ensureToken() async -> String? {
        try? await authenticatedToken()
    }

    private func authenticatedToken() async throws -> String {
        try Task.checkCancellation()
        if let token { return token }
        guard let key = config.apiKey else { throw MetadataDiscoveryHTTPError.invalidResponse }
        let url = config.apiBaseURL.appendingPathComponent("login")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["apikey": key])
        let response = try await discoveryHTTP.decode(LoginResponse.self, from: request)
        guard let token = response.data?.token?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else { throw MetadataDiscoveryHTTPError.invalidResponse }
        self.token = token
        return token
    }

    func discoveryData(path: String, query: [URLQueryItem] = []) async throws -> Data {
        let token = try await authenticatedToken()
        let url = config.apiBaseURL.appendingPathComponent(path)
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw MetadataDiscoveryHTTPError.invalidResponse
        }
        if !query.isEmpty {
            components.queryItems = (components.queryItems ?? []) + query
        }
        guard let finalURL = components.url else { throw MetadataDiscoveryHTTPError.invalidResponse }
        var request = URLRequest(url: finalURL)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            return try await discoveryHTTP.data(for: request)
        } catch {
            if case MetadataDiscoveryHTTPError.status(401, _) = error, self.token == token {
                self.token = nil
            }
            throw error
        }
    }

    // MARK: - Search

    private func search(query: String, year: Int?, isMovie: Bool,
                        episodeHints: [SeriesEpisodeHint] = [],
                        language: String = "en",
                        allowRelogin: Bool) async -> TVDBMetadata? {
        guard let token = await ensureToken(),
              let escaped = query.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) else { return nil }
        let type = isMovie ? "movie" : "series"
        guard let url = URL(string: "\(config.apiBaseURL.absoluteString)/search?query=\(escaped)&type=\(type)") else { return nil }

        let (response, reachable) = await MetadataHTTP.getWithStatus(
            SearchResponse.self, url: url, headers: ["Authorization": "Bearer \(token)"]
        )
        guard let response else {
            if allowRelogin, !reachable {
                self.token = nil
                return await search(query: query, year: year, isMovie: isMovie,
                                    episodeHints: episodeHints, language: language, allowRelogin: false)
            }
            return nil
        }
        let results = response.data ?? []
        guard !results.isEmpty else { return nil }

        let filtered = results.filter { !Self.addsUnrequestedVariant(name: $0.name, query: query) }
        var pool = filtered.isEmpty ? results : filtered

        var chosen: SearchResult?
        if let year {
            if isMovie {
                chosen = pool.first { Int($0.year ?? "") == year }
            } else {
                pool = pool.filter { $0.year.flatMap(Int.init).map { $0 == year } ?? true }
                let titleKey = Self.normalizedTitleKey(query)
                chosen = pool.first { $0.matchesSeries(titleKey: titleKey, year: year) }
            }
        }
        if chosen == nil, !isMovie, (pool.count > 1 || (year != nil && !pool.isEmpty)), !episodeHints.isEmpty,
           let matched = await disambiguateByEpisodes(pool, hints: episodeHints, query: query, token: token) {
            chosen = matched
        }
        if !isMovie, year != nil, chosen == nil { return nil }
        if chosen == nil {
            let q = Self.normalizedTitleKey(query)
            if !q.isEmpty { chosen = pool.first(where: { Self.normalizedTitleKey($0.name ?? "") == q }) }
        }
        if chosen == nil { chosen = pool.first }
        guard let chosen else { return nil }
        if !LanguageMatch.matches(language, "en") {
            var metadata = chosen.asMetadata()
            let localized: TVDBMetadata?
            if let id = metadata.tvdbID {
                localized = await translatedText(id: id, isMovie: isMovie, language: language)
            } else {
                localized = nil
            }
            metadata.title = localized?.title
            metadata.overview = localized?.overview
            metadata.genres = []
            return metadata
        }
        return await preferEnglish(chosen.asMetadata(), query: query, isMovie: isMovie, token: token)
    }

    private func preferEnglish(_ meta: TVDBMetadata, query: String, isMovie: Bool, token: String) async -> TVDBMetadata {
        guard let id = meta.tvdbID, !id.isEmpty else { return meta }
        let titleForeign = Self.isNonLatinText(meta.title) || !Self.titleResembles(meta.title, query)
        let overviewForeign = Self.isNonLatinText(meta.overview)
        guard titleForeign || overviewForeign else { return meta }
        let type = isMovie ? "movies" : "series"
        guard let t = await translation(type: type, id: id, language: "eng", token: token) else { return meta }
        var m = meta
        if overviewForeign || titleForeign, let o = t.overview?.nonEmpty { m.overview = o }
        if titleForeign, let n = t.name?.nonEmpty { m.title = n }
        return m
    }

    static func titleResembles(_ title: String?, _ query: String) -> Bool {  // l10n:content — media title comparison, not user-facing prose
        guard let title else { return false }
        let a = normalizedTitleKey(title)
        let b = normalizedTitleKey(query)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || a.hasPrefix(b + " ") || b.hasPrefix(a + " ")
    }

    private static let variantTokens: Set<String> = [
        "abridged", "recap", "parody", "condensed", "compilation", "fandub", "gagdub", "reaction",
    ]

    static func addsUnrequestedVariant(name: String?, query: String) -> Bool {
        guard let name else { return false }
        let nameTokens = Set(normalizedTitleKey(name).split(separator: " ").map(String.init))
        let queryTokens = Set(normalizedTitleKey(query).split(separator: " ").map(String.init))
        return !nameTokens.subtracting(queryTokens).isDisjoint(with: variantTokens)
    }

    static func isNonLatinText(_ s: String?) -> Bool {
        guard let s, !s.isEmpty else { return false }
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v)      // hiragana / katakana
                || (0x4E00...0x9FFF).contains(v)  // CJK unified
                || (0x3400...0x4DBF).contains(v)  // CJK ext A
                || (0xAC00...0xD7AF).contains(v)  // hangul
                || (0x0400...0x04FF).contains(v)  // cyrillic
                || (0x0590...0x05FF).contains(v)  // hebrew
                || (0x0600...0x06FF).contains(v)  // arabic
            { return true }
        }
        return false
    }

    static func normalizedTitleKey(_ raw: String) -> String {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let mapped = folded.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(mapped).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    /// TheTVDB appends a year to newer namesakes, so literal matching favors the older series
    /// before episode evidence is considered.
    static func namesQueriedTitle(_ name: String?, query normalizedQuery: String) -> Bool {
        guard let name, !normalizedQuery.isEmpty else { return false }
        let key = normalizedTitleKey(name)
        if key == normalizedQuery { return true }
        return normalizedTitleKey(stripTrailingYear(name)) == normalizedQuery
    }

    static func stripTrailingYear(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "(") else { return trimmed }
        let inner = trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)]
        guard inner.count == 4, inner.allSatisfy(\.isNumber) else { return trimmed }
        return String(trimmed[trimmed.startIndex..<open]).trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Episode-title disambiguation

    private func disambiguateByEpisodes(
        _ results: [SearchResult],
        hints: [SeriesEpisodeHint],
        query: String,
        token: String
    ) async -> SearchResult? {
        var best: (result: SearchResult, score: Int)?
        var secondBestScore = 0
        let strongThreshold = max(2, (hints.count + 1) / 2)

        let q = Self.normalizedTitleKey(query)
        let ranked = results.enumerated().map { index, result in
            (result: result, isExact: Self.namesQueriedTitle(result.name, query: q), index: index)
        }
        let ordered = ranked.sorted { a, b in
            a.isExact == b.isExact ? a.index < b.index : a.isExact
        }.map(\.result)
        for candidate in ordered.prefix(8) {
            guard let id = candidate.tvdb_id else { continue }
            let names = await episodeNames(seriesID: id, token: token)
            guard !names.isEmpty else { continue }
            var score = 0
            for hint in hints {
                let key = "\(hint.season)x\(hint.episode)"
                if let name = names[key], Self.titlesMatch(name, hint.title) { score += 1 }
            }
            if score > (best?.score ?? 0) {
                secondBestScore = best?.score ?? 0
                best = (candidate, score)
            } else if score > secondBestScore {
                secondBestScore = score
            }
        }

        guard let best else { return nil }
        if best.score >= strongThreshold, best.score > secondBestScore {
            return best.result
        }
        return nil
    }

    private func episodeNames(seriesID: String, token: String) async -> [String: String] {
        guard let url = URL(string: "\(config.apiBaseURL.absoluteString)/series/\(seriesID)/episodes/default?page=0") else { return [:] }
        let (response, _) = await MetadataHTTP.getWithStatus(
            EpisodesResponse.self, url: url, headers: ["Authorization": "Bearer \(token)"]
        )
        guard let episodes = response?.data?.episodes else { return [:] }
        var map: [String: String] = [:]
        for ep in episodes {
            guard let s = ep.seasonNumber, let n = ep.number,
                  let name = ep.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
            else { continue }
            map["\(s)x\(n)"] = name
        }
        return map
    }

    static func titlesMatch(_ a: String, _ b: String) -> Bool {
        let ta = tokens(a), tb = tokens(b)
        guard !ta.isEmpty, !tb.isEmpty else { return false }
        if ta == tb { return true }
        return ta.isSubset(of: tb) || tb.isSubset(of: ta)
    }

    private static func tokens(_ s: String) -> Set<String> {
        let mapped: [Character] = s.lowercased().unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) ? Character($0) : " "
        }
        let cleaned: String = mapped.reduce(into: "") { $0.append($1) }
        let words: [String] = cleaned.split(separator: " ").map(String.init)
        let kept: [String] = words.filter { $0.count >= 2 && Int($0) == nil }
        return Set(kept)
    }

    // MARK: - DTOs

    private struct LoginResponse: Decodable, Sendable {
        let data: TokenData?
        struct TokenData: Decodable, Sendable { let token: String? }
    }

    private struct ExtendedResponse: Decodable {
        let data: DataField?
        struct DataField: Decodable { let artworks: [Artwork]?; let image: String? }
    }

    private struct SeriesExtendedResponse: Decodable {
        let data: SeriesExtended?
    }

    private struct SeriesExtended: Decodable {
        let id: Int?
        let name: String?
        let overview: String?
        let year: String?
        let image: String?
        let genres: [Genre]?
        let remoteIds: [RemoteID]?
        let nextAired: String?
        let airsDays: AirsDays?
        let airsTime: String?
        let status: Status?
        struct Genre: Decodable { let name: String? }
        struct RemoteID: Decodable { let id: String?; let sourceName: String? }
        struct Status: Decodable { let name: String? }
        struct AirsDays: Decodable {
            let sunday: Bool?
            let monday: Bool?
            let tuesday: Bool?
            let wednesday: Bool?
            let thursday: Bool?
            let friday: Bool?
            let saturday: Bool?

            var weekdayIndices: [Int] {
                let flags = [sunday, monday, tuesday, wednesday, thursday, friday, saturday]
                return flags.enumerated().compactMap { $1 == true ? $0 + 1 : nil }
            }
        }
    }

    private struct TranslationResponse: Decodable {
        let data: Translation?
        struct Translation: Decodable {
            let name: String?
            let overview: String?
            let language: String?
        }
    }

    struct Artwork: Decodable {
        let image: String?
        let width: Int?
        let height: Int?
        let type: Int?
        var language: String?

        var isLanguageNeutral: Bool { (language ?? "").isEmpty }
        var pixelArea: Int { (width ?? 0) * (height ?? 0) }
    }

    private struct SearchResponse: Decodable {
        let data: [SearchResult]?
    }

    private struct EpisodesResponse: Decodable {
        let data: DataField?
        let links: Links?
        struct DataField: Decodable { let episodes: [Episode]? }
        struct Links: Decodable {
            let total_items: Int?
            let page_size: Int?

            var lastPageIndex: Int? {
                guard let total = total_items, let size = page_size, size > 0, total > 0 else { return nil }
                return (total - 1) / size
            }
        }
        struct Episode: Decodable {
            let number: Int?
            let seasonNumber: Int?
            let name: String?
            let aired: String?
            let overview: String?
            let runtime: Int?
            let image: String?
        }
    }

    struct SearchResult: Decodable {
        let tvdb_id: String?
        let name: String?
        let aliases: [String]?
        let overview: String?
        let image_url: String?
        let year: String?
        let genres: [String]?
        let remote_ids: [RemoteID]?

        struct RemoteID: Decodable {
            let id: String?
            let sourceName: String?
        }

        func matchesSeries(titleKey: String, year: Int) -> Bool {
            guard self.year.flatMap(Int.init) == year else { return false }
            return TVDBClient.namesQueriedTitle(name, query: titleKey)
                || (aliases ?? []).contains { TVDBClient.namesQueriedTitle($0, query: titleKey) }
        }

        func asMetadata() -> TVDBMetadata {
            var imdb: String?
            var tmdb: String?
            for remote in remote_ids ?? [] {
                guard let source = remote.sourceName?.lowercased(), let id = remote.id, !id.isEmpty else { continue }
                if source.contains("imdb") { imdb = id }
                else if source.contains("themoviedb") || source == "tmdb" { tmdb = id }
            }
            return TVDBMetadata(
                tvdbID: tvdb_id,
                imdbID: imdb,
                tmdbID: tmdb,
                overview: overview?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
                posterURL: image_url.flatMap { URL(string: $0) },
                genres: genres ?? [],
                year: year.flatMap { Int($0) },
                title: name?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            )
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

private extension CharacterSet {
    static let urlQueryValueAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=?+")
        return set
    }()
}
