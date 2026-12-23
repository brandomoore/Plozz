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
    var horizontalInset: CGFloat = MacDetail.pageInset
    @Environment(\.macBrowserPath) private var path
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings
    @Environment(\.detailInformationRatings) private var detailInformationRatings
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var ratings: [ExternalRating] {
        guard !spoilers.shouldHideRatings(for: item), !spoilers.shouldHideText(for: item) else { return [] }
        return MacHeroBadges.visibleRatings(detailInformationRatings ?? item.ratings.sorted { $0.sortRank < $1.sortRank })
    }

    var guidance: FamilyGuidanceSummary? {
        guard !spoilers.shouldHideRatings(for: item), !spoilers.shouldHideText(for: item) else { return nil }
        return item.familyGuidanceSummary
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
                                        .background(.quaternary, in: CardGeometry.card)
                                        .accessibilityElement(children: .ignore)
                                        .accessibilityLabel("\(score.displayName) rating \(score.displayValue)")
                                    }
                                }
                            }
                            if let guidance {
                                MacFamilyGuidanceTile(item: guidanceItem, summary: guidance)
                                    .id(item.stablePresentationID)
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
                .padding(.horizontal, horizontalInset)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var guidanceItem: MediaItem {
        guard item.libraryID == nil, let seed, seed.id == item.id, seed.kind == item.kind,
              seed.sourceAccountID == item.sourceAccountID else { return item }
        return item.taggingLibrary(seed.libraryID)
    }

    private func section(_ title: LocalizedStringResource, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: DesktopMediaRailLayout.headingSpacing) {
            Text(title).macRailHeading()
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
