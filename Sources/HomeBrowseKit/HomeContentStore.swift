import Foundation
import CoreModels
import CoreNetworking
@_exported import HeroKit

extension HeroFreshnessCandidatePool {
    func sanitizedForPersistence() -> HeroFreshnessCandidatePool {
        durable().mapItems { $0.sanitizingArtworkCredentials() }
    }

    func orderedItems(for key: HeroConfigurationKey) -> [MediaItem] {
        InterleaveHeroStrategy().compose(
            key.sources.map { source in buckets.first { $0.source == source }?.items ?? [] },
            limit: key.maxItems
        )
    }
}

public protocol HomeContentStoring: AnyObject, Sendable {
    var persistenceScope: String { get }
    var libraryArtworkScope: String { get }
    func load() -> HomeContent?
    func save(_ content: HomeContent)
    func loadHero(for key: HeroConfigurationKey) -> [MediaItem]?
    func saveHero(_ items: [MediaItem], for key: HeroConfigurationKey)
    func loadHeroCandidatePool(for key: HeroConfigurationKey) -> HeroFreshnessCandidatePool?
    func saveHeroCandidatePool(_ pool: HeroFreshnessCandidatePool, for key: HeroConfigurationKey)
    func loadHeroExposureHistory() -> HeroExposureHistory
    func saveHeroExposureHistory(_ history: HeroExposureHistory)
    func prewarmHeroCaches()
    func clearHero()
    /// Saving an empty aggregate preserves the last good snapshot during outages. Clear it
    /// explicitly when the profile loses all sources.
    func clear()
    func clearRows()
}

public extension HomeContentStoring {
    var persistenceScope: String {
        "instance:\(ObjectIdentifier(self))"
    }

    var libraryArtworkScope: String { persistenceScope }

    func loadHeroCandidatePool(for key: HeroConfigurationKey) -> HeroFreshnessCandidatePool? { nil }
    func saveHeroCandidatePool(_ pool: HeroFreshnessCandidatePool, for key: HeroConfigurationKey) {
        saveHero(pool.durable().orderedItems(for: key), for: key)
    }
    func loadHeroExposureHistory() -> HeroExposureHistory { HeroExposureHistory() }
    func saveHeroExposureHistory(_ history: HeroExposureHistory) {}
    func prewarmHeroCaches() {}
}

public actor HomeContentPrewarmer {
    public static let shared = HomeContentPrewarmer()

    public init() {}

    package func rows(from store: HomeContentStore) -> HomeContent? {
        store.load()
    }

    package func replaceRows(_ content: HomeContent?, in store: HomeContentStore) {
        if let content, !content.isEmpty { store.save(content) }
        else { store.clearRows() }
    }

    package func exposureHistory(for store: HomeContentStore) -> HeroExposureHistory {
        store.loadHeroExposureHistory()
    }

    package func recordExposure(_ item: MediaItem, in store: HomeContentStore) {
        var history = store.loadHeroExposureHistory()
        history.record(item)
        store.saveHeroExposureHistory(history)
    }

    public func prepare(makeStore: @Sendable () -> any HomeContentStoring) {
        guard !Task.isCancelled else { return }
        let store = makeStore()
        _ = store.load()
        guard !Task.isCancelled else { return }
        store.prewarmHeroCaches()
    }
}

public struct HeroConfigurationKey: Codable, Hashable, Sendable {
    public var allowsDiscovery: Bool
    public var sources: [HeroSourceKind]
    public var maxItems: Int
    public var hideWatched: Bool
    public var watchlistDiscoveryEnabled: Bool
    public var discoverySources: [HeroDiscoverySource]
    public var discoveryContentVersion: Int
    public var metadataLanguage: String
    /// An empty selection means all visible libraries. Key on the selection, not the resolved
    /// list, which changes as servers finish loading.
    public var randomLibraryKeys: Set<String>
    public var collections: [HeroCollectionSelection]

    public init(settings: HeroSettings?, language: String = "en") {
        allowsDiscovery = settings?.allowsDiscovery ?? true
        metadataLanguage = settings?.isActive == true && settings?.isEnabled(.featured) == true
            ? Locale.canonicalLanguageIdentifier(from: language) : "en"
        guard let settings, settings.isActive else {
            sources = []
            maxItems = 0
            hideWatched = false
            watchlistDiscoveryEnabled = false
            discoverySources = []
            discoveryContentVersion = 0
            randomLibraryKeys = []
            collections = []
            return
        }
        sources = settings.sources
        maxItems = settings.maxItems
        hideWatched = settings.hideWatched
        watchlistDiscoveryEnabled = settings.isEnabled(.watchlist)
            && settings.watchlistDiscoveryEnabled
        discoverySources = settings.isEnabled(.featured) ? settings.discoverySources : []
        discoveryContentVersion = settings.isEnabled(.featured) ? HeroDiscoveryRecency.contentVersion : 0
        randomLibraryKeys = settings.isEnabled(.randomFromLibrary)
            ? settings.randomLibraryKeys
            : []
        collections = settings.isEnabled(.collection)
            ? HeroCollectionSelection.normalized(settings.collections) : []
    }

    private enum CodingKeys: String, CodingKey {
        case sources, maxItems, hideWatched, randomLibraryKeys, watchlistDiscoveryEnabled, discoverySources
        case discoveryContentVersion, metadataLanguage
        case collections
        case allowsDiscovery
    }

    private enum LegacyCodingKeys: String, CodingKey { case collection }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        allowsDiscovery = try container.decodeIfPresent(Bool.self, forKey: .allowsDiscovery) ?? true
        sources = try container.decode([HeroSourceKind].self, forKey: .sources)
        metadataLanguage = sources.contains(.featured)
            ? try container.decodeIfPresent(String.self, forKey: .metadataLanguage) ?? "en" : "en"
        maxItems = try container.decode(Int.self, forKey: .maxItems)
        hideWatched = try container.decode(Bool.self, forKey: .hideWatched)
        watchlistDiscoveryEnabled = try container.decodeIfPresent(
            Bool.self, forKey: .watchlistDiscoveryEnabled
        ) ?? false
        let discoveryNames = try container.decodeIfPresent([String].self, forKey: .discoverySources)
            ?? HeroDiscoverySource.defaultSelection.map(\.rawValue)
        discoverySources = sources.contains(.featured)
            ? HeroDiscoverySource.normalized(discoveryNames.compactMap(HeroDiscoverySource.init(rawValue:)))
            : []
        discoveryContentVersion = sources.contains(.featured)
            ? try container.decodeIfPresent(Int.self, forKey: .discoveryContentVersion) ?? 0
            : 0
        randomLibraryKeys =
            ((try? container.decodeIfPresent(
                Set<String>.self,
                forKey: .randomLibraryKeys
            )) ?? nil) ?? []
        if sources.contains(.collection) {
            if container.contains(.collections) {
                collections = HeroCollectionSelection.normalized(
                    try container.decodeIfPresent([HeroCollectionSelection].self, forKey: .collections) ?? []
                )
            } else {
                let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
                collections = try legacy.decodeIfPresent(HeroCollectionSelection.self, forKey: .collection)
                    .map { [$0] } ?? []
            }
        } else {
            collections = []
        }
    }
}

public final class HomeContentStore: HomeContentStoring, @unchecked Sendable {
    private let directory: URL?
    private let fileURL: URL?
    private let heroFileURL: URL?
    private let heroExposureFileURL: URL?
    private let legacyWatchlistSeedFileURL: URL?
    private let legacyWatchlistSourceFileURL: URL?
    private let maxItemsPerRow: Int
    private let maxWatchlistItems: Int
    private let maxAge: TimeInterval
    private let heroMaxAge: TimeInterval
    private let validationScope: String?

    package var isFileBacked: Bool { fileURL != nil }

    public var persistenceScope: String {
        fileURL?.standardizedFileURL.path
            ?? "disabled:\(ObjectIdentifier(self))"
    }

    public var libraryArtworkScope: String {
        fileURL.map { "home-profile:\($0.lastPathComponent)" } ?? persistenceScope
    }

    private struct Stored: Codable {
        var content: HomeContent
        var savedAt: Date
        var recentSavedAt: Date?
        var validationScope: String?
        var previews: HomeSectionPreviews?

        var globalRows: HomeContent? { content.isEmpty ? nil : content }
    }

    private struct StoredHero: Codable {
        var key: HeroConfigurationKey
        var items: [MediaItem]
        var savedAt: Date
        var candidatePool: HeroFreshnessCandidatePool? = nil
    }

    private struct StoredLegacyWatchlistSeed: Codable {
        var items: [MediaItem]
        var savedAt: Date
    }

    private static let schemaDirName = "plozz-home-content-v6"
    private static let schemaDirPrefix = "plozz-home-content"
    private static let legacySeedSourceSchemaDirName = "plozz-home-content-v5"
    private static let legacyWatchlistSeedSuffix = "-legacy-watchlist-seed"

    private static let maximumMemoScopes = 2
    private static let lock = NSLock()
    private static let mutationLock = NSLock()
    private static var didCleanup = false
    private static var memo: [String: Stored?] = [:]
    private static var memoRevision: [String: UInt64] = [:]
    private static var heroMemo: [String: StoredHero?] = [:]
    private static var heroMemoRevision: [String: UInt64] = [:]
    private static var heroClearRevision: [String: UInt64] = [:]
    private static var heroExposureMemo: [String: HeroExposureHistory] = [:]

    private struct Prepared<Value> {
        let revision: UInt64
        let value: Value?

        static func current(
            _ shared: Value??, revision: UInt64, retaining local: inout Self?
        ) -> Self? {
            if let shared { local = Self(revision: revision, value: shared) }
            else if local?.revision != revision { local = nil }
            return local
        }
    }

    private var preparedRows: Prepared<Stored>?
    private var preparedHero: Prepared<StoredHero>?

    private func rowEntryLocked(_ path: String) -> Prepared<Stored>? {
        .current(Self.memo[path], revision: Self.memoRevision[path, default: 0], retaining: &preparedRows)
    }

    private func heroEntryLocked(_ path: String) -> Prepared<StoredHero>? {
        .current(Self.heroMemo[path], revision: Self.heroMemoRevision[path, default: 0], retaining: &preparedHero)
    }

    public init(
        namespace: String? = nil,
        directory: URL? = HomeContentStore.defaultDirectory(),
        maxItemsPerRow: Int = 30,
        maxWatchlistItems: Int = 10_000,
        maxAge: TimeInterval = 60 * 60 * 24 * 14,
        heroMaxAge: TimeInterval = 60 * 60 * 24,
        validationScope: String? = nil
    ) {
        self.directory = directory
        self.validationScope = validationScope
        self.maxItemsPerRow = maxItemsPerRow
        self.maxWatchlistItems = maxWatchlistItems
        self.maxAge = maxAge
        self.heroMaxAge = heroMaxAge
        guard let directory else {
            self.fileURL = nil
            self.heroFileURL = nil
            self.heroExposureFileURL = nil
            self.legacyWatchlistSeedFileURL = nil
            self.legacyWatchlistSourceFileURL = nil
            return
        }
        let dir = directory.appendingPathComponent(Self.schemaDirName, isDirectory: true)
        let name = SettingsKey.scoped("home-content", namespace: namespace)
        let safe = Data(name.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        self.fileURL = dir.appendingPathComponent(safe).appendingPathExtension("json")
        self.heroFileURL = dir
            .appendingPathComponent(safe + "-hero")
            .appendingPathExtension("json")
        self.heroExposureFileURL = dir
            .appendingPathComponent(safe + "-hero-exposure")
            .appendingPathExtension("json")
        self.legacyWatchlistSeedFileURL = dir
            .appendingPathComponent(
                safe + Self.legacyWatchlistSeedSuffix
            )
            .appendingPathExtension("json")
        self.legacyWatchlistSourceFileURL = directory
            .appendingPathComponent(
                Self.legacySeedSourceSchemaDirName,
                isDirectory: true
            )
            .appendingPathComponent(safe)
            .appendingPathExtension("json")
    }

    private func prepareDirectory() {
        if let directory { Self.cleanupSupersededCachesOnce(besideSchemaDirIn: directory) }
    }

    private func visible(_ stored: Stored?) -> Stored? {
        guard var stored, stored.validationScope == validationScope,
              Date().timeIntervalSince(stored.savedAt) < maxAge else { return nil }
        if let date = stored.recentSavedAt, Date().timeIntervalSince(date) >= maxAge {
            stored.content.latest = []
            stored.content.recentlyAddedCandidates = nil
        }
        return stored
    }

    package var cachedRows: HomeContent? {
        guard let fileURL else { return nil }
        return visible(Self.lock.withLock { rowEntryLocked(fileURL.path)?.value })?.globalRows
    }

    package func launchRows(accounts: [ResolvedAccount], visibility: HomeLibraryVisibility) -> HomeContent? {
        guard let fileURL else { return nil }
        guard let stored = visible(Self.lock.withLock { rowEntryLocked(fileURL.path)?.value }) else { return nil }
        var content = stored.content
        if let previews = stored.previews {
            previews.restore(into: &content, accounts: accounts, visibility: visibility, since: Date().addingTimeInterval(-maxAge))
        } else {
            // Legacy snapshots don't identify the viewer or library visibility.
            content.latest = []
            content.recentlyAddedCandidates = nil
            content.libraries = []
        }
        return content.isEmpty ? nil : content
    }

    package var needsLaunchPreparation: Bool {
        guard let fileURL, let heroFileURL, let heroExposureFileURL else { return false }
        return Self.lock.withLock {
            let rows = rowEntryLocked(fileURL.path)
            let hero = heroEntryLocked(heroFileURL.path)
            return rows == nil || hero == nil || Self.heroExposureMemo[heroExposureFileURL.path] == nil
        }
    }

    public func load() -> HomeContent? {
        prepareDirectory()
        return loadStored(readSnapshot: readSnapshot(at:))
    }

    package func load(readSnapshot: (URL) -> HomeContent?) -> HomeContent? {
        loadStored { url in readSnapshot(url).map { Stored(content: $0, savedAt: Date()) } }
    }

    private func loadStored(readSnapshot: (URL) -> Stored?) -> HomeContent? {
        IOTimingDiagnostics.measure(.homeStoreLoad) {
            guard let fileURL else { return nil }
            let key = fileURL.path
            Self.lock.lock()
            if let cached = rowEntryLocked(key) {
                Self.lock.unlock()
                return visible(cached.value)?.globalRows
            }
            let revision = Self.memoRevision[key, default: 0]
            Self.lock.unlock()
            let result = readSnapshot(fileURL)
            let current = Self.lock.withLock {
                if Self.memoRevision[key, default: 0] == revision {
                    Self.remember(result, for: key, in: &Self.memo)
                }
                return rowEntryLocked(key)?.value
            }
            return visible(current)?.globalRows
        }
    }

    private static func remember<Value>(_ value: Value, for key: String, in cache: inout [String: Value]) {
        if cache.index(forKey: key) == nil, cache.count >= maximumMemoScopes, let old = cache.keys.first {
            cache.removeValue(forKey: old)
        }
        cache.updateValue(value, forKey: key)
    }

    public func loadLegacyWatchlistSeed() -> [MediaItem]? {
        guard validationScope == nil else { return nil }
        prepareDirectory()
        guard let legacyWatchlistSeedFileURL,
              let data = try? Data(contentsOf: legacyWatchlistSeedFileURL),
              let stored = try? JSONDecoder().decode(
                  StoredLegacyWatchlistSeed.self,
                  from: data
              )
        else { return nil }
        guard Date().timeIntervalSince(stored.savedAt) < maxAge else {
            try? FileManager.default.removeItem(
                at: legacyWatchlistSeedFileURL
            )
            return []
        }
        return stored.items
    }

    public func clearLegacyWatchlistSeed() {
        guard validationScope == nil else { return }
        prepareDirectory()
        guard let legacyWatchlistSeedFileURL else { return }
        try? FileManager.default.removeItem(at: legacyWatchlistSeedFileURL)
    }

    /// An unreadable sidecar is not an empty watchlist. Keep migration pending until the legacy
    /// data can be recovered.
    public var hasPendingLegacyWatchlistSeed: Bool {
        guard validationScope == nil else { return false }
        prepareDirectory()
        if let legacyWatchlistSeedFileURL,
           FileManager.default.fileExists(
               atPath: legacyWatchlistSeedFileURL.path
           ) {
            return loadLegacyWatchlistSeed() == nil
        }
        guard let legacyWatchlistSourceFileURL else { return false }
        return FileManager.default.fileExists(
            atPath: legacyWatchlistSourceFileURL.path
        )
    }

    private func readSnapshot(at fileURL: URL) -> Stored? {
        guard let data = try? IOTimingDiagnostics.measure(
            .homeStoreRead, metrics: { .init(bytes: $0.count) },
            { try Data(contentsOf: fileURL) }
        ),
              let stored = try? IOTimingDiagnostics.measure(
                  .homeStoreDecode, metrics: { _ in .init(bytes: data.count) },
                  { try JSONDecoder().decode(Stored.self, from: data) }
              )
        else { return nil }
        var result = stored
        result.content.libraries.removeAll(where: \.isRetiredCollectionShortcut)
        return result
    }

    public func clear() {
        guard let fileURL else { return }
        Self.mutationLock.lock()
        defer { Self.mutationLock.unlock() }
        try? FileManager.default.removeItem(at: fileURL)
        if let heroFileURL { try? FileManager.default.removeItem(at: heroFileURL) }
        Self.lock.lock()
        Self.memoRevision[fileURL.path, default: 0] &+= 1
        Self.remember(nil, for: fileURL.path, in: &Self.memo)
        if let heroFileURL {
            Self.heroMemoRevision[heroFileURL.path, default: 0] &+= 1
            Self.heroClearRevision[heroFileURL.path, default: 0] &+= 1
            Self.remember(nil, for: heroFileURL.path, in: &Self.heroMemo)
        }
        Self.lock.unlock()
    }

    public func clearRows() {
        guard let fileURL else { return }
        Self.mutationLock.lock()
        defer { Self.mutationLock.unlock() }
        try? FileManager.default.removeItem(at: fileURL)
        Self.lock.lock()
        Self.memoRevision[fileURL.path, default: 0] &+= 1
        Self.remember(nil, for: fileURL.path, in: &Self.memo)
        Self.lock.unlock()
    }

    public func save(_ content: HomeContent) {
        save(content, previewScope: nil)
    }

    package func save(
        _ content: HomeContent, previewScope: HomeSectionPreviews.Scope?,
        preserveRecentAge: Bool = false, preserveDiscovery: Bool = false
    ) {
        guard let fileURL else { return }
        let bounded = content.bounded(
            perRow: maxItemsPerRow, watchlistLimit: maxWatchlistItems, hideWatched: previewScope?.hideWatched == true
        ).sanitizedForPersistence()
        let previous = visible(Self.lock.withLock { rowEntryLocked(fileURL.path)?.value })
        var stored = Stored(
            content: bounded,
            savedAt: Date(),
            recentSavedAt: preserveRecentAge ? previous?.recentSavedAt ?? previous?.savedAt ?? .distantPast : nil,
            validationScope: validationScope,
            previews: previewScope.map { scope in
                HomeSectionPreviews(bounded, scope: scope, previous: previous?.previews)
            }
        )
        if preserveDiscovery, let previous {
            stored.content.latest = previous.content.latest
            stored.content.recentlyAddedCandidates = previous.content.recentlyAddedCandidates
            stored.content.libraries = previous.content.libraries
            stored.previews = previous.previews
            stored.recentSavedAt = previous.recentSavedAt ?? previous.savedAt
        }
        persist(stored, at: fileURL)
    }

    package func retirePreviews(_ rows: Set<HomeRowID>, libraries: Set<String>, scope: HomeSectionPreviews.Scope) {
        guard let fileURL, var stored = visible(Self.lock.withLock { rowEntryLocked(fileURL.path)?.value }),
              stored.previews == nil || stored.previews?.scope == scope else { return }
        if rows.contains(.global(.recentlyAdded)) {
            stored.content.latest = []
            stored.content.recentlyAddedCandidates = nil
        }
        stored.content.libraries.removeAll { libraries.contains($0.key) }
        stored.previews?.remove(rows)
        persist(stored, at: fileURL)
    }

    private func persist(_ stored: Stored, at fileURL: URL) {
        do {
            let data = try JSONEncoder().encode(stored)
            Self.mutationLock.lock()
            defer { Self.mutationLock.unlock() }
            let persisted = try JSONDecoder().decode(Stored.self, from: data)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
            Self.lock.withLock {
                Self.memoRevision[fileURL.path, default: 0] &+= 1
                Self.remember(persisted, for: fileURL.path, in: &Self.memo)
            }
        } catch { PlozzLog.app.error("Home snapshot could not be saved") }
    }

    public func loadHero(for key: HeroConfigurationKey) -> [MediaItem]? {
        heroItems(for: key, cacheOnly: false)
    }

    package func heroItems(for key: HeroConfigurationKey, cacheOnly: Bool) -> [MediaItem]? {
        guard let stored = loadStoredHero(cacheOnly: cacheOnly),
              stored.key == key, !stored.items.isEmpty else { return nil }
        return stored.items
    }

    public func loadHeroCandidatePool(for key: HeroConfigurationKey) -> HeroFreshnessCandidatePool? {
        heroPool(for: key, cacheOnly: false)
    }

    package struct HeroRetention {
        fileprivate let clearRevision: UInt64
        fileprivate let expiresAt: Date
    }

    package func retention(for key: HeroConfigurationKey) -> HeroRetention? {
        guard let path = heroFileURL?.path else { return nil }
        return Self.lock.withLock {
            guard let stored = heroEntryLocked(path)?.value, stored.key == key else { return nil }
            return HeroRetention(clearRevision: Self.heroClearRevision[path, default: 0],
                                 expiresAt: stored.savedAt.addingTimeInterval(heroMaxAge))
        }
    }

    package func permits(_ retention: HeroRetention) -> Bool {
        guard let path = heroFileURL?.path, Date() < retention.expiresAt else { return false }
        return Self.lock.withLock { Self.heroClearRevision[path, default: 0] == retention.clearRevision }
    }

    package func heroPool(for key: HeroConfigurationKey, cacheOnly: Bool) -> HeroFreshnessCandidatePool? {
        guard let stored = loadStoredHero(cacheOnly: cacheOnly), stored.key == key,
              let pool = stored.candidatePool?.durable(), !pool.isEmpty else { return nil }
        return pool
    }

    package var cachedExposure: HeroExposureHistory? {
        guard let heroExposureFileURL else { return HeroExposureHistory() }
        return Self.lock.withLock { Self.heroExposureMemo[heroExposureFileURL.path] }
    }

    public func prewarmHeroCaches() {
        _ = loadStoredHero()
        _ = loadHeroExposureHistory()
    }

    public func loadHeroExposureHistory() -> HeroExposureHistory {
        guard let heroExposureFileURL else { return HeroExposureHistory() }
        let path = heroExposureFileURL.path
        Self.lock.lock()
        let memoized = Self.heroExposureMemo[path]
        Self.lock.unlock()
        if let memoized { return memoized }
        let loaded: HeroExposureHistory
        do {
            loaded = try JSONDecoder().decode(
                HeroExposureHistory.self, from: Data(contentsOf: heroExposureFileURL)
            )
        } catch {
            let failure = error as NSError
            if failure.domain != NSCocoaErrorDomain || failure.code != NSFileReadNoSuchFileError {
                PlozzLog.app.error("Hero exposure history could not be loaded")
            }
            loaded = HeroExposureHistory()
        }
        Self.lock.lock()
        let current = Self.heroExposureMemo[path] ?? loaded
        Self.heroExposureMemo[path] = current
        Self.lock.unlock()
        return current
    }

    public func saveHeroExposureHistory(_ history: HeroExposureHistory) {
        guard let heroExposureFileURL else { return }
        do {
            let data = try JSONEncoder().encode(history)
            try FileManager.default.createDirectory(
                at: heroExposureFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: heroExposureFileURL, options: .atomic)
            Self.lock.lock()
            Self.heroExposureMemo[heroExposureFileURL.path] = history
            Self.lock.unlock()
        } catch {
            PlozzLog.app.error("Hero exposure history could not be saved")
        }
    }

    private func loadStoredHero(cacheOnly: Bool = false) -> StoredHero? {
        guard let heroFileURL else { return nil }
        let path = heroFileURL.path
        Self.lock.lock()
        let memoized = heroEntryLocked(path)
        let revision = Self.heroMemoRevision[path, default: 0]
        Self.lock.unlock()

        let stored: StoredHero?
        if let memoized {
            stored = memoized.value
        } else {
            guard !cacheOnly else { return nil }
            stored = readHero(at: heroFileURL)
            Self.lock.lock()
            if Self.heroMemoRevision[path, default: 0] == revision {
                Self.remember(stored, for: path, in: &Self.heroMemo)
                preparedHero = Prepared(revision: revision, value: stored)
            }
            Self.lock.unlock()
        }
        Self.lock.lock()
        let isCurrent = Self.heroMemoRevision[path, default: 0] == revision
        Self.lock.unlock()
        guard isCurrent else { return nil }
        guard let stored else { return nil }
        guard Date().timeIntervalSince(stored.savedAt) < heroMaxAge else { return nil }
        return stored
    }

    public func clearHero() {
        guard let heroFileURL else { return }
        Self.mutationLock.lock()
        defer { Self.mutationLock.unlock() }
        try? FileManager.default.removeItem(at: heroFileURL)
        Self.lock.lock()
        Self.heroMemoRevision[heroFileURL.path, default: 0] &+= 1
        Self.heroClearRevision[heroFileURL.path, default: 0] &+= 1
        Self.remember(nil, for: heroFileURL.path, in: &Self.heroMemo)
        Self.lock.unlock()
    }

    public func saveHero(_ items: [MediaItem], for key: HeroConfigurationKey) {
        saveHero(items, candidatePool: nil, for: key)
    }

    public func saveHeroCandidatePool(_ pool: HeroFreshnessCandidatePool, for key: HeroConfigurationKey) {
        let durable = pool.sanitizedForPersistence()
        guard !durable.isEmpty else { return }
        saveHero(durable.orderedItems(for: key), candidatePool: durable, for: key)
    }

    private func saveHero(
        _ items: [MediaItem],
        candidatePool: HeroFreshnessCandidatePool?,
        for key: HeroConfigurationKey
    ) {
        IOTimingDiagnostics.measure(
            .homeHeroSave, metrics: { _ in .init(items: items.count) }
        ) {
            guard let heroFileURL, !items.isEmpty else { return }
            let stored = IOTimingDiagnostics.measure(
                .homeHeroSanitize, metrics: { .init(items: $0.items.count) }
            ) {
                StoredHero(
                    key: key,
                    items: Array(items.prefix(max(key.maxItems, 1))).map {
                        $0.sanitizingArtworkCredentials()
                    },
                    savedAt: Date(),
                    candidatePool: candidatePool
                )
            }
            guard let data = try? IOTimingDiagnostics.measure(
                .homeHeroEncode, metrics: { .init(bytes: $0.count) },
                { try JSONEncoder().encode(stored) }
            ) else { return }
            do {
                Self.mutationLock.lock()
                defer { Self.mutationLock.unlock() }
                let persisted = try JSONDecoder().decode(StoredHero.self, from: data)
                try IOTimingDiagnostics.measure(.homeHeroMkdir) {
                    try FileManager.default.createDirectory(
                        at: heroFileURL.deletingLastPathComponent(), withIntermediateDirectories: true
                    )
                }
                try IOTimingDiagnostics.measure(
                    .homeHeroWrite, metrics: { _ in .init(items: stored.items.count, bytes: data.count) }
                ) { try data.write(to: heroFileURL, options: .atomic) }
                Self.lock.withLock {
                    Self.heroMemoRevision[heroFileURL.path, default: 0] &+= 1
                    Self.remember(persisted, for: heroFileURL.path, in: &Self.heroMemo)
                }
            } catch { PlozzLog.app.error("Home hero could not be saved") }
        }
    }

    private func readHero(at fileURL: URL) -> StoredHero? {
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode(StoredHero.self, from: data)
        else { return nil }
        return stored
    }

    private static func cleanupSupersededCachesOnce(besideSchemaDirIn parent: URL) {
        lock.lock()
        if didCleanup { lock.unlock(); return }
        didCleanup = true
        lock.unlock()
        cleanupSupersededCaches(besideSchemaDirIn: parent)
    }

    package static func cleanupSupersededCaches(besideSchemaDirIn parent: URL) {
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: nil
        ) else { return }
        for dir in dirs where dir.lastPathComponent != schemaDirName
            && dir.lastPathComponent.hasPrefix(schemaDirPrefix) {
            if dir.lastPathComponent == legacySeedSourceSchemaDirName {
                let current = parent.appendingPathComponent(
                    schemaDirName,
                    isDirectory: true
                )
                guard migrateLegacyWatchlistSeeds(
                    from: dir,
                    to: current
                ) else {
                    continue
                }
            }
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private static func migrateLegacyWatchlistSeeds(
        from legacyDirectory: URL,
        to currentDirectory: URL
    ) -> Bool {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: legacyDirectory,
            includingPropertiesForKeys: nil
        ) else { return false }

        var succeeded = true
        for file in files where file.pathExtension == "json" {
            let stem = file.deletingPathExtension().lastPathComponent
            if stem.hasSuffix("-hero") {
                do {
                    try FileManager.default.removeItem(at: file)
                } catch {
                    succeeded = false
                }
                continue
            }
            guard let data = try? Data(contentsOf: file),
                  let stored = try? JSONDecoder().decode(Stored.self, from: data)
            else {
                succeeded = false
                continue
            }

            let destination = currentDirectory
                .appendingPathComponent(
                    stem + legacyWatchlistSeedSuffix
                )
                .appendingPathExtension("json")
            var sidecarIsValid = false
            if FileManager.default.fileExists(atPath: destination.path) {
                if let existing = try? Data(contentsOf: destination),
                   (try? JSONDecoder().decode(
                       StoredLegacyWatchlistSeed.self,
                       from: existing
                   )) != nil {
                    sidecarIsValid = true
                }
            }
            if !sidecarIsValid {
                let seed = StoredLegacyWatchlistSeed(
                    items: stored.content.watchlist
                        .filter { $0.kind == .movie || $0.kind == .series }
                        .map { $0.sanitizingArtworkCredentials() },
                    savedAt: stored.savedAt
                )
                guard let encoded = try? JSONEncoder().encode(seed) else {
                    succeeded = false
                    continue
                }
                do {
                    try FileManager.default.createDirectory(
                        at: currentDirectory,
                        withIntermediateDirectories: true
                    )
                    try encoded.write(to: destination, options: .atomic)
                    sidecarIsValid = true
                } catch {
                    succeeded = false
                }
            }
            if sidecarIsValid {
                do {
                    try FileManager.default.removeItem(at: file)
                } catch {
                    succeeded = false
                }
            }
        }
        return succeeded
    }

    public static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    }
}

public final class InMemoryHomeContentStore: HomeContentStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var content: HomeContent?
    private var hero: (key: HeroConfigurationKey, items: [MediaItem])?
    private var heroCandidatePool: (key: HeroConfigurationKey, pool: HeroFreshnessCandidatePool)?
    private var heroExposureHistory = HeroExposureHistory()

    public init(_ initial: HomeContent? = nil) {
        self.content = initial
    }

    public func load() -> HomeContent? {
        lock.lock(); defer { lock.unlock() }
        return content.flatMap { $0.isEmpty ? nil : $0 }
    }

    public func save(_ content: HomeContent) {
        lock.lock(); defer { lock.unlock() }
        self.content = content
    }

    public func clear() {
        lock.lock(); defer { lock.unlock() }
        content = nil
        hero = nil
        heroCandidatePool = nil
    }

    public func clearRows() {
        lock.lock(); defer { lock.unlock() }
        content = nil
    }

    public func loadHero(for key: HeroConfigurationKey) -> [MediaItem]? {
        lock.lock(); defer { lock.unlock() }
        guard hero?.key == key else { return nil }
        return hero?.items
    }

    public func saveHero(_ items: [MediaItem], for key: HeroConfigurationKey) {
        lock.lock(); defer { lock.unlock() }
        hero = items.isEmpty ? nil : (key, items)
        heroCandidatePool = nil
    }

    public func loadHeroCandidatePool(for key: HeroConfigurationKey) -> HeroFreshnessCandidatePool? {
        lock.lock(); defer { lock.unlock() }
        return heroCandidatePool?.key == key ? heroCandidatePool?.pool : nil
    }

    public func saveHeroCandidatePool(_ pool: HeroFreshnessCandidatePool, for key: HeroConfigurationKey) {
        let durable = pool.sanitizedForPersistence()
        guard !durable.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        heroCandidatePool = (key, durable)
        hero = (key, durable.orderedItems(for: key))
    }

    public func loadHeroExposureHistory() -> HeroExposureHistory {
        lock.lock(); defer { lock.unlock() }
        return heroExposureHistory
    }

    public func saveHeroExposureHistory(_ history: HeroExposureHistory) {
        lock.lock(); defer { lock.unlock() }
        heroExposureHistory = history
    }

    public func clearHero() {
        lock.lock(); defer { lock.unlock() }
        hero = nil
        heroCandidatePool = nil
    }
}

public final class NoOpHomeContentStore: HomeContentStoring, @unchecked Sendable {
    public init() {}
    public func load() -> HomeContent? { nil }
    public func save(_ content: HomeContent) {}
    public func loadHero(for key: HeroConfigurationKey) -> [MediaItem]? { nil }
    public func saveHero(_ items: [MediaItem], for key: HeroConfigurationKey) {}
    public func clearHero() {}
    public func clear() {}
    public func clearRows() {}
}
