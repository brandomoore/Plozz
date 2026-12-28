import CoreNetworking
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Simulates an account or profile change after a fixture reply but before
/// the adapter can use it to authorize its next request.
struct TrackerReadHook: HTTPClient {
    let http: RecordingHTTPClient
    let didRead: @Sendable (Endpoint) async throws -> Void

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let response = try await http.send(endpoint, baseURL: baseURL)
        try await didRead(endpoint)
        return response
    }
}
