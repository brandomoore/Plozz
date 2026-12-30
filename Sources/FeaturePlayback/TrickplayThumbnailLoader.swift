#if canImport(UIKit)
import UIKit
import CoreModels
import CoreNetworking

@MainActor
final class TrickplayThumbnailLoader: ScrubThumbnailProviding {
    private let manifest: TrickplayManifest
    private let session: URLSession
    private let authenticatedHTTPResolver:
        (any AuthenticatedHTTPResourceResolving)?
    private var tileCache: [ScrubPreviewResource: CGImage] = [:]
    private var inFlight: [ScrubPreviewResource: Task<CGImage?, Never>] = [:]

    init(
        manifest: TrickplayManifest,
        authenticatedHTTPResolver:
            (any AuthenticatedHTTPResourceResolving)? = nil,
        session: URLSession = .shared
    ) {
        self.manifest = manifest
        self.authenticatedHTTPResolver = authenticatedHTTPResolver
        self.session = session
    }

    func thumbnail(forSeconds seconds: TimeInterval) async -> CGImage? {
        guard let tile = manifest.tile(forSeconds: seconds) else { return nil }
        let tileImage: CGImage?
        if let cached = tileCache[tile.resource] {
            tileImage = cached
        } else {
            tileImage = await loadTile(tile.resource)
        }
        guard let tileImage else { return nil }
        return crop(tileImage, to: tile)
    }

    func cachedThumbnail(forSeconds seconds: TimeInterval) -> CGImage? {
        guard let tile = manifest.tile(forSeconds: seconds),
              let tileImage = tileCache[tile.resource] else { return nil }
        return crop(tileImage, to: tile)
    }

    private func loadTile(_ resource: ScrubPreviewResource) async -> CGImage? {
        if let existing = inFlight[resource] { return await existing.value }
        let session = self.session
        let resolver = authenticatedHTTPResolver
        let task = Task<CGImage?, Never> {
            do {
                let url: URL
                switch resource {
                case .publicURL(let source):
                    url = source.url
                case .authenticatedHTTP(let locator):
                    guard let resolver else { return nil }
                    url = try await resolver.resolve(locator)
                }
                let (data, response) = try await session.data(from: url)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    PlozzLog.playback.debug(
                        "Trickplay tile request failed status=\(http.statusCode) url=\(PlozzLog.redact(url: url))"
                    )
                    return nil
                }
                guard let image = UIImage(data: data)?.cgImage else {
                    PlozzLog.playback.debug("Trickplay tile decode failed url=\(PlozzLog.redact(url: url))")
                    return nil
                }
                return image
            } catch {
                let error = error as NSError
                PlozzLog.playback.debug(
                    "Trickplay tile request failed domain=\(error.domain) code=\(error.code)"
                )
                return nil
            }
        }
        inFlight[resource] = task
        let result = await task.value
        inFlight[resource] = nil
        if let result { tileCache[resource] = result }
        return result
    }

    private func crop(_ image: CGImage, to tile: TrickplayTile) -> CGImage? {
        let rect = CGRect(x: tile.cropX, y: tile.cropY, width: tile.cropWidth, height: tile.cropHeight)
        let bounded = rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !bounded.isNull, bounded.width > 1, bounded.height > 1 else { return nil }
        return image.cropping(to: bounded)
    }
}
#endif
