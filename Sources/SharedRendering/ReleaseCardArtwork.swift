#if canImport(SwiftUI)
import CoreModels
import SwiftUI

package enum FeaturedArtwork {
    package static let releaseHeightRatio: CGFloat = 0.75
    package static let releaseDesktopWidth: CGFloat = 250
    package static let scrimStops: [(location: CGFloat, opacity: Double)] = [(0.35, 0), (0.65, 0.42), (1, 0.88)]

    package static func scrim(height: CGFloat, outset: CGFloat = 0) -> LinearGradient {
        // Extend the edge colors without moving the fade inside the artwork.
        let extent = max(1, height + 2 * outset)
        return LinearGradient(stops: scrimStops.map {
            .init(color: .black.opacity($0.opacity), location: ($0.location * height + outset) / extent)
        }, startPoint: .top, endPoint: .bottom)
    }

    package static func releaseAspect(in size: CGSize) -> CGFloat {
        size.width / max(1, size.height * ContinueWatchingCardShape.mirrorLine)
    }

    @MainActor
    package static func releasePicture(_ image: Image, aspect: CGFloat, reduceTransparency: Bool) -> some View {
        // Mirror the visible crop, including when the only source is a tall poster.
        ExtendedArtworkFill(picture: Color.clear.overlay { ArtworkFillImage(image) }.clipped(),
                            artworkAspectRatio: aspect, sideCrop: 0)
            .softensReflectionFoot(!reduceTransparency)
    }
}

package struct ReleaseCardCaption<Logo: View, Stamp: View>: View {
    let width: CGFloat
    let cue: LocalizedStringResource
    let fontSize: CGFloat
    let inset: CGFloat
    let logo: Logo
    let stamp: Stamp

    package init(width: CGFloat, cue: LocalizedStringResource, fontSize: CGFloat, inset: CGFloat,
                 @ViewBuilder logo: () -> Logo, @ViewBuilder stamp: () -> Stamp) {
        self.width = width
        self.cue = cue
        self.fontSize = fontSize
        self.inset = inset
        self.logo = logo()
        self.stamp = stamp()
    }

    package var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: width * 0.04) {
            VStack(alignment: .leading, spacing: 12) {
                logo
                Text(cue)
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .bottomLeading)
            stamp
        }
        .padding(.horizontal, inset)
        // Place the visible baseline, not the date font's empty descender area, at the inset.
        .alignmentGuide(.bottom) { $0[.lastTextBaseline] + inset }
    }
}
#endif
