import Foundation
import Observation
import CoreModels

actor IdentityIndexPersistence {
    static let shared = IdentityIndexPersistence()

    private let makeStore: @Sendable (String?) -> any IdentityIndexStoring
    private var stores: [String?: any IdentityIndexStoring] = [:]
    private var newestSaveGeneration: [String?: UInt64] = [:]

    init(makeStore: @escaping @Sendable (String?) -> any IdentityIndexStoring = {
        FileIdentityIndexStore(namespace: $0)
    }) {
        self.makeStore = makeStore
    }

    private func store(for namespace: String?) -> any IdentityIndexStoring {
        if let store = stores[namespace] { return store }
        let store = makeStore(namespace)
        stores[namespace] = store
        return store
    }

    func load(namespace: String?) throws -> PersistedIdentityIndex {
        try Task.checkCancellation()
        return IOTimingDiagnostics.measure(
            .identityModelLoad,
            metrics: { .init(items: $0.entriesByAccount.values.reduce(0) { $0 + $1.count }) }
        ) {
            store(for: namespace).load()
        }
    }

    func save(_ snapshot: PersistedIdentityIndex, namespace: String?, generation: UInt64) throws {
        try Task.checkCancellation()
        guard generation > newestSaveGeneration[namespace, default: 0] else { return }
        newestSaveGeneration[namespace] = generation
        try IOTimingDiagnostics.measure(
            .identityModelSave,
            metrics: { _ in .init(items: snapshot.entriesByAccount.values.reduce(0) { $0 + $1.count }) }
        ) {
            try store(for: namespace).save(snapshot)
        }
    }
}

@MainActor
@Observable
public final class IdentityIndexModel {
    @ObservationIgnored
    private let activeAccounts: @MainActor () -> [ResolvedAccount]
    @ObservationIgnored
    private let namespace: @MainActor () -> String?
    @ObservationIgnored
    private let onPublish: @MainActor () -> Void
    @ObservationIgnored
    private let isWarmingAllowed: @MainActor () -> Bool
    @ObservationIgnored
    private let now: @Sendable () -> Date

    public init(
        activeAccounts: @escaping @MainActor () -> [ResolvedAccount],
        namespace: @escaping @MainActor () -> String?,
        onPublish: @escaping @MainActor () -> Void,
        isWarmingAllowed: @escaping @MainActor () -> Bool = { true },
        persistenceStore: (any IdentityIndexStoring)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.now = now
        _identityIndex = IdentityIndex(now: now)
        self.activeAccounts = activeAccounts
        self.namespace = namespace
        self.onPublish = onPublish
        self.isWarmingAllowed = isWarmingAllowed
        if let persistenceStore {
            self.persistence = IdentityIndexPersistence(makeStore: { _ in persistenceStore })
        } else {
            self.persistence = .shared
        }
    }


    @ObservationIgnored
    private var _identityIndex: IdentityIndex

    @ObservationIgnored
    private let persistence: IdentityIndexPersistence
    @ObservationIgnored
    private var persistedIndexLoadTask: Task<PersistedIdentityIndex, Error>?
    private static var globalPersistenceGeneration: UInt64 = 0

    @ObservationIgnored
    private var didRestorePersistedIndex = false

    @ObservationIgnored
    private var identityWarmTask: Task<Void, Never>?

    @ObservationIgnored
    private var identityWarmGeneration = 0

    @ObservationIgnored
    private var publishedIndexRevision: UInt64 = 0

    public private(set) var identitySnapshot: IdentityIndexSnapshot = .empty

    @ObservationIgnored
    public let identitySnapshotStore = IdentityIndexSnapshotStore()

    public var identitySourcesProvider: @Sendable (MediaItem) -> [MediaSourceRef] {
        identitySnapshotStore.sourcesProvider()
    }

    public var identityRevisionProvider: @Sendable () -> Int {
        identitySnapshotStore.revisionProvider()
    }

    @ObservationIgnored
    private var identityWarmKey: String?

    /// Restored accounts look warm before verification. Keep them pending across task
    /// cancellation until a live scan completes.
    @ObservationIgnored
    private var accountsAwaitingLaunchVerification: Set<String> = []

    private let identityIndexTTL: TimeInterval = 600

    private let identityChunkSize = 200
    private let identityMaxItemsPerLibrary = 10_000

    private let identityWarmFanoutLimit = 5

    public func warmIdentityIndex(force: Bool = false) {
        guard isWarmingAllowed() else {
            identityWarmTask?.cancel()
            return
        }
        let resolved = activeAccounts()
        guard !resolved.isEmpty else { return }
        let activeIDs = Set(resolved.map(\.account.id))
        let serverInfo = resolved.sourceServerInfo()
        let index = _identityIndex
        let ttl = identityIndexTTL
        let chunkSize = identityChunkSize
        let maxPerLibrary = identityMaxItemsPerLibrary
        let storeNamespace = namespace()
        let persistence = persistence
        let fanoutLimit = identityWarmFanoutLimit

        let warmKey = activeIDs.sorted().joined(separator: ",")
        if !force,
           let running = identityWarmTask,
           !running.isCancelled,
           identityWarmKey == warmKey {
            return
        }
        identityWarmKey = warmKey
        identityWarmTask?.cancel()
        identityWarmGeneration &+= 1
        let warmGeneration = identityWarmGeneration
        Self.globalPersistenceGeneration &+= 1
        let persistenceGeneration = Self.globalPersistenceGeneration
        identityWarmTask = Task { [weak self] in
            defer {
                if let self, self.identityWarmGeneration == warmGeneration {
                    self.identityWarmTask = nil
                    self.identityWarmKey = nil
                }
            }
            guard self?.isCurrentWarm(warmGeneration, namespace: storeNamespace) == true else { return }
            var restoredMembership = false
            if let self, !self.didRestorePersistedIndex {
                let load = self.pendingPersistedIndexLoad(namespace: storeNamespace)
                guard let persisted = try? await load.value,
                      self.isCurrentWarm(warmGeneration, namespace: storeNamespace) else { return }
                let restored = !persisted.isEmpty
                    ? await index.restore(from: persisted, retaining: activeIDs)
                    : false
                guard self.isCurrentWarm(warmGeneration, namespace: storeNamespace) else { return }
                self.didRestorePersistedIndex = true
                self.persistedIndexLoadTask = nil
                if restored {
                    self.accountsAwaitingLaunchVerification.formUnion(activeIDs)
                    restoredMembership = true
                }
            }
            guard self?.isCurrentWarm(warmGeneration, namespace: storeNamespace) == true else { return }
            await index.retainAccounts(activeIDs)
            if let snapshot = await self?.publishWarmedSnapshot(
                from: index, generation: warmGeneration, namespace: storeNamespace
            ), FanoutDiagnostics.isEnabled {
                FanoutDiagnostics.emit(FanoutDiagnostics.indexStateLine(
                    snapshot, phase: restoredMembership ? "restore" : "retain"
                ))
            }

            let iptvIDs = Set(resolved.filter { $0.provider.kind == .iptv }.map(\.account.id))
            let stale = await index.staleAccounts(olderThan: ttl).subtracting(iptvIDs)

            var accountsToWarm: [ResolvedAccount] = []
            let listingChecks = resolved.filter { iptvIDs.contains($0.account.id) }
            for resolvedAccount in resolved where !iptvIDs.contains(resolvedAccount.account.id) {
                if Task.isCancelled { break }
                let accountID = resolvedAccount.account.id
                let warm = await index.isWarm(accountID)
                let needsVerification = await MainActor.run {
                    self?.accountsAwaitingLaunchVerification
                        .contains(resolvedAccount.account.id) ?? false
                }
                if warm, !force, !needsVerification, !stale.contains(accountID) { continue }
                accountsToWarm.append(resolvedAccount)
            }

            let awaitingVerification = await MainActor.run {
                !(self?.accountsAwaitingLaunchVerification.isEmpty ?? true)
            }
            if Task.isCancelled, awaitingVerification || !stale.isEmpty, accountsToWarm.isEmpty {
                await MainActor.run { [weak self] in
                    guard let self, self.identityWarmTask?.isCancelled != false else { return }
                    self.identityWarmKey = nil
                    self.warmIdentityIndex(force: force)
                }
                return
            }
            let wave = accountsToWarm + listingChecks
            if !wave.isEmpty {
                let warmOne: @Sendable (ResolvedAccount) async -> Bool = { resolvedAccount in
                    let accountID = resolvedAccount.account.id
                    if Task.isCancelled { return false }
                    let listingFingerprint: String?
                    if iptvIDs.contains(accountID) {
                        let current = await resolvedAccount.provider.catalogListingFingerprint()
                        if Task.isCancelled { return false }
                        if !force, await index.isWarm(accountID) {
                            let indexed = await index.listingFingerprint(for: accountID)
                            let needsVerification = await MainActor.run {
                                self?.accountsAwaitingLaunchVerification.contains(accountID) ?? false
                            }
                            if let current, current == indexed {
                                await MainActor.run {
                                    guard let self,
                                          self.isCurrentWarm(warmGeneration, namespace: storeNamespace) else { return }
                                    self.accountsAwaitingLaunchVerification.remove(accountID)
                                }
                                return false
                            }
                            if current == nil, !needsVerification { return false }
                        }
                        listingFingerprint = current
                    } else {
                        listingFingerprint = nil
                    }
                    let outcome = await IdentityEnrichment.$isBackgroundScan.withValue(true) {
                        await Self.indexAccount(
                            resolvedAccount,
                            into: index,
                            serverInfo: serverInfo[accountID],
                            chunkSize: chunkSize,
                            maxPerLibrary: maxPerLibrary,
                            listingFingerprint: listingFingerprint
                        )
                    }
                    if Task.isCancelled { return true }
                    if let snapshot = await self?.publishWarmedSnapshot(
                        from: index, generation: warmGeneration, namespace: storeNamespace
                    ), FanoutDiagnostics.isEnabled {
                        FanoutDiagnostics.emit(FanoutDiagnostics.indexStateLine(snapshot, phase: "warm"))
                    }
                    guard outcome == .completed else { return true }
                    await MainActor.run {
                        guard let self,
                              self.isCurrentWarm(warmGeneration, namespace: storeNamespace) else { return }
                        self.accountsAwaitingLaunchVerification
                            .remove(resolvedAccount.account.id)
                    }
                    return true
                }

                let window = max(1, min(fanoutLimit, wave.count))
                let scannedAny = await withTaskGroup(of: Bool.self) { group in
                    var next = 0
                    var scannedAny = false
                    for _ in 0..<window {
                        let account = wave[next]
                        next += 1
                        group.addTask { await warmOne(account) }
                    }
                    while let scanned = await group.next() {
                        if scanned { scannedAny = true }
                        guard next < wave.count else { continue }
                        let account = wave[next]
                        next += 1
                        group.addTask { await warmOne(account) }
                    }
                    return scannedAny
                }
                if scannedAny, !Task.isCancelled {
                    let persisted = await index.export()
                    guard self?.isCurrentWarm(warmGeneration, namespace: storeNamespace) == true else { return }
                    try? await persistence.save(
                        persisted, namespace: storeNamespace, generation: persistenceGeneration
                    )
                }
            }
        }
    }

    private func pendingPersistedIndexLoad(namespace: String?) -> Task<PersistedIdentityIndex, Error> {
        if let task = persistedIndexLoadTask { return task }
        let persistence = persistence
        let task = Task { try await persistence.load(namespace: namespace) }
        persistedIndexLoadTask = task
        return task
    }

    private func isCurrentWarm(_ generation: Int, namespace: String?) -> Bool {
        !Task.isCancelled && generation == identityWarmGeneration
            && self.namespace() == namespace && isWarmingAllowed()
    }

    public func waitForIdentityWarm() async {
        while let task = identityWarmTask {
            let generation = identityWarmGeneration
            await task.value
            if generation == identityWarmGeneration { return }
        }
    }

    public func resolveMediaLink(
        _ link: MediaDeepLink, accounts: [ResolvedAccount], scope: LibraryMatchScope = .unrestricted
    ) async throws -> [MediaItem] {
        let index = _identityIndex
        let profile = namespace()
        func checkScope() throws {
            try Task.checkCancellation()
            guard index === _identityIndex, profile == namespace(), isWarmingAllowed() else { throw AppError.cancelled }
            let current = activeAccounts()
            guard accounts.allSatisfy({ source in current.contains {
                $0.account.id == source.account.id && $0.credentialRevision == source.credentialRevision
                    && $0.plexHomeUserID == source.plexHomeUserID
            } }) else { throw AppError.cancelled }
        }
        try checkScope()
        switch link.target {
        case let .spokenTitle(term, action):
            let query = LibrarySearchQuery(term)
            let kinds: Set<MediaItemKind> = switch action {
            case .play: [.movie, .series, .episode]
            case .reviewMissingSeasons: [.series]
            case .trailer, .addToWatchlist, .removeFromWatchlist: [.movie, .series]
            }
            var matches: [MediaItem] = []
            for source in accounts where scope.includesAccount(source.account.id) && source.provider.kind != .subsonic {
                try checkScope()
                let disabled = scope.disabledLibraryIDs(for: source.account.id)
                var hits = try await source.provider.search(query: query.text, limit: 50, excludingLibraries: disabled)
                try checkScope()
                if let stem = query.refinementTitle(after: hits) {
                    hits += try await source.provider.search(query: stem, limit: 50, excludingLibraries: disabled)
                    try checkScope()
                }
                var seen = Set<String>()
                for hit in hits where query.matchesSpokenTitle(hit)
                    && kinds.contains(hit.kind)
                    && !hit.isTrailer && !hit.isExtra && !hit.isUpcomingUnaired && hit.locallyValidatedPlayableSource
                    && hit.sourceAccountID.map({ $0 == source.account.id }) != false
                    && scope.allows(accountID: source.account.id, libraryID: hit.libraryID) && seen.insert(hit.id).inserted {
                    let live: MediaItem
                    do { live = try await source.provider.item(id: hit.id) }
                    catch AppError.notFound { continue }
                    catch AppError.accessRestricted { continue }
                    try checkScope()
                    guard live.id == hit.id, live.kind == hit.kind, live.locallyValidatedPlayableSource,
                          !live.isTrailer, !live.isExtra, !live.isUpcomingUnaired, query.matchesSpokenTitle(live),
                          live.sourceAccountID.map({ $0 == source.account.id }) != false,
                          scope.allows(accountID: source.account.id, libraryID: live.libraryID ?? hit.libraryID) else { continue }
                    matches.append(live.taggingSource(source.account.id).taggingLibrary(live.libraryID ?? hit.libraryID))
                }
            }
            guard !matches.isEmpty else { throw AppError.notFound }
            return matches
        case let .exact(owner, locator, version):
            let matches = accounts.filter {
                scope.includesAccount($0.account.id) && MediaDeepLink.fingerprint($0.account.mediaLinkSourceID) == owner
            }
            guard matches.count == 1, let source = matches.first else { throw AppError.notFound }
            var item: MediaItem
            switch locator {
            case .item(let id):
                if source.provider.kind == .plex && !id.utf8.allSatisfy({ (48...57).contains($0) }) {
                    throw AppError.notFound
                }
                if version == nil {
                    item = try await source.provider.item(id: id)
                } else {
                    item = try await source.provider.playbackItem(id: id)
                }
                guard item.id == id else { throw AppError.notFound }
            case .file(let components):
                guard let browser = source.provider as? any MediaLinkFileProviding else { throw AppError.notFound }
                item = try await browser.linkedFile(components: components, owner: owner)
            }
            try checkScope()
            if let kind = link.entityKind, item.kind == kind, item.libraryID == nil,
               !scope.disabledLibraryIDs(for: source.account.id).isEmpty {
                // MediaBrowser item lookups omit the library, so a saved Siri ID
                // needs a fresh match for the exact copy within the allowed
                // libraries.
                let hits = try await source.provider.search(
                    query: item.title, limit: 50, excludingLibraries: scope.disabledLibraryIDs(for: source.account.id)
                )
                try checkScope()
                item.libraryID = hits.first {
                    $0.id == item.id && $0.kind == kind && $0.sourceAccountID.map { $0 == source.account.id } != false
                        && scope.allows(accountID: source.account.id, libraryID: $0.libraryID)
                }?.libraryID
            }
            guard item.sourceAccountID.map({ $0 == source.account.id }) != false,
                  scope.allows(accountID: source.account.id, libraryID: item.libraryID), item.locallyValidatedPlayableSource,
                  [.movie, .series, .season, .episode, .video].contains(item.kind) else { throw AppError.notFound }
            if let kind = link.entityKind {
                guard item.kind == kind, !item.isExtra, !item.isUpcomingUnaired else { throw AppError.notFound }
            }
            if let version {
                let files = item.versions.filter { $0.playbackMediaSourceID.map(MediaDeepLink.fingerprint) == version }
                guard files.count == 1, let file = files.first else { throw AppError.notFound }
                item.versions = [file]
                item.selectedVersionID = file.playbackMediaSourceID
            }
            return [item.taggingSource(source.account.id)]
        case let .catalog(namespace, id, kind, part):
            // A bare TMDb ID can identify both a movie and a series, and the second
            // kind may appear only after another account finishes scanning.
            warmIdentityIndex()
            await waitForIdentityWarm()
            try checkScope()
            let identity = MediaIdentity.external(source: namespace, value: id)
            let references = identitySnapshot.candidates(forCatalogIdentity: identity)
            var items: [MediaItem] = []
            var availabilityError: AppError?
            for ref in references where (ref.kind == .movie || ref.kind == .series) && (kind == nil || kind == ref.kind) {
                guard scope.allows(accountID: ref.accountID, libraryID: ref.libraryID),
                      let source = accounts.first(where: { $0.account.id == ref.accountID }) else { continue }
                try checkScope()
                do {
                    let item = try await source.provider.item(id: ref.itemID)
                    try checkScope()
                    guard item.id == ref.itemID, item.kind == ref.kind, item.locallyValidatedPlayableSource,
                          item.sourceAccountID.map({ $0 == source.account.id }) != false,
                          MediaItemIdentity.identities(for: item).contains(identity) else { continue }
                    var match = item.taggingSource(source.account.id)
                    if match.libraryID == nil { match.libraryID = ref.libraryID }
                    guard scope.allows(accountID: ref.accountID, libraryID: match.libraryID) else { continue }
                    if let part {
                        items += try await linkedSeriesPart(part, of: match, source: source, scope: scope, checkScope: checkScope)
                    } else {
                        items.append(match)
                    }
                } catch AppError.notFound { continue }
                catch AppError.accessRestricted { continue }
                catch let error as AppError {
                    switch error {
                    case .serverUnreachable, .rateLimited:
                        availabilityError = availabilityError ?? error
                        continue
                    default: throw error
                    }
                }
            }
            try checkScope()
            guard !items.isEmpty else { throw availabilityError ?? .notFound }
            let serverInfo = accounts.sourceServerInfo()
            return MediaItemMerger.merge(items, serverInfo: { serverInfo[$0] })
        }
    }

    private func linkedSeriesPart(
        _ part: MediaDeepLink.SeriesPart, of series: MediaItem, source: ResolvedAccount,
        scope: LibraryMatchScope, checkScope: () throws -> Void
    ) async throws -> [MediaItem] {
        let children = try await source.provider.children(of: series.id)
        try checkScope()
        let seasons = children.filter { $0.kind == .season && $0.seasonNumber == part.season }
            .compactMap { scope.linkedChild($0, of: series) }
        guard let number = part.episode else { return seasons }
        func matchesEpisode(_ item: MediaItem) -> Bool {
            guard item.kind == .episode, item.seasonNumber == part.season,
                  let first = item.episodeNumber, first > 0 else { return false }
            return first <= number && number <= (item.episodeNumberEnd ?? first)
        }
        var matches = children.filter(matchesEpisode).compactMap { scope.linkedChild($0, of: series) }
        for season in seasons {
            let episodes = try await source.provider.episodes(inSeason: season.id, ofSeries: series.id)
            try checkScope()
            matches += episodes.compactMap { scope.linkedChild($0, of: season) }.filter(matchesEpisode)
        }
        var seen = Set<String>()
        return matches.filter { seen.insert($0.id).inserted }
    }

    enum IndexOutcome: Equatable { case completed, inconclusive, rateLimited, stopped }

    @discardableResult
    private static func indexAccount(
        _ resolved: ResolvedAccount,
        into index: IdentityIndex,
        serverInfo: SourceServerInfo?,
        chunkSize: Int,
        maxPerLibrary: Int,
        listingFingerprint: String? = nil
    ) async -> IndexOutcome {
        let provider = resolved.provider
        let accountID = resolved.account.id
        guard let libraries = try? await provider.libraries() else {
            FanoutDiagnostics.emit("index.account libraries FAILED")
            return .inconclusive
        }
        FanoutDiagnostics.emit(
            "index.account libraries=\(libraries.count) kinds=\(libraries.map { "\($0.kind)" }.sorted())"
        )

        // Plex can advertise a LAN address even to remote clients, so persist locality only
        // after the library request probes the connection.
        let liveServerInfo = serverInfo.map { info -> SourceServerInfo in
            var copy = info
            copy.locality = provider.connectionLocality
            return copy
        }

        if Task.isCancelled { return .stopped }
        if await provider.hasActiveLiveStream { return .stopped }
        await index.beginRebuild(for: accountID)
        var inconclusive = false
        for library in libraries where [.movie, .series, .mixedLibrary].contains(library.kind) {
            if Task.isCancelled {
                await index.cancelRebuild(for: accountID)
                return .stopped
            }
            var offset = 0
            while offset < maxPerLibrary {
                if Task.isCancelled {
                    await index.cancelRebuild(for: accountID)
                    return .stopped
                }
                if await provider.hasActiveLiveStream {
                    await index.cancelRebuild(for: accountID)
                    return .stopped
                }
                let page: MediaPage
                do {
                    page = try await provider.items(
                        in: library.id, kind: library.kind,
                        page: PageRequest(startIndex: offset, limit: chunkSize, sort: .default)
                    )
                } catch {
                    let failure = (error as? AppError) ?? (error is CancellationError ? .cancelled : .invalidResponse)
                    FanoutDiagnostics.emit("index.page failed reason=\(HandoffDiagnostics.errorCode(failure))")
                    if case .rateLimited = failure {
                        await index.cancelRebuild(for: accountID)
                        return .rateLimited
                    }
                    if failure.interruptsAccountReads {
                        await index.cancelRebuild(for: accountID)
                        return .stopped
                    }
                    inconclusive = true
                    break
                }
                if page.items.isEmpty { break }
                let prepared = await IdentityEnrichment.prepare(
                    page.items,
                    enrichIdentifiedItems: provider.catalogIdentityRequiresEnrichment
                ) { item in
                    if await provider.hasActiveLiveStream { throw AppError.cancelled }
                    return try await provider.item(id: item.id)
                }
                inconclusive = inconclusive || prepared.inconclusive
                if Task.isCancelled {
                    await index.cancelRebuild(for: accountID)
                    return .stopped
                }
                await index.ingest(prepared.indexable, accountID: accountID, serverInfo: liveServerInfo, libraryID: library.id)
                if let interruption = prepared.interruption {
                    FanoutDiagnostics.emit("index.enrichment stopped reason=\(HandoffDiagnostics.errorCode(interruption))")
                    await index.cancelRebuild(for: accountID)
                    if case .rateLimited = interruption { return .rateLimited }
                    return .stopped
                }
                offset += page.items.count
                // A zero total can mean the provider omitted the count, not that
                // the catalogue is empty.
                if page.totalCount > 0 && offset >= page.totalCount { break }
            }
            FanoutDiagnostics.emit(
                "index.library done id=\(library.id) kind=\(library.kind) scanned=\(offset) inconclusive=\(inconclusive)"
            )
        }
        if !inconclusive {
            await index.finishRebuild(for: accountID, listingFingerprint: listingFingerprint)
            return .completed
        }
        await index.cancelRebuild(for: accountID)
        return .inconclusive
    }

    public func rebuildLibraryIndex(accountID: String) async {
        guard let resolved = activeAccounts().first(where: { $0.account.id == accountID }) else { return }
        let generation = identityWarmGeneration
        let currentNamespace = namespace()
        let index = _identityIndex
        await resolved.provider.resetCatalogIdentityDetails()
        await index.clearListingFingerprint(for: accountID)
        guard isCurrentWarm(generation, namespace: currentNamespace),
              activeAccounts().contains(where: { $0.account.id == accountID }) else { return }
        accountsAwaitingLaunchVerification.insert(accountID)
        identityWarmKey = nil
        warmIdentityIndex()
    }

    private func publishWarmedSnapshot(
        from index: IdentityIndex, generation: Int, namespace: String?
    ) async -> IdentityIndexSnapshot? {
        guard isCurrentWarm(generation, namespace: namespace),
              let update = await index.snapshot(ifChangedSince: publishedIndexRevision),
              isCurrentWarm(generation, namespace: namespace),
              update.revision > publishedIndexRevision else { return nil }
        let snapshot = update.snapshot
        publishedIndexRevision = update.revision
        identitySnapshot = snapshot
        identitySnapshotStore.update(snapshot)
        UniversalWatchlistMembershipCache.shared.invalidate()
        NotificationCenter.default.post(name: .identityIndexDidUpdate, object: nil)
        onPublish()
        return snapshot
    }

    public func reset() {
        identityWarmTask?.cancel()
        identityWarmTask = nil
        identityWarmGeneration &+= 1
        publishedIndexRevision = 0
        _identityIndex = IdentityIndex(now: now)
        persistedIndexLoadTask?.cancel()
        persistedIndexLoadTask = nil
        didRestorePersistedIndex = false
        accountsAwaitingLaunchVerification = []
        identitySnapshot = .empty
        identitySnapshotStore.update(.empty)
        UniversalWatchlistMembershipCache.shared.invalidate()
    }
}
