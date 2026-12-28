import CoreModels
import Foundation

package struct MediaDetailFact: Identifiable {
    package let id: String
    package let label: LocalizedStringResource
    package let value: String
    package var listValues: [String]?

    package static func uniqueValues(
        _ values: [String], options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    ) -> [String] {
        var seen = Set<String>()
        return values.compactMap { value in
            guard let trimmed = nonempty(value) else { return nil }
            let key = trimmed.folding(options: options, locale: .current)
            return seen.insert(key).inserted ? trimmed : nil
        }
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func list(_ id: String, _ label: LocalizedStringResource, _ values: [String]) -> Self? {
        let unique = uniqueValues(values)
        guard !unique.isEmpty else { return nil }
        return Self(id: id, label: label, value: ListFormatter.localizedString(byJoining: unique), listValues: unique)
    }

    package static func details(for item: MediaItem, locale: Locale, showsContentRatings: Bool, includesTags: Bool) -> [Self] {
        var facts: [Self] = []
        if let released = item.releaseDateLabel {
            facts.append(Self(
                id: "released",
                label: LocalizedStringResource(
                    "mediaDetail.fact.released",
                    defaultValue: "Released",
                    comment: "Label on a movie or episode's detail page beside the date it first came out. A noun-style field label ('Released: 14 Apr 2019'), not a verb or a status."
                ),
                value: released
            ))
        } else if let year = item.productionYear {
            facts.append(Self(id: "year", label: "Year", value: String(year)))
        }
        if let seconds = item.runtime, seconds.isFinite, seconds < Double(Int.max), let runtime = seconds.runtimeBadgeText {
            facts.append(Self(id: "runtime", label: "Runtime", value: runtime))
        }
        if item.kind == .series {
            if let status = item.seriesStatus {
                var name = status.displayName
                name.locale = locale
                let value = String(localized: name) // l10n:content - Resolve the series status in the view's locale.
                facts.append(Self(id: "series-status", label: "Status", value: value))
            }
            if let count = item.catalogSeasonCount, count > 0 {
                facts.append(Self(id: "seasons", label: "Total Seasons", value: count.formatted()))
            }
            if let count = item.catalogEpisodeCount, count > 0 {
                facts.append(Self(id: "episodes", label: "Total Episodes", value: count.formatted()))
            }
        }
        if let code = nonempty(item.originalLanguage),
           !["xx", "und", "zxx", "mul"].contains(code.lowercased()),
           let language = Locale.current.localizedString(forLanguageCode: code) {
            facts.append(Self(id: "original-language", label: "Original Language", value: language))
        }
        if showsContentRatings, let rating = nonempty(item.officialRating) {
            facts.append(Self(id: "content-rating", label: "Content Rating", value: rating))
        }
        if let originalTitle = nonempty(item.originalTitle), originalTitle != item.title {
            facts.append(Self(id: "original-title", label: "Original Title", value: originalTitle))
        }
        if let genres = list("genres", "Genres", item.genres) { facts.append(genres) }
        if includesTags, let tags = list("tags", "Tags", item.tags) { facts.append(tags) }
        return facts
    }

    package static func crew(for item: MediaItem) -> [Self] {
        func names(_ kind: String) -> [String] {
            item.people.compactMap { $0.kind?.caseInsensitiveCompare(kind) == .orderedSame ? $0.name : nil }
        }
        return [
            list("directors", "Directed By", names("director")),
            list("writers", "Written By", names("writer")),
            list("studios", "Studios", item.studios)
        ].compactMap { $0 }
    }
}
