import Foundation
import CryptoKit
import CoreModels
import CoreNetworking

struct LastFmClient: Sendable {
    let config: LastFmConfig
    let http: HTTPClient

    init(config: LastFmConfig, http: HTTPClient) {
        self.config = config
        self.http = http
    }

    private var baseURL: URL { config.apiBaseURL }
    private static let apiPath = "/2.0/"

    // MARK: - Auth

    func getToken() async throws -> String {
        let params = signed(["method": "auth.getToken"])
        let endpoint = Endpoint(
            method: .get,
            path: Self.apiPath,
            queryItems: params.map { URLQueryItem(name: $0.key, value: $0.value) },
            allowsRequestCoalescing: false
        )
        let json = try await sendJSON(endpoint)
        if let token = json["token"] as? String { return token }
        throw Self.error(from: json)
    }

    func getSession(token: String) async throws -> LastFmTokens {
        let params = signed(["method": "auth.getSession", "token": token])
        let endpoint = Endpoint(
            method: .get,
            path: Self.apiPath,
            queryItems: params.map { URLQueryItem(name: $0.key, value: $0.value) },
            allowsRequestCoalescing: false
        )
        let json = try await sendJSON(endpoint)
        if let session = json["session"] as? [String: Any],
           let key = session["key"] as? String {
            let name = session["name"] as? String ?? "Last.fm"
            return LastFmTokens(sessionKey: key, username: name)
        }
        throw Self.error(from: json)
    }

    // MARK: - Scrobbling

    func updateNowPlaying(_ params: LastFmTrackParams, sessionKey: String) async throws {
        var body = params.formFields
        body["method"] = "track.updateNowPlaying"
        body["sk"] = sessionKey
        _ = try await sendJSON(postEndpoint(signed(body)))
    }

    func scrobble(_ params: LastFmTrackParams, timestamp: Int, sessionKey: String) async throws {
        var body = params.formFields
        body["method"] = "track.scrobble"
        body["sk"] = sessionKey
        body["timestamp"] = String(timestamp)
        _ = try await sendJSON(postEndpoint(signed(body)))
    }

    // MARK: - Request building

    private func signed(_ params: [String: String]) -> [String: String] {
        var result = params
        result["api_key"] = config.apiKey ?? ""
        let signatureBase = result
            .sorted { $0.key < $1.key }
            .map { $0.key + $0.value }
            .joined()
        result["api_sig"] = Self.md5(signatureBase + (config.sharedSecret ?? ""))
        result["format"] = "json"
        return result
    }

    private func postEndpoint(_ params: [String: String]) -> Endpoint {
        let body = params
            .map { "\(Self.formEncode($0.key))=\(Self.formEncode($0.value))" }
            .joined(separator: "&")
        return Endpoint(
            method: .post,
            path: Self.apiPath,
            headers: ["Content-Type": "application/x-www-form-urlencoded"],
            body: Data(body.utf8)
        )
    }

    /// Last.fm can return API errors in HTTP 200 bodies. During authorization polling, a 403
    /// can also mean the token is still pending (code 14).
    private func sendJSON(_ endpoint: Endpoint) async throws -> [String: Any] {
        let data: Data
        do {
            (data, _) = try await http.send(endpoint, baseURL: baseURL)
        } catch AppError.unauthorized {
            throw LastFmAPIError(code: 14, message: "Token not authorized")  // l10n:content — diagnostic only, never displayed
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private static func error(from json: [String: Any]) -> LastFmAPIError {
        let code = (json["error"] as? Int) ?? 0
        let message = (json["message"] as? String) ?? "Last.fm error \(code)"
        return LastFmAPIError(code: code, message: message)
    }

    // MARK: - Primitives

    static func md5(_ string: String) -> String {
        Insecure.MD5.hash(data: Data(string.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

struct LastFmTrackParams: Equatable {
    var artist: String
    var track: String
    var album: String?
    var durationSeconds: Int?

    init?(_ track: MusicTrack, durationSeconds: TimeInterval) {
        let artist = track.artistName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !artist.isEmpty, !title.isEmpty else { return nil }
        self.artist = artist
        self.track = title
        if let album = track.albumTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
            self.album = album
        }
        if durationSeconds > 0 {
            self.durationSeconds = Int(durationSeconds.rounded())
        }
    }

    var formFields: [String: String] {
        var fields = ["artist": artist, "track": track]
        if let album { fields["album"] = album }
        if let durationSeconds { fields["duration"] = String(durationSeconds) }
        return fields
    }
}
