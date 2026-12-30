#if canImport(SwiftUI)
import SwiftUI
import CoreModels
#if canImport(UIKit)
import UIKit
#endif

public struct SkeletonCardView: View {
    public enum Style { case poster, landscape }

    private let style: Style
    private let captionOverride: Bool?
    @Environment(\.plozzCardCaptionsHidden) private var captionsHidden
    @Environment(\.plozzContinueWatchingCaptionsHidden) private var continueWatchingCaptionsHidden
    @Environment(\.plozzContinueWatchingCaptionsHiddenWithArtworkTitle) private var continueWatchingArtworkCaptionsHidden
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.plozzContinueWatchingPlaybackDetails) private var playbackDetails
    private var showsCaption: Bool {
        if let captionOverride { return captionOverride }
        if showsSeriesArtwork || artworkPolicy.area == .continueWatching {
            return !(showsSeriesArtwork ? continueWatchingArtworkCaptionsHidden : continueWatchingCaptionsHidden)
        }
        return !captionsHidden
    }
    private let showsSeriesArtwork: Bool
    private let isFocused: Bool
    private let showsProgress: Bool
    private let focus: PlozzCardFocus.Binding?

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    public init(
        style: Style = .poster,
        showsCaption: Bool? = nil,
        showsSeriesArtwork: Bool = false,
        isFocused: Bool = false,
        showsProgress: Bool = false,
        focus: PlozzCardFocus.Binding? = nil
    ) {
        self.style = style
        self.captionOverride = showsCaption
        self.showsSeriesArtwork = showsSeriesArtwork
        self.isFocused = isFocused
        self.showsProgress = showsProgress
        self.focus = focus
    }

    private var artworkSize: CGSize {
        guard showsSeriesArtwork else {
            return CGSize(width: metrics.landscapeWidth, height: metrics.landscapeHeight)
        }
        let width = metrics.continueWatchingWidth
        return CGSize(
            width: width,
            height: (width / ContinueWatchingCardShape.aspectRatio).rounded()
        )
    }

    @ViewBuilder
    public var body: some View {
        if let focus {
            cardBody
                .focusableCard(
                    isFocused: focus, cornerRadius: borderlessCornerRadius,
                    nativeFocusInContent: cardStyle == .borderless, action: {}
                )
                .plozzCardFocusTransition(isFocused: isFocused)
        } else {
            cardBody
        }
    }

    @ViewBuilder
    private var cardBody: some View {
        #if os(tvOS)
        if focusStyle.usesSystemEffect && cardStyle == .borderless {
            nativeCard
        } else {
            styledBody
        }
        #else
        styledBody
        #endif
    }

    private var surfaceFocused: Bool { isFocused && focusStyle.drawsFocusOutline }

    @ViewBuilder
    private var styledBody: some View {
        switch cardStyle {
        case .framed:
            switch style {
            case .poster: posterCard
            case .landscape: landscapeCard
            }
        case .borderless:
            borderlessCard
        }
    }

    private var posterCard: some View {
        VStack(alignment: .leading, spacing: metrics.posterCaptionTopSpacing) {
            Color.clear
                .aspectRatio(borderlessAspectRatio, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay {
                    MediaArtworkSkeleton(cornerRadius: metrics.posterArtworkCornerRadius)
                }
                .clipShape(RoundedRectangle(cornerRadius: metrics.posterArtworkCornerRadius, style: .continuous))
                .plozzMediaEdge(cornerRadius: metrics.posterArtworkCornerRadius)
                .overlay {
                    SkeletonLoadingIndicator(isVisible: showsProgress)
                }

            if showsCaption {
                textLines(contentWidth: metrics.posterWidth - 2 * metrics.posterCaptionHorizontalInset, spacing: 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, metrics.posterCaptionHorizontalInset)
                    .padding(.bottom, metrics.posterCaptionInset)
            }
        }
        .shimmering()
        .plozzFramedMediaCard(
            innerCornerRadius: metrics.posterArtworkCornerRadius,
            isFocused: surfaceFocused
        )
        .plozzCardRasterize(reduceTransparency: reduceTransparency)
        .plozzRestingCardShadow(isFocused: isFocused)
        .plozzCardFocusLift(
            isFocused: isFocused, cornerRadius: metrics.posterCardCornerRadius,
            outlineScale: PlozzTheme.Metrics.focusedCardScale
        )
    }

    private var landscapeCard: some View {
        VStack(alignment: .leading, spacing: metrics.landscapeCaptionTopSpacing) {
            Color.clear
                .aspectRatio(borderlessAspectRatio, contentMode: .fit)
                .frame(idealWidth: artworkSize.width, maxWidth: .infinity)
                .overlay(palette.fill)
                .clipShape(RoundedRectangle(cornerRadius: metrics.landscapeArtworkCornerRadius, style: .continuous))
                .plozzMediaEdge(cornerRadius: metrics.landscapeArtworkCornerRadius)
                .overlay {
                    SkeletonLoadingIndicator(isVisible: showsProgress)
                }

            if showsCaption {
                textLines(contentWidth: artworkSize.width - 2 * metrics.landscapeCaptionHorizontalInset, spacing: 4)
                    .padding(.horizontal, metrics.landscapeCaptionHorizontalInset)
                    .padding(.bottom, metrics.landscapeCaptionInset)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .shimmering()
        .plozzFramedMediaCard(
            innerCornerRadius: metrics.landscapeArtworkCornerRadius,
            isFocused: surfaceFocused
        )
        .plozzCardRasterize(reduceTransparency: reduceTransparency)
        .plozzRestingCardShadow(isFocused: isFocused)
        .plozzCardFocusLift(
            isFocused: isFocused, cornerRadius: metrics.landscapeCardCornerRadius,
            outlineScale: PlozzTheme.Metrics.mediumFocusedCardScale
        )
    }

    #if os(tvOS)
    // MARK: Native (system focus, "Posters" style)

    private var nativeCard: some View {
        VStack(spacing: metrics.nativePosterCaptionSpacing) {
            nativeArtwork
                .shimmering(active: !showsProgress)
                .frame(maxWidth: .infinity)
            if showsCaption {
                nativeCaption
                    .offset(y: isFocused ? metrics.nativePosterCaptionFocusTravel : 0)
            }
        }
        .padding(.horizontal, metrics.borderlessCardSideMargin)
    }

    @ViewBuilder
    private var nativeArtwork: some View {
        let artwork = NativePosterPlaceholder(
            aspectRatio: borderlessAspectRatio,
            fallbackWidth: nativeArtworkWidth,
            fill: palette.fill,
            focus: focus,
            showsProgress: showsProgress
        )
        if let focus {
            artwork.focused(focus.focusState)
        } else {
            artwork
        }
    }

    private var nativeArtworkWidth: CGFloat {
        switch style {
        case .poster: metrics.posterWidth
        case .landscape: artworkSize.width
        }
    }

    private var nativeCaption: some View {
        let title = UIFont.systemFont(ofSize: metrics.cardTitleFontSize, weight: .semibold)
        let subtitle = UIFont.systemFont(ofSize: metrics.cardSubtitleFontSize)
        return VStack(spacing: 2) {
            nativeCaptionLine(height: ceil(title.lineHeight), fraction: 0.7, pill: (16 * metrics.scale).rounded())
            nativeCaptionLine(height: ceil(subtitle.lineHeight), fraction: 0.45, pill: (13 * metrics.scale).rounded())
        }
        .padding(.bottom, metrics.nativePosterCaptionFocusTravel)
        .shimmering()
    }

    private func nativeCaptionLine(height: CGFloat, fraction: CGFloat, pill: CGFloat) -> some View {
        Capsule(style: .continuous)
            .fill(palette.fill)
            .frame(width: (nativeArtworkWidth * fraction).rounded(), height: pill)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
    }
    #endif

    // MARK: Borderless ("Posters" style)

    private var borderlessCard: some View {
        VStack(alignment: .leading, spacing: borderlessCaptionSpacing) {
            borderlessArtwork

            if showsCaption {
                textLines(contentWidth: borderlessCaptionContentWidth, spacing: 2)
                    .padding(.horizontal, borderlessCaptionInset)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .offset(y: focusStyle.usesSystemEffect || isFocused ? 0 : -captionPush)
                    .shimmering()
            }
        }
        .padding(.horizontal, metrics.borderlessCardSideMargin)
        .compositingGroup()
    }

    private var borderlessArtwork: some View {
        Color.clear
            .aspectRatio(borderlessAspectRatio, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                MediaArtworkSkeleton(cornerRadius: borderlessCornerRadius)
                    .shimmering()
            }
            .clipShape(RoundedRectangle(cornerRadius: borderlessCornerRadius, style: .continuous))
            .plozzMediaEdge(cornerRadius: borderlessCornerRadius)
            .overlay {
                SkeletonLoadingIndicator(isVisible: showsProgress)
            }
            .plozzFocusHalo(
                cornerRadius: borderlessCornerRadius,
                focusScale: PlozzTheme.Metrics.mediumFocusedCardScale,
                isFocused: isFocused
            )
    }

    private var borderlessAspectRatio: CGFloat {
        switch style {
        case .poster: return showsSeriesArtwork ? playbackDetails.cardAspectRatio : 2.0 / 3.0
        case .landscape: return showsSeriesArtwork
            ? ContinueWatchingCardShape.aspectRatio
            : 16.0 / 9.0
        }
    }

    private var borderlessCornerRadius: CGFloat {
        switch style {
        case .poster: return metrics.borderlessPosterCornerRadius
        case .landscape: return metrics.borderlessLandscapeCornerRadius
        }
    }

    private var borderlessCaptionInset: CGFloat {
        switch style {
        case .poster: return metrics.posterCaptionHorizontalInset
        case .landscape: return metrics.landscapeCaptionHorizontalInset
        }
    }

    private var borderlessCaptionSpacing: CGFloat {
        let base: CGFloat
        switch style {
        case .poster: base = metrics.posterCaptionTopSpacing
        case .landscape: base = metrics.landscapeCaptionTopSpacing
        }
        return base + captionPush
    }

    private var captionPush: CGFloat {
        metrics.focusCaptionPush(for: focusStyle)
    }

    private var borderlessCaptionContentWidth: CGFloat {
        let slot: CGFloat
        switch style {
        case .poster: slot = metrics.posterWidth
        case .landscape: slot = metrics.cardSlotWidth(
            for: .landscape,
            cardStyle: .borderless,
            showsSeriesArtwork: showsSeriesArtwork
        )
        }
        return slot - 2 * metrics.borderlessCardSideMargin - 2 * borderlessCaptionInset
    }

    private func textLines(contentWidth: CGFloat, spacing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            capsuleLine(font: .system(size: style == .poster ? metrics.posterTitleFontSize : metrics.cardTitleFontSize, weight: .semibold), width: max(contentWidth * 0.7, 1), height: (16 * metrics.scale).rounded())
            capsuleLine(font: .system(size: style == .poster ? metrics.posterSubtitleFontSize : metrics.cardSubtitleFontSize), width: max(contentWidth * 0.45, 1), height: (13 * metrics.scale).rounded())
        }
    }

    private func capsuleLine(font: Font, width: CGFloat, height: CGFloat) -> some View {
        Text(verbatim: " ")
            .font(font)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hidden()
            .overlay(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(palette.fill)
                    .frame(width: width, height: height)
            }
    }
}

struct SkeletonLoadingIndicator: View {
    let isVisible: Bool
    @Environment(\.themePalette) private var palette

    var body: some View {
        Group {
            if isVisible {
                ProgressView().tint(palette.primaryText)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
