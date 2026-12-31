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
    func plexAccountToken(for accountID: String) -> String?
}

private struct WatchlistArtworkRequest: Hashable {
    let url: URL
    let accountID: String?
    let playbackAccountID: String?
    let maxWidth: Int?
}

@MainActor
public enum NativeWatchlistAccounts {
    /// `homeAccounts` falls back to the primary account when no selected servers remain, which
    /// can import the owner’s watchlist into another profile.
    public static func resolve(
        profiles: ProfilesModel,
        accountsProviders: any WatchlistAccountsProviding
    ) -> [ResolvedAccount] {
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

/// Live destinations capture credentials and must follow token changes. Disk caches must survive
/// token refreshes but change with the Plex viewer or server set.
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

    var trackerWatchlistDestinations: [any WatchlistDestination] { get }
    var droppedShowDestinations: [any DroppedShowDestination] { get }

    var universalWatchlistStorageDirectory: URL? { get }

    var universalWatchlistReconciler: WatchlistReconciler? { get set }
    var universalWatchlistMutationStore: DurableWatchlistMutationStore? { get set }
    var universalWatchlistNativeView: NativeWatchlistView { get set }
    var universalWatchlistAnimeBridge: AnimeIDBridgeStore { get }
    var universalWatchlistNativeViewStore:
        (any NativeWatchlistViewStoring)? { get set }
    /// The previous scope’s store can still exist while the new scope loads, so its presence
    /// cannot establish readiness.
    var universalWatchlistNativeViewLoaded: Bool { get set }
    var universalWatchlistDestinationIDs:
        Set<WatchlistDestinationID> { get set }
    var universalWatchlistRefreshGeneration: UInt64 { get set }
    var nativeWatchlistRefreshInFlight: WatchlistReconciler? { get set }
    var universalWatchlistProfileID: String? { get set }
    var plexWatchlistIdentityGeneration: Int { get }
    var universalWatchlistRetryScheduler: WatchlistRetryScheduler? { get set }
    var universalWatchlistShouldResumeAuthentication: Bool { get set }
    var universalWatchlistIdentityUpdateTask: Task<Void, Never>? { get set }

    func scheduleCloudPublish()

    var plexDiscoverTokens: PlexDiscoverTokenBox { get }

    /// Account invalidation can start an import independently of profile switching, so verify
    /// tracker credentials on every prepare.
    func ensureTrackersScopedToActiveProfile() async

    var trackersAreScopedToActiveProfile: Bool { get }

    var activeProfileAwaitsUnlock: Bool { get }
}

public extension UniversalWatchlistHost {
    var droppedShowDestinations: [any DroppedShowDestination] { [] }

    var navigationWatchlistAvailability: (hasItems: Bool, hasTitles: Bool)? {
        let enabled = runtimeFeatureFlags.isEnabled(.universalWatchlist)
        guard !enabled || isUniversalWatchlistPresentationReady else { return nil }
        let union = universalWatchlistUnion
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
            await ensureTrackersScopedToActiveProfile()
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

    var titleIdentityResolver: TitleIdentityResolver {
        let index = identityIndex.identitySnapshot
        let aliases = mediaAliasLedger.activeSnapshot
        var hasher = Hasher()
        hasher.combine(ObjectIdentifier(universalWatchlist))
        hasher.combine(index.identityCount)
        hasher.combine(aliases.recordsByID.count)
        hasher.combine(aliases.activeRecordCount)
        return TitleIdentityResolver(
            index: index,
            aliases: aliases,
            revision: UInt64(bitPattern: Int64(hasher.finalize()))
        )
    }

    var universalWatchlistMembershipRevision: UInt64 {
        let index = identityIndex.identitySnapshot
        let aliases = mediaAliasLedger.activeSnapshot
        var hasher = Hasher()
        hasher.combine(index.identityCount)
        hasher.combine(aliases.recordsByID.count)
        hasher.combine(aliases.activeRecordCount)
        hasher.combine(universalWatchlist.activeSnapshot.activeAliasIDs.count)
        // Removing a native-only title adds a tombstone without changing the active intent
        // count, so that count alone leaves cached membership stale.
        hasher.combine(universalWatchlist.activeSnapshot.tombstoneCount)
        hasher.combine(universalWatchlistDestinationIDs.count)
        hasher.combine(universalWatchlistNativeView.bucketsByDestinationID.count)
        for bucket in universalWatchlistNativeView.bucketsByDestinationID.values {
            hasher.combine(bucket.entries.count)
        }
        hasher.combine(UniversalWatchlistMembershipCache.shared.generation)
        return UInt64(bitPattern: Int64(hasher.finalize()))
    }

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
        guard let aliasID = universalWatchlistAliasID(for: item) else { return false }
        let resolved = mediaAliasLedger.activeSnapshot.resolvedAliasID(for: aliasID)
            ?? aliasID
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
            indexedSources: indexedSources,
            capabilities: capabilities,
            localPresentationScope: universalWatchlistPresentationScope
        )) ?? []
        let nativeArtwork = Set(union.orderedEntries.compactMap { $0.ownedPresentation == nil ? nil : $0.aliasID })
        let providers = Dictionary(nativeWatchlistAccounts.map { ($0.account.id, $0.provider) },
                                   uniquingKeysWith: { first, _ in first })
        return resolved.map { entry in
            var item = entry.item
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

    /// Persisted artwork lacks credentials, and a Plex Discover image may still need Plex
    /// authorization after playback moves to another provider.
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
            let requiresHomeUserToken =
                activeProfile.homeUserBinding(forPlexAccount: accountID) != nil
            let token = plexDiscoverTokens.token(for: accountID)
                ?? (requiresHomeUserToken ? nil : accountsProviders.plexAccountToken(for: accountID))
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
        let observedIntentsByAlias =
            universalWatchlist.activeSnapshot.intentsByAliasID
        let report = await reconciler.fetchNativeEntries()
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
            // A server’s list is evidence, not permission to copy the account owner’s
            // titles to every other destination.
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
                scheduleCloudPublish()
            } catch {
                PlozzLog.app.error(
                    "Watchlist confirmed native removal failed to persist"
                )
                continue
            }
            do {
                // Enqueue all removals in one actor call so a concurrent re-add
                // cannot land between writes to different peers.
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
        await reconcileUniversalWatchlistIdentity(
            profileID: profileID,
            skippingMutationAliasIDs: Set(
                confirmedRemovalSourcesByAlias.keys
            )
        )

        let union = universalWatchlistUnion
        Task.detached(priority: .utility) { [box = universalWatchlistAnimeBridge] in
            await box.refreshIfNeeded()
        }
        let refreshLine = "watchlist.refresh destinations=\(view.bucketsByDestinationID.count) accounts=\(nativeWatchlistAccounts.count) enabled=\(universalWatchlistDestinationIDs.count) reads=\(report.successes.count) entries=\(report.successes.reduce(0) { $0 + $1.entries.count }) failures=\(report.failures.map { "\($0.destinationID.rawValue):\($0.classification)" }) superseded=\(supersededCount) externalRemovals=\(confirmedRemovalCount) bridge=\(animeBridge.count) ms=\(Int(Date().timeIntervalSince(started) * 1000))"
        PlozzLog.app.info("Watchlist \(refreshLine)")
        FanoutDiagnostics.emit(refreshLine)
        guard FanoutDiagnostics.isEnabled else { return }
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
        FanoutDiagnostics.emit(unionLine)
    }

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

        if !wasLoaded || view != previous {
            UniversalWatchlistMembershipCache.shared.invalidate()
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
        let accountsKey = nativeWatchlistAccounts
            .map(\.account.id).sorted().joined(separator: ",")
        let reconcilerKey = UniversalWatchlistScope.live(
            profileID: profileID,
            identityGeneration: plexWatchlistIdentityGeneration,
            accountsKey: accountsKey
        )
        guard universalWatchlistProfileID != reconcilerKey else { return }
        universalWatchlistNativeViewLoaded = false
        universalWatchlistIdentityUpdateTask?.cancel()
        universalWatchlistIdentityUpdateTask = nil
        await universalWatchlistRetryScheduler?.cancel()
        universalWatchlistRetryScheduler = nil
        var destinations: [any WatchlistDestination] = []
        var providerChanges: [WatchlistDestinationID: WatchlistProviderChange] = [:]
        let profile = profiles.activeProfile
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
                // Plex Discover rejects server tokens. Resolve the bound Home
                // user’s plex.tv token per call and never fall back to the owner
                // while the switch is pending.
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

    /// Invalidate before notifying observers because equal-count changes can leave the
    /// membership revision unchanged.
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
            canonicalEvidence: identityIndex.identitySnapshot.canonicalEvidence(for: item),
            bindingHints: hints,
            locallyValidatedBindings: Set(bindings)
        )
    }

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
