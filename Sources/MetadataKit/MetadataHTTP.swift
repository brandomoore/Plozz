import CoreNetworking
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum MetadataHTTP {
    static let userAgent = "Plozz/1.0 (+https://github.com/thatcube/Plozz)"

    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        config.requestCachePolicy = .useProtocolCachePolicy
        return OfflineNetworkSession.make(configuration: config)
    }()

    static func get<T: Decodable>(
        _ type: T.Type,
        url: URL,
        accept: String = "application/json",
        headers: [String: String] = [:],
        decoder: JSONDecoder = JSONDecoder()
    ) async -> T? {
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return await perform(type, request: request, decoder: decoder)
    }

    static func postJSON<T: Decodable>(
        _ type: T.Type,
        url: URL,
        body: [String: Any],
        decoder: JSONDecoder = JSONDecoder()
    ) async -> T? {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard request.httpBody != nil else { return nil }
        return await perform(type, request: request, decoder: decoder)
    }

    static func getWithStatus<T: Decodable>(
        _ type: T.Type,
        url: URL,
        accept: String = "application/json",
        headers: [String: String] = [:],
        decoder: JSONDecoder = JSONDecoder(),
        session: URLSession = MetadataHTTP.session
    ) async -> (value: T?, reachable: Bool) {
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return await performWithStatus(type, request: request, decoder: decoder, session: session)
    }

    enum Outcome<T: Sendable>: Sendable {
        case success(T)
        case empty
        case unauthorized
        case rateLimited(retryAfter: TimeInterval?)
        case transient
    }

    static func getOutcome<T: Decodable>(
        _ type: T.Type,
        url: URL,
        accept: String = "application/json",
        headers: [String: String] = [:],
        decoder: JSONDecoder = JSONDecoder()
    ) async -> Outcome<T> {
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        guard let (data, response) = try? await session.data(for: request) else {
            return .transient
        }
        if let http = response as? HTTPURLResponse {
            let code = http.statusCode
            switch code {
            case 200...299:
                if let value = try? decoder.decode(T.self, from: data) { return .success(value) }
                return .empty
            case 404:
                return .empty
            case 401, 403:
                return .unauthorized
            case 429:
                return .rateLimited(retryAfter: retryAfterSeconds(http))
            default:
                return .transient
            }
        }
        if let value = try? decoder.decode(T.self, from: data) { return .success(value) }
        return .transient
    }

    static func retryAfterSeconds(_ response: HTTPURLResponse) -> TimeInterval? {
        guard let raw = (response.value(forHTTPHeaderField: "Retry-After"))?
            .trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if let seconds = TimeInterval(raw) { return max(0, seconds) }
        return nil
    }

    private static func perform<T: Decodable>(
        _ type: T.Type,
        request: URLRequest,
        decoder: JSONDecoder
    ) async -> T? {
        await performWithStatus(type, request: request, decoder: decoder).value
    }

    private static func performWithStatus<T: Decodable>(
        _ type: T.Type,
        request: URLRequest,
        decoder: JSONDecoder,
        session: URLSession = MetadataHTTP.session
    ) async -> (value: T?, reachable: Bool) {
        guard let (data, response) = try? await session.data(for: request) else {
            return (nil, false)
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            return (nil, nonSuccessIsAuthoritative(http.statusCode))
        }
        guard let value = try? decoder.decode(T.self, from: data) else { return (nil, false) }
        return (value, true)
    }

    /// LRCLIB can return 400 for tracks beyond its 3,600-second limit. Of the error statuses,
    /// only 404 confirms missing lyrics.
    static func nonSuccessIsAuthoritative(_ statusCode: Int) -> Bool {
        statusCode == 404
    }
}

func metadataEscaped(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
}
