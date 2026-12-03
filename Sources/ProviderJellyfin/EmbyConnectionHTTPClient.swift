import CoreModels
import CoreNetworking
import Foundation
import Synchronization

/// One verified local credential per provider connection, shared by browsing and playback.
final class EmbyConnectionToken: Sendable {
    private let load: @Sendable () async throws -> String
    private let requests = SharedAsyncRequests<Bool, String>()
    private let value = Mutex<String?>(nil)
    var current: String? { value.withLock { $0 } }

    init(_ load: @escaping @Sendable () async throws -> String) { self.load = load }

    func resolve() async throws -> String {
        try Task.checkCancellation()
        if let current { return current }
        return try await requests.run(key: true) { [self] in
            if let current { return current }
            let token = try await load()
            try Task.checkCancellation()
            value.withLock { $0 = token }
            return token
        }
    }
}

struct EmbyConnectionHTTPClient: HTTPClient {
    let transport: any HTTPClient
    let device: JellyfinDeviceProfile
    let token: EmbyConnectionToken

    private func authorized(_ request: Endpoint) async throws -> Endpoint {
        var request = request
        if request.headers["Authorization"] != nil {
            request.headers["Authorization"] = device.authorizationHeaderValue(token: try await token.resolve())
        }
        return request
    }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        try await transport.send(authorized(endpoint), baseURL: baseURL)
    }

    func sendRaw(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        try await transport.sendRaw(authorized(endpoint), baseURL: baseURL)
    }
}
