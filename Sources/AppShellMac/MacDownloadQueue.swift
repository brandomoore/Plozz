#if os(macOS)
import AppKit
import CoreModels
import CoreNetworking
import CryptoKit
import DownloadRuntime
import EnginePlozzigenMac
import Foundation
import MediaDownloads
import MediaTransportCore
import MetadataKit
import Observation
import PlaybackSelectionKit
import ProviderJellyfin
import ProviderSilo

private extension DownloadedMediaRecord {
    func belongs(to account: Account) -> Bool {
        guard snapshot.sourceUserID == account.userID, snapshot.sourceAccountID == account.id,
              let itemID = snapshot.sourceItemID, !itemID.isEmpty,
              snapshot.kind == .movie || snapshot.kind == .episode,
              localFileName == URL(fileURLWithPath: localFileName, isDirectory: false).lastPathComponent,
              localFileName != ".", localFileName != "..", !localFileName.isEmpty else { return false }
        switch sourceKind {
        case .managedHTTP:
            return managedHTTPSource?.accountID == account.id && managedHTTPSource?.provider == account.server.provider
                && managedHTTPSource?.itemID == itemID && managedHTTPSource?.quality == quality
        case .directShare:
            return account.server.provider == .mediaShare && directShareSource?.accountID == account.id
                && directShareSource?.credentialRevision == account.credentialRevision
        }
    }
}

extension MacLibrary {
    var downloadSources: [MacDownloads] { ([self] + additional).compactMap(\.downloads) }

    func authorizes(_ record: DownloadedMediaRecord) -> Bool {
        authorized && record.belongs(to: account)
    }

    func originalURL(_ record: DownloadedMediaRecord) async throws -> URL {
        guard authorizes(record), let source = record.managedHTTPSource, source.quality == .original else {
            throw AppError.accessRestricted
        }
        return try await originalURL(source)
    }

    fileprivate func originalURL(_ source: ManagedHTTPDownloadSource) async throws -> URL {
        try OfflineMode.shared.requireNetworkAccess()
        guard authorized, source.accountID == account.id, source.provider == provider.kind else { throw AppError.accessRestricted }
        let request = try await provider.playbackInfo(for: source.itemID, mediaSourceID: source.mediaSourceID, forceTranscode: false)
        await MacPlaybackRequest.video(request).release(on: provider)
        try OfflineMode.shared.requireNetworkAccess()
        guard authorized, case .authenticatedHTTP(let locator) = request.downloadableOriginalSource,
              locator.deliveryMode == .directFile, locator.accountID == account.id, locator.itemID == source.itemID,
              source.mediaSourceID == nil || locator.mediaSourceID == source.mediaSourceID else {
            throw MediaDownloadError.unsupportedSource
        }
        return try await resolver.resolve(locator)
    }
}

struct MacDownloadPlayback {
    let request: PlaybackRequest
    let downloads: MacDownloads

    fileprivate init(request: PlaybackRequest, downloads: MacDownloads) {
        self.request = request
        self.downloads = downloads
    }
}

/// An activation, not just an account ID. A switch back must not revive an old transfer.
@MainActor
private final class MacDownloadAccess {
    weak var library: MacLibrary?
    let profileID: String
    let isCurrent: @MainActor () -> Bool

    init(library: MacLibrary, profileID: String, isCurrent: @escaping @MainActor () -> Bool) {
        self.library = library
        self.profileID = profileID
        self.isCurrent = isCurrent
    }

    var current: MacLibrary? {
        guard let library, library.profileID == profileID, library.authorized, isCurrent() else { return nil }
        return library
    }

    func require(_ record: DownloadedMediaRecord? = nil, network: Bool = true) throws -> MacLibrary {
        try Task.checkCancellation()
        if network { try OfflineMode.shared.requireNetworkAccess() }
        guard let library = current, record?.belongs(to: library.account) != false else { throw AppError.accessRestricted }
        return library
    }

    func resolve(_ source: ManagedHTTPDownloadSource, user: String?, update: @escaping ManagedDownloadEngine.SourceUpdater,
                 progress: @escaping ManagedDownloadEngine.PreparationProgressUpdater) async throws -> ManagedDownloadEngine.Resolution {
        let library = try require()
        guard user == library.account.userID, source.accountID == library.account.id,
              source.provider == library.provider.kind else { throw AppError.accessRestricted }
        if let silo = library.provider as? SiloProvider {
            return try await SiloOfflineDownload.prepare(provider: silo, source: source, updateSource: update)
        }
        if source.quality == .original {
            return .init(url: try await library.originalURL(source), expectedDuration: nil, cleanupURL: nil)
        }
        let resolve: @Sendable (AuthenticatedHTTPPlaybackLocator) async throws -> URL = { locator in
            guard locator.itemID == source.itemID, locator.accountID == source.accountID else { throw AppError.accessRestricted }
            return try await self.require().resolver.resolve(locator)
        }
        if source.provider == .emby, source.includesAllAudioTracks {
            return try await EmbyOfflineAudioDownload.prepare(
                source: source, authorize: { _ = try await self.require() },
                provider: {
                    guard let provider = try await self.require().provider as? JellyfinProvider,
                          provider.kind == .emby else { throw AppError.accessRestricted }
                    return provider
                }, resolve: resolve, updateSource: update
            )
        }
        return try await ManagedDownloadResolution.prepare(source: source, provider: library.provider, resolve: resolve,
                                                            updateSource: update, updatePreparationProgress: progress)
    }
}

private struct ScopedShareTransfer: MediaDownloadEngine {
    let access: MacDownloadAccess
    let engine: TransportCursorDownloadEngine

    func download(record: DownloadedMediaRecord, to destination: URL,
                  onProgress: @escaping @Sendable (Int64, Int64) async -> Void) async throws -> Int64 {
        _ = try await access.require(record)
        let bytes = try await engine.download(record: record, to: destination, onProgress: onProgress)
        _ = try await access.require(record)
        return bytes
    }
}

extension ScopedShareTransfer: DownloadPolicyApplying {
    func applyDownloadPolicy(_ policy: DownloadNetworkPolicy) { engine.applyDownloadPolicy(policy) }
}

@MainActor @Observable
final class MacDownloads {
    let registry: DownloadedMediaRegistry
    let notifications: DownloadNotifications
    let queue: DownloadQueue
    private let resolver: RegistryOfflinePlaybackResolver
    private let storage: any DownloadStorageLocating
    let offline: OfflineMediaProvider
    private let observer: any DownloadNetworkObserving
    private let access: MacDownloadAccess
    var owner: MacLibrary? { access.current }
    weak var session: MacSession?
    let settings: MacDownloadSettings
    let account: Account
    let catalog: String
    private(set) var records: [DownloadedMediaRecord] = []
    private(set) var hasLoadedRecords = false
    private(set) var speedSampler = DownloadTransferSampler()
    var failure: LocalizedStringResource?
    private var maintenance: Task<Void, Never>?
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var needsArtworkRepair = false
    private let artworkIndex = DownloadArtworkIndex()
    private var artworkFiles: [String: DownloadArtworkIndex.Entry] = [:]
    private struct ArtworkAttempt: Equatable {
        let createdAt: Date
        let completed: Bool
    }
    @ObservationIgnored private var artworkAttempts: [String: ArtworkAttempt] = [:]
    @ObservationIgnored private var artworkSeeds: [String: (createdAt: Date, item: MediaItem)] = [:]
    @ObservationIgnored private var artworkRevision = 0
    private var needsMaintenance = false
    private var policyTask: Task<Void, Never>?
    private(set) var generation = UUID()
    private var currentPolicy: DownloadNetworkPolicy
    var available: Bool { access.current != nil }
    var canSave: Bool { available && !OfflineMode.shared.isEnabled }

    init(library: MacLibrary, profileID: String, store: DurableLocalStateStore,
         storageOverride: (any DownloadStorageLocating)? = nil,
         observer: any DownloadNetworkObserving = NWPathDownloadNetworkObserver(),
         notificationClient: any DownloadNotificationClient = SystemDownloadNotificationClient(),
         isCurrent: @escaping @MainActor () -> Bool = { true }) throws {
        let access = MacDownloadAccess(library: library, profileID: profileID, isCurrent: isCurrent)
        self.access = access
        self.observer = observer
        let account = library.account
        self.account = account
        let settings = library.viewer.downloadSettings
        self.settings = settings
        currentPolicy = settings.policy
        // Preserve existing ordinary Mac catalogs. A verified Plex Home grant must never
        // share an owner's folder, even if Plex returns the same user ID for both.
        var components = [profileID, account.id, account.userID]
        if let grant = library.plexGrant {
            components += ["plexHome", grant.source.server.id, grant.source.userID, grant.user.id]
        }
        let identity = try JSONEncoder().encode(components)
        let scope = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
        catalog = scope
        let storage = storageOverride ?? PlatformDownloadStorageLocator(subdirectory: "PlozzDownloads/\(scope)")
        self.storage = storage
        let history = library.playback.trackerWatchHistory
        let registry = DownloadedMediaRegistry(store: try DurableDownloadedMediaStore(store: store, profileID: scope) {
            PlozzLog.app.error("Couldn’t read the download catalog")
        }, permitsSourceHistory: { !history.enabled })
        self.registry = registry
        notifications = DownloadNotifications(
            profileID: profileID, registry: registry, client: notificationClient, catalog: scope,
            isCurrent: { access.current != nil }, preferences: { settings.preferences }
        )
        resolver = RegistryOfflinePlaybackResolver(registry: registry, storage: storage)
        offline = OfflineMediaProvider(
            account: account, registry: registry, storage: storage, sourceUserID: account.userID,
            trackerWatchHistory: history, permitsRecord: { $0.belongs(to: account) }
        ) { _ = try await access.require(network: false) }

        let engine: any MediaDownloadEngine
        if account.server.provider == .mediaShare, let shares = library.shares {
            engine = ScopedShareTransfer(access: access, engine: TransportCursorDownloadEngine(resolver: shares.resolver))
        } else {
            engine = ManagedDownloadEngine(profileID: scope, registry: registry,
                                          authorize: { _ = try await access.require($0) }) { source, user, update, progress in
                try await access.resolve(source, user: user, update: update, progress: progress)
            }
        }
        queue = DownloadQueue(registry: registry, storage: storage, engine: engine, saveSubtitles: { record, url, policy in
            let owner = try await access.require(record)
            return try await OfflineSubtitleSaver.save(
                record: record, destination: url, policy: policy, provider: owner.provider,
                authorize: { _ = try await access.require(record) },
                resolve: { try await access.require(record).resolver.resolve($0) }
            )
        }, observer: observer, policy: settings.policy, maxAttempts: 1)
    }

    func observe() async {
        let events = await registry.events()
        await reload()
        guard available, !Task.isCancelled else { return }
        if !OfflineMode.shared.isEnabled {
            await recoverTransfers()
        }
        scheduleMaintenance()
        async let network: Void = watchNetwork()
        for await event in events {
            if Task.isCancelled { break }
            switch event {
            case .item(let record):
                await reload()
                if record.status == .completed || record.status == .failed { scheduleMaintenance() }
            case .removed:
                await reload()
                scheduleMaintenance()
            default: break
            }
        }
        await network
    }

    func enqueue(_ requests: [DownloadRequest], artwork items: [MediaItem]) async throws {
        guard let library = owner, canSave else { throw AppError.accessRestricted }
        let activation = generation
        let stored = try await queue.enqueueGroup(requests)
        guard !Task.isCancelled, activation == generation, owner === library else { return }
        // The selection may already have the server's artwork. Keep those references
        // in memory only, and never use the opened item's art for a different version's ID.
        for (record, item) in zip(stored, items) where record.belongs(to: account) && record.status.isActive {
            guard item.id == record.snapshot.sourceItemID, item.kind == record.snapshot.kind,
                  item.sourceAccountID == nil || item.sourceAccountID == account.id,
                  item.selectedSourceAccountID == nil || item.selectedSourceAccountID == account.id else { continue }
            artworkSeeds[record.identityKey] = (record.createdAt, item)
            artworkAttempts[record.identityKey] = nil
        }
        await reload()
        guard activation == generation, !Task.isCancelled else { return }
        scheduleArtworkRepair()
    }

    func reload(refreshingArtwork: Bool = false) async {
        if refreshingArtwork { artworkRevision &+= 1 }
        let revision = artworkRevision
        let activation = generation
        let all = await registry.all()
        guard !Task.isCancelled, activation == generation, revision == artworkRevision else { return }
        hasLoadedRecords = available
        let current = hasLoadedRecords ? all.filter { $0.belongs(to: account) } : []
        if records != current { records = current }
        speedSampler.update(records)
        guard hasLoadedRecords else {
            artworkFiles = [:]
            return
        }
        do {
            let files = try await artworkIndex.snapshot(records: current, storage: storage, refreshing: refreshingArtwork)
            guard !Task.isCancelled, activation == generation, revision == artworkRevision,
                  records == current, available else { return }
            if artworkFiles != files { artworkFiles = files }
        } catch { return }
    }

    func refreshArtwork() async {
        guard available, !Task.isCancelled else { return }
        await reload(refreshingArtwork: true)
        guard !Task.isCancelled, canSave else { return }
        artworkAttempts.removeAll()
        scheduleArtworkRepair()
        await artworkTask?.value
    }

    private func watchNetwork() async {
        for await conditions in observer.updates() {
            guard !Task.isCancelled else { break }
            guard canSave else { continue }
            await queue.networkConditionsDidChange(conditions)
            if conditions.isSatisfied { scheduleMaintenance() }
        }
    }

    func retire() {
        generation = UUID()
        notifications.retire()
        access.library = nil
        hasLoadedRecords = false
        records = []
        artworkFiles = [:]
        artworkAttempts.removeAll()
        artworkSeeds.removeAll()
        maintenance?.cancel()
        artworkTask?.cancel()
        policyTask?.cancel()
        Task { [queue] in await queue.suspendScheduling() }
    }

    func invalidateRequests() {
        generation = UUID()
        artworkTask?.cancel()
        artworkSeeds.removeAll()
    }

    private func recoverTransfers() async {
        for record in await registry.all() where record.belongs(to: account) {
            guard canSave, !Task.isCancelled else { return }
            if settings.policy.maximumBytesPerSecond != nil, record.managedHTTPSource?.requiresUncappedRenditionTransfer == true {
                if record.status.isActive || record.pauseReason == .inactiveProfile || record.pauseReason == .networkPolicy {
                    await queue.pause(identityKey: record.identityKey, reason: .speedLimitPolicy)
                }
            } else if record.status.isActive || record.pauseReason == .inactiveProfile || record.pauseReason == .speedLimitPolicy {
                await queue.resume(identityKey: record.identityKey)
            }
        }
    }

    func modeChanged(offline: Bool) async {
        guard available else { return }
        if offline {
            for item in await registry.all() where item.status.isActive {
                await queue.pause(identityKey: item.identityKey, reason: .inactiveProfile)
            }
        } else {
            guard canSave else { return }
            artworkAttempts.removeAll()
            if settings.policy.maximumBytesPerSecond != nil {
                for item in await registry.all() where item.pauseReason == .networkPolicy &&
                    item.managedHTTPSource?.requiresUncappedRenditionTransfer == true {
                    await queue.pause(identityKey: item.identityKey, reason: .speedLimitPolicy)
                }
            }
            await queue.updatePolicy(settings.policy)
            await recoverTransfers()
            scheduleMaintenance()
        }
    }

    func applyPolicy() {
        let policy = settings.policy
        guard currentPolicy != policy else { return }
        let restart = currentPolicy.maximumBytesPerSecond != policy.maximumBytesPerSecond
            || currentPolicy.allowsExpensiveNetwork != policy.allowsExpensiveNetwork
            || currentPolicy.pausesOnConstrainedNetwork != policy.pausesOnConstrainedNetwork
        currentPolicy = policy
        policyTask = Task { [previous = policyTask, weak self] in
            await previous?.value
            guard let self, canSave, !Task.isCancelled else { return }
            for record in await registry.all() where restart && record.belongs(to: account) &&
                (record.status.isActive || (record.pauseReason == .networkPolicy &&
                    record.managedHTTPSource?.requiresUncappedRenditionTransfer == true && policy.maximumBytesPerSecond != nil)) {
                guard canSave, !Task.isCancelled else { return }
                await queue.pause(identityKey: record.identityKey, reason: .speedLimitPolicy)
            }
            guard canSave, !Task.isCancelled else { return }
            await queue.updatePolicy(policy)
            await recoverTransfers()
            scheduleArtworkRepair()
        }
    }

    func pause(_ record: DownloadedMediaRecord) async {
        guard record.status.isActive, await valid(record) else { return }
        await queue.pause(identityKey: record.identityKey)
    }

    func resume(_ record: DownloadedMediaRecord) async {
        guard await valid(record), canSave, record.status == .failed || record.status == .paused else { return }
        if settings.policy.maximumBytesPerSecond != nil, record.managedHTTPSource?.requiresUncappedRenditionTransfer == true {
            failure = "Turn off Limit Download Speed to resume this download."
            return
        }
        await queue.resume(identityKey: record.identityKey)
        artworkAttempts[record.identityKey] = nil
        scheduleArtworkRepair()
    }

    func remove(_ record: DownloadedMediaRecord) async {
        guard await valid(record) else { return }
        do {
            try await queue.cancelAndRemove(identityKey: record.identityKey)
            artworkSeeds[record.identityKey] = nil
            artworkAttempts[record.identityKey] = nil
            await reload()
            scheduleMaintenance()
        }
        catch { if available { failure = "Couldn’t remove the download." } }
    }

    func refreshSubtitles(_ record: DownloadedMediaRecord) async {
        guard await valid(record), canSave else { return }
        do { try await queue.retrySubtitles(identityKey: record.identityKey) }
        catch { if available { failure = "Couldn’t save subtitles." } }
    }

    private func valid(_ record: DownloadedMediaRecord) async -> Bool {
        guard let current = await registry.record(forKey: record.identityKey), !Task.isCancelled,
              available, current.createdAt == record.createdAt, current.belongs(to: account),
              record.belongs(to: account), record.snapshot.sourceItemID == current.snapshot.sourceItemID else { return false }
        return true
    }

    func play(_ record: DownloadedMediaRecord, session: MacSession, restart: Bool = false) async {
        let activation = generation
        do {
            guard await valid(record), let id = record.snapshot.sourceItemID else { throw AppError.notFound }
            var request = try await offline.playbackInfo(for: id, mediaSourceID: record.versionID, forceTranscode: false)
            try Task.checkCancellation()
            guard let current = await registry.record(forKey: record.identityKey),
                  current.createdAt == record.createdAt, current.status == .completed, activation == generation,
                  let library = access.current, session.library?.source(account.id) === library,
                  session.profileID == library.profileID, !session.switchingProfile, library.authorizes(current),
                  let url = resolver.localPlaybackURL(for: current), url.isFileURL, request.streamURL == url else {
                throw AppError.accessRestricted
            }
            try Task.checkCancellation()
            request.startPosition = restart ? 0 : library.playback.settings.resumeRewindInterval.applied(to: request.startPosition)
            session.openDownload(.init(request: request, downloads: self))
        } catch {
            if !Task.isCancelled { failure = "This download is unavailable. Download it again." }
        }
    }

    func playable(itemID: String, version: String?) async -> DownloadedMediaRecord? {
        let items = await registry.all()
        guard available, !Task.isCancelled else { return nil }
        return items.first {
            $0.belongs(to: account) && $0.snapshot.sourceItemID == itemID && $0.status == .completed
                && (version == nil || $0.versionID == version || $0.managedHTTPSource?.mediaSourceID == version)
                && resolver.localPlaybackURL(for: $0) != nil
        }
    }

    func next(after item: MediaItem) async -> DownloadedMediaRecord? {
        guard item.kind == .episode, item.sourceAccountID == account.id, let series = item.seriesID,
              !series.isEmpty else { return nil }
        let all = await registry.all()
        guard available, !Task.isCancelled else { return nil }
        let episodes = DownloadLibrary.make(from: all.filter {
            $0.snapshot.seriesID == series && $0.belongs(to: account) && $0.status == .completed
                && resolver.localPlaybackURL(for: $0) != nil
        }).shows.first?.records ?? []
        guard let index = episodes.firstIndex(where: { $0.snapshot.sourceItemID == item.id }) else { return nil }
        return episodes.dropFirst(index + 1).first {
            $0.snapshot.sourceItemID != item.id && ($0.snapshot.episodeNumber == nil ||
                $0.snapshot.seasonNumber != item.seasonNumber || $0.snapshot.episodeNumber != item.episodeNumber)
        }
    }

    func apply(_ mutation: WatchMutation) async {
        guard !mutation.targets.isEmpty, let owner, let scope = mutation.serverScope, scope.profileID == owner.profileID,
              let expected = WatchMutationServerScope(profileID: owner.profileID, resolvedAccounts: [owner.resolvedAccount])
                .accounts.first, scope.accounts.contains(expected) else { return }
        do {
            for target in mutation.effectiveOptimisticTargets where target.accountID == account.id {
                guard available, !owner.playback.trackerWatchHistory.enabled else { return }
                try await registry.updatePlayback(accountID: account.id, itemID: target.itemID,
                                                  resumePosition: mutation.resumePosition, played: mutation.played,
                                                  clearResume: mutation.clearResume, sourceUserID: account.userID)
            }
        } catch { if available { failure = "Couldn’t save downloaded playback progress." } }
    }

    func artwork(for record: DownloadedMediaRecord, role: PinnedMediaSnapshot.ArtworkRole = .landscape) -> URL? {
        guard record.belongs(to: account), let entry = artworkFiles[record.identityKey], entry.matches(record) else { return nil }
        return entry.url(for: role)
    }

    private func repairArtwork() async {
        guard let owner else { return }
        let revision = artworkRevision
        let candidates = records.filter(\.status.isActive) + records.filter { !$0.status.isActive }
        for record in candidates {
            guard !Task.isCancelled, revision == artworkRevision else { return }
            if needsArtworkRepair, !record.status.isActive, !artworkSeeds.isEmpty { return }
            let attempt = ArtworkAttempt(createdAt: record.createdAt, completed: record.status == .completed)
            guard artworkAttempts[record.identityKey] != attempt else { continue }
            let roles: [PinnedMediaSnapshot.ArtworkRole] = record.snapshot.kind == .episode
                ? [.poster, .landscape, .logo] : [.landscape, .poster, .logo]
            let missing = roles.filter { artwork(for: record, role: $0) == nil }
            guard !missing.isEmpty, let id = record.snapshot.sourceItemID else {
                artworkSeeds[record.identityKey] = nil
                continue
            }
            let seed = artworkSeeds[record.identityKey]
            var initial = seed?.createdAt == record.createdAt ? seed?.item : nil
            initial?.sourceAccountID = account.id
            var detail: MediaItem?
            var requestedDetail = false
            for role in missing {
                guard revision == artworkRevision, await permitsArtwork(for: owner) else { return }
                guard await valid(record) else { break }
                do {
                    if let initial, try await pinArtwork(initial, record: record, role: role, owner: owner) { continue }
                    if !requestedDetail {
                        // An optional wordmark alone needn't delay the next queued cover.
                        if initial != nil, role == .logo, record.status.isActive { continue }
                        requestedDetail = true
                        guard await permitsArtwork(for: owner) else { return }
                        var item = try await owner.provider.item(id: id)
                        guard item.id == id, item.kind == record.snapshot.kind,
                              item.sourceAccountID == nil || item.sourceAccountID == account.id else { break }
                        item.sourceAccountID = account.id
                        detail = item
                        guard await valid(record), await permitsArtwork(for: owner) else { return }
                    }
                    if let detail { _ = try await pinArtwork(detail, record: record, role: role, owner: owner) }
                } catch is CancellationError {
                    return
                } catch {
                    if !Task.isCancelled { PlozzLog.networking.info("Download artwork unavailable") }
                    if (error as? AppError)?.interruptsAccountReads == true { return }
                }
            }
            // A progress update or our own attachment event is not a retry. Completion
            // and a fresh visit each give a failed in-flight lookup another chance.
            guard !Task.isCancelled, revision == artworkRevision else { return }
            if artworkSeeds[record.identityKey]?.createdAt == record.createdAt { artworkSeeds[record.identityKey] = nil }
            artworkAttempts[record.identityKey] = attempt
        }
    }

    private func permitsArtwork(for library: MacLibrary) async -> Bool {
        let conditions = await observer.currentConditions()
        return !Task.isCancelled && !OfflineMode.shared.isEnabled && owner === library && settings.policy.allows(conditions)
    }

    private func pinArtwork(_ item: MediaItem, record: DownloadedMediaRecord, role: PinnedMediaSnapshot.ArtworkRole,
                            owner: MacLibrary) async throws -> Bool {
        let policy = owner.cards.artwork
        guard let bitmap = try await downloadArtwork(item, role: role, owner: owner) else { return false }
        let data = try await Self.encode(bitmap, transparent: role == .logo)
        guard await valid(record), await permitsArtwork(for: owner), policy == owner.cards.artwork else { throw CancellationError() }
        let file = try await artworkIndex.write(data, for: record, role: role, storage: storage)
        do {
            guard await valid(record), await permitsArtwork(for: owner), policy == owner.cards.artwork,
                  try await registry.setArtworkFileName(identityKey: record.identityKey, fileName: file.lastPathComponent,
                                                        role: role, expectedCreatedAt: record.createdAt) else {
                throw CancellationError()
            }
        } catch {
            await artworkIndex.removeUnattachedFile(at: file)
            throw error
        }
        await reload()
        return true
    }

    private func downloadArtwork(_ item: MediaItem, role: PinnedMediaSnapshot.ArtworkRole,
                                 owner: MacLibrary) async throws -> CGImage? {
        var subject = role == .landscape ? item : ArtworkRouter.seriesArtworkItem(for: item)
        let placements = role.placements(for: subject)
        let policy = owner.cards.artwork
        var references = placements.flatMap { policy.artworkReferences(for: subject, placement: $0, in: .downloads) }
        if role == .poster, item.kind == .episode {
            references = item.protectedSeriesArtworkReferences(prefersPortrait: true)
            if references.isEmpty, let seriesID = item.seriesID, !seriesID.isEmpty, seriesID != item.id {
                guard await permitsArtwork(for: owner) else { throw CancellationError() }
                var series = try await owner.provider.item(id: seriesID)
                guard series.kind == .series, series.id == seriesID,
                      series.sourceAccountID == nil || series.sourceAccountID == account.id else { return nil }
                series.sourceAccountID = account.id
                subject = series
                references = [.poster, .detailBackdrop].flatMap {
                    policy.artworkReferences(for: series, placement: $0, in: .downloads)
                }
            }
        }
        if let session, !item.isPersonalVideo,
           policy.prefersOnlineArtwork(in: .downloads, placement: placements.first) || references.isEmpty,
           await permitsArtwork(for: owner), policy == owner.cards.artwork,
           let online = await session.metadata.onlineArtwork(for: subject, placements: placements,
               language: (owner.viewer.appLanguage.locale ?? .current).identifier, session: session) {
            references.insert(.remote(online), at: 0)
        }
        if role == .poster { references = item.excludingEpisodeStills(from: references) }
        for reference in references.uniqueArtwork {
            switch reference {
            case .remote(let url):
                guard !url.isFileURL, (subject.artworkSourceAccountID(for: url) ?? account.id) == account.id else { continue }
                if let managed = AuthenticatedArtworkReference(url: url),
                   managed.accountID != account.id || managed.credentialRevision != account.credentialRevision { continue }
            case .networkFile(let file):
                guard account.server.provider == .mediaShare, file.accountID == account.id,
                      file.credentialRevision == account.credentialRevision else { continue }
            }
            try Task.checkCancellation()
            guard await permitsArtwork(for: owner), policy == owner.cards.artwork else { throw CancellationError() }
            do { return try await owner.artwork.image(reference: reference, maxPixels: 1040, library: owner) }
            catch {
                if error is CancellationError || (error as? AppError)?.interruptsAccountReads == true { throw error }
                PlozzLog.networking.info("Download artwork candidate unavailable")
            }
        }
        return nil
    }

    @concurrent private static func encode(_ image: CGImage, transparent: Bool) async throws -> Data {
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let data = bitmap.representation(using: transparent ? .png : .jpeg,
                                               properties: [.compressionFactor: 0.85]),
              !data.isEmpty, data.count <= 15_000_000 else { throw AppError.invalidResponse }
        return data
    }

    private func scheduleArtworkRepair() {
        guard canSave else { return }
        guard artworkTask == nil else { needsArtworkRepair = true; return }
        artworkTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            repeat {
                needsArtworkRepair = false
                await repairArtwork()
            } while needsArtworkRepair && !Task.isCancelled
            artworkTask = nil
            if needsArtworkRepair { scheduleArtworkRepair() }
        }
    }

    private func scheduleMaintenance() {
        guard available else { return }
        scheduleArtworkRepair()
        guard maintenance == nil else { needsMaintenance = true; return }
        maintenance = Task { [weak self] in
            guard let self else { return }
            defer {
                maintenance = nil
                if needsMaintenance {
                    needsMaintenance = false
                    scheduleMaintenance()
                }
            }
            await notifications.deliverPending()
            guard canSave, let provider = access.current?.provider as? SiloProvider else { return }
            do {
                for source in await registry.pendingManagedRemovals() where source.accountID == account.id {
                    _ = try access.require()
                    try await provider.removeDownload(source.siloReference())
                    _ = try access.require()
                    try await registry.acknowledgeManagedRemoval(source)
                }
                for record in await registry.pendingManagedCompletions() {
                    _ = try access.require(record)
                    guard let source = record.managedHTTPSource else { continue }
                    try await provider.reportDownload(source.siloReference(), status: "completed", at: record.updatedAt)
                    _ = try access.require(record)
                    try await registry.acknowledgeManagedCompletion(identityKey: record.identityKey, at: record.updatedAt)
                }
            } catch {
                if !Task.isCancelled { PlozzLog.networking.error("Download receipt delivery deferred") }
            }
        }
    }
}

private extension ManagedHTTPDownloadSource {
    func siloReference() throws -> SiloDownloadReference {
        guard provider == .silo, let saved = preparationReference, saved.queueIdentifier.hasPrefix("silo:"),
              let revision = Int(saved.queueIdentifier.dropFirst(5)), revision > 0 else { throw AppError.invalidResponse }
        return .init(id: saved.itemIdentifier, revision: revision)
    }
}
#endif
