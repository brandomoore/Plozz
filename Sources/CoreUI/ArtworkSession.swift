import Foundation
import CoreModels
import CoreNetworking

public enum ArtworkSession {
    @MainActor public static var authenticatedLoader:
        (@MainActor @Sendable (AuthenticatedArtworkReference) async throws -> Data)?

    public static func data(from url: URL) async throws -> (Data, URLResponse) {
        if url.scheme == ProfilePhotoCache.scheme {
            let data = try ProfilePhotoCache.shared.read(url)
            return (data, URLResponse(url: url, mimeType: "image/png", expectedContentLength: data.count,
                                      textEncodingName: nil))
        }
        guard url.scheme == AuthenticatedArtworkReference.scheme else {
            return try await shared.data(from: url)
        }
        guard let reference = AuthenticatedArtworkReference(url: url),
              let loader = await authenticatedLoader else { throw AppError.unauthorized }
        let data = try await loader(reference)
        return (data, URLResponse(url: url, mimeType: nil, expectedContentLength: data.count,
                                  textEncodingName: nil))
    }

    public static let memoryCapacityBytes = 64 * 1024 * 1024
    public static let diskCapacityBytes = 384 * 1024 * 1024
    public static let requestTimeoutSeconds: TimeInterval = 15
    public static let resourceTimeoutSeconds: TimeInterval = 30

    public struct CacheUsage: Sendable {
        public let memoryBytes: Int
        public let diskBytes: Int
        public let memoryCapacityBytes: Int
        public let diskCapacityBytes: Int
    }

    private static let byteCache: URLCache = {
        let directory = FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("plozz-artwork", isDirectory: true)
        return URLCache(
            memoryCapacity: memoryCapacityBytes,
            diskCapacity: diskCapacityBytes,
            directory: directory
        )
    }()

    public static let shared: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = requestTimeoutSeconds
        config.timeoutIntervalForResource = resourceTimeoutSeconds
        config.httpMaximumConnectionsPerHost = 6
        config.urlCache = byteCache
        config.requestCachePolicy = .returnCacheDataElseLoad
        return OfflineNetworkSession.make(configuration: config)
    }()

    public static func cacheUsage() -> CacheUsage {
        CacheUsage(
            memoryBytes: byteCache.currentMemoryUsage,
            diskBytes: byteCache.currentDiskUsage,
            memoryCapacityBytes: byteCache.memoryCapacity,
            diskCapacityBytes: byteCache.diskCapacity
        )
    }

    public static let warmLimiter = ConcurrencyLimiter(limit: 4)

    private static let titleWarmLimiter = ConcurrencyLimiter(limit: 2)

    package static func warmTitle(_ prepare: @Sendable () async -> Void) async {
        _ = await titleWarmLimiter.runUnlessCancelled {
            _ = await warmLimiter.runUnlessCancelled {
                guard !Task.isCancelled else { return }
                await prepare()
            }
        }
    }

    public static let artworkResolveLimiter = ConcurrencyLimiter(limit: 3)

    public static let backgroundArtworkResolveLimiter = ConcurrencyLimiter(limit: 1)

    public static func resolveArtwork(
        background: Bool, _ lookup: @escaping @Sendable () async -> URL?
    ) async -> URL? {
        let limiter = background ? backgroundArtworkResolveLimiter : artworkResolveLimiter
        do {
            return try await limiter.runUnlessCancelled {
                try Task.checkCancellation()
                return await lookup()
            }
        } catch is CancellationError {
            return nil
        } catch {
            PlozzLog.app.error("Artwork preparation failed: \(String(describing: error))")
            return nil
        }
    }
}
