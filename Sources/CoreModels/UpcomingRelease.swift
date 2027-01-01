import Foundation

public enum UpcomingInterest: String, CaseIterable, Codable, Hashable, Sendable {
    case watching, watchlist, requested

    public var title: LocalizedStringResource {
        switch self {
        case .watching: "Watching"
        case .watchlist: "Watchlist"
        case .requested: "Requested"
        }
    }
}

public enum UpcomingReleaseKind: String, CaseIterable, Codable, Hashable, Sendable {
    case episode, digital
}

public enum UpcomingHomeCategory: String, CaseIterable, Codable, Sendable {
    case movies, seriesPremieres, seasonPremieres, otherEpisodes

    public static let all = Set(allCases)

    public var title: LocalizedStringResource {
        switch self {
        case .movies: "Movies"
        case .seriesPremieres: "Series premieres"
        case .seasonPremieres: "Season premieres"
        case .otherEpisodes: "Other episodes"
        }
    }
}

public struct UpcomingRelease: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let titleKey: String
    public var item: MediaItem
    public let date: Date
    public let datePrecision: AirDatePrecision
    public let kind: UpcomingReleaseKind
    public var interests: Set<UpcomingInterest>
    public let episodes: [UpcomingEpisode]
    public let regionCode: String?
    private var excludedHomeNumbers: Set<Int>?
    fileprivate var linkedTitleKeys: Set<String>?

    package var titleKeys: Set<String> { linkedTitleKeys ?? [titleKey] }

    package func isHidden(by hidden: Set<String>) -> Bool {
        hidden.contains(titleKey) || linkedTitleKeys?.isDisjoint(with: hidden) == false
    }

    public init(
        id: String, titleKey: String, item: MediaItem, date: Date,
        datePrecision: AirDatePrecision, kind: UpcomingReleaseKind,
        interests: Set<UpcomingInterest>, episodes: [UpcomingEpisode] = [],
        regionCode: String? = nil
    ) {
        self.id = id
        self.titleKey = titleKey
        self.item = item
        self.date = date
        self.datePrecision = datePrecision
        self.kind = kind
        self.interests = interests
        self.episodes = episodes
        self.regionCode = regionCode
    }

    var homeCategory: UpcomingHomeCategory {
        if kind == .digital { return .movies }
        if episodes.contains(where: { $0.absoluteEpisodeNumber == 1 || ($0.seasonNumber == 1 && $0.episodeNumber == 1) }) {
            return .seriesPremieres
        }
        return episodes.contains { $0.episodeNumber == 1 } ? .seasonPremieres : .otherEpisodes
    }

    public mutating func excludeFromHome(_ presence: EpisodePresenceIndex) {
        let numbers = episodes.compactMap { episode in
            presence.presentItem(for: episode) == nil ? nil : episode.episodeNumber ?? episode.absoluteEpisodeNumber
        }
        if !numbers.isEmpty { excludedHomeNumbers = Set(numbers) }
    }

    public mutating func retainHomeExclusions(from other: Self) {
        guard id == other.id, let numbers = other.excludedHomeNumbers else { return }
        excludedHomeNumbers = (excludedHomeNumbers ?? []).union(numbers)
    }

    fileprivate func homeRelease(now: Date, counts: inout LibraryDiagnosticJournal.ReleaseCounts) -> Self? {
        guard kind == .episode, !episodes.isEmpty else { return self }
        var present = false
        let remaining = episodes.filter { episode in
            if episode.datePrecision == .dateAndTime, episode.airDate <= now { return false }
            guard let number = episode.episodeNumber ?? episode.absoluteEpisodeNumber else { return true }
            if excludedHomeNumbers?.contains(number) == true { present = true; return false }
            return true
        }
        guard let first = remaining.first else {
            if present { counts.alreadyPresent += 1 }
            else { counts.past += 1 }
            return nil
        }
        guard remaining.count != episodes.count else { return self }
        var trimmed = Self(
            id: id, titleKey: titleKey, item: item, date: first.airDate,
            datePrecision: remaining.count == 1 ? first.datePrecision : .dateOnly,
            kind: kind, interests: interests, episodes: remaining, regionCode: regionCode
        )
        trimmed.linkedTitleKeys = linkedTitleKeys
        return trimmed
    }

    public var subtitle: LocalizedStringResource? {
        guard kind == .episode else { return nil }
        if let season = episodes.first?.seasonNumber {
            if episodes.count > 1 {
                return LocalizedStringResource(
                    "Season \(season) · \(episodes.count) episodes",
                    comment: "Upcoming release subtitle. First number is the season index; second is the count of episodes released together. Pluralize the episode count, not the season index."
                )
            }
            if let number = episodes.first?.episodeNumber {
                return LocalizedStringResource(
                    "Season \(season) · Episode \(number)",
                    comment: "Upcoming release subtitle identifying one episode. Both numbers are indices, not counts."
                )
            }
            return "Season \(season)"
        }
        if episodes.count > 1 {
            return LocalizedStringResource(
                "\(episodes.count) episodes",
                comment: "Count of episodes released together on one day in Upcoming."
            )
        }
        if let number = episodes.first?.episodeNumber ?? episodes.first?.absoluteEpisodeNumber {
            return "Episode \(number)"
        }
        return "New episode"
    }

    public var posterSubtitle: LocalizedStringResource? {
        if kind == .episode, episodes.count == 1, let episode = episodes.first {
            if episode.absoluteEpisodeNumber == 1 || (episode.episodeNumber == 1 && episode.seasonNumber == 1) {
                return "Series premiere"
            }
            if episode.episodeNumber == 1 {
                if let season = episode.seasonNumber, season > 1 { return "Season \(season) premiere" }
                if episode.seasonNumber == nil { return "Premiere" }
            }
        }
        guard kind == .episode, let season = episodes.first?.seasonNumber else { return subtitle }
        if episodes.count > 1 {
            return LocalizedStringResource(
                "S\(season) · \(episodes.count) episodes",
                comment: "Compact Upcoming poster subtitle. S abbreviates Season; first number is its index. Second number counts episodes released together and needs plural forms."
            )
        }
        if let number = episodes.first?.episodeNumber {
            return LocalizedStringResource(
                "S\(season) · E\(number)",
                comment: "Compact Upcoming poster subtitle identifying one episode. S abbreviates Season and E abbreviates Episode; both numbers are indices, not counts."
            )
        }
        return subtitle
    }

    public var isOpeningBatch: Bool {
        episodes.count > 1 && episodes.compactMap { $0.episodeNumber ?? $0.absoluteEpisodeNumber }.sorted() == Array(1...episodes.count)
    }

    public var cardCue: LocalizedStringResource {
        if isOpeningBatch {
            return "First \(episodes.count) episodes"
        }
        return posterSubtitle ?? "Digital"
    }

    public static func titleKey(for item: MediaItem) -> String {
        for case .external(let source, let value) in MediaItemIdentity.identities(for: item) {
            return "\(item.kind.rawValue)|\(source)|\(value)"
        }
        return "\(item.kind.rawValue)|\(item.stablePresentationID)"
    }
}

public struct UpcomingFilters: Equatable, Codable, Sendable {
    public enum MediaType: String, CaseIterable, Codable, Sendable {
        case all, shows, movies

        public var title: LocalizedStringResource {
            switch self {
            case .all: "All"
            case .shows: "Shows"
            case .movies: "Movies"
            }
        }
    }

    public var mediaType: MediaType = .all
    public var interests = Set(UpcomingInterest.allCases)
    public var premieresOnly = false
    public var hideWatchedMovies = false

    public init() {}

    public func includes(_ release: UpcomingRelease) -> Bool {
        guard !interests.isDisjoint(with: release.interests) else { return false }
        if mediaType == .shows && release.kind != .episode { return false }
        if mediaType == .movies && release.kind == .episode { return false }
        if hideWatchedMovies && release.item.kind == .movie && release.item.isPlayed { return false }
        return !premieresOnly || release.homeCategory != .otherEpisodes
    }
}

public enum UpcomingReleaseBuilder {
    public static func merging(_ releases: [UpcomingRelease]) -> [UpcomingRelease] {
        var merged: [String: UpcomingRelease] = [:]
        var batches: [Int: String] = [:]
        for release in releases where release.episodes.count > 1 {
            for episode in release.episodes {
                if let airing = episode.aniListAiringID { batches[airing] = release.id }
            }
        }
        var broadcastKeys: [String: String] = [:]
        for release in releases where release.episodes.count == 1 {
            if let airing = release.episodes.first?.aniListAiringID {
                broadcastKeys[release.id] = batches[airing] ?? "anilist-airing:\(airing)"
            }
        }
        var linked: [String: Set<String>] = [:]
        for release in releases {
            let key = release.kind == .digital ? "\(release.titleKey)|digital" : broadcastKeys[release.id] ?? release.id
            if var existing = merged[key] {
                let preferWatching = !existing.interests.contains(.watching) && release.interests.contains(.watching)
                if release.kind == .episode, release.id != existing.id {
                    let keys = existing.titleKeys.union(release.titleKeys)
                    for title in keys { linked[title, default: []].formUnion(keys) }
                    let preferIncoming = release.episodes.count > existing.episodes.count
                        || (release.episodes.count == existing.episodes.count && preferWatching)
                    var batch = preferIncoming ? release : existing
                    batch.interests = existing.interests.union(release.interests)
                    batch.linkedTitleKeys = keys
                    merged[key] = batch
                    continue
                }
                if preferWatching {
                    existing.item = release.item
                }
                if let keys = release.linkedTitleKeys {
                    existing.linkedTitleKeys = existing.titleKeys.union(keys)
                }
                existing.interests.formUnion(release.interests)
                existing.retainHomeExclusions(from: release)
                merged[key] = existing
            } else {
                merged[key] = release
            }
        }
        if !linked.isEmpty {
            for (key, release) in merged {
                if let keys = linked[release.titleKey] {
                    merged[key]?.linkedTitleKeys = release.titleKeys.union(keys)
                }
            }
        }
        return merged.values.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
    }

    public static func episodes(
        _ episodes: [UpcomingEpisode], for item: MediaItem,
        interests: Set<UpcomingInterest> = [.watching],
        calendar: Calendar = .current
    ) -> [UpcomingRelease] {
        let titleKey = UpcomingRelease.titleKey(for: item)
        var seen = Set<String>()
        let unique = episodes.sorted { $0.refreshedAt > $1.refreshedAt }.filter {
            let numbered = $0.episodeNumber != nil || $0.absoluteEpisodeNumber != nil
            let key = [
                $0.seasonNumber.map(String.init) ?? "",
                $0.episodeNumber.map(String.init) ?? "",
                $0.absoluteEpisodeNumber.map(String.init) ?? "",
                numbered ? "" : String($0.airDate.timeIntervalSince1970),
            ].joined(separator: "|")
            return seen.insert(key).inserted
        }
        let groups = Dictionary(grouping: unique) {
            "\(calendar.startOfDay(for: $0.airDate).timeIntervalSince1970)|\($0.seasonNumber.map(String.init) ?? "absolute")"
        }
        return groups.map { key, values in
            let ordered = values.sorted {
                if $0.airDate != $1.airDate { return $0.airDate < $1.airDate }
                return ($0.episodeNumber ?? $0.absoluteEpisodeNumber ?? 0)
                    < ($1.episodeNumber ?? $1.absoluteEpisodeNumber ?? 0)
            }
            let first = ordered[0]
            return UpcomingRelease(
                id: "\(titleKey)|episodes|\(key)", titleKey: titleKey, item: item,
                date: first.airDate,
                datePrecision: ordered.count == 1 ? first.datePrecision : .dateOnly,
                kind: .episode, interests: interests, episodes: ordered
            )
        }.sorted { $0.date < $1.date }
    }

    public static func movies(
        _ events: [TitleReleaseEvent], for item: MediaItem,
        interests: Set<UpcomingInterest>, regionCode: String,
        calendar: Calendar = .current
    ) -> [UpcomingRelease] {
        guard
            let event = events.filter({
                $0.kind == .digital && $0.regionCode.caseInsensitiveCompare(regionCode) == .orderedSame
            }).min(by: { $0.date < $1.date })
        else { return [] }
        let titleKey = UpcomingRelease.titleKey(for: item)
        let key =
            "\(titleKey)|digital|\(regionCode.uppercased())|\(calendar.startOfDay(for: event.date).timeIntervalSince1970)"
        return [
            UpcomingRelease(
                id: key, titleKey: titleKey, item: item, date: event.date,
                datePrecision: .dateOnly, kind: .digital, interests: interests,
                regionCode: regionCode.uppercased()
            )
        ]
    }

}

public struct UpcomingHomeReleases: Sendable {
    private let candidates: [UpcomingRelease]
    private let limit: Int
    package var counts: LibraryDiagnosticJournal.ReleaseCounts

    public var upcoming: [UpcomingRelease] { releases(including: UpcomingHomeCategory.all) }
    public var comingSoon: [UpcomingRelease] { releases(including: [.movies, .seriesPremieres, .seasonPremieres]) }

    public func sourceItems(for kind: HomeGlobalRow, visibility: HomeLibraryVisibility) -> [MediaItem] {
        switch kind {
        case .comingSoon: comingSoon.map(\.item)
        case .upcoming: releases(including: visibility.upcomingCategories(for: .global(.upcoming))).map(\.item)
        default: []
        }
    }

    public init(
        _ releases: [UpcomingRelease], hiddenTitles: Set<String> = [],
        continuingEpisodes: [MediaItem] = [],
        now: Date = Date(), calendar: Calendar = .current, limit: Int = 20
    ) {
        self.limit = limit
        let today = calendar.startOfDay(for: now)
        var seenTitles = Set<String>()
        var counts = LibraryDiagnosticJournal.ReleaseCounts()
        let continuing = ContinuingSeries(episodes: continuingEpisodes)
        let eligible = releases.compactMap { release -> UpcomingRelease? in
            guard release.date >= today else { counts.past += 1; return nil }
            guard !release.isHidden(by: hiddenTitles) else { counts.hidden += 1; return nil }
            guard !continuing.contains(release.item) else { counts.continuing += 1; return nil }
            return release.homeRelease(now: now, counts: &counts)
        }
        candidates = eligible.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }.filter { release in
            let isNext = seenTitles.insert(release.titleKey).inserted
            return isNext || release.homeCategory != .otherEpisodes
        }
        counts.duplicate = eligible.count - candidates.count
        counts.remaining = candidates.count
        self.counts = counts
    }

    public func releases(including categories: Set<UpcomingHomeCategory>) -> [UpcomingRelease] {
        guard limit > 0, !categories.isEmpty else { return [] }
        var result: [UpcomingRelease] = [], seen = Set<String>()
        for release in candidates where categories.contains(release.homeCategory) && seen.insert(release.titleKey).inserted {
            result.append(release)
            if result.count == limit { break }
        }
        return result
    }

    public func nextEpisodeBoundary(
        after now: Date, including categories: Set<UpcomingHomeCategory>, calendar: Calendar = .current
    ) -> Date? {
        let visible = releases(including: categories)
        return visible.flatMap(\.episodes).compactMap { episode -> Date? in
            if episode.datePrecision == .dateAndTime { return episode.airDate > now ? episode.airDate : nil }
            guard let day = calendar.dateInterval(of: .day, for: episode.airDate) else { return nil }
            return day.start > now ? day.start : day.end > now ? day.end : nil
        }.min()
    }

    private struct ContinuingSeries {
        var sources = Set<MediaItemSourceIdentity>()
        var parentsByID: [MediaIdentity: [[MediaIdentity]]] = [:]

        init(episodes: [MediaItem]) {
            for episode in episodes where episode.kind == .episode && episode.locallyValidatedPlayableSource {
                if let account = episode.sourceAccountID, let parent = episode.seriesID {
                    sources.insert(.init(accountID: account, itemID: parent))
                }
                let ids = MediaItemIdentity.seriesIdentities(for: episode)
                for id in ids { parentsByID[id, default: []].append(ids) }
            }
        }

        func contains(_ series: MediaItem) -> Bool {
            guard series.kind == .series else { return false }
            if let account = series.sourceAccountID, sources.contains(.init(accountID: account, itemID: series.id)) {
                return true
            }
            if series.sources.contains(where: {
                $0.kind == .series && sources.contains(.init(accountID: $0.accountID, itemID: $0.itemID))
            }) { return true }
            guard !parentsByID.isEmpty else { return false }
            let ids = MediaItemIdentity.identities(for: series)
            return ids.contains { id in
                parentsByID[id]?.contains { !MediaItemIdentity.externalIdentitiesConflict(ids, $0) } == true
            }
        }
    }
}
