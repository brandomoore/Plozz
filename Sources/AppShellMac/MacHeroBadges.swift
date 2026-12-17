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

    var body: some View {
        let rating = ContentRatingPresentation(badge.label)
        HStack(spacing: 4) {
            Text(verbatim: rating.label).lineLimit(1).frame(maxWidth: 130)
                .fixedSize(horizontal: true, vertical: false)
            if rating.hasWarning { Image(systemName: "exclamationmark.triangle") }
        }
        .font(.subheadline.bold())
        .padding(.horizontal, 6).padding(.vertical, 3)
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(lineWidth: 1.2).opacity(0.75) }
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
    @ScaledMetric(relativeTo: .body) private var badgeScale: CGFloat = 1
    @Environment(\.locale) private var locale

    init(ratings: [ExternalRating], familyGuidanceAge: Double?, formats: [MediaBadge],
         textSize: HeroTextSize = .default) {
        self.ratings = Self.visibleRatings(ratings)
        self.familyGuidanceAge = familyGuidanceAge.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.formats = formats
        self.textSize = textSize
    }

    static func visibleRatings(_ ratings: [ExternalRating]) -> [ExternalRating] {
        var seen = Set<String>()
        return ratings.filter {
            ($0.providerDisplay != nil || (0...$0.scale.maximum).contains($0.value)) && seen.insert($0.id).inserted
        }
    }

    var body: some View {
        let hasScores = !ratings.isEmpty || familyGuidanceAge != nil
        if hasScores || !formats.isEmpty {
            let scores = HStack(spacing: 12) {
                if let age = familyGuidanceAge {
                    let description = Text("Common Sense Media, recommended age \(age, format: .number.precision(.fractionLength(0...1))) and older")
                    HStack(spacing: 4) {
                        Image(systemName: "figure.2.and.child.holdinghands")
                        Text(verbatim: age.formatted(.number.locale(locale).precision(.fractionLength(0...1))) + "+")
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(description)
                    .help(description)
                }
                ForEach(ratings) { MacHeroScore(score: $0, scale: badgeScale * textSize.scale) }
            }
            let technical = HStack(spacing: 6) {
                ForEach(formats) { MacHeroFormat(badge: $0) }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    if hasScores { scores }
                    if !formats.isEmpty { technical }
                }
                .fixedSize()

                // Keep both groups visible in narrow windows, even with every rating source enabled.
                VStack(alignment: .leading, spacing: 6) {
                    if hasScores { ScrollView(.horizontal) { scores } }
                    if !formats.isEmpty { ScrollView(.horizontal) { technical } }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .fixedSize(horizontal: false, vertical: true)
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

private struct MacHeroFormat: View {
    let badge: MediaBadge
    @Environment(\.themePalette) private var palette

    var body: some View {
        let prominent = badge.style == .prominent
        let shape = RoundedRectangle(cornerRadius: prominent ? 6 : 12, style: .continuous)
        HStack(spacing: 0) {
            Text(verbatim: badge.label)
                .padding(.horizontal, 7).padding(.vertical, 3)
            if let detail = badge.detail, !detail.isEmpty {
                Text(verbatim: detail)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(palette.primaryText.opacity(0.12))
            }
        }
        .foregroundStyle(prominent ? palette.backgroundBase : palette.primaryText)
        .background(prominent ? palette.primaryText : palette.primaryText.opacity(badge.isAudio ? 0 : 0.13))
        .clipShape(shape)
        .overlay {
            if !prominent { shape.strokeBorder(palette.primaryText.opacity(0.7)) }
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: badge.accessibilityText))
        .help(badge.accessibilityText)
    }
}
#endif
