#if canImport(SwiftUI)
import SharedRendering
import SwiftUI
#if canImport(UIKit)
import CoreNetworking
import UIKit

@MainActor
enum ExtendedArtworkBitmap {
    private final class CacheKey: NSObject {
        let source: ObjectIdentifier
        let size: CGSize
        let scale: CGFloat
        let artworkAspectRatio: CGFloat
        let sideCrop: CGFloat
        let minimumReflectionShare: CGFloat
        let progressivelyBlursReflection: Bool

        init(
            image: UIImage, size: CGSize, scale: CGFloat, artworkAspectRatio: CGFloat, sideCrop: CGFloat,
            minimumReflectionShare: CGFloat,
            progressivelyBlursReflection: Bool
        ) {
            source = ObjectIdentifier(image)
            self.size = size
            self.scale = scale
            self.artworkAspectRatio = artworkAspectRatio
            self.sideCrop = sideCrop
            self.minimumReflectionShare = minimumReflectionShare
            self.progressivelyBlursReflection = progressivelyBlursReflection
        }

        override var hash: Int {
            var hasher = Hasher()
            hasher.combine(source)
            hasher.combine(size.width)
            hasher.combine(size.height)
            hasher.combine(scale)
            hasher.combine(artworkAspectRatio)
            hasher.combine(sideCrop)
            hasher.combine(minimumReflectionShare)
            hasher.combine(progressivelyBlursReflection)
            return hasher.finalize()
        }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? CacheKey else { return false }
            return source == other.source && size == other.size && scale == other.scale
                && artworkAspectRatio == other.artworkAspectRatio && sideCrop == other.sideCrop
                && minimumReflectionShare == other.minimumReflectionShare
                && progressivelyBlursReflection == other.progressivelyBlursReflection
        }
    }

    private final class CacheEntry {
        weak var source: UIImage?
        let bitmap: UIImage

        init(source: UIImage, bitmap: UIImage) {
            self.source = source
            self.bitmap = bitmap
        }
    }

    private static let cache: NSCache<CacheKey, CacheEntry> = {
        let cache = NSCache<CacheKey, CacheEntry>()
        cache.countLimit = 32
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    private struct Content: View {
        let image: UIImage
        let reflectionImage: UIImage
        let size: CGSize
        let artworkAspectRatio: CGFloat
        let sideCrop: CGFloat
        let minimumReflectionShare: CGFloat
        let progressivelyBlursReflection: Bool

        var body: some View {
            ExtendedArtworkFill(
                image: Image(uiImage: image), artworkAspectRatio: artworkAspectRatio, sideCrop: sideCrop,
                minimumReflectionShare: minimumReflectionShare,
                progressivelyBlursReflection: progressivelyBlursReflection
            )
                .reflectionSource(ArtworkFillImage(Image(uiImage: reflectionImage)))
                .frame(width: size.width, height: size.height)
                .clipped()
        }
    }

    // Reuse one view graph; callers retain their immutable bitmap, not the renderer.
    private static var renderer: ImageRenderer<Content>?

    static func render(
        image: UIImage, size: CGSize, scale: CGFloat,
        artworkAspectRatio: CGFloat = 16.0 / 9.0,
        sideCrop: CGFloat = PlozzTheme.Metrics.continueWatchingArtworkSideCrop,
        minimumReflectionShare: CGFloat = 0,
        progressivelyBlursReflection: Bool = false
    ) -> UIImage? {
        guard size.width.isFinite, size.height.isFinite, scale.isFinite,
              size.width > 0, size.height > 0, scale > 0,
              image.size.width > 0, image.size.height > 0 else {
            PlozzLog.app.error("Unable to prepare extended artwork with invalid rendering dimensions")
            return nil
        }
        let key = CacheKey(
            image: image, size: size, scale: scale, artworkAspectRatio: artworkAspectRatio, sideCrop: sideCrop,
            minimumReflectionShare: minimumReflectionShare,
            progressivelyBlursReflection: progressivelyBlursReflection
        )
        // Lazy rows recreate coordinators. Share the finished pixels without
        // retaining source images or accepting a recycled object identifier.
        if let cached = cache.object(forKey: key), cached.source === image {
            return cached.bitmap
        }
        // Render through the complete pixel allocation, not a fractional frame
        // that leaves a partially painted last row or column in the bitmap.
        let rasterSize = CGSize(
            width: ceil(size.width * scale) / scale,
            height: ceil(size.height * scale) / scale
        )
        var reflectionImage = image
        #if os(tvOS)
        if minimumReflectionShare > 0 {
            let geometry = ExtendedArtworkGeometry(
                slot: rasterSize, artworkAspectRatio: artworkAspectRatio, sideCrop: sideCrop,
                minimumReflectionShare: minimumReflectionShare
            )
            let reflectionSize = CGSize(width: geometry.renderedWidth, height: geometry.pictureHeight)
            if image.size.width * image.scale > ceil(reflectionSize.width * scale)
                || image.size.height * image.scale > ceil(reflectionSize.height * scale) {
                // Filter reflection copies at their displayed resolution, preserving
                // the original source for the sharp central poster.
                guard let fitted = autoreleasepool(invoking: {
                    NativePosterArtworkBitmap.image(
                        source: image, size: reflectionSize, scale: scale, clipsToArtwork: false
                    )
                }) else { return nil }
                reflectionImage = fitted
            }
        }
        #endif
        let content = Content(
            image: image, reflectionImage: reflectionImage, size: rasterSize,
            artworkAspectRatio: artworkAspectRatio, sideCrop: sideCrop,
            minimumReflectionShare: minimumReflectionShare,
            progressivelyBlursReflection: progressivelyBlursReflection
        )
        let active: ImageRenderer<Content>
        if let renderer {
            renderer.content = content
            active = renderer
        } else {
            active = ImageRenderer(content: content)
            renderer = active
        }
        active.scale = scale
        active.isOpaque = true
        #if os(tvOS)
        var rendered: UIImage?
        active.render(rasterizationScale: scale) { _, draw in
            rendered = NativePosterArtworkBitmap.image(
                source: nil, size: rasterSize, scale: scale, backgroundColor: .clear,
                clipsToArtwork: false, drawOverlay: draw
            )
        }
        #else
        let rendered = active.uiImage
        #endif
        guard let result = rendered else {
            PlozzLog.app.error("Unable to render extended artwork")
            return nil
        }
        if let pixels = result.cgImage {
            let (cost, overflow) = pixels.bytesPerRow.multipliedReportingOverflow(by: pixels.height)
            if !overflow, cost <= cache.totalCostLimit {
                cache.setObject(CacheEntry(source: image, bitmap: result), forKey: key, cost: cost)
            }
        }
        return result
    }
}
#endif
#endif
