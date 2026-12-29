import CoreModels
import Foundation
import MediaTransportCore
import ProviderShare

/// Credential-safe AppShell adapter from CoreModels' artwork boundary to the
/// existing direct-file resolver. It is deliberately display-time only: no path,
/// URL, or credential leaves this type.
package struct MediaShareArtworkLoader: ArtworkNetworkFileLoading, ArtworkNetworkFileFailureReporting {
    private let resolver: any MediaTransportNetworkFileResolving
    private let catalogCoordinator: ShareCatalogCoordinator

    package init(resolver: any MediaTransportNetworkFileResolving, catalogCoordinator: ShareCatalogCoordinator) {
        // Taking playback admission for each poster would repeatedly drain an active library scan.
        self.resolver = resolver.withoutPlaybackAdmission()
        self.catalogCoordinator = catalogCoordinator
    }

    package func reportArtworkFailure(_ failure: ArtworkNetworkFileFailure, for reference: NetworkArtworkReference) async {
        switch failure {
        case .empty, .tooLarge, .malformed, .unsupported, .unsafeDimensions:
            await catalogCoordinator.rejectArtwork(accountKey: reference.accountID, reference: reference)
        case .unavailable, .cancelled:
            break
        }
    }

    package func prepareArtwork(_ reference: NetworkArtworkReference) async {
        await catalogCoordinator.prepareArtwork(for: reference)
    }

    package func loadArtwork(
        _ reference: NetworkArtworkReference,
        maximumBytes: Int
    ) async throws -> Data {
        try Task.checkCancellation()
        guard let locator = await catalogCoordinator.artworkLocator(for: reference) else {
            throw ArtworkNetworkFileLoadError(.unavailable)
        }
        try Task.checkCancellation()
        guard locator.representation.size <= Int64(maximumBytes) else {
            throw ArtworkNetworkFileLoadError(.tooLarge)
        }
        let resolved = try await resolver.resolve(locator)
        guard let cursor = resolved.sourceLease.makeCursor() else {
            await resolved.waitForFinalShutdown()
            throw ArtworkNetworkFileLoadError(.unavailable)
        }
        defer {
            cursor.close()
            Task.detached(priority: .utility) {
                await resolved.waitForFinalShutdown()
            }
        }

        return try await cursor.readPrefix(maximumBytes: maximumBytes, expectedFileSize: locator.representation.size)
    }
}
