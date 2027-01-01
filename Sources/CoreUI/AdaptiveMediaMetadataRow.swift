#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import SharedRendering

public struct AdaptiveMediaMetadataRow: View {
    private let facts: [String]
    private let ratings: [ExternalRating]
    private let familyGuidanceAge: Double?
    private let badges: [MediaBadge]
    private let centered: Bool
    @Environment(\.metadataTextScale) private var textScale

    public init(
        facts: [String],
        ratings: [ExternalRating],
        badges: [MediaBadge],
        familyGuidanceAge: Double? = nil,
        centered: Bool = false
    ) {
        self.facts = facts
        self.ratings = ratings
        self.familyGuidanceAge = familyGuidanceAge
        self.badges = badges
        self.centered = centered
    }

    public var body: some View {
        if !facts.isEmpty || !ratings.isEmpty || !badges.isEmpty || familyGuidanceAge != nil {
            ViewThatFits(in: .horizontal) {
                WrappingHStackLayout(spacing: 12 * textScale, lineSpacing: 8 * textScale) {
                    MetadataFactsText(facts: facts)
                    if let familyGuidanceAge {
                        FamilyGuidanceAgeBadge(age: familyGuidanceAge).heroFactArrival(HeroFactID.familyGuidance)
                    }
                    ForEach(ratings) { rating in
                        RatingBadge(rating: rating).heroFactArrival(rating.id)
                    }
                    ForEach(badges) { badge in
                        MetadataMediaBadgeChip(badge: badge).heroFactArrival(badge.id)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)

                VStack(alignment: centered ? .center : .leading, spacing: 8 * textScale) {
                    if !facts.isEmpty || !badges.isEmpty {
                        MetadataFactsAndFormats(
                            facts: facts,
                            badges: badges,
                            centered: centered
                        )
                    }
                    if !ratings.isEmpty || familyGuidanceAge != nil {
                        WrappingHStackLayout(
                            alignment: centered ? .center : .leading,
                            spacing: 12 * textScale,
                            lineSpacing: 8 * textScale,
                            balancesLastRow: true
                        ) {
                            if let familyGuidanceAge {
                                FamilyGuidanceAgeBadge(age: familyGuidanceAge).heroFactArrival(HeroFactID.familyGuidance)
                            }
                            ForEach(ratings) { rating in
                                RatingBadge(rating: rating).heroFactArrival(rating.id)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
        }
    }
}

private struct MetadataFactsAndFormats: View {
    let facts: [String]
    let badges: [MediaBadge]
    let centered: Bool
    @Environment(\.metadataTextScale) private var textScale

    var body: some View {
        ViewThatFits(in: .horizontal) {
            WrappingHStackLayout(spacing: 12 * textScale, lineSpacing: 8 * textScale) {
                MetadataFactsText(facts: facts)
                ForEach(badges) { badge in
                    MetadataMediaBadgeChip(badge: badge).heroFactArrival(badge.id)
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: centered ? .center : .leading, spacing: 8 * textScale) {
                MetadataFactsText(facts: facts, wraps: true)
                    .multilineTextAlignment(centered ? .center : .leading)
                if !badges.isEmpty {
                    WrappingHStackLayout(
                        alignment: centered ? .center : .leading,
                        spacing: 12 * textScale,
                        lineSpacing: 8 * textScale,
                        balancesLastRow: true
                    ) {
                        ForEach(badges) { badge in
                            MetadataMediaBadgeChip(badge: badge).heroFactArrival(badge.id)
                        }
                    }
                }
            }
        }
    }
}

private struct MetadataFactsText: View {
    let facts: [String]
    var wraps = false
    @Environment(\.metadataTextScale) private var textScale
    @ScaledMetric(relativeTo: .subheadline) private var fontSize: CGFloat = 15

    var body: some View {
        if !facts.isEmpty {
            Text(facts.joined(separator: "  \u{00B7}  "))
                .font(textScale == 1 ? .subheadline.weight(.medium) : .system(size: fontSize * textScale, weight: .medium))
                .plozzForeground(.primary)
                .lineLimit(wraps ? nil : 1)
                .fixedSize(horizontal: !wraps, vertical: true)
        }
    }
}
#endif
