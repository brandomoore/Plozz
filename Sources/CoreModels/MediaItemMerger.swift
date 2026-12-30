import Foundation

public struct SourceServerInfo: Sendable, Hashable {
    public var providerKind: ProviderKind?
    public var serverName: String?
    public var accountName: String?
    public var serverID: String?
    public var locality: SourceLocality?

    public init(
        providerKind: ProviderKind? = nil,
        serverName: String? = nil,
        accountName: String? = nil,
        serverID: String? = nil,
        locality: SourceLocality? = nil
    ) {
        self.providerKind = providerKind
        self.serverName = serverName
        self.accountName = accountName
        self.serverID = serverID
        self.locality = locality
    }
}

public struct UnifiedWatchState: Sendable, Hashable {
    public var resumePosition: TimeInterval?
    public var playedPercentage: Double?
    public var unwatchedEpisodeCount: Int?
    public var isPlayed: Bool
    public var lastPlayedAt: Date?

    public init(
        resumePosition: TimeInterval?, playedPercentage: Double?, isPlayed: Bool, lastPlayedAt: Date?,
        unwatchedEpisodeCount: Int? = nil
    ) {
        self.resumePosition = resumePosition
        self.playedPercentage = playedPercentage
        self.isPlayed = isPlayed
        self.lastPlayedAt = lastPlayedAt
        self.unwatchedEpisodeCount = unwatchedEpisodeCount
    }
}

public enum MediaItemMerger {
    static func richestMember(of duplicates: [MediaItem]) -> MediaItem {
        guard duplicates.count > 1 else { return duplicates[0] }
        var best = duplicates[0]
        var bestRank = displayRichness(of: best)
        for member in duplicates.dropFirst() {
            let rank = displayRichness(of: member)
            if rank > bestRank {
                best = member
                bestRank = rank
            }
        }
        return best
    }

    private static func displayRichness(of item: MediaItem) -> Int {
        let backend = (item.sources.first { $0.accountID == item.sourceAccountID }?.providerKind)
            .map(\.metadataRichnessRank) ?? 1
        return backend * 2 + (item.cast.isEmpty ? 0 : 1)
    }

    public static func merge(
        _ items: [MediaItem],
        serverInfo: (String) -> SourceServerInfo? = { _ in nil },
        identitySources: (MediaItem) -> [MediaSourceRef] = { _ in [] }
    ) -> [MediaItem] {
        guard !items.isEmpty else { return items }
        var items = items
        var loadedByRef: [String: [Int]] = [:]
        for index in items.indices {
            guard let account = items[index].sourceAccountID else { continue }
            loadedByRef["\(account):\(items[index].id)", default: []].append(index)
        }
        for index in items.indices {
            guard let account = items[index].sourceAccountID else { continue }
            let ownID = "\(account):\(items[index].id)"
            for ref in items[index].sources where ref.id != ownID {
                for owner in loadedByRef[ref.id] ?? []
                    where plausiblyContradicts(items[index], items[owner]) {
                    items[index].rejectedSourceIDs.insert(ref.id)
                    items[owner].rejectedSourceIDs.insert(ownID)
                }
            }
        }

        var parent = Array(items.indices)

        func find(_ index: Int) -> Int {
            var root = index
            while parent[root] != root { root = parent[root] }
            var node = index
            while parent[node] != node {
                let next = parent[node]
                parent[node] = root
                node = next
            }
            return root
        }

        func union(_ a: Int, _ b: Int) {
            let rootA = find(a)
            let rootB = find(b)
            guard rootA != rootB else { return }
            if rootA < rootB { parent[rootB] = rootA } else { parent[rootA] = rootB }
        }

        // An unknown kind must not act as a wildcard: it could bridge a movie and a series
        // that share a TMDb number.
        var seen: [KindScopedIdentity: Int] = [:]
        for index in items.indices {
            let kind = items[index].kind
            for identity in MediaItemIdentity.identities(for: items[index]) {
                let key = KindScopedIdentity(identity: identity, kind: kind)
                if let existing = seen[key] {
                    union(existing, index)
                } else {
                    seen[key] = index
                }
            }
        }

        var seenServerItem: [String: Int] = [:]
        for index in items.indices {
            let item = items[index]
            let scope = item.kind == .collection
                ? item.sourceAccountID
                : item.sourceAccountID.flatMap { serverInfo($0)?.serverID } ?? item.sourceAccountID
            guard let scope else { continue }
            let key = "\(scope)\u{1F}\(item.kind.rawValue)\u{1F}\(item.id)"
            if let existing = seenServerItem[key] {
                union(existing, index)
            } else {
                seenServerItem[key] = index
            }
        }

        var ownerByRef: [String: Int] = [:]
        for index in items.indices {
            guard let accountID = items[index].sourceAccountID else { continue }
            ownerByRef["\(accountID):\(items[index].id)"] = index
        }
        if !ownerByRef.isEmpty {
            for index in items.indices {
                guard items[index].kind != .collection else { continue }
                for ref in identitySources(items[index]) {
                    guard let owner = ownerByRef["\(ref.accountID):\(ref.itemID)"], owner != index else { continue }
                    guard items[owner].kind == items[index].kind else { continue }
                    union(index, owner)
                }
            }
        }

        var episodesBySlot: [String: [Int]] = [:]
        var identityLessEpisodes: Set<Int> = []
        for index in items.indices {
            let item = items[index]
            guard item.kind == .episode,
                  let season = item.seasonNumber,
                  let number = item.episodeNumber,
                  normalizedSeriesTitle(for: item) != nil else { continue }
            if MediaItemIdentity.identities(for: item).isEmpty {
                identityLessEpisodes.insert(index)
            }
            episodesBySlot["s\(season)e\(number)", default: []].append(index)
        }
        for slot in episodesBySlot.keys.sorted() {
            let group = episodesBySlot[slot] ?? []
            let orphans = group.filter { identityLessEpisodes.contains($0) }
            guard !orphans.isEmpty else { continue }
            let identified = group.filter { !identityLessEpisodes.contains($0) }
            for orphan in orphans {
                guard let title = normalizedSeriesTitle(for: items[orphan]) else { continue }
                func namesTheSameShow(_ index: Int) -> Bool {
                    guard let other = normalizedSeriesTitle(for: items[index]) else { return false }
                    return MediaItemIdentity.normalizedTitlesCompatible(title, other)
                }
                for other in orphans where other != orphan && namesTheSameShow(other) {
                    union(orphan, other)
                }
                let candidates = identified.filter(namesTheSameShow)
                guard let anchor = candidates.first,
                      Set(candidates.map { find($0) }).count == 1 else { continue }
                union(anchor, orphan)
            }
        }

        var membersByRoot: [Int: [Int]] = [:]
        for index in items.indices {
            membersByRoot[find(index), default: []].append(index)
        }

        var output: [MediaItem] = []
        var emitted = Set<Int>()
        for index in items.indices {
            let root = find(index)
            guard emitted.insert(root).inserted else { continue }
            let members = membersByRoot[root] ?? [index]
            for group in refineComponent(members.map { items[$0] }) {
                let groupSourceIDs = Set(group.compactMap { item in
                    item.sourceAccountID.map { "\($0):\(item.id)" }
                })
                let rejected = Set(members.compactMap { index in
                    items[index].sourceAccountID.map { "\($0):\(items[index].id)" }
                }).subtracting(groupSourceIDs)
                output.append(mergeGroup(
                    group,
                    serverInfo: serverInfo,
                    identitySources: identitySources,
                    rejectedSourceIDs: rejected
                ))
            }
        }
        return output
    }

    public static func normalizedSeriesTitle(for item: MediaItem) -> String? {
        guard item.kind == .episode, let series = item.parentTitle else { return nil }
        var normalized = MediaItemIdentity.normalizedTitle(series)
        if let separator = normalized.lastIndex(of: " ") {
            let trailing = normalized[normalized.index(after: separator)...]
            if trailing.count == 4, trailing.allSatisfy(\.isNumber),
               let year = Int(trailing), (1900...2999).contains(year) {
                normalized = String(normalized[..<separator])
            }
        }
        return normalized.isEmpty ? nil : normalized
    }

    public static func episodeTitleKey(for item: MediaItem) -> String? {
        guard let season = item.seasonNumber,
              let episode = item.episodeNumber,
              let series = normalizedSeriesTitle(for: item) else { return nil }
        return "\(series)\u{1F}s\(season)e\(episode)"
    }

    static func refineComponent(_ members: [MediaItem]) -> [[MediaItem]] {
        guard members.count > 1 else { return [members] }
        var groups: [[MediaItem]] = []
        for member in members {
            if let idx = groups.firstIndex(where: { group in
                !group.contains(where: { plausiblyContradicts($0, member) })
            }) {
                groups[idx].append(member)
            } else {
                groups.append([member])
            }
        }
        return groups
    }

    public static func plausiblyContradicts(_ a: MediaItem, _ b: MediaItem) -> Bool {
        guard a.kind == b.kind else { return false }
        if let account = a.sourceAccountID, b.rejectedSourceIDs.contains("\(account):\(a.id)") { return true }
        if let account = b.sourceAccountID, a.rejectedSourceIDs.contains("\(account):\(b.id)") { return true }
        return MediaItemIdentity.externalIdentitiesConflict(
            MediaItemIdentity.identities(for: a),
            MediaItemIdentity.identities(for: b)
        ) || MediaItemIdentity.titlesPlausiblyContradict(
            titleA: a.title,
            yearA: a.productionYear,
            kindA: a.kind,
            titleB: b.title,
            yearB: b.productionYear,
            kindB: b.kind
        )
    }

    public static func rejectionsIncludingDependentSources(
        _ rejected: Set<String>,
        for item: MediaItem,
        identitySources: (MediaItem) -> [MediaSourceRef]
    ) -> Set<String> {
        guard !rejected.isEmpty else { return rejected }
        var probe = item
        probe.rejectedSourceIDs.subtract(rejected)
        let before = Set(identitySources(probe).map(\.id))
        probe.rejectedSourceIDs.formUnion(rejected)
        let after = Set(identitySources(probe).map(\.id))
        return rejected.union(before.subtracting(after))
    }

    static func titlesCompatible(_ a: String, _ b: String) -> Bool {
        MediaItemIdentity.normalizedTitlesCompatible(a, b)
    }

    public static func mergeGroup(
        _ duplicates: [MediaItem],
        serverInfo: (String) -> SourceServerInfo? = { _ in nil },
        identitySources: (MediaItem) -> [MediaSourceRef] = { _ in [] },
        rejectedSourceIDs: Set<String> = []
    ) -> MediaItem {
        guard !duplicates.isEmpty else {
            preconditionFailure("mergeGroup requires at least one item")
        }
        var primary = richestMember(of: duplicates)
        if primary.kind == .collection {
            primary.additionalSourceAccountIDs = []
            primary.sources = primary.sources.filter {
                $0.accountID == primary.sourceAccountID && $0.itemID == primary.id
            }
            return primary
        }
        primary.isMergedTitle = true
        primary.editionOpeningSource = nil

        // The richest member alone can lack an ID that disqualifies an indexed source,
        // letting a rejected copy back into the group.
        var providerIDs = primary.providerIDs
        for duplicate in duplicates {
            for (key, value) in duplicate.providerIDs where providerIDs[key] == nil {
                providerIDs[key] = value
            }
        }
        primary.providerIDs = providerIDs

        let memberSelfIDs = Set(duplicates.compactMap { member in
            member.sourceAccountID.map { "\($0):\(member.id)" }
        })
        var rejected = duplicates.reduce(into: rejectedSourceIDs) {
            $0.formUnion($1.rejectedSourceIDs)
        }
        rejected = rejectionsIncludingDependentSources(rejected, for: primary, identitySources: identitySources)
        rejected.subtract(memberSelfIDs)
        primary.rejectedSourceIDs = rejected
        let indexed = identitySources(primary)
        func accepts(_ ref: MediaSourceRef) -> Bool {
            !rejected.contains(ref.id)
        }
        let indexSources = indexed.filter(accepts)
        guard duplicates.count > 1 || !indexSources.isEmpty else {
            let cleaned = MediaSourceRef.retainingKindCompatible(
                primary.sources, itemKind: primary.kind, selfIDs: memberSelfIDs
            ).filter(accepts)
            if cleaned.count != primary.sources.count { primary.sources = cleaned }
            return primary
        }

        var sources: [MediaSourceRef] = []
        var seenSourceIDs = Set<String>()
        func appendSource(_ ref: MediaSourceRef) {
            guard accepts(ref), seenSourceIDs.insert(ref.id).inserted else { return }
            sources.append(ref)
        }
        // The playback picker defaults to the first source, and the selector favors earlier
        // sources on ties.
        let orderedMembers = [primary] + duplicates.filter {
            !($0.id == primary.id && $0.sourceAccountID == primary.sourceAccountID)
        }
        for duplicate in orderedMembers {
            let contributed: [MediaSourceRef]
            if !duplicate.locallyValidatedPlayableSource {
                contributed = []
            } else {
                contributed = duplicate.sources.isEmpty
                    ? [selfSource(
                        for: duplicate,
                        serverInfo: serverInfo
                      )].compactMap { $0 }
                    : MediaSourceRef.retainingKindCompatible(
                        duplicate.sources,
                        itemKind: primary.kind,
                        selfIDs: memberSelfIDs
                      )
            }
            contributed.forEach(appendSource)
        }
        // Index references lack watch state, so inserting them first can displace live
        // progress from loaded rows.
        for ref in indexSources { appendSource(ref) }
        primary.sources = sources

        var alternates: [String] = []
        var seenAccounts = Set(primary.sourceAccountID.map { [$0] } ?? [])
        for accountID in sources.map(\.accountID) where !seenAccounts.contains(accountID) {
            seenAccounts.insert(accountID)
            alternates.append(accountID)
        }
        primary.additionalSourceAccountIDs = alternates

        let unified = unifiedWatchState(from: sources)
        primary.resumePosition = unified.resumePosition
        primary.playedPercentage = unified.playedPercentage
        primary.unwatchedEpisodeCount = unified.unwatchedEpisodeCount
        primary.isPlayed = unified.isPlayed
        primary.hasBeenPlayed = sources.contains(where: \.hasBeenPlayed)
            || duplicates.contains(where: \.hasBeenPlayed)
        primary.lastPlayedAt = unified.lastPlayedAt
        primary.isFavorite = sources.contains { $0.isFavorite } || primary.isFavorite
        primary.locallyValidatedPlayableSource =
            orderedMembers.contains(where: \.locallyValidatedPlayableSource)
            || !indexSources.isEmpty
        if primary.isNotInLibraryDiscovery,
           orderedMembers.contains(where: \.locallyValidatedPlayableSource) {
            primary.availability = nil
        }

        return primary
    }

    private static func selfSource(
        for item: MediaItem,
        serverInfo: (String) -> SourceServerInfo?
    ) -> MediaSourceRef? {
        guard let accountID = item.sourceAccountID else { return nil }
        guard item.locallyValidatedPlayableSource else { return nil }
        // A Plex Discover stub uses the global GUID tail as its ID, not a library ratingKey
        // that Plex Media Server can play.
        if let plexGuid = item.providerIDs["PlexGuid"],
           let guidTail = plexGuid.split(separator: "/").last.map(String.init),
           item.id == guidTail {
            return nil
        }
        let info = serverInfo(accountID)
        let versions = item.versions.isEmpty ? [MediaVersion.synthesized(from: item)] : item.versions
        return MediaSourceRef(
            accountID: accountID,
            itemID: item.id,
            libraryID: item.libraryID,
            kind: item.kind,
            providerKind: info?.providerKind,
            serverName: info?.serverName,
            accountName: info?.accountName,
            locality: info?.locality,
            versions: versions,
            edition: item.edition,
            resumePosition: item.resumePosition,
            playedPercentage: item.playedPercentage,
            unwatchedEpisodeCount: item.unwatchedEpisodeCount,
            isPlayed: item.isPlayed,
            hasBeenPlayed: item.hasBeenPlayed,
            isFavorite: item.isFavorite,
            lastPlayedAt: item.lastPlayedAt
        )
    }

    public static func unifiedWatchState(from sources: [MediaSourceRef]) -> UnifiedWatchState {
        guard !sources.isEmpty else {
            return UnifiedWatchState(resumePosition: nil, playedPercentage: nil, isPlayed: false, lastPlayedAt: nil)
        }

        let timestamped = sources.enumerated().compactMap { offset, source -> (offset: Int, source: MediaSourceRef, date: Date)? in
            source.lastPlayedAt.map { (offset, source, $0) }
        }
        if let winner = timestamped.max(by: { lhs, rhs in
            lhs.date != rhs.date ? lhs.date < rhs.date : lhs.offset > rhs.offset
        })?.source {
            return UnifiedWatchState(
                resumePosition: winner.isPlayed ? nil : winner.resumePosition,
                playedPercentage: winner.playedPercentage,
                isPlayed: winner.isPlayed,
                lastPlayedAt: winner.lastPlayedAt,
                unwatchedEpisodeCount: winner.unwatchedEpisodeCount
            )
        }

        let isPlayed = sources.contains { $0.isPlayed }
        if isPlayed {
            return UnifiedWatchState(
                resumePosition: nil, playedPercentage: 1.0, isPlayed: true, lastPlayedAt: nil,
                unwatchedEpisodeCount: sources.first(where: \.isPlayed)?.unwatchedEpisodeCount)
        }
        let mostProgressed = sources.max(by: { ($0.resumePosition ?? 0) < ($1.resumePosition ?? 0) })
        return UnifiedWatchState(
            resumePosition: mostProgressed?.resumePosition,
            playedPercentage: mostProgressed?.playedPercentage,
            isPlayed: false,
            lastPlayedAt: nil,
            unwatchedEpisodeCount: mostProgressed?.unwatchedEpisodeCount
        )
    }

    public static func playbackResumePosition(from sources: [MediaSourceRef]) -> TimeInterval? {
        guard !sources.isEmpty else { return nil }
        if unifiedWatchState(from: sources).isPlayed { return nil }
        let furthest = sources
            .filter { !$0.isPlayed }
            .compactMap(\.resumePosition)
            .max()
        guard let furthest, furthest > 0 else { return nil }
        return furthest
    }
}

public extension Array where Element == ResolvedAccount {
    func sourceServerInfo() -> [String: SourceServerInfo] {
        var map: [String: SourceServerInfo] = [:]
        for resolved in self {
            map[resolved.account.id] = SourceServerInfo(
                providerKind: resolved.account.server.provider,
                serverName: resolved.account.server.name,
                accountName: resolved.account.userName,
                serverID: resolved.account.server.id,
                locality: resolved.provider.connectionLocality
            )
        }
        return map
    }
}

struct KindScopedIdentity: Hashable {
    let identity: MediaIdentity
    let kind: MediaItemKind
}
