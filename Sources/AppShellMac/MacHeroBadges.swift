#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

struct MacContentRatingToggle: View {
    @Bindable var model: ContentRatingSettingsModel

    var body: some View {
        Toggle(isOn: $model.showsRatings) {
            WrappingHStackLayout(spacing: 8, lineSpacing: 5) {
                Text("Show content ratings")
                HStack(spacing: 5) {
                    MacHeroCertificate(badge: MediaBadge("PG-13", style: .rating))
                    MacHeroCertificate(badge: MediaBadge("R", style: .rating))
                }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(Text("Show content ratings") + Text(verbatim: ", PG-13, R"))
        .accessibilityIdentifier("show-content-ratings")
    }
}

struct MacHeroCertificate: View {
    let badge: MediaBadge
    var scale: CGFloat = 1

    var body: some View {
        let rating = ContentRatingPresentation(badge.label)
        HStack(spacing: 4 * scale) {
            Text(verbatim: rating.label).lineLimit(1).frame(maxWidth: 130)
                .fixedSize(horizontal: true, vertical: false)
            if rating.hasWarning { Image(systemName: "exclamationmark.triangle") }
        }
        .font(scale == 1 ? .subheadline.bold() : .system(size: 12 * scale, weight: .semibold))
        .padding(.horizontal, 6 * scale).padding(.vertical, 3 * scale)
        .overlay { RoundedRectangle(cornerRadius: 6 * scale).strokeBorder(lineWidth: 1.2 * scale).opacity(0.75) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: rating.original))
        .help(rating.original)
    }
}

struct MacHeroBadges: View {
    let ratings: [ExternalRating]
    let familyGuidanceAge: Double?
    let formats: [MediaBadge]
    let textSize: HeroTextSize
    let detail: Bool
    let facts: String
    @ScaledMetric(relativeTo: .body) private var badgeScale: CGFloat = 1

    init(ratings: [ExternalRating], familyGuidanceAge: Double?, formats: [MediaBadge],
         textSize: HeroTextSize = .default, detail: Bool = false, facts: String = "") {
        self.ratings = Self.visibleRatings(ratings)
        self.familyGuidanceAge = familyGuidanceAge.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.formats = formats
        self.textSize = textSize
        self.detail = detail
        self.facts = facts
    }

    static func visibleRatings(_ ratings: [ExternalRating]) -> [ExternalRating] {
        var seen = Set<String>()
        return ratings.filter {
            ($0.providerDisplay != nil || (0...$0.scale.maximum).contains($0.value)) && seen.insert($0.id).inserted
        }
    }

    var body: some View {
        let hasScores = !ratings.isEmpty || familyGuidanceAge != nil
        if hasScores || !formats.isEmpty || !facts.isEmpty {
            let scale = badgeScale * textSize.scale
            let height = 13 * scale
            let scoreScale = detail ? height / RatingSourceMetrics.regularSize : scale
            let metadata = Text(verbatim: facts).fixedSize().help(facts)
            let scores = Group {
                if let age = familyGuidanceAge {
                    FamilyGuidanceAgeLabel(age: age, size: RatingSourceMetrics.regularSize * scoreScale,
                                           spacing: RatingSourceMetrics.iconToValue * scoreScale, assets: .main)
                        .help("Common Sense Media, recommended age \(age, format: .number.precision(.fractionLength(0...1))) and older")
                }
                ForEach(ratings) { MacHeroScore(score: $0, scale: scoreScale) }
            }
            let technical = ForEach(formats) { badge in
                MediaFormatBadge(badge: badge, scale: badge.compactFormatScale * height / 18) { size, _ in
                    .system(size: size, weight: .semibold)
                }
                .fixedSize()
                .compositingGroup()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: badge.accessibilityText))
                .help(badge.accessibilityText)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: detail ? 9 * scale : 12) {
                    if !facts.isEmpty { metadata }
                    scores
                    technical
                }
                .fixedSize()

                if detail {
                    WrappingHStackLayout(spacing: 9 * scale, lineSpacing: 6 * scale, balancesLastRow: true) {
                        if !facts.isEmpty { metadata }
                        scores
                        technical
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView(.horizontal) { HStack(spacing: 12) { scores } }
                        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .lineLimit(1)
            .monospacedDigit()
        }
    }
}

struct MacHeroScore: View {
    let score: ExternalRating
    let scale: CGFloat
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: RatingSourceMetrics.iconToValue * scale) {
            RatingSourceMark(rating: score, size: RatingSourceMetrics.regularSize * scale, assets: .main) {
                $0.foregroundStyle(palette.secondaryText)
            }
            Text(verbatim: score.displayValue)
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(score.displayName) rating \(score.displayValue)")
        .help(Text(verbatim: "\(score.displayName) \(score.displayValue)"))
    }
}

#endif
