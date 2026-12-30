#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import SharedRendering

/// A horizontal row of external rating badges (IMDb, Rotten Tomatoes, …) for
/// the item detail screen, sized to sit inline beside the year/runtime facts.
/// Renders nothing when there are no ratings.
public struct RatingsBadgeRow: View {
    private let ratings: [ExternalRating]
    private let familyGuidanceAge: Double?
    @Environment(\.metadataTextScale) private var textScale
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    public init(ratings: [ExternalRating], familyGuidanceAge: Double? = nil) {
        self.ratings = ratings
        self.familyGuidanceAge = familyGuidanceAge
    }

    public var body: some View {
        if !ratings.isEmpty || familyGuidanceAge != nil {
            WrappingHStackLayout(
                alignment: alignment,
                spacing: MetadataBadgeSpacing.betweenRatings * textScale,
                lineSpacing: 8 * textScale
            ) {
                if let familyGuidanceAge {
                    FamilyGuidanceAgeBadge(age: familyGuidanceAge)
                }
                ForEach(ratings) { rating in
                    RatingBadge(rating: rating)
                }
            }
        }
    }

    private var alignment: WrappingHStackLayout.RowAlignment {
        #if os(iOS)
        return horizontalSizeClass == .compact ? .center : .leading
        #else
        return .leading
        #endif
    }
}

/// An age recommendation, deliberately separate from a review score or certification.
public struct FamilyGuidanceAgeBadge: View {
    private let age: Double
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.mediaBadgeScale) private var containerScale
    @Environment(\.metadataTextScale) private var textScale
    @ScaledMetric(relativeTo: .subheadline) private var mobileScale: CGFloat = 1

    public init(age: Double) {
        self.age = age
    }

    public var body: some View {
        FamilyGuidanceAgeLabel(age: age, size: iconSize, spacing: iconToAgeSpacing, assets: .module)
            .font(valueFont)
            .plozzForeground(.primary)
            .layoutValue(
                key: WrappingHStackLayout.AdjacentSpacing.self,
                value: MetadataBadgeSpacing.ratingGap(for: dynamicTypeSize) * containerScale * textScale
            )
    }

    private var iconToAgeSpacing: CGFloat {
        #if os(tvOS)
        // Compensate the artwork's trailing inset without resizing the mark.
        -textScale
        #else
        MetadataBadgeSpacing.iconToValue * badgeScale
        #endif
    }

    private var iconSize: CGFloat {
        #if os(iOS)
        24 * badgeScale
        #else
        32 * textScale
        #endif
    }

    private var badgeScale: CGFloat {
        #if os(iOS)
        mobileScale * textScale
        #else
        textScale
        #endif
    }

    private var valueFont: Font {
        #if os(iOS)
        textScale == 1 ? .subheadline.weight(.medium) : .system(size: 15 * badgeScale, weight: .medium)
        #else
        .system(size: 23 * textScale, weight: .medium)
        #endif
    }
}

/// A single source's rating: a compact service mark beside the formatted score.
/// The score itself is rendered in one neutral, uniform-weight style so the row
/// reads as a single line of facts; only the icons carry brand colour.
public struct RatingBadge: View {
    private let rating: ExternalRating
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.mediaBadgeScale) private var containerScale
    @Environment(\.metadataTextScale) private var textScale
    @ScaledMetric(relativeTo: .subheadline) private var mobileScale: CGFloat = 1
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// One shared type scale + weight for every score, matching the adjacent
    /// year/runtime metadata line so the whole bottom row reads consistently.
    private var valueFont: Font {
        #if os(iOS)
        return textScale == 1 ? .subheadline.weight(.medium) : .system(size: 15 * badgeScale, weight: .medium)
        #else
        return .system(size: 23 * textScale, weight: .medium)
        #endif
    }

    private var iconSize: CGFloat {
        #if os(iOS)
        return horizontalSizeClass == .compact ? 18 : RatingSourceMetrics.regularSize
        #else
        return 24
        #endif
    }

    private var badgeScale: CGFloat {
        #if os(iOS)
        mobileScale * textScale
        #else
        textScale
        #endif
    }

    public init(rating: ExternalRating) {
        self.rating = rating
    }

    public var body: some View {
        HStack(spacing: RatingSourceMetrics.iconToValue * badgeScale) {
            icon
            Text(rating.displayValue)
                .font(valueFont)
                .monospacedDigit()
                // Full strength, like the tile variant below and like the
                // certificate and capability chips this sits beside. At
                // `.secondary` the score read as disabled next to them.
                .plozzForeground(.primary)
                .ratingScoreReveal(distance: iconSize * textScale * 0.5)
        }
        // Preserve each icon + score as one indivisible badge. Without this,
        // SwiftUI compresses the numeric text first when several ratings share a
        // row, producing values such as "8…".
        .fixedSize(horizontal: true, vertical: false)
        .layoutValue(
            key: WrappingHStackLayout.AdjacentSpacing.self,
            value: MetadataBadgeSpacing.ratingGap(for: dynamicTypeSize) * containerScale * textScale
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(rating.displayName) rating \(rating.displayValue)")
    }

    @ViewBuilder
    private var icon: some View {
        RatingSourceIcon(rating: rating, size: iconSize * textScale)
    }
}

/// The shared mark for inline badges and tiles. Tiles already caption the source.
public struct RatingSourceIcon: View {
    package static let assets = Bundle.module
    private let rating: ExternalRating
    private let size: CGFloat
    private let showsProviderName: Bool

    public init(rating: ExternalRating, size: CGFloat, showsProviderName: Bool = true) {
        self.rating = rating
        self.size = size
        self.showsProviderName = showsProviderName
    }

    public var body: some View {
        RatingSourceMark(rating: rating, size: size, assets: Self.assets, showsProviderName: showsProviderName) {
            $0.plozzForeground(.secondary)
        }
    }
}

/// A score and its source, optionally content-sized for a compact detail strip.
public struct RatingTile: View {
    private let rating: ExternalRating
    private let compact: Bool

    public init(rating: ExternalRating, compact: Bool = false) {
        self.rating = rating
        self.compact = compact
    }

    public var body: some View {
        RatingValue(rating: rating, compact: compact)
            .frame(maxHeight: compact ? nil : .infinity)
            .padding(.vertical, compact ? PlozzTheme.Spacing.small : DetailInformationLayout.cellPadding)
            .padding(.horizontal, compact ? PlozzTheme.Spacing.medium : DetailInformationLayout.cellPadding)
            .plozzFocusableCard(cornerRadius: DetailInformationLayout.cornerRadius)
    }
}

struct RatingValue: View {
    private let rating: ExternalRating
    private let compact: Bool

    init(rating: ExternalRating, compact: Bool = false) {
        self.rating = rating
        self.compact = compact
    }

    var body: some View {
        RatingTileLabel(value: Text(rating.displayValue), subtitle: Text(subtitleText), compact: compact) { size in
            RatingSourceIcon(rating: rating, size: size, showsProviderName: false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "\(rating.displayName) \(rating.displayValue)"))
    }

    /// The rating's **source** — AniList / IMDb / TMDB / Community / Critics /
    /// Audience — so you can tell each score apart even when two share a star icon
    /// (e.g. AniList vs a server's generic Community score). Vote count appended
    /// when the source reports one.
    private var subtitleText: String {
        if let count = rating.ratingCountText {
            return "\(rating.shortLabel) · \(count)"
        }
        return rating.shortLabel
    }
}

struct RatingTileLabel<Icon: View>: View {
    let value: Text?
    let subtitle: Text
    var showsSubtitle = true
    var compact = false
    @ViewBuilder let icon: (CGFloat) -> Icon
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        VStack(spacing: 4) {
            if showsSubtitle {
                score
            } else {
                // Keep single-column tiles the same height when a rating is cleared.
                Color.clear.frame(height: iconRowHeight)
            }
            subtitle
                .font(subtitleFont)
                .plozzForeground(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(height: subtitleHeight)
                .opacity(showsSubtitle ? 1 : 0)
                .accessibilityHidden(!showsSubtitle)
        }
        .frame(maxWidth: compact ? nil : .infinity)
        .overlay { if !showsSubtitle { score } }
        .multilineTextAlignment(.center)
    }

    private var score: some View {
        HStack(spacing: valueSpacing) {
            icon(iconSize)
                .frame(height: iconRowHeight)
            if let value {
                value
                    .font(valueFont)
                    .plozzForeground(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
        .frame(minHeight: iconRowHeight)
    }

    private var iconSize: CGFloat {
        if compact { return 24 }
        #if os(tvOS)
        return 32
        #else
        return horizontalSizeClass == .compact ? 24 : 28
        #endif
    }

    private var iconRowHeight: CGFloat { iconSize * 1.5 }

    private var valueFont: Font {
        #if os(tvOS)
        return .system(size: compact ? 24 : 28, weight: .semibold)
        #else
        return .title2.weight(.semibold)
        #endif
    }

    private var subtitleFontSize: CGFloat {
        #if os(tvOS)
        return 18
        #else
        return horizontalSizeClass == .compact ? 12 : 14
        #endif
    }

    private var subtitleRowHeight: CGFloat { subtitleFontSize * 1.4 }

    private var subtitleHeight: CGFloat? {
        #if os(tvOS)
        compact ? nil : subtitleRowHeight
        #else
        nil
        #endif
    }

    private var subtitleFont: Font {
        #if os(iOS)
        return .caption.weight(.medium)
        #else
        return .system(size: subtitleFontSize, weight: .medium)
        #endif
    }

    private var valueSpacing: CGFloat {
        iconSize * 0.5
    }
}

#endif
