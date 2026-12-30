import CoreModels
import Foundation

public enum RelatedTitleMatcher {

    public static func match(_ related: RelatedTitle, in candidates: [MediaItem]) -> MediaItem? {
        let wanted = strongIDs(of: related)
        guard !wanted.isEmpty else { return nil }
        return candidates.first { candidate in
            // TMDb and TheTVDB can assign the same numeric ID to an unrelated film and
            // series.
            guard sameKind(candidate.kind, as: related.kind) else { return false }
            return !wanted.isDisjoint(with: strongIDs(of: candidate))
        }
    }

    public static func searchQueries(for related: RelatedTitle) -> [String] {
        let raw = related.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return [] }
        var queries = [raw]
        let normalized = MediaItemIdentity.normalizedTitle(raw)
        if !normalized.isEmpty, normalized.caseInsensitiveCompare(raw) != .orderedSame {
            queries.append(normalized)
        }
        return queries
    }

    static func sameKind(_ candidate: MediaItemKind, as wanted: MediaItemKind) -> Bool {
        switch wanted {
        case .series: return candidate == .series || candidate == .season || candidate == .episode
        case .movie: return candidate == .movie || candidate == .video
        default: return candidate == wanted
        }
    }

    static func strongIDs(of related: RelatedTitle) -> Set<String> {
        var out: Set<String> = []
        for namespace in RelatedTitlesResolver.comparableNamespaces {
            if let value = related.providerIDs.providerID(namespace)?.nonEmptyTrimmed {
                out.insert("\(namespace.canonicalKey.lowercased()):\(value.lowercased())")
            }
        }
        return out
    }

    static func strongIDs(of item: MediaItem) -> Set<String> {
        var out: Set<String> = []
        let isChild = item.kind == .season || item.kind == .episode
        let pairs: [(ProviderIDNamespace, ProviderIDNamespace)] = isChild
            ? [(.seriesImdb, .imdb), (.seriesTmdb, .tmdb), (.seriesTvdb, .tvdb),
               (.seriesAniList, .aniList), (.seriesMal, .myAnimeList)]
            : [(.imdb, .imdb), (.tmdb, .tmdb), (.tvdb, .tvdb),
               (.aniList, .aniList), (.myAnimeList, .myAnimeList)]
        for (read, write) in pairs {
            if let value = item.providerIDs.providerID(read)?.nonEmptyTrimmed {
                out.insert("\(write.canonicalKey.lowercased()):\(value.lowercased())")
            }
        }
        return out
    }
}

private extension String {
    var nonEmptyTrimmed: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
