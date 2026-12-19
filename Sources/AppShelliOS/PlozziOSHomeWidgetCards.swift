#if os(iOS)
import CoreModels
import CoreUI
import Foundation
import HomeWidgetRuntime
import MetadataKit
import UIKit

typealias PlozziOSHomeWidgetCards = HomeWidgetCards

extension HomeWidgetCards {
    private static let metadataBaseline = MetadataEnrichmentConfig.resolved()

    @MainActor
    static func make(
        watching: [MediaItem], upcoming: [UpcomingRelease], appModel: PlozziOSAppModel, allowsArtworkFetch: Bool = true
    ) async -> Cards {
        let active = appModel.accountsProviders.activeAccountIDs
        let owners = appModel.accounts.filter { active.contains($0.id) }.map { ($0.id, $0.mediaLinkSourceID) }
        let context = Context(
            linkOwners: Dictionary(owners, uniquingKeysWith: { first, _ in first }),
            visibility: appModel.settings.homeVisibility.visibility, spoilers: appModel.settings.spoilers.settings,
            artwork: appModel.settings.cardStyle.artwork,
            metadata: metadataBaseline.merged(withUserOverrides: appModel.metadataProviderSettingsModel.settings),
            locale: appModel.appLanguage.locale ?? .current, allowsArtworkFetch: allowsArtworkFetch
        )
        return await make(watching: watching, upcoming: upcoming, context: context)
    }

    static func make(
        watching: [MediaItem], upcoming: [UpcomingRelease], context: Context, cache: ArtworkImageCache = .shared
    ) async -> Cards {
        await make(watching: watching, upcoming: upcoming, context: context) { refs, fetch in
            await thumbnail(refs, allowsFetch: fetch, cache: cache)
        } wordmark: { item, background in
            guard let logo = await HeroLogoPreloader.cachedCardWordmark(for: item, over: background) else { return nil }
            return encodedImage(logo, preservingAlpha: true)
        }
    }

    private static func thumbnail(
        _ refs: [ArtworkReference], allowsFetch: Bool, cache: ArtworkImageCache
    ) async -> (reference: ArtworkReference, data: Data)? {
        func result(_ image: UIImage, _ reference: ArtworkReference) -> (ArtworkReference, Data)? {
            encodedImage(image).map { (reference, $0) }
        }
        for ref in refs {
            for variant in [ArtworkImageVariant.posterPreview, .posterCard, .landscapeCard, .heroPreview] {
                if let image = cache.cachedImage(for: ref, variant: variant), let hit = result(image, ref) { return hit }
            }
        }
        guard allowsFetch else { return nil }
        // One request at a time per shelf; try alternate artwork without probing every source on a slow server.
        var attempted = Set<ArtworkReference>()
        for ref in refs {
            guard !Task.isCancelled, attempted.count < 3 else { return nil }
            let request: ArtworkReference
            if case let .remote(url) = ref {
                guard ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { continue }
                request = .remote(ArtworkImageVariant.posterPreview.requestURL(for: url))
            } else { request = ref }
            guard attempted.insert(request).inserted else { continue }
            if let image = await fetchThumbnail(request, cache: cache), let hit = result(image, ref) { return hit }
        }
        return nil
    }

    private static func fetchThumbnail(_ reference: ArtworkReference, cache: ArtworkImageCache) async -> UIImage? {
        switch reference {
        case .networkFile:
            return await cache.image(for: reference, variant: .posterPreview, background: true)
        case let .remote(url):
            let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 3)
            guard let (bytes, response) = try? await ArtworkSession.shared.bytes(for: request) else { return nil }
            defer { bytes.task.cancel() }
            let limit = 512 * 1_024
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  response.expectedContentLength <= limit else { return nil }
            var data = Data()
            do {
                for try await byte in bytes {
                    guard data.count < limit, !Task.isCancelled else { return nil }
                    data.append(byte)
                }
            } catch { return nil }
            guard !Task.isCancelled else { return nil }
            return ArtworkImageCache.downsample(data, maxPixelSize: 320)
        }
    }

    private static func encodedImage(_ image: UIImage, preservingAlpha: Bool = false) -> Data? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            let size = image.size, longest = max(size.width, size.height)
            guard longest.isFinite, size.width > 0, size.height > 0 else { return nil }
            let scale = min(1, (preservingAlpha ? 240 : 320) / longest)
            let rect = CGRect(x: 0, y: 0, width: max(1, floor(size.width * scale)), height: max(1, floor(size.height * scale)))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = !preservingAlpha
            format.preferredRange = .standard
            let renderer = UIGraphicsImageRenderer(size: rect.size, format: format)
            let data = preservingAlpha ? renderer.pngData { _ in image.draw(in: rect) }
                : renderer.jpegData(withCompressionQuality: 0.72) { _ in image.draw(in: rect) }
            return !data.isEmpty && data.count <= (preservingAlpha ? 32 : 64) * 1_024 ? data : nil
        }
    }
}
#endif
