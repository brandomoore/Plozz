import Foundation
import CoreModels

public struct SearchPerson: Identifiable, Equatable, Sendable {
    public private(set) var person: MediaPerson
    public let accountID: String?
    public var id: String { "\(accountID ?? ""):\(person.id)" }
    public private(set) var sources: SearchPersonSources
    public private(set) var distinguishingCredit: String?
    private var creditTitle: String?
    private var works: Set<String>
    private var plexID: String?
    private let nameKey: String

    init(restoring person: MediaPerson, accountID: String?, sources: SearchPersonSources, credit: String?) {
        self.init(person: person, accountID: accountID)
        self.sources = sources
        distinguishingCredit = credit
    }

    init(person: MediaPerson, accountID: String?, credits: [MediaItem] = []) {
        self.person = person
        self.accountID = accountID
        nameKey = person.name.lowercased()
        plexID = person.externalID.flatMap { $0.isEmpty ? nil : $0 }
        let prefix = "tmdb:person:"
        let tmdb = [person.creditIdentity, person.id].compactMap { value -> Int? in
            guard let value, value.hasPrefix(prefix), let id = Int(value.dropFirst(prefix.count)), id > 0 else { return nil }
            return id
        }.first
        sources = .init(nativeIDs: accountID.map { [$0: [person.id]] } ?? [:], tmdbID: tmdb,
                        knownFor: accountID == nil ? credits : [])
        creditTitle = credits.first?.title
        // Count works, not aliases for one work, alternate copies or episodes of the same series.
        works = Set(credits.compactMap(MediaSearchPage.creditWorkID))
    }

    package static func candidates(in page: MediaSearchPage, accountID: String?) -> [Self] {
        guard !page.people.isEmpty else { return [] }
        if accountID == nil {
            let titles = Dictionary(page.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return page.people.map { person in
                Self(person: person, accountID: nil, credits: (page.knownForByPerson[person.id] ?? []).compactMap { titles[$0] })
            }
        }
        let ids = Set(page.people.map(\.id))
        var credits: [String: [MediaItem]] = [:]
        for item in page.items {
            for id in Set(item.people.map(\.id)) where ids.contains(id) { credits[id, default: []].append(item) }
        }
        return page.people.map { person in
            var hit = Self(person: person, accountID: accountID, credits: credits[person.id] ?? [])
            if let omitted = page.omittedCreditWorkIDs[person.id] { hit.works.formUnion(omitted) }
            return hit
        }
    }

    package static func matches(_ candidates: [Self], query: LibrarySearchQuery, limit: Int) -> [Self] {
        guard query.canSearchCredits else { return [] }
        let hits = candidates.filter { !$0.person.id.isEmpty && query.matchesPerson($0.person.name) }
        // Resolve native/global aliases before asking whether credits corroborate two sources.
        let identified = grouped(hits, byCredits: false)
        var result = grouped(identified, byCredits: true)
        let names = Dictionary(grouping: result, by: \.nameKey)
        for i in result.indices where (names[result[i].nameKey]?.count ?? 0) > 1 {
            result[i].distinguishingCredit = result[i].sources.knownFor.first?.title ?? result[i].creditTitle
        }
        // Keep the first library route, but rank the merged person, not the account that answered first.
        let catalogOrder = Dictionary(hits.enumerated().compactMap { index, hit -> (Int, Int)? in
            guard hit.accountID == nil, let id = hit.sources.tmdbID else { return nil }
            return (id, index)
        }, uniquingKeysWith: min)
        let ranked = result.map { hit in
            let exact = hit.person.name.compare(query.text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            let order = hit.sources.tmdbID.flatMap { catalogOrder[$0] } ?? Int.max
            return (hit, (exact ? 0 : 1, order, -hit.works.count))
        }.sorted { $0.1 < $1.1 }
        return ranked.prefix(max(0, limit)).map(\.0)
    }

    private static func grouped(_ hits: [Self], byCredits: Bool) -> [Self] {
        let keys = hits.map { hit -> [String] in
            if byCredits { return hit.works.count >= 2 ? [hit.nameKey] : [] }
            return ["local:\(hit.id)", hit.sources.tmdbID.map { "tmdb:\($0)" }, hit.plexID.map { "plex:\($0)" }].compactMap { $0 }
        }
        var index: [String: [Int]] = [:]
        for i in hits.indices {
            for key in keys[i] { index[key, default: []].append(i) }
        }
        func corroborated(_ lhs: Int, _ rhs: Int) -> Bool { hits[lhs].works.intersection(hits[rhs].works).count >= 2 }
        var remaining = Set(hits.indices)
        var output: [(Int, Self)] = []
        for first in hits.indices where remaining.remove(first) != nil {
            var indices = [first]
            var cursor = 0
            while cursor < indices.count {
                let current = indices[cursor]
                for key in keys[current] {
                    for next in index[key] ?? [] where remaining.contains(next) && (!byCredits || corroborated(current, next)) {
                        remaining.remove(next)
                        indices.append(next)
                    }
                }
                cursor += 1
            }
            guard indices.count > 1 else { output.append((first, hits[first])); continue }
            let members = indices.sorted().map { hits[$0] }
            let accounts = members.flatMap { $0.sources.nativeIDs.keys }
            // Reject the whole ambiguous bridge rather than picking whichever namesake arrived first.
            guard Set(members.compactMap(\.sources.tmdbID)).count <= 1,
                  Set(members.compactMap(\.plexID)).count <= 1,
                  !byCredits || (Set(accounts).count == accounts.count && indices.enumerated().allSatisfy { offset, lhs in
                      indices.dropFirst(offset + 1).allSatisfy { corroborated(lhs, $0) }
                  }) else {
                output.append(contentsOf: indices.map { ($0, hits[$0]) })
                continue
            }
            var hit = hits[first]
            for other in members.dropFirst() {
                hit.person.imageURL = hit.person.imageURL ?? other.person.imageURL
                hit.sources.tmdbID = hit.sources.tmdbID ?? other.sources.tmdbID
                hit.plexID = hit.plexID ?? other.plexID
                hit.sources.knownFor += other.sources.knownFor
                hit.sources.nativeIDs.merge(other.sources.nativeIDs) { old, new in old + new.filter { !old.contains($0) } }
                hit.creditTitle = hit.creditTitle ?? other.creditTitle
                hit.works.formUnion(other.works)
            }
            output.append((first, hit))
        }
        return output.sorted { $0.0 < $1.0 }.map(\.1)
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
        case music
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
            case .music:
                return "Music"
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
    public private(set) var items: [MediaItem]
    public let people: [SearchPerson]
    public let music: [MusicSearchHit]
    public let musicLeads: Bool

    /// The localized section header. Derived from `kind`, never stored, so it can
    /// never disagree with identity or go stale after a language change.
    public var title: LocalizedStringResource { kind.title }

    public init(kind: Kind, items: [MediaItem], people: [SearchPerson] = [],
                music: [MusicSearchHit] = [], musicLeads: Bool = false) {
        self.kind = kind
        self.items = items
        self.people = people
        self.music = music
        self.musicLeads = musicLeads
    }

    public struct ResultGroup: Identifiable {
        public enum ID { case ungrouped, video, music, more, people }
        public let id: ID
        public let itemRange: Range<Int>
        public let music: ArraySlice<MusicSearchHit>
        public let people: [SearchPerson]

        public var title: LocalizedStringResource? {
            switch id {
            case .ungrouped: nil
            case .video: "Movies & TV"
            case .music: Kind.music.title
            case .more: "More"
            case .people: Kind.castAndCrew.title
            }
        }
    }

    /// Keep the preview on whole rows. Index ranges also apply to the order held
    /// steady by the TV focus system while results are being enriched.
    public func resultGroups(columns: Int) -> [ResultGroup] {
        guard kind == .topResults, !music.isEmpty, !items.isEmpty || !people.isEmpty else {
            return [.init(id: .ungrouped, itemRange: items.indices, music: music[...], people: people)]
        }
        let width = max(1, columns)
        let preview = ResultGroup(id: .music, itemRange: 0..<0, music: music.prefix(width == 1 ? 3 : width), people: [])
        var groups: [ResultGroup] = []
        if musicLeads { groups.append(preview) }
        let split = musicLeads ? items.count : min(width, items.count)
        if split > 0 {
            groups.append(.init(id: .video, itemRange: 0..<split, music: [], people: []))
        }
        if !musicLeads { groups.append(preview) }
        if split < items.count {
            groups.append(.init(id: .more, itemRange: split..<items.count, music: [], people: []))
        }
        if !people.isEmpty {
            groups.append(.init(id: .people, itemRange: 0..<0, music: [], people: people))
        }
        return groups
    }

    func updatingItems(_ items: [MediaItem]) -> Self {
        var updated = self
        updated.items = items
        return updated
    }

    public static func scopes(in sections: [SearchSection]) -> [Kind] {
        sections.map(\.kind)
    }

    public static func results(in sections: [SearchSection], scope: Kind?) -> [MediaItem] {
        sections.first { $0.kind == (scope ?? .topResults) }?.items ?? []
    }

    package static func rankedSections(library: [MediaItem], discovery: [MediaItem],
                               query: LibrarySearchQuery, limit: Int, totalLimit: Int? = nil,
                               people: [SearchPerson] = [], music: [MusicSearchHit] = [],
                               knownForIDs: Set<String> = []) -> [SearchSection] {
        let names = Set(people.map(\.person.name).filter(query.matchesFullPersonName))
        let surnamePeople = people.filter { query.matchesCompleteSurname($0.person.name) }
        let featured = Dictionary(surnamePeople.enumerated().flatMap { order, hit in
            hit.sources.knownFor.compactMap(MediaSearchPage.creditWorkID).map { ($0, order) }
        }, uniquingKeysWith: min)
        func knownForSurname(_ item: MediaItem) -> Bool {
            !featured.isEmpty && MediaSearchPage.creditWorkID(item).flatMap { featured[$0] } != nil
        }
        let discoveryRanked = query.ranked(discovery, preservingWholeTitles: !surnamePeople.isEmpty,
                                           prioritizingCredit: { knownForIDs.contains($0.id) || knownForSurname($0) })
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
        } else if !surnamePeople.isEmpty {
            // A surname can also be a movie title. Keep exact titles, then the
            // person's playable work, without removing incidental catalog matches.
            let names = Dictionary(surnamePeople.enumerated().map { ($1.person.name, $0) }, uniquingKeysWith: min)
            func creditOrder(_ item: MediaItem) -> (Int, Int)? {
                let known = MediaSearchPage.creditWorkID(item).flatMap { featured[$0] }
                let listed = item.people.compactMap { names[$0.name] }.min()
                guard let person = [known, listed].compactMap({ $0 }).min() else { return nil }
                return (person, known == person ? 0 : 1)
            }
            let localIDs = Set(library.map(\.stablePresentationID))
            let ranked = query.ranked(library + requestable).map { item -> (MediaItem, (Int, Int, Int)) in
                if query.matchesWholeDisplayTitle(item) { return (item, (0, 0, 0)) }
                if let (person, evidence) = creditOrder(item) {
                    return (item, (localIDs.contains(item.stablePresentationID) ? 1 : 2, person, evidence))
                }
                return (item, (3, 0, 0))
            }.sorted { $0.1 < $1.1 }
            all = capped(ranked.map(\.0))
            top = all
        } else {
            all = capped(query.ranked(library, includingDiscovery: requestable))
            top = all
        }
        guard !all.isEmpty || !people.isEmpty || !music.isEmpty else { return [] }
        var seen = Set<String>()
        let term = MusicIdentity.normalize(query.text)
        let phrase = " " + term + " "
        func rank(_ name: String, artist: String? = nil) -> Int {
            guard !term.isEmpty else { return 4 }
            let title = MusicIdentity.normalize(name)
            if title == term { return 0 }
            if let artist, !title.isEmpty, term.count > title.count,
               term.hasPrefix(title + " ") || term.hasSuffix(" " + title) {
                let performer = MusicIdentity.normalize(artist)
                if term == title + " " + performer || term == performer + " " + title { return 0 }
            }
            if title.hasPrefix(term) { return 1 }
            if (" " + title + " ").contains(phrase) { return 2 }
            return title.contains(term) ? 3 : 4
        }
        func musicRank(_ hit: MusicSearchHit) -> Int {
            switch hit {
            case .album(let album): rank(album.title, artist: album.artistName)
            case .track(let track): rank(track.title, artist: track.artistName)
            case .artist, .playlist: rank(hit.title)
            }
        }
        let matches = music.filter { seen.insert($0.id).inserted }
            .map { (hit: $0, rank: musicRank($0)) }
            .sorted { $0.rank < $1.rank }
        let ranked = matches.map(\.hit)
        // Ties stay with video, including original titles and explicit year matches.
        let leads = matches.first.map { best in
            !top.contains { rank($0.title) <= best.rank || query.matchesWholeDisplayTitle($0) }
        } ?? false
        let mixed = !all.isEmpty || !people.isEmpty
        var result = [SearchSection(kind: .topResults, items: top, people: people,
                                    music: ranked, musicLeads: leads)]
        let cast = SearchSection(kind: .castAndCrew, items: [], people: people)
        if personSearch { result.append(cast) }
        result += sections(from: all)
        if mixed, !ranked.isEmpty {
            let index = result.firstIndex { $0.kind == .episodes || $0.kind == .other } ?? result.endIndex
            result.insert(SearchSection(kind: .music, items: [], music: ranked), at: index)
        }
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
