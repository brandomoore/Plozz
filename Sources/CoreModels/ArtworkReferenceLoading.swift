import Foundation

/// Even a credential-free artwork reference can expose a private path. Never log the path or
/// transport representation.
public enum ArtworkNetworkFileFailure: String, Codable, Sendable, Equatable {
    case unavailable
    case empty
    case tooLarge
    case malformed
    case unsupported
    case unsafeDimensions
    case cancelled
}

package enum ArtworkResolveRetry {
    package static let maxAttempts = 3

    package static func pause() async throws {
        try await Task.sleep(for: .milliseconds(400))
    }
}

public struct ArtworkNetworkFileLoadError: Error, Sendable, Equatable {
    public let failure: ArtworkNetworkFileFailure

    public init(_ failure: ArtworkNetworkFileFailure) {
        self.failure = failure
    }
}

public protocol ArtworkNetworkFileLoading: Sendable {
    /// Prepare before taking a download permit so a slow source cannot hold up downloads from
    /// other sources.
    func prepareArtwork(_ reference: NetworkArtworkReference) async

    func artworkCacheRevision(_ reference: NetworkArtworkReference) async -> String?

    func loadArtwork(
        _ reference: NetworkArtworkReference,
        maximumBytes: Int
    ) async throws -> Data
}

public extension ArtworkNetworkFileLoading {
    func prepareArtwork(_ reference: NetworkArtworkReference) async {}
    func artworkCacheRevision(_ reference: NetworkArtworkReference) async -> String? { reference.sourceRevision }
}

public protocol ArtworkNetworkFileFailureReporting: Sendable {
    func reportArtworkFailure(
        _ failure: ArtworkNetworkFileFailure,
        for reference: NetworkArtworkReference
    ) async
}

public struct ArtworkNetworkFileService: Sendable {
    public let loader: any ArtworkNetworkFileLoading
    public let failureReporter: (any ArtworkNetworkFileFailureReporting)?

    public init(
        loader: any ArtworkNetworkFileLoading,
        failureReporter: (any ArtworkNetworkFileFailureReporting)? = nil
    ) {
        self.loader = loader
        self.failureReporter = failureReporter
    }
}
