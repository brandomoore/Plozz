import Foundation

public struct IncrementalMediaItemMerger {
    private let serverInfo: (String) -> SourceServerInfo?
    private let identitySources: (MediaItem) -> [MediaSourceRef]
    private let identityRevision: () -> Int
    private var lastIdentityRevision: Int

    private struct Member {
        let ordinal: Int
        let item: MediaItem
    }

    private var parent: [Int] = []
    private var members: [[Member]] = []
    private var cards: [[MediaItem]?] = []
    private var nextOrdinal = 0

    /// A bad shared ID can belong to several deliberately split clusters. Keeping only the
    /// first owner creates duplicates of later works.
    private var identityOwner: [KindScopedIdentity: [Int]] = [:]
    private var serverItemOwner: [String: Int] = [:]
    private var ownerByRef: [String: Int] = [:]
    private var claimsByRef: [String: [Int]] = [:]
    private var sourceReaders: [String: Set<Int>] = [:]
    private var rejectionsBySource: [String: Set<String>] = [:]

    private var flattened: [MediaItem] = []
    private var isFlattenedStale = false
    private var hasExposedItems = false

    public init(
        serverInfo: @escaping (String) -> SourceServerInfo? = { _ in nil },
        identitySources: @escaping (MediaItem) -> [MediaSourceRef] = { _ in [] },
        identityRevision: @escaping () -> Int = { 0 }
    ) {
        self.serverInfo = serverInfo
        self.identitySources = identitySources
        self.identityRevision = identityRevision
        self.lastIdentityRevision = identityRevision()
    }

    public var count: Int {
        mutating get {
            flattenIfNeeded()
            return flattened.count
        }
    }

    public mutating func mergedItems() -> [MediaItem] {
        flattenIfNeeded()
        hasExposedItems = true
        return flattened
    }

    public mutating func slice(from start: Int, limit: Int) -> [MediaItem] {
        flattenIfNeeded()
        hasExposedItems = true
        let lower = min(max(0, start), flattened.count)
        let upper = min(lower + max(0, limit), flattened.count)
        return Array(flattened[lower..<upper])
    }

    public mutating func append(_ items: [MediaItem]) {
        reconcileIfIndexChanged()
        guard !items.isEmpty else { return }
        var dirtyRoots: Set<Int> = []

        for item in items {
            let slot = insert(item)
            dirtyRoots.insert(find(slot))
        }

        for root in dirtyRoots {
            cards[find(root)] = nil
        }
        isFlattenedStale = true
    }

    /// The grid caches pages by index and never rereads them. Once a slice is exposed, changing
    /// earlier card counts can duplicate one title and skip another.
    private mutating func reconcileIfIndexChanged() {
        let revision = identityRevision()
        guard revision != lastIdentityRevision else { return }
        lastIdentityRevision = revision
        guard !hasExposedItems else { return }
        let retained = members
            .flatMap { $0 }
            .sorted { $0.ordinal < $1.ordinal }
            .map(\.item)
        guard !retained.isEmpty else { return }

        parent.removeAll(keepingCapacity: true)
        members.removeAll(keepingCapacity: true)
        cards.removeAll(keepingCapacity: true)
        identityOwner.removeAll(keepingCapacity: true)
        serverItemOwner.removeAll(keepingCapacity: true)
        ownerByRef.removeAll(keepingCapacity: true)
        claimsByRef.removeAll(keepingCapacity: true)
        sourceReaders.removeAll(keepingCapacity: true)
        rejectionsBySource.removeAll(keepingCapacity: true)
        nextOrdinal = 0
        for item in retained { _ = insert(item) }
        isFlattenedStale = true
    }

    // MARK: - Insertion

    private mutating func insert(_ item: MediaItem) -> Int {
        let kind = item.kind
        let identities = MediaItemIdentity.identities(for: item).map {
            KindScopedIdentity(identity: $0, kind: kind)
        }
        let serverScope = kind == .collection
            ? item.sourceAccountID
            : item.sourceAccountID.flatMap { serverInfo($0)?.serverID } ?? item.sourceAccountID
        let serverKey = serverScope.map { "\($0)\u{1F}\(kind.rawValue)\u{1F}\(item.id)" }
        let ownRefKey = item.sourceAccountID.map { "\($0):\(item.id)" }
        if let ownRefKey {
            for reader in sourceReaders[ownRefKey] ?? [] {
                cards[find(reader)] = nil
            }
        }
        let claimedRefs = kind == .collection ? [] : identitySources(item).map { "\($0.accountID):\($0.itemID)" }

        var candidates: [Int] = []
        for identity in identities {
            for slot in identityOwner[identity] ?? [] { candidates.append(find(slot)) }
        }
        if let serverKey, let slot = serverItemOwner[serverKey] { candidates.append(find(slot)) }
        for ref in claimedRefs {
            if let slot = ownerByRef[ref] {
                let root = find(slot)
                if members[root].contains(where: { $0.item.kind == kind }) { candidates.append(root) }
            }
        }
        if kind != .collection, let ownRefKey, let claimants = claimsByRef[ownRefKey] {
            for slot in claimants {
                let root = find(slot)
                if members[root].contains(where: { $0.item.kind == kind }) { candidates.append(root) }
            }
        }

        if let ownRefKey {
            var evidenceRoots = Set(candidates)
            for reader in sourceReaders[ownRefKey] ?? [] {
                evidenceRoots.insert(find(reader))
            }
            for ref in item.sources {
                if let owner = ownerByRef[ref.id] { evidenceRoots.insert(find(owner)) }
            }
            for candidate in evidenceRoots {
                for group in MediaItemMerger.refineComponent(members[candidate].map(\.item))
                    where group.contains(where: { MediaItemMerger.plausiblyContradicts($0, item) }) {
                    for previous in group {
                        guard let account = previous.sourceAccountID else { continue }
                        let previousID = "\(account):\(previous.id)"
                        guard previousID != ownRefKey else { continue }
                        rejectionsBySource[ownRefKey, default: []].insert(previousID)
                        rejectionsBySource[previousID, default: []].insert(ownRefKey)
                        cards[candidate] = nil
                    }
                }
            }
        }
        let member = Member(ordinal: nextOrdinal, item: item)
        nextOrdinal += 1

        let target: Int? = hasExposedItems
            ? candidates.map { find($0) }.sorted().first(where: { canJoinWithoutReshaping(item, slot: $0) })
            : candidates.min()

        let slot: Int
        if let target {
            if !hasExposedItems {
                for candidate in candidates where candidate != target {
                    union(target, candidate)
                }
            }
            slot = find(target)
            members[slot].append(member)
        } else {
            slot = parent.count
            parent.append(slot)
            members.append([member])
            cards.append(nil)
        }

        for identity in identities {
            var owners = identityOwner[identity] ?? []
            if !owners.contains(where: { find($0) == slot }) {
                owners.append(slot)
                identityOwner[identity] = owners
            }
        }
        if let serverKey, serverItemOwner[serverKey] == nil {
            serverItemOwner[serverKey] = slot
        }
        if let ownRefKey, ownerByRef[ownRefKey] == nil {
            ownerByRef[ownRefKey] = slot
        }
        for ref in claimedRefs {
            claimsByRef[ref, default: []].append(slot)
        }
        for ref in item.sources {
            sourceReaders[ref.id, default: []].insert(slot)
        }
        return slot
    }

    private func canJoinWithoutReshaping(_ item: MediaItem, slot: Int) -> Bool {
        let groups = MediaItemMerger.refineComponent(members[slot].map(\.item))
        return groups.contains { group in
            !group.contains { MediaItemMerger.plausiblyContradicts($0, item) }
        }
    }

    // MARK: - Union-find over clusters

    private mutating func find(_ slot: Int) -> Int {
        var root = slot
        while parent[root] != root { root = parent[root] }
        var node = slot
        while parent[node] != node {
            let next = parent[node]
            parent[node] = root
            node = next
        }
        return root
    }

    private mutating func union(_ a: Int, _ b: Int) {
        let rootA = find(a)
        let rootB = find(b)
        guard rootA != rootB else { return }
        let (keep, drop) = rootA < rootB ? (rootA, rootB) : (rootB, rootA)
        parent[drop] = keep
        // Greedy splitting and primary selection depend on global arrival order.
        // Concatenating clusters changes both when their members arrived interleaved.
        members[keep] = Self.mergedByOrdinal(members[keep], members[drop])
        members[drop] = []
        cards[keep] = nil
        cards[drop] = nil
    }

    private static func mergedByOrdinal(_ lhs: [Member], _ rhs: [Member]) -> [Member] {
        guard !lhs.isEmpty else { return rhs }
        guard !rhs.isEmpty else { return lhs }
        var result: [Member] = []
        result.reserveCapacity(lhs.count + rhs.count)
        var i = 0
        var j = 0
        while i < lhs.count, j < rhs.count {
            if lhs[i].ordinal <= rhs[j].ordinal {
                result.append(lhs[i])
                i += 1
            } else {
                result.append(rhs[j])
                j += 1
            }
        }
        result.append(contentsOf: lhs[i...])
        result.append(contentsOf: rhs[j...])
        return result
    }

    // MARK: - Output

    private mutating func flattenIfNeeded() {
        guard isFlattenedStale else { return }
        var output: [MediaItem] = []
        output.reserveCapacity(flattened.count + 32)
        for slot in parent.indices where parent[slot] == slot {
            if let cached = cards[slot] {
                output.append(contentsOf: cached)
                continue
            }
            var produced: [MediaItem] = []
            let componentSourceIDs = Set(members[slot].compactMap { member in
                member.item.sourceAccountID.map { "\($0):\(member.item.id)" }
            })
            for group in MediaItemMerger.refineComponent(members[slot].map(\.item)) {
                let groupSourceIDs = Set(group.compactMap { member in
                    member.sourceAccountID.map { "\($0):\(member.id)" }
                })
                let rejected = group.reduce(into: componentSourceIDs.subtracting(groupSourceIDs)) { result, member in
                    if let account = member.sourceAccountID {
                        result.formUnion(rejectionsBySource["\(account):\(member.id)"] ?? [])
                    }
                }
                produced.append(
                    MediaItemMerger.mergeGroup(
                        group,
                        serverInfo: serverInfo,
                        identitySources: identitySources,
                        rejectedSourceIDs: rejected
                    )
                )
            }
            for source in produced.flatMap(\.sources) {
                sourceReaders[source.id, default: []].insert(slot)
            }
            cards[slot] = produced
            output.append(contentsOf: produced)
        }
        flattened = output
        isFlattenedStale = false
    }
}
