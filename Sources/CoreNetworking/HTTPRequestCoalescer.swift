import CoreModels
import Foundation

public actor HTTPRequestCoalescer {
    public static let shared = HTTPRequestCoalescer()

    public struct Key: Hashable, Sendable {
        public let method: String
        public let url: String
        public let headers: String
        public let lane: String
        public let redirectPolicy: Endpoint.RedirectPolicy

        public init(
            method: String, url: String, headers: String, lane: String = "",
            redirectPolicy: Endpoint.RedirectPolicy = .follow
        ) {
            self.method = method
            self.url = url
            self.headers = headers
            self.lane = lane
            self.redirectPolicy = redirectPolicy
        }
    }

    public struct Payload: @unchecked Sendable {
        public let data: Data
        public let response: URLResponse

        public init(data: Data, response: URLResponse) {
            self.data = data
            self.response = response
        }
    }

    private let requests = SharedAsyncRequests<Key, Payload>()

    public init() {}

    public func perform(
        key: Key,
        operation: @escaping @Sendable () async throws -> Payload
    ) async throws -> (payload: Payload, joined: Bool) {
        let result = try await requests.perform(key: key, operation: operation)
        return (result.value, result.joined)
    }

    func inFlightCount() async -> Int { await requests.inFlightCount }
    func waitingReaderCount() async -> Int { await requests.waitingReaderCount }
}
