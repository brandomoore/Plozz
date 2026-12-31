#if canImport(UIKit) && canImport(MediaPlayer)
import AVFoundation
import CoreModels
import MediaPlayer
import MetadataKit
import UIKit

/// A backdrop and title logo, without the Continue Watching card's playback
/// chrome. Posters and sources already known to carry a title stay untouched.
public enum NowPlayingVideoArtwork {
    static func artworkLookup(for item: MediaItem, router: ArtworkRouter = .shared) async -> URL? {
        await router.artworkURL(
            for: item, placements: [.detailBackdrop, item.kind == .episode ? .seriesPoster : .poster]
        )
    }

    public static func references(
        for item: MediaItem, preferringLibrarySelection: Bool = false
    ) -> [ArtworkReference] {
        if item.kind == .episode { return item.seriesArtworkReferences() }
        let references = item.artworkReferences(
            for: .detailBackdrop, preferringLibrarySelection: preferringLibrarySelection
        ) + item.artworkReferences(for: .poster)
        var seen = Set<ArtworkReference>()
        return references.filter { seen.insert($0).inserted }
    }

    @MainActor
    public static func load(
        for item: MediaItem,
        policy: ArtworkPresentationPolicy = .init(area: .playback),
        onUpdate: @escaping @MainActor (MPMediaItemArtwork) -> Void
    ) async {
        let policy = policy.forArea(.playback)
        guard let selected = await ArtworkFirstPaintResolver.resolve(
            references: references(for: item, preferringLibrarySelection: !policy.prefersOnlineArtwork),
            variant: .landscapeCard,
            asyncOnlineURL: {
                await ArtworkSession.artworkResolveLimiter.run {
                    guard !Task.isCancelled else { return nil }
                    return await artworkLookup(for: item)
                }
            },
            prefersOnlineArtwork: policy.prefersOnlineArtwork
        ), !Task.isCancelled else { return }
        await load(
            for: item,
            suppressesLogo: policy.settings.usesPlainTextTitles,
            selectedReferences: [selected.reference],
            imageLoader: { _ in selected.image },
            logoLoader: { item in
                let target = item.kind == .episode ? PosterCardView.seriesArtworkItem(for: item) : item
                return await HeroUIKitLogoRenderer.render(
                    references: item.artworkReferences(for: .logo),
                    asyncFallbackURL: {
                        await ArtworkSession.artworkResolveLimiter.run {
                            guard !Task.isCancelled else { return nil }
                            return await ArtworkRouter.shared.artworkURL(
                                .logo, for: target, language: policy.logoLanguage
                            )
                        }
                    },
                    prefersOnlineArtwork: policy.prefersOnlineArtwork
                )
            },
            onUpdate: onUpdate
        )
    }

    @MainActor
    static func load(
        for item: MediaItem,
        textlessBackdrop: URL? = nil,
        suppressesLogo: Bool = false,
        selectedReferences: [ArtworkReference]? = nil,
        imageLoader: @MainActor (ArtworkReference) async -> UIImage?,
        logoLoader: @MainActor (MediaItem) async -> HeroUIKitLogo?,
        onUpdate: @MainActor (MPMediaItemArtwork) -> Void
    ) async {
        let candidates = PosterCardPresentation.preferringTextless(
            textlessBackdrop, over: selectedReferences ?? references(for: item)
        )
        let titled = PosterCardPresentation.titleBearingArtwork(for: item)
        for reference in candidates {
            guard !Task.isCancelled else { return }
            guard let image = await imageLoader(reference) else { continue }
            guard !Task.isCancelled else { return }

            // The picture is useful immediately. An optional logo lookup must
            // never leave the system card blank or delay playback metadata.
            let usesBackdrop = !suppressesLogo && !titled.contains(reference)
                && image.size.width > image.size.height
            onUpdate(usesBackdrop ? artwork(background: image) : NowPlayingSession.artwork(from: image))
            guard usesBackdrop else { return }
            guard let logo = await logoLoader(item), !Task.isCancelled else { return }
            onUpdate(artwork(background: image, logo: logo))
            return
        }
    }

    static func artwork(background: UIImage, logo: HeroUIKitLogo? = nil) -> MPMediaItemArtwork {
        let image = logo.map {
            $0.isMonochrome ? $0.image.withTintColor(.white, renderingMode: .alwaysOriginal) : $0.image
        }
        // System controls primarily show square artwork. Supply that shape
        // ourselves instead of shrinking the logo to survive a crop of wide art.
        let side = min(background.size.width, background.size.height)
        return MPMediaItemArtwork(boundsSize: CGSize(width: side, height: side)) { size in
            composite(background: background, logo: image, size: size)
        }
    }

    /// Maximize the prepared ink inside the full canvas, not a hero's equal-area
    /// budget. Keep this composition at every size: the system can make its tiny
    /// thumbnail by downsampling the large artwork without another callback.
    static func logoRect(imageSize: CGSize, canvas: CGSize) -> CGRect {
        AVMakeRect(
            aspectRatio: imageSize,
            insideRect: CGRect(origin: .zero, size: canvas)
                .insetBy(dx: canvas.width * 0.04, dy: canvas.height * 0.08)
        )
    }

    private static func composite(
        background: UIImage, logo: UIImage?, size: CGSize
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let scale = max(size.width / background.size.width, size.height / background.size.height)
            let picture = CGSize(width: background.size.width * scale, height: background.size.height * scale)
            background.draw(in: CGRect(
                x: (size.width - picture.width) / 2, y: (size.height - picture.height) / 2,
                width: picture.width, height: picture.height
            ))
            guard let logo else { return }
            UIColor.black.withAlphaComponent(ContinueWatchingCardShape.artworkDim).setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: size))
            context.cgContext.setShadow(
                offset: CGSize(width: 0, height: size.height * 0.008),
                blur: size.height * 0.022,
                color: UIColor.black.withAlphaComponent(0.48).cgColor
            )
            logo.draw(in: logoRect(imageSize: logo.size, canvas: size))
        }
    }
}
#endif
