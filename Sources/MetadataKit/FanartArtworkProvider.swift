import CoreModels
import CoreNetworking
import CoreSecureStore
import Foundation

actor FanartArtworkProvider: ArtworkProvider {
    let id = "fanart"
    static let shared = FanartArtworkProvider()
    private let http: any HTTPClient
    private let project: String?
    private let personal: @Sendable () -> String?
    private var pending: [String: Task<Images?, Never>] = [:]
    private var recent: [String: (expires: Date, images: Images)] = [:]
    private var retryAfter = Date.distantPast

    init(http: any HTTPClient = URLSessionHTTPClient(), project: String? = FanartKeys.project,
         personal: @escaping @Sendable () -> String? = { FanartKeys.personal }) {
        self.http = http
        self.project = project
        self.personal = personal
    }

    struct Image: Decodable, Sendable {
        let url: URL
        let lang: String?
    }
    typealias Images = [String: [Image]]

    static func path(_ query: MetadataQuery) -> String? {
        let subject = query.seriesScoped
        let ids = subject.providerIDs
        if subject.kind == .movie {
            if let raw = ids.providerID(.tmdb), let id = Int(raw), id > 0 { return "/v3/movies/\(id)" }
            if let id = ids.providerID(.imdb), id.wholeMatch(of: #/tt[0-9]+/#) != nil { return "/v3/movies/\(id)" }
        } else if subject.kind == .series, let raw = ids.providerID(.tvdb), let id = Int(raw), id > 0 {
            return "/v3/tv/\(id)"
        }
        return nil
    }

    func artworkURL(_ kind: ArtworkKind, for query: MetadataQuery) async -> URL? {
        guard kind != .thumbnail, let path = Self.path(query), let project, !Task.isCancelled else { return nil }
        let movie = query.kind == .movie
        let fields: [String]
        switch kind {
        case .logo: fields = movie ? ["hdmovielogo", "movielogo"] : ["hdtvlogo", "clearlogo"]
        case .hero: fields = movie ? ["moviebackground"] : ["showbackground"]
        case .poster: fields = movie ? ["movieposter"] : ["tvposter"]
        case .thumbnail: return nil
        }
        guard let images = await lookup(path, project: project), !Task.isCancelled else { return nil }
        let offered: [Image] = fields.flatMap { images[$0] ?? [] }
        let candidates = offered.filter { image in
            guard image.url.scheme == "https", let host = image.url.host else { return false }
            return host == "fanart.tv" || host.hasSuffix(".fanart.tv")
        }
        let languages = kind == .hero ? ["", "00", query.artworkLanguage] : [query.artworkLanguage, "", "00", "en"]
        for language in languages {
            if let image = candidates.first(where: { ($0.lang ?? "") == language }) { return image.url }
        }
        return nil
    }

    private func lookup(_ path: String, project: String) async -> Images? {
        let client = personal()
        let key = path + (client.map { WatchlistReconciliationIdentity.credential($0) } ?? "")
        if let hit = recent[key], hit.expires > Date() { return hit.images }
        if let task = pending[key] { return await task.value }
        guard retryAfter <= Date(), pending.count < 4 else { return nil }
        let task = Task { await fetch(path, project: project, client: client) }
        pending[key] = task
        defer { pending[key] = nil }
        guard let images = await task.value else { return nil }
        if recent.count >= 128 { recent.removeAll(keepingCapacity: true) }
        recent[key] = (Date().addingTimeInterval(3600), images)
        return images
    }

    private func fetch(_ path: String, project: String, client: String?) async -> Images? {
        var endpoint = Endpoint(path: path, headers: ["api-key": project], redirectPolicy: .doNotFollow)
        endpoint.headers["client-key"] = client
        endpoint.maximumResponseBytes = 4_000_000
        endpoint.redactsURLForLogging = true
        do {
            let (data, response) = try await http.sendRaw(endpoint, baseURL: URL(string: "https://webservice.fanart.tv")!)
            switch response.statusCode {
            case 404: return [:]
            case 429:
                let seconds = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 300
                retryAfter = Date().addingTimeInterval(max(60, seconds))
                return nil
            case 200:
                // The response mixes image arrays with scalar title and identifier fields.
                return try JSONDecoder().decode(Payload.self, from: data).images
            default:
                PlozzLog.app.error("Fanart.tv artwork request failed (\(response.statusCode))")
                return nil
            }
        } catch {
            if !Task.isCancelled { PlozzLog.app.error("Fanart.tv artwork unavailable") }
            return nil
        }
    }

    private struct Payload: Decodable {
        enum Field: String, CodingKey {
            case hdmovielogo, movielogo, hdtvlogo, clearlogo, moviebackground, showbackground, movieposter, tvposter
        }
        let images: Images
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Field.self)
            images = try Dictionary(uniqueKeysWithValues: container.allKeys.map {
                ($0.rawValue, try container.decode([Image].self, forKey: $0))
            })
        }
    }
}
