#if canImport(SwiftUI)
import CoreModels
import SharedRendering
import SwiftUI

public extension ContinueWatchingCardLayout {
    var cardStyle: PosterCardView.Style { self == .portrait ? .poster : .landscape }
}

public extension ContinueWatchingPlaybackDetails {
    var cardAspectRatio: CGFloat {
        self == .detailed ? ContinueWatchingCardShape.portraitAspectRatio : 2.0 / 3.0
    }
}

public struct ContinueWatchingArtworkSwatch: View {
    private let style: ContinueWatchingArtworkStyle
    private let cornerRadius: CGFloat
    private let playbackDetails: ContinueWatchingPlaybackDetails
    private let showsCaptions: Bool
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzMetrics) private var metrics

    public init(
        style: ContinueWatchingArtworkStyle, cornerRadius: CGFloat = 12,
        playbackDetails: ContinueWatchingPlaybackDetails = .default, showsCaptions: Bool
    ) {
        self.style = style
        self.cornerRadius = cornerRadius
        self.playbackDetails = playbackDetails
        self.showsCaptions = showsCaptions
    }

    public var body: some View {
        ContinueWatchingPreview(
            style: style, cornerRadius: cornerRadius, playbackDetails: playbackDetails,
            showsCaptions: showsCaptions, reduceTransparency: reduceTransparency,
            sizeForStyle: { option in
                metrics.artworkSize(for: option.layout.cardStyle, showsSeriesArtwork: option.showsSeriesArtwork,
                                    playbackDetails: playbackDetails)
            }
        ) { width, height, scale in
            if playbackDetails == .progressOnly {
                MediaCardPlaybackIndicators(
                    item: MediaItem(id: "continue-watching-preview", title: "", kind: .movie, runtime: 100, resumePosition: 42),
                    hidesStatus: true, badgeInset: 0,
                    progressHeight: max(1, metrics.progressBarHeight * scale),
                    progressHorizontalInset: metrics.resumeChipInset * scale,
                    progressBottomInset: metrics.resumeChipInset * scale
                )
            } else {
                ResumeChipOverlay(
                    item: MediaItem(id: "continue-watching-preview", title: "", kind: .movie, runtime: 3600, resumePosition: 1800),
                    bottomScrimStart: style.showsSeriesArtwork ? ContinueWatchingCardShape.scrimStart : 0.60,
                    bottomScrimDepth: style.showsSeriesArtwork ? ContinueWatchingCardShape.scrimDepth : 0.60,
                    compactHorizontalLayout: usesAdaptivePortraitText
                )
                .frame(width: width / scale, height: height / scale)
                .scaleEffect(scale)
                .frame(width: width, height: height)
            }
        }
        .plozzChromeFocused(true)
    }

    private var usesAdaptivePortraitText: Bool {
        #if os(iOS)
        style.layout == .portrait
        #else
        false
        #endif
    }
}
#endif
