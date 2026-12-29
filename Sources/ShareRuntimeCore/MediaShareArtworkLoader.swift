import CoreModels
import Foundation
import MediaTransportCore
import ProviderShare
import SharedRendering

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

    package func artworkCacheRevision(_ reference: NetworkArtworkReference) async -> String? {
        guard reference.isFolderCover else { return reference.sourceRevision }
        return await catalogCoordinator.folderCoverRevision(for: reference)
    }

    package func loadArtwork(
        _ reference: NetworkArtworkReference,
        maximumBytes: Int
    ) async throws -> Data {
        guard reference.isFolderCover else {
            return try await read(try await locator(for: reference), maximumBytes: maximumBytes)
        }
        // All pictures of such a folder share this reference, so callers cannot move
        // on to the next one. One retry bounds the time a download permit is held.
        for _ in 0..<2 {
            let locator = try await locator(for: reference)
            do {
                let data = try await read(locator, maximumBytes: maximumBytes)
                if ArtworkNetworkFileService.stillImageFailure(data) == nil { return data }
            } catch MediaTransportError.permissionDenied, MediaTransportError.sourceChanged {
                try Task.checkCancellation()
                // Access and availability can change without changing the file itself.
                await catalogCoordinator.rejectFolderCover(locator, for: reference, permanent: false)
                continue
            } catch let error as ArtworkNetworkFileLoadError where error.failure == .tooLarge {}
            await catalogCoordinator.rejectFolderCover(locator, for: reference)
        }
        throw ArtworkNetworkFileLoadError(.unavailable)
    }

    private func locator(for reference: NetworkArtworkReference) async throws -> NetworkFileLocator {
        try Task.checkCancellation()
        guard let locator = await catalogCoordinator.artworkLocator(for: reference) else {
            throw ArtworkNetworkFileLoadError(.unavailable)
        }
        try Task.checkCancellation()
        return locator
    }

    private func read(_ locator: NetworkFileLocator, maximumBytes: Int) async throws -> Data {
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
