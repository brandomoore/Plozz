import Foundation

public struct WatchTargetExpansion: Sendable, Equatable {
    public var targets: [WatchMutationTarget]
    public var inconclusiveAccountIDs: [String]

    public init(targets: [WatchMutationTarget] = [], inconclusiveAccountIDs: [String] = []) {
        self.targets = targets
        self.inconclusiveAccountIDs = inconclusiveAccountIDs
    }

    public static let none = WatchTargetExpansion()

    public var isConclusive: Bool { inconclusiveAccountIDs.isEmpty }
}

public enum EpisodeTwinResolver {
    /// For both search and child enumeration, nil means the probe failed and needs retrying. An
    /// empty array means the probe succeeded and found nothing.
    public static func resolve(
        originSeries: MediaItem,
        seasonNumber: Int,
        episodeNumber: Int,
        otherAccountIDs: [String],
        searchSeries: @Sendable @escaping (_ accountID: String, _ query: String) async -> [MediaItem]?,
        children: @Sendable @escaping (_ accountID: String, _ containerID: String) async -> [MediaItem]?,
        providerKind: @Sendable @escaping (_ accountID: String) -> ProviderKind? = { _ in nil }
    ) async -> WatchTargetExpansion {
        let originIdentities = Set(MediaItemIdentity.identities(for: originSeries))
        let queries = CrossServerSourceResolver.searchQueries(for: originSeries)
        guard !originIdentities.isEmpty, !queries.isEmpty, !otherAccountIDs.isEmpty else {
            return .none
        }

        let results: [(target: WatchMutationTarget?, inconclusive: String?)] =
            await withTaskGroup(of: (target: WatchMutationTarget?, inconclusive: String?).self) { group in
                for accountID in otherAccountIDs {
                    group.addTask {
                        await resolveAccount(
                            accountID: accountID,
                            originIdentities: originIdentities,
                            queries: queries,
                            seasonNumber: seasonNumber,
                            episodeNumber: episodeNumber,
                            searchSeries: searchSeries,
                            children: children,
                            providerKind: providerKind
                        )
                    }
                }
                var collected: [(target: WatchMutationTarget?, inconclusive: String?)] = []
                for await result in group { collected.append(result) }
                return collected
            }

        var targets: [WatchMutationTarget] = []
        var seen = Set<String>()
        var inconclusive: [String] = []
        for result in results {
            if let target = result.target, seen.insert(target.id).inserted {
                targets.append(target)
            }
            if let account = result.inconclusive {
                inconclusive.append(account)
            }
        }
        return WatchTargetExpansion(targets: targets, inconclusiveAccountIDs: inconclusive)
    }

    private static func resolveAccount(
        accountID: String,
        originIdentities: Set<MediaIdentity>,
        queries: [String],
        seasonNumber: Int,
        episodeNumber: Int,
        searchSeries: @Sendable (_ accountID: String, _ query: String) async -> [MediaItem]?,
        children: @Sendable (_ accountID: String, _ containerID: String) async -> [MediaItem]?,
        providerKind: @Sendable (_ accountID: String) -> ProviderKind?
    ) async -> (target: WatchMutationTarget?, inconclusive: String?) {
        var anySearchSucceeded = false
        var matchedSeries: [MediaItem] = []
        var seenSeries = Set<String>()
        for query in queries {
            guard let hits = await searchSeries(accountID, query) else { continue }
            anySearchSucceeded = true
            for hit in hits where hit.kind == .series && seenSeries.insert(hit.id).inserted {
                if !originIdentities.isDisjoint(with: Set(MediaItemIdentity.identities(for: hit))) {
                    matchedSeries.append(hit)
                }
            }
        }
        guard anySearchSucceeded else { return (nil, accountID) }
        guard !matchedSeries.isEmpty else { return (nil, nil) }

        var episodeIDs = Set<String>()
        var enumerationFailed = false
        for series in matchedSeries {
            switch await episodeID(
                accountID: accountID,
                seriesID: series.id,
                seasonNumber: seasonNumber,
                episodeNumber: episodeNumber,
                children: children
            ) {
            case .failed:
                enumerationFailed = true
            case .resolved(let ids):
                episodeIDs.formUnion(ids)
            }
        }

        if episodeIDs.count == 1, let only = episodeIDs.first {
            return (WatchMutationTarget(accountID: accountID, itemID: only, providerKind: providerKind(accountID)), nil)
        }
        if episodeIDs.count > 1 {
            return (nil, nil)
        }
        return (nil, enumerationFailed ? accountID : nil)
    }

    private enum EpisodeLookup {
        case failed
        case resolved([String])
    }

    private static func episodeID(
        accountID: String,
        seriesID: String,
        seasonNumber: Int,
        episodeNumber: Int,
        children: @Sendable (_ accountID: String, _ containerID: String) async -> [MediaItem]?
    ) async -> EpisodeLookup {
        guard let topLevel = await children(accountID, seriesID) else { return .failed }

        var matches = topLevel
            .filter { $0.kind == .episode && $0.seasonNumber == seasonNumber && $0.episodeNumber == episodeNumber }
            .map(\.id)

        let seasons = topLevel.filter { $0.kind == .season && $0.seasonNumber == seasonNumber }
        var anyFailure = false
        for season in seasons {
            guard let episodes = await children(accountID, season.id) else { anyFailure = true; continue }
            for episode in episodes
            where episode.kind == .episode && episode.seasonNumber == seasonNumber && episode.episodeNumber == episodeNumber {
                matches.append(episode.id)
            }
        }

        let unique = Array(Set(matches))
        if unique.isEmpty && anyFailure { return .failed }
        return .resolved(unique)
    }
}
