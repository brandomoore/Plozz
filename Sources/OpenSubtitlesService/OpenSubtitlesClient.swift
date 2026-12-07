import CoreModels
import CoreNetworking
import CoreSecureStore
import Foundation

public struct OpenSubtitlesClient: Sendable {
    public static let configured: Self? = {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "OpenSubtitlesAPIKey") as? String else { return nil }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.hasPrefix("$(") else { return nil }
        return Self(key: key)
    }()

    private let key: String
    private let http: any HTTPClient
    private let agent: String
    private var profileID: String?
    private let store: any SecureStoring

    public init(key: String, http: any HTTPClient = URLSessionHTTPClient(session: .plozzSignIn),
                store: any SecureStoring = KeychainStore(service: "com.plozz.opensubtitles", userIndependent: false)) {
        self.key = key
        self.http = http
        self.store = store
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        agent = "Plozz v\(version)"
    }

    public func scoped(to profileID: String) -> Self {
        var client = self
        client.profileID = profileID
        return client
    }

    private struct Login: Codable {
        let token: String
        let base_url: String?
        var host: String? {
            let host = base_url ?? "api.opensubtitles.com"
            return ["api.opensubtitles.com", "vip-api.opensubtitles.com"].contains(host) ? host : nil
        }
    }

    private func viewer() throws -> Login? {
        guard let profileID, let saved = try store.readString(for: profileID) else { return nil }
        let login = try JSONDecoder().decode(Login.self, from: Data(saved.utf8))
        guard login.host != nil, !login.token.isEmpty else { throw AppError.invalidResponse }
        return login
    }

    public func hasViewer() throws -> Bool { try viewer() != nil }

    public func signIn(username: String, password: String) async throws {
        guard let profileID else { throw RemoteSubtitleError.serviceAccess }
        let body = try JSONEncoder().encode(["username": username, "password": password])
        let response = try await api("/login", body: body)
        let login = try JSONDecoder().decode(Login.self, from: response)
        guard login.host != nil, !login.token.isEmpty else { throw AppError.invalidResponse }
        try Task.checkCancellation()
        try store.setString(String(decoding: try JSONEncoder().encode(login), as: UTF8.self), for: profileID)
    }

    public func signOut() throws {
        guard let profileID else { throw RemoteSubtitleError.serviceAccess }
        try store.removeValue(for: profileID)
    }

    public struct Query: Sendable {
        let parameters: [String: String]
        let releaseStem: String?
        let movieTitles: Set<String>

        public init?(request: PlaybackRequest) {
            let item = request.item
            guard !request.usesUnidentifiedDiscTimeline, !request.suppressOrdinaryWatchReporting,
                  item.kind == .movie || item.kind == .episode else { return nil }
            let filename = PlaybackRequest.sourceFileName(from: request.sourceFileName)
            releaseStem = filename.map { ($0 as NSString).deletingPathExtension.lowercased() }
            movieTitles = Set([item.title, item.originalTitle].compactMap { $0 }
                .map(MediaItemIdentity.normalizedTitle).filter { !$0.isEmpty })
            let ids = item.providerIDs
            func imdb(_ key: String) -> String? {
                guard let raw = ids.first(where: { $0.key.lowercased() == key })?.value,
                      raw.hasPrefix("tt"), let number = UInt64(raw.dropFirst(2)), number > 0 else { return nil }
                return String(number)
            }
            var params: [String: String] = [:]
            if item.kind == .episode {
                params["type"] = "episode"
                if let season = item.seasonNumber, let episode = item.episodeNumber {
                    params["season_number"] = String(season)
                    params["episode_number"] = String(episode)
                }
                if let id = imdb("imdb") {
                    params["imdb_id"] = id
                } else if let id = imdb("seriesimdb"), params["episode_number"] != nil {
                    params["parent_imdb_id"] = id
                } else if let series = item.parentTitle, !series.isEmpty, params["episode_number"] != nil {
                    params["query"] = series.lowercased()
                } else {
                    params["query"] = releaseStem
                }
            } else if let id = imdb("imdb") {
                params["type"] = "movie"
                params["imdb_id"] = id
            } else {
                params["type"] = "movie"
                params["query"] = item.title.lowercased()
                if let year = item.productionYear { params["year"] = String(year) }
            }
            guard params["imdb_id"] != nil || params["parent_imdb_id"] != nil ||
                    params["query"].map({ !$0.isEmpty && !$0.contains("/") && !$0.contains("\\") && !$0.contains("?") }) == true
            else { return nil }
            parameters = params
        }

        func matchesRelease(_ name: String) -> Bool {
            // A plain title or S01E01 identifies content, not a particular encode.
            guard let releaseStem,
                  releaseStem.range(of: #"(?:^|[ ._-])(?:2160p|1080[pi]|720p|576p|480p|bluray|web[.-]?dl|webrip|hdtv|dvdrip|remux)(?:$|[ ._-])"#,
                                    options: .regularExpression) != nil else { return false }
            return name.lowercased() == releaseStem
        }
    }

    public func search(_ query: Query, language: String) async throws -> [RemoteSubtitle] {
        var params = query.parameters
        let code = language.lowercased().replacingOccurrences(of: "_", with: "-")
        params["languages"] = ["pt-br", "zh-cn", "zh-tw", "es-la"].contains(code) ? code : LanguageMatch.normalized(code)
        let data = try await api("/subtitles", query: params)
        let rows = try JSONDecoder().decode(SearchPage.self, from: data).data
        var seen = Set<Int>()
        return rows.flatMap { row -> [RemoteSubtitle] in
            let a = row.attributes
            // The live API treats a title query as fuzzy, even with a movie type and year.
            if query.parameters["type"] == "movie", query.parameters["query"] != nil {
                guard let feature = a.feature_details, let title = feature.title,
                      query.movieTitles.contains(MediaItemIdentity.normalizedTitle(title)),
                      query.parameters["year"].map({ $0 == feature.year.map(String.init) }) ?? true
                else { return [] }
            }
            return a.files.compactMap { file in
                guard file.file_id > 0, seen.insert(file.file_id).inserted else { return nil }
                let name = file.file_name ?? a.release ?? String(file.file_id)
                let stem = (name as NSString).deletingPathExtension
                let exact = a.files.count == 1 && (query.matchesRelease(a.release ?? "") ||
                    query.matchesRelease(name) || query.matchesRelease(stem))
                var result = RemoteSubtitle(
                    id: "opensubtitles:file:\(file.file_id)", name: name, providerName: "OpenSubtitles",
                    language: a.language, format: "srt", downloadCount: a.download_count,
                    isForced: a.foreign_parts_only == true, isHearingImpaired: a.hearing_impaired == true
                )
                result.openSubtitlesFile = .init(id: file.file_id, matchesRelease: exact)
                return result
            }
        }
    }

    public func downloadLink(fileID: Int) async throws -> URL {
        struct Body: Encodable { let file_id: Int; let sub_format = "srt" }
        struct Ticket: Decodable { let link: URL }
        let body = try JSONEncoder().encode(Body(file_id: fileID))
        let data = try await api("/download", body: body)
        let url = try JSONDecoder().decode(Ticket.self, from: data).link
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased(), host == "opensubtitles.com" || host.hasSuffix(".opensubtitles.com") else {
            throw AppError.invalidResponse
        }
        return url
    }

    private func api(_ path: String, query: [String: String] = [:], body: Data? = nil) async throws -> Data {
        var endpoint = Endpoint(
            method: body == nil ? .get : .post, path: "/api/v1" + path,
            queryItems: query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]) },
            headers: ["Api-Key": key, "User-Agent": agent, "Accept": "application/json"],
            body: body, redirectPolicy: body == nil ? .sameOrigin : .doNotFollow,
            allowsAutomaticAddressRetry: false
        )
        if body != nil { endpoint.headers["Content-Type"] = "application/json" }
        endpoint.redactsURLForLogging = true
        endpoint.maximumResponseBytes = 2 * 1_024 * 1_024
        var base = URL(string: "https://api.opensubtitles.com")!
        if path != "/login", let viewer = try viewer() {
            guard let host = viewer.host, let approved = URL(string: "https://\(host)") else { throw AppError.invalidResponse }
            base = approved
            endpoint.headers["Authorization"] = "Bearer \(viewer.token)"
        }
        let (data, response) = try await http.sendRaw(endpoint, baseURL: base)
        switch response.statusCode {
        case 200...299: return data
        case 401 where path != "/login" && endpoint.headers["Authorization"] != nil:
            throw RemoteSubtitleError.viewerExpired
        case 401, 403: throw RemoteSubtitleError.serviceAccess
        case 406 where path == "/download": throw RemoteSubtitleError.downloadAllowance
        case 429: throw RemoteSubtitleError.serviceBusy
        default: throw AppError.invalidResponse
        }
    }

    private struct SearchPage: Decodable {
        let data: [Row]
        struct Row: Decodable { let attributes: Attributes }
        struct Attributes: Decodable {
            let feature_details: Feature?
            let language: String
            let release: String?
            let hearing_impaired, foreign_parts_only: Bool?
            let download_count: Int?
            let files: [File]
        }
        struct Feature: Decodable { let title: String?; let year: Int? }
        struct File: Decodable { let file_id: Int; let file_name: String? }
    }
}
