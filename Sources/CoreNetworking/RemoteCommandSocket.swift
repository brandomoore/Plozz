import CoreModels
import Foundation

public enum RemoteCommandSocket {
    private final class RedirectRefusal: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 90
        return OfflineNetworkSession.make(configuration: configuration, delegate: RedirectRefusal())
    }()

    public static func url(_ base: URL, path: String, query: [URLQueryItem] = []) throws -> URL {
        guard var parts = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false) else {
            throw AppError.invalidResponse
        }
        switch parts.scheme?.lowercased() {
        case "https": parts.scheme = "wss"
        case "http": parts.scheme = "ws"
        default: throw AppError.invalidResponse
        }
        if !query.isEmpty { parts.queryItems = query }
        guard let url = parts.url else { throw AppError.invalidResponse }
        return url
    }

    public static func run(
        _ request: URLRequest, greeting: String? = nil, keepAlive: String? = nil,
        receive: @escaping @Sendable (Data) async -> [String]
    ) async throws {
        try OfflineMode.shared.requireNetworkAccess()
        let socket = session.webSocketTask(with: request)
        try await withTaskCancellationHandler {
            defer { socket.cancel(with: .goingAway, reason: nil) }
            socket.resume()
            if let greeting { try await socket.send(.string(greeting)) }
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    while true {
                        try await Task.sleep(for: .seconds(30))
                        if let keepAlive { try await socket.send(.string(keepAlive)) } else { socket.sendPing { _ in } }
                    }
                }
                group.addTask {
                    while true {
                        let data = switch try await socket.receive() {
                        case .string(let text): Data(text.utf8)
                        case .data(let data): data
                        @unknown default: Data()
                        }
                        for reply in await receive(data) { try await socket.send(.string(reply)) }
                    }
                }
                defer { group.cancelAll() }
                try await group.next()
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }
}
