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
    var missingFromLibrary = false
    var fitsArtwork = false

    var body: some View {
        MacArtwork(candidates: candidates, maxPixels: maxPixels, blurred: blurred, fadeIn: true) { image, _, unavailable in
            if missingFromLibrary {
                if let image {
                    ArtworkFillImage(Image(decorative: image, scale: 1)).missingLibraryArtwork()
                } else {
                    MediaArtworkPlaceholder(symbol: .media, cornerRadius: cornerRadius).opacity(0.92)
                }
            } else if let image, symbol == .folder || fitsArtwork {
                FolderCoverImage(Image(decorative: image, scale: 1), cornerRadius: cornerRadius)
            } else if let image {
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

extension EnvironmentValues {
    @Entry var macCardDetailsShown = true
}

struct MacCardArrival: ViewModifier {
    let loaded: Bool
    @State private var shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(loaded: Bool) {
        self.loaded = loaded
        _shown = State(initialValue: loaded)
    }

    func body(content: Content) -> some View {
        content
            .environment(\.macCardDetailsShown, shown)
            .onChange(of: loaded) { _, loaded in
                withAnimation(loaded && !reduceMotion ? MacDetail.revealAnimation : nil) { shown = loaded }
            }
    }
}

private struct MacCardDetailFade<Placeholder: View>: ViewModifier {
    @ViewBuilder let placeholder: Placeholder
    @Environment(\.macCardDetailsShown) private var shown

    func body(content: Content) -> some View {
        content.opacity(shown ? 1 : 0).overlay(alignment: .top) {
            if !shown { placeholder.accessibilityHidden(true).transition(.opacity) }
        }
    }
}

extension View {
    func macCardDetail(@ViewBuilder replacing placeholder: () -> some View = { EmptyView() }) -> some View {
        modifier(MacCardDetailFade(placeholder: placeholder))
    }
}

struct MacPlaceholderLine: View {
    let font: Font
    let fraction: CGFloat
    var alignment: Alignment = .leading
    @Environment(\.themePalette) private var palette

    var body: some View {
        Text(verbatim: " ").font(font).hidden()
            .frame(maxWidth: .infinity)
            .overlay {
                GeometryReader { proxy in
                    Capsule().fill(palette.fill)
                        .frame(width: proxy.size.width * fraction, height: proxy.size.height * 0.7)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                }
            }
    }
}

struct MacPersonCaptionPlaceholder: View {
    var body: some View {
        MacPersonCaption {
            MacPlaceholderLine(font: .body, fraction: 0.7, alignment: .center)
            MacPlaceholderLine(font: .body, fraction: 0.5, alignment: .center)
        }
    }
}

struct MacEpisodeCaptionPlaceholder: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            MacPlaceholderLine(font: .caption2, fraction: 0.28)
            MacPlaceholderLine(font: .headline, fraction: 0.7)
            VStack(spacing: 0) {
                MacPlaceholderLine(font: .subheadline, fraction: 0.9)
                MacPlaceholderLine(font: .subheadline, fraction: 0.6)
            }
        }
    }
}

struct MacPosterSkeleton: View {
    enum Layout {
        case poster
        case resume(ContinueWatchingArtworkStyle)
        case library(aspect: CGFloat)
        case artwork(aspect: CGFloat)
        case episode
        case music(artist: Bool)
        case person
    }

    var style: CollectionSection.CardStyle = .poster
    var captionView: CardCaptionView = .home
    var titleLogo: LandscapeTitleLogo = .off
    var showsSubtitle = false
    var layout: Layout = .poster
    @Environment(MacSession.self) private var session
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let cards = session.viewer?.cards
        let captions = cards?.captions ?? .default
        Group {
            switch layout {
            case .poster:
                VStack(alignment: .leading, spacing: 8) {
                    artwork(style.macAspect)
                    if style != .featured, captions.showsLabels(in: captionView, hasArtworkTitle: style == .landscape && titleLogo == .on) {
                        line(.headline, fraction: 0.7)
                        if showsSubtitle { line(.body, fraction: 0.45) }
                    }
                }
                .macCardPresentation(cards?.style ?? .default)
            case .resume(let resume):
                VStack(alignment: .leading, spacing: 7) {
                    artwork(resume.macCardAspect)
                    if resume.showsCaptions(settings: captions) {
                        VStack(alignment: .leading, spacing: 3) {
                            line(.headline, fraction: 0.7)
                            line(.body, fraction: 0.45)
                        }
                    }
                }
            case .library(let aspect):
                VStack(alignment: .leading, spacing: 8) {
                    artwork(aspect)
                    if style != .featured, captions.showsLabels(in: .homeLibraries) {
                        VStack(alignment: .leading, spacing: 4) {
                            line(.headline, fraction: 0.7)
                            if showsSubtitle { line(.body, fraction: 0.45) }
                        }
                    }
                }
            case .artwork(let aspect):
                artwork(aspect)
            case .episode:
                VStack(alignment: .leading, spacing: 8) {
                    artwork(16 / 9)
                    if captions.showsLabels(in: .episodes) { MacEpisodeCaptionPlaceholder() }
                }
                .macCardPresentation(cards?.style ?? .default)
            case .music(let artist):
                VStack(alignment: .leading, spacing: MusicLayout.rowInset) {
                    if artist { artwork(1).clipShape(Circle()) }
                    else { artwork(1) }
                    VStack(alignment: .leading, spacing: MusicLayout.captionSpacing) {
                        line(.headline, fraction: 0.7)
                        line(.subheadline, fraction: 0.45)
                    }
                }
            case .person:
                VStack(spacing: 6) {
                    Circle().fill(.quaternary).aspectRatio(1, contentMode: .fit).padding(.bottom, 4)
                    MacPersonCaptionPlaceholder()
                }
                .padding(.vertical, 5)
            }
        }
        .shimmering(active: phase == .active)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func artwork(_ aspect: CGFloat) -> some View {
        MediaArtworkSkeleton(cornerRadius: CardGeometry.radius).aspectRatio(aspect, contentMode: .fit)
    }

    private func line(_ font: Font, fraction: CGFloat) -> some View {
        MacPlaceholderLine(font: font, fraction: fraction)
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
