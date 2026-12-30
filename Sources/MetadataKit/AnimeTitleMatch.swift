import CoreModels
import Foundation

/// AniList and Kitsu can return the nearest unrelated work for an unknown title. Check the listed
/// names and synonyms before accepting a search hit.
enum AnimeTitleMatch {
    enum Confidence: Comparable {
        case compatible
        case exact
    }

    static func names(_ query: MetadataQuery, among candidateTitles: [String?]) -> Bool {
        confidence(query, among: candidateTitles) != nil
    }

    static func names(
        _ candidateTitles: [String?],  // l10n:content — provider-supplied media titles compared as lookup keys
        whenAskedFor wanted: [String]  // l10n:content — media titles used as external-provider lookup keys
    ) -> Bool {
        confidence(candidateTitles, whenAskedFor: wanted) != nil
    }

    static func confidence(
        _ query: MetadataQuery,
        among candidateTitles: [String?]
    ) -> Confidence? {
        confidence(candidateTitles, whenAskedFor: query.searchTitles)
    }

    static func confidence(
        _ candidateTitles: [String?],  // l10n:content — provider-supplied media titles compared as lookup keys
        whenAskedFor wanted: [String]  // l10n:content — media titles used as external-provider lookup keys
    ) -> Confidence? {
        let wanted = wanted.map(MediaItemIdentity.normalizedTitle).filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return nil }
        let candidates = candidateTitles
            .compactMap { $0 }
            .map(MediaItemIdentity.normalizedTitle)
            .filter { !$0.isEmpty }
        guard !candidates.isEmpty else { return nil }
        var best: Confidence?
        for candidate in candidates {
            for wanted in wanted {
                if candidate == wanted { return .exact }
                if MediaItemIdentity.normalizedTitlesCompatible(candidate, wanted) {
                    best = .compatible
                }
            }
        }
        return best
    }
}

extension MetadataQuery {
    var searchTitles: [String] {  // l10n:content — media titles used as external-provider lookup keys
        ([title, alternateTitle].compactMap { $0 } + titleAlternates)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
