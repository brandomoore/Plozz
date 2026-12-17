#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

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
    @Environment(\.locale) private var locale

    init(ratings: [ExternalRating], familyGuidanceAge: Double?, formats: [MediaBadge]) {
        var seen: Set<String> = []
        self.ratings = ratings.filter {
            ($0.providerDisplay != nil || (0...$0.scale.maximum).contains($0.value)) && seen.insert($0.id).inserted
        }
        self.familyGuidanceAge = familyGuidanceAge.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.formats = formats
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
                ForEach(ratings) { MacHeroScore(score: $0) }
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

private struct MacHeroScore: View {
    let score: ExternalRating
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 3) {
                if score.providerDisplay == nil {
                    switch score.source.icon {
                    case .star: Image(systemName: "star.fill")
                    case .critic, .tomato: Image(systemName: "quote.bubble.fill")
                    case .popcorn: Image(systemName: "popcorn.fill")
                    default: EmptyView()
                    }
                }
                Text(verbatim: score.displayName)
            }
            .font(.caption.bold())
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(palette.primaryText.opacity(0.16), in: .rect(cornerRadius: 6))
            Text(verbatim: score.displayValue)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(score.displayName) rating \(score.displayValue)")
        .help("\(score.displayName) \(score.displayValue)")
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
