import Foundation

public protocol TitleDedupeSubject {
    var dedupeKind: MediaItemKind { get }
    var dedupeTitle: String { get }
    var dedupeYear: Int? { get }
    var dedupeProviderIDs: [String: String] { get }
    var dedupeFallbackID: String { get }

    static func collapsingDedupeGroup(_ group: [Self]) -> Self
    /// An extension-only member dispatches statically in generic code and bypasses MediaItem's
    /// richer key set.
    var dedupeStrongKeys: Set<String> { get }
}

public extension TitleDedupeSubject {
    var dedupeStrongKeys: Set<String> {
        var keys = Set<String>()
        for entry in MediaItemIdentity.strongExternalNamespaces {
            if let value = dedupeProviderIDs.providerID(entry.namespace) {
                keys.insert("\(dedupeKind.rawValue)|\(entry.canonical):\(value.lowercased())")
            }
        }
        return keys
    }
}

extension MediaItem: TitleDedupeSubject {
    public var dedupeKind: MediaItemKind { kind }
    public var dedupeTitle: String { title }
    public var dedupeYear: Int? { productionYear }
    public var dedupeProviderIDs: [String: String] { providerIDs }
    public var dedupeFallbackID: String { "\(sourceAccountID ?? "-"):\(id)" }
    public var dedupeStrongKeys: Set<String> { MediaItemIdentity.overlapKeys(for: self) }

    public static func collapsingDedupeGroup(_ group: [MediaItem]) -> MediaItem {
        var merged = MediaItemMerger.mergeGroup(group)
        for donor in group {
            merged.fillingMissingPresentation(from: donor)
        }
        return merged
    }
}

public enum TitleDedupePolicy {
    case strongOnly
    case titleAndYear
    case titleIgnoringYear

    func weakKey<S: TitleDedupeSubject>(_ subject: S) -> String? {
        let title = MediaItemIdentity.normalizedTitle(subject.dedupeTitle)
        guard !title.isEmpty else { return nil }
        switch self {
        case .strongOnly:
            return nil
        case .titleAndYear:
            guard let year = subject.dedupeYear else { return nil }
            return "\(subject.dedupeKind.rawValue)|\(title)|\(year)"
        case .titleIgnoringYear:
            return "\(subject.dedupeKind.rawValue)|\(title)"
        }
    }
}

public enum TitleDedupe {
    public static func groups<S: TitleDedupeSubject>(
        _ items: [S],
        weakKey: (S) -> String? = { _ in nil }
    ) -> [[Int]] {
        guard items.count > 1 else { return items.isEmpty ? [] : [[0]] }

        var parent = Array(items.indices)
        func find(_ index: Int) -> Int {
            var root = index
            while parent[root] != root { root = parent[root] }
            var cursor = index
            while parent[cursor] != root {
                let next = parent[cursor]
                parent[cursor] = root
                cursor = next
            }
            return root
        }
        func union(_ lhs: Int, _ rhs: Int) {
            let a = find(lhs)
            let b = find(rhs)
            guard a != b else { return }
            if a < b { parent[b] = a } else { parent[a] = b }
        }

        let strongKeysByIndex: [Set<String>] = items.map { item in
            let keys = item.dedupeStrongKeys
            return keys.isEmpty ? ["self|\(item.dedupeFallbackID)"] : keys
        }
        var anchorByStrongKey: [String: Int] = [:]
        var anchorByWeakKey: [String: Int] = [:]
        for index in items.indices {
            let item = items[index]
            for key in strongKeysByIndex[index] {
                if let anchor = anchorByStrongKey[key] {
                    union(anchor, index)
                } else {
                    anchorByStrongKey[key] = index
                }
            }
            guard let weak = weakKey(item) else { continue }
            if let anchor = anchorByWeakKey[weak] {
                union(anchor, index)
            } else {
                anchorByWeakKey[weak] = index
            }
        }

        var membersByRoot: [Int: [Int]] = [:]
        for index in items.indices {
            membersByRoot[find(index), default: []].append(index)
        }

        // Prefer a shared catalog ID over mere absence of conflict. Rows with disjoint ID
        // namespaces can be unrelated despite agreeing on title and year.
        var refined: [[Int]] = []
        for root in membersByRoot.keys.sorted() {
            let members = membersByRoot[root] ?? []
            guard members.count > 1 else {
                refined.append(members)
                continue
            }
            var subgroups: [[Int]] = []
            for index in members {
                let compatible = subgroups.indices.filter { slot in
                    !subgroups[slot].contains { contradicts(items[$0], items[index]) }
                }
                let byStrongIdentity = compatible.first { slot in
                    subgroups[slot].contains {
                        !strongKeysByIndex[$0].isDisjoint(with: strongKeysByIndex[index])
                    }
                }
                if let slot = byStrongIdentity ?? compatible.first {
                    subgroups[slot].append(index)
                } else {
                    subgroups.append([index])
                }
            }
            refined.append(contentsOf: subgroups)
        }
        return refined.sorted { ($0.first ?? 0) < ($1.first ?? 0) }
    }

    public static func deduplicated<S: TitleDedupeSubject>(
        _ items: [S],
        weakKey: (S) -> String? = { _ in nil }
    ) -> [S] {
        groups(items, weakKey: weakKey).compactMap { $0.first.map { items[$0] } }
    }

    public static func groups<S: TitleDedupeSubject>(
        _ items: [S],
        policy: TitleDedupePolicy
    ) -> [[Int]] {
        groups(items) { policy.weakKey($0) }
    }

    public static func deduplicated<S: TitleDedupeSubject>(
        _ items: [S],
        policy: TitleDedupePolicy
    ) -> [S] {
        deduplicated(items) { policy.weakKey($0) }
    }

    public static func collapsed<S: TitleDedupeSubject>(
        _ items: [S],
        policy: TitleDedupePolicy
    ) -> [S] {
        collapsed(items) { policy.weakKey($0) }
    }

    public static func collapsed<S: TitleDedupeSubject>(
        _ items: [S],
        weakKey: (S) -> String? = { _ in nil }
    ) -> [S] {
        groups(items, weakKey: weakKey).compactMap { group in
            let members = group.map { items[$0] }
            guard !members.isEmpty else { return nil }
            return S.collapsingDedupeGroup(members)
        }
    }

    private static func contradicts<S: TitleDedupeSubject>(_ lhs: S, _ rhs: S) -> Bool {
        for entry in MediaItemIdentity.strongExternalNamespaces {
            guard let left = lhs.dedupeProviderIDs.providerID(entry.namespace),
                  let right = rhs.dedupeProviderIDs.providerID(entry.namespace)
            else { continue }
            if left.caseInsensitiveCompare(right) != .orderedSame { return true }
        }
        return MediaItemIdentity.titlesPlausiblyContradict(
            titleA: MediaItemIdentity.normalizedTitle(lhs.dedupeTitle),
            yearA: lhs.dedupeYear,
            kindA: lhs.dedupeKind,
            titleB: MediaItemIdentity.normalizedTitle(rhs.dedupeTitle),
            yearB: rhs.dedupeYear,
            kindB: rhs.dedupeKind
        )
    }
}
