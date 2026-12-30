#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureHomeCore

struct HomeLibrariesRow: View {
    let libraries: [AggregatedLibrary]
    var isPoster = false
    let onSelectLibrary: (MediaLibrary) -> Void
    var onFocused: ((AggregatedLibrary) -> Void)?
    var artworkSource: ((AggregatedLibrary) -> LibraryArtworkSource?)? = nil
    var title: Text = Text("Libraries")

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzRowTitleTightening) private var titleTightening
    @Environment(\.plozzNavigationContentInset) private var navigationContentInset
    @Environment(\.plozzPinnedSidebarActive) private var pinnedSidebarActive
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(\.plozzCardCaptionSettings) private var captions
    @Environment(\.plozzCardCaptionIsShowcase) private var isShowcase
    @Environment(\.mediaRowHeaderTrailingInset) private var pageTrailingInset
    @State private var viewportWidth: CGFloat = 0

    private var usesBorderlessSurface: Bool { focusStyle.usesSystemEffect || cardStyle == .borderless }
    private var leadingInset: CGFloat {
        metrics.cardRowLeadingPadding(PlozzTheme.Metrics.screenPadding, cardStyle: usesBorderlessSurface ? .borderless : .framed)
    }
    private var slotWidth: CGFloat {
        let style: CardStyle = usesBorderlessSurface ? .borderless : .framed
        if isPoster {
            return metrics.portraitRowSlotWidth(
                viewportWidth: viewportWidth, leadingInset: PlozzTheme.Metrics.screenPadding, cardStyle: style,
                showsCaption: captions.showsLabels(in: .homeLibraries, isShowcase: isShowcase)
            )
        }
        return metrics.fittingLandscapeRow(
            viewportWidth: viewportWidth, leadingInset: PlozzTheme.Metrics.screenPadding,
            cardStyle: style, showsSeriesArtwork: false,
            showsCaption: captions.showsLabels(in: .homeLibraries, isShowcase: isShowcase)
        ).cardSlotWidth(for: .landscape, cardStyle: style)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.sectionTitleSpacing - titleTightening) {
            title
                .accessibilityIdentifier("media-row-title")
                .font(PlozzRailTitle.font(sectionHeaderFontSize: metrics.sectionHeaderFontSize))
                .minimumScaleFactor(1)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, PlozzTheme.Metrics.screenPadding + navigationContentInset)
                .modifier(PlozzRowTitlePosition())
            PinnedSidebarLeadingFade(
                isActive: pinnedSidebarActive,
                inset: navigationContentInset,
                verticalOverhang: metrics.railShadowClearance,
                cardPitch: slotWidth + metrics.cardSpacing
            ) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: metrics.cardSpacing) {
                        ForEach(libraries) { aggregated in
                            LibraryCardView(
                                aggregated: aggregated,
                                subtitle: HomeView.librarySubtitle(for: aggregated, in: libraries),
                                railSlotWidth: slotWidth,
                                aspectRatio: isPoster ? 2 / 3 : 16 / 9,
                                action: { onSelectLibrary(aggregated.library) },
                                onFocusChange: { focused in
                                    if focused { onFocused?(aggregated) }
                                },
                                artworkSource: artworkSource?(aggregated)
                            )
                        }
                    }
                    .padding(.leading, leadingInset)
                    .padding(.trailing, max(pageTrailingInset, metrics.railShadowClearance))
                    // Reserve space for lift and shadow inside the clip, not in
                    // the surrounding layout.
                    .padding(.vertical, metrics.railShadowClearance)
                }
                .ignoresSafeArea(.container, edges: .trailing)
                .mediaRailViewportWidth($viewportWidth)
                .scrollClipDisabled()
                .padding(.top, metrics.railTopClearanceOffset)
                .padding(.bottom, metrics.railBottomClearanceOffset)
            }
        }
    }
}

struct LibraryCardView: View {
    let aggregated: AggregatedLibrary
    let subtitle: String   // l10n:content — library card subtitle from the server
    var railSlotWidth: CGFloat?
    var aspectRatio: CGFloat = 16 / 9
    var isUpdating: Bool = false
    let action: () -> Void
    var onFocusChange: ((Bool) -> Void)? = nil
    var artworkSource: LibraryArtworkSource? = nil

    @PlozzCardFocus private var isFocused: Bool
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardCaptionSettings) private var captions
    @Environment(\.plozzCardCaptionIsShowcase) private var isShowcase
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    private var surfaceFocused: Bool { isFocused && focusStyle.drawsFocusOutline }
    private var slotWidth: CGFloat { railSlotWidth ?? metrics.landscapeCardSlotWidth }

    private var titleColor: Color {
        PlozzCardCaption.titleColor(isFocused: surfaceFocused, reduceTransparency: reduceTransparency)
    }
    private var subtitleColor: Color {
        PlozzCardCaption.subtitleColor(isFocused: surfaceFocused, reduceTransparency: reduceTransparency)
    }

    var body: some View {
        card.onPlozzCardFocusChange($isFocused) { focused in
            onFocusChange?(focused)
        }
    }

    @ViewBuilder
    private var card: some View {
        #if os(tvOS)
        if focusStyle.usesSystemEffect {
            NativeArtworkPoster(
                width: max(1, slotWidth - metrics.borderlessCardSideMargin * 2),
                aspectRatio: aspectRatio,
                title: aggregated.library.title,
                subtitle: subtitle.isEmpty ? nil : subtitle,
                localizedTitle: aggregated.library.localizedTitle,
                placeholderSymbol: librarySymbol,
                placeholderTint: aggregated.library.imageURL == nil
                    ? ProviderBrandMark.brandTint(aggregated.providerKind) : nil,
                providerKind: aggregated.providerKind,
                mediaShareTransport: aggregated.transportKind,
                showsCaption: captions.showsLabels(in: .homeLibraries, isShowcase: isShowcase),
                focus: $isFocused,
                action: action
            ) {
                LibraryCardArtwork(library: aggregated, source: artworkSource)
            }
        } else {
            customCard
        }
        #else
        customCard
        #endif
    }

    @ViewBuilder
    private var customCard: some View {
        switch cardStyle {
        case .framed:
            framedCard
        case .borderless:
            borderlessCard
        }
    }

    private var framedCard: some View {
        VStack(alignment: .leading, spacing: metrics.landscapeCaptionTopSpacing) {
            artwork
                .frame(width: framedArtworkWidth, height: framedArtworkWidth / aspectRatio)
                .clipShape(RoundedRectangle(cornerRadius: PlozzTheme.Metrics.mediumMediaCornerRadius, style: .continuous))
                .plozzMediaEdge(cornerRadius: PlozzTheme.Metrics.mediumMediaCornerRadius)

            if captions.showsLabels(in: .homeLibraries, isShowcase: isShowcase) {
                framedCaption
            }
        }
        .padding(metrics.cardInset)
        .plozzGlassCard(cornerRadius: metrics.landscapeCardCornerRadius, isFocused: surfaceFocused)
        .plozzCardRasterize(reduceTransparency: reduceTransparency)
        .plozzRestingCardShadow(isFocused: isFocused)
        .plozzCardFocusLift(
            isFocused: isFocused,
            cornerRadius: metrics.landscapeCardCornerRadius,
            outlineScale: PlozzTheme.Metrics.mediumFocusedCardScale
        )
        .focusableCard(isFocused: $isFocused, cornerRadius: metrics.landscapeCardCornerRadius,
                       accessibilityLabel: aggregated.library.displayName(in: locale), accessibilityValue: subtitle,
                       action: action)
        .plozzCardFocusTransition(isFocused: isFocused)
    }

    private var framedCaption: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: PlozzTheme.Spacing.small) {
                ProviderBrandMark(
                    provider: aggregated.providerKind, size: metrics.cardTitleFontSize,
                    mediaShareTransport: aggregated.transportKind
                )
                .environment(\.settingsRowIsFocused, surfaceFocused)
                .accessibilityHidden(true)
                PlozzMarqueeText(
                    text: aggregated.library.displayName,
                    font: .system(size: metrics.cardTitleFontSize, weight: .semibold),
                    color: titleColor,
                    inset: 0,
                    fadeWidth: metrics.landscapeCaptionInset * PlozzTheme.Metrics.marqueeFadeRatio,
                    isFocused: isFocused
                )
            }
            .padding(.horizontal, metrics.landscapeCaptionInset)
            PlozzMarqueeText(
                text: Text(subtitle.isEmpty ? " " : subtitle),
                font: .system(size: metrics.cardSubtitleFontSize),
                color: subtitleColor,
                inset: metrics.landscapeCaptionInset,
                isFocused: isFocused
            )
            .opacity(subtitle.isEmpty ? 0 : 1)
        }
        .padding(.bottom, metrics.landscapeCaptionInset)
        .frame(width: framedArtworkWidth, alignment: .leading)
    }

    private var framedArtworkWidth: CGFloat { max(1, slotWidth - 2 * metrics.cardInset) }

    private var borderlessCard: some View {
        let width = max(1, slotWidth - metrics.borderlessCardSideMargin * 2)
        let push = metrics.focusCaptionPush(for: focusStyle)
        return VStack(alignment: .leading, spacing: metrics.landscapeCaptionTopSpacing + push) {
            Color.clear
                .aspectRatio(aspectRatio, contentMode: .fit)
                .frame(width: width)
                .overlay { artwork }
                .clipShape(RoundedRectangle(cornerRadius: metrics.landscapeCardCornerRadius, style: .continuous))
                .plozzMediaEdge(cornerRadius: metrics.landscapeCardCornerRadius)
                .plozzFocusHalo(
                    cornerRadius: metrics.landscapeCardCornerRadius,
                    focusScale: PlozzTheme.Metrics.mediumFocusedCardScale,
                    isFocused: isFocused
                )

            if captions.showsLabels(in: .homeLibraries, isShowcase: isShowcase) {
                BorderlessCardCaption(
                    title: aggregated.library.displayName,
                    subtitle: subtitle.isEmpty ? nil : subtitle,
                    horizontalInset: metrics.landscapeCaptionInset,
                    isFocused: isFocused,
                    providerKind: aggregated.providerKind,
                    mediaShareTransport: aggregated.transportKind
                )
                .frame(width: width)
                .offset(y: focusStyle.usesSystemEffect || isFocused ? 0 : -push)
            }
        }
        .padding(.horizontal, metrics.borderlessCardSideMargin)
        .focusableCard(isFocused: $isFocused, cornerRadius: metrics.landscapeCardCornerRadius,
                       accessibilityLabel: aggregated.library.displayName(in: locale), accessibilityValue: subtitle,
                       action: action)
        .compositingGroup()
        .plozzCardFocusTransition(isFocused: isFocused)
    }

    @ViewBuilder
    private var artwork: some View {
        LibraryCardArtwork(library: aggregated, source: artworkSource)
    }

    private var librarySymbol: String {
        switch aggregated.library.kind {
        case .movie: return "film.stack.fill"
        case .series: return "tv.fill"
        case .collection: return "rectangle.stack.fill"
        default: return "square.stack.3d.up.fill"
        }
    }
}
#endif
