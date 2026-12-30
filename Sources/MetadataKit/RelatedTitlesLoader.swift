import CoreModels
import CoreNetworking
import Foundation
import Observation

public struct RelatedEntry: Sendable, Equatable, Identifiable {
    public let related: RelatedTitle
    public let libraryItem: MediaItem?

    public init(related: RelatedTitle, libraryItem: MediaItem?) {
        self.related = related
        self.libraryItem = libraryItem
    }

    public var id: String { related.id }
    public var isInLibrary: Bool { libraryItem != nil }
    public var isContinuation: Bool { related.isContinuation }
    public var title: String {  // l10n:content — provider/server-supplied media title
        libraryItem?.title ?? related.title
    }

    public var item: MediaItem {
        if let libraryItem { return libraryItem }
        return MediaItem(
            id: "related:\(related.id)",
            title: related.title,
            kind: related.kind,
            productionYear: related.year,
            posterURL: related.posterURL,
            providerIDs: related.providerIDs,
            availability: .unknown,
            locallyValidatedPlayableSource: false
        )
    }
}

@MainActor
@Observable
public final class RelatedTitlesLoader {
    public enum DisplayMode: Sendable, Equatable {
        case libraryOnly
        case includeExternal
    }
    private var publishedEntries: [RelatedEntry] = []
    public var entries: [RelatedEntry] { loadScope == libraryScope ? publishedEntries : [] }
    public private(set) var isLoading = false
    private var didResolve = false
    public var hasResolved: Bool { didResolve && loadScope == libraryScope }

    private let currentLibraryScope: @MainActor () -> LibraryMatchScope?
    public var libraryScope: LibraryMatchScope? { currentLibraryScope() }
    private var loadScope: LibraryMatchScope?

    private let resolver: RelatedTitlesResolver
    private let store: RelatedTitlesStore
    private let search: @Sendable (String, Int) async -> [MediaItem]
    private let indexedLibrarySources: @Sendable (MediaItem) -> [MediaSourceRef]
    private let loadIndexedItem: (@Sendable (MediaSourceRef) async -> MediaItem?)?
    private let loadIndexedBatches: [String: @Sendable ([String]) async -> [MediaItem]]
    private let now: @Sendable () -> Date
    private let displayMode: DisplayMode
    private var loadedSeedKey: String?
    private var activeLoadID: UUID?
    @ObservationIgnored private nonisolated(unsafe) var preparedRecommendations:
        (key: String, task: Task<[RelatedTitle], Never>)?

    public init(
        resolver: RelatedTitlesResolver,
        store: RelatedTitlesStore = .shared,
        search: @escaping @Sendable (String, Int) async -> [MediaItem],
        indexedLibrarySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        loadIndexedItem: (@Sendable (MediaSourceRef) async -> MediaItem?)? = nil,
        loadIndexedBatches: [String: @Sendable ([String]) async -> [MediaItem]] = [:],
        libraryScope: @escaping @MainActor () -> LibraryMatchScope? = { .unrestricted },
        displayMode: DisplayMode = .libraryOnly,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.resolver = resolver
        self.store = store
        self.search = search
        self.indexedLibrarySources = indexedLibrarySources
        self.loadIndexedItem = loadIndexedItem
        self.loadIndexedBatches = loadIndexedBatches
        self.currentLibraryScope = libraryScope
        self.displayMode = displayMode
        self.now = now
    }

    deinit {
        preparedRecommendations?.task.cancel()
    }

    public func prepareRecommendations(for item: MediaItem) {
        guard !Task.isCancelled, item.allowsTitleBasedMetadataMatching,
              item.kind == .movie || item.kind == .series else { return }
        let query = MetadataQuery(item).seriesScoped
        let key = query.enrichmentCacheKey
        guard preparedRecommendations?.key != key else { return }
        cancelRecommendationPreparation()
        let resolver = self.resolver
        let store = self.store
        let now = self.now
        preparedRecommendations = (key, Task {
            await Self.resolveTitles(for: query, key: key, resolver: resolver, store: store, now: now)
        })
    }

    public func cancelRecommendationPreparation() {
        preparedRecommendations?.task.cancel()
        preparedRecommendations = nil
    }

    public func load(for item: MediaItem, displayMode override: DisplayMode? = nil) async {
        guard !Task.isCancelled, let scope = libraryScope else { return }
        guard item.allowsTitleBasedMetadataMatching else {
            cancelRecommendationPreparation()
            activeLoadID = nil
            loadedSeedKey = nil
            loadScope = scope
            publishedEntries = []
            isLoading = false
            didResolve = true
            return
        }
        let mode = override ?? displayMode
        let query = MetadataQuery(item).seriesScoped
        let seedKey = query.enrichmentCacheKey
        let key = "\(seedKey)#\(mode == .libraryOnly ? "library" : "external")"
        guard loadedSeedKey != key || loadScope != scope else {
            cancelRecommendationPreparation()
            return
        }
        let loadID = UUID()
        activeLoadID = loadID
        loadedSeedKey = key
        loadScope = scope
        publishedEntries = []
        didResolve = false
        isLoading = true
        defer {
            if activeLoadID == loadID {
                activeLoadID = nil
                isLoading = false
                didResolve = !Task.isCancelled && libraryScope == scope
                if !didResolve { loadedSeedKey = nil }
            }
        }

        let titles = await resolvedTitles(for: query, key: seedKey)
        guard !titles.isEmpty else { return }
        guard !Task.isCancelled, activeLoadID == loadID, libraryScope == scope else { return }
        if mode == .includeExternal {
            let capabilities = MediaCapabilities.detected()
            publishedEntries = Self.collapsingExternalDuplicates(titles)
                .prefix(Self.maximumEntries)
                .map {
                    RelatedEntry(
                        related: $0,
                        libraryItem: indexedLibraryItem(
                            for: $0,
                            capabilities: capabilities, scope: scope
                        )
                    )
                }
            return
        }
        await matchToLibrary(titles, loadID: loadID, scope: scope)
    }

    public func cancel() {
        cancelRecommendationPreparation()
        guard isLoading else { return }
        activeLoadID = nil
        loadedSeedKey = nil
        isLoading = false
        didResolve = false
    }

    private func indexedLibraryItem(
        for related: RelatedTitle,
        capabilities: MediaCapabilities, scope: LibraryMatchScope
    ) -> MediaItem? {
        RelatedEntry(related: related, libraryItem: nil).item
            .retargetedToOwnedLibraryCopy(
                indexedSources: scope.scopedIndex(indexedLibrarySources),
                capabilities: capabilities
            )
    }

    package static func collapsingExternalDuplicates(
        _ titles: [RelatedTitle]
    ) -> [RelatedTitle] {
        TitleDedupe.collapsed(titles, policy: .titleAndYear)
    }

    private func resolvedTitles(for query: MetadataQuery, key: String) async -> [RelatedTitle] {
        if let prepared = preparedRecommendations, prepared.key == key {
            preparedRecommendations = nil
            return await withTaskCancellationHandler {
                await prepared.task.value
            } onCancel: {
                prepared.task.cancel()
            }
        }
        cancelRecommendationPreparation()
        return await Self.resolveTitles(for: query, key: key, resolver: resolver, store: store, now: now)
    }

    private nonisolated static func resolveTitles(
        for query: MetadataQuery, key: String, resolver: RelatedTitlesResolver,
        store: RelatedTitlesStore, now: @Sendable () -> Date
    ) async -> [RelatedTitle] {
        guard !Task.isCancelled else { return [] }
        if let cached = await store.record(for: key), !cached.isRefreshDue(now: now()) {
            return cached.titles
        }
        guard !Task.isCancelled else { return [] }
        let resolved = await resolver.relatedTitles(for: query)
        guard !Task.isCancelled else { return [] }
        await store.store(RelatedTitlesRecord(seedKey: key, titles: resolved, refreshedAt: now()))
        return resolved
    }

    private func matchToLibrary(
        _ titles: [RelatedTitle],
        loadID: UUID, scope: LibraryMatchScope
    ) async {
        let search = self.search
        let loadIndexedItem = self.loadIndexedItem
        let loadIndexedBatches = self.loadIndexedBatches
        let capabilities = MediaCapabilities.detected()
        let ordered = Array(titles.prefix(Self.maximumLookups))
        let sources = ordered.map { related -> MediaSourceRef? in
            guard loadIndexedItem != nil || !loadIndexedBatches.isEmpty,
                  let item = indexedLibraryItem(for: related, capabilities: capabilities, scope: scope) else { return nil }
            return item.sources.first { $0.accountID == item.sourceAccountID && $0.itemID == item.id }
        }
        var matched: [Int: MediaItem] = [:]
        let clock = ContinuousClock()
        var lastPublish = clock.now

        func resolvedEntries() -> (entries: [RelatedEntry], lastIndex: Int?) {
            var seen = Set<String>()
            var result: [RelatedEntry] = []
            var lastIndex: Int?
            for (index, related) in ordered.enumerated() {
                guard let item = matched[index] else { continue }
                let overlap = MediaItemIdentity.overlapKeys(for: item)
                let keys: Set<String> = overlap.isEmpty
                    ? ["\(item.sourceAccountID ?? "_"):\(item.id)"] : overlap
                guard seen.isDisjoint(with: keys) else { continue }
                seen.formUnion(keys)
                result.append(RelatedEntry(related: related, libraryItem: item))
                lastIndex = index
                if result.count == Self.maximumEntries { break }
            }
            return (result, lastIndex)
        }

        await withTaskGroup(of: LibraryLookupResult.self) { group in
            var remaining = Array(ordered.indices)
            var retries: [Int] = []
            var pending = Set<Int>()
            var indexedPending = Set<Int>()
            var activeTasks = 0

            @MainActor func addSingle(_ index: Int) {
                let related = ordered[index]
                let source = sources[index]
                group.addTask {
                    var result = LibraryLookupResult(indices: [index])
                    guard !Task.isCancelled else { return result }
                    if let source, let loadIndexedItem {
                        let native = await loadIndexedItem(source)
                        guard !Task.isCancelled else { return result }
                        if let native = Self.validatedNativeItem(native, for: related, source: source, scope: scope) {
                            result.items[index] = native
                            return result
                        }
                    }
                    for query in RelatedTitleMatcher.searchQueries(for: related) {
                        guard !Task.isCancelled else { return result }
                        let hits = await search(query, Self.searchLimit)
                        guard !Task.isCancelled else { return result }
                        let eligible = hits.filter { scope.allows(accountID: $0.sourceAccountID, libraryID: $0.libraryID) }
                        if let hit = RelatedTitleMatcher.match(related, in: eligible) {
                            result.items[index] = hit
                            return result
                        }
                    }
                    return result
                }
                activeTasks += 1
                pending.insert(index)
                if source != nil { indexedPending.insert(index) }
            }

            @MainActor func schedule(_ resolved: (entries: [RelatedEntry], lastIndex: Int?)) {
                while activeTasks < Self.concurrentLookups {
                    if !retries.isEmpty {
                        addSingle(retries.removeFirst())
                        continue
                    }
                    guard let next = remaining.first else { break }
                    let capacity = Self.maximumEntries - resolved.entries.count - indexedPending.count
                    let earlier = resolved.lastIndex.map { next < $0 } ?? false
                    guard capacity > 0 || earlier else { break }
                    if let source = sources[next], let fetch = loadIndexedBatches[source.accountID] {
                        let indices = remaining.prefix(max(1, capacity)).filter {
                            sources[$0]?.accountID == source.accountID
                        }
                        let selected = Set(indices)
                        remaining.removeAll { selected.contains($0) }
                        pending.formUnion(selected)
                        indexedPending.formUnion(selected)
                        activeTasks += 1
                        group.addTask {
                            var result = LibraryLookupResult(indices: indices)
                            guard !Task.isCancelled else { return result }
                            let ids = Array(Set(indices.compactMap { sources[$0]?.itemID })).sorted()
                            let items = await fetch(ids)
                            guard !Task.isCancelled else { return result }
                            for index in indices {
                                guard let source = sources[index] else { continue }
                                let item = items.first { $0.id == source.itemID }
                                if let native = Self.validatedNativeItem(item, for: ordered[index], source: source, scope: scope) {
                                    result.items[index] = native
                                } else {
                                    result.retries.append(index)
                                }
                            }
                            return result
                        }
                    } else {
                        remaining.removeFirst()
                        addSingle(next)
                    }
                }
            }
            schedule(([], nil))
            func schedulePublication() {
                group.addTask {
                    do { try await Task.sleep(for: Self.publishInterval) }
                    catch { return LibraryLookupResult(indices: [], isPublicationTick: true) }
                    return LibraryLookupResult(indices: [], isPublicationTick: true)
                }
            }
            if activeTasks > 0 { schedulePublication() }
            for await result in group {
                guard !Task.isCancelled, activeLoadID == loadID, libraryScope == scope else {
                    group.cancelAll()
                    return
                }
                if result.isPublicationTick {
                    let batch = resolvedEntries().entries
                    if publishedEntries != batch { publishedEntries = batch }
                    lastPublish = clock.now
                    schedulePublication()
                    continue
                }
                activeTasks -= 1
                pending.subtract(result.indices)
                indexedPending.subtract(result.indices)
                matched.merge(result.items, uniquingKeysWith: { _, fresh in fresh })
                retries.append(contentsOf: result.retries)
                retries.sort()
                let resolved = resolvedEntries()
                let batch = resolved.entries
                let full = batch.count == Self.maximumEntries
                if full, let lastIndex = resolved.lastIndex,
                   !pending.contains(where: { $0 < lastIndex }),
                   !retries.contains(where: { $0 < lastIndex }),
                   !remaining.contains(where: { $0 < lastIndex }) {
                    if publishedEntries != batch { publishedEntries = batch }
                    group.cancelAll()
                    return
                }
                schedule(resolved)
                if activeTasks == 0 {
                    if publishedEntries != batch { publishedEntries = batch }
                    group.cancelAll()
                    return
                }
                let now = clock.now
                guard full || lastPublish.duration(to: now) >= Self.publishInterval else { continue }
                lastPublish = now
                if publishedEntries != batch { publishedEntries = batch }
            }
        }
    }

    private struct LibraryLookupResult: Sendable {
        let indices: [Int]
        var isPublicationTick = false
        var items: [Int: MediaItem] = [:]
        var retries: [Int] = []
    }

    private nonisolated static func validatedNativeItem(
        _ item: MediaItem?, for related: RelatedTitle, source: MediaSourceRef, scope: LibraryMatchScope
    ) -> MediaItem? {
        guard let item else { return nil }
        let expected = RelatedEntry(related: related, libraryItem: nil).item
        guard item.id == source.itemID, item.sourceAccountID == source.accountID,
              item.locallyValidatedPlayableSource,
              HeroDiscoveryIdentityVerification.matches(expected, item) else {
            PlozzLog.app.error("Related: stale or unverified indexed copy; falling back to library search.")
            return nil
        }
        let libraryID = item.libraryID ?? source.libraryID
        guard scope.allows(accountID: source.accountID, libraryID: libraryID) else { return nil }
        return item.taggingLibrary(libraryID)
    }

    static let maximumLookups = 24
    private static let publishInterval: Duration = .milliseconds(400)
    package static let maximumEntries = 12
    package static let concurrentLookups = 6
    static let searchLimit = 8
}
