import Foundation
import CoreModels

public struct SearchPerson: Identifiable, Equatable, Sendable {
    public let person: MediaPerson
    public let accountID: String?
    public var id: String { "\(accountID ?? ""):\(person.id)" }

    static func matches(_ candidates: [Self], query: LibrarySearchQuery, limit: Int) -> [Self] {
        guard query.canSearchCredits else { return [] }
        var result: [Self] = []
        var seen = Set<String>()
        for hit in candidates {
            let person = hit.person
            guard query.matchesPerson(person.name), !person.id.isEmpty else { continue }
            // Names aren't identities: two actors on the same server can share a name.
            var keys: Set<String> = ["local:\(hit.id)"]
            if let external = person.externalID, !external.isEmpty { keys.insert("external:\(external)") }
            if let tmdb = person.creditIdentity, tmdb.hasPrefix("tmdb:person:") { keys.insert(tmdb) }
            if person.id.hasPrefix("tmdb:person:") { keys.insert(person.id) }
            if seen.isDisjoint(with: keys) { result.append(hit) }
            seen.formUnion(keys)
        }
        let exact: (Self) -> Bool = { $0.person.name.compare(query.text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        return Array((result.filter(exact) + result.filter { !exact($0) }).prefix(max(0, limit)))
    }
}

/// A titled group of search results (e.g. "Movies", "TV Shows", "Episodes"),
/// rendered as one section of the results grid.
public struct SearchSection: Identifiable, Equatable, Sendable {
    /// What a section *is*, independent of what it is called.
    ///
    /// Identity deliberately does NOT come from the displayed title. The title is
    /// localized, so keying `id` off it would change a section's SwiftUI identity
    /// the moment the user switches language — tearing down and rebuilding the
    /// grid, and dropping tvOS focus in the process. `Kind` is also what lets the
    /// view model rebuild a section (watched-state flips, availability
    /// enrichment) without round-tripping through display text.
    public enum Kind: String, Hashable, Sendable, CaseIterable {
        case topResults
        case movies
        case tvShows
        case episodes
        case castAndCrew
        case other
        case notInLibrary

        /// The section header shown to the user.
        ///
        /// These carry semantic keys rather than natural-language ones because
        /// "Movies"/"Episodes" are short nouns that recur elsewhere in the app
        /// with different senses (a library type, a filter, a media kind), and a
        /// section header is exactly the kind of string a translator needs
        /// disambiguated. Everything here is a static literal, so the compiler
        /// still extracts key, default value and comment automatically.
        public var title: LocalizedStringResource {
            switch self {
            case .topResults:
                return LocalizedStringResource("Top Results", comment: "The strongest search matches across media types.")
            case .movies:
                return LocalizedStringResource(
                    "search.section.movies",
                    defaultValue: "Movies",
                    comment: "Header for the search-results section listing movies."
                )
            case .tvShows:
                return LocalizedStringResource(
                    "search.section.tvShows",
                    defaultValue: "TV Shows",
                    comment: "Header for the search-results section listing TV series."
                )
            case .episodes:
                return LocalizedStringResource(
                    "search.section.episodes",
                    defaultValue: "Episodes",
                    comment: "Header for the search-results section listing individual episodes."
                )
            case .castAndCrew:
                return "Cast & Crew"
            case .other:
                return LocalizedStringResource(
                    "search.section.other",
                    defaultValue: "Other",
                    comment: "Header for the search-results section collecting result types with no section of their own: seasons, videos, folders, collections."
                )
            case .notInLibrary:
                return LocalizedStringResource(
                    "search.section.notInLibrary",
                    defaultValue: "Not in Your Library",
                    comment: "Header for the search-results section listing titles the user does not have, which can be requested via Seerr."
                )
            }
        }
    }

    public var id: Kind { kind }
    public let kind: Kind
    public let items: [MediaItem]
    public let people: [SearchPerson]

    /// The localized section header. Derived from `kind`, never stored, so it can
    /// never disagree with identity or go stale after a language change.
    public var title: LocalizedStringResource { kind.title }

    public init(kind: Kind, items: [MediaItem], people: [SearchPerson] = []) {
        self.kind = kind
        self.items = items
        self.people = people
    }

    public static func scopes(in sections: [SearchSection]) -> [Kind] {
        sections.map(\.kind)
    }

    public static func results(in sections: [SearchSection], scope: Kind?) -> [MediaItem] {
        sections.first { $0.kind == (scope ?? .topResults) }?.items ?? []
    }

    static func rankedSections(library: [MediaItem], discovery: [MediaItem],
                               query: LibrarySearchQuery, limit: Int, totalLimit: Int? = nil,
                               people: [SearchPerson] = [], knownForIDs: Set<String> = []) -> [SearchSection] {
        let names = Set(people.map(\.person.name).filter(query.matchesFullPersonName))
        let discoveryRanked = query.ranked(discovery, prioritizingCredit: { knownForIDs.contains($0.id) })
        let outside = notInLibrarySection(discoveryResults: discoveryRanked, libraryResults: library, limit: limit)
        let requestable = outside?.items ?? []
        let personSearch = !names.isEmpty
        func capped(_ items: [MediaItem]) -> [MediaItem] {
            totalLimit.map { Array(items.prefix($0)) } ?? items
        }
        let top, all: [MediaItem]
        if personSearch {
            let playable = query.ranked(library, prioritizingCredit: { item in item.people.contains { names.contains($0.name) } })
            // A late title-text match belongs in its media filter, not ahead of a filmography or portrait.
            top = capped(playable + requestable.filter { knownForIDs.contains($0.id) })
            all = capped(playable + requestable)
        } else {
            all = capped(query.ranked(library + requestable))
            top = all
        }
        guard !all.isEmpty || !people.isEmpty else { return [] }
        var result = [SearchSection(kind: .topResults, items: top, people: people)]
        let cast = SearchSection(kind: .castAndCrew, items: [], people: people)
        if personSearch { result.append(cast) }
        result += sections(from: all)
        if !personSearch, !people.isEmpty { result.append(cast) }
        if let outside {
            if totalLimit == nil { result.append(outside) } else {
                let visible = Set(all.map(\.id))
                let items = outside.items.filter { visible.contains($0.id) }
                if !items.isEmpty { result.append(SearchSection(kind: outside.kind, items: items)) }
            }
        }
        return result
    }

    /// Groups a flat result list into stably-ordered sections by kind, dropping
    /// empty groups. Order mirrors the search query's `IncludeItemTypes`
    /// (movies, then series, then episodes), with any other kinds last.
    public static func sections(from items: [MediaItem]) -> [SearchSection] {
        let groups: [(kind: Kind, mediaKinds: Set<MediaItemKind>)] = [
            (.movies, [.movie]),
            (.tvShows, [.series]),
            (.episodes, [.episode]),
            (.other, [.season, .video, .folder, .collection, .unknown])
        ]
        return groups.compactMap { group in
            let matching = items.filter { group.mediaKinds.contains($0.kind) }
            return matching.isEmpty ? nil : SearchSection(kind: group.kind, items: matching)
        }
    }

    /// Compact Search-only cue for a playable series whose Seerr match says only
    /// part of the show is available. Ordinary library cards have no availability,
    /// and fully absent discovery cards remain in "Not in Your Library".
    public static func availabilityCue(for item: MediaItem) -> LocalizedStringResource? {
        guard item.kind == .series, item.availability == .partiallyAvailable else { return nil }
        return LocalizedStringResource(
            "search.cue.moreSeasons",
            defaultValue: "More Seasons",
            comment: "Badge on a search result for a show only partly in the user's library, meaning more seasons can be requested."
        )
    }

    /// Transfers Seerr's partial-series state onto the matching playable library
    /// item without changing its provider id, sources, ordering, or navigation.
    /// The discovery duplicate is still filtered from "Not in Your Library".
    ///
    /// Pairing uses the shared kind-scoped identity overlap rather than a bare TMDb
    /// compare, so a show the library exposes as IMDb/TVDB-only still picks up its
    /// "More Seasons" cue, and a film sharing a TMDb integer with an unrelated show
    /// never does.
    public static func mergingDiscoveryAvailability(
        into libraryResults: [MediaItem],
        discoveryResults: [MediaItem],
        requestableSeriesKeys: Set<String>
    ) -> [MediaItem] {
        guard !requestableSeriesKeys.isEmpty else { return libraryResults }
        let partialSeriesKeys = discoveryResults.reduce(into: Set<String>()) { keys, item in
            guard item.kind == .series, item.availability == .partiallyAvailable else { return }
            let itemKeys = MediaItemIdentity.overlapKeys(for: item)
            guard !itemKeys.isDisjoint(with: requestableSeriesKeys) else { return }
            keys.formUnion(itemKeys)
        }
        guard !partialSeriesKeys.isEmpty else { return libraryResults }
        return libraryResults.map { item in
            guard item.kind == .series,
                  !MediaItemIdentity.overlapKeys(for: item)
                      .isDisjoint(with: partialSeriesKeys)
            else { return item }
            var updated = item
            updated.availability = .partiallyAvailable
            return updated
        }
    }

    /// Builds the "Not in Your Library" section from Seerr discovery results,
    /// filtering out anything that is really in the user's library:
    ///
    /// - titles Seerr reports as already `available`/`partiallyAvailable`, and
    /// - titles sharing any strong identity with one the library search returned.
    ///
    /// The overlap test used to compare TMDb ids only, which double-listed every
    /// title the library exposes under IMDb, TVDB or AniList but not TMDb — the user
    /// saw the same film in their results *and* under "Not in Your Library", with a
    /// Request button for something they already owned. It was also kind-blind, so a
    /// requestable show could vanish because an unrelated movie shared its number.
    ///
    /// Preserves Seerr's relevance order and caps to `limit` (0 = uncapped).
    /// Returns `nil` when nothing requestable remains, so the caller simply omits
    /// the section.
    public static func notInLibrarySection(
        discoveryResults: [MediaItem],
        libraryResults: [MediaItem],
        limit: Int = 0
    ) -> SearchSection? {
        let libraryKeys = libraryResults.reduce(into: Set<String>()) {
            $0.formUnion(MediaItemIdentity.overlapKeys(for: $1))
        }
        let filtered = discoveryResults.filter { item in
            switch item.availability {
            case .available, .partiallyAvailable:
                return false // already fully/partly in the library
            default:
                break
            }
            // the library search already surfaced this title
            return MediaItemIdentity.overlapKeys(for: item).isDisjoint(with: libraryKeys)
        }
        let capped = limit > 0 ? Array(filtered.prefix(limit)) : filtered
        return capped.isEmpty ? nil : SearchSection(kind: .notInLibrary, items: capped)
    }
}
