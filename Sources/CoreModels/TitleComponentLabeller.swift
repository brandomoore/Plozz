import Foundation

/// A source missing a year can bridge two conflicting titles. Per-item walks are not transitive and
/// cannot define a canonical group.
public enum TitleComponentLabeller {
    public static func label(
        byIdentity: [MediaIdentity: [IndexedSource]],
        bySource: [String: [MediaIdentity]]
    ) -> [String: MediaIdentity] {
        guard !byIdentity.isEmpty else { return [:] }

        var sourcesByID: [String: IndexedSource] = [:]
        for (_, sources) in byIdentity {
            for source in sources where sourcesByID[source.id] == nil {
                sourcesByID[source.id] = source
            }
        }
        let orderedSourceIDs = sourcesByID.keys.sorted()

        var parent: [String: String] = [:]
        for id in orderedSourceIDs { parent[id] = id }

        func find(_ id: String) -> String {
            var root = id
            while let next = parent[root], next != root { root = next }
            var cursor = id
            while let next = parent[cursor], next != root {
                parent[cursor] = root
                cursor = next
            }
            return root
        }

        func union(_ lhs: String, _ rhs: String) {
            let a = find(lhs)
            let b = find(rhs)
            guard a != b else { return }
            if a < b { parent[b] = a } else { parent[a] = b }
        }

        // TMDb and TVDb can assign the same number to an unrelated movie and series, so
        // union only within one media kind.
        for identity in byIdentity.keys.sorted(by: { stableKey($0) < stableKey($1) }) {
            let sources = byIdentity[identity] ?? []
            var firstByKind: [MediaItemKind: String] = [:]
            for source in sources {
                if let anchor = firstByKind[source.kind] {
                    union(anchor, source.id)
                } else {
                    firstByKind[source.kind] = source.id
                }
            }
        }

        var membersByRoot: [String: [String]] = [:]
        for id in orderedSourceIDs {
            membersByRoot[find(id), default: []].append(id)
        }

        var result: [String: MediaIdentity] = [:]
        for root in membersByRoot.keys.sorted() {
            let members = (membersByRoot[root] ?? []).compactMap { sourcesByID[$0] }
            let groups = refine(members, bySource: bySource)
            let preferred = groups.map { canonicalIdentity(for: $0, bySource: bySource) }
            var labelCounts: [MediaIdentity: Int] = [:]
            for label in preferred.compactMap({ $0 }) {
                labelCounts[label, default: 0] += 1
            }
            var identityGroupCounts: [MediaIdentity: Int] = [:]
            for group in groups {
                for identity in Set(group.flatMap { bySource[$0.id] ?? [] }) {
                    identityGroupCounts[identity, default: 0] += 1
                }
            }
            let ambiguous = Set(identityGroupCounts.compactMap { $0.value > 1 ? $0.key : nil })
            for (group, label) in zip(groups, preferred) {
                guard var canonical = label else { continue }
                if labelCounts[canonical, default: 0] > 1 {
                    guard let distinct = canonicalIdentity(
                        for: group, bySource: bySource, excluding: ambiguous
                    ) else { continue }
                    canonical = distinct
                }
                for member in group {
                    result[member.id] = canonical
                }
            }
        }
        return result
    }

    static func refine(
        _ members: [IndexedSource],
        bySource: [String: [MediaIdentity]]
    ) -> [[IndexedSource]] {
        guard members.count > 1 else { return members.isEmpty ? [] : [members] }
        var groups: [[IndexedSource]] = []
        for member in members {
            if let index = groups.firstIndex(where: { group in
                !group.contains(where: {
                    MediaItemIdentity.externalIdentitiesConflict(
                        bySource[$0.id] ?? [], bySource[member.id] ?? []
                    ) || contradicts($0, member)
                })
            }) {
                groups[index].append(member)
            } else {
                groups.append([member])
            }
        }
        return groups
    }

    static func contradicts(_ lhs: IndexedSource, _ rhs: IndexedSource) -> Bool {
        MediaItemIdentity.titlesPlausiblyContradict(
            titleA: lhs.normalizedTitle ?? "",
            yearA: lhs.year,
            kindA: lhs.kind,
            titleB: rhs.normalizedTitle ?? "",
            yearB: rhs.year,
            kindB: rhs.kind
        )
    }

    static func canonicalIdentity(
        for group: [IndexedSource],
        bySource: [String: [MediaIdentity]],
        excluding ambiguous: Set<MediaIdentity> = []
    ) -> MediaIdentity? {
        var identities: Set<MediaIdentity> = []
        for member in group {
            guard let known = bySource[member.id] else { continue }
            identities.formUnion(known)
        }
        guard !identities.isEmpty else { return nil }
        if identities.contains(where: { if case .external = $0 { return true } else { return false } }) {
            identities = identities.filter { if case .title = $0 { return false } else { return true } }
        }
        identities.subtract(ambiguous)
        return identities.min(by: MediaIdentity.isCanonicallyOrderedBefore)
    }

    private static func stableKey(_ identity: MediaIdentity) -> String {
        switch identity {
        case let .external(source, value): return "0:\(source):\(value)"
        case let .title(title, year, kind): return "1:\(title):\(year.map(String.init) ?? "?"):\(kind.rawValue)"
        case let .sameItemID(id): return "2:\(id)"
        }
    }
}
