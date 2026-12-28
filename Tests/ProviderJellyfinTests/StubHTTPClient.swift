import Foundation
import CoreModels
import CoreNetworking
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Configurable `HTTPClient` test double matching by path suffix.
final class StubHTTPClient: HTTPClient, @unchecked Sendable {
    struct Stub { var status: Int = 200; var body: Data }
    private struct RegisteredStub {
        let suffix: String
        let requiredQueryItems: [URLQueryItem]
        let stub: Stub
    }

    private var responses: [RegisteredStub] = []
    private var queues: [String: [Stub]] = [:]
    var error: AppError?
    /// Guards the request-recording arrays below: the provider now issues several
    /// row requests **concurrently** (library-scoped Continue Watching/Latest fan
    /// out per library), so two `send(_:)` calls can race on these without a lock.
    private let lock = NSLock()
    private(set) var sentPaths: [String] = []
    private(set) var sentMethods: [HTTPMethod] = []
    private(set) var sentBodies: [String: Data] = [:]
    private(set) var sentQueryItems: [[URLQueryItem]] = []
    private(set) var sentHeaders: [[String: String]] = []
    private(set) var sentBaseURLs: [URL] = []
    private(set) var sentRedirectPolicies: [Endpoint.RedirectPolicy] = []
    private(set) var playbackTimeoutPaths: [String] = []

    func stub(pathSuffix: String, json: String, status: Int = 200) {
        stub(pathSuffix: pathSuffix, requiring: [], json: json, status: status)
    }

    func stubPresentation(_ id: String, user: String = "u1", kind: ProviderKind = .jellyfin, json: String) {
        if kind == .emby {
            stub(pathSuffix: "/Users/\(user)/Items/\(id)", json: json)
        } else {
            stub(pathSuffix: "/Users/\(user)/Items", requiring: [.init(name: "Ids", value: id)],
                 json: #"{"Items":[\#(json)]}"#)
        }
    }

    func stub(
        pathSuffix: String,
        requiring queryItems: [URLQueryItem],
        json: String,
        status: Int = 200
    ) {
        responses.append(
            RegisteredStub(
                suffix: pathSuffix,
                requiredQueryItems: queryItems,
                stub: Stub(status: status, body: Data(json.utf8))
            )
        )
    }

    func stubSequence(pathSuffix: String, jsons: [String]) {
        queues[pathSuffix, default: []].append(
            contentsOf: jsons.map { Stub(body: Data($0.utf8)) }
        )
    }

    /// All query items sent for the most recent request whose path ends in `suffix`.
    func queryItems(forPathSuffix suffix: String) -> [URLQueryItem]? {
        lock.lock()
        defer { lock.unlock() }
        for (index, path) in sentPaths.enumerated().reversed() where path.hasSuffix(suffix) {
            return sentQueryItems[index]
        }
        return nil
    }

    /// The HTTP method of the most recent request whose path ends in `suffix`.
    func method(forPathSuffix suffix: String) -> HTTPMethod? {
        lock.lock()
        defer { lock.unlock() }
        for (index, path) in sentPaths.enumerated().reversed() where path.hasSuffix(suffix) {
            return sentMethods[index]
        }
        return nil
    }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        sentPaths.append(endpoint.path)
        if endpoint.usesPlaybackTimeout { playbackTimeoutPaths.append(endpoint.path) }
        sentMethods.append(endpoint.method)
        if let body = endpoint.body { sentBodies[endpoint.path] = body }
        sentQueryItems.append(endpoint.queryItems)
        sentHeaders.append(endpoint.headers)
        sentBaseURLs.append(baseURL)
        sentRedirectPolicies.append(endpoint.redirectPolicy)
        let queuedKey = queues.keys.first {
            endpoint.path.hasSuffix($0) && !(queues[$0]?.isEmpty ?? true)
        }
        let queued: Stub? = queuedKey.flatMap { key in
            queues[key]?.removeFirst()
        }
        lock.unlock()
        if let error { throw error }
        guard let match = queued
            ?? responses.first(where: {
                endpoint.path.hasSuffix($0.suffix)
                    && $0.requiredQueryItems.allSatisfy(endpoint.queryItems.contains)
            })?.stub else {
            throw AppError.notFound
        }
        switch match.status {
        case 200...299:
            return (match.body, HTTPURLResponse(url: baseURL.appendingPathComponent(endpoint.path), statusCode: match.status, httpVersion: nil, headerFields: nil)!)
        case 401, 403: throw AppError.unauthorized
        case 404: throw AppError.notFound
        default: throw AppError.invalidResponse
        }
    }
}
