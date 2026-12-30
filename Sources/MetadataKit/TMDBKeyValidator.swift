import Foundation
import CoreModels

public struct TMDBKeyValidator: Sendable {
    public init() {}

    public func validate(_ token: String) async -> TMDBKeyValidationResult {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: "https://api.themoviedb.org/3/authentication") else {
            return .invalid
        }
        let outcome = await MetadataHTTP.getOutcome(
            AuthResponse.self,
            url: url,
            headers: ["Authorization": "Bearer \(trimmed)"]
        )
        switch outcome {
        case .success, .empty:
            return .valid
        case .unauthorized:
            return .invalid
        case .rateLimited, .transient:
            return .unreachable
        }
    }

    private struct AuthResponse: Decodable, Sendable {
        let success: Bool?
    }
}
