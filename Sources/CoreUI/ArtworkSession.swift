import Foundation
import CoreModels
import CoreNetworking

/// The single, dedicated networking lane for all artwork *byte* downloads
/// (posters, backdrops, hero/title logos, studio logos, episode stills).
///
/// Artwork is background-ish, high-volume, and best-effort, so it must never
/// contend for connections with the user-blocking item/metadata fetches
/// (`plozzInteractive`) nor with cross-server enrichment (`plozzDefault`). Giving
/// artwork its own `URLSession` — hence its own HTTP connection pool — keeps a
/// burst of poster/still downloads from a season prewarm from queuing behind, or
/// starving, the foreground request the user is waiting on.
///
/// Timeouts are short and explicit (mirroring CoreNetworking/MetadataHTTP) so a
/// poster/logo download to a slow or unreachable host (a sleeping server, a dead
/// external-metadata CDN URL) can't hold one of the ~6 per-host connections for a
/// full minute and poison subsequent loads as the session ages.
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
        // A bounded, dedicated on-disk *byte* cache in its own subdirectory of the
        // app caches. The deprecated `diskPath:` initializer is replaced by the
        // supported `directory:` initializer; the capacities, dedicated directory,
        // and cache policy are unchanged.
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
        // A bounded, dedicated *byte* cache. Foundation owns per-entry eviction;
        // Plozz owns the enforceable capacity and reports current usage.
        // Decoded images live in a capped
        // NSCache that evicts under memory pressure, so during fast horizontal
        // scroll on a large multi-server Home a card's decoded image can be
        // evicted; when the card scrolls back its art would otherwise re-fetch
        // over the network and flash a gray placeholder. URLSession.shared's tiny
        // default URLCache (~512KB on tvOS) made that re-fetch hit the network
        // almost every time. A large disk-backed byte cache lets the evicted image
        // re-decode from cached bytes instantly instead — no network, no gray flash.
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

    /// Global cap on *concurrent background* artwork warms (season prewarm,
    /// loose-thumbnail prefetch). Foreground, on-screen artwork (`image(for:)`
    /// driven by a visible card / hero) is intentionally **not** gated by this —
    /// only opportunistic warming is, so a prewarm storm can't saturate the
    /// artwork pool and stall the art the user is currently looking at.
    ///
    /// Tuned for UX: high enough that idle browsing fills art quickly (4 parallel
    /// warms saturate most of the 6-connection pool), low enough that ≥2
    /// connections stay reserved for foreground hero/logo/still loads.
    public static let warmLimiter = ConcurrencyLimiter(limit: 4)

    // A title can wait on metadata and logo processing as well as image I/O.
    // Bound these across all Home windows before they enter the shared queue,
    // leaving room for the posters in the direction the viewer is moving.
    private static let titleWarmLimiter = ConcurrencyLimiter(limit: 2)

    package static func warmTitle(_ prepare: @Sendable () async -> Void) async {
        _ = await titleWarmLimiter.runUnlessCancelled {
            _ = await warmLimiter.runUnlessCancelled {
                guard !Task.isCancelled else { return }
                await prepare()
            }
        }
    }

    /// Global cap on *concurrent live metadata resolutions* for grid cards whose
    /// provider art is missing (no baked-in posterURL) — chiefly a large, not-yet-
    /// enriched SMB library, where every card would otherwise fire a live TMDb/
    /// keyless *search* to resolve its poster. Unbounded, that flood saturated the
    /// metadata network pool and the (serialized) ArtworkRouter actor as you scrolled
    /// deeper, compounding into whole-app lag and slow detail opens. Bounding the
    /// grid path to a few concurrent resolutions keeps it a gentle background fill;
    /// foreground/detail art calls ArtworkRouter directly (NOT gated here), so they
    /// never queue behind the grid backlog. Same lesson as the SMB probe-storm fix.
    public static let artworkResolveLimiter = ConcurrencyLimiter(limit: 3)

    /// Speculative lookups never occupy the visible cards' metadata permits.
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
