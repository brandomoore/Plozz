import Foundation
import CoreModels
import CoreNetworking
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class RecordingHTTPClient: HTTPClient, @unchecked Sendable {
    struct Sent {
        let baseURL: URL
        let path: String
        let queryItems: [URLQueryItem]
        let headers: [String: String]
        let body: Data?
        let allowsRequestCoalescing: Bool
        var json: [String: Any]? {
            guard let body else { return nil }
            return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        }
    }

    struct Stub {
        var status: Int
        var body: Data
        var headers: [String: String]
    }

    private var responses: [String: [Stub]] = [:]
    var error: AppError?
    private(set) var sent: [Sent] = []
    private let lock = NSLock()

    func stub(
        pathSuffix: String,
        json: String,
        status: Int = 200,
        headers: [String: String] = [:]
    ) {
        lock.lock(); defer { lock.unlock() }
        responses[pathSuffix, default: []].append(
            Stub(status: status, body: Data(json.utf8), headers: headers)
        )
    }

    func stubEmpty(pathSuffix: String, status: Int = 201) {
        stub(pathSuffix: pathSuffix, json: "{}", status: status)
    }

    var sentPaths: [String] { lock.lock(); defer { lock.unlock() }; return sent.map(\.path) }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await sendRaw(endpoint, baseURL: baseURL)
        switch response.statusCode {
        case 200...299:
            return (data, response)
        case 401, 403: throw AppError.unauthorized
        case 404: throw AppError.notFound
        case 409: throw AppError.conflict
        default: throw AppError.invalidResponse
        }
    }

    func sendRaw(
        _ endpoint: Endpoint,
        baseURL: URL
    ) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        sent.append(Sent(
            baseURL: baseURL,
            path: endpoint.path,
            queryItems: endpoint.queryItems,
            headers: endpoint.headers,
            body: endpoint.body,
            allowsRequestCoalescing: endpoint.allowsRequestCoalescing
        ))
        if let error { lock.unlock(); throw error }
        let matchKey = responses.keys
            .filter { endpoint.path.hasSuffix($0) }
            .max { $0.count < $1.count }
        let match = matchKey.flatMap { responses[$0] }
        let stub: Stub
        if var queue = match, !queue.isEmpty {
            stub = queue.count > 1 ? queue.removeFirst() : queue[0]
            if let matchKey { responses[matchKey] = queue }
        } else {
            lock.unlock()
            throw AppError.notFound
        }
        lock.unlock()

        return (
            stub.body,
            HTTPURLResponse(
                url: baseURL,
                statusCode: stub.status,
                httpVersion: nil,
                headerFields: stub.headers
            )!
        )
    }
}
