import Foundation

public struct CrossServerSourceResolution: Sendable {
    public var sources: [MediaSourceRef]
    public var rejectedSourceIDs: Set<String>

    public init(sources: [MediaSourceRef] = [], rejectedSourceIDs: Set<String> = []) {
        self.sources = sources
        self.rejectedSourceIDs = rejectedSourceIDs
    }
}

public enum CrossServerSourceResolver {
    public static func searchQueries(for item: MediaItem) -> [String] {
        let raw = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return [] }

        var queries: [String] = []
        func add(_ candidate: String) {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            guard !queries.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return }
            queries.append(trimmed)
        }

        add(raw)
        if let original = item.originalTitle { add(original) }
        add(MediaItemIdentity.normalizedTitle(raw))
        if let original = item.originalTitle {
            add(MediaItemIdentity.normalizedTitle(original))
        }
        return queries
    }

    /// Include the primary account in `otherAccountIDs` to find separate items for the same
    /// film on one server.
    public static func resolve(
        primary: MediaItem,
        otherAccountIDs: [String],
        search: @Sendable @escaping (_ accountID: String, _ query: String) async -> [MediaItem],
        serverInfo: (String) -> SourceServerInfo? = { _ in nil },
        identitySources: (MediaItem) -> [MediaSourceRef] = { _ in [] }
    ) async -> [MediaSourceRef] {
        await resolveWithEvidence(
            primary: primary, otherAccountIDs: otherAccountIDs, search: search,
            serverInfo: serverInfo, identitySources: identitySources
        ).sources
    }

    public static func resolveWithEvidence(
        primary: MediaItem,
        otherAccountIDs: [String],
        search: @Sendable @escaping (_ accountID: String, _ query: String) async -> [MediaItem],
        serverInfo: (String) -> SourceServerInfo? = { _ in nil },
        identitySources: (MediaItem) -> [MediaSourceRef] = { _ in [] }
    ) async -> CrossServerSourceResolution {
        func resolution(_ sources: [MediaSourceRef], rejecting rejected: Set<String> = []) -> CrossServerSourceResolution {
            let exclusions = MediaItemMerger.rejectionsIncludingDependentSources(
                primary.rejectedSourceIDs.union(rejected), for: primary, identitySources: identitySources
            )
            return CrossServerSourceResolution(
                sources: sources.filter { !exclusions.contains($0.id) },
                rejectedSourceIDs: exclusions
            )
        }
        let queries = searchQueries(for: primary)
        guard !queries.isEmpty, !otherAccountIDs.isEmpty else { return resolution(identitySources(primary)) }
        let primaryAccountID = primary.sourceAccountID
        let primaryItemID = primary.id
        let primaryIdentities = MediaItemIdentity.identities(for: primary)
        let primaryStrongIDs = Set(
            primaryIdentities.filter {
                if case .external = $0 { return true }
                return false
            }
        )

        let (hits, searchedSourceIDs): ([MediaItem], Set<String>) = await withTaskGroup(
            of: (Int, [MediaItem], Set<String>).self
        ) { group in
            for (index, accountID) in otherAccountIDs.enumerated() {
                group.addTask {
                    var seenItemIDs = Set<String>()
                    if accountID == primaryAccountID {
                        seenItemIDs.insert(primaryItemID)
                    }
                    var accountHits: [MediaItem] = []
                    var searched = Set<String>()
                    for query in queries {
                        guard !Task.isCancelled else { return (index, [], []) }
                        for hit in await search(accountID, query) {
                            if accountID != primaryAccountID || hit.id != primaryItemID {
                                searched.insert("\(accountID):\(hit.id)")
                            }
                            guard hit.kind == primary.kind,
                                  !MediaItemIdentity.externalIdentitiesConflict(
                                    primaryIdentities,
                                    MediaItemIdentity.identities(for: hit)
                                  ),
                                  seenItemIDs.insert(hit.id).inserted else { continue }
                            accountHits.append(hit.taggingSource(accountID))
                        }
                        // Movie and series IDs can overlap on TMDb and
                        // TVDb. A match of the wrong kind must not end the
                        // search.
                        if !primaryStrongIDs.isEmpty,
                           accountHits.contains(where: {
                               $0.kind == primary.kind
                                   && !primaryStrongIDs.isDisjoint(with: MediaItemIdentity.identities(for: $0))
                           }) {
                            break
                        }
                    }
                    return (index, accountHits, searched)
                }
            }
            var byIndex: [Int: [MediaItem]] = [:]
            var searched = Set<String>()
            for await (index, accountHits, accountSearched) in group {
                byIndex[index] = accountHits
                searched.formUnion(accountSearched)
            }
            var all: [MediaItem] = []
            for index in otherAccountIDs.indices { all.append(contentsOf: byIndex[index] ?? []) }
            return (all, searched)
        }
        guard !Task.isCancelled else { return resolution([]) }
        guard !hits.isEmpty else {
            var probe = primary
            probe.rejectedSourceIDs.formUnion(searchedSourceIDs)
            return resolution(identitySources(probe), rejecting: searchedSourceIDs)
        }

        let eligibleSourceIDs = Set(hits.compactMap { hit in
            hit.sourceAccountID.map { "\($0):\(hit.id)" }
        })
        let rejectedSourceIDs = primary.rejectedSourceIDs.union(searchedSourceIDs.subtracting(eligibleSourceIDs))
        let merged = MediaItemMerger.merge(
            [primary] + hits,
            serverInfo: serverInfo,
            identitySources: { item in
                var probe = item
                probe.rejectedSourceIDs.formUnion(rejectedSourceIDs)
                return identitySources(probe).filter { !rejectedSourceIDs.contains($0.id) }
            }
        )
        let accepted = merged[0]
        var sources = accepted.sources.filter { !rejectedSourceIDs.contains($0.id) }
        if let opened = sources.firstIndex(where: {
            $0.accountID == primaryAccountID && $0.itemID == primaryItemID
        }) {
            sources.insert(sources.remove(at: opened), at: 0)
        }
        return resolution(sources, rejecting: rejectedSourceIDs.union(accepted.rejectedSourceIDs))
    }
}
