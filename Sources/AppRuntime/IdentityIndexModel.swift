import Foundation
import Observation
import CoreModels

/// Synchronous store work stays on this executor, including lazy directory
/// creation. No main-actor caller ever acquires a file-store lock.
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

/// The eager cross-server identity index shared by both app composition roots.
///
/// Owns the `identity → sources` index built at sign-in / sync — the single
/// shared source of truth every surface reads (Home/Browse/Search merge, the
/// detail server-picker, and the watch fan-out) so a title's cross-server /
/// cross-account set is identical regardless of entry path. Profile-scoped:
/// rebuilt (`reset()`) when the active profile changes so one profile's catalogue
/// never leaks into another.
///
/// This is a genuine single-responsibility collaborator, not a slice of
/// `AppState`: it owns the index actor, its warm lifecycle, the persisted store,
/// generation/revision bookkeeping, and the observed snapshot. It depends on
/// `AppState` only through three injected closures (the active accounts to warm,
/// the active profile namespace, and a post-publish hook that re-drains the watch
/// outbox), so the dependency points OUT of the index, never back into the god
/// object. Kept `@MainActor @Observable` so `identitySnapshot` observation is
/// identical to when it lived on `AppState`.
@MainActor
@Observable
public final class IdentityIndexModel {
    /// The active accounts to warm/fan-out over — `AppState.homeAccounts` (active
    /// accounts with the primary fallback). Injected so the index never reaches
    /// back into account/provider resolution.
    @ObservationIgnored
    private let activeAccounts: @MainActor () -> [ResolvedAccount]
    /// The active profile's persistence namespace — `profilesModel.activeNamespace`.
    @ObservationIgnored
    private let namespace: @MainActor () -> String?
    /// Invoked on the main actor after each successful snapshot publish, right
    /// after the `.identityIndexDidUpdate` notification, so the watch outbox
    /// re-drains against the now-larger cross-server union. Wired by `AppState` to
    /// `drainWatchOutbox()`.
    @ObservationIgnored
    private let onPublish: @MainActor () -> Void
    @ObservationIgnored
    private let isWarmingAllowed: @MainActor () -> Bool

    public init(
        activeAccounts: @escaping @MainActor () -> [ResolvedAccount],
        namespace: @escaping @MainActor () -> String?,
        onPublish: @escaping @MainActor () -> Void,
        isWarmingAllowed: @escaping @MainActor () -> Bool = { true },
        persistenceStore: (any IdentityIndexStoring)? = nil
    ) {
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


    /// The eager `identity → sources` index built at sign-in / sync. The single
    /// shared store every surface reads (Home/Browse/Search merge, the detail
    /// server-picker, and the watch fan-out) so a title's cross-server/cross-account
    /// set is identical regardless of entry path. Profile-scoped: rebuilt when the
    /// active profile changes so one profile's catalogue never leaks into another.
    @ObservationIgnored
    private var _identityIndex = IdentityIndex()

    @ObservationIgnored
    private let persistence: IdentityIndexPersistence
    /// Replacement warm waves share the pending load, but a profile reset drops
    /// it. A cancelled wave must not consume the next wave's only disk restore.
    @ObservationIgnored
    private var persistedIndexLoadTask: Task<PersistedIdentityIndex, Error>?
    private static var globalPersistenceGeneration: UInt64 = 0

    /// Whether the persisted membership has been reloaded yet this launch / profile.
    /// Restore runs exactly once so a later warm never re-seeds stale disk data over
    /// fresher live scans.
    @ObservationIgnored
    private var didRestorePersistedIndex = false

    /// In-flight warming task, cancelled and replaced when the active accounts /
    /// profile change so a stale scan can't clobber a newer one.
    @ObservationIgnored
    private var identityWarmTask: Task<Void, Never>?

    /// Monotonically bumped every time the identity index is swapped out from under
    /// an in-flight warm — on a profile reset and at the start of each warm wave
    /// (which cancels its predecessor). A warm task captures the value at launch and
    /// stamps every snapshot publish with it; a publish whose generation no longer
    /// matches is dropped, so a task that slips past its cooperative cancellation
    /// check can never republish a superseded (or another profile's) snapshot over
    /// the live one. See ``publishWarmedSnapshot(from:generation:namespace:)``.
    @ObservationIgnored
    private var identityWarmGeneration = 0

    /// Membership revision of this index instance, retained across warm waves.
    /// Concurrent completions cannot republish the same or an older snapshot.
    @ObservationIgnored
    private var publishedIndexRevision: UInt64 = 0

    /// An immutable snapshot of ``_identityIndex`` that synchronous callers read.
    /// `.empty` until the first account warms — every lookup then returns `[]`, so
    /// callers degrade to their existing on-demand discovery and never drop a write.
    public private(set) var identitySnapshot: IdentityIndexSnapshot = .empty

    /// Thread-safe mirror of ``identitySnapshot`` so the `@Sendable` lookup closure
    /// handed to Home/Browse/Search merging and the off-main player stop hook can
    /// read the live source-of-truth without hopping to the main actor.
    @ObservationIgnored
    public let identitySnapshotStore = IdentityIndexSnapshotStore()

    /// A `@Sendable` identity → cross-server sources lookup over the live index.
    /// The single accessor every surface (merge enrichment, detail picker, watch
    /// fan-out) uses to read the shared source of truth.
    public var identitySourcesProvider: @Sendable (MediaItem) -> [MediaSourceRef] {
        identitySnapshotStore.sourcesProvider()
    }

    /// The index's publish counter, for consumers that fold membership in
    /// **incrementally** and so need to know when to reconcile what they already
    /// folded (the cross-server library browse). A one-shot merge never needs it —
    /// it re-reads the live snapshot per item.
    public var identityRevisionProvider: @Sendable () -> Int {
        identitySnapshotStore.revisionProvider()
    }

    /// The account set the in-flight warm is scanning, so a repeat trigger for
    /// the SAME set can let it finish instead of starting it over.
    @ObservationIgnored
    private var identityWarmKey: String?

    /// Accounts restored from disk this launch that have not yet been verified
    /// against the live library.
    ///
    /// Model state rather than task state on purpose. Every warm trigger cancels
    /// the wave before it, so the task that performed the restore is routinely
    /// killed before it reaches the scan — and a task-local flag died with it,
    /// leaving the replacement task to see a "warm" account and skip the scan.
    /// The result was an index that was never once verified against the server:
    /// restore, declare warm, skip, repeat, every launch forever. Cleared only
    /// when a scan actually completes for that account.
    @ObservationIgnored
    private var accountsAwaitingLaunchVerification: Set<String> = []

    /// How long an account's index stays fresh before an opportunistic re-warm.
    private let identityIndexTTL: TimeInterval = 600

    /// Per-library scan caps so building the index can never become an unbounded
    /// full-library walk that stalls launch on a huge catalogue.
    private let identityChunkSize = 200
    /// Per-library ceiling on how many items a single warm pass indexes. Sized
    /// far above any realistic personal library so it's effectively "all of it".
    ///
    /// KNOWN EDGE (r6-10k-cap-complete, documented/deferred): if a library really
    /// does exceed this, the account is still marked rebuilt for the wave, so a
    /// twin living past the 10k boundary in one server's ordering may not get
    /// indexed and could miss its cross-server merge until a future full re-warm
    /// happens to reach it. Closing this fully would need cursor persistence
    /// (resume the scan past the cap across warms). Left as-is: 10k per library is
    /// enormous for a home media server, so the miss window is negligible in
    /// practice and not worth the added state.
    private let identityMaxItemsPerLibrary = 10_000

    /// Caps how many accounts are indexed concurrently during a warm. Without a
    /// cap a many-server library fans out one full library scan per account at
    /// once, swamping launch-time network/decoding — the per-library fan-out
    /// inside `indexAccount` is bounded, but the per-account group was not. Sized
    /// to a typical multi-server household (mirrors `HomeAggregator`'s account
    /// fan-out) so the common case still runs in a single wave.
    private let identityWarmFanoutLimit = 5

    /// Warms (or incrementally refreshes) the identity index for the currently
    /// active accounts. Cold and stale accounts are (re)scanned; removed accounts
    /// are pruned. Bounded and fully best-effort: a failing/asleep server simply
    /// contributes nothing and is retried on the next warm, so the index only ever
    /// grows toward completeness and never blocks playback or watch writes.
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

        // A scan of a real library takes minutes, and the triggers that ask for
        // one fire repeatedly during launch (accounts settle, the source scope
        // key changes). Cancelling and restarting on every trigger meant the
        // scan was killed and begun again long before it could finish — so it
        // NEVER finished, the index served only what the restore had put there,
        // and titles added since that snapshot stayed permanently unknown.
        //
        // Restarting is only right when the thing being scanned CHANGED. For the
        // same account set, letting the in-flight scan run is strictly better
        // than starting it over.
        let warmKey = activeIDs.sorted().joined(separator: ",")
        if !force,
           let running = identityWarmTask,
           !running.isCancelled,
           identityWarmKey == warmKey {
            return
        }
        identityWarmKey = warmKey
        identityWarmTask?.cancel()
        // Supersede any still-in-flight warm from a previous wave: bump the
        // generation so a stale publish that slips past cancellation is dropped.
        // Membership revisions also advance when accounts are removed.
        identityWarmGeneration &+= 1
        let warmGeneration = identityWarmGeneration
        Self.globalPersistenceGeneration &+= 1
        let persistenceGeneration = Self.globalPersistenceGeneration
        identityWarmTask = Task { [weak self] in
            defer {
                // A completed or refused wave must not block a later retry.
                if let self, self.identityWarmGeneration == warmGeneration {
                    self.identityWarmTask = nil
                    self.identityWarmKey = nil
                }
            }
            guard self?.isCurrentWarm(warmGeneration, namespace: storeNamespace) == true else { return }
            // B2: On the first warm this launch, seed the index from the persisted
            // membership and publish immediately, so cross-server unions are known
            // at t=0 — the first post-boot stop fans out to every server instead of
            // origin-only while the live scan below refreshes things. Pruned to the
            // active accounts inside `restore` (B3) so a removed server / switched
            // profile is never resurrected.
            var restoredMembership = false
            // Accounts whose membership came off DISK this launch. They are
            // "warm" by every existing measure, which is exactly the problem:
            // the persisted snapshot is a fast start, not a substitute for
            // looking at the library. Skipping the live scan because a restore
            // filled the index left titles added since the snapshot was written
            // permanently unknown — a film sitting in the library resolved to no
            // owned copy and rendered as one to go and request, and no amount of
            // relaunching fixed it because each launch restored the same stale
            // membership and then declared itself warm.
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
            // Publish restored or unpublished membership only after pruning the
            // current account set, even when no account needs another scan.
            if let snapshot = await self?.publishWarmedSnapshot(
                from: index, generation: warmGeneration, namespace: storeNamespace
            ), FanoutDiagnostics.isEnabled {
                FanoutDiagnostics.emit(FanoutDiagnostics.indexStateLine(
                    snapshot, phase: restoredMembership ? "restore" : "retain"
                ))
            }
            let stale = await index.staleAccounts(olderThan: ttl)

            // Select the accounts that actually need a (re)scan: warm & fresh ones
            // are skipped unless `force`. Resolved up front so the concurrent warm
            // below only spawns real work.
            var accountsToWarm: [ResolvedAccount] = []
            for resolvedAccount in resolved {
                if Task.isCancelled { break }
                let warm = await index.isWarm(resolvedAccount.account.id)
                // A restored account is verified once per launch, however warm
                // it looks. The scan is incremental and publishes as it goes, so
                // this costs a background pass rather than a blank screen.
                let needsVerification = await MainActor.run {
                    self?.accountsAwaitingLaunchVerification
                        .contains(resolvedAccount.account.id) ?? false
                }
                if warm, !force, !stale.contains(resolvedAccount.account.id),
                   !needsVerification {
                    continue
                }
                accountsToWarm.append(resolvedAccount)
            }

            // Cancelled before a single account was selected, yet accounts still
            // need scanning: ask again rather than dropping the work silently.
            // Without this the wave that gets cancelled between the restore and
            // the selection is simply lost, and nothing re-triggers.
            if Task.isCancelled, !stale.isEmpty, accountsToWarm.isEmpty {
                await MainActor.run { [weak self] in
                    guard let self, self.identityWarmTask?.isCancelled != false else { return }
                    self.identityWarmKey = nil
                    self.warmIdentityIndex(force: true)
                }
                return
            }
            // Warm accounts CONCURRENTLY but BOUNDED. Cold-boot warm time used to be
            // the *sum* of each server's scan (a sequential loop), which is the
            // visible "takes a while to warm up on first boot" cost. The identity
            // index is an `actor` keyed by accountID, so concurrent per-account
            // begin/ingest/finish never race. We cap the per-account fan-out (a
            // sliding window) so a many-server library can't launch one full library
            // scan per account at once and swamp the network/decoding pipeline — the
            // window keeps the common household case running in a single wave while
            // bounding pathological (many-server) cases. Changed membership
            // publishes and re-drains the outbox progressively; persistence runs
            // once after the wave.
            if !accountsToWarm.isEmpty {
                let warmOne: @Sendable (ResolvedAccount) async -> Void = { resolvedAccount in
                    let accountID = resolvedAccount.account.id
                    if Task.isCancelled { return }
                    await IdentityEnrichment.$isBackgroundScan.withValue(true) {
                        await Self.indexAccount(
                            resolvedAccount,
                            into: index,
                            serverInfo: serverInfo[accountID],
                            chunkSize: chunkSize,
                            maxPerLibrary: maxPerLibrary
                        )
                    }
                    if Task.isCancelled { return }
                    // Real membership changes remain progressive; an unchanged
                    // verification must not invalidate every observing card.
                    if let snapshot = await self?.publishWarmedSnapshot(
                        from: index, generation: warmGeneration, namespace: storeNamespace
                    ), FanoutDiagnostics.isEnabled {
                        FanoutDiagnostics.emit(FanoutDiagnostics.indexStateLine(snapshot, phase: "warm"))
                    }
                    // Verified against the live library — stop forcing a rescan
                    // for this account until the next launch.
                    await MainActor.run {
                        guard let self,
                              self.isCurrentWarm(warmGeneration, namespace: storeNamespace) else { return }
                        self.accountsAwaitingLaunchVerification
                            .remove(resolvedAccount.account.id)
                    }
                }

                let window = max(1, min(fanoutLimit, accountsToWarm.count))
                await withTaskGroup(of: Void.self) { group in
                    var next = 0
                    for _ in 0..<window {
                        let account = accountsToWarm[next]
                        next += 1
                        group.addTask { await warmOne(account) }
                    }
                    while await group.next() != nil {
                        guard next < accountsToWarm.count else { continue }
                        let account = accountsToWarm[next]
                        next += 1
                        group.addTask { await warmOne(account) }
                    }
                }
                // B1: persist the freshly-warmed membership so the next cold boot can
                // seed it at t=0. Done ONCE after the whole wave rather than after
                // each account: `export()` serializes the entire warm index every
                // time, so a per-account save is O(accounts²) redundant full-JSON
                // writes for a many-server library. Only warm accounts are exported,
                // so a half-scan is never frozen as authoritative; skipped on cancel
                // (a superseding wave will persist its own result).
                if !Task.isCancelled {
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

    /// Includes restore, provider scans, and the final persistence attempt. Waits
    /// for a replacement wave too if the active generation changes while waiting.
    /// Store writes remain best-effort; completion is not a durability assertion.
    public func waitForIdentityWarm() async {
        while let task = identityWarmTask {
            let generation = identityWarmGeneration
            await task.value
            if generation == identityWarmGeneration { return }
        }
    }

    /// Resolve within the same viewer and credential generation throughout.
    /// The index supplies candidate IDs, never authority to display an item.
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
                    // Search metadata can be stale. Re-read through the current viewer's provider
                    // before offering a choice, starting playback, or changing membership.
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
            // Keep distinct remakes, episodes and source copies selectable rather than guessing.
            return matches
        case let .exact(owner, locator, version):
            let matches = accounts.filter {
                scope.includesAccount($0.account.id) && MediaDeepLink.fingerprint($0.account.mediaLinkSourceID) == owner
            }
            guard matches.count == 1, let source = matches.first else { throw AppError.notFound }
            var item: MediaItem
            switch locator {
            case .item(let id):
                // Plex Discover IDs address the public catalog, not this server.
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
                // A MediaBrowser item lookup omits its library. Only a fresh scoped hit
                // for this exact copy can establish membership, not the saved Siri ID.
                let hits = try await source.provider.search(
                    query: item.title, limit: 50, excludingLibraries: scope.disabledLibraryIDs(for: source.account.id)
                )
                try checkScope()
                item.libraryID = hits.first {
                    $0.id == item.id && $0.kind == kind && $0.sourceAccountID.map { $0 == source.account.id } != false
                        && scope.allows(accountID: source.account.id, libraryID: $0.libraryID)
                }?.libraryID
            }
            guard scope.allows(accountID: source.account.id, libraryID: item.libraryID), item.locallyValidatedPlayableSource,
                  [.movie, .series, .season, .episode, .video].contains(item.kind) else { throw AppError.notFound }
            if let kind = link.entityKind {
                guard item.kind == kind, !item.isExtra, !item.isUpcomingUnaired,
                      item.sourceAccountID.map({ $0 == source.account.id }) != false else { throw AppError.notFound }
            }
            if let version {
                let files = item.versions.filter { $0.playbackMediaSourceID.map(MediaDeepLink.fingerprint) == version }
                guard files.count == 1, let file = files.first else { throw AppError.notFound }
                item.versions = [file]
                item.selectedVersionID = file.playbackMediaSourceID
            }
            return [item.taggingSource(source.account.id)]
        case let .catalog(namespace, id, kind, part):
            // Reuse the normal movie/series membership scan on cold launch.
            // A bare TMDB ID cannot be decided on the first account's partial
            // results: a different account may still contribute the other kind.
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
        // Some libraries return loose episodes directly under the series.
        var matches = children.filter(matchesEpisode).compactMap { scope.linkedChild($0, of: series) }
        for season in seasons {
            let episodes = try await source.provider.episodes(inSeason: season.id, ofSeries: series.id)
            try checkScope()
            matches += episodes.compactMap { scope.linkedChild($0, of: season) }.filter(matchesEpisode)
        }
        var seen = Set<String>()
        return matches.filter { seen.insert($0.id).inserted }
    }

    /// Scans one account's movie + series libraries in bounded pages and ingests
    /// every catalogue entry's identity → source into the index.
    private static func indexAccount(
        _ resolved: ResolvedAccount,
        into index: IdentityIndex,
        serverInfo: SourceServerInfo?,
        chunkSize: Int,
        maxPerLibrary: Int
    ) async {
        let provider = resolved.provider
        let accountID = resolved.account.id
        guard let libraries = try? await provider.libraries() else {
            // Silent until now, and the difference matters: a scan that never
            // starts because the library list wouldn't load looks exactly like
            // a scan that was never asked for.
            FanoutDiagnostics.emit("index.account libraries FAILED")
            return
        }
        FanoutDiagnostics.emit(
            "index.account libraries=\(libraries.count) kinds=\(libraries.map { "\($0.kind)" }.sorted())"
        )

        // `libraries()` forced the connection resolver to probe and settle, so the
        // provider now reports its truly-reachable locality. Refresh the captured
        // serverInfo before it's ingested/persisted: it was sampled at warm-start
        // (before any request), when a Plex provider still reports its first
        // *advertised* connection — a server advertises its own LAN address even to
        // remote clients, so the pre-probe value can wrongly read `.local` and get
        // frozen into the persisted index. Sampling it post-probe keeps the stored
        // local/remote classification honest for the server picker's default.
        let liveServerInfo = serverInfo.map { info -> SourceServerInfo in
            var copy = info
            copy.locality = provider.connectionLocality
            return copy
        }

        // A cancelled warm (account set changed / profile switch) must not begin a
        // rebuild that empties this account's bucket only to abandon it — and must
        // not ingest a further page into a bucket the retain/rebuild logic may have
        // just reset for a removed account, which would resurrect it. The group
        // children are cancelled when `identityWarmTask.cancel()` fires; check right
        // before the mutating index calls (there are awaits above that can suspend
        // long enough for cancellation to land).
        if Task.isCancelled { return }
        await index.beginRebuild(for: accountID)
        // `true` if any page needed an enrichment fetch that failed **or** a
        // catalogue page fetch itself failed, so we leave the account un-finished
        // (cold) and a later warm retries it — the index grows toward completeness
        // and never drops a server permanently, and a transient network blip is
        // never frozen as a "complete" (but truncated) scan until the TTL.
        var inconclusive = false
        for library in libraries where [.movie, .series, .mixedLibrary].contains(library.kind) {
            if Task.isCancelled { return }
            var offset = 0
            while offset < maxPerLibrary {
                if Task.isCancelled { return }
                let page: MediaPage
                do {
                    page = try await provider.items(
                        in: library.id, kind: library.kind,
                        page: PageRequest(startIndex: offset, limit: chunkSize, sort: .default)
                    )
                } catch {
                    let failure = (error as? AppError) ?? (error is CancellationError ? .cancelled : .invalidResponse)
                    FanoutDiagnostics.emit("index.page failed reason=\(HandoffDiagnostics.errorCode(failure))")
                    if failure.interruptsAccountReads { return }
                    // A page fetch threw (network / server error), not a clean end
                    // of catalogue. Mark the scan inconclusive so this library —
                    // and thus the account — is re-warmed rather than finished as
                    // complete while only partially indexed (which would silently
                    // drop that server's memberships from merges until the TTL).
                    inconclusive = true
                    break
                }
                if page.items.isEmpty { break }
                // Enrich any guid-less movie/series (e.g. a Plex series whose list
                // response omitted its Guid array) via its fuller per-item record,
                // so the store is keyed on real strong ids — origin-agnostic and
                // complete with Plex as a destination, not just a source.
                let prepared = await IdentityEnrichment.prepare(
                    page.items,
                    enrichIdentifiedItems: provider.catalogIdentityRequiresEnrichment
                ) { item in
                    try await provider.item(id: item.id)
                }
                inconclusive = inconclusive || prepared.inconclusive
                // Re-check just before the ingest: `provider.items` and the
                // per-item enrichment above are awaits during which the warm may
                // have been cancelled (account removed). Ingesting here would write
                // into a bucket a concurrent retain/rebuild already cleared.
                if Task.isCancelled { return }
                await index.ingest(prepared.indexable, accountID: accountID, serverInfo: liveServerInfo, libraryID: library.id)
                if let interruption = prepared.interruption {
                    FanoutDiagnostics.emit("index.enrichment stopped reason=\(HandoffDiagnostics.errorCode(interruption))")
                    return
                }
                offset += page.items.count
                // Only trust `totalCount` as an end-of-catalogue signal when the
                // provider actually reports one (> 0). A provider that returns a
                // full page of items but `totalCount == 0` (unknown/omitted) would
                // otherwise truncate the scan after the first page; rely on the
                // empty-page break above to terminate in that case.
                if page.totalCount > 0 && offset >= page.totalCount { break }
            }
            FanoutDiagnostics.emit(
                "index.library done id=\(library.id) kind=\(library.kind) scanned=\(offset) inconclusive=\(inconclusive)"
            )
        }
        // Only mark conclusively built when every guid-less item was resolved; an
        // inconclusive scan stays cold so the next warm retries it (never warm-and-
        // forget with a missing Plex copy).
        if !inconclusive {
            await index.finishRebuild(for: accountID)
        }
    }

    /// Fold and compare membership on the index actor. Generation and revision
    /// guards fence superseded profiles and out-of-order account completions.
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

    /// Flushes the identity index when the active profile changes so the next warm
    /// rebuilds it for the now-active profile's accounts.
    public func reset() {
        identityWarmTask?.cancel()
        identityWarmTask = nil
        // Supersede any in-flight warm publish so a task mid-`snapshot()` from the
        // OLD profile's index can't overwrite the freshly-emptied snapshot once the
        // new profile takes over.
        identityWarmGeneration &+= 1
        publishedIndexRevision = 0
        _identityIndex = IdentityIndex()
        persistedIndexLoadTask?.cancel()
        persistedIndexLoadTask = nil
        didRestorePersistedIndex = false
        accountsAwaitingLaunchVerification = []
        identitySnapshot = .empty
        identitySnapshotStore.update(.empty)
        UniversalWatchlistMembershipCache.shared.invalidate()
    }
}
