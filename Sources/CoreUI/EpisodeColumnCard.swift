#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import MetadataKit

public extension View {
    func plozzUpcomingEpisodeArtwork(_ isUpcoming: Bool) -> some View {
        saturation(isUpcoming ? 0 : 1)
            .opacity(isUpcoming ? 0.05 : 1)
    }
}

public struct UpcomingEpisodeReleaseOverlay: View {
    private let release: Text
    private let title: Text?

    public init(release: Text, title: Text?) {
        self.release = release
        self.title = title
    }

    public var body: some View {
        VStack(spacing: 8) {
            if let title { title.lineLimit(3) }
            Label { release } icon: { Image(systemName: "clock") }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.primary)
        .padding(.horizontal, 12)
    }
}

/// The fixed standard-size, borderless episode column used only on series detail.
///
/// `Equatable` so callers can wrap it in `.equatable()`, and that is a measured
/// requirement rather than a nicety. The card stores its `action` closure, and
/// closures never compare equal, so SwiftUI's structural check on the view value
/// always failed: EVERY card in the rail re-evaluated its body whenever the
/// parent did. `Self._printChanges()` on an A12 Apple TV recorded 2550
/// `@self changed` rebuilds against only 141 real focus changes — an 18×
/// amplification — and most of them fired during hero transitions, when nothing
/// about any card had changed at all.
///
/// Comparing the inputs is sound because everything the card draws is derived
/// from them: `presentation` is built from exactly this pair, and the body's
/// remaining direct reads are all off `item`. Focus, the synopsis animation and
/// environment values are separate graph dependencies, so they still invalidate
/// the body normally — `.equatable()` only short-circuits the *value* check.
public struct EpisodeColumnCard: View, Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.spoilerSettings == rhs.spoilerSettings
    }

    public static let artworkSize = CGSize(width: 480, height: 270)
    public static let trailingSpacing: CGFloat = 16
    public static let slotWidth = artworkSize.width + trailingSpacing
    @Environment(\.episodeColumnArtworkSize) private var fittedArtworkSize

    private let item: MediaItem
    private let spoilerSettings: SpoilerSettings
    private let presentation: EpisodeColumnPresentation
    private let action: () -> Void

    @PlozzCardFocus private var isFocused: Bool
    #if os(tvOS)
    @State private var nativeArtwork = ArtworkResolutionState()
    #endif
    @State private var synopsisVisible = false
    @State private var synopsisAtRest = false
    @State private var isMenuPresented = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.plozzWatchStatusIndicator) private var watchStatusIndicator
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzCardCaptionsHidden) private var captionsHidden
    @Environment(\.plozzCardCaptionSettings) private var captionSettings
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.detailHeaderSettings) private var detailSettings
    @Environment(\.plozzHeroBaseTextScale) private var appTextScale

    private let metrics = PlozzMetrics.standard
    private var descriptionsOnFocus: Bool {
        #if os(tvOS)
        captionSettings.episodeDescriptionsOnFocus
        #else
        true
        #endif
    }
    private var showsSynopsis: Bool { !descriptionsOnFocus || synopsisVisible }
    private var captionIsFocused: Bool { isFocused || isMenuPresented }
    private var textScale: CGFloat {
        #if os(tvOS)
        PlozzTypography.scale(local: detailSettings?.settings.textSize.scale ?? 1, app: appTextScale)
        #else
        1
        #endif
    }

    public init(
        item: MediaItem,
        spoilerSettings: SpoilerSettings = .default,
        action: @escaping () -> Void
    ) {
        self.item = item
        self.spoilerSettings = spoilerSettings
        self.presentation = EpisodeColumnPresentation(
            item: item,
            spoilerSettings: spoilerSettings
        )
        self.action = action
    }

    public var body: some View {
        let _ = plozzTraceBodyChanges { Self._printChanges() }
        cardContent
        .frame(width: fittedArtworkSize.width, alignment: .leading)
        .padding(.trailing, Self.trailingSpacing)
        .focusableCard(
            isFocused: $isFocused,
            cornerRadius: metrics.landscapeCardCornerRadius,
            nativeFocusInContent: true,
            action: action
        )
        .compositingGroup()
        .plozzCardFocusTransition(isFocused: isFocused, animates: !reduceMotion)
        .task(id: synopsisTaskID) {
            synopsisVisible = false
            synopsisAtRest = false
            guard descriptionsOnFocus, captionIsFocused, !captionsHidden else { return }
            if reduceMotion {
                synopsisVisible = true
                synopsisAtRest = true
                return
            }
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled else { return }
            synopsisVisible = true
            synopsisAtRest = true
        }
        .mediaItemContextMenu(
            for: item, nativeControl: focusStyle.usesSystemEffect,
            onNativePresentationChanged: { isMenuPresented = $0 }
        )
        .environment(\.plozzCardStyle, .borderless)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel)
        .accessibilityValue(item.upcomingReleaseText.map { Text($0) } ?? Text(verbatim: ""))
    }

    private var episodeCaption: some View {
        VStack(alignment: .leading, spacing: 0) {
            presentation.titleLine
                .font(.system(size: PlozzTypography.episodeTitle.scaled(by: textScale).pointSize, weight: .semibold))
                .foregroundStyle(presentation.isUpcoming ? .secondary : .primary)
                .lineLimit(1)
                .padding(.top, metrics.landscapeCaptionTopSpacing + metrics.focusCaptionPush)

            SpoilerSafeOverviewText(
                overview: presentation.overviewTreatment == .blurred
                    ? EpisodeColumnPresentation.compactOverview(item.overview)
                    : presentation.visibleOverview,
                hidesSpoilers: presentation.overviewTreatment == .blurred
                    || presentation.overviewTreatment == .placeholder,
                mode: spoilerSettings.mode,
                lineCount: 3,
                fontSize: PlozzTypography.episodeDescription.scaled(by: textScale).pointSize,
                lineSpacing: PlozzTypography.episodeDescription.scaled(by: textScale).lineSpacing,
                maxWidth: fittedArtworkSize.width
            )
            .opacity(showsSynopsis ? 1 : 0)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.12),
                value: showsSynopsis
            )
            .offset(y: usesNativeCaptionMotion || reduceMotion || !descriptionsOnFocus || synopsisAtRest ? 0 : -metrics.focusCaptionPush)
            .animation(
                usesNativeCaptionMotion || reduceMotion ? nil : .smooth(duration: 0.28),
                value: synopsisAtRest
            )
            .padding(.top, 10)
        }
        .offset(y: usesNativeCaptionMotion || reduceMotion || captionIsFocused ? 0 : -metrics.focusCaptionPush)
        .animation(
            usesNativeCaptionMotion || reduceMotion ? nil : PlozzTheme.Metrics.cardFocusAnimation(
                isFocused: captionIsFocused, focusStyle: focusStyle, reduceMotion: reduceMotion
            ),
            value: captionIsFocused
        )
    }

    private var usesNativeCaptionMotion: Bool {
        #if os(tvOS)
        focusStyle.usesSystemEffect
        #else
        false
        #endif
    }

    private var synopsisTaskID: SynopsisTaskID {
        SynopsisTaskID(
            isFocused: captionIsFocused, reduceMotion: reduceMotion,
            captionsHidden: captionsHidden, descriptionsOnFocus: descriptionsOnFocus
        )
    }

    private struct SynopsisTaskID: Hashable {
        let isFocused: Bool
        let reduceMotion: Bool
        let captionsHidden: Bool
        let descriptionsOnFocus: Bool
    }

    @ViewBuilder
    private var cardContent: some View {
        #if os(tvOS)
        if focusStyle.usesSystemEffect {
            nativeEpisodeCard
        } else {
            customEpisodeCard
        }
        #else
        customEpisodeCard
        #endif
    }

    private var customEpisodeCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            customEpisodeArtwork
            if !captionsHidden { episodeCaption }
        }
    }

    private var customEpisodeArtwork: some View {
        realArtwork
            .frame(width: fittedArtworkSize.width, height: fittedArtworkSize.height)
            .background { if presentation.isUpcoming { palette.cardSurface } }
            .overlay { episodeOverlays }
            .plozzCardArtworkClip(RoundedRectangle(cornerRadius: metrics.landscapeCardCornerRadius, style: .continuous))
            .plozzMediaEdge(
                cornerRadius: metrics.landscapeCardCornerRadius,
                isEnabled: MediaArtworkPlaceholder.Symbol(for: item) == .playback
            )
            .plozzFocusHalo(
                cornerRadius: metrics.landscapeCardCornerRadius,
                focusScale: reduceMotion ? 1 : PlozzTheme.Metrics.mediumFocusedCardScale,
                isFocused: isFocused
            )
    }

    private var episodeOverlays: some View {
        episodeOverlayContent()
            .overlay(alignment: .topTrailing) { statusIndicator }
    }

    private func episodeOverlayContent(scrimOutset: CGFloat = 0) -> some View {
        ZStack {
            if presentation.isUpcoming, let air = item.upcomingReleaseText {
                UpcomingEpisodeReleaseOverlay(
                    release: Text(air),
                    title: captionsHidden
                        ? presentation.titleLine.font(.system(size: metrics.cardTitleFontSize, weight: .semibold)) : nil
                )
                .font(.system(size: 21, weight: .semibold))
            }
            if presentation.artworkTreatment != .blurred {
                ResumeChipOverlay(item: item)
                    .extendingScrim(by: scrimOutset)
                    .plozzChromeFocused(isFocused)
            }
        }
    }

    #if os(tvOS)
    private var nativeEpisodeCard: some View {
        let source = EpisodeArtworkSource(
            item: item, spoilerSettings: spoilerSettings, policy: artworkPolicy.forArea(.episodes)
        )
        let treatment: NativePosterImageTreatment = presentation.isUpcoming
            ? .upcoming(palette.cardSurface)
            : (presentation.artworkTreatment == .blurred ? .blurred : .original)
        return NativeTVPoster(
            image: nativeArtwork.image, treatment: treatment,
            aspectRatio: fittedArtworkSize.width / fittedArtworkSize.height,
            fallbackWidth: fittedArtworkSize.width, title: nil, subtitle: nil,
            overlay: ZStack {
                if captionsHidden && nativeArtwork.isResolved && nativeArtwork.image == nil { neutralPlaceholder }
                episodeOverlayContent(scrimOutset: 40)
            },
            rasterizesOverlay: false,
            clipsOverlayToArtwork: false,
            indicators: nativeStatusIndicator,
            caption: captionsHidden ? nil : AnyView(episodeCaption),
            captionFocusOffset: reduceMotion ? 0 : metrics.focusCaptionPush,
            focus: $isFocused, action: action
        )
        .focused($isFocused.focusState)
        .frame(width: fittedArtworkSize.width)
        .background {
            FallbackAsyncImage(
                references: source.references, variant: .landscapeCard,
                artworkPolicy: source.policy,
                asyncFallbackURL: source.fallbackURL, pinIdentity: source.pinIdentity,
                content: { _ in Color.clear }, placeholder: { Color.clear }
            )
            .environment(\.artworkResolutionState, nativeArtwork)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }
    #endif

    private var realArtwork: some View {
        let source = EpisodeArtworkSource(
            item: item, spoilerSettings: spoilerSettings, policy: artworkPolicy.forArea(.episodes)
        )
        return FallbackAsyncImage(
            references: source.references,
            variant: .landscapeCard,
            artworkPolicy: source.policy,
            asyncFallbackURL: source.fallbackURL,
            pinIdentity: source.pinIdentity,
            content: { image in
                ArtworkFillImage(image)
                    .blur(radius: presentation.artworkTreatment == .blurred ? 28 : 0)
                    .plozzUpcomingEpisodeArtwork(presentation.isUpcoming)
            },
            placeholder: { neutralPlaceholder }
        )
    }

    private var neutralPlaceholder: some View {
        MediaArtworkPlaceholder(
            symbol: .init(for: item), cornerRadius: metrics.landscapeCardCornerRadius,
            title: captionsHidden && !(presentation.isUpcoming && item.upcomingReleaseText != nil)
                ? presentation.titleLine : nil,
            titleFont: .system(size: metrics.cardTitleFontSize, weight: .semibold)
        )
        .plozzUpcomingEpisodeArtwork(presentation.isUpcoming && !captionsHidden)
    }

    private var statusIndicator: some View {
        nativeStatusIndicator
    }

    private var nativeStatusIndicator: NativePosterIndicators {
        .episode(
            isWatched: presentation.isWatched, hasProgress: presentation.progress != nil,
            isVisible: presentation.artworkTreatment == .visible && !presentation.isUpcoming,
            style: watchStatusIndicator, badgeSize: metrics.watchedBadgeSize, flagSize: metrics.unwatchedFlagSize
        )
    }
}
#endif
