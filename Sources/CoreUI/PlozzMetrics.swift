#if canImport(SwiftUI)
import SwiftUI
import CoreModels
#if canImport(UIKit)
import UIKit
#endif

public extension DesktopMediaRailLayout {
    static func featuredRail(in viewportWidth: CGFloat, metrics: PlozzMetrics) -> (size: CGSize, spacing: CGFloat) {
        let maximum = 2 * posterMaximum * metrics.scale + metrics.cardSpacing
        guard viewportWidth.isFinite, viewportWidth > pageInset + 2 * metrics.cardSpacing else {
            return (CGSize(width: maximum, height: maximum * 1.25), metrics.cardSpacing)
        }
        let fit = MediaRailLayout.fit(
            available: viewportWidth - pageInset, preferredCount: 1, spacing: metrics.cardSpacing,
            maximumArtworkWidth: maximum, peekWidth: metrics.homeRailPeekWidth, featured: true
        )
        return (CGSize(width: fit.width, height: fit.width * 1.25), fit.spacing)
    }

    static func featuredSize(in viewportWidth: CGFloat, metrics: PlozzMetrics) -> CGSize {
        featuredRail(in: viewportWidth, metrics: metrics).size
    }
}

private struct DesktopMediaRailMetrics: ViewModifier {
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardStyle) private var cardStyle
    @State private var width: CGFloat = 0

    @ViewBuilder
    func body(content: Content) -> some View {
        if metrics.usesDesktopSizing {
            content
                .environment(\.plozzMetrics, metrics.fittingDesktopRail(in: width, cardStyle: cardStyle))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        } else {
            content
        }
    }
}

extension View {
    public func plozzDesktopMediaRailLayout() -> some View {
        modifier(DesktopMediaRailMetrics())
    }
}

public struct PlozzMetrics: Equatable, Sendable {
    public let density: UIDensity
    public let scale: CGFloat
    public let usesDesktopSizing: Bool
    private let geometryScale: CGFloat
    let railTextWidthScale: CGFloat
    enum HomeRailFit: Sendable { case independent, compact, poster }
    var homeRailFit: HomeRailFit = .independent
    package var alignsHomeRails: Bool { homeRailFit != .independent }
    package var homeRailPeekWidth: CGFloat? { alignsHomeRails ? posterWidth * MediaRailLayout.peekFraction : nil }
    package var homeFeaturedPeekWidth: CGFloat? { homeRailFit == .compact ? 8 : homeRailPeekWidth }
    private var railCardHeightLimit: CGFloat?
    private(set) var maximumFeaturedArtworkWidth: CGFloat?
    private var railCaptionHeight: CGFloat = 0

    #if os(tvOS)
    private var homePosterStyle: CardStyle?
    private var homePosterShowsCaption = true

    public func matchingHomePosters(cardStyle: CardStyle, showsCaption: Bool) -> Self {
        var result = self
        result.homePosterStyle = cardStyle
        result.homePosterShowsCaption = showsCaption
        return result
    }

    func homePosterPeek(in viewport: CGFloat, leadingInset: CGFloat) -> CGFloat? {
        guard let style = homePosterStyle, viewport > leadingInset else { return nil }
        let slot = portraitRowSlotWidth(
            viewportWidth: viewport, leadingInset: leadingInset, cardStyle: style, showsCaption: homePosterShowsCaption
        )
        let margin = style == .framed ? cardInset : borderlessCardSideMargin
        return max(0, slot - 2 * margin) * MediaRailLayout.peekFraction
    }

    public func fittingRailHeight(_ height: CGFloat, focusStyle: CardFocusStyle, featuredHeight: CGFloat? = nil) -> Self {
        var result = self
        let heading = UIFont.systemFont(ofSize: sectionHeaderFontSize, weight: .bold).lineHeight.rounded(.up)
        let chrome = heading + sectionTitleSpacing + railTopPadding + railVerticalPadding
        result.railCardHeightLimit = max(1, height - chrome)
        result.maximumFeaturedArtworkWidth = max(1, (featuredHeight ?? height) - chrome) * 4 / 5
        let title = UIFont.systemFont(ofSize: cardTitleFontSize, weight: .semibold).lineHeight.rounded(.up)
        let subtitle = UIFont.systemFont(ofSize: cardSubtitleFontSize).lineHeight.rounded(.up)
        result.railCaptionHeight = title + subtitle + 4 + nativePosterCaptionSpacing
            + (focusStyle.usesSystemEffect ? nativePosterCaptionFocusTravel : focusCaptionPush(for: focusStyle))
        return result
    }
    #endif

    func maximumRailArtworkWidth(aspect: CGFloat, cardStyle: CardStyle, showsCaption: Bool) -> CGFloat? {
        railCardHeightLimit.map { limit in
            let frame = cardStyle == .framed ? 2 * cardInset : 0
            let caption = showsCaption ? railCaptionHeight
                + (cardStyle == .framed ? max(posterCaptionInset, landscapeCaptionInset) : 0) : 0
            return max(1, limit - frame - caption) * aspect
        }
    }

    // MARK: Card artwork sizes (scaled)

    public private(set) var posterWidth: CGFloat
    public private(set) var posterHeight: CGFloat
    public private(set) var landscapeWidth: CGFloat
    public private(set) var landscapeHeight: CGFloat
    public private(set) var continueWatchingWidth: CGFloat
    private let continueWatchingTargetWidth: CGFloat
    public let cardInset: CGFloat

    // MARK: Circular tile sizes (scaled)

    public let artistTileDiameter: CGFloat
    public private(set) var castTileDiameter: CGFloat
    public let circleFocusPadding: CGFloat

    // MARK: Focus caption movement (scaled)

    public let focusCaptionPush: CGFloat

    // MARK: Borderless ("Posters") card style (scaled)

    public let borderlessCardSideMargin: CGFloat

    public var progressBarHeight: CGFloat { resumeChipBarHeight }

    public private(set) var unwatchedFlagSize: CGFloat

    public private(set) var watchedBadgeSize: CGFloat
    private var fittedPosterIndicatorWidth: CGFloat?

    public func posterLibraryMarkLayout(badgeInset: CGFloat) -> (diameter: CGFloat, inset: CGFloat) {
        if let width = fittedPosterIndicatorWidth {
            return (min(width * 3 / 7, 28 * scale).rounded(), 2 * scale)
        }
        return (watchedBadgeSize, floatingBadgeInset(minimum: badgeInset))
    }

    func floatingBadgeInset(minimum: CGFloat) -> CGFloat {
        max(minimum, MediaWatchIndicatorStyle.floatingInset(for: watchedBadgeSize))
    }

    public func fittingPosterIndicators(toWidth width: CGFloat) -> Self {
        var result = self
        result.fittedPosterIndicatorWidth = width
        let fraction = width / PlozzTheme.Metrics.posterWidth
        result.unwatchedFlagSize = min(unwatchedFlagSize, max(24 * scale, PlozzTheme.Metrics.unwatchedFlagSize * fraction))
        result.watchedBadgeSize = min(watchedBadgeSize, max(18 * scale, PlozzTheme.Metrics.watchedBadgeSize * fraction))
        return result
    }

    // MARK: Media spacing (scaled)

    public let cardSpacing: CGFloat
    public let gridSpacing: CGFloat
    public let rowSpacing: CGFloat
    public let sectionTitleSpacing: CGFloat
    public let railTopPadding: CGFloat
    public let railVerticalPadding: CGFloat
    public let railShadowClearance: CGFloat
    public var railTopClearanceOffset: CGFloat { railClearanceOffset(for: railTopPadding) }
    public var railBottomClearanceOffset: CGFloat { railClearanceOffset(for: railVerticalPadding) }
    public func railClearanceOffset(for desired: CGFloat) -> CGFloat { desired - railShadowClearance }

    // MARK: Poster grid

    public let posterGridColumns: Int

    // MARK: Caption fonts (scaled)

    public let cardTitleFontSize: CGFloat
    public let cardSubtitleFontSize: CGFloat
    public let posterTitleFontSize: CGFloat
    public let posterSubtitleFontSize: CGFloat
    public let cardStatusCueFontSize: CGFloat
    public let cardStatusCueHorizontalPadding: CGFloat
    public let cardStatusCueVerticalPadding: CGFloat
    public let resumeChipFontSize: CGFloat
    public let resumeChipInset: CGFloat
    let releaseCaptionInset: CGFloat
    public let resumeChipBarWidth: CGFloat
    public let resumeChipBarHeight: CGFloat
    public let resumeChipAccessorySize: CGFloat
    public let heroProgressBarHeight: CGFloat
    public let artworkMenuGlyphSize: CGFloat
    public let artworkMenuTargetSize: CGFloat
    public let artworkMenuInset: CGFloat
    public let sectionHeaderFontSize: CGFloat

    public var posterColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: gridSpacing, alignment: .top),
            count: posterGridColumns
        )
    }

    public var libraryPosterColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: gridSpacing, alignment: .top),
            count: density == .standard ? 6 : posterGridColumns
        )
    }

    public var landscapeCardSlotWidth: CGFloat {
        landscapeWidth + cardInset * 2
    }

    public func focusCaptionPush(for focusStyle: CardFocusStyle) -> CGFloat {
        guard geometryScale == 1 else { return 0 }
        guard focusStyle == .highlight else { return focusCaptionPush }
        return (focusCaptionPush * PlozzTheme.Metrics.highlightCaptionPushRatio).rounded()
    }

    public func artworkSize(
        for style: PosterCardView.Style,
        showsSeriesArtwork: Bool = false,
        playbackDetails: ContinueWatchingPlaybackDetails = .default
    ) -> CGSize {
        switch style {
        case .poster:
            return CGSize(width: posterWidth, height: posterHeight)
        case .landscape:
            if showsSeriesArtwork {
                return CGSize(
                    width: continueWatchingWidth,
                    height: (continueWatchingWidth / ContinueWatchingCardShape.aspectRatio).rounded()
                )
            }
            return CGSize(width: landscapeWidth, height: landscapeHeight)
        }
    }

    public func cardSlotWidth(
        for style: PosterCardView.Style,
        cardStyle: CardStyle,
        showsSeriesArtwork: Bool = false
    ) -> CGFloat {
        let artworkWidth = artworkSize(for: style, showsSeriesArtwork: showsSeriesArtwork).width
        let sideInset = switch cardStyle {
        case .framed: cardInset
        case .borderless: borderlessCardSideMargin
        }
        return artworkWidth + sideInset * 2
    }

    public func cardRowLeadingPadding(_ titleInset: CGFloat, cardStyle: CardStyle) -> CGFloat {
        switch cardStyle {
        case .framed: titleInset
        case .borderless: titleInset - borderlessCardSideMargin
        }
    }

    public func portraitRowSlotWidth(
        viewportWidth: CGFloat, leadingInset: CGFloat, cardStyle: CardStyle, showsCaption: Bool = true
    ) -> CGFloat {
        guard viewportWidth > 0 else { return posterWidth }
        let wholeCards = Int(((PlozzTheme.Metrics.portraitRowVisibleCards / (scale * railTextWidthScale))
            - MediaRailLayout.peekFraction).rounded())
        let sideMargin = cardStyle == .borderless ? borderlessCardSideMargin : cardInset
        let artworkLeading = leadingInset + (cardStyle == .framed ? cardInset : 0)
        let available = viewportWidth - artworkLeading
        let count = MediaRailLayout.fittingCount(
            wholeCards, available: available, spacing: cardSpacing, sideMargin: sideMargin,
            maximumArtworkWidth: maximumRailArtworkWidth(aspect: 2 / 3, cardStyle: cardStyle, showsCaption: showsCaption)
        )
        return MediaRailLayout.slotWidth(
            available: available, count: count, spacing: cardSpacing, sideMargin: sideMargin
        )
    }

    public func fittingLandscapeRow(
        viewportWidth: CGFloat, leadingInset: CGFloat, cardStyle: CardStyle, showsSeriesArtwork: Bool,
        showsCaption: Bool = true
    ) -> Self {
        guard viewportWidth > leadingInset else { return self }
        let available = viewportWidth - leadingInset - (cardStyle == .framed ? cardInset : 0)
        let size = artworkSize(for: .landscape, showsSeriesArtwork: showsSeriesArtwork)
        let targetWidth = showsSeriesArtwork ? size.width : size.width * railTextWidthScale
        let inset = cardStyle == .framed ? cardInset : borderlessCardSideMargin
        let enlargedText = showsSeriesArtwork
            && continueWatchingWidth > (landscapeWidth * ContinueWatchingCardShape.widthScale).rounded()
        #if os(tvOS)
        let peek = homePosterPeek(in: viewportWidth, leadingInset: leadingInset)
        #else
        let peek: CGFloat? = nil
        #endif
        let preferred = MediaRailLayout.wholeCards(
            available: available, preferredSlot: targetWidth + 2 * inset, spacing: cardSpacing, sideMargin: inset,
            rounding: enlargedText || scale > 1 ? .down : .toNearestOrAwayFromZero
        )
        let count = MediaRailLayout.fittingCount(
            preferred, available: available, spacing: cardSpacing, sideMargin: inset,
            maximumArtworkWidth: maximumRailArtworkWidth(
                aspect: size.width / size.height, cardStyle: cardStyle, showsCaption: showsCaption
            ), peekWidth: peek
        )
        let width = MediaRailLayout.slotWidth(
            available: available, count: count, spacing: cardSpacing, sideMargin: inset, peekWidth: peek
        ) - 2 * inset
        var result = self
        if showsSeriesArtwork {
            result.continueWatchingWidth = max(1, width)
        } else {
            result.landscapeWidth = max(1, width)
            result.landscapeHeight = result.landscapeWidth * size.height / size.width
        }
        return result
    }

    public func scalingPosters(by factor: CGFloat) -> PlozzMetrics {
        var metrics = self
        metrics.posterWidth = (posterWidth * factor).rounded()
        metrics.posterHeight = (posterHeight * factor).rounded()
        return metrics
    }

    public func sizingPosters(width: CGFloat) -> PlozzMetrics {
        var metrics = self
        metrics.posterWidth = width
        metrics.posterHeight = width * posterHeight / posterWidth
        return metrics
    }

    public func sizingLandscape(width: CGFloat) -> Self {
        var metrics = self
        metrics.landscapeWidth = width
        metrics.landscapeHeight = width * landscapeHeight / landscapeWidth
        return metrics
    }

    public func fittingContinueWatchingRail(
        in viewportWidth: CGFloat, leadingInset: CGFloat,
        spacing: CGFloat, cardStyle: CardStyle, isPhone: Bool = false
    ) -> Self {
        guard !usesDesktopSizing, viewportWidth.isFinite, viewportWidth > 0 else { return self }
        let margin = cardStyle == .framed ? cardInset : borderlessCardSideMargin
        let available = viewportWidth - leadingInset
        let strideOverhead = spacing + 2 * margin
        let standardLandscapeWidth = (PlozzTheme.Metrics.landscapeWidth * geometryScale).rounded()
        let standardWidth = (standardLandscapeWidth * ContinueWatchingCardShape.widthScale).rounded()
        let sizeScale = continueWatchingTargetWidth / standardWidth
        let artworkWidth: CGFloat
        if isPhone {
            let span = available - strideOverhead
            let target = scale < 1
                ? continueWatchingTargetWidth / scale * ((1 + scale) / 2)
                : span / 1.5 * sizeScale
            artworkWidth = max(1, min(span, target))
        } else {
            let standardColumns = min(4, max(2, floor(available / (220 + strideOverhead))))
            let columns = max(1, Int(floor(standardColumns / sizeScale)))
            artworkWidth = max(1, MediaRailLayout.slotWidth(
                available: available, count: columns, spacing: spacing, sideMargin: margin,
                peekWidth: homeRailFit == .poster ? homeRailPeekWidth : nil
            ) - 2 * margin)
        }
        var result = self
        result.continueWatchingWidth = artworkWidth
        result.landscapeWidth = artworkWidth
        result.landscapeHeight = artworkWidth * 9 / 16
        return result
    }

    // MARK: Concentric card corner radii (derived)

    public var posterArtworkCornerRadius: CGFloat {
        geometryScale < 1 ? PlozzTheme.Metrics.touchMediaCornerRadius : PlozzTheme.Metrics.posterArtCornerRadius
    }

    public var landscapeArtworkCornerRadius: CGFloat {
        geometryScale < 1 ? PlozzTheme.Metrics.touchMediaCornerRadius : PlozzTheme.Metrics.mediumMediaCornerRadius
    }

    public var posterCardCornerRadius: CGFloat {
        posterArtworkCornerRadius + cardInset
    }

    public var landscapeCardCornerRadius: CGFloat {
        landscapeArtworkCornerRadius + cardInset
    }

    public var borderlessPosterCornerRadius: CGFloat {
        geometryScale < 1 ? posterArtworkCornerRadius : posterCardCornerRadius
    }

    public var borderlessLandscapeCornerRadius: CGFloat {
        geometryScale < 1 ? landscapeArtworkCornerRadius : landscapeCardCornerRadius
    }

    // MARK: Caption corner-clearance (derived)

    public var posterCaptionInset: CGFloat {
        max(posterCardCornerRadius * PlozzTheme.Metrics.captionCornerClearanceFactor - cardInset, 0)
    }

    public var landscapeCaptionInset: CGFloat {
        max(landscapeCardCornerRadius * PlozzTheme.Metrics.captionCornerClearanceFactor - cardInset, 0)
    }

    public var posterCaptionHorizontalInset: CGFloat {
        geometryScale < 1 ? PlozzTheme.Metrics.touchCaptionHorizontalInset : posterCaptionInset
    }

    public var landscapeCaptionHorizontalInset: CGFloat {
        geometryScale < 1 ? PlozzTheme.Metrics.touchCaptionHorizontalInset : landscapeCaptionInset
    }

    public var posterCaptionTopSpacing: CGFloat {
        geometryScale < 1 ? 4 : PlozzTheme.Metrics.cardCaptionSpacing
    }

    public var landscapeCaptionTopSpacing: CGFloat {
        geometryScale < 1 ? 4 : PlozzTheme.Metrics.cardCaptionSpacing
    }

    public var nativePosterCaptionSpacing: CGFloat { landscapeCaptionTopSpacing }

    public var nativePosterCaptionFocusTravel: CGFloat {
        max(focusCaptionPush, PlozzTheme.Metrics.nativeFocusCaptionMinimumPush)
    }

    /// Typography is sampled at initialization. Pass the view's Dynamic Type size so changes
    /// invalidate the metrics without a relaunch.
    public init(density: UIDensity, dynamicTypeSize: DynamicTypeSize = .large) {
        self.init(density: density, geometryScale: 1, dynamicTypeSize: dynamicTypeSize)
    }

    public static func touch(
        density: UIDensity,
        dynamicTypeSize: DynamicTypeSize = .large
    ) -> PlozzMetrics {
        PlozzMetrics(density: density, geometryScale: 0.5, dynamicTypeSize: dynamicTypeSize)
    }

    public static func desktop(
        density: UIDensity,
        dynamicTypeSize: DynamicTypeSize = .large
    ) -> PlozzMetrics {
        PlozzMetrics(
            density: density, geometryScale: 0.5, dynamicTypeSize: dynamicTypeSize,
            usesDesktopSizing: true
        )
    }

    public func fittingDesktopRail(in viewportWidth: CGFloat, cardStyle: CardStyle) -> Self {
        guard usesDesktopSizing, viewportWidth.isFinite, viewportWidth > 0 else { return self }
        var result = self
        let margin = cardStyle == .framed ? cardInset : borderlessCardSideMargin
        let available = viewportWidth - DesktopMediaRailLayout.pageInset
        func artworkWidth(
            _ target: CGFloat, inset: CGFloat, spacing: CGFloat, protectText: Bool = false, peekWidth: CGFloat? = nil
        ) -> CGFloat {
            let count = MediaRailLayout.wholeCards(
                available: available, preferredSlot: target + 2 * inset, spacing: spacing, sideMargin: inset,
                rounding: protectText ? .down : .up, peekWidth: peekWidth
            )
            return max(1, MediaRailLayout.slotWidth(
                available: available, count: count, spacing: spacing, sideMargin: inset, peekWidth: peekWidth
            ) - 2 * inset)
        }
        let spacing = cardStyle == .framed ? cardSpacing : max(0, cardSpacing - 2 * margin)
        result.posterWidth = artworkWidth(DesktopMediaRailLayout.posterMaximum * scale, inset: margin, spacing: spacing)
        result.posterHeight = result.posterWidth * 1.5
        let target = DesktopMediaRailLayout.landscapeMaximum * scale
        result.landscapeWidth = artworkWidth(target, inset: margin, spacing: spacing, peekWidth: result.homeRailPeekWidth)
        result.landscapeHeight = result.landscapeWidth * 9 / 16
        result.continueWatchingWidth = artworkWidth(
            continueWatchingTargetWidth, inset: margin, spacing: spacing, protectText: continueWatchingTargetWidth > target.rounded(),
            peekWidth: result.homeRailPeekWidth
        )
        result.castTileDiameter = artworkWidth(DesktopMediaRailLayout.castMaximum * scale, inset: 0, spacing: cardSpacing)
        return result
    }

    private init(
        density: UIDensity, geometryScale: CGFloat, dynamicTypeSize: DynamicTypeSize,
        usesDesktopSizing: Bool = false
    ) {
        let densityScale = CGFloat(density.scale)
        let s = densityScale * geometryScale
        self.density = density
        self.scale = densityScale
        self.geometryScale = geometryScale
        self.usesDesktopSizing = usesDesktopSizing

        #if canImport(UIKit)
        let typeTraits = UITraitCollection(
            preferredContentSizeCategory: dynamicTypeSize.plozzContentSizeCategory
        )
        func scaled(_ style: UIFont.TextStyle, _ base: CGFloat) -> CGFloat {
            UIFontMetrics(forTextStyle: style).scaledValue(for: base, compatibleWith: typeTraits)
        }
        func preferred(_ style: UIFont.TextStyle) -> CGFloat {
            UIFont.preferredFont(forTextStyle: style, compatibleWith: typeTraits).pointSize
        }
        #endif

        func step(_ base: CGFloat) -> CGFloat { (base * s).rounded() }        /// Like `step`, but only applies `damping` of the density deviation from
        func damped(_ base: CGFloat, _ damping: CGFloat) -> CGFloat {
            let effectiveScale = 1 + (densityScale - 1) * damping
            return (base * effectiveScale).rounded()
        }

        self.posterWidth = usesDesktopSizing
            ? DesktopMediaRailLayout.posterMaximum * densityScale : step(PlozzTheme.Metrics.posterWidth)
        self.posterHeight = usesDesktopSizing ? self.posterWidth * 1.5 : step(PlozzTheme.Metrics.posterHeight)
        self.landscapeWidth = usesDesktopSizing
            ? DesktopMediaRailLayout.landscapeMaximum * densityScale : step(PlozzTheme.Metrics.landscapeWidth)
        self.landscapeHeight = usesDesktopSizing ? self.landscapeWidth * 9 / 16 : step(PlozzTheme.Metrics.landscapeHeight)

        let chipTypeGrowth: CGFloat
        #if canImport(UIKit)
        chipTypeGrowth = scaled(.subheadline, 100) / 100
        #else
        chipTypeGrowth = 1
        #endif
        let cardTypeGrowth = min(1.6, max(1, 1 + (chipTypeGrowth - 1) * 0.75))
        #if os(tvOS)
        self.railTextWidthScale = geometryScale == 1 ? cardTypeGrowth : 1
        #else
        self.railTextWidthScale = 1
        #endif
        self.continueWatchingWidth = (
            (usesDesktopSizing ? self.landscapeWidth : self.landscapeWidth * ContinueWatchingCardShape.widthScale)
                * cardTypeGrowth
        ).rounded()
        self.continueWatchingTargetWidth = self.continueWatchingWidth
        self.cardInset = step(PlozzTheme.Metrics.cardInset)

        self.artistTileDiameter = step(PlozzTheme.Metrics.artistTileDiameter)
        self.castTileDiameter = usesDesktopSizing
            ? DesktopMediaRailLayout.castMaximum * densityScale : step(PlozzTheme.Metrics.castTileDiameter)
        self.circleFocusPadding = step(PlozzTheme.Metrics.circleFocusPadding)

        self.focusCaptionPush = step(PlozzTheme.Metrics.focusCaptionPush)
        self.borderlessCardSideMargin = step(PlozzTheme.Metrics.borderlessCardSideMargin)
        self.unwatchedFlagSize = max(
            step(PlozzTheme.Metrics.unwatchedFlagSize),
            PlozzTheme.Metrics.unwatchedFlagMinSize
        )
        self.watchedBadgeSize = max(
            step(PlozzTheme.Metrics.watchedBadgeSize),
            geometryScale < 1 ? 20 : PlozzTheme.Metrics.watchedBadgeMinSize
        )

        self.cardSpacing = usesDesktopSizing ? damped(26, 0.5) : step(PlozzTheme.Metrics.cardSpacing)
        self.gridSpacing = usesDesktopSizing ? damped(26, 0.5) : step(PlozzTheme.Metrics.gridSpacing)
        self.rowSpacing = damped(usesDesktopSizing ? 40 : PlozzTheme.Metrics.rowSpacing, PlozzTheme.Metrics.rowSpacingDamping)
        self.sectionTitleSpacing = damped(PlozzTheme.Metrics.sectionTitleSpacing, PlozzTheme.Metrics.headerScaleDamping)
        self.railTopPadding = step(PlozzTheme.Metrics.railTopPadding)
        self.railVerticalPadding = step(PlozzTheme.Metrics.railVerticalPadding)
        self.railShadowClearance = step(PlozzTheme.Metrics.railShadowLiftAllowance)
            + PlozzTheme.Metrics.railShadowFixedExtent

        self.posterGridColumns = density.posterGridColumns

        #if os(tvOS)
        let baseTitleFontSize = preferred(.subheadline)
        let baseSubtitleFontSize = scaled(.subheadline, PlozzTheme.Metrics.cardSubtitleFontSize)
        #elseif canImport(UIKit)
        let baseTitleFontSize = preferred(.subheadline)
        let baseSubtitleFontSize = preferred(.footnote)
        #else
        let baseTitleFontSize = PlozzTheme.Metrics.cardTitleFontSizeFallback
        let baseSubtitleFontSize = PlozzTheme.Metrics.cardSubtitleFontSize
        #endif
        self.cardTitleFontSize = (baseTitleFontSize * densityScale).rounded()
        self.cardSubtitleFontSize = (baseSubtitleFontSize * densityScale).rounded()
        #if os(iOS)
        self.posterTitleFontSize = (preferred(.footnote) * max(1, densityScale)).rounded()
        self.posterSubtitleFontSize = (preferred(.caption1) * max(1, densityScale)).rounded()
        #else
        self.posterTitleFontSize = self.cardTitleFontSize
        self.posterSubtitleFontSize = self.cardSubtitleFontSize
        #endif

        #if os(tvOS)
        let baseChipFont = scaled(.subheadline, PlozzTheme.Metrics.resumeChipFontSize)
        let baseChipInset = scaled(.subheadline, PlozzTheme.Metrics.resumeChipInset)
        let barScale = barTypeScale(scaled(.subheadline, 100) / 100)
        let baseChipBarWidth = PlozzTheme.Metrics.resumeChipBarWidth * barScale
        let baseChipBarHeight = PlozzTheme.Metrics.resumeChipBarHeight * barScale
        let baseChipAccessory = scaled(.subheadline, PlozzTheme.Metrics.resumeChipAccessorySize)
        #elseif canImport(UIKit)
        let baseChipFont = preferred(.subheadline)
        let baseChipInset: CGFloat = 12
        let barScale = barTypeScale(scaled(.subheadline, 100) / 100)
        let baseChipBarWidth = 38 * barScale
        let baseChipBarHeight = 6 * barScale
        let baseChipAccessory = preferred(.subheadline) + 6
        #else
        let baseChipFont = PlozzTheme.Metrics.resumeChipFontSize
        let baseChipInset = PlozzTheme.Metrics.resumeChipInset
        let baseChipBarWidth = PlozzTheme.Metrics.resumeChipBarWidth
        let baseChipBarHeight = PlozzTheme.Metrics.resumeChipBarHeight
        let baseChipAccessory = PlozzTheme.Metrics.resumeChipAccessorySize
        #endif
        self.resumeChipFontSize = (baseChipFont * densityScale).rounded()
        self.resumeChipInset = (baseChipInset * densityScale).rounded()
        #if os(tvOS)
        self.releaseCaptionInset = (scaled(.subheadline, 24) * densityScale).rounded()
        #else
        self.releaseCaptionInset = resumeChipInset
        #endif
        self.resumeChipBarWidth = (baseChipBarWidth * densityScale).rounded()
        self.resumeChipBarHeight = max((baseChipBarHeight * densityScale).rounded(), 3)
        self.resumeChipAccessorySize = (baseChipAccessory * densityScale).rounded()
        #if os(tvOS)
        let heroBarBase: CGFloat = 10
        #else
        let heroBarBase: CGFloat = 6
        #endif
        #if canImport(UIKit)
        let heroBarScale = barTypeScale(scaled(.subheadline, 100) / 100)
        #else
        let heroBarScale: CGFloat = 1
        #endif
        self.heroProgressBarHeight = max(
            (heroBarBase * heroBarScale * densityScale).rounded(),
            3
        )

        #if os(tvOS)
        let baseMenuGlyph = scaled(.headline, PlozzTheme.Metrics.artworkMenuGlyphSize)
        let baseMenuTarget = scaled(.headline, PlozzTheme.Metrics.artworkMenuTargetSize)
        #elseif canImport(UIKit)
        let baseMenuGlyph = preferred(.headline)
        let baseMenuTarget: CGFloat = 44
        #else
        let baseMenuGlyph = PlozzTheme.Metrics.artworkMenuGlyphSize
        let baseMenuTarget = PlozzTheme.Metrics.artworkMenuTargetSize
        #endif
        self.artworkMenuGlyphSize = (baseMenuGlyph * densityScale).rounded()
        self.artworkMenuTargetSize = max((baseMenuTarget * densityScale).rounded(), 44)
        self.artworkMenuInset = (PlozzTheme.Metrics.artworkMenuInset * densityScale).rounded()
        #if os(tvOS)
        let statusCueFont = scaled(.caption2, PlozzTheme.Metrics.cardStatusCueFontSize)
        let statusCueMinFont = scaled(.caption2, PlozzTheme.Metrics.cardStatusCueMinFontSize)
        let statusCueHorizontalPadding = scaled(.caption2, PlozzTheme.Metrics.cardStatusCueHorizontalPadding)
        let statusCueMinHorizontalPadding = scaled(.caption2, PlozzTheme.Metrics.cardStatusCueMinHorizontalPadding)
        let statusCueVerticalPadding = scaled(.caption2, PlozzTheme.Metrics.cardStatusCueVerticalPadding)
        let statusCueMinVerticalPadding = scaled(.caption2, PlozzTheme.Metrics.cardStatusCueMinVerticalPadding)
        #elseif canImport(UIKit)
        let statusCueFont = preferred(.caption2)
        let statusCueMinFont = PlozzTheme.Metrics.cardStatusCueTouchMinFontSize
        let statusCueHorizontalPadding = scaled(
            .caption2,
            PlozzTheme.Metrics.cardStatusCueTouchHorizontalPadding
        )
        let statusCueMinHorizontalPadding =
            PlozzTheme.Metrics.cardStatusCueTouchMinHorizontalPadding
        let statusCueVerticalPadding = scaled(
            .caption2,
            PlozzTheme.Metrics.cardStatusCueTouchVerticalPadding
        )
        let statusCueMinVerticalPadding =
            PlozzTheme.Metrics.cardStatusCueTouchMinVerticalPadding
        #else
        let statusCueFont = PlozzTheme.Metrics.cardStatusCueFontSize
        let statusCueMinFont = PlozzTheme.Metrics.cardStatusCueMinFontSize
        let statusCueHorizontalPadding = PlozzTheme.Metrics.cardStatusCueHorizontalPadding
        let statusCueMinHorizontalPadding =
            PlozzTheme.Metrics.cardStatusCueMinHorizontalPadding
        let statusCueVerticalPadding = PlozzTheme.Metrics.cardStatusCueVerticalPadding
        let statusCueMinVerticalPadding = PlozzTheme.Metrics.cardStatusCueMinVerticalPadding
        #endif
        self.cardStatusCueFontSize = max(
            (statusCueFont * densityScale).rounded(),
            statusCueMinFont
        )
        self.cardStatusCueHorizontalPadding = max(
            (statusCueHorizontalPadding * densityScale).rounded(),
            statusCueMinHorizontalPadding
        )
        self.cardStatusCueVerticalPadding = max(
            (statusCueVerticalPadding * densityScale).rounded(),
            statusCueMinVerticalPadding
        )
        let headerBase = damped(PlozzTheme.Metrics.sectionHeaderFontSize, PlozzTheme.Metrics.headerScaleDamping)
        #if os(tvOS)
        self.sectionHeaderFontSize = scaled(.headline, headerBase)
        #else
        self.sectionHeaderFontSize = headerBase
        #endif
    }

    public static let standard = PlozzMetrics(density: .standard)
}

// MARK: - Environment plumbing

private struct PlozzMetricsKey: EnvironmentKey {
    static let defaultValue = PlozzMetrics.standard
}

public extension EnvironmentValues {
    var plozzMetrics: PlozzMetrics {
        get { self[PlozzMetricsKey.self] }
        set { self[PlozzMetricsKey.self] = newValue }
    }
}

#endif

#if canImport(UIKit)
extension DynamicTypeSize {
    var plozzContentSizeCategory: UIContentSizeCategory {
        switch self {
        case .xSmall: return .extraSmall
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        case .xLarge: return .extraLarge
        case .xxLarge: return .extraExtraLarge
        case .xxxLarge: return .extraExtraExtraLarge
        case .accessibility1: return .accessibilityMedium
        case .accessibility2: return .accessibilityLarge
        case .accessibility3: return .accessibilityExtraLarge
        case .accessibility4: return .accessibilityExtraExtraLarge
        case .accessibility5: return .accessibilityExtraExtraExtraLarge
        @unknown default: return .large
        }
    }
}
private func barTypeScale(_ typeGrowth: CGFloat) -> CGFloat {
    min(1.7, 1 + (max(1, typeGrowth) - 1) * 0.5)
}
#endif
