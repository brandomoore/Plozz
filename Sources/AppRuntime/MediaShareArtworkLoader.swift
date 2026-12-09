import CoreModels
import Foundation
import MediaTransportCore
import ProviderShare

/// Credential-safe AppShell adapter from CoreModels' artwork boundary to the
/// existing direct-file resolver. It is deliberately display-time only: no path,
/// URL, or credential leaves this type.
struct MediaShareArtworkLoader: ArtworkNetworkFileLoading {
    let resolver: any MediaTransportNetworkFileResolving
    let catalogCoordinator: ShareCatalogCoordinator

    func loadArtwork(
        _ reference: NetworkArtworkReference,
        maximumBytes: Int
    ) async throws -> Data {
        try Task.checkCancellation()
        guard let locator = await catalogCoordinator.artworkLocator(for: reference) else {
            throw ArtworkNetworkFileLoadError(.unavailable)
        }
        try Task.checkCancellation()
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

        guard locator.representation.size <= Int64(maximumBytes) else {
            throw ArtworkNetworkFileLoadError(.tooLarge)
        }
        return try await cursor.readPrefix(maximumBytes: maximumBytes, expectedFileSize: locator.representation.size)
    }
}
