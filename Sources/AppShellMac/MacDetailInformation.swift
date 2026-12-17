#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

struct MacDetailInformation: View {
    let item: MediaItem
    let version: MediaVersion?
    let spoilers: SpoilerSettings
    var tagLibrary: MacLibrary?
    var seed: MediaItem?
    @Environment(\.macBrowserPath) private var path
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var ratings: [ExternalRating] {
        guard !spoilers.shouldHideRatings(for: item), !spoilers.shouldHideText(for: item) else { return [] }
        return MacHeroBadges.visibleRatings(item.ratings.sorted { $0.sortRank < $1.sortRank })
    }

    private var guidance: FamilyGuidanceSummary? {
        guard item.kind == .movie || item.kind == .series, !spoilers.shouldHideRatings(for: item),
              let summary = item.familyGuidance, summary.hasContent else { return nil }
        return summary
    }

    var body: some View {
        if !spoilers.shouldHideText(for: item) {
            let tags = MediaDetailFact.uniqueValues(item.tags, options: .caseInsensitive)
            let browsable = !tags.isEmpty && path != nil && tagLibrary?.canBrowseTags(for: item, seed: seed) == true
            let details = MediaDetailFact.details(for: item, locale: locale, showsContentRatings: showsContentRatings,
                                                  includesTags: !browsable)
            let crew = MediaDetailFact.crew(for: item)
            let overview = item.overview?.overviewPlainText.trimmingCharacters(in: .whitespacesAndNewlines)
            let scores = ratings
            let playback = [version?.displayLabel, version?.audioLabel, version?.bitrateLabel].compactMap { $0 }
            if overview?.isEmpty == false || !scores.isEmpty || guidance != nil || !details.isEmpty || !crew.isEmpty || !playback.isEmpty || browsable {
                VStack(alignment: .leading, spacing: 22) {
                    if let overview, !overview.isEmpty {
                        section(LocalizedStringResource("mediaDetail.section.about", defaultValue: "About")) {
                            MacExpandableText(text: overview)
                                .frame(maxWidth: 780, alignment: .leading)
                        }
                    }
                    if !scores.isEmpty || guidance != nil {
                        section("Ratings") {
                            if !scores.isEmpty {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 112 * scale), spacing: 10,
                                                            alignment: .topLeading)], spacing: 10) {
                                    ForEach(scores) { score in
                                        VStack(alignment: .leading, spacing: 8) {
                                            Text(verbatim: score.displayName).font(.subheadline).foregroundStyle(.secondary)
                                            if score.providerDisplay != nil && score.source != .tmdb {
                                                Text(verbatim: score.displayValue).font(.headline)
                                            } else {
                                                MacHeroScore(score: score, scale: scale).font(.headline)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(12)
                                        .background(.quaternary, in: .rect(cornerRadius: 14))
                                        .accessibilityElement(children: .ignore)
                                        .accessibilityLabel("\(score.displayName) rating \(score.displayValue)")
                                    }
                                }
                            }
                            if let guidance {
                                if let age = guidance.recommendedAge, age.isFinite, age > 0 {
                                    Text("Common Sense Media, recommended age \(age, format: .number.precision(.fractionLength(0...1))) and older")
                                }
                                if let quality = guidance.qualityRating, (0...5).contains(quality) {
                                    Text("Common Sense Media rating: \(quality, format: .number) / 5")
                                }
                                if let text = guidance.overview, !text.isEmpty { MacExpandableText(text: text.overviewPlainText) }
                            }
                        }
                    }
                    if !details.isEmpty { section("Details") { facts(details) } }
                    if !crew.isEmpty { section("Crew") { facts(crew) } }
                    if !playback.isEmpty {
                        section("Playback") {
                            Text(verbatim: playback.joined(separator: " · ")).textSelection(.enabled)
                        }
                    }
                    if browsable, let tagLibrary {
                        section("Tags") {
                            MacDetailTags(library: tagLibrary, subject: item, seed: seed, tags: tags)
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func section(_ title: LocalizedStringResource, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func facts(_ facts: [MediaDetailFact]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190 * scale), spacing: 20, alignment: .topLeading)], spacing: 16) {
            ForEach(facts) { fact in
                VStack(alignment: .leading, spacing: 4) {
                    Text(fact.label).font(.subheadline).foregroundStyle(.secondary)
                    Text(verbatim: fact.value).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
#endif
