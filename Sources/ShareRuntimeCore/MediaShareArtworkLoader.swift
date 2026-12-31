import CoreModels
import EngineTransport
import Foundation
import MediaTransportCore
import ProviderShare
import SharedRendering

package struct MediaShareArtworkLoader: ArtworkNetworkFileLoading, ArtworkNetworkFileFailureReporting {
    private static let previews = ConcurrencyLimiter(limit: 1)
    private let resolver: any MediaTransportNetworkFileResolving
    private let catalogCoordinator: ShareCatalogCoordinator

    package init(resolver: any MediaTransportNetworkFileResolving, catalogCoordinator: ShareCatalogCoordinator) {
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
        if reference.isVideoPreview {
            return try await Self.previews.runUnlessCancelled {
                guard await catalogCoordinator.permitsVideoPreview(reference) else { throw CancellationError() }
                let source = try await locator(for: reference)
                let data = try await withCursor(for: source) { cursor in
                    try await PersonalVideoPreview.image(from: cursor) { cover in
                        cover.count <= maximumBytes && ArtworkNetworkFileService.stillImageFailure(cover) == nil
                    } permitted: {
                        await catalogCoordinator.permitsVideoPreview(reference)
                    }
                }
                guard data.count <= maximumBytes else { throw ArtworkNetworkFileLoadError(.tooLarge) }
                guard await catalogCoordinator.permitsVideoPreview(reference) else { throw CancellationError() }
                return data
            }
        }
        guard reference.isFolderCover else {
            return try await read(try await locator(for: reference), maximumBytes: maximumBytes)
        }
        for _ in 0..<2 {
            let locator = try await locator(for: reference)
            do {
                let data = try await read(locator, maximumBytes: maximumBytes)
                if ArtworkNetworkFileService.stillImageFailure(data) == nil { return data }
            } catch MediaTransportError.permissionDenied, MediaTransportError.sourceChanged {
                try Task.checkCancellation()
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
        return try await withCursor(for: locator) { cursor in
            try await cursor.readPrefix(maximumBytes: maximumBytes, expectedFileSize: locator.representation.size)
        }
    }

    private func withCursor(
        for locator: NetworkFileLocator, read: (MediaTransportSourceCursor) async throws -> Data
    ) async throws -> Data {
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

        return try await read(cursor)
    }
}
