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
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.mediaBadgeScale) private var containerScale
    @Environment(\.metadataTextScale) private var textScale
    @ScaledMetric(relativeTo: .subheadline) private var mobileScale: CGFloat = 1

    public init(age: Double) {
        self.age = age
    }

    public var body: some View {
        HStack(spacing: iconToAgeSpacing) {
            FamilyGuidanceIcon(size: iconSize)
            Text(verbatim: age.formatted(.number.locale(locale).precision(.fractionLength(0...1))) + "+")
                .font(valueFont)
                .monospacedDigit()
                .plozzForeground(.primary)
        }
        .fixedSize(horizontal: true, vertical: false)
        .layoutValue(
            key: WrappingHStackLayout.AdjacentSpacing.self,
            value: MetadataBadgeSpacing.ratingGap(for: dynamicTypeSize) * containerScale * textScale
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Common Sense Media, recommended age \(age, format: .number.precision(.fractionLength(0...1))) and older")
        .accessibilityIdentifier("family-guidance-age-badge")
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

/// A single source's rating: a compact branded icon (a filled star for
/// user/community scores, the IMDb / TMDB logo chips, a tomato/popcorn for
/// Rotten Tomatoes, or a coloured Metacritic chip) beside the formatted score.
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

/// The branded icon for a rating source, extracted so both the inline
/// ``RatingBadge`` and the larger ``RatingTile`` render an identical logo (a
/// filled star for user/community scores, the IMDb / TMDB logo chips, a
/// tomato/popcorn for Rotten Tomatoes, or a coloured Metacritic chip). `size` is
/// the shared cap height the glyph is laid out against.
public struct RatingSourceIcon: View {
    private let rating: ExternalRating
    private let size: CGFloat

    public init(rating: ExternalRating, size: CGFloat) {
        self.rating = rating
        self.size = size
    }

    public var body: some View {
        RatingSourceMark(rating: rating, size: size, assets: .module) {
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

/// Shared score geometry inside a rating tile.
struct RatingValue: View {
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    private let rating: ExternalRating
    private let compact: Bool

    init(rating: ExternalRating, compact: Bool = false) {
        self.rating = rating
        self.compact = compact
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: valueSpacing) {
                RatingSourceIcon(rating: rating, size: iconSize)
                    .frame(height: iconRowHeight)
                Text(rating.displayValue)
                    .font(valueFont)
                    .plozzForeground(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            subtitle
                .frame(height: subtitleHeight)
        }
        .frame(maxWidth: compact ? nil : .infinity)
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "\(rating.displayName) \(rating.displayValue)"))
    }

    @ViewBuilder
    private var subtitle: some View {
        Text(subtitleText)
            .font(subtitleFont)
            .plozzForeground(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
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
