#if canImport(SwiftUI)
import CoreNetworking
import Foundation
import CoreModels

public actor TMDbArtworkResolver {
    public static let shared = TMDbArtworkResolver()

    public struct EpisodeStillRequest: Sendable {
        public let seriesTitle: String
        public let seriesTmdbID: String?
        public let season: Int
        public let episode: Int

        public init(seriesTitle: String, seriesTmdbID: String?, season: Int, episode: Int) {
            self.seriesTitle = seriesTitle
            self.seriesTmdbID = seriesTmdbID
            self.season = season
            self.episode = episode
        }
    }

    private let token: String?
    private let imageBase = "https://image.tmdb.org/t/p/w500"
    private let backdropImageBase = "https://image.tmdb.org/t/p/w1280"
    private let backdropOriginalBase = "https://image.tmdb.org/t/p/original"
    private var backdropCache: [String: String?] = [:]
    private var stillCache: [String: URL?] = [:]
    private var seriesIDCache: [String: String?] = [:]
    private let logoImageBase = "https://image.tmdb.org/t/p/w500"
    private var companyLogoCache: [String: URL?] = [:]
    private var cache: [String: URL?] = [:]
    private var logoCache: [String: URL?] = [:]

    public init(token: String? = TMDbArtworkResolver.tokenFromBundle()) {
        self.token = token
    }

    private static let metadataSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        config.httpMaximumConnectionsPerHost = 6
        return OfflineNetworkSession.make(configuration: config)
    }()

    private static let backgroundLimiter = ConcurrencyLimiter(limit: 2)

    private static func tmdbData(_ request: URLRequest) async -> (Data, URLResponse)? {
        return try? await metadataSession.data(for: request)
    }

    public var isEnabled: Bool { token != nil }

    /// For TV, pass the series title and a nil year because the episode's air date need not
    /// match the series premiere.
    public func posterURL(title: String, year: Int?, isTV: Bool) async -> URL? {   // l10n:content — media title used as an artwork-search term
        guard let token else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let key = "\(isTV ? "tv" : "movie")|\(trimmed.lowercased())|\(year.map(String.init) ?? "")"
        if let cached = cache[key] { return cached }

        let resolved = await fetchPosterURL(title: trimmed, year: year, isTV: isTV, token: token)
        cache[key] = resolved
        return resolved
    }

    public func logoURL(title: String, year: Int?, isTV: Bool, tmdbID: String?) async -> URL? {   // l10n:content — media title used as an artwork-search term
        guard let token else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = tmdbID?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || (id?.isEmpty == false) else { return nil }

        let key = "\(isTV ? "tv" : "movie")|\(id ?? "")|\(trimmed.lowercased())|\(year.map(String.init) ?? "")"
        if let cached = logoCache[key] { return cached }

        let resolved = await fetchLogoURL(title: trimmed, year: year, isTV: isTV, tmdbID: id, token: token)
        logoCache[key] = resolved
        return resolved
    }

    public func backdropURL(title: String, year: Int?, isTV: Bool, tmdbID: String?, large: Bool = false) async -> URL? {   // l10n:content — media title used as an artwork-search term
        guard let token else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = tmdbID?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || (id?.isEmpty == false) else { return nil }

        let key = "\(isTV ? "tv" : "movie")|\(id ?? "")|\(trimmed.lowercased())|\(year.map(String.init) ?? "")"
        let path: String?
        if let cached = backdropCache[key] {
            path = cached
        } else {
            path = await fetchBackdropPath(title: trimmed, year: year, isTV: isTV, tmdbID: id, token: token)
            backdropCache[key] = path
        }
        guard let path else { return nil }
        return URL(string: (large ? backdropOriginalBase : backdropImageBase) + path)
    }

    public func episodeStillURL(seriesTitle: String, seriesTmdbID: String?, season: Int, episode: Int) async -> URL? {
        guard let token else { return nil }
        let trimmed = seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let id0 = seriesTmdbID?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || (id0?.isEmpty == false) else { return nil }

        let key = "\(id0 ?? "")|\(trimmed.lowercased())|s\(season)e\(episode)"
        if let cached = stillCache[key] { return cached }

        let seriesID: String?
        if let id0, !id0.isEmpty {
            seriesID = id0
        } else {
            seriesID = await resolveSeriesID(title: trimmed, token: token)
        }
        guard let seriesID else { stillCache[key] = .some(nil); return nil }

        let path = await fetchStillPath(seriesID: seriesID, season: season, episode: episode, token: token)
        let url = path.flatMap { URL(string: backdropImageBase + $0) }
        stillCache[key] = url
        return url
    }

    public func prefetchEpisodeStills(_ requests: [EpisodeStillRequest]) async {
        guard token != nil, !requests.isEmpty else { return }
        let maxConcurrent = 4
        await withTaskGroup(of: Void.self) { group in
            var next = 0
            func schedule(_ request: EpisodeStillRequest) {
                group.addTask {
                    await Self.backgroundLimiter.run {
                        if let url = await self.episodeStillURL(
                            seriesTitle: request.seriesTitle,
                            seriesTmdbID: request.seriesTmdbID,
                            season: request.season,
                            episode: request.episode
                        ) {
                            #if canImport(UIKit)
                            await ArtworkImageCache.shared.image(for: url, variant: .landscapeCard, background: true)
                            #else
                            _ = try? await OfflineNetworkSession.shared.data(from: url)
                            #endif
                        }
                    }
                }
            }
            while next < min(maxConcurrent, requests.count) {
                schedule(requests[next]); next += 1
            }
            while await group.next() != nil {
                if next < requests.count { schedule(requests[next]); next += 1 }
            }
        }
    }

    private func resolveSeriesID(title: String, token: String) async -> String? {   // l10n:content — media title used as an artwork-search term
        let key = title.lowercased()
        if let cached = seriesIDCache[key] { return cached }
        let id = await fetchID(title: title, year: nil, isTV: true, token: token)
        seriesIDCache[key] = id
        return id
    }

    private func fetchStillPath(seriesID: String, season: Int, episode: Int, token: String) async -> String? {   // l10n:content — TMDb API path
        guard let url = URL(string: "https://api.themoviedb.org/3/tv/\(seriesID)/season/\(season)/episode/\(episode)/images") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "accept")

        guard let (data, response) = await Self.tmdbData(request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(StillsResponse.self, from: data)
        else {
            return nil
        }
        return Self.bestBackdropPath(decoded.stills)
    }

    private func fetchBackdropPath(title: String, year: Int?, isTV: Bool, tmdbID: String?, token: String) async -> String? {   // l10n:content — media title used as an artwork-search term
        let id: String?
        if let tmdbID, !tmdbID.isEmpty {
            id = tmdbID
        } else {
            id = await fetchID(title: title, year: year, isTV: isTV, token: token)
        }
        guard let id else { return nil }

        guard let url = URL(string: "https://api.themoviedb.org/3/\(isTV ? "tv" : "movie")/\(id)/images") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "accept")

        guard let (data, response) = await Self.tmdbData(request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(ImagesResponse.self, from: data)
        else {
            return nil
        }
        return Self.bestBackdropPath(decoded.backdrops)
    }

    private static func bestBackdropPath(_ backdrops: [ImagesResponse.Image]?) -> String? {
        guard let backdrops else { return nil }
        let usable = backdrops.filter { ($0.file_path?.isEmpty == false) }
        guard !usable.isEmpty else { return nil }
        func rank(_ image: ImagesResponse.Image) -> Int {
            switch image.iso_639_1 {
            case nil, "": return 0
            case "en": return 1
            default: return 2
            }
        }
        return usable.sorted {
            let (lr, rr) = (rank($0), rank($1))
            if lr != rr { return lr < rr }
            return ($0.vote_average ?? 0) > ($1.vote_average ?? 0)
        }.first?.file_path
    }

    public func companyLogoURL(name: String) async -> URL? {
        guard let token else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let key = trimmed.lowercased()
        if let cached = companyLogoCache[key] { return cached }

        let resolved = await fetchCompanyLogoURL(name: trimmed, token: token)
        companyLogoCache[key] = resolved
        return resolved
    }

    private func fetchCompanyLogoURL(name: String, token: String) async -> URL? {
        guard var components = URLComponents(string: "https://api.themoviedb.org/3/search/company") else {
            return nil
        }
        components.queryItems = [URLQueryItem(name: "query", value: name)]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "accept")

        guard let (data, response) = await Self.tmdbData(request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(CompanySearchResponse.self, from: data)
        else {
            return nil
        }
        guard let path = Self.bestCompanyLogoPath(decoded.results, query: name) else { return nil }
        return URL(string: logoImageBase + path)
    }

    public static func bestCompanyLogoPath(_ results: [CompanySearchResponse.Company], query: String) -> String? {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let usable = results.filter {
            guard let path = $0.logo_path, !path.isEmpty else { return false }
            return !path.lowercased().hasSuffix(".svg")
        }
        guard !usable.isEmpty else { return nil }
        if let exact = usable.first(where: { ($0.name ?? "").lowercased() == normalizedQuery }) {
            return exact.logo_path
        }
        return usable.first?.logo_path
    }

    private func fetchLogoURL(title: String, year: Int?, isTV: Bool, tmdbID: String?, token: String) async -> URL? {   // l10n:content — media title used as an artwork-search term
        let id: String?
        if let tmdbID, !tmdbID.isEmpty {
            id = tmdbID
        } else {
            id = await fetchID(title: title, year: year, isTV: isTV, token: token)
        }
        guard let id else { return nil }

        guard let url = URL(string: "https://api.themoviedb.org/3/\(isTV ? "tv" : "movie")/\(id)/images") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "accept")

        guard let (data, response) = await Self.tmdbData(request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(ImagesResponse.self, from: data)
        else {
            return nil
        }
        guard let path = Self.bestLogoPath(decoded.logos) else { return nil }
        return URL(string: logoImageBase + path)
    }

    private static func bestLogoPath(_ logos: [ImagesResponse.Image]) -> String? {
        let usable = logos.filter {
            guard let p = $0.file_path, !p.isEmpty else { return false }
            return !p.lowercased().hasSuffix(".svg")
        }
        guard !usable.isEmpty else { return nil }
        func rank(_ image: ImagesResponse.Image) -> Int {
            switch image.iso_639_1 {
            case "en": return 0
            case nil, "": return 1
            default: return 2
            }
        }
        return usable.sorted {
            let (lr, rr) = (rank($0), rank($1))
            if lr != rr { return lr < rr }
            return ($0.vote_average ?? 0) > ($1.vote_average ?? 0)
        }.first?.file_path
    }

    private func fetchID(title: String, year: Int?, isTV: Bool, token: String) async -> String? {   // l10n:content — media title used as an artwork-search term
        guard var components = URLComponents(string: "https://api.themoviedb.org/3/search/\(isTV ? "tv" : "movie")") else {
            return nil
        }
        var query = [
            URLQueryItem(name: "query", value: title),
            URLQueryItem(name: "include_adult", value: "false")
        ]
        if let year {
            query.append(URLQueryItem(name: isTV ? "first_air_date_year" : "year", value: String(year)))
        }
        components.queryItems = query
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "accept")

        guard let (data, response) = await Self.tmdbData(request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(IDSearchResponse.self, from: data),
              let id = decoded.results.first?.id
        else {
            return nil
        }
        return String(id)
    }

    private func fetchPosterURL(title: String, year: Int?, isTV: Bool, token: String) async -> URL? {   // l10n:content — media title used as an artwork-search term
        guard var components = URLComponents(string: "https://api.themoviedb.org/3/search/\(isTV ? "tv" : "movie")") else {
            return nil
        }
        var query = [
            URLQueryItem(name: "query", value: title),
            URLQueryItem(name: "include_adult", value: "false")
        ]
        if let year {
            query.append(URLQueryItem(name: isTV ? "first_air_date_year" : "year", value: String(year)))
        }
        components.queryItems = query
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "accept")

        guard let (data, response) = await Self.tmdbData(request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(SearchResponse.self, from: data),
              let path = decoded.results.first(where: { $0.poster_path?.isEmpty == false })?.poster_path
        else {
            return nil
        }
        return URL(string: imageBase + path)
    }

    public static func tokenFromBundle(_ bundle: Bundle = .main) -> String? {
        guard let raw = bundle.object(forInfoDictionaryKey: "TMDBBearerToken") as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("$(") else { return nil }
        return trimmed
    }

    private struct SearchResponse: Decodable {
        let results: [Result]
        struct Result: Decodable { let poster_path: String? }
    }

    private struct IDSearchResponse: Decodable {
        let results: [Result]
        struct Result: Decodable { let id: Int }
    }

    private struct ImagesResponse: Decodable {
        let logos: [Image]
        let backdrops: [Image]?
        struct Image: Decodable {
            let file_path: String?
            let iso_639_1: String?
            let vote_average: Double?
        }
    }

    private struct StillsResponse: Decodable {
        let stills: [ImagesResponse.Image]?
    }

    public struct CompanySearchResponse: Decodable {
        public let results: [Company]
        public struct Company: Decodable {
            public let logo_path: String?
            public let name: String?

            public init(logo_path: String?, name: String?) {
                self.logo_path = logo_path
                self.name = name
            }
        }
    }

}
#endif
