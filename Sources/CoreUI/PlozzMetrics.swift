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

/// The live, density-scaled spacing + sizing tokens, resolved from the active
/// profile's `UIDensity` and injected into the SwiftUI environment at the app
/// root (see `RootView`).
///
/// This is the runtime counterpart to `PlozzTheme.Metrics`: where `PlozzTheme`
/// holds the *standard-density* constants (and the tokens that never scale —
/// corner radii, focus scales, screen edge padding), `PlozzMetrics` holds the
/// subset that a density change must move: card artwork sizes, the poster wall's
/// column count, and the gaps between media. Media views read these via
/// `@Environment(\.plozzMetrics)` so changing the density setting (or switching
/// to a profile with a different density) restyles the whole media UI live, with
/// no view rebuild — exactly like the theme palette.
///
/// Anything that should *not* change with density (a card's corner radius, the
/// screen's edge inset) keeps reading the static `PlozzTheme.Metrics` constants.
public struct PlozzMetrics: Equatable, Sendable {
    /// The density this snapshot was resolved from.
    public let density: UIDensity
    /// The multiplier applied to every size/gap below (1.0 == standard).
    public let scale: CGFloat
    public let usesDesktopSizing: Bool
    private let geometryScale: CGFloat
    /// Applies to the preferred artwork width *before* fitting whole TV cards, never to the fitted slot or gutters.
    let railTextWidthScale: CGFloat
    /// Touch Home and its editor keep the compact exceptions on phones and narrow windows.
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

    // Each TV rail measures its own viewport after sidebar and safe-area insets.
    func homePosterPeek(in viewport: CGFloat, leadingInset: CGFloat) -> CGFloat? {
        guard let style = homePosterStyle, viewport > leadingInset else { return nil }
        let slot = portraitRowSlotWidth(
            viewportWidth: viewport, leadingInset: leadingInset, cardStyle: style, showsCaption: homePosterShowsCaption
        )
        let margin = style == .framed ? cardInset : borderlessCardSideMargin
        return max(0, slot - 2 * margin) * MediaRailLayout.peekFraction
    }

    /// Resolve the vertical budget once at the page, not in each scrolling card.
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
    /// Artwork width for a Continue Watching card.
    ///
    /// Narrower than an ordinary landscape card because it is taller (see
    /// ``ContinueWatchingCardShape/widthScale``). Its preferred width already
    /// includes growth for the playback label; do not apply it again when fitting a row.
    ///
    /// It has to. This card carries its text *inside* the artwork ("S1, E12 ·
    /// 17m", on one line, beside a play glyph and a progress bar) rather than in
    /// a caption underneath that can wrap or grow. The text tracks the reader's
    /// chosen size while a density-scaled card does not, so at a large text size
    /// the label simply ran out of card and truncated to "S1, E1 · 4…" — the
    /// episode you are being told about, cut off. A card whose contents are fixed
    /// to the text they hold has to be sized by that text.
    public private(set) var continueWatchingWidth: CGFloat
    private let continueWatchingTargetWidth: CGFloat
    /// Inset between a media card's glass surface and its artwork — shared by
    /// poster *and* landscape cards so the glass border is a uniform thickness.
    public let cardInset: CGFloat

    // MARK: Circular tile sizes (scaled)

    /// Diameter of an artist's circular focus tile (density-scaled).
    public let artistTileDiameter: CGFloat
    /// Diameter of a cast member's circular focus tile (density-scaled).
    public private(set) var castTileDiameter: CGFloat
    /// Clearance between a circular avatar and its focus glass halo (scaled).
    public let circleFocusPadding: CGFloat

    // MARK: Focus caption movement (scaled)

    /// Distance a focused tile's caption drops on focus (scaled). Shared by the
    /// circular artist/cast tiles and the borderless cards.
    ///
    /// Use ``focusCaptionPush(for:)`` at any call site that knows the focus
    /// style — how far a card grows depends on it, and so does how far its
    /// caption has to move to stay clear.
    public let focusCaptionPush: CGFloat

    // MARK: Borderless ("Posters") card style (scaled)

    /// Horizontal breathing room reserved on each side of a borderless card inside
    /// its slot, so cards separate and the focus outline has room (scaled).
    public let borderlessCardSideMargin: CGFloat

    /// Full-width card progress matches the Detailed resume bar, including density and Dynamic Type.
    public var progressBarHeight: CGFloat { resumeChipBarHeight }

    /// Leg length of the "unwatched" corner flag, density-scaled and floored at
    /// `PlozzTheme.Metrics.unwatchedFlagMinSize` so it grows with the display-size
    /// setting yet never shrinks below a clearly-visible minimum on tiny cards.
    public private(set) var unwatchedFlagSize: CGFloat

    /// Density-scaled watched check: a 20pt minimum on touch, 36pt on TV.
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

    /// A purely proportional mark disappears into a small poster's rounded corner.
    /// Keep the whole flag or badge legible without using the full-card minimum.
    public func fittingPosterIndicators(toWidth width: CGFloat) -> Self {
        var result = self
        result.fittedPosterIndicatorWidth = width
        let fraction = width / PlozzTheme.Metrics.posterWidth
        result.unwatchedFlagSize = min(unwatchedFlagSize, max(24 * scale, PlozzTheme.Metrics.unwatchedFlagSize * fraction))
        result.watchedBadgeSize = min(watchedBadgeSize, max(18 * scale, PlozzTheme.Metrics.watchedBadgeSize * fraction))
        return result
    }
    public var folderNavigationBadgeSize: CGFloat {
        max((PlozzTheme.Metrics.watchedBadgeSize * scale * geometryScale).rounded(),
            PlozzTheme.Metrics.watchedBadgeMinSize)
    }

    // MARK: Media spacing (scaled)

    /// Gap between adjacent media cards in a rail and gutter in a poster grid —
    /// one value so a rail and a grid never disagree.
    public let cardSpacing: CGFloat
    public let gridSpacing: CGFloat
    /// Vertical gap between stacked rows / sections on a screen.
    public let rowSpacing: CGFloat
    /// Gap between a section's title and the row/grid beneath it.
    public let sectionTitleSpacing: CGFloat
    /// Headroom above a rail so a focused card's upward lift isn't clipped.
    public let railTopPadding: CGFloat
    /// Room below a rail for a focused card's lift + drop shadow.
    public let railVerticalPadding: CGFloat
    /// Vertical room reserved *inside* a clipping rail for a focused card's lift +
    /// drop shadow (see `PlozzTheme.Metrics.railShadowClearance`). The rail pads
    /// its content by this on top and bottom, then negates it in layout via
    /// `railTopClearanceOffset` / `railBottomClearanceOffset` so the row keeps its
    /// real height and the clip simply grows to clear the shadow.
    public let railShadowClearance: CGFloat
    /// Negative top padding applied to a rail's scroll view to cancel the extra
    /// `railShadowClearance` headroom, restoring the intended `railTopPadding`.
    public var railTopClearanceOffset: CGFloat { railClearanceOffset(for: railTopPadding) }
    /// Negative bottom padding applied to a rail's scroll view to cancel the extra
    /// `railShadowClearance` room, restoring the intended `railVerticalPadding`.
    public var railBottomClearanceOffset: CGFloat { railClearanceOffset(for: railVerticalPadding) }
    /// Negative outer padding that cancels `railShadowClearance` down to an
    /// arbitrary `desired` rail inset, for rails whose top/bottom insets aren't the
    /// standard `railTopPadding`/`railVerticalPadding` (e.g. cast or music rails).
    /// Pairs with a `.padding(.vertical, railShadowClearance)` *inside* the clip:
    /// the net inset is exactly `desired`, so the row keeps its design height while
    /// the clip still grows enough to clear the focused card's shadow.
    public func railClearanceOffset(for desired: CGFloat) -> CGFloat { desired - railShadowClearance }

    // MARK: Poster grid

    /// Column count for the shared dense poster wall (library + search).
    public let posterGridColumns: Int

    // MARK: Caption fonts (scaled)

    /// Point size for a media card's title line, scaled with density so the text
    /// grows/shrinks with the card instead of staying fixed. At standard density
    /// this matches the platform `.subheadline` size, so standard looks unchanged.
    public let cardTitleFontSize: CGFloat
    /// Point size for a media card's subtitle/metadata line, scaled with density.
    public let cardSubtitleFontSize: CGFloat
    /// Poster captions use a smaller touch text style without shrinking landscape or TV captions.
    public let posterTitleFontSize: CGFloat
    public let posterSubtitleFontSize: CGFloat
    /// Artwork status-cue typography and insets. These scale with card density but
    /// retain explicit floors so compact poster walls never make the cue illegible.
    public let cardStatusCueFontSize: CGFloat
    public let cardStatusCueHorizontalPadding: CGFloat
    public let cardStatusCueVerticalPadding: CGFloat
    /// Resume-chip metrics — the play glyph + progress bar + "… left" line drawn
    /// on landscape artwork (Continue Watching cards and episode cards on every
    /// platform). Sized per-platform: tvOS uses its tuned 10-foot constants, iOS
    /// derives from real text styles so it tracks Dynamic Type natively.
    public let resumeChipFontSize: CGFloat
    public let resumeChipInset: CGFloat
    let releaseCaptionInset: CGFloat
    public let resumeChipBarWidth: CGFloat
    public let resumeChipBarHeight: CGFloat
    /// Edge length of the trailing accessory (download state) on a resume chip.
    public let resumeChipAccessorySize: CGFloat
    /// Height of the resume progress bar inside a hero Play button.
    ///
    /// Bigger than the card chip's bar — a hero button is a much larger target
    /// carrying much larger type — and, like it, grown on a damped curve as the
    /// reader's text size goes up. Without that it stayed a hairline under a
    /// button whose label had doubled.
    public let heroProgressBarHeight: CGFloat
    /// Artwork "…" menu: glyph size, tap-target edge, and inset from the artwork
    /// edge. Sized as a CONTROL (finger/remote), not to match nearby text — which
    /// is why it doesn't ride `resumeChipAccessorySize`.
    public let artworkMenuGlyphSize: CGFloat
    public let artworkMenuTargetSize: CGFloat
    public let artworkMenuInset: CGFloat
    /// Point size for a section/row header, scaled with density but *dampened*
    /// (see `PlozzTheme.Metrics.headerScaleDamping`) so headers stay anchored.
    public let sectionHeaderFontSize: CGFloat

    /// The general poster wall's columns, carrying the scaled gutter.
    public var posterColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: gridSpacing, alignment: .top),
            count: posterGridColumns
        )
    }

    /// Library grids use a roomier default without changing the other density presets.
    public var libraryPosterColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: gridSpacing, alignment: .top),
            count: density == .standard ? 6 : posterGridColumns
        )
    }

    /// The layout width reserved for one landscape card in a rail — its full
    /// glass-surface width (artwork + both insets) so `cardSpacing` lands as a
    /// true visible gap between cards rather than overlapping the glass.
    public var landscapeCardSlotWidth: CGFloat {
        landscapeWidth + cardInset * 2
    }

    /// How far a focused tile's caption drops, for the focus style in use.
    ///
    /// The push is only ever there to keep a growing card off its own title, so
    /// it has to follow how far the card actually grows: the highlight style
    /// grows about twice as far past its resting size as the outlined one, and a
    /// caption that stays put gets sat on. The reserved gap slot and the caption's
    /// own offset must both come from here, or the card's footprint changes with
    /// focus and the whole row shifts.
    public func focusCaptionPush(for focusStyle: CardFocusStyle) -> CGFloat {
        guard geometryScale == 1 else { return 0 }
        guard focusStyle == .highlight else { return focusCaptionPush }
        return (focusCaptionPush * PlozzTheme.Metrics.highlightCaptionPushRatio).rounded()
    }

    /// Artwork dimensions shared by real cards and their Settings illustrations.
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

    /// Exact rail footprint for a shared media card. Home uses this instead of a
    /// separate iOS width table so the slot can never be wider than the rendered
    /// surface and create invisible inter-card spacing.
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

    /// The leading padding for a row's cards that lines the first card's visible
    /// edge up with a title inset by `titleInset`. A borderless card's artwork
    /// sits `borderlessCardSideMargin` inside its slot, so its slot starts that
    /// much before the title; a framed card's surface fills its slot.
    public func cardRowLeadingPadding(_ titleInset: CGFloat, cardStyle: CardStyle) -> CGFloat {
        switch cardStyle {
        case .framed: titleInset
        case .borderless: titleInset - borderlessCardSideMargin
        }
    }

    /// Fits the visible surface, including the partial final poster, rather than
    /// counting invisible side margins as artwork. The viewport already excludes
    /// navigation safe-area insets. Browse grids keep their own sizing.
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
        // Rounding up at larger sizes can make Huge artwork smaller than Large:
        // the same number of cards would have to share the row with wider gaps.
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

    /// These metrics with portrait posters scaled by `factor`, for a surface
    /// that wants more of them on screen.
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
            // Default shows one full picture and half the next, excluding the gap.
            // Keep the compact densities at their existing readable widths.
            let target = scale < 1
                ? continueWatchingTargetWidth / scale * ((1 + scale) / 2)
                : span / 1.5 * sizeScale
            artworkWidth = max(1, min(span, target))
        } else {
            // Keep the same whole columns even when Home aligns the reveal to a poster.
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

    /// Touch artwork keeps the same rounding across responsive card sizes.
    public var posterArtworkCornerRadius: CGFloat {
        geometryScale < 1 ? PlozzTheme.Metrics.touchMediaCornerRadius : PlozzTheme.Metrics.posterArtCornerRadius
    }

    public var landscapeArtworkCornerRadius: CGFloat {
        geometryScale < 1 ? PlozzTheme.Metrics.touchMediaCornerRadius : PlozzTheme.Metrics.mediumMediaCornerRadius
    }

    /// Keep the glass frame concentric with the artwork at every card size.
    public var posterCardCornerRadius: CGFloat {
        posterArtworkCornerRadius + cardInset
    }

    /// Outer (glass) corner radius for a landscape / music media card, derived
    /// from its inner media radius + `cardInset` for the same concentric border.
    public var landscapeCardCornerRadius: CGFloat {
        landscapeArtworkCornerRadius + cardInset
    }

    /// Touch posters have no glass inset; TV retains its existing outer rounding.
    public var borderlessPosterCornerRadius: CGFloat {
        geometryScale < 1 ? posterArtworkCornerRadius : posterCardCornerRadius
    }

    public var borderlessLandscapeCornerRadius: CGFloat {
        geometryScale < 1 ? landscapeArtworkCornerRadius : landscapeCardCornerRadius
    }

    // MARK: Caption corner-clearance (derived)

    /// Bottom corner clearance beyond `cardInset`; also the horizontal
    /// clearance on TV. Touch captions use a separate, smaller horizontal inset.
    public var posterCaptionInset: CGFloat {
        max(posterCardCornerRadius * PlozzTheme.Metrics.captionCornerClearanceFactor - cardInset, 0)
    }

    /// Landscape / music card counterpart of `posterCaptionInset`.
    public var landscapeCaptionInset: CGFloat {
        max(landscapeCardCornerRadius * PlozzTheme.Metrics.captionCornerClearanceFactor - cardInset, 0)
    }

    /// Horizontal clearance from the artwork edge, independent of bottom rounding.
    public var posterCaptionHorizontalInset: CGFloat {
        geometryScale < 1 ? PlozzTheme.Metrics.touchCaptionHorizontalInset : posterCaptionInset
    }

    public var landscapeCaptionHorizontalInset: CGFloat {
        geometryScale < 1 ? PlozzTheme.Metrics.touchCaptionHorizontalInset : landscapeCaptionInset
    }

    /// Resting artwork-to-caption gap; focus travel is reserved separately on TV.
    public var posterCaptionTopSpacing: CGFloat {
        geometryScale < 1 ? 4 : PlozzTheme.Metrics.cardCaptionSpacing
    }

    /// Landscape / music card counterpart of `posterCaptionTopSpacing`.
    public var landscapeCaptionTopSpacing: CGFloat {
        geometryScale < 1 ? 4 : PlozzTheme.Metrics.cardCaptionSpacing
    }

    /// Shared resting clearance for native media and library captions. Native
    /// focus margins are drawing overflow, not space in the artwork layout slot.
    public var nativePosterCaptionSpacing: CGFloat { landscapeCaptionTopSpacing }

    /// Native poster artwork overflow needs clearance above the focused caption.
    public var nativePosterCaptionFocusTravel: CGFloat {
        max(focusCaptionPush, PlozzTheme.Metrics.nativeFocusCaptionMinimumPush)
    }

    /// - Parameter dynamicTypeSize: the reader's current text size. Pass the
    ///   view's `\.dynamicTypeSize` so the metrics REBUILD when it changes —
    ///   typography here is sampled once at construction, so without that
    ///   dependency the whole table stays frozen at whatever the size was on
    ///   launch and a text-size change only takes effect on relaunch.
    public init(density: UIDensity, dynamicTypeSize: DynamicTypeSize = .large) {
        self.init(density: density, geometryScale: 1, dynamicTypeSize: dynamicTypeSize)
    }

    /// Touch-sized geometry for the shared card system. Typography still follows
    /// the platform's native Dynamic Type metrics; only physical card geometry,
    /// insets, overlays, and spacing are reduced from the 10-foot tvOS scale.
    public static func touch(
        density: UIDensity,
        dynamicTypeSize: DynamicTypeSize = .large
    ) -> PlozzMetrics {
        PlozzMetrics(density: density, geometryScale: 0.5, dynamicTypeSize: dynamicTypeSize)
    }

    /// Desktop artwork width limits; controls and typography keep the touch
    /// system's native sizing rather than growing with the pictures.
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
        // Resolve typography against the size we were HANDED rather than whatever
        // the process-wide trait collection happens to hold. Two reasons: the
        // caller's `\.dynamicTypeSize` is the value SwiftUI actually invalidates
        // on, and sampling a global would silently disagree with it in previews,
        // on a secondary scene, or mid-transition.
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
        /// 1.0 — so `damping: 1` behaves exactly like `step`, `damping: 0` stays
        /// fixed at the base, and values between let an element nod to density
        /// without scaling 1:1 with the cards.
        func damped(_ base: CGFloat, _ damping: CGFloat) -> CGFloat {
            let effectiveScale = 1 + (densityScale - 1) * damping
            return (base * effectiveScale).rounded()
        }

        // Desktop artwork has its own targets; other surfaces retain theme geometry.
        self.posterWidth = usesDesktopSizing
            ? DesktopMediaRailLayout.posterMaximum * densityScale : step(PlozzTheme.Metrics.posterWidth)
        self.posterHeight = usesDesktopSizing ? self.posterWidth * 1.5 : step(PlozzTheme.Metrics.posterHeight)
        self.landscapeWidth = usesDesktopSizing
            ? DesktopMediaRailLayout.landscapeMaximum * densityScale : step(PlozzTheme.Metrics.landscapeWidth)
        self.landscapeHeight = usesDesktopSizing ? self.landscapeWidth * 9 / 16 : step(PlozzTheme.Metrics.landscapeHeight)

        // How much bigger the reader has asked the chip's text style to be. 1 at
        // the default size on every platform, so nothing below changes until
        // someone actually turns text up.
        let chipTypeGrowth: CGFloat
        #if canImport(UIKit)
        chipTypeGrowth = scaled(.subheadline, 100) / 100
        #else
        chipTypeGrowth = 1
        #endif
        // Damped and capped rather than followed 1:1. The chip is not all text —
        // its inset, play glyph and progress bar are fixed — so matching the type
        // growth exactly would over-widen the card, and at the accessibility sizes
        // it would run past the width of a phone. Past the cap the text scales
        // itself down instead (see `ResumeChipOverlay`), which keeps the label
        // whole; growing the card is what stops that being necessary for the
        // ordinary large sizes people actually use.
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
        // Inter-row dead space is dampened so it doesn't grow 1:1 with the cards
        // — that's what keeps the next row peeking into view at high densities.
        self.rowSpacing = damped(usesDesktopSizing ? 40 : PlozzTheme.Metrics.rowSpacing, PlozzTheme.Metrics.rowSpacingDamping)
        // The header-to-row gap follows the (dampened) header type so each header
        // keeps hugging its own row at every density.
        self.sectionTitleSpacing = damped(PlozzTheme.Metrics.sectionTitleSpacing, PlozzTheme.Metrics.headerScaleDamping)
        self.railTopPadding = step(PlozzTheme.Metrics.railTopPadding)
        self.railVerticalPadding = step(PlozzTheme.Metrics.railVerticalPadding)
        // The lift portion scales with the card; the shadow's own reach is a fixed
        // pixel size (radius 20 + y 10) that must NOT shrink at low density or it
        // would clip, so it's added unscaled.
        self.railShadowClearance = step(PlozzTheme.Metrics.railShadowLiftAllowance)
            + PlozzTheme.Metrics.railShadowFixedExtent

        self.posterGridColumns = density.posterGridColumns

        // Caption fonts scale with density AND with the reader's text size.
        //
        // The title's base is the live platform `.subheadline` size, so it has
        // always tracked Dynamic Type. The subtitle multiplied a hard-coded
        // constant instead, so a card's metadata line ("2022 · 45m left") stayed
        // the same size no matter how large the reader set their text — the title
        // above it grew and the line under it didn't.
        //
        // `UIFontMetrics.scaledValue(for:)` fixes that without changing how
        // anything looks today: at the default content size it returns the base
        // unchanged, so standard density on both platforms is byte-identical, and
        // it grows on the `.subheadline` curve from there — the same curve the
        // title already follows.
        #if os(tvOS)
        let baseTitleFontSize = preferred(.subheadline)
        // tvOS keeps its own tuned constant (20 against a 29pt title), scaled on
        // the same curve as the title so it tracks the reader's text size.
        let baseSubtitleFontSize = scaled(.subheadline, PlozzTheme.Metrics.cardSubtitleFontSize)
        #elseif canImport(UIKit)
        let baseTitleFontSize = preferred(.subheadline)
        // iOS/iPadOS: one step BELOW the title. `cardSubtitleFontSize` is a tvOS
        // value (20 reads as secondary against a 29pt title) and applying it here
        // made the metadata line 20pt against a 15pt title — the caption was
        // literally larger than the title it described. `.footnote` sits directly
        // under `.subheadline`, restoring the hierarchy, and being a real text
        // style it tracks Dynamic Type natively.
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

        // Resume chip. iOS/iPadOS derives from `.subheadline` so the chip sits with
        // the card's own typography, rather than inheriting tvOS point sizes (which
        // read as enormous on a handset — the same trap the card caption fell into).
        //
        // tvOS keeps its tuned 10-foot constants as the BASE and scales them on the
        // `.subheadline` curve, the same way the tvOS card subtitle already does.
        // `UIFontMetrics` is fully available on tvOS (`tvos(11.0)`), and at the
        // default content size `scaledValue(for:)` returns the base unchanged.
        //
        // The bar is the exception on BOTH platforms: its tuned size is kept at
        // the default text size and only ever scaled UP from there — see
        // `barTypeScale`.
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
        // 38 × 6 at the default text size, exactly as they were tuned.
        let baseChipBarWidth = 38 * barScale
        let baseChipBarHeight = 6 * barScale
        // Matches the chip's cap height closely enough to sit on the same baseline.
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
        // Match the touch footer's 12 pt at TV scale, with room for the native focus lift.
        self.releaseCaptionInset = (scaled(.subheadline, 24) * densityScale).rounded()
        #else
        self.releaseCaptionInset = resumeChipInset
        #endif
        self.resumeChipBarWidth = (baseChipBarWidth * densityScale).rounded()
        // Floored: a sub-pixel bar disappears entirely at micro density.
        self.resumeChipBarHeight = max((baseChipBarHeight * densityScale).rounded(), 3)
        self.resumeChipAccessorySize = (baseChipAccessory * densityScale).rounded()
        // Hero Play button bar. Same rule: the tuned height at the default text
        // size, scaled up only as the reader's text grows.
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

        // Same treatment for the artwork "…" affordance: tuned tvOS constants as the
        // base, scaled on the `.headline` curve the iOS branch below already uses.
        #if os(tvOS)
        let baseMenuGlyph = scaled(.headline, PlozzTheme.Metrics.artworkMenuGlyphSize)
        let baseMenuTarget = scaled(.headline, PlozzTheme.Metrics.artworkMenuTargetSize)
        #elseif canImport(UIKit)
        // Match the episode rows' existing, proven affordance: a bold `.headline`
        // glyph in a 44pt target.
        let baseMenuGlyph = preferred(.headline)
        let baseMenuTarget: CGFloat = 44
        #else
        let baseMenuGlyph = PlozzTheme.Metrics.artworkMenuGlyphSize
        let baseMenuTarget = PlozzTheme.Metrics.artworkMenuTargetSize
        #endif
        self.artworkMenuGlyphSize = (baseMenuGlyph * densityScale).rounded()
        // Floored at 44: density must never shrink a control below the comfortable
        // touch minimum.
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
        // Section headers scale with density but dampened, so they anchor the page
        // hierarchy instead of ballooning/shrinking 1:1 with the cards.
        let headerBase = damped(PlozzTheme.Metrics.sectionHeaderFontSize, PlozzTheme.Metrics.headerScaleDamping)
        #if os(tvOS)
        self.sectionHeaderFontSize = scaled(.headline, headerBase)
        #else
        self.sectionHeaderFontSize = headerBase
        #endif
    }

    /// The standard-density snapshot, used as the environment default so any view
    /// that hasn't yet been wired to a profile still renders at standard density.
    public static let standard = PlozzMetrics(density: .standard)
}

// MARK: - Environment plumbing

private struct PlozzMetricsKey: EnvironmentKey {
    static let defaultValue = PlozzMetrics.standard
}

public extension EnvironmentValues {
    /// The live, density-scaled media metrics for the active profile, injected at
    /// the app root. Media views read this so a density change restyles them live.
    var plozzMetrics: PlozzMetrics {
        get { self[PlozzMetricsKey.self] }
        set { self[PlozzMetricsKey.self] = newValue }
    }
}

#endif

#if canImport(UIKit)
extension DynamicTypeSize {
    /// The UIKit content-size category matching this SwiftUI size.
    ///
    /// `PlozzMetrics` resolves typography through `UIFontMetrics`, which is a
    /// UIKit API, while the value SwiftUI invalidates views on is
    /// `\.dynamicTypeSize`. Mapping across explicitly keeps the two in agreement
    /// instead of letting the metrics read a process-wide category that SwiftUI
    /// never told them about.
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
/// How much a progress bar grows for a given growth in the reader's text size.
///
/// Returns **exactly 1 at the default text size**, which is the important part:
/// the tuned bar sizes are right as they are, and were never the complaint. The
/// bar only looked short when the text around it had grown and it had not, so
/// this only ever scales *up* from a size that is already correct.
///
/// Damped and capped rather than tracking the type curve: a bar that matched it
/// 1:1 became a slab and the loudest thing on the card. It is applied to both
/// dimensions, since a bar that grew only in height would go from short to
/// stubby.
///
/// Width growth is safe here only because the bar is flexible where it shares a
/// line with a label (see `ResumeProgressCapsule.flexesToFitRow`): this is a
/// ceiling it may reach, not a width it insists on, so a long label still takes
/// what it needs first.
private func barTypeScale(_ typeGrowth: CGFloat) -> CGFloat {
    min(1.7, 1 + (max(1, typeGrowth) - 1) * 0.5)
}
#endif
