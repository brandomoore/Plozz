#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

struct MacPosterArtwork: View {
    let candidates: [ArtworkReference]
    var maxPixels = 560
    var blurred = false
    var symbol: MediaArtworkPlaceholder.Symbol = .playback
    var title: Text?
    var cornerRadius = CardGeometry.radius
    var glyphSize: CGFloat = 32

    var body: some View {
        MacArtwork(candidates: candidates, maxPixels: maxPixels, blurred: blurred, fadeIn: true) { image, _, unavailable in
            if let image {
                ArtworkFillImage(Image(decorative: image, scale: 1))
            } else if unavailable {
                MediaArtworkPlaceholder(glyphSize: glyphSize, symbol: symbol, cornerRadius: cornerRadius, title: title)
            } else {
                MediaArtworkSkeleton(cornerRadius: cornerRadius)
            }
        }
        .accessibilityHidden(true)
    }
}

struct MacPosterSkeleton: View {
    var style: CollectionSection.CardStyle = .poster
    var captionView: CardCaptionView = .home
    var titleLogo: LandscapeTitleLogo = .off
    var showsSubtitle = false
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let cards = session.viewer?.cards
        let captions = cards?.captions ?? .default
        VStack(alignment: .leading, spacing: 8) {
            MediaArtworkSkeleton(cornerRadius: CardGeometry.radius)
                .aspectRatio(style.macAspect, contentMode: .fit)
            if style != .featured, captions.showsLabels(in: captionView, hasArtworkTitle: style == .landscape && titleLogo == .on) {
                line(.headline, fraction: 0.7)
                if showsSubtitle { line(.body, fraction: 0.45) }
            }
        }
        .shimmering(active: phase == .active)
        .macCardPresentation(cards?.style ?? .default)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func line(_ font: Font, fraction: CGFloat) -> some View {
        Text(verbatim: " ").font(font).hidden()
            .frame(maxWidth: .infinity)
            .overlay {
                GeometryReader { proxy in
                    Capsule().fill(palette.fill)
                        .frame(width: proxy.size.width * fraction, height: proxy.size.height * 0.7)
                        .frame(maxHeight: .infinity)
                }
            }
    }
}

struct MacPosterGridLoading: View {
    var landscape = false
    var captionView: CardCaptionView = .browse
    @Environment(\.macCardScale) private var scale
    @State private var columns = 1

    var body: some View {
        let layout = MacGridLayout(landscape: landscape, scale: scale)
        MacMediaGrid(landscape: landscape) {
            ForEach(0..<(columns * 2), id: \.self) { _ in
                MacPosterSkeleton(style: landscape ? .landscape : .poster, captionView: captionView, showsSubtitle: true)
            }
        }
        .onGeometryChange(for: Int.self) { proxy in
            PlozzPlaceholderCapacity.cards(forWidth: proxy.size.width - 2 * layout.inset,
                                           cardWidth: layout.minimum, spacing: layout.spacing, rounding: .down)
        } action: { columns = max(1, $0) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading…")
        .allowsHitTesting(false)
    }
}

struct MacGridLayout {
    let landscape: Bool
    let scale: CGFloat
    let inset = MacPageLayout.inset
    var minimum: CGFloat { (landscape ? 220 : 135) * scale }
    var maximum: CGFloat { (landscape ? 340 : 210) * scale }
    var spacing: CGFloat { 16 * scale }
}
#endif
