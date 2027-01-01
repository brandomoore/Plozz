import Foundation

public struct IndexedSource: Hashable, Sendable, Codable {
    public var accountID: String
    public var itemID: String
    public var libraryID: String?
    public var providerKind: ProviderKind?
    public var serverName: String?
    public var accountName: String?
    public var locality: SourceLocality?
    public var kind: MediaItemKind
    public var normalizedTitle: String?
    public var year: Int?

    public init(
        accountID: String,
        itemID: String,
        libraryID: String? = nil,
        providerKind: ProviderKind? = nil,
        serverName: String? = nil,
        accountName: String? = nil,
        locality: SourceLocality? = nil,
        kind: MediaItemKind = .unknown,
        normalizedTitle: String? = nil,
        year: Int? = nil
    ) {
        self.accountID = accountID
        self.itemID = itemID
        self.libraryID = libraryID
        self.providerKind = providerKind
        self.serverName = serverName
        self.accountName = accountName
        self.locality = locality
        self.kind = kind
        self.normalizedTitle = normalizedTitle
        self.year = year
    }

    public var id: String { "\(accountID):\(itemID)" }

    public var target: WatchMutationTarget {
        WatchMutationTarget(accountID: accountID, itemID: itemID, providerKind: providerKind)
    }

    public var sourceRef: MediaSourceRef {
        MediaSourceRef(
            accountID: accountID,
            itemID: itemID,
            libraryID: libraryID,
            kind: kind,
            providerKind: providerKind,
            serverName: serverName,
            accountName: accountName,
            locality: locality
        )
    }
}

public struct IdentityIndexSnapshot: Sendable, Equatable {
    public static let empty = IdentityIndexSnapshot(byIdentity: [:])

    private let byIdentity: [MediaIdentity: [IndexedSource]]
    /// Plex list responses can omit the Guid array. Recover IDs by exact account and item
    /// rather than treating a sparse row as a different title.
    private let bySource: [String: [MediaIdentity]]
    private let canonicalEvidenceBySource: [String: MediaIdentity]

    public init(byIdentity: [MediaIdentity: [IndexedSource]]) {
        let sorted = byIdentity.mapValues { sources in
            sources.sorted { $0.id < $1.id }
        }
        self.byIdentity = sorted
        var reverse: [String: [MediaIdentity]] = [:]
        for (identity, sources) in sorted {
            for source in sources {
                reverse[source.id, default: []].append(identity)
            }
        }
        // Source selection breaks ties by union order, so dictionary iteration order can
        // change the chosen server across launches.
        let stableReverse = reverse.mapValues { identities in
            identities.sorted { Self.stableSortKey($0) < Self.stableSortKey($1) }
        }
        self.bySource = stableReverse
        self.canonicalEvidenceBySource = TitleComponentLabeller.label(
            byIdentity: sorted,
            bySource: stableReverse
        )
    }

    private static func stableSortKey(_ identity: MediaIdentity) -> String {
        switch identity {
        case let .external(source, value):
            return "0:\(source):\(value)"
        case let .title(normalizedTitle, year, kind):
            return "1:\(normalizedTitle):\(year.map(String.init) ?? "?"):\(kind.rawValue)"
        case let .sameItemID(id):
            return "2:\(id)"
        }
    }

    public var isEmpty: Bool { byIdentity.isEmpty }

    public actor SearchTitles {
        private struct Entry: Hashable {
            let title: String
            let libraryID: String?
        }
        private struct Bucket: Hashable {
            let account: String
            let prefix: String
            let length: Int
        }
        private let snapshot: IdentityIndexSnapshot
        private let visibleItems: [MediaItem]
        private var indexed: [Bucket: Set<Entry>]?

        fileprivate init(_ snapshot: IdentityIndexSnapshot) {
            self.snapshot = snapshot
            visibleItems = []
        }

        package init(visibleItems: [MediaItem]) {
            snapshot = .empty
            self.visibleItems = visibleItems
        }

        private func prepare() throws {
            guard indexed == nil else { return }
            var titles: [Bucket: Set<Entry>] = [:]
            func add(_ title: String, account: String, library: String?) {
                guard !title.isEmpty, title.utf8.count <= 100 else { return }
                let bucket = Bucket(account: account, prefix: String(title.prefix(2)), length: title.count)
                titles[bucket, default: []].insert(Entry(title: title, libraryID: library))
            }
            for item in visibleItems where item.kind == .movie || item.kind == .series {
                try Task.checkCancellation()
                guard let owner = item.sourceAccountID, !item.isPersonalVideo else { continue }
                add(MediaItemIdentity.normalizedTitle(item.title), account: owner, library: item.libraryID)
            }
            for sources in snapshot.byIdentity.values {
                try Task.checkCancellation()
                for source in sources {
                    if let title = source.normalizedTitle, source.kind == .movie || source.kind == .series {
                        add(title, account: source.accountID, library: source.libraryID)
                    }
                }
            }
            indexed = titles
        }

        public func correction(_ typo: SearchTitleTypo, accountID: String, scope: LibraryMatchScope,
                               otherwise spelling: String?) throws -> String? {
            guard scope.includesAccount(accountID) else { return nil }
            try prepare()
            let query = typo.words.joined(separator: " ")
            let prefix = String(query.prefix(2))
            let length = query.count
            let buckets = ((length - 1)...(length + 1)).compactMap {
                indexed?[Bucket(account: accountID, prefix: prefix, length: $0)]
            }
            guard buckets.reduce(0, { $0 + $1.count }) <= 256 else { return nil }
            var correction: String?
            for bucket in buckets {
                try Task.checkCancellation()
                for row in bucket where scope.allows(accountID: accountID, libraryID: row.libraryID) && typo.accepts(row.title) {
                    if let correction, correction != row.title { return nil }
                    correction = row.title
                }
            }
            return correction ?? spelling
        }

        public func spacedTitle(for query: LibrarySearchQuery, accountID: String, scope: LibraryMatchScope) throws -> String? {
            guard let term = query.compactTitleTerm, scope.includesAccount(accountID) else { return nil }
            try prepare()
            let prefixes = [String(term.prefix(2)), String(term.prefix(1)) + " "]
            var title: String?
            var inspected = 0
            for prefix in prefixes {
                for spaces in 1...3 {
                    try Task.checkCancellation()
                    guard let rows = indexed?[Bucket(account: accountID, prefix: prefix, length: term.count + spaces)] else { continue }
                    inspected += rows.count
                    guard inspected <= 256 else { return nil }
                    for row in rows where scope.allows(accountID: accountID, libraryID: row.libraryID)
                        && row.title.replacingOccurrences(of: " ", with: "") == term {
                        if let title, title != row.title { return nil }
                        title = row.title
                    }
                }
            }
            return title
        }
    }

    public var identityCount: Int { byIdentity.count }

    public var crossServerIdentityCount: Int {
        byIdentity.values.reduce(into: 0) { count, sources in
            if Set(sources.map(\.accountID)).count > 1 { count += 1 }
        }
    }

    public var indexedAccountIDs: Set<String> {
        var ids = Set<String>()
        for sources in byIdentity.values {
            for source in sources { ids.insert(source.accountID) }
        }
        return ids
    }

    func indexedLibrariesByKind() -> [String: [MediaItemKind: Set<String>]] {
        var libraries: [String: [MediaItemKind: Set<String>]] = [:]
        for sources in byIdentity.values {
            for source in sources {
                guard let library = source.libraryID else { continue }
                libraries[source.accountID, default: [:]][source.kind, default: []].insert(library)
            }
        }
        return libraries
    }

    public func sources(forIdentities identities: [MediaIdentity], rejectedSourceIDs: Set<String> = []) -> [IndexedSource] {
        guard !identities.isEmpty else { return [] }
        var seen = Set<String>()
        var result: [IndexedSource] = []
        for identity in identities {
            guard let sources = byIdentity[identity] else { continue }
            for source in sources where seen.insert(source.id).inserted {
                guard !rejectedSourceIDs.contains(source.id) else { continue }
                guard !MediaItemIdentity.externalIdentitiesConflict(
                    identities, bySource[source.id] ?? []
                ) else { continue }
                result.append(source)
            }
        }
        return unambiguousSources(result)
    }

    public func candidates(forCatalogIdentity identity: MediaIdentity) -> [IndexedSource] {
        byIdentity[identity] ?? []
    }

    /// Enforce kind at every step. Overlapping movie and series IDs on TMDb and TVDb can link
    /// unrelated movies through a series even if the final result excludes series.
    public func sources(forIdentities identities: [MediaIdentity], kind: MediaItemKind?) -> [IndexedSource] {
        sources(forIdentities: identities, kind: kind, anchorTitle: nil, anchorYear: nil)
    }

    public func sources(
        forIdentities identities: [MediaIdentity],
        kind: MediaItemKind?,
        anchorTitle: String?,
        anchorYear: Int?,
        rejectedSourceIDs: Set<String> = []
    ) -> [IndexedSource] {
        guard let kind else {
            return sources(forIdentities: identities, rejectedSourceIDs: rejectedSourceIDs)
        }
        guard !identities.isEmpty else { return [] }
        let guardActive: Bool = {
            switch kind {
            case .movie: return !(anchorTitle ?? "").isEmpty
            case .series: return anchorYear != nil
            default: return false
            }
        }()
        var visitedIdentities = Set<MediaIdentity>()
        var frontier = identities
        var seenSources = Set<String>()
        var result: [IndexedSource] = []
        while let identity = frontier.popLast() {
            guard visitedIdentities.insert(identity).inserted else { continue }
            guard let sources = byIdentity[identity] else { continue }
            for source in sources where source.kind == kind {
                guard !rejectedSourceIDs.contains(source.id) else { continue }
                guard !MediaItemIdentity.externalIdentitiesConflict(
                    identities, bySource[source.id] ?? []
                ) else { continue }
                if guardActive,
                   MediaItemIdentity.titlesPlausiblyContradict(
                       titleA: anchorTitle ?? "",
                       yearA: anchorYear,
                       kindA: kind,
                       titleB: source.normalizedTitle ?? "",
                       yearB: source.year,
                       kindB: source.kind
                   ) {
                    continue
                }
                if seenSources.insert(source.id).inserted {
                    result.append(source)
                }
                if let more = bySource[source.id] {
                    for next in more where !visitedIdentities.contains(next) {
                        frontier.append(next)
                    }
                }
            }
        }
        return unambiguousSources(result.sorted { $0.id < $1.id })
    }

    private func unambiguousSources(_ sources: [IndexedSource]) -> [IndexedSource] {
        for (index, source) in sources.enumerated() {
            for other in sources[..<index] where other.kind == source.kind {
                if MediaItemIdentity.externalIdentitiesConflict(
                    bySource[source.id] ?? [], bySource[other.id] ?? []
                ) {
                    return []
                }
            }
        }
        return sources
    }

    public func sources(for item: MediaItem) -> [IndexedSource] {
        let kind = item.kind
        let identities = lookupIdentities(for: item)
        let normalized = MediaItemIdentity.normalizedTitle(item.title)
        return sources(
            forIdentities: identities,
            kind: kind,
            anchorTitle: normalized.isEmpty ? nil : normalized,
            anchorYear: item.productionYear,
            rejectedSourceIDs: item.rejectedSourceIDs
        )
    }

    private func lookupIdentities(for item: MediaItem) -> [MediaIdentity] {
        var identities = MediaItemIdentity.identities(for: item)
        // A server can change an item’s IDs before the index refreshes. Adding conflicting
        // cached IDs to the anchor defeats conflict detection.
        if let accountID = item.sourceAccountID,
           let recovered = bySource["\(accountID):\(item.id)"],
           !MediaItemIdentity.externalIdentitiesConflict(identities, recovered) {
            identities.append(contentsOf: recovered)
        }
        if identities.contains(where: { if case .external = $0 { return true } else { return false } }) {
            identities.removeAll { if case .title = $0 { return true } else { return false } }
        }
        return identities
    }

    public func canonicalEvidence(for item: MediaItem) -> MediaIdentity? {
        let identities = lookupIdentities(for: item)
        guard !identities.isEmpty else { return nil }
        let normalized = MediaItemIdentity.normalizedTitle(item.title)
        var labels: Set<MediaIdentity> = []
        var visited = Set<MediaIdentity>()
        for identity in identities where visited.insert(identity).inserted {
            guard let sources = byIdentity[identity] else { continue }
            for source in sources where source.kind == item.kind {
                guard !MediaItemIdentity.externalIdentitiesConflict(
                    identities, bySource[source.id] ?? []
                ) else { continue }
                if MediaItemIdentity.titlesPlausiblyContradict(
                    titleA: normalized,
                    yearA: item.productionYear,
                    kindA: item.kind,
                    titleB: source.normalizedTitle ?? "",
                    yearB: source.year,
                    kindB: source.kind
                ) {
                    continue
                }
                if let label = canonicalEvidenceBySource[source.id] {
                    labels.insert(label)
                }
            }
        }
        return labels.count == 1 ? labels.first : nil
    }

    public func sourceRefs(for item: MediaItem) -> [MediaSourceRef] {
        sources(for: item).map(\.sourceRef)
    }

    public func targets(for item: MediaItem) -> [WatchMutationTarget] {
        sources(for: item).map(\.target)
    }
}

public actor IdentityIndex {
    private var byAccount: [String: [MediaIdentity: [String: IndexedSource]]] = [:]
    private var pendingRebuild: [String: [MediaIdentity: [String: IndexedSource]]] = [:]
    private var rebuilding: Set<String> = []
    private var warmAccounts: Set<String> = []
    private var builtAtByAccount: [String: Date] = [:]
    private var listingFingerprintByAccount: [String: String] = [:]
    private var cachedSnapshot: IdentityIndexSnapshot?
    private var membershipRevision: UInt64 = 0
    private let now: @Sendable () -> Date

    public init(now: @Sendable @escaping () -> Date = { Date() }) {
        self.now = now
    }

    public func snapshot() -> IdentityIndexSnapshot {
        if let cachedSnapshot { return cachedSnapshot }
        var merged: [MediaIdentity: [IndexedSource]] = [:]
        for (_, identityMap) in byAccount {
            for (identity, sourcesByID) in identityMap {
                merged[identity, default: []].append(contentsOf: sourcesByID.values)
            }
        }
        let built = IdentityIndexSnapshot(byIdentity: merged)
        cachedSnapshot = built
        return built
    }

    public func snapshot(ifChangedSince revision: UInt64) -> (revision: UInt64, snapshot: IdentityIndexSnapshot)? {
        guard membershipRevision > revision else { return nil }
        return (membershipRevision, snapshot())
    }

    private func invalidateSnapshot() {
        membershipRevision &+= 1
        cachedSnapshot = nil
    }

    public func ingest(
        _ items: [MediaItem],
        accountID: String,
        serverInfo: SourceServerInfo? = nil,
        libraryID: String? = nil
    ) {
        guard !items.isEmpty else { return }
        let intoShadow = rebuilding.contains(accountID)
        var bucket = (intoShadow ? pendingRebuild[accountID] : byAccount[accountID]) ?? [:]
        var changed = false
        for item in items {
            guard item.kind == .movie || item.kind == .series else { continue }
            let identities = MediaItemIdentity.identities(for: item)
            guard !identities.isEmpty else { continue }
            let normalized = MediaItemIdentity.normalizedTitle(item.title)
            let source = IndexedSource(
                accountID: accountID,
                itemID: item.id,
                libraryID: item.libraryID ?? libraryID,
                providerKind: serverInfo?.providerKind,
                serverName: serverInfo?.serverName,
                accountName: serverInfo?.accountName,
                locality: serverInfo?.locality,
                kind: item.kind,
                normalizedTitle: normalized.isEmpty ? nil : normalized,
                year: item.productionYear
            )
            for identity in identities {
                if bucket[identity]?[source.id] != source { changed = true }
                bucket[identity, default: [:]][source.id] = source
            }
        }
        if intoShadow {
            pendingRebuild[accountID] = bucket
        } else {
            byAccount[accountID] = bucket
            if changed { invalidateSnapshot() }
        }
    }

    public func beginRebuild(for accountID: String) {
        pendingRebuild[accountID] = [:]
        rebuilding.insert(accountID)
    }

    public func cancelRebuild(for accountID: String) {
        pendingRebuild[accountID] = nil
        rebuilding.remove(accountID)
    }

    public func finishRebuild(for accountID: String, listingFingerprint: String? = nil) {
        listingFingerprintByAccount[accountID] = listingFingerprint
        if rebuilding.contains(accountID) {
            let replacement = pendingRebuild[accountID] ?? [:]
            let changed = (byAccount[accountID] ?? [:]) != replacement
            byAccount[accountID] = replacement
            pendingRebuild[accountID] = nil
            rebuilding.remove(accountID)
            if changed { invalidateSnapshot() }
        }
        warmAccounts.insert(accountID)
        builtAtByAccount[accountID] = now()
    }

    public func removeAccount(_ accountID: String) {
        let removed = byAccount.removeValue(forKey: accountID)
        pendingRebuild[accountID] = nil
        rebuilding.remove(accountID)
        warmAccounts.remove(accountID)
        builtAtByAccount[accountID] = nil
        listingFingerprintByAccount[accountID] = nil
        if let removed, !removed.isEmpty { invalidateSnapshot() }
    }

    public func retainAccounts(_ accountIDs: Set<String>) {
        guard !Task.isCancelled else { return }
        let known = Set(byAccount.keys).union(pendingRebuild.keys)
        for accountID in known where !accountIDs.contains(accountID) {
            removeAccount(accountID)
        }
    }

    public func export() -> PersistedIdentityIndex {
        var entriesByAccount: [String: [PersistedIdentityIndex.Entry]] = [:]
        for (accountID, identityMap) in byAccount where warmAccounts.contains(accountID) {
            var entries: [PersistedIdentityIndex.Entry] = []
            for (identity, sourcesByID) in identityMap {
                for source in sourcesByID.values {
                    entries.append(PersistedIdentityIndex.Entry(identity: identity, source: source))
                }
            }
            entriesByAccount[accountID] = entries
        }
        let builtAt = builtAtByAccount.filter { warmAccounts.contains($0.key) }
        let fingerprints = listingFingerprintByAccount.filter { warmAccounts.contains($0.key) }
        return PersistedIdentityIndex(
            entriesByAccount: entriesByAccount, builtAtByAccount: builtAt,
            listingFingerprintByAccount: fingerprints.isEmpty ? nil : fingerprints
        )
    }

    @discardableResult
    public func restore(from persisted: PersistedIdentityIndex, retaining accountIDs: Set<String>) -> Bool {
        guard !Task.isCancelled else { return false }
        var restoredAny = false
        for (accountID, entries) in persisted.entriesByAccount {
            guard accountIDs.contains(accountID) else { continue }
            guard byAccount[accountID]?.isEmpty ?? true, !warmAccounts.contains(accountID) else { continue }
            var bucket: [MediaIdentity: [String: IndexedSource]] = [:]
            for entry in entries {
                guard entry.source.kind == .movie || entry.source.kind == .series else { continue }
                bucket[entry.identity, default: [:]][entry.source.id] = entry.source
            }
            guard !bucket.isEmpty else { continue }
            byAccount[accountID] = bucket
            warmAccounts.insert(accountID)
            // Restored membership is usable but not a fresh scan. Mark it stale so the
            // warm loop checks the server for additions.
            builtAtByAccount[accountID] = .distantPast
            listingFingerprintByAccount[accountID] = persisted.listingFingerprintByAccount?[accountID]
            restoredAny = true
        }
        if restoredAny { invalidateSnapshot() }
        return restoredAny
    }

    public func listingFingerprint(for accountID: String) -> String? { listingFingerprintByAccount[accountID] }

    public func clearListingFingerprint(for accountID: String) {
        listingFingerprintByAccount[accountID] = nil
    }
    public func isWarm(_ accountID: String) -> Bool { warmAccounts.contains(accountID) }

    public func staleAccounts(olderThan ttl: TimeInterval) -> Set<String> {
        let cutoff = now().addingTimeInterval(-ttl)
        return warmAccounts.filter { (builtAtByAccount[$0] ?? .distantPast) < cutoff }
    }
}

public enum IdentityEnrichment {
    @TaskLocal public static var isBackgroundScan = false

    public struct Result: Sendable, Equatable {
        public var indexable: [MediaItem]
        public var inconclusive: Bool
        public var interruption: AppError?

        public init(indexable: [MediaItem], inconclusive: Bool, interruption: AppError? = nil) {
            self.indexable = indexable
            self.inconclusive = inconclusive
            self.interruption = interruption
        }
    }

    /// A nil fetch means retry, while a successful response without IDs needs no retry.
    /// Propagate rate limits, authorization failures and cancellation to stop the scan.
    public static func prepare(
        _ items: [MediaItem],
        concurrency: Int = 5,
        enrichIdentifiedItems: Bool = false,
        fetchFull: @Sendable @escaping (MediaItem) async throws -> MediaItem?
    ) async -> Result {
        guard !Task.isCancelled else {
            return Result(indexable: [], inconclusive: true, interruption: .cancelled)
        }
        var indexable: [MediaItem] = []
        var needsFetch: [MediaItem] = []
        for item in items where item.kind == .movie || item.kind == .series {
            if (enrichIdentifiedItems && !item.catalogIdentityIsComplete)
                || MediaItemIdentity.identities(for: item).isEmpty {
                needsFetch.append(item)
            } else {
                indexable.append(item)
            }
        }
        guard !needsFetch.isEmpty else { return Result(indexable: indexable, inconclusive: false) }

        return await withTaskGroup(of: Result.self) { group in
            func enqueue(_ item: MediaItem) {
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        guard let full = try await fetchFull(item),
                              full.id == item.id, full.kind == item.kind else {
                            return Result(indexable: [], inconclusive: true)
                        }
                        try Task.checkCancellation()
                        return Result(
                            indexable: MediaItemIdentity.identities(for: full).isEmpty ? [] : [full],
                            inconclusive: false
                        )
                    } catch is CancellationError {
                        return Result(indexable: [], inconclusive: true, interruption: .cancelled)
                    } catch let error as AppError {
                        return Result(indexable: [], inconclusive: true, interruption: error.interruptsAccountReads ? error : nil)
                    } catch {
                        return Result(indexable: [], inconclusive: true)
                    }
                }
            }
            var next = 0
            while next < min(max(1, concurrency), needsFetch.count) {
                enqueue(needsFetch[next])
                next += 1
            }
            var result = Result(indexable: indexable, inconclusive: false)
            for await completed in group {
                result.indexable += completed.indexable
                result.inconclusive = result.inconclusive || completed.inconclusive
                if let interruption = completed.interruption,
                   result.interruption == nil || result.interruption == .cancelled {
                    result.interruption = interruption
                    group.cancelAll()
                }
                if Task.isCancelled {
                    result.inconclusive = true
                    result.interruption = result.interruption ?? .cancelled
                    group.cancelAll()
                }
                if result.interruption == nil, next < needsFetch.count {
                    enqueue(needsFetch[next])
                    next += 1
                }
            }
            return result
        }
    }
}

public final class IdentityIndexSnapshotStore: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: IdentityIndexSnapshot
    private var searchTitles: IdentityIndexSnapshot.SearchTitles?
    private var revisionCounter = 0

    public init(_ snapshot: IdentityIndexSnapshot = .empty) {
        self.snapshot = snapshot
    }

    public var current: IdentityIndexSnapshot {
        lock.lock(); defer { lock.unlock() }
        return snapshot
    }

    public var revision: Int {
        lock.lock(); defer { lock.unlock() }
        return revisionCounter
    }

    public func update(_ snapshot: IdentityIndexSnapshot) {
        lock.lock(); defer { lock.unlock() }
        self.snapshot = snapshot
        searchTitles = nil
        revisionCounter &+= 1
    }

    /// Pin spelling suggestions to the search snapshot because the active profile can change
    /// while the literal search is in flight.
    public func titleLookup() -> IdentityIndexSnapshot.SearchTitles {
        lock.lock(); defer { lock.unlock() }
        if let searchTitles { return searchTitles }
        let lookup = IdentityIndexSnapshot.SearchTitles(snapshot)
        searchTitles = lookup
        return lookup
    }

    public func revisionProvider() -> @Sendable () -> Int {
        { [weak self] in self?.revision ?? 0 }
    }

    public func sourcesProvider() -> @Sendable (MediaItem) -> [MediaSourceRef] {
        { [weak self] item in self?.current.sourceRefs(for: item) ?? [] }
    }
}

public struct PersistedIdentityIndex: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var identity: MediaIdentity
        public var source: IndexedSource

        public init(identity: MediaIdentity, source: IndexedSource) {
            self.identity = identity
            self.source = source
        }
    }

    public var entriesByAccount: [String: [Entry]]
    public var builtAtByAccount: [String: Date]
    public var listingFingerprintByAccount: [String: String]?

    public static let empty = PersistedIdentityIndex(entriesByAccount: [:], builtAtByAccount: [:])

    public init(
        entriesByAccount: [String: [Entry]], builtAtByAccount: [String: Date],
        listingFingerprintByAccount: [String: String]? = nil
    ) {
        self.entriesByAccount = entriesByAccount
        self.builtAtByAccount = builtAtByAccount
        self.listingFingerprintByAccount = listingFingerprintByAccount
    }

    public var isEmpty: Bool { entriesByAccount.isEmpty }
}

public protocol IdentityIndexStoring: Sendable {
    func load() -> PersistedIdentityIndex
    func save(_ snapshot: PersistedIdentityIndex) throws
}

public final class InMemoryIdentityIndexStore: IdentityIndexStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: PersistedIdentityIndex

    public init(_ snapshot: PersistedIdentityIndex = .empty) {
        self.snapshot = snapshot
    }

    public func load() -> PersistedIdentityIndex {
        lock.lock(); defer { lock.unlock() }
        return snapshot
    }

    public func save(_ snapshot: PersistedIdentityIndex) throws {
        lock.lock(); defer { lock.unlock() }
        self.snapshot = snapshot
    }
}

public final class FileIdentityIndexStore: IdentityIndexStoring, @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()

    public init(directory: URL? = nil, namespace: String? = nil) {
        let base = directory ?? Self.defaultDirectory()
        let suffix = namespace.map { "-\($0)" } ?? ""
        self.url = base.appendingPathComponent("identity-index-v5\(suffix).json")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    private static func defaultDirectory() -> URL {
        // On tvOS, Application Support can disappear on relaunch. Library/Caches survives
        // normal launches.
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("Plozz", isDirectory: true)
    }

    public func load() -> PersistedIdentityIndex {
        IOTimingDiagnostics.measure(.identityStoreLoad) {
            lock.lock(); defer { lock.unlock() }
            guard let data = try? IOTimingDiagnostics.measure(
                .identityStoreRead, metrics: { .init(bytes: $0.count) },
                { try Data(contentsOf: url) }
            ) else { return .empty }
            return (try? IOTimingDiagnostics.measure(
                .identityStoreDecode, metrics: { _ in .init(bytes: data.count) }
            ) {
                try JSONDecoder().decode(PersistedIdentityIndex.self, from: data)
            }) ?? .empty
        }
    }

    public func save(_ snapshot: PersistedIdentityIndex) throws {
        try IOTimingDiagnostics.measure(.identityStoreSave) {
            lock.lock(); defer { lock.unlock() }
            let data = try IOTimingDiagnostics.measure(
                .identityStoreEncode, metrics: { .init(bytes: $0.count) }
            ) {
                try JSONEncoder().encode(snapshot)
            }
            try IOTimingDiagnostics.measure(
                .identityStoreWrite, metrics: { _ in .init(bytes: data.count) }
            ) {
                try data.write(to: url, options: .atomic)
            }
        }
    }
}
