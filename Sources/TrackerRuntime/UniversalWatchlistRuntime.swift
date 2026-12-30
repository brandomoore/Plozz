import CoreModels
import CoreNetworking
import HomeBrowseKit
import FeatureWatchlistCore
import Foundation
import ProviderJellyfin
import ProviderPlex
import ProviderSilo

@MainActor
public protocol WatchlistAccountsProviding: AnyObject {
    var accounts: [Account] { get }
    var resolvedActiveAccounts: [ResolvedAccount] { get }
    var homeAccounts: [ResolvedAccount] { get }
    var credentialRevision: @MainActor (Account) -> CredentialRevision { get }
    func provider(forAccountID id: String) -> (any MediaProvider)?
}

private struct WatchlistArtworkRequest: Hashable {
    let url: URL
    let accountID: String?
    let playbackAccountID: String?
    let maxWidth: Int?
}

/// The shell-side dependencies the universal watchlist needs.
///
/// This exists because `AppState+UniversalWatchlist.swift` (tvOS) and
/// `PlozziOSAppModel+UniversalWatchlist.swift` (iOS/iPadOS) had drifted into two
/// 560-line files that were identical line for line apart from one property being
/// spelled `profilesModel` on one shell and `profiles` on the other. Two copies of
/// the alias-resolution, fan-out, native-import and identity-reconciliation logic is
/// two places for the two platforms to disagree about what the viewer's watchlist
/// contains — and the whole point of the universal watchlist is that they do not.
///
/// The runtime keeps its mutable state **on the host** rather than owning it, so the
/// shells' existing lifecycle code (profile switch, sign-out, teardown) that nils
/// these out keeps working unchanged. The logic, which is the part that must not
/// diverge, lives here exactly once.
/// Which accounts the native watchlist import is allowed to read from.
///
/// A free function, not just a member of `UniversalWatchlistHost`, because the
/// shells' profile coordinators have to answer the same question when deciding
/// whether an identity question still gates the import — and the gate agreeing
/// with the import is the entire point. A second, similar-looking derivation is
/// exactly what this replaced.
@MainActor
public enum NativeWatchlistAccounts {
    /// Deliberately not `homeAccounts`, which exists so the signed-in UI is never
    /// blank and therefore falls back to the primary account when the active set
    /// is empty. That's right for a screen and wrong here: a profile that has
    /// explicitly chosen NO servers would import the primary account's watchlist —
    /// its owner's — having asked for nothing. The same applies when every server
    /// a profile chose has since been signed out: browsing falls back to the
    /// household so the profile isn't left blank, but reading a watchlist from
    /// servers it never chose is not a sensible recovery.
    ///
    /// So: no explicit choice means the household set (which genuinely is "all
    /// servers"), and an explicit choice is honoured exactly — including the empty
    /// one, which yields no destinations at all.
    public static func resolve(
        profiles: ProfilesModel,
        accountsProviders: any WatchlistAccountsProviding
    ) -> [ResolvedAccount] {
        // A server whose identity question was declined is left alone entirely.
        // See `Profile.watchlistDeclinedAccountIDs`: dismissing "who are you
        // here?" is not permission to read the account owner's list.
        let declined = profiles.declinedWatchlistAccountIDs(
            forProfile: profiles.activeProfileID
        )
        guard let chosen = profiles.storedActiveAccountIDs(for: profiles.activeProfileID)
        else {
            return accountsProviders.resolvedActiveAccounts.filter {
                !declined.contains($0.account.id)
            }
        }
        let chosenIDs = Set(chosen)
        return accountsProviders.resolvedActiveAccounts.filter {
            chosenIDs.contains($0.account.id) && !declined.contains($0.account.id)
        }
    }
}

/// Scope keys for the universal-watchlist runtime.
///
/// The split is load-bearing:
///
/// - ``live(profileID:identityGeneration:accountsKey:)`` keys objects that capture
///   credentials. A token override changing must rebuild them even when the person
///   did not change.
/// - ``persistent(profileID:accountsKey:plexIdentityKey:)`` keys last-known
///   results on disk. It must survive token refreshes and process restarts, but
///   must change when the actual Plex Home user or server set changes.
///
/// Mixing the two made cached library ownership useless. The process-local
/// generation restarts at zero and bumps while credentials restore, so yesterday's
/// persisted scope almost never equalled today's. The whole native view — including
/// every `ownedSource` already proved — was dropped on every launch, and every card
/// showed "+" until a fresh network read and library resolution finished.
enum UniversalWatchlistScope {
    static func live(
        profileID: String,
        identityGeneration: Int,
        accountsKey: String
    ) -> String {
        "\(profileID)#\(identityGeneration)#\(accountsKey)"
    }

    static func persistent(
        profileID: String,
        accountsKey: String,
        plexIdentityKey: String
    ) -> String {
        "\(profileID)#\(accountsKey)#\(plexIdentityKey)"
    }
}

/// One memoized membership set, keyed by the revision that changes whenever the
/// watchlist would. Main-actor isolated and process-wide because the hosts are
/// per-shell singletons and a stale revision simply misses the cache.
@MainActor
final class UniversalWatchlistMembershipCache {
    static let shared = UniversalWatchlistMembershipCache()
    private var revision: UInt64?
    private var cached: Set<MediaAliasID> = []
    private(set) var generation: UInt64 = 0

    func ids(for revision: UInt64) -> Set<MediaAliasID>? {
        self.revision == revision ? cached : nil
    }

    func store(_ ids: Set<MediaAliasID>, revision: UInt64) {
        self.revision = revision
        cached = ids
    }

    /// Forget the memo outright and advance the O(1) invalidation generation.
    func invalidate() {
        revision = nil
        cached = []
        generation &+= 1
    }
}

@MainActor
private final class UniversalWatchlistLoadingProgress {
    static let shared = UniversalWatchlistLoadingProgress()
    private var targetCountByProfileID: [String: Int] = [:]

    func targetCount(for profileID: String) -> Int? {
        targetCountByProfileID[profileID]
    }

    func update(profileID: String, targetCount: Int?) {
        let targetCount = targetCount.map { max($0, 0) }
        guard targetCountByProfileID[profileID] != targetCount else { return }
        targetCountByProfileID[profileID] = targetCount
        NotificationCenter.default.post(
            name: .universalWatchlistLoadingProgressDidChange,
            object: nil
        )
    }
}

enum NativeWatchlistOwnershipResolution {
    static let maximumConcurrentLookups = 8

    static func resolve(
        _ entries: [(MediaAliasID, WatchlistDestinationEntry)],
        known: [MediaAliasID: WatchlistLibraryCopy],
        maximumConcurrentLookups: Int = maximumConcurrentLookups,
        using resolver:
            (@Sendable (WatchlistDestinationEntry) async -> WatchlistLibraryCopy?)?
    ) async -> [WatchlistLibraryCopy?] {
        var resolved = entries.map { alias, entry -> WatchlistLibraryCopy? in
            guard let cached = known[alias] else { return nil }
            // A favorite is the library record itself. Discover, on the other
            // hand, supplies a catalog presentation, not a library rating key.
            guard let binding = entry.corroboratedProviderBinding,
                  binding.providerKind == cached.source.providerKind,
                  binding.providerKind.usesMediaBrowserAPI || binding.providerKind == .silo,
                  binding.accountDescriptorID == cached.source.accountID,
                  binding.providerItemID == cached.source.itemID,
                  entry.kind == cached.source.kind, let presentation = entry.presentation else { return cached }
            return WatchlistLibraryCopy(source: cached.source, presentation: presentation)
        }
        guard let resolver else { return resolved }

        let pending = entries.indices.filter {
            resolved[$0]?.presentation == nil
        }
        guard !pending.isEmpty else { return resolved }

        let limit = max(1, maximumConcurrentLookups)
        await withTaskGroup(
            of: (Int, WatchlistLibraryCopy?).self
        ) { group in
            var next = 0

            func submit(_ pendingOffset: Int) {
                let index = pending[pendingOffset]
                let entry = entries[index].1
                group.addTask {
                    (index, await resolver(entry))
                }
            }

            while next < min(limit, pending.count) {
                submit(next)
                next += 1
            }

            while let (index, copy) = await group.next() {
                if let copy {
                    resolved[index] = copy
                }
                if next < pending.count {
                    submit(next)
                    next += 1
                }
            }
        }
        return resolved
    }
}

@MainActor
public protocol UniversalWatchlistHost: AnyObject {
    var runtimeFeatureFlags: RuntimeFeatureFlags { get }
    var profiles: ProfilesModel { get }
    var universalWatchlist: WatchlistModel { get }
    var mediaAliasLedger: MediaAliasLedgerModel { get }
    var identityIndex: IdentityIndexModel { get }
    associatedtype Accounts: WatchlistAccountsProviding
    var accountsProviders: Accounts { get }

    /// The connected TRACKER destinations — Trakt, Simkl, and anything added
    /// later. Passed as destinations rather than as the services themselves so
    /// `AppRuntime` need not depend on any of them.
    ///
    /// A list rather than one property because these are peers: a viewer may sync
    /// to both, and when one service's API becomes unusable the others must carry
    /// on untouched.
    var trackerWatchlistDestinations: [any WatchlistDestination] { get }
    /// The connected trackers whose Dropped list follows the profile's dropped shows.
    var droppedShowDestinations: [any DroppedShowDestination] { get }

    /// Where the durable mutation outbox lives. Each shell resolves its own writable
    /// state directory (they differ between tvOS and iOS).
    var universalWatchlistStorageDirectory: URL? { get }

    var universalWatchlistReconciler: WatchlistReconciler? { get set }
    var universalWatchlistMutationStore: DurableWatchlistMutationStore? { get set }
    /// The last-known native watchlist of every destination this profile reads,
    /// and the ids of the destinations currently allowed to contribute.
    ///
    /// Evidence, never intent — see `WatchlistUnion`. Held on the host like the
    /// reconciler beside it, so the shells' existing teardown keeps working, and
    /// held in memory as well as on disk because watchlist membership is asked
    /// once per card and must not touch the filesystem to answer.
    var universalWatchlistNativeView: NativeWatchlistView { get set }
    /// Maps an anime between the id spaces trackers and media servers use, which
    /// otherwise never meet. See `AnimeIDBridgeStore`.
    var universalWatchlistAnimeBridge: AnimeIDBridgeStore { get }
    var universalWatchlistNativeViewStore:
        (any NativeWatchlistViewStoring)? { get set }
    /// True only after the native view for the CURRENT profile/identity/server
    /// scope has been decoded, scoped and installed.
    ///
    /// `store != nil` is not equivalent: while a new scope is being prepared the
    /// old store object still exists, and Home used that to resolve against the
    /// new scope's still-empty in-memory view.
    var universalWatchlistNativeViewLoaded: Bool { get set }
    var universalWatchlistDestinationIDs:
        Set<WatchlistDestinationID> { get set }
    /// Invalidates an older same-profile refresh when a newer one starts.
    var universalWatchlistRefreshGeneration: UInt64 { get set }
    var nativeWatchlistRefreshInFlight: WatchlistReconciler? { get set }
    /// Identity of the built reconciler: profile + Plex identity generation, so a
    /// "watching as" change rebuilds its destinations. Not just a profile id
    /// despite the name.
    var universalWatchlistProfileID: String? { get set }
    /// Bumps whenever the active Plex identity (token override) changes. Keys the
    /// reconciler above, so "watching as" someone else rebuilds its destinations.
    var plexWatchlistIdentityGeneration: Int { get }
    var universalWatchlistRetryScheduler: WatchlistRetryScheduler? { get set }
    var universalWatchlistShouldResumeAuthentication: Bool { get set }
    var universalWatchlistIdentityUpdateTask: Task<Void, Never>? { get set }

    func scheduleCloudPublish()

    /// Live account-level plex.tv tokens for Discover, read at the moment of use
    /// by the watchlist destinations.
    var plexDiscoverTokens: PlexDiscoverTokenBox { get }

    /// Guarantees every tracker's token store points at the ACTIVE profile,
    /// re-pointing if it doesn't and returning only once it does.
    ///
    /// The import reads whatever credentials the destinations hold, so this has
    /// to be true before it runs — otherwise it pulls another profile's
    /// watchlist and writes it here. Ordering the profile-switch path fixed the
    /// obvious caller and missed a second one (accounts invalidating re-enters
    /// `prepareUniversalWatchlist` on its own Task), which is why the guarantee
    /// belongs here rather than at each call site. Implementations must be
    /// idempotent and cheap when already scoped — this is called on every
    /// prepare.
    func ensureTrackersScopedToActiveProfile() async

    /// False throughout re-scoping, including a return to the same profile.
    /// Connection callbacks must defer rather than recursively start another scope change.
    var trackersAreScopedToActiveProfile: Bool { get }

    /// Whether the ACTIVE profile is locked and nobody has entered its PIN this
    /// run.
    ///
    /// Asked here, in the shared path, rather than trusted to each shell's
    /// control flow. A profile becomes active through many routes — deleting the
    /// one before it, a sync arriving, a credential refresh — and every one of
    /// them ends up invalidating accounts, which re-enters this runtime on its
    /// own Task. Guarding the routes individually means a route added later
    /// silently isn't guarded, and the two shells already disagreed about which
    /// ones were. Reading it once, here, is what makes the rule hold everywhere.
    var activeProfileAwaitsUnlock: Bool { get }
}

public extension UniversalWatchlistHost {
    var droppedShowDestinations: [any DroppedShowDestination] { [] }

    /// Navigation needs membership and title kinds, not a fully resolved card list.
    var navigationWatchlistAvailability: (hasItems: Bool, hasTitles: Bool)? {
        let enabled = runtimeFeatureFlags.isEnabled(.universalWatchlist)
        guard !enabled || isUniversalWatchlistPresentationReady else { return nil }
        let union = universalWatchlistUnion
        // The legacy read path has no authoritative empty-list signal here.
        let hasItems = !enabled || !union.activeAliasIDs.isEmpty
        if !enabled, union.orderedEntries.isEmpty { return (true, false) }
        do {
            let hasTitles = try universalWatchlist.hasUpcomingTitles(
                profileID: profiles.activeProfileID, union: union,
                aliasSnapshot: mediaAliasLedger.activeSnapshot,
                localPresentationScope: universalWatchlistPresentationScope
            )
            return (hasItems, hasTitles)
        } catch {
            PlozzLog.app.error("Unable to read Watchlist navigation availability")
            return nil
        }
    }

    var isUniversalWatchlistPresentationReady: Bool {
        universalWatchlistNativeViewLoaded
            && universalWatchlistProfileID?
                .hasPrefix("\(profiles.activeProfileID)#") == true
    }

    var universalWatchlistLoadingTargetCount: Int? {
        UniversalWatchlistLoadingProgress.shared.targetCount(
            for: profiles.activeProfileID
        )
    }

    /// The accounts the NATIVE watchlist import may read from — see
    /// `NativeWatchlistAccounts.resolve(profiles:accountsProviders:)`.
    var nativeWatchlistAccounts: [ResolvedAccount] {
        NativeWatchlistAccounts.resolve(
            profiles: profiles,
            accountsProviders: accountsProviders
        )
    }

    private var isUniversalWatchlistReconciliationReady: Bool {
        guard runtimeFeatureFlags.isEnabled(.universalWatchlist),
              trackersAreScopedToActiveProfile,
              universalWatchlistNativeViewLoaded,
              universalWatchlistReconciler != nil else { return false }
        return universalWatchlistProfileID == UniversalWatchlistScope.live(
            profileID: profiles.activeProfileID,
            identityGeneration: plexWatchlistIdentityGeneration,
            accountsKey: nativeWatchlistAccounts
                .map(\.account.id).sorted().joined(separator: ",")
        )
    }

    private func mayReadUniversalWatchlist() -> Bool {
        if OfflineMode.shared.isEnabled {
            return false
        } else if activeProfileAwaitsUnlock {
            PlozzLog.app.info("Watchlist refresh deferred — profile locked")
        } else if profiles.activeProfile.needsSetup {
            PlozzLog.app.info("Watchlist refresh deferred — profile awaiting setup")
        } else if !profiles.actionableIdentityAccountIDs(
            forProfile: profiles.activeProfileID,
            importAccountIDs: ProfileServerIdentityPolicy
                .importPlexAccountIDs(in: nativeWatchlistAccounts)
        ).isEmpty {
            PlozzLog.app.info("Watchlist refresh deferred — server awaiting identity")
        } else {
            return true
        }
        return false
    }

    /// Dropped shows follow the same tracker accounts as the watchlist, so they
    /// sync whenever the watchlist prepares.
    func startDroppedShowTrackerSync() {
        DroppedShowTrackerRuntime.shared.attach(
            destinations: { [weak self] in self?.droppedShowDestinations ?? [] },
            isReady: { [weak self] in
                guard let self else { return false }
                return trackersAreScopedToActiveProfile && !activeProfileAwaitsUnlock
            },
            bridge: { [weak self] in await self?.universalWatchlistAnimeBridge.refreshIfNeeded() }
        )
        DroppedShowTrackerRuntime.shared.requestSync()
    }

    func refreshWatchlistOnRevisit() async {
        guard isUniversalWatchlistReconciliationReady, mayReadUniversalWatchlist(),
              nativeWatchlistRefreshInFlight !== universalWatchlistReconciler else { return }
        await refreshNativeWatchlistView()
    }

    func prepareUniversalWatchlist() async {
        guard runtimeFeatureFlags.isEnabled(.universalWatchlist) else { return }
        let profileID = profiles.activeProfileID
        let started = Date()
        do {
            try universalWatchlist.activate(profileID: profileID)
            // The old import wrote every native entry into the ledger as durable
            // intent. Drop those records once, before anything reads the
            // watchlist, so a title only survives while a server that actually
            // holds it is still switched on.
            // Undo declines that were never chosen. A closed sheet used to be
            // read as "don't use this server", and watching as the account
            // owner leaves no Home-user binding either — so a viewer who simply
            // dismissed the question had their own server excluded and their
            // watchlist emptied. Clearing once is safe: a decline the person
            // actually meant is one tap to make again, whereas the silent
            // version is invisible and unexplained.
            profiles.clearInferredWatchlistDeclines()
            let retired = try universalWatchlist.retireNativeImports(
                profileID: profileID
            )
            if retired > 0 {
                PlozzLog.app.info("Watchlist retired imported intents count=\(retired)")
                scheduleCloudPublish()
            }
            try await mediaAliasLedger.activate(profileID: profileID)
            try await seedLegacyUniversalWatchlist()
            // Before anything reads a destination.
            await ensureTrackersScopedToActiveProfile()
            // Every step above suspends, and the active profile can change across
            // any of them. Building the reconciler for a profile that is no
            // longer active gives it THAT profile's destinations and credentials,
            // and the refresh below would then cache one profile's watchlist
            // against another — the guard inside the refresh only notices changes
            // that happen after it starts, so it can't catch this. The switch
            // that superseded us runs its own prepare; dropping here is correct.
            guard profiles.activeProfileID == profileID else {
                PlozzLog.app.info("Watchlist prepare superseded — profile changed during hydrate")
                return
            }
            guard trackersAreScopedToActiveProfile else {
                PlozzLog.app.info("Watchlist prepare deferred — trackers still changing profile")
                return
            }
            startDroppedShowTrackerSync()
            try await makeUniversalWatchlistReconciler(profileID: profileID)
            PlozzLog.app.info(
                "Watchlist hydrate entries=\(universalWatchlist.activeSnapshot.orderedEntries.count) ms=\(Int(Date().timeIntervalSince(started) * 1000))"
            )
            // A profile that hasn't been through setup inherits every server in
            // the household, so reading now would show it the household's
            // aggregate watchlist. Its own state is hydrated above; the refresh
            // waits until it knows which servers this profile actually uses.
            // Re-checked immediately before the refresh for the same reason: the
            // reconciler build and the auth resume both suspend.
            guard profiles.activeProfileID == profileID else {
                PlozzLog.app.info("Watchlist refresh superseded — profile changed before refresh")
                return
            }
            guard isUniversalWatchlistReconciliationReady,
                  mayReadUniversalWatchlist() else { return }
            if universalWatchlistShouldResumeAuthentication {
                await resumeUniversalWatchlistAuthentication()
            }
            guard profiles.activeProfileID == profileID,
                  isUniversalWatchlistReconciliationReady,
                  mayReadUniversalWatchlist() else { return }
            await refreshNativeWatchlistView()
        } catch {
            PlozzLog.app.error("Watchlist local preparation failed")
        }
    }

    /// The universal identity resolver over this device's live evidence and the
    /// profile's durable Plozz ledger.
    ///
    /// Built on demand rather than published: it is a value over two snapshots the
    /// shells already observe, and publishing a third observable derived from both
    /// would add an observation edge — and a republication wave — for nothing. Take
    /// one per prepared-state pass and reuse it; never call this from a SwiftUI
    /// `body` or `init`.
    var titleIdentityResolver: TitleIdentityResolver {
        let index = identityIndex.identitySnapshot
        let aliases = mediaAliasLedger.activeSnapshot
        var hasher = Hasher()
        hasher.combine(ObjectIdentifier(universalWatchlist))
        // Counts only, and only O(1) ones. `crossServerIdentityCount` looks like a
        // peer of `identityCount` but is documented diagnostics: it scans every
        // indexed identity and builds a Set per entry. It has no place on a path
        // callers reach per item.
        hasher.combine(index.identityCount)
        hasher.combine(aliases.recordsByID.count)
        hasher.combine(aliases.activeRecordCount)
        return TitleIdentityResolver(
            index: index,
            aliases: aliases,
            revision: UInt64(bitPattern: Int64(hasher.finalize()))
        )
    }

    /// A cheap value that changes whenever anything `universalWatchlistMembership`
    /// depends on changes: the identity index, the durable alias ledger, or the
    /// watchlist itself. Consumers cache membership against it rather than resolving
    /// an identity per card body — see `MediaItemActionCoordinator.membershipCache`.
    ///
    /// Every input is O(1), because this is read once per item: hashing the whole
    /// active id set would be O(watchlist) per card, trading one hot cost for
    /// another. A local toggle additionally clears the cache outright, so the only
    /// gap is a REMOTE sync that adds and removes the same number of titles between
    /// two reads — which self-heals on the next change of any input.
    var universalWatchlistMembershipRevision: UInt64 {
        let index = identityIndex.identitySnapshot
        let aliases = mediaAliasLedger.activeSnapshot
        var hasher = Hasher()
        hasher.combine(index.identityCount)
        hasher.combine(aliases.recordsByID.count)
        hasher.combine(aliases.activeRecordCount)
        hasher.combine(universalWatchlist.activeSnapshot.activeAliasIDs.count)
        // Tombstones, not just active ids. Removing a title whose presence came
        // from a DESTINATION's list rather than from a local intent adds an
        // `.absent` intent without ever decrementing the active count — every
        // other input here is untouched too, so without this the revision is
        // identical before and after the removal and the memoized membership set
        // is reused: the write reached the server, and the bookmark stayed filled.
        hasher.combine(universalWatchlist.activeSnapshot.tombstoneCount)
        // The native side moves independently of the ledger: a server switched
        // off, or a refresh that returns a different list, changes what the
        // viewer sees without touching a single intent. Counting destinations
        // and their entries keeps this O(1) while still noticing both.
        hasher.combine(universalWatchlistDestinationIDs.count)
        hasher.combine(universalWatchlistNativeView.bucketsByDestinationID.count)
        for bucket in universalWatchlistNativeView.bucketsByDestinationID.values {
            hasher.combine(bucket.entries.count)
        }
        hasher.combine(UniversalWatchlistMembershipCache.shared.generation)
        return UInt64(bitPattern: Int64(hasher.finalize()))
    }

    /// The watchlist as the viewer sees it. See `WatchlistUnion`.
    ///
    /// Built on demand rather than published, for the same reason as
    /// `titleIdentityResolver`: it is a value over state the shells already
    /// observe. Take one per prepared-state pass and reuse it; never call this
    /// from a SwiftUI `body`.
    /// The alias ids on the watchlist, memoized against the same revision the
    /// card-level membership cache keys on.
    ///
    /// Separate from `universalWatchlistUnion` because the two have opposite
    /// shapes: a card asks "is this one title on the list" thousands of times
    /// and needs a Set, while the row asks "what is on the list, in order" once
    /// and needs the sorted entries. Serving the first from the second rebuilt
    /// and re-sorted the whole watchlist per card.
    var universalWatchlistMembershipIDs: Set<MediaAliasID> {
        let revision = universalWatchlistMembershipRevision
        if let cached = UniversalWatchlistMembershipCache.shared.ids(for: revision) {
            return cached
        }
        let ids = universalWatchlistUnion.activeAliasIDs
        UniversalWatchlistMembershipCache.shared.store(ids, revision: revision)
        return ids
    }

    var universalWatchlistUnion: WatchlistUnion {
        universalWatchlist.union(
            profileID: profiles.activeProfileID,
            nativeView: universalWatchlistNativeView,
            aliasSnapshot: mediaAliasLedger.activeSnapshot,
            enabledDestinationIDs: universalWatchlistDestinationIDs
        )
    }

    func universalWatchlistMembership(_ item: MediaItem) -> Bool {
        guard runtimeFeatureFlags.isEnabled(.universalWatchlist) else {
            return false
        }
        // One identity path. Resolving through `universalWatchlistAliasID` rather
        // than the item's own evidence means a Plex Discover row (which carries only
        // a PlexGuid) and a Jellyfin row (which carries IMDb) both reach the same
        // Plozz UUID when the index knows they are one title — so the heart on a card
        // and the heart on the page it opens can no longer disagree. It is also the
        // SAME call the write makes, which is what keeps a freshly created alias
        // visible to the button that just created it.
        guard let aliasID = universalWatchlistAliasID(for: item) else { return false }
        // Through the LEDGER's redirect graph, which is the same map the union
        // keyed itself by. Going through the watchlist snapshot's own table
        // instead left a merged title with two ids and made the card disagree
        // with the page it opens.
        let resolved = mediaAliasLedger.activeSnapshot.resolvedAliasID(for: aliasID)
            ?? aliasID
        // The MEMBERSHIP SET, not the union. This is a per-card path, and
        // building the union means allocating and SORTING every entry — 178 of
        // them on the reporting device — once per card body. That is the exact
        // trade the comment on `universalWatchlistMembershipRevision` warns
        // against, and it turned a Set lookup into the app's startup stall.
        return universalWatchlistMembershipIDs.contains(resolved)
    }

    func resolvedUniversalWatchlistItems(
        candidates: [MediaItem]
    ) -> [MediaItem] {
        let aliasSnapshot = mediaAliasLedger.activeSnapshot
        let current = WatchlistPresentationResolver.indexCurrentItems(
            candidates,
            in: aliasSnapshot
        )
        let union = universalWatchlistUnion
        let indexedSources = identityIndex.identitySourcesProvider
        let capabilities = MediaCapabilities.detected()
        let resolved = (try? universalWatchlist.presentationSnapshot(
            profileID: profiles.activeProfileID,
            union: union,
            aliasSnapshot: aliasSnapshot,
            currentItemsByAliasID: current,
            // Lets an entry with no live candidate still find its owned copy — a
            // library film watchlisted in Plozz appears in no other Home row, so
            // without this it renders as "not in your library" while sitting in it.
            indexedSources: indexedSources,
            capabilities: capabilities,
            localPresentationScope: universalWatchlistPresentationScope
        )) ?? []
        let nativeArtwork = Set(union.orderedEntries.compactMap { $0.ownedPresentation == nil ? nil : $0.aliasID })
        let providers = Dictionary(nativeWatchlistAccounts.map { ($0.account.id, $0.provider) },
                                   uniquingKeysWith: { first, _ in first })
        return resolved.map { entry in
            var item = entry.item
            // Tracker-only entries have no native library presentation. Use
            // only a current index match, never a synced or cached source hint.
            guard !nativeArtwork.contains(entry.id), item.locallyValidatedPlayableSource,
                  !item.sources.isEmpty, item.discoverySources.isEmpty else { return item }
            let currentWide = item.heroBackdropURL ?? item.backdropURL
            let hasPoster = item.posterURL.flatMap { item.artworkMetadataSource(for: $0) } == .server
            let hasWide = currentWide.flatMap { item.artworkMetadataSource(for: $0) } == .server
            guard !hasPoster || !hasWide else { return item }
            guard MediaItemIdentity.hasStrongRetargetIdentity(item) else { return item }
            let matches = indexedSources(item).filter { source in
                guard let provider = providers[source.accountID] else { return false }
                return provider.kind == source.providerKind && source.kind == item.kind
                    && !item.rejectedSourceIDs.contains(source.id)
                    && item.canAdoptWatchlistArtwork(from: source.accountID, itemID: source.itemID, kind: source.kind)
            }
            guard let source = CrossSourceSelector.bestSelection(from: matches, capabilities: capabilities)?.source,
                  let provider = providers[source.accountID] else { return item }
            let poster = !hasPoster && item.posterURL.map(provider.ownsPersistedImageURL) != true
            let wide = !hasWide && currentWide.map(provider.ownsPersistedImageURL) != true
            guard poster || wide else { return item }
            item.preferWatchlistArtwork(
                poster: poster ? provider.imageURL(itemID: source.itemID, kind: .primary, maxWidth: 500) : nil,
                backdrop: wide ? provider.imageURL(itemID: source.itemID, kind: .backdrop, maxWidth: 1280) : nil,
                heroBackdrop: wide ? provider.imageURL(itemID: source.itemID, kind: .backdrop, maxWidth: 3840) : nil,
                accountID: source.accountID, retainingFallbacks: true
            )
            return item
        }
    }

    private var universalWatchlistPresentationScope: String {
        let accounts = accountsProviders.resolvedActiveAccounts.map(\.account)
        let accountsKey = accounts.map { account in
            let fields = [
                account.id, account.server.id, account.server.provider.rawValue,
                account.server.baseURL.absoluteString, account.userID,
                accountsProviders.credentialRevision(account).rawValue.uuidString
            ]
            return fields.map { "\($0.utf8.count):\($0)" }.joined()
        }.sorted().joined(separator: "|")
        return UniversalWatchlistScope.live(
            profileID: profiles.activeProfileID,
            identityGeneration: plexWatchlistIdentityGeneration,
            accountsKey: accountsKey + "#" + profiles.activeProfile.plexPlaybackIdentityKey(for: accounts)
        )
    }

    /// Re-signs last-known artwork for this process without a network lookup.
    ///
    /// Home/native-watchlist snapshots correctly strip credentials before they
    /// hit disk. That leaves enough resource identity to sync and diagnose, but
    /// not a URL Plex/Jellyfin can serve after relaunch. Owned server art is
    /// reconstructed from its playback account; Plex Discover art keeps separate
    /// artwork provenance because playback may have been retargeted to a Jellyfin
    /// or share copy. This happens before Home publishes, so first paint uses the
    /// intended poster instead of failing into an external fallback and changing
    /// again later.
    func rehydratedPersistedArtwork(
        _ items: [MediaItem]
    ) -> [MediaItem] {
        let activeProfile = profiles.activeProfile
        let activeProviders = accountsProviders.homeAccounts
        let nativeAccounts = nativeWatchlistAccounts
        let discoverSigners: [(
            accountID: String,
            provider: PlexProvider,
            token: String?
        )] = nativeAccounts.compactMap { resolved in
            guard let provider = resolved.provider as? PlexProvider else {
                return nil
            }
            let accountID = resolved.account.id
            let token = plexDiscoverTokens.token(for: accountID)
            let requiresHomeUserToken =
                activeProfile.homeUserBinding(forPlexAccount: accountID) != nil
            guard token != nil || !requiresHomeUserToken else { return nil }
            return (accountID, provider, token)
        }
        var providersByAccountID: [String: any MediaProvider] = [:]
        for resolved in activeProviders + nativeAccounts {
            providersByAccountID[resolved.account.id] = resolved.provider
        }
        let referencedAccountIDs = Set(items.flatMap { item in
            Array(item.artworkSourceAccountIDsByURL.values)
                + [item.sourceAccountID, item.selectedSourceAccountID]
                    .compactMap { $0 }
        })
        for accountID in referencedAccountIDs
        where providersByAccountID[accountID] == nil {
            providersByAccountID[accountID] =
                accountsProviders.provider(forAccountID: accountID)
        }

        // Only reuse work within this synchronous batch. The next publication
        // must resolve current profile/provider credentials again.
        var sanitizedKeys: [URL: String] = [:]
        func artworkKey(_ url: URL) -> String {
            if let key = sanitizedKeys[url] { return key }
            let key = SyncURLSanitizer.sanitize(url).absoluteString
            sanitizedKeys[url] = key
            return key
        }
        var discoverURLs: [WatchlistArtworkRequest: URL?] = [:]
        var localURLs: [WatchlistArtworkRequest: (url: URL, accountID: String)?] = [:]

        return items.map { persistedItem in
            var item = persistedItem
            var rehydratedArtworkSources: [(URL, String)] = []

            @MainActor func rehydratedDiscoverURL(_ url: URL?) -> URL? {
                guard let url else { return nil }
                let accountID =
                    item.artworkSourceAccountIDsByURL[artworkKey(url)]
                    ?? item.sourceAccountID
                let request = WatchlistArtworkRequest(
                    url: url, accountID: accountID, playbackAccountID: nil, maxWidth: nil
                )
                if let cached = discoverURLs[request] {
                    if let cached, let accountID {
                        rehydratedArtworkSources.append((cached, accountID))
                    }
                    return cached ?? url
                }
                discoverURLs.updateValue(nil, forKey: request)
                guard let accountID,
                      let signer = discoverSigners.first(where: {
                          $0.accountID == accountID
                      })
                else { return url }
                guard let signed =
                    signer.provider.reauthenticatedDiscoverImageURL(
                    url,
                    discoverToken: signer.token
                ) else { return url }
                discoverURLs[request] = signed
                rehydratedArtworkSources.append((signed, accountID))
                return signed
            }
            if !discoverSigners.isEmpty {
                item.posterURL = rehydratedDiscoverURL(item.posterURL)
                item.seriesPosterURL = rehydratedDiscoverURL(item.seriesPosterURL)
                item.backdropURL = rehydratedDiscoverURL(item.backdropURL)
                item.heroBackdropURL = rehydratedDiscoverURL(item.heroBackdropURL)
                item.fallbackArtworkURL = rehydratedDiscoverURL(item.fallbackArtworkURL)
                item.logoURL = rehydratedDiscoverURL(item.logoURL)
                item.artworkSelections = item.artworkSelections.map { selection in
                    ArtworkSelection(
                        placement: selection.placement,
                        references: selection.references.map { reference in
                            guard case .remote(let url) = reference,
                                  let signed = rehydratedDiscoverURL(url)
                            else { return reference }
                            return .remote(signed)
                        }
                    )
                }
                item.people = item.people.map { person in
                    guard let signed = rehydratedDiscoverURL(person.imageURL)
                    else { return person }
                    var person = person
                    person.imageURL = signed
                    return person
                }
            }

            @MainActor func finalizedItem() -> MediaItem {
                var result = item
                for (url, accountID) in rehydratedArtworkSources {
                    result.artworkSourceAccountIDsByURL[artworkKey(url)] = accountID
                }
                return result
            }

            guard item.locallyValidatedPlayableSource else {
                return finalizedItem()
            }
            let playbackAccountID =
                item.selectedSourceAccountID ?? item.sourceAccountID
            let playbackProvider = playbackAccountID.flatMap {
                providersByAccountID[$0]
            }

            @MainActor func reauthenticatedLocalURL(
                _ url: URL?,
                maxWidth: Int?
            ) -> URL? {
                guard let url else { return nil }
                let artworkAccountID = item.artworkSourceAccountIDsByURL[artworkKey(url)]
                let request = WatchlistArtworkRequest(
                    url: url, accountID: artworkAccountID,
                    playbackAccountID: playbackAccountID, maxWidth: maxWidth
                )
                if let cached = localURLs[request] {
                    if let cached {
                        rehydratedArtworkSources.append((cached.url, cached.accountID))
                    }
                    return cached?.url
                }
                localURLs.updateValue(nil, forKey: request)
                if let accountID = artworkAccountID {
                    guard let provider = providersByAccountID[accountID],
                          provider.ownsPersistedImageURL(url)
                    else { return nil }
                    guard let signed = provider.reauthenticatedImageURL(
                        url,
                        maxWidth: maxWidth
                    ) else { return nil }
                    localURLs[request] = (signed, accountID)
                    // Typed selections repeat the direct poster and hero without
                    // a size override. Reuse only the exact same rendition.
                    if maxWidth != nil, !item.artworkSelections.isEmpty, artworkKey(url) == artworkKey(signed) {
                        let originalSize = WatchlistArtworkRequest(
                            url: url, accountID: accountID, playbackAccountID: playbackAccountID, maxWidth: nil
                        )
                        localURLs[originalSize] = (signed, accountID)
                    }
                    rehydratedArtworkSources.append((signed, accountID))
                    return signed
                }
                var candidates: [(
                    accountID: String,
                    provider: any MediaProvider
                )] = []
                var seen = Set<String>()
                if let playbackAccountID, let playbackProvider {
                    seen.insert(playbackAccountID)
                    candidates.append((
                        playbackAccountID,
                        playbackProvider
                    ))
                }
                for resolved in activeProviders
                where seen.insert(resolved.account.id).inserted {
                    candidates.append((
                        resolved.account.id,
                        resolved.provider
                    ))
                }
                let owners = candidates.filter {
                    $0.provider.ownsPersistedImageURL(url)
                }
                guard owners.count == 1 else { return nil }
                guard let signed =
                    owners[0].provider.reauthenticatedImageURL(
                    url,
                    maxWidth: maxWidth
                ) else { return nil }
                localURLs[request] = (signed, owners[0].accountID)
                rehydratedArtworkSources.append((
                    signed,
                    owners[0].accountID
                ))
                return signed
            }

            func playbackFallback(
                for url: URL?,
                kind: ImageKind,
                maxWidth: Int
            ) -> URL? {
                guard let playbackProvider,
                      let url,
                      playbackProvider.ownsPersistedImageURL(url)
                else { return nil }
                guard let signed = playbackProvider.imageURL(
                    itemID: item.id,
                    kind: kind,
                    maxWidth: maxWidth
                ) else { return nil }
                if let playbackAccountID {
                    rehydratedArtworkSources.append((
                        signed,
                        playbackAccountID
                    ))
                }
                return signed
            }

            func missingArtworkFallback(
                kind: ImageKind,
                maxWidth: Int
            ) -> URL? {
                guard let playbackProvider,
                      playbackProvider.kind == .plex,
                      item.kind == .movie || item.kind == .series,
                      let signed = playbackProvider.imageURL(
                          itemID: item.id,
                          kind: kind,
                          maxWidth: maxWidth
                      )
                else { return nil }
                if let playbackAccountID {
                    rehydratedArtworkSources.append((
                        signed,
                        playbackAccountID
                    ))
                }
                return signed
            }

            if let poster =
                reauthenticatedLocalURL(item.posterURL, maxWidth: 500)
                ?? (item.posterURL == nil
                    ? missingArtworkFallback(
                        kind: .primary,
                        maxWidth: 500
                    )
                    : nil)
                ?? playbackFallback(
                    for: item.posterURL,
                    kind: .primary,
                    maxWidth: 500
                ) {
                item.posterURL = poster
            }
            if let seriesPoster = reauthenticatedLocalURL(
                item.seriesPosterURL,
                maxWidth: 500
            ) {
                item.seriesPosterURL = seriesPoster
            } else if item.seriesPosterURL == nil,
                      let seriesPoster = missingArtworkFallback(
                          kind: .primary,
                          maxWidth: 500
                      ) {
                item.seriesPosterURL = seriesPoster
            }
            if let backdrop =
                reauthenticatedLocalURL(item.backdropURL, maxWidth: 1280)
                ?? (item.backdropURL == nil
                    ? missingArtworkFallback(
                        kind: .backdrop,
                        maxWidth: 1280
                    )
                    : nil)
                ?? playbackFallback(
                    for: item.backdropURL,
                    kind: .backdrop,
                    maxWidth: 1280
                ) {
                item.backdropURL = backdrop
            }
            if let hero =
                reauthenticatedLocalURL(
                    item.heroBackdropURL,
                    maxWidth: 3840
                )
                ?? (item.heroBackdropURL == nil
                    ? missingArtworkFallback(
                        kind: .backdrop,
                        maxWidth: 3840
                    )
                    : nil)
                ?? playbackFallback(
                    for: item.heroBackdropURL,
                    kind: .backdrop,
                    maxWidth: 3840
                ) {
                item.heroBackdropURL = hero
            }
            if let fallback = reauthenticatedLocalURL(
                item.fallbackArtworkURL,
                maxWidth: 1280
            ) {
                item.fallbackArtworkURL = fallback
            }
            if let logo = reauthenticatedLocalURL(
                item.logoURL,
                maxWidth: nil
            ) {
                item.logoURL = logo
            }
            item.artworkSelections = item.artworkSelections.map { selection in
                ArtworkSelection(
                    placement: selection.placement,
                    references: selection.references.map { reference in
                        guard case .remote(let url) = reference,
                              let signed = reauthenticatedLocalURL(
                                  url,
                                  maxWidth: nil
                              )
                        else { return reference }
                        return .remote(signed)
                    }
                )
            }
            item.people = item.people.map { person in
                guard let signed = reauthenticatedLocalURL(
                          person.imageURL,
                          maxWidth: 500
                      )
                else { return person }
                var person = person
                person.imageURL = signed
                return person
            }
            return finalizedItem()
        }
    }

    func performUniversalWatchlist(
        adding: Bool,
        item: MediaItem
    ) async -> Bool {
        guard runtimeFeatureFlags.isEnabled(.universalWatchlist),
              !activeProfileAwaitsUnlock,
              item.kind == .movie || item.kind == .series else { return false }
        let profileID = profiles.activeProfileID
        let presentationScope = universalWatchlistPresentationScope
        guard let evidence = universalWatchlistEvidence(for: item)
        else { return false }
        do {
            let aliasID = try await mediaAliasLedger.resolveOrCreate(
                profileID: profileID,
                evidence: evidence,
                preferredAliasID: universalWatchlistPreferredAliasID(for: item)
            )
            guard profileID == profiles.activeProfileID, !activeProfileAwaitsUnlock,
                  presentationScope == universalWatchlistPresentationScope else {
                PlozzLog.app.info("Watchlist local mutation dropped — scope changed during identity resolution")
                return false
            }
            if adding {
                try universalWatchlist.add(
                    profileID: profileID,
                    aliasID: aliasID,
                    kind: item.kind,
                    presentation: evidence.presentation
                )
                let activeAccountIDs = Set(
                    accountsProviders.resolvedActiveAccounts.map(\.account.id)
                )
                if let accountID = item.sourceAccountID,
                   activeAccountIDs.contains(accountID) {
                    var retained = item
                    retained.sources.removeAll {
                        !activeAccountIDs.contains($0.accountID)
                    }
                    universalWatchlist.retainLocalPresentation(
                        retained,
                        aliasID: aliasID,
                        scope: presentationScope
                    )
                }
            } else {
                try universalWatchlist.remove(
                    profileID: profileID,
                    aliasID: aliasID,
                    kind: item.kind,
                    presentation: evidence.presentation
                )
            }
            announceUniversalWatchlistDidChange()
            scheduleCloudPublish()
            return true
        } catch {
            PlozzLog.app.error("Watchlist local mutation failed")
            return false
        }
    }

    func beginUniversalWatchlistFanOut(
        adding: Bool,
        item: MediaItem
    ) {
        let profileID = profiles.activeProfileID
        guard let evidence = universalWatchlistEvidence(for: item),
              let aliasID = MediaAliasResolver.lookup(
                evidence: evidence,
                preferredAliasID: universalWatchlistPreferredAliasID(for: item),
                in: mediaAliasLedger.activeSnapshot
              ),
              let target = universalMutationTarget(
                aliasID: aliasID,
                item: item
              ),
              let reconciler = universalWatchlistReconciler else {
            return
        }
        let retryScheduler = universalWatchlistRetryScheduler
        Task { [weak self] in
            guard let self, self.profiles.activeProfileID == profileID,
                  !self.activeProfileAwaitsUnlock, self.universalWatchlistReconciler === reconciler else { return }
            do {
                try await reconciler.enqueueFanOut(
                    profileID: profileID,
                    desiredState: adding ? .present : .absent,
                    target: target
                )
            } catch {
                PlozzLog.app.error("Could not queue Watchlist changes")
                return
            }
            guard !OfflineMode.shared.isEnabled else { return }
            let processed = await reconciler.drain(profileID: profileID)
            await retryScheduler?.reschedule()
            let status = await reconciler.diagnostics(profileID: profileID)
            PlozzLog.app.info(
                "Watchlist queue depth=\(status.queueDepth) processed=\(processed) retry=\(status.transientFailureCount) auth=\(status.authenticationFailureCount) identity=\(status.unsupportedIdentityCount) permanent=\(status.permanentFailureCount)"
            )
        }
    }

    func watchlistProviderChange(for accountID: String) -> WatchlistProviderChange? {
        guard let resolved = nativeWatchlistAccounts.first(where: { $0.account.id == accountID }) else { return nil }
        return WatchlistProviderChange(
            profileNamespace: profiles.activeNamespace, accountID: accountID,
            serverUserID: resolved.plexHomeUserID ?? resolved.provider.session.userID
        )
    }

    func seedLegacyUniversalWatchlist() async throws {
        let profileID = profiles.activeProfileID
        let contentStore = HomeContentStore(
            namespace: profiles.activeNamespace
        )
        let migration = try universalWatchlist.migrationMetadata(
            profileID: profileID
        )
        let legacyAliasIDs = Set(
            universalWatchlist.activeSnapshot.intentsByAliasID.values
                .filter { $0.origin == .legacyHomeSeed }
                .map(\.aliasID)
        )
        if migration.legacyHomeSeedCompletedAt != nil {
            if migration.legacyPresentationArtworkScrubbedAt == nil {
                if try await mediaAliasLedger.clearPresentationArtwork(
                    profileID: profileID,
                    aliasIDs: legacyAliasIDs
                ) > 0 {
                    scheduleCloudPublish()
                }
                try universalWatchlist
                    .markLegacyPresentationArtworkScrubbed(
                        profileID: profileID
                    )
            }
            contentStore.clearLegacyWatchlistSeed()
            return
        }
        let legacySeed = contentStore.loadLegacyWatchlistSeed()
        guard legacySeed != nil
                || !contentStore.hasPendingLegacyWatchlistSeed
        else { return }
        let cached =
            (legacySeed ?? [])
            + (contentStore.load()?.watchlist ?? [])
        var entries: [(MediaAliasID, MediaItemKind, MediaAliasPresentation?)] = []
        var resolvedLegacyAliasIDs = Set<MediaAliasID>()
        for item in cached where item.kind == .movie || item.kind == .series {
            guard var evidence = universalWatchlistEvidence(for: item)
            else { continue }
            evidence.presentation?.artworkURL = nil
            evidence.presentation?.backdropURL = nil
            let aliasID = try await mediaAliasLedger.resolveOrCreate(
                profileID: profileID,
                evidence: evidence
            )
            resolvedLegacyAliasIDs.insert(aliasID)
            entries.append((aliasID, item.kind, evidence.presentation))
        }
        let aliasesToScrub =
            legacyAliasIDs.union(resolvedLegacyAliasIDs)
        if try await mediaAliasLedger.clearPresentationArtwork(
            profileID: profileID,
            aliasIDs: aliasesToScrub
        ) > 0 {
            scheduleCloudPublish()
        }
        try universalWatchlist.seedLegacyIfNeeded(
            profileID: profileID,
            entries: entries
        )
        try universalWatchlist.markLegacyPresentationArtworkScrubbed(
            profileID: profileID
        )
        contentStore.clearLegacyWatchlistSeed()
        PlozzLog.app.info("Watchlist legacy seed count=\(entries.count)")
    }

    /// Re-reads every enabled destination's own watchlist into the read-time
    /// view, and reconciles what they hold against explicit intent.
    ///
    /// This used to be `importUniversalNativeWatchlists`, and it wrote what it
    /// read into the profile's durable ledger as `.present` intents. That made a
    /// server's contribution permanent: switching the server off left every
    /// title it had supplied behind, because intent is deliberately
    /// server-independent and nothing recorded where those titles had come from
    /// in a way that could be undone. Now the entries land in
    /// `universalWatchlistNativeView`, which the union reads over the
    /// destinations that are enabled *right now* — so switching a server off
    /// retracts its contribution for free.
    ///
    /// Reconciliation distinguishes an add that never landed from a title that a
    /// destination accepted and later removed. The former is retried; the latter
    /// becomes a durable removal and is fanned out to every other destination.
    func refreshNativeWatchlistView() async {
        guard let reconciler = universalWatchlistReconciler else { return }
        let profileID = profiles.activeProfileID
        UniversalWatchlistLoadingProgress.shared.update(
            profileID: profileID,
            targetCount: nil
        )
        universalWatchlistRefreshGeneration &+= 1
        let refreshGeneration = universalWatchlistRefreshGeneration
        nativeWatchlistRefreshInFlight = reconciler
        defer {
            if universalWatchlistRefreshGeneration == refreshGeneration {
                nativeWatchlistRefreshInFlight = nil
            }
        }
        func refreshIsCurrent() -> Bool {
            profiles.activeProfileID == profileID
                && trackersAreScopedToActiveProfile && !activeProfileAwaitsUnlock
                && universalWatchlistReconciler === reconciler
                && universalWatchlistRefreshGeneration == refreshGeneration
        }
        let started = Date()
        // Native results describe this exact intent generation. Capturing after
        // the network suspension would let an absence fetched before a local
        // re-add erase that newer action.
        let observedIntentsByAlias =
            universalWatchlist.activeSnapshot.intentsByAliasID
        let report = await reconciler.fetchNativeEntries()
        // Belt to the caller's braces. Fetching is network work, and what comes
        // back reflects whatever credentials the destinations held when it
        // started; if the active profile moved underneath us in the meantime,
        // these are somebody else's entries and must not be recorded here.
        // Ordering the switch is the real fix — this makes a mistake there
        // fail closed instead of silently caching a stranger's watchlist.
        guard refreshIsCurrent() else {
            PlozzLog.app.info("Watchlist refresh dropped — profile changed mid-fetch")
            return
        }
        let successfulDestinationIDs = Set(
            report.successes.map(\.destinationID)
        )
        var resolvableEntries:
            [(WatchlistDestinationID, WatchlistDestinationEntry)] = []
        var resolutionRequests: [MediaAliasResolutionRequest] = []
        // Widen every entry's ids before anything is resolved. A tracker's row
        // knows a show only as AniList/MAL and a server's row only as
        // AniDB/TMDb/TVDb, so without this they share nothing to match on and
        // the ledger — correctly refusing to merge records with no common
        // evidence — mints two aliases for one show. The viewer then sees it
        // twice: once as the copy they own, once as one to request.
        let animeBridge = await universalWatchlistAnimeBridge.refreshIfNeeded()
        guard refreshIsCurrent() else { return }
        for read in report.successes {
            for entry in read.entries {
                guard let evidence = entry.mediaAliasEvidence else { continue }
                resolvableEntries.append((read.destinationID, entry))
                resolutionRequests.append(MediaAliasResolutionRequest(
                    evidence: evidence.bridgingAnimeIdentities(using: animeBridge)
                ))
            }
        }
        let resolvedAliasIDs: [MediaAliasID]
        do {
            resolvedAliasIDs = try await mediaAliasLedger.resolveOrCreateBatch(
                profileID: profileID,
                requests: resolutionRequests
            )
        } catch {
            PlozzLog.app.error("Watchlist alias batch resolution failed")
            return
        }
        guard resolvedAliasIDs.count == resolvableEntries.count else {
            PlozzLog.app.error("Watchlist alias batch resolution was incomplete")
            return
        }
        var resolvedByDestination:
            [WatchlistDestinationID: [(MediaAliasID, WatchlistDestinationEntry)]] = [:]
        for (resolved, aliasID) in zip(resolvableEntries, resolvedAliasIDs) {
            resolvedByDestination[resolved.0, default: []]
                .append((aliasID, resolved.1))
        }
        var loadingView = universalWatchlistNativeView
        for read in report.successes {
            let entries = resolvedByDestination[
                read.destinationID,
                default: []
            ].enumerated().compactMap { offset, resolved in
                NativeWatchlistEntry(
                    aliasID: resolved.0,
                    kind: resolved.1.kind,
                    presentation: resolved.1.presentation,
                    presentationAccountID: resolved.1.presentationAccountID,
                    index: offset,
                    attribution: resolved.1.attribution,
                    addedAt: resolved.1.addedAt
                )
            }
            loadingView.applySuccess(
                destinationID: read.destinationID,
                entries: entries
            )
        }
        let loadingUnion = WatchlistUnion(
            snapshot: universalWatchlist.activeSnapshot,
            nativeView: loadingView,
            aliasSnapshot: mediaAliasLedger.activeSnapshot,
            enabledDestinationIDs: universalWatchlistDestinationIDs
        )
        UniversalWatchlistLoadingProgress.shared.update(
            profileID: profileID,
            targetCount: loadingUnion.orderedEntries.count
        )

        let targetedKeys = await reconciler.targetedKeys(profileID: profileID)
        guard refreshIsCurrent() else { return }
        var candidatesByDestination:
            [WatchlistDestinationID: [WatchlistNativeReconciliationCandidate]] = [:]
        var targetsByAlias: [MediaAliasID: WatchlistMutationTarget] = [:]
        let presentByDestination = resolvedByDestination.mapValues {
            Set($0.map(\.0))
        }
        for intent in observedIntentsByAlias.values {
            guard let record = mediaAliasLedger.activeSnapshot.record(
                for: intent.aliasID
            ), let target = WatchlistMutationTarget(
                aliasID: intent.aliasID,
                aliasRecord: record
            ) else { continue }
            // Only what the person actually asked for may be WRITTEN OUT to a
            // server. Anything else is evidence that some server's list held
            // this title, not a statement that the viewer wants it — and
            // reasserting it pushed one server's list (often the account
            // OWNER's) into every other server the profile is bound to, where
            // removing it in Plozz afterwards no longer took it back out.
            if intent.origin == .local { targetsByAlias[intent.aliasID] = target }
            var destinationIDs = await reconciler.eligibleDestinationIDs(
                for: target
            )
            destinationIDs.formUnion(
                intent.metadata.sourceDestinationIDs.compactMap(
                    WatchlistDestinationID.init(rawValue:)
                )
            )
            destinationIDs.formUnion(targetedKeys.lazy.filter {
                $0.aliasID == intent.aliasID
            }.map(\.destinationID))
            for destinationID in destinationIDs
            where successfulDestinationIDs.contains(destinationID) {
                candidatesByDestination[destinationID, default: []].append(
                    WatchlistNativeReconciliationCandidate(
                        aliasID: intent.aliasID,
                        isPresent:
                            presentByDestination[destinationID, default: []]
                                .contains(intent.aliasID),
                        localDesiredState: intent.desiredState,
                        target: target
                    )
                )
            }
        }

        guard refreshIsCurrent() else {
            PlozzLog.app.info("Watchlist refresh dropped — scope changed during identity resolution")
            return
        }
        var view = universalWatchlistNativeView
        var supersededCount = 0
        var confirmedRemovalSourcesByAlias:
            [MediaAliasID: Set<WatchlistDestinationID>] = [:]
        var reassertions:
            [(WatchlistDestinationID, [WatchlistMutationTarget])] = []
        for read in report.successes {
            guard let currentScope =
                    await reconciler.currentReconciliationScope(
                for: read.destinationID
            ) else { continue }
            guard let currentCacheScope =
                    await reconciler.currentCacheIdentityScope(
                for: read.destinationID
            ) else { continue }
            guard currentScope == read.reconciliationScope else {
                view.discardCachedEntries(
                    for: read.destinationID,
                    unlessIdentityScopeMatches: currentCacheScope
                )
                continue
            }
            let observations = (try? await reconciler.observeNativeBatch(
                profileID: profileID,
                destinationID: read.destinationID,
                candidates: candidatesByDestination[read.destinationID] ?? [],
                reconciliationScope: read.reconciliationScope,
                nativeReadStartedAt: read.startedAt
            )) ?? [:]
            // Ask the server which of these it actually holds. It is the same
            // server that just handed us the list, so the answer arrives with
            // the watchlist rather than waiting on a full client-side catalogue
            // scan to complete and publish — which is what used to decide this,
            // and what made a film sitting in the library read as one to go and
            // request until the scan landed.
            //
            // Bounded and cached: only entries whose owned copy isn't already
            // known are asked, and the answer is persisted with the view, so a
            // steady watchlist costs nothing on later refreshes.
            let known = Dictionary(
                view.bucket(for: read.destinationID)?
                    .entries.compactMap { entry in
                        entry.ownedCopy.map { (entry.aliasID, $0) }
                    } ?? [],
                uniquingKeysWith: { first, _ in first }
            )
            let resolver = await reconciler.libraryResolver(for: read.destinationID)
            let destinationEntries = resolvedByDestination[
                read.destinationID,
                default: []
            ]
            let ownedCopies = await NativeWatchlistOwnershipResolution.resolve(
                destinationEntries,
                known: known,
                using: resolver
            )
            var entries: [NativeWatchlistEntry] = []
            for (offset, resolved) in destinationEntries.enumerated() {
                let (aliasID, entry) = resolved
                let owned = ownedCopies[offset]
                guard let value = NativeWatchlistEntry(
                    aliasID: aliasID,
                    kind: entry.kind,
                    presentation: entry.presentation,
                    presentationAccountID: entry.presentationAccountID,
                    index: offset,
                    ownedSource: owned?.source,
                    // Once the server has proved its own copy, its presentation
                    // belongs with that answer. Persisting only the source ref let
                    // the badge flip now but left Discover artwork on screen
                    // until a later Home rebuild happened to find the full local
                    // MediaItem.
                    ownedPresentation: owned?.presentation,
                    attribution: entry.attribution,
                    addedAt: entry.addedAt
                ) else { continue }
                entries.append(value)
            }
            guard refreshIsCurrent() else { return }
            guard let currentScope =
                    await reconciler.currentReconciliationScope(
                for: read.destinationID
            ) else { continue }
            guard let currentCacheScope =
                    await reconciler.currentCacheIdentityScope(
                for: read.destinationID
            ) else { continue }
            guard currentScope == read.reconciliationScope else {
                view.discardCachedEntries(
                    for: read.destinationID,
                    unlessIdentityScopeMatches: currentCacheScope
                )
                continue
            }
            // A successful read REPLACES what this destination held, empty
            // included: the viewer clearing a server's watchlist is an answer,
            // not a blip. Home learned the same lesson the expensive way.
            view.applySuccess(
                destinationID: read.destinationID,
                entries: entries,
                identityScope: currentCacheScope
            )
            FanoutDiagnostics.emit(
                "watchlist.owned dest=\(read.destinationID.rawValue) entries=\(entries.count) resolved=\(entries.filter { $0.ownedSource != nil }.count) hadResolver=\(resolver != nil)"
            )
            for (aliasID, observation) in observations
            where observation == .nativeAddition {
                guard let observedIntent = observedIntentsByAlias[aliasID],
                      observedIntent.desiredState == .absent,
                      let currentIntent = universalWatchlist.activeSnapshot
                        .intentsByAliasID[aliasID],
                      currentIntent.changedAt == observedIntent.changedAt,
                      let target = targetsByAlias[aliasID] else { continue }
                let supersededIntent: WatchlistIntent?
                if currentIntent.metadata.suppressesNativePresence {
                    guard (try? universalWatchlist.markRemovalSuperseded(
                        profileID: profileID,
                        aliasID: aliasID,
                        expectedChangedAt: observedIntent.changedAt
                    )) == true else { continue }
                    supersededIntent = universalWatchlist.activeSnapshot
                        .intentsByAliasID[aliasID]
                    supersededCount += 1
                } else {
                    // A prior attempt persisted the superseded tombstone but
                    // failed before fan-out/acknowledgement. The observation
                    // remains armed so this pass can retry the durable work.
                    supersededIntent = currentIntent
                }
                do {
                    try await reconciler
                        .replacePendingRemovalsWithPresentFanOut(
                        profileID: profileID,
                        target: target,
                        excluding: [read.destinationID]
                    )
                    do {
                        try await reconciler.acknowledgeNativeAddition(
                            profileID: profileID,
                            target: target,
                            destinationID: read.destinationID,
                            observedReconciliationScope:
                                read.reconciliationScope
                        )
                    } catch {
                        PlozzLog.app.error(
                            "Watchlist native re-add acknowledgement failed"
                        )
                    }
                    scheduleCloudPublish()
                } catch {
                    let latest = universalWatchlist.activeSnapshot
                        .intentsByAliasID[aliasID]
                    if latest?.changedAt == supersededIntent?.changedAt,
                       latest?.metadata.suppressesNativePresence == false {
                        try? universalWatchlist.remove(
                            profileID: profileID,
                            aliasID: aliasID,
                            kind: observedIntent.kind,
                            presentation: observedIntent.presentation
                        )
                    }
                    PlozzLog.app.error(
                        "Watchlist native re-add failed to enqueue"
                    )
                }
            }
            for (aliasID, observation) in observations
            where observation == .confirmedNativeRemoval {
                confirmedRemovalSourcesByAlias[
                    aliasID,
                    default: []
                ].insert(read.destinationID)
            }
            let reassertTargets = observations.compactMap {
                aliasID, observation in
                observation == .reassertPresent
                    ? targetsByAlias[aliasID]
                    : nil
            }
            reassertions.append((read.destinationID, reassertTargets))
            guard refreshIsCurrent() else { return }
        }
        var confirmedRemovalCount = 0
        for (aliasID, sourceDestinationIDs) in confirmedRemovalSourcesByAlias {
            guard let observedIntent = observedIntentsByAlias[aliasID],
                  let currentIntent =
                    universalWatchlist.activeSnapshot.intentsByAliasID[aliasID],
                  currentIntent.desiredState == .present
                    || !currentIntent.metadata.suppressesNativePresence,
                  currentIntent.origin == .local,
                  currentIntent.changedAt == observedIntent.changedAt,
                  let target = targetsByAlias[aliasID] else { continue }
            do {
                try universalWatchlist.remove(
                    profileID: profileID,
                    aliasID: aliasID,
                    kind: currentIntent.kind,
                    presentation: currentIntent.presentation
                )
                confirmedRemovalCount += 1
                // Persisted intent must reach peers even if a newer refresh
                // supersedes this one during the fan-out actor hops below.
                scheduleCloudPublish()
            } catch {
                PlozzLog.app.error(
                    "Watchlist confirmed native removal failed to persist"
                )
                continue
            }
            do {
                // One reconciler call produces one durable batch. A local re-add
                // that arrives while this actor hop is pending is therefore
                // ordered after the whole removal fan-out, never between peers.
                try await reconciler.enqueueFanOut(
                    profileID: profileID,
                    desiredState: .absent,
                    target: target,
                    excluding: sourceDestinationIDs
                )
            } catch {
                PlozzLog.app.error(
                    "Watchlist confirmed native removal failed to enqueue"
                )
            }
            guard refreshIsCurrent() else { return }
        }
        for (destinationID, targets) in reassertions {
            let filtered = targets.filter {
                confirmedRemovalSourcesByAlias[$0.aliasID] == nil
            }
            try? await reconciler.enqueue(
                profileID: profileID,
                desiredState: .present,
                targets: filtered,
                destinationID: destinationID
            )
            guard refreshIsCurrent() else { return }
        }
        // A transient destination failure keeps the last-known answer. An
        // authentication failure does not: it means this profile is disconnected
        // or its identity changed, so retaining that bucket could show the prior
        // account's list indefinitely.
        for failure in report.failures {
            guard let currentScope =
                    await reconciler.currentReconciliationScope(
                for: failure.destinationID
            ) else { continue }
            guard let currentCacheScope =
                    await reconciler.currentCacheIdentityScope(
                for: failure.destinationID
            ) else { continue }
            guard currentScope == failure.reconciliationScope else {
                view.discardCachedEntries(
                    for: failure.destinationID,
                    unlessIdentityScopeMatches: currentCacheScope
                )
                continue
            }
            if failure.classification == .authentication {
                view.applySuccess(
                    destinationID: failure.destinationID,
                    entries: [],
                    identityScope: currentCacheScope
                )
            } else {
                view.applyFailure(
                    destinationID: failure.destinationID,
                    identityScope: currentCacheScope
                )
            }
        }
        // And one that is no longer enabled contributes nothing at all. This is
        // the whole point: turning a server off retracts its titles, with
        // nothing left behind in the ledger to undo.
        guard refreshIsCurrent() else {
            PlozzLog.app.info("Watchlist refresh dropped — scope changed before persistence")
            return
        }
        view.retainOnly(destinationIDs: universalWatchlistDestinationIDs)
        persistUniversalWatchlistNativeView(view)

        announceUniversalWatchlistDidChange()
        _ = await reconciler.drain(profileID: profileID)
        guard refreshIsCurrent() else { return }
        await universalWatchlistRetryScheduler?.reschedule()
        guard refreshIsCurrent() else { return }
        // The aliases a native read just created have no provider bindings yet,
        // and nothing else triggers the identity pass now that native entries
        // aren't intents. Without this a title sits in the row unable to find
        // its own library copy, and the page it opens can't tell it is on the
        // watchlist at all.
        await reconcileUniversalWatchlistIdentity(
            profileID: profileID,
            skippingMutationAliasIDs: Set(
                confirmedRemovalSourcesByAlias.keys
            )
        )

        let union = universalWatchlistUnion
        // Off the startup path entirely: detached so nothing awaits it, and it
        // only fetches when the cached copy is actually stale. The next launch
        // reads the fresher mapping from disk instantly.
        Task.detached(priority: .utility) { [box = universalWatchlistAnimeBridge] in
            await box.refreshIfNeeded()
        }
        let refreshLine = "watchlist.refresh destinations=\(view.bucketsByDestinationID.count) accounts=\(nativeWatchlistAccounts.count) enabled=\(universalWatchlistDestinationIDs.count) reads=\(report.successes.count) entries=\(report.successes.reduce(0) { $0 + $1.entries.count }) failures=\(report.failures.map { "\($0.destinationID.rawValue):\($0.classification)" }) superseded=\(supersededCount) externalRemovals=\(confirmedRemovalCount) bridge=\(animeBridge.count) ms=\(Int(Date().timeIntervalSince(started) * 1000))"
        PlozzLog.app.info("Watchlist \(refreshLine)")
        FanoutDiagnostics.emit(refreshLine)
        // Counts only — no titles, ids or server names. `nativeOnly` is the half
        // that used to be durable intent; if the row shows titles that a card
        // then claims are not on the watchlist, this is the number to look at.
        // How many union titles the ledger can actually IDENTIFY. A record with
        // no strong external id can only ever match on title+year, which is why
        // a film sitting in the library still renders as "not in your library".
        //
        // Behind the gate: this walks every entry, and `emit` would discard the
        // result anyway when diagnostics are off — which is the default in a
        // shipping build. Counting first and checking after would pay the cost
        // for nobody.
        guard FanoutDiagnostics.isEnabled else { return }
        // Nothing below this point does anything but describe what just
        // happened, so returning here skips only the description.
        let ledger = mediaAliasLedger.activeSnapshot
        var weakOnly = 0
        var noRecord = 0
        var matchable = 0
        for entry in union.orderedEntries {
            guard let record = ledger.record(for: entry.aliasID) else {
                noRecord += 1
                continue
            }
            if record.strongEvidence.isEmpty { weakOnly += 1 } else { matchable += 1 }
        }
        let unionLine = "watchlist.union total=\(union.orderedEntries.count) explicit=\(union.orderedEntries.filter(\.isExplicit).count) nativeOnly=\(union.orderedEntries.filter { !$0.isExplicit }.count) strongID=\(matchable) weakOnly=\(weakOnly) noRecord=\(noRecord) stale=\(union.hasStaleDestinations)"
        PlozzLog.app.info("Watchlist \(unionLine)")
        // Mirrored through the fan-out diagnostics seam so `devicectl … --console`
        // can stream it: `os_log` alone doesn't reach stdout, which is the only
        // channel a remote driver can read on this toolchain.
        FanoutDiagnostics.emit(unionLine)
    }

    /// Keeps the in-memory view and its on-disk copy in step.
    ///
    /// A write failure is logged and otherwise ignored on purpose: this is a
    /// cache of what servers said, so the worst it costs is one refresh, and
    /// refusing to update what is on screen because a file would not write
    /// would be a strictly worse outcome.
    func persistUniversalWatchlistNativeView(_ view: NativeWatchlistView) {
        universalWatchlistNativeView = view
        UniversalWatchlistLoadingProgress.shared.update(
            profileID: profiles.activeProfileID,
            targetCount: nil
        )
        do {
            try universalWatchlistNativeViewStore?.save(view)
        } catch {
            PlozzLog.app.error("Watchlist native view save failed")
        }
    }

    /// Restores the last-known native lists so the watchlist paints immediately
    /// on launch, instead of showing only explicit adds until the first network
    /// read lands — and so it survives a launch with no connection at all.
    ///
    /// Buckets belonging to destinations this profile no longer reads are
    /// dropped on the way in. Otherwise a server switched off while the app was
    /// closed would come back on the next launch, which is the exact bug the
    /// read-time view exists to fix.
    func loadUniversalWatchlistNativeView(
        profileID: String,
        scope: String,
        destinationIdentityScopes: [String: String] = [:],
        legacyValidatedDestinationIDs: Set<String> = []
    ) {
        let previous = universalWatchlistNativeView
        let wasLoaded = universalWatchlistNativeViewLoaded
        let store: (any NativeWatchlistViewStoring)?
        if let directory = universalWatchlistStorageDirectory {
            store = try? AtomicNativeWatchlistViewStore(
                directoryURL: directory.appendingPathComponent(
                    "NativeView",
                    isDirectory: true
                ),
                profileID: profileID
            )
        } else {
            store = InMemoryNativeWatchlistViewStore()
        }
        universalWatchlistNativeViewStore = store
        // Scoped BEFORE anything reads it: entries read as a different Plex
        // identity are somebody else's and must not be shown here even once.
        var view = ((try? store?.load()) ?? .empty).scoped(
            to: scope,
            destinationIdentityScopes: destinationIdentityScopes,
            legacyValidatedDestinationIDs: legacyValidatedDestinationIDs
        )
        view.retainOnly(destinationIDs: universalWatchlistDestinationIDs)
        universalWatchlistNativeView = view
        universalWatchlistNativeViewLoaded = true
        if FanoutDiagnostics.isEnabled {
            let entries = view.bucketsByDestinationID.values
                .reduce(0) { $0 + $1.entries.count }
            let owned = view.bucketsByDestinationID.values
                .reduce(0) { count, bucket in
                    count + bucket.entries.lazy
                        .filter { $0.ownedSource != nil }.count
                }
            FanoutDiagnostics.emit(
                "watchlist.cache loaded=\(entries) owned=\(owned) "
                + "destinations=\(view.bucketsByDestinationID.count) "
                + "changed=\(view != previous)"
            )
        }

        // Tell Home about the authoritative cached answer immediately, including
        // an empty one that must clear a stale last-known row.
        //
        // `HomeViewModel` can paint its own content snapshot before this
        // preparation task reaches the native-view store. Its initializer then
        // asks the still-empty watchlist runtime to re-resolve that snapshot and
        // turns every title into "unknown" — a "+" on every card. The cache loads
        // milliseconds later with the `ownedSource` answers from last session,
        // but until now nobody announced that fact. Home only heard the later
        // destination refresh, 30–45 seconds away.
        //
        // Distinct from the ordinary watchlist notification because Home debounces
        // that one to keep a user press responsive. This is startup state already
        // in memory; it should be folded immediately.
        if !wasLoaded || view != previous {
            UniversalWatchlistMembershipCache.shared.invalidate()
            // The Home model can be constructed before its view has installed
            // the notification observer. Yield one main-actor turn: if Home was
            // already mounted this changes nothing; if it was still being built,
            // the subscription exists by the time this fires. Guard the profile
            // and value so a switch during the yield cannot publish somebody
            // else's cache.
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self,
                      self.profiles.activeProfileID == profileID,
                      self.universalWatchlistNativeView == view else { return }
                NotificationCenter.default.post(
                    name: .universalWatchlistCacheDidLoad,
                    object: nil
                )
            }
        }
    }

    func universalWatchlistIdentityDidUpdate() {
        guard runtimeFeatureFlags.isEnabled(.universalWatchlist) else { return }
        let profileID = profiles.activeProfileID
        universalWatchlistIdentityUpdateTask?.cancel()
        universalWatchlistIdentityUpdateTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  self.profiles.activeProfileID == profileID else { return }
            await self.reconcileUniversalWatchlistIdentity(profileID: profileID)
        }
    }

    func reconcileUniversalWatchlistIdentity(
        profileID: String,
        skippingMutationAliasIDs: Set<MediaAliasID> = []
    ) async {
        guard let reconciler = universalWatchlistReconciler,
              profiles.activeProfileID == profileID else { return }
        do {
            let restored = try await mediaAliasLedger.restoreMissingLegacyAliases(
                profileID: profileID,
                intents: Array(universalWatchlist.activeSnapshot.intentsByAliasID.values)
            )
            guard profiles.activeProfileID == profileID else { return }
            if restored > 0 {
                try universalWatchlist.reconcileAliases(
                    profileID: profileID, aliasSnapshot: mediaAliasLedger.activeSnapshot
                )
                HandoffDiagnostics.emit("watchlist legacy identities restored count=\(restored)")
                scheduleCloudPublish()
            }
        } catch {
            PlozzLog.app.error("Unable to restore missing legacy watchlist identities")
        }
        guard profiles.activeProfileID == profileID else { return }
        let intents = Array(
            universalWatchlist.activeSnapshot.intentsByAliasID.values
        )
        // Enrichment runs over EVERYTHING the viewer can see, not just what
        // they explicitly asked for. A title that is on the watchlist only
        // because a server lists it still has to be recognisable when it turns
        // up somewhere else — that is what binds the alias to a provider item,
        // and it is how the card in the row and the page it opens agree about
        // whether the title is on the watchlist.
        //
        // Walking intents alone was correct while native entries WERE intents.
        // Once they became a read-time view, native-only titles silently stopped
        // being enriched and the detail page could no longer resolve them: the
        // row showed the film, the page it opened offered to add it.
        var aliasIDs = Set(intents.map(\.aliasID))
        aliasIDs.formUnion(universalWatchlistUnion.orderedEntries.map(\.aliasID))
        let observedAt = Date()
        var enrichments: [MediaAliasEnrichment] = []
        for aliasID in aliasIDs.sorted() {
            guard let record = mediaAliasLedger.activeSnapshot.record(
                for: aliasID
            ) else { continue }
            let identities = record.strongEvidence.compactMap { evidence in
                MediaItemIdentity.strongExternalNamespaces.first {
                    $0.namespace == evidence.namespace
                }.map {
                    MediaIdentity.external(
                        source: $0.canonical,
                        value: evidence.value
                    )
                }
            }
            let sources = identityIndex.identitySnapshot.sources(
                forIdentities: identities,
                kind: record.kind,
                anchorTitle: record.presentation?.title,
                anchorYear: record.presentation?.year
            )
            let bindings = Set(sources.compactMap {
                source -> MediaAliasProviderBindingKey? in
                guard let kind = source.providerKind, kind.usesMediaBrowserAPI || kind == .silo else {
                    return nil
                }
                return MediaAliasProviderBindingKey(
                    providerKind: source.providerKind!,
                    accountDescriptorID: source.accountID,
                    providerItemID: source.itemID
                )
            }).subtracting(record.locallyValidatedBindings)
            guard !bindings.isEmpty,
                  let evidence = MediaAliasEvidence(
                    kind: record.kind,
                    strong: record.strongEvidence,
                    weak: record.weakEvidence.first,
                    presentation: record.presentation,
                    bindingHints: bindings.map {
                        MediaAliasProviderBindingHint(
                            binding: $0,
                            sourceValidation: .observedBySource,
                            observedAt: observedAt
                        )
                    },
                    locallyValidatedBindings: bindings
                  ) else { continue }
            enrichments.append(MediaAliasEnrichment(
                aliasID: aliasID,
                evidence: evidence
            ))
        }
        _ = try? await mediaAliasLedger.enrichBatch(
            profileID: profileID,
            enrichments: enrichments
        )

        var changes: [WatchlistIdentityEvidenceChange] = []
        for intent in intents
        where !skippingMutationAliasIDs.contains(intent.aliasID)
            && (intent.desiredState != .absent
                || intent.metadata.suppressesNativePresence) {
            guard let record = mediaAliasLedger.activeSnapshot.record(
                for: intent.aliasID
            ), let target = WatchlistMutationTarget(
                aliasID: intent.aliasID,
                aliasRecord: record
            ) else { continue }
            changes.append(.init(
                desiredState: intent.desiredState,
                target: target
            ))
        }
        // Keep the confirmations for everything on the watchlist, native
        // entries included. Keying this on intents alone dropped what the
        // reconciler knew about every native-only title, and a forgotten
        // confirmation means the next pass re-sends the whole watchlist.
        await reconciler.forgetConfirmations(
            profileID: profileID,
            keepingAliasIDs: aliasIDs
        )
        try? await reconciler.identityEvidenceChanged(
            profileID: profileID,
            changes: changes
        )
        _ = await reconciler.drain(profileID: profileID)
        await universalWatchlistRetryScheduler?.reschedule()
        // `considered` must cover the native half too. When it equals the intent
        // count while the union is bigger, native-only titles are going
        // unenriched — which is what makes a card and the page it opens disagree.
        // Tell the screens to re-resolve.
        //
        // The identity index warms in the background, well after the watchlist
        // first paints — and until it does, the only copy of a watchlisted title
        // on hand is the Plex Discover one, which says "not in your library" by
        // construction. Enriching the aliases here is what finally makes the
        // owned copy findable, but nothing was announcing it, so Home kept the
        // items it had resolved at t=0 and every title stayed "request it" until
        // something else happened to rebuild the row.
        announceUniversalWatchlistDidChange()
        let indexSnapshot = identityIndex.identitySnapshot
        let reconcileLine = "watchlist.identity considered=\(aliasIDs.count) intents=\(intents.count) enriched=\(enrichments.count) fanOut=\(changes.count) indexedIdentities=\(indexSnapshot.identityCount) indexedAccounts=\(indexSnapshot.indexedAccountIDs.count)"
        PlozzLog.app.info("Watchlist \(reconcileLine)")
        FanoutDiagnostics.emit(reconcileLine)
    }

    func removeUniversalWatchlist(forProfileID profileID: String) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            try? self.universalWatchlist.removeProfile(profileID)
            if let fileURL = universalWatchlistStorageDirectory?
                .appendingPathComponent("Mutations", isDirectory: true)
                .appendingPathComponent("\(profileID).json"),
               let store = try? DurableWatchlistMutationStore(
                store: AtomicWatchlistMutationStateStore(fileURL: fileURL)
               ) {
                try? await store.removeProfile(profileID)
            } else {
                try? await self.universalWatchlistMutationStore?.removeProfile(
                    profileID
                )
            }
            // The profile's cached view of what its servers held goes with it.
            // It is not intent, so nothing is lost — but leaving one profile's
            // reading of a server on disk under a deleted id is not something to
            // do on purpose.
            if let directory = universalWatchlistStorageDirectory,
               let store = try? AtomicNativeWatchlistViewStore(
                directoryURL: directory.appendingPathComponent(
                    "NativeView",
                    isDirectory: true
                ),
                profileID: profileID
               ) {
                try? store.destructiveRemove()
            }
            // Compared by prefix because the reconciler is keyed by profile PLUS
            // the Plex identity and the account set, so the stored value is never
            // equal to a bare profile id.
            if self.universalWatchlistProfileID?.hasPrefix("\(profileID)#") == true {
                self.universalWatchlistIdentityUpdateTask?.cancel()
                self.universalWatchlistIdentityUpdateTask = nil
                await self.universalWatchlistRetryScheduler?.cancel()
                self.universalWatchlistRetryScheduler = nil
                self.universalWatchlistProfileID = nil
                self.universalWatchlistReconciler = nil
                self.universalWatchlistMutationStore = nil
                self.universalWatchlistNativeViewStore = nil
                self.universalWatchlistNativeViewLoaded = false
                self.universalWatchlistNativeView = .empty
                self.universalWatchlistDestinationIDs = []
            }
        }
    }

    func makeUniversalWatchlistReconciler(
        profileID: String
    ) async throws {
        // The LIVE reconciler is keyed by profile AND Plex identity generation.
        // The destinations capture the token of whoever the profile plays as,
        // and switching "watching as" changes that token without changing the
        // profile — so a profile-only key kept the previous identity's
        // destination alive and went on reading the previous person's watchlist.
        // `plexIdentityGeneration` bumps on every override change, which is
        // exactly the event that invalidates those live objects.
        //
        // The accounts are in the key too, because switching a server off for a
        // profile changes neither the profile nor the Plex identity. Without
        // them the registry kept the switched-off destination, went on reading
        // it, and went on showing its titles — which is precisely what the
        // read-time view exists to stop.
        let accountsKey = nativeWatchlistAccounts
            .map(\.account.id).sorted().joined(separator: ",")
        let reconcilerKey = UniversalWatchlistScope.live(
            profileID: profileID,
            identityGeneration: plexWatchlistIdentityGeneration,
            accountsKey: accountsKey
        )
        guard universalWatchlistProfileID != reconcilerKey else { return }
        // From here until `loadUniversalWatchlistNativeView` completes, any
        // durable resolution would be against an empty or previous-scope view.
        universalWatchlistNativeViewLoaded = false
        universalWatchlistIdentityUpdateTask?.cancel()
        universalWatchlistIdentityUpdateTask = nil
        await universalWatchlistRetryScheduler?.cancel()
        universalWatchlistRetryScheduler = nil
        var destinations: [any WatchlistDestination] = []
        var providerChanges: [WatchlistDestinationID: WatchlistProviderChange] = [:]
        let profile = profiles.activeProfile
        // The PERSISTED native view must use a stable identity, never the
        // generation above.
        //
        // A generation is a process-local counter: it starts at zero every
        // launch and bumps while the saved Home-user credential is restored.
        // Persisting it into `NativeWatchlistView.identityScope` meant a warm
        // launch almost always compared yesterday's `#1` with today's `#0` (or
        // vice versa), rejected the whole cached view, and forgot every
        // `ownedSource` it had already proved. The row painted every title with
        // a "+" until a fresh network read + library resolution finished 30–45
        // seconds later — on every launch, for a watchlist the viewer had opened
        // a hundred times.
        //
        // `plexPlaybackIdentityKey` is the existing canonical answer: account id
        // + bound Home-user id (or "owner"), stable across token refreshes and
        // different when the actual viewer changes. Accounts stay in the scope
        // too, so switching a server off still invalidates what it contributed.
        let plexIdentityKey = profile.plexPlaybackIdentityKey(
            for: nativeWatchlistAccounts.map(\.account)
        )
        let cacheScopeKey = UniversalWatchlistScope.persistent(
            profileID: profileID,
            accountsKey: accountsKey,
            plexIdentityKey: plexIdentityKey
        )
        for resolved in nativeWatchlistAccounts {
            let previousCount = destinations.count
            if let provider = resolved.provider as? PlexProvider,
               let destination = PlexWatchlistDestination(provider: provider) {
                // Talk to Discover as the person this profile plays as: their
                // account-level plex.tv token, not the per-server one browsing
                // uses (Discover rejects a server token with 401/403).
                //
                // Resolved per call rather than captured — the Home-user switch
                // is a network round trip, so a token captured here is often
                // still nil — and when the profile IS bound to a Home user the
                // destination refuses to act until it arrives, instead of falling
                // back to the account owner's list.
                let accountID = resolved.account.id
                let homeUserID = profile.homeUserBinding(
                    forPlexAccount: accountID
                )?.homeUserID
                let playsAsHomeUser = homeUserID != nil
                let destinationScope =
                    "\(accountID)#\(homeUserID ?? "owner")"
                destinations.append(
                    PlexWatchlistDestination(
                        provider: provider,
                        requiresHomeUserToken: playsAsHomeUser,
                        reconciliationScope: destinationScope,
                        discoverToken: { [box = plexDiscoverTokens] in
                            box.token(for: accountID)
                        }
                    ) ?? destination
                )
            } else if let provider = resolved.provider as? JellyfinProvider,
                      let destination = MediaBrowserWatchlistDestination(
                        provider: provider
                      ) {
                destinations.append(destination)
            } else if let provider = resolved.provider as? SiloProvider,
                      let destination = SiloWatchlistDestination(provider: provider) {
                destinations.append(destination)
            }
            if destinations.count > previousCount, let destination = destinations.last {
                providerChanges[destination.id] = watchlistProviderChange(for: resolved.account.id)
            }
        }
        let legacyValidatedDestinationIDs = Set(destinations.map(\.id.rawValue))
        destinations.append(contentsOf: trackerWatchlistDestinations)
        // Which destinations may contribute to what the viewer sees. Taken from
        // the destinations actually built, so it can never drift from the set
        // that gets read — and narrowing it is exactly what makes switching a
        // server off retract its titles.
        universalWatchlistDestinationIDs = Set(destinations.map(\.id))
        let fileURL = universalWatchlistStorageDirectory?
            .appendingPathComponent("Mutations", isDirectory: true)
            .appendingPathComponent("\(profileID).json")
        let stateStore: any WatchlistMutationStateStoring = fileURL.map {
            AtomicWatchlistMutationStateStore(fileURL: $0)
        } ?? InMemoryWatchlistMutationStateStore()
        let mutationStore = try DurableWatchlistMutationStore(store: stateStore)
        universalWatchlistMutationStore = mutationStore
        loadUniversalWatchlistNativeView(
            profileID: profileID,
            scope: cacheScopeKey,
            destinationIdentityScopes: Dictionary(
                uniqueKeysWithValues: destinations.map {
                    ($0.id.rawValue, $0.cacheIdentityScope)
                }
            ),
            legacyValidatedDestinationIDs: legacyValidatedDestinationIDs
        )
        let completedProviderChanges = providerChanges
        universalWatchlistReconciler = WatchlistReconciler(
            registry: WatchlistDestinationRegistry(destinations),
            mutationStore: mutationStore,
            isAuthorized: { [weak self] in
                await MainActor.run { [weak self] in
                    guard let self, self.profiles.activeProfileID == profileID,
                          self.universalWatchlistProfileID == reconcilerKey,
                          self.trackersAreScopedToActiveProfile, self.mayReadUniversalWatchlist() else { return false }
                    return self.nativeWatchlistAccounts.map(\.account.id).sorted().joined(separator: ",") == accountsKey
                }
            },
            onWriteSucceeded: { [weak self] completedProfileID, destinationID in
                await MainActor.run { [weak self] in
                    guard let self, self.profiles.activeProfileID == completedProfileID,
                          self.universalWatchlistProfileID == reconcilerKey,
                          let change = completedProviderChanges[destinationID] else { return }
                    change.post()
                }
            }
        )
        let reconciler = universalWatchlistReconciler!
        let scheduler = WatchlistRetryScheduler(
            profileID: profileID,
            nextAttempt: { profileID in
                await reconciler.earliestNextAttempt(profileID: profileID)
            },
            drain: { profileID, now in
                await reconciler.drainForRetryScheduler(
                    profileID: profileID,
                    now: now
                )
            }
        )
        universalWatchlistRetryScheduler = scheduler
        universalWatchlistProfileID = reconcilerKey
        await scheduler.reschedule()
    }

    func resumeUniversalWatchlistAuthentication() async {
        universalWatchlistShouldResumeAuthentication = true
        guard isUniversalWatchlistReconciliationReady,
              mayReadUniversalWatchlist(),
              let reconciler = universalWatchlistReconciler else { return }
        let profileID = profiles.activeProfileID
        do {
            _ = try await reconciler.resumeAuthentication()
        } catch {
            PlozzLog.app.error("Watchlist authentication resume failed")
            return
        }
        guard profiles.activeProfileID == profileID,
              universalWatchlistReconciler === reconciler,
              isUniversalWatchlistReconciliationReady,
              mayReadUniversalWatchlist() else { return }
        universalWatchlistShouldResumeAuthentication = false
        _ = await reconciler.drain(profileID: profileID)
        guard profiles.activeProfileID == profileID,
              universalWatchlistReconciler === reconciler,
              isUniversalWatchlistReconciliationReady,
              mayReadUniversalWatchlist() else { return }
        await universalWatchlistRetryScheduler?.reschedule()
    }

    /// Some trackers opt into the registry per connection, rather than keeping
    /// a permanent destination that follows a mutable credential store.
    func trackerWatchlistRegistrationChanged() async {
        universalWatchlistShouldResumeAuthentication = true
        guard runtimeFeatureFlags.isEnabled(.universalWatchlist), trackersAreScopedToActiveProfile else { return }
        universalWatchlistProfileID = nil
        universalWatchlistNativeViewLoaded = false
        await prepareUniversalWatchlist()
        announceUniversalWatchlistDidChange()
    }

    func trackerWatchlistConnectionChanged(destination: any WatchlistDestination) async {
        await trackerWatchlistConnectionsChanged([destination])
    }

    func trackerWatchlistConnectionsChanged(_ destinations: [any WatchlistDestination]) async {
        universalWatchlistShouldResumeAuthentication = true
        guard isUniversalWatchlistReconciliationReady,
              let reconciler = universalWatchlistReconciler else {
            PlozzLog.app.info("Watchlist connection refresh deferred — scope not ready")
            return
        }
        let profileID = profiles.activeProfileID
        var view = universalWatchlistNativeView
        for destination in destinations {
            view.discardCachedEntries(
                for: destination.id, unlessIdentityScopeMatches: destination.cacheIdentityScope
            )
        }
        persistUniversalWatchlistNativeView(view)
        announceUniversalWatchlistDidChange()
        await resumeUniversalWatchlistAuthentication()
        guard profiles.activeProfileID == profileID,
              universalWatchlistReconciler === reconciler,
              isUniversalWatchlistReconciliationReady,
              mayReadUniversalWatchlist() else { return }
        await refreshNativeWatchlistView()
    }

    /// Tell every surface the watchlist moved, and drop the memoized membership
    /// set first.
    ///
    /// Both halves, always, in this order. Announcing without invalidating is what
    /// made a removal appear to do nothing: the shells rebuilt promptly, asked
    /// membership again, and were served the pre-removal set out of
    /// ``UniversalWatchlistMembershipCache`` because its O(1) revision key could
    /// not see the change. Anything that mutates the watchlist announces here
    /// rather than posting the notification itself.
    func announceUniversalWatchlistDidChange() {
        UniversalWatchlistMembershipCache.shared.invalidate()
        NotificationCenter.default.post(
            name: .universalWatchlistDidChange,
            object: nil
        )
    }

    func universalWatchlistEvidence(
        for item: MediaItem
    ) -> MediaAliasEvidence? {
        var refs = item.sources
        var seen = Set(refs.map(\.id))
        for ref in identityIndex.identitySnapshot.sourceRefs(for: item)
        where seen.insert(ref.id).inserted {
            refs.append(ref)
        }

        if let accountID = item.sourceAccountID,
           !refs.contains(where: {
               $0.accountID == accountID && $0.itemID == item.id
           }) {
            refs.append(MediaSourceRef(
                accountID: accountID,
                itemID: item.id,
                kind: item.kind,
                providerKind: accountsProviders.accounts.first {
                    $0.id == accountID
                }?.server.provider
            ))
        }
        let bindings = refs.compactMap { ref -> MediaAliasProviderBindingKey? in
            guard let kind = ref.providerKind, kind.usesMediaBrowserAPI || kind == .silo else { return nil }
            return MediaAliasProviderBindingKey(
                providerKind: ref.providerKind!,
                accountDescriptorID: ref.accountID,
                providerItemID: ref.itemID
            )
        }
        let hints = bindings.map {
            MediaAliasProviderBindingHint(
                binding: $0,
                sourceValidation: .observedBySource,
                observedAt: Date()
            )
        }
        return MediaAliasEvidence(
            item: item,
            // The SAME widening `TitleIdentityResolver` applies when it answers
            // `universalWatchlistMembership`. Without it the read and the write
            // resolved identity differently, and a target that carries no ids of
            // its own — the show a series page promotes its episode hero to, which
            // is a bare `id` + `title` stub — produced evidence with no strong id
            // and no year at all. `resolveOrCreate` then minted a FRESH alias and
            // the removal tombstone landed on a row nothing else referenced: the
            // toast said "Removed from Watchlist" while the filled bookmark, which
            // reads through the index, kept answering about the real alias. Movies
            // were unaffected only because a movie hero is already the movie.
            canonicalEvidence: identityIndex.identitySnapshot.canonicalEvidence(for: item),
            bindingHints: hints,
            locallyValidatedBindings: Set(bindings)
        )
    }

    /// The alias this item is watchlisted AS — the single resolution both the
    /// button's state and the write it performs go through.
    ///
    /// `TitleIdentityResolver` alone is not enough, and the gap is not academic.
    /// It builds evidence from the item's own payload widened by the identity
    /// index; the write widens further with provider bindings (see
    /// `universalWatchlistEvidence`). A subject with no ids of its own — the show
    /// an episode hero is promoted to, which is a bare id + title stub with no
    /// year, so it has no strong evidence and no *weak* evidence either — reaches
    /// the ledger only by its ``MediaAliasLocalSourceKey``. Resolving through one
    /// function means the read and the write cannot look for it under different
    /// keys.
    func universalWatchlistAliasID(for item: MediaItem) -> MediaAliasID? {
        if let preferred = item.watchlistAliasID,
           let resolved = mediaAliasLedger.activeSnapshot.resolvedAliasID(for: preferred) {
            return resolved
        }
        if let indexed = titleIdentityResolver.aliasID(for: item) {
            return indexed
        }
        guard let evidence = universalWatchlistEvidence(for: item) else { return nil }
        return MediaAliasResolver.lookup(
            evidence: evidence,
            in: mediaAliasLedger.activeSnapshot
        )
    }

    /// The alias a watchlist mutation must address: whichever one
    /// ``universalWatchlistMembership`` answered from, so the write can never
    /// target a different row than the button the viewer just pressed.
    func universalWatchlistPreferredAliasID(for item: MediaItem) -> MediaAliasID? {
        universalWatchlistAliasID(for: item)
    }


    func universalMutationTarget(
        aliasID: MediaAliasID,
        item: MediaItem
    ) -> WatchlistMutationTarget? {
        let itemTarget = WatchlistMutationTarget(aliasID: aliasID, item: item)
        let recordTarget = mediaAliasLedger.activeSnapshot.record(
            for: aliasID
        ).flatMap {
            WatchlistMutationTarget(aliasID: aliasID, aliasRecord: $0)
        }
        return WatchlistMutationTarget(
            aliasID: aliasID,
            kind: item.kind,
            externalIDs:
                (itemTarget?.externalIDs ?? [])
                + (recordTarget?.externalIDs ?? []),
            validatedBindings:
                (itemTarget?.validatedBindings ?? [])
                + (recordTarget?.validatedBindings ?? [])
        )
    }}
