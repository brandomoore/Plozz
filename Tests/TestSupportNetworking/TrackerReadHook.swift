import CoreNetworking
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct TrackerReadHook: HTTPClient {
    let http: RecordingHTTPClient
    let didRead: @Sendable (Endpoint) async throws -> Void

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let response = try await http.send(endpoint, baseURL: baseURL)
        try await didRead(endpoint)
        return response
    }
}
