#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public enum PlozzTheme {
    public enum Density {
        public static let scale: CGFloat = 1.0
    }

    public enum Spacing {
        private static func step(_ points: CGFloat) -> CGFloat {
            (points * Density.scale).rounded()
        }

        public static let xxSmall = step(4)
        public static let xSmall = step(8)
        public static let small = step(12)
        public static let medium = step(16)
        public static let large = step(24)
        public static let xLarge = step(32)
        public static let xxLarge = step(40)
        public static let xxxLarge = step(48)
    }

    public enum Metrics {
        // MARK: Card sizes (fixed artwork dimensions — not density-scaled)

        public static let posterWidth = MediaWatchIndicatorStyle.posterWidth
        public static let posterHeight: CGFloat = 420
        public static let portraitRowVisibleCards: CGFloat = 6.25
        public static let landscapeWidth: CGFloat = 480
        public static let landscapeHeight: CGFloat = 270

        // MARK: Continue Watching (logo & artwork) card shape

        public static let continueWatchingReflectionShare = ContinueWatchingCardShape.reflectionShare
        public static let continueWatchingPortraitReflectionShare = ContinueWatchingCardShape.portraitReflectionShare
        public static let continueWatchingArtworkSideCrop = ContinueWatchingCardShape.artworkSideCrop
    
        // MARK: Circular tile sizes (round avatars: artists, cast)

        public static let artistTileDiameter: CGFloat = 230
        public static let castTileDiameter: CGFloat = 150
        public static let circleFocusPadding: CGFloat = 8

        // MARK: Spacing (derived from the `Spacing` scale)

        public static let mediaSpacing = Spacing.large
        public static let cardSpacing = mediaSpacing
        public static let gridSpacing = mediaSpacing
        public static let rowSpacing: CGFloat = 28
        public static let sectionTitleSpacing = Spacing.medium
        public static let screenPadding: CGFloat = 0
        public static let settingsContentMaxWidth: CGFloat = 1200
        public static let screenVerticalPadding = Spacing.xLarge
        public static let railTopPadding = Spacing.medium
        public static let railVerticalPadding = Spacing.xxLarge
        /// Disabling rail clipping makes tvOS scroll edge cards flush to the screen, so
        /// reserve shadow clearance inside the clip.
        public static let railShadowLiftAllowance: CGFloat = 28
        public static let railShadowFixedExtent: CGFloat = 32

        // MARK: Corner radii

        public static let cornerRadius: CGFloat = 12

        public static let posterArtCornerRadius: CGFloat = 16
        public static let mediumMediaCornerRadius: CGFloat = 18
        public static let touchMediaCornerRadius = CardGeometry.touchMediaCornerRadius
        public static let cardInset: CGFloat = 12
        public static let mediumCardCornerRadius: CGFloat = 28
        public static let playerPanelCornerRadius: CGFloat = mediumMediaCornerRadius + 24

        public enum Radius {
            public static let panel: CGFloat = 28
            public static let card: CGFloat = 22
            public static let content: CGFloat = 16
            public static let control: CGFloat = 16
            public static let inset: CGFloat = 12
        }
        public static let captionCornerClearanceFactor: CGFloat = 0.8
        public static let touchCaptionHorizontalInset: CGFloat = 4
        public static let cardCaptionSpacing: CGFloat = 8
        public static let captionTopClearanceFactor: CGFloat = 0.5
        public static let cardSubtitleFontSize: CGFloat = 20
        public static let cardStatusCueFontSize: CGFloat = 18
        public static let cardStatusCueMinFontSize: CGFloat = 16
        public static let cardStatusCueHorizontalPadding: CGFloat = 10
        public static let cardStatusCueMinHorizontalPadding: CGFloat = 8
        public static let cardStatusCueVerticalPadding: CGFloat = 6
        public static let cardStatusCueMinVerticalPadding: CGFloat = 5
        public static let cardStatusCueTouchMinFontSize: CGFloat = 10
        public static let cardStatusCueTouchHorizontalPadding: CGFloat = 7
        public static let cardStatusCueTouchMinHorizontalPadding: CGFloat = 6
        public static let cardStatusCueTouchVerticalPadding: CGFloat = 4
        public static let cardStatusCueTouchMinVerticalPadding: CGFloat = 3
        public static let resumeChipFontSize: CGFloat = 24
        public static let resumeChipInset: CGFloat = 18
        public static let resumeChipBarWidth: CGFloat = 56
        public static let resumeChipBarHeight: CGFloat = 8
        public static let resumeChipAccessorySize: CGFloat = 30
        public static let artworkMenuGlyphSize: CGFloat = 26
        public static let artworkMenuTargetSize: CGFloat = 52
        public static let artworkMenuInset: CGFloat = 10
        public static let cardTitleFontSizeFallback: CGFloat = 29
        public static let sectionHeaderFontSize: CGFloat = 32
        public static let headerScaleDamping: CGFloat = 0.5
        public static let rowSpacingDamping: CGFloat = 0.35

        // MARK: Focus

        public static let mediumFocusedCardScale: CGFloat = 1.07
        public static let readOnlyFocusedCardScale: CGFloat = 1.02
        public static let informationFocusMaximumOutset: CGFloat = 6
        public static let focusedCardScale: CGFloat = 1.08

        // MARK: Focus — "Highlight" style (outline off)

        public static func highlightFocusScale(
            outlineScale: CGFloat,
            contentSize: CGSize,
            outlineReach: CGFloat
        ) -> CGFloat {
            guard outlineScale > 1 else { return outlineScale }
            // Zero reach means the frame fits inside the card, not that measurement is
            // pending. Applying fallback growth would enlarge framed cards.
            guard outlineReach > 0 else { return outlineScale }
            guard contentSize.width > 0, contentSize.height > 0 else {
                return outlineScale * highlightFocusFallbackRatio
            }
            let ratio = max(
                (contentSize.width + outlineReach * 2) / contentSize.width,
                (contentSize.height + outlineReach * 2) / contentSize.height
            )
            return outlineScale * min(max(ratio, 1), highlightFocusMaxRatio)
        }

        public static let highlightFocusFallbackRatio: CGFloat = 1.11
        public static let highlightFocusMaxRatio: CGFloat = 1.22

        public static let highlightSheenDuration: TimeInterval = 0.85

        public static func cardFocusAnimation(
            isFocused: Bool,
            focusStyle: CardFocusStyle,
            reduceMotion: Bool
        ) -> Animation {
            guard focusStyle == .highlight, !reduceMotion else {
                return .easeOut(duration: 0.18)
            }
            return isFocused
                ? .spring(response: 0.30, dampingFraction: 0.66)
                : .spring(response: 0.52, dampingFraction: 0.82)
        }

        public static let highlightSettleDuration: TimeInterval = 0.52

        public static let highlightCaptionPushRatio: CGFloat = 1.85

        public static let highlightLeanDegrees: Double = 5

        public static let highlightLeanPerspective: CGFloat = 0.55

        // MARK: Card captions

        public static let marqueeFadeRatio: CGFloat = 2.2

        public static let marqueePointsPerSecond: Double = 32
        public static let marqueeReturnPointsPerSecond: Double = 46
        public static let marqueeStartDelay: Double = 1.0
        public static let marqueeEndHold: Double = 1.4
        public static let marqueeRestHold: Double = 1.2

        // MARK: Focus caption movement

        public static let focusCaptionPush: CGFloat = 16
        public static let nativeFocusCaptionMinimumPush: CGFloat = 24

        // MARK: Borderless ("Posters") card style

        public static let borderlessCardSideMargin: CGFloat = 10

        public static let unwatchedFlagSize = MediaWatchIndicatorStyle.flagSize
        public static let unwatchedFlagMinSize: CGFloat = 42

        public static let watchedBadgeSize = MediaWatchIndicatorStyle.badgeSize
        public static let nativePosterArtworkCornerRadius: CGFloat = 21
        public static let watchedBadgeMinSize: CGFloat = 36

        // MARK: Detail

        public static let heroLeadingPadding: CGFloat = screenPadding
    }

    public enum Grid {
        public static let columnCount = 7

        public static var posterColumns: [GridItem] {
            Array(
                repeating: GridItem(.flexible(), spacing: Metrics.gridSpacing, alignment: .top),
                count: columnCount
            )
        }
    }
}

#endif
