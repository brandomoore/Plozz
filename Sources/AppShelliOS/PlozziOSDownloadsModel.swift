#if os(iOS)
import CoreModels
import CoreUI
import Foundation
import MediaDownloads
import MetadataKit
import MediaTransportCore
import Observation
import ProviderSilo
import CoreNetworking

@MainActor
@Observable
final class PlozziOSDownloadSubtitleState {
    var refreshing: Set<String> = []
    @ObservationIgnored var presentingWarning = false
    @ObservationIgnored var observingToast = false
}

@MainActor
@Observable
final class PlozziOSDownloadsModel {
    struct TransferMetrics: Equatable {
        let bytesPerSecond: Int64
        let estimatedTimeRemaining: TimeInterval?
    }

    struct BatchGroup {
        let season: MediaItem
        let episodes: [MediaItem]
        let provider: any MediaProvider
    }

    private struct RenditionCapability: Codable {
        let isSupported: Bool
        let checkedAt: Date
    }

    private(set) var records: [DownloadedMediaRecord] = [] {
        didSet {
            recordsByKey = Dictionary(
                records.map { ($0.identityKey, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            recordsByIdentityKey = Dictionary(
                grouping: records,
                by: { MediaIdentityKey.string(for: $0.identity) }
            )
            .mapValues { records in
                records.sorted { $0.identityKey < $1.identityKey }
            }
            recordIndex.update(records)
        }
    }
    var library: PlozziOSDownloadLibrary { recordIndex.library }
    var offlineLibrary: PlozziOSDownloadLibrary {
        .make(from: playableRecords)
    }

    var playableRecords: [DownloadedMediaRecord] {
        guard let storage, let registry else { return [] }
        let resolver = RegistryOfflinePlaybackResolver(registry: registry, storage: storage)
        return records.filter {
            recordIsAuthorized($0) && $0.status == .completed && resolver.localPlaybackURL(for: $0) != nil
        }

    }

    func isPlayableRecord(_ key: String) -> Bool {
        guard let record = recordsByKey[key], recordIsAuthorized(record), record.status == .completed,
              let storage, let registry else { return false }
        return RegistryOfflinePlaybackResolver(registry: registry, storage: storage).localPlaybackURL(for: record) != nil
    }

    func offlineWatchlistItem(_ item: MediaItem) -> MediaItem? {
        let matches = playableRecords.filter { record in
            let account = record.snapshot.sourceAccountID
                ?? record.managedHTTPSource?.accountID ?? record.directShareSource?.accountID
            return account == item.sourceAccountID
                && (record.snapshot.sourceItemID == item.id
                    || (item.kind == .series && record.snapshot.seriesID == item.id))
        }
        guard let record = matches.first, var local = playbackItem(for: record) else { return nil }
        let poster = matches.lazy.compactMap { self.artworkURL(for: $0, role: .poster) }.first
        if item.kind == .series {
            local = MediaItem(
                id: item.id, title: record.snapshot.seriesTitle ?? item.title, kind: .series,
                sourceAccountID: local.sourceAccountID, libraryID: record.snapshot.libraryID
            )
            local.posterURL = poster
            local.backdropURL = matches.lazy.compactMap { self.artworkURL(for: $0) }.first
        } else if item.kind == .episode {
            local.seriesPosterURL = poster ?? local.seriesPosterURL
        } else {
            local.posterURL = poster ?? local.posterURL
        }
        local.logoURL = matches.lazy.compactMap { self.artworkURL(for: $0, role: .logo) }.first
        local.isFavorite = true
        local.allowsTitleBasedMetadataMatching = false
        return trackerWatchHistory()?.project(local) ?? local
    }

    func offlineProvider(
        account: Account, libraries: [MediaLibrary], authorize: @escaping @Sendable () async throws -> Void
    ) -> (any MediaProvider)? {
        guard let registry, let storage else { return nil }
        return OfflineMediaProvider(
            account: account, registry: registry, storage: storage,
            sourceUserID: sourceUserID?(account.id), libraries: libraries,
            trackerWatchHistory: trackerWatchHistory(), authorize: authorize
        )
    }

    func suspendForOfflineMode() async {
        cancelArtworkTasks()
        downloadActivity?.retire()
        await queue?.suspendScheduling()
        for record in await registry?.all() ?? [] where record.status.isActive {
            await queue?.pause(identityKey: record.identityKey, reason: .inactiveProfile)
        }
        await reload()
    }
    private var artworkFiles: [String: PlozziOSDownloadArtworkIndex.Entry] = [:]
    @ObservationIgnored
    private let artworkIndex = PlozziOSDownloadArtworkIndex()
    @ObservationIgnored
    private var artworkNeedsRefresh = true
    @ObservationIgnored
    private var artworkRefreshRevision: UInt64 = 0
    /// `records` indexed by identity key. `cachedRecord(forSelectedVersionOf:)` is
    /// called from SwiftUI `body` (menus are built as cards render), so the linear
    /// scan it replaces ran per card per frame during a scroll.
    @ObservationIgnored
    private var recordsByKey: [String: DownloadedMediaRecord] = [:]
    @ObservationIgnored
    private var recordsByIdentityKey: [String: [DownloadedMediaRecord]] = [:]
    private let recordIndex = PlozziOSDownloadRecordIndex()
    private(set) var initializationError: String?
    let profileID: String?
    private(set) var hasLoadedRecords = false
    var allowsCellular: Bool {
        didSet {
            policy.allowsExpensiveNetwork = allowsCellular
            persistPolicy(restartActiveManagedDownloads: true)
        }
    }
    var pausesOnLowDataMode: Bool {
        didSet {
            policy.pausesOnConstrainedNetwork = pausesOnLowDataMode
            persistPolicy(restartActiveManagedDownloads: true)
        }
    }
    var downloadQuality: DownloadQuality {
        didSet {
            policy.quality = downloadQuality
            persistPolicy()
        }
    }
    /// Aggregate offline-download cap expressed in megabits/sec for settings UI.
    /// `nil` means unlimited.
    var maximumDownloadMegabitsPerSecond: Int? {
        didSet {
            policy.maximumBytesPerSecond =
                maximumDownloadMegabitsPerSecond.map {
                    Int64($0) * 1_000_000 / 8
                }
            persistPolicy(restartActiveManagedDownloads: true)
        }
    }
    var cappedBackgroundBehavior: CappedDownloadBackgroundBehavior {
        didSet {
            policy.cappedBackgroundBehavior = cappedBackgroundBehavior
            persistPolicy()
        }
    }
    var asksBeforeDownloading: Bool {
        didSet { persistPreferences() }
    }
    var notifiesOnStandaloneCompletion: Bool {
        didSet { persistPreferences() }
    }
    var notifiesOnBatchCompletion: Bool {
        didSet { persistPreferences() }
    }
    var notifiesOnFailure: Bool {
        didSet { persistPreferences() }
    }
    private(set) var aggregateBytesPerSecond: Int64 = 0
    private(set) var transferMetricsByKey: [String: TransferMetrics] = [:]

    let offlineResolver: (any OfflinePlaybackResolving)?

    private let registry: DownloadedMediaRegistry?
    private let queue: DownloadQueue?
    private let storage: (any DownloadStorageLocating)?
    private let defaults: UserDefaults?
    @ObservationIgnored
    private var artworkPolicy: @MainActor () -> ArtworkPresentationPolicy = { .init(area: .downloads) }
    private let policyKey: String
    private let preferencesKey: String
    private let renditionCapabilitiesKey: String
    private var policy: DownloadNetworkPolicy
    private var renditionCapabilities: [String: RenditionCapability]
    private var renditionCapabilityTasks:
        [String: Task<Bool, any Error>] = [:]
    private var speedSample: (date: Date, bytes: Int64)?
    private var speedSamplesByKey: [String: (date: Date, bytes: Int64)] = [:]
    private var drainingManagedRemovals = false
    private var lastManagedRemovalAttempt = Date.distantPast
    private var managedRemoval: (@Sendable (ManagedHTTPDownloadSource) async throws -> Void)?
    private var managedCompletion: (@Sendable (ManagedHTTPDownloadSource, Date) async throws -> Void)?
    @ObservationIgnored
    private var downloadActivity: PlozziOSDownloadActivity?
    @ObservationIgnored
    private var downloadNotifications: PlozziOSDownloadNotifications?
    @ObservationIgnored
    private var applyingActivityPolicy = false
    private var isUsingUncappedBackgroundPolicy = false
    private let uncappedBackgroundPolicyKey: String
    private var applicationActivityRevision: UInt64 = 0
    private var applicationActivityGeneration = 0
    private var applicationIsActive: Bool
    @ObservationIgnored
    var statusPresenter: TransientStatusPresenter?
    let subtitleState = PlozziOSDownloadSubtitleState()
    private var acceptsNewWork = true
    private let providerKind: @MainActor (String) -> ProviderKind?
    private let sourceUserID: (@MainActor @Sendable (String) -> String?)?
    private let trackerWatchHistory: @MainActor () -> TrackerWatchHistory?
    private let preferredAudioLanguages: @MainActor (MediaItem) -> [String]
    private let resolveArtworkItem: @MainActor (DownloadedMediaRecord) async throws -> MediaItem?
    private let loadArtwork: @Sendable (MediaItem, ArtworkPresentationPolicy) async throws -> Data
    private let loadPosterArtwork: @Sendable (MediaItem, ArtworkPresentationPolicy) async throws -> Data
    private let loadLogoArtwork: @Sendable (MediaItem, ArtworkPresentationPolicy) async throws -> Data
    @ObservationIgnored
    private var verifiedArtwork: Set<String> = []
    @ObservationIgnored
    private var artworkRetryAfter: [String: Date] = [:]
    @ObservationIgnored
    private var artworkNetworkConditions: DownloadNetworkConditions?
    @ObservationIgnored
    nonisolated(unsafe) private var eventsTask: Task<Void, Never>?
    @ObservationIgnored
    nonisolated(unsafe) private var progressReloadTask: Task<Void, Never>?
    @ObservationIgnored
    private var reloadGeneration = 0
    @ObservationIgnored
    nonisolated(unsafe) private var networkTask: Task<Void, Never>?
    @ObservationIgnored
    nonisolated(unsafe) private var metricsExpiryTask: Task<Void, Never>?
    private struct ArtworkTask {
        let id: UUID
        let task: Task<Void, Never>
    }
    @ObservationIgnored
    nonisolated(unsafe) private var artworkTasks: [String: ArtworkTask] = [:]

    init(
        profileID: String,
        registry: DownloadedMediaRegistry,
        storage: any DownloadStorageLocating,
        networkObserver: any DownloadNetworkObserving = NWPathDownloadNetworkObserver(),
        networkFileResolver: any MediaTransportNetworkFileResolving,
        providerKind: @escaping @MainActor (String) -> ProviderKind?,
        sourceUserID: (@MainActor @Sendable (String) -> String?)? = nil,
        trackerWatchHistory: @escaping @MainActor () -> TrackerWatchHistory? = { nil },
        preferredAudioLanguages:
            @escaping @MainActor (MediaItem) -> [String],
        artworkPolicy: @escaping @MainActor () -> ArtworkPresentationPolicy = { .init(area: .downloads) },
        startsActive: Bool = true,
        activityScheduler: (any PlozziOSDownloadActivityScheduling)? = PlozziOSDownloadActivity.systemScheduler(),
        notificationClient: any PlozziOSDownloadNotificationClient = PlozziOSSystemDownloadNotificationClient(),
        resolveArtworkItem: @escaping @MainActor (DownloadedMediaRecord) async throws -> MediaItem? = { _ in nil },
        loadArtwork: (@Sendable (MediaItem) async throws -> Data)? = nil,
        loadPosterArtwork: (@Sendable (MediaItem) async throws -> Data)? = nil,
        loadLogoArtwork: (@Sendable (MediaItem, ArtworkPresentationPolicy) async throws -> Data)? = nil,
        managedURLResolver:
            @escaping PlozziOSBackgroundHTTPDownloadEngine.URLResolver,
        saveSubtitles: DownloadQueue.SubtitleSaver? = nil,
        managedRemoval: (@Sendable (ManagedHTTPDownloadSource) async throws -> Void)? = nil,
        managedCompletion: (@Sendable (ManagedHTTPDownloadSource, Date) async throws -> Void)? = nil
    ) {
        let policyKey = "downloads.policy.\(profileID)"
        let policy = Self.loadPolicy(key: policyKey)
        let preferencesKey = "downloads.preferences.\(profileID)"
        let renditionCapabilitiesKey =
            "downloads.rendition-capabilities.\(profileID)"
        let uncappedBackgroundPolicyKey =
            "downloads.uncapped-background-policy.\(profileID)"
        let preferences = PlozziOSDownloadPreferences.load(key: preferencesKey)
        let engine = RoutingMediaDownloadEngine(
            directShare: TransportCursorDownloadEngine(
                resolver: networkFileResolver
            ),
            managedHTTP: PlozziOSBackgroundHTTPDownloadEngine(
                profileID: profileID,
                registry: registry,
                resolveURL: managedURLResolver
            )
        )
        let queue = DownloadQueue(
            registry: registry,
            storage: storage,
            engine: engine,
            saveSubtitles: saveSubtitles,
            observer: networkObserver,
            policy: policy,
            applicationIsActive: startsActive
        )

        self.profileID = profileID
        self.registry = registry
        self.managedRemoval = managedRemoval
        self.managedCompletion = managedCompletion
        self.queue = queue
        self.storage = storage
        self.offlineResolver = RegistryOfflinePlaybackResolver(
            registry: registry,
            storage: storage,
            authorizesRecord: { record in
                await MainActor.run {
                    guard let sourceUserID else { return true }
                    guard let accountID = record.snapshot.sourceAccountID
                        ?? record.managedHTTPSource?.accountID ?? record.directShareSource?.accountID,
                          let userID = sourceUserID(accountID) else { return false }
                    return record.snapshot.sourceUserID == userID
                }
            }
        )
        self.defaults = .standard
        self.policyKey = policyKey
        self.preferencesKey = preferencesKey
        self.renditionCapabilitiesKey = renditionCapabilitiesKey
        self.renditionCapabilities = Self.loadRenditionCapabilities(
            key: renditionCapabilitiesKey
        )
        self.uncappedBackgroundPolicyKey = uncappedBackgroundPolicyKey
        self.policy = policy
        self.providerKind = providerKind
        self.sourceUserID = sourceUserID
        self.trackerWatchHistory = trackerWatchHistory
        self.preferredAudioLanguages = preferredAudioLanguages
        self.artworkPolicy = artworkPolicy
        self.resolveArtworkItem = resolveArtworkItem
        self.loadArtwork = { item, policy in
            if let loadArtwork { return try await loadArtwork(item) }
            return try await PlozziOSDownloadArtwork.load(for: item, policy: policy)
        }
        self.loadPosterArtwork = { item, policy in
            if let loadPosterArtwork { return try await loadPosterArtwork(item) }
            return try await PlozziOSDownloadArtwork.load(for: item, policy: policy, role: .poster)
        }
        self.loadLogoArtwork = loadLogoArtwork ?? { item, policy in
            try await PlozziOSDownloadArtwork.load(for: item, policy: policy, role: .logo)
        }
        self.allowsCellular = policy.allowsExpensiveNetwork
        self.pausesOnLowDataMode = policy.pausesOnConstrainedNetwork
        self.downloadQuality = policy.quality
        self.maximumDownloadMegabitsPerSecond =
            policy.maximumBytesPerSecond.map {
                max(1, Int(($0 * 8) / 1_000_000))
            }
        self.cappedBackgroundBehavior = policy.cappedBackgroundBehavior
        self.isUsingUncappedBackgroundPolicy = UserDefaults.standard.bool(
            forKey: uncappedBackgroundPolicyKey
        )
        self.applicationIsActive = startsActive
        self.asksBeforeDownloading = preferences.asksBeforeDownloading
        self.notifiesOnStandaloneCompletion =
            preferences.notifiesOnStandaloneCompletion
        self.notifiesOnBatchCompletion = preferences.notifiesOnBatchCompletion
        self.notifiesOnFailure = preferences.notifiesOnFailure

        downloadNotifications = PlozziOSDownloadNotifications(
            profileID: profileID, registry: registry, client: notificationClient,
            preferences: { PlozziOSDownloadPreferences.load(key: preferencesKey) }
        )
        if let activityScheduler {
            downloadActivity = PlozziOSDownloadActivity(
                scheduler: activityScheduler,
                beginExecution: { [weak self] lease in
                    guard let self, self.acceptsNewWork, !OfflineMode.shared.isEnabled, lease.isValid else { return false }
                    await queue.setBackgroundExecutionLease(lease)
                    guard self.acceptsNewWork, lease.isValid else { return false }
                    await self.setApplicationActive(
                        self.applicationIsActive, revision: self.applicationActivityRevision
                    )
                    guard self.acceptsNewWork, lease.isValid else { return false }
                    await queue.resumeInterrupted(applicationRevision: self.applicationActivityRevision)
                    await queue.resumePaused(
                        reason: .directShareBackground,
                        applicationRevision: self.applicationActivityRevision
                    )
                    await self.reload()
                    return self.acceptsNewWork && lease.isValid
                },
                pauseExpiredWork: { [weak self] tracked in
                    guard let self, self.acceptsNewWork else { return }
                    for record in await registry.all()
                    where tracked[record.identityKey] == record.createdAt
                        && (record.status.isActive || record.status == .completed) {
                        guard self.acceptsNewWork else { return }
                        // Completed videos can still own optional subtitle work.
                        await queue.pause(identityKey: record.identityKey, reason: .manual)
                    }
                    await self.reload()
                },
                beforeCompletion: { [weak self] tracked in
                    await queue.waitForSubtitleCompletion(for: tracked)
                    guard let self, self.acceptsNewWork, !Task.isCancelled else { return }
                    await self.downloadNotifications?.deliverPending()
                }
            )
        }

        eventsTask = Task { [weak self, registry] in
            let events = await registry.events()
            await self?.reload()
            for await event in events {
                guard !Task.isCancelled else { return }
                await self?.receive(event)
            }
        }
        networkTask = Task { [weak self, networkObserver] in
            let updates = networkObserver.updates()
            await self?.applyNetworkConditionsIfActive(await networkObserver.currentConditions())
            for await conditions in updates {
                guard !Task.isCancelled else { return }
                await self?.applyNetworkConditionsIfActive(conditions)
            }
        }
        Task { [weak self] in
            await queue.updatePolicy(policy)
            await Self.invalidateLegacyPlexRenditions(in: registry)
            guard let self else { return }
            await self.setApplicationActive(self.applicationIsActive)
        }
    }

    init(profileID: String? = nil, initializationError: String) {
        self.profileID = profileID
        self.initializationError = initializationError
        self.registry = nil
        self.queue = nil
        self.storage = nil
        self.offlineResolver = nil
        self.defaults = nil
        self.policyKey = ""
        self.preferencesKey = ""
        self.renditionCapabilitiesKey = ""
        self.renditionCapabilities = [:]
        self.uncappedBackgroundPolicyKey = ""
        self.policy = .default
        self.applicationIsActive = true
        self.providerKind = { _ in nil }
        self.sourceUserID = nil
        self.trackerWatchHistory = { nil }
        self.preferredAudioLanguages = { _ in [] }
        self.resolveArtworkItem = { _ in nil }
        self.loadArtwork = { try await PlozziOSDownloadArtwork.load(for: $0, policy: $1) }
        self.loadPosterArtwork = { try await PlozziOSDownloadArtwork.load(for: $0, policy: $1, role: .poster) }
        self.loadLogoArtwork = { try await PlozziOSDownloadArtwork.load(for: $0, policy: $1, role: .logo) }
        self.allowsCellular = false
        self.pausesOnLowDataMode = true
        self.downloadQuality = .original
        self.maximumDownloadMegabitsPerSecond = nil
        self.cappedBackgroundBehavior = .pause
        self.asksBeforeDownloading = true
        self.notifiesOnStandaloneCompletion = false
        self.notifiesOnBatchCompletion = false
        self.notifiesOnFailure = false
    }

    deinit {
        eventsTask?.cancel()
        networkTask?.cancel()
        metricsExpiryTask?.cancel()
        progressReloadTask?.cancel()
        artworkTasks.values.forEach { $0.task.cancel() }
    }

    func beginProfileTransition() {
        acceptsNewWork = false
        downloadActivity?.retire()
        downloadNotifications?.retire()
        applicationActivityGeneration += 1
        networkTask?.cancel()
        progressReloadTask?.cancel()
        progressReloadTask = nil
        reloadGeneration += 1
        cancelArtworkTasks()
    }

    func quiesceForProfileSwitch() async {
        beginProfileTransition()
        guard let queue else { return }
        // In-flight request construction may be blocked on a provider indefinitely.
        // The two-phase enqueue path rechecks `acceptsNewWork` before persistence and
        // after deferred persistence, so switching profiles never waits for it.
        await queue.suspendScheduling()
        while true {
            let active = (await registry?.all() ?? []).filter {
                $0.status.isActive
            }
            guard !active.isEmpty else { return }
            for record in active {
                await queue.pause(
                    identityKey: record.identityKey,
                    reason: .inactiveProfile
                )
            }
        }
    }

    /// Any downloaded copy of this title, regardless of version. For "does this
    /// title exist offline?" questions.
    func record(for item: MediaItem) async -> DownloadedMediaRecord? {
        await registry?.record(for: item)
    }

    /// The downloaded copy of the item's **selected version**, so a download
    /// button reflects the version actually chosen: with 4K selected and only
    /// 1080p on disk this correctly reports "not downloaded" and lets the 4K be
    /// fetched alongside it.
    func record(forSelectedVersionOf item: MediaItem) async -> DownloadedMediaRecord? {
        await registry?.record(for: item, versionID: item.selectedVersionID)
    }

    /// Synchronous in-memory lookup for the item's SELECTED version, for callers
    /// that must answer without awaiting (building a menu as it opens). `records`
    /// is the already-loaded published snapshot, so this needs no actor hop.
    func cachedRecord(forSelectedVersionOf item: MediaItem) -> DownloadedMediaRecord? {
        guard !recordIndex.isEmpty else { return nil }
        if item.kind == .episode, item.explicitSourceSelection {
            return DownloadMediaIdentity.selectedRecord(for: item, in: fallbackRecords(forSourceID: item.id))
                .flatMap { recordIndex.record(forKey: $0.identityKey) }
        }
        // An item can carry SEVERAL identities (the same title on more than one
        // server), so match the registry's own resolution rather than assuming a
        // single key — otherwise a download made from one server is invisible to
        // a card resolved through another.
        guard let versionID = item.selectedVersionID, !versionID.isEmpty else {
            return cachedRecord(for: item)
        }

        let identities = MediaItemIdentity.identities(for: item)
        for identity in identities {
            let key = MediaIdentityKey.string(
                for: identity,
                versionID: versionID
            )
            if let record = recordIndex.record(forKey: key) { return record }
        }
        if identities.isEmpty, let identity = DownloadMediaIdentity.primary(for: item),
           let record = recordIndex.record(forKey:
               MediaIdentityKey.string(for: identity, versionID: versionID)
           ) {
            return record
        }
        return fallbackRecords(forSourceID: item.id).first {
            $0.versionID == versionID && $0.snapshot.sourceItemID == item.id
        }.flatMap { recordIndex.record(forKey: $0.identityKey) }
    }

    func supportsReducedQuality(for item: MediaItem) -> Bool {
        guard let accountID = item.sourceAccountID,
              let capability = freshRenditionCapability(for: accountID) else {
            return false
        }
        return capability.isSupported
    }

    var customDownloadQuality: DownloadQuality? {
        guard case .constrained = downloadQuality,
              ![
                  DownloadQuality.hd1080,
                  .hd720,
                  .sd480
              ].contains(downloadQuality) else {
            return nil
        }
        return downloadQuality
    }

    var customDownloadQualityTitle: LocalizedStringResource? {
        guard case .constrained(let constraint) = customDownloadQuality else {
            return nil
        }
        let megabits = Double(constraint.maximumVideoBitrateBps) / 1_000_000
        return "Custom • \(constraint.maximumHeight)p • \(megabits.formatted(.number.precision(.fractionLength(1)))) Mbps"
    }

    func refreshReducedQualitySupport(
        for item: MediaItem,
        provider: any MediaProvider
    ) async {
        _ = try? await confirmReducedQualitySupport(
            for: item,
            provider: provider
        )
    }

    /// Synchronous version-agnostic lookup for visual status surfaces. When an
    /// episode row has no explicit version selected, any downloaded copy satisfies
    /// its badge just as the registry's authoritative `record(for:)` lookup does.
    func cachedRecord(for item: MediaItem) -> DownloadedMediaRecord? {
        guard !recordIndex.isEmpty else { return nil }
        let identities = MediaItemIdentity.identities(for: item)
        let keys = identities.map(MediaIdentityKey.string(for:))
        for key in keys {
            if let record = recordIndex.record(forKey: key) { return record }
        }
        if identities.isEmpty, let identity = DownloadMediaIdentity.primary(for: item),
           let record = recordIndex.record(forKey: MediaIdentityKey.string(for: identity)) {
            return record
        }
        // Match the registry: exact copies across all identities precede versioned copies.
        if let key = keys.compactMap({ recordsByIdentityKey[$0]?.first?.identityKey }).min() {
            return recordIndex.record(forKey: key)
        }
        let expectedAccountSource = item.sourceAccountID.map {
            "\(DownloadMediaIdentity.accountSourcePrefix)\($0)"
        }
        let sourceScopedMatches = fallbackRecords(forSourceID: item.id).filter {
            guard case .external(let source, let value) = $0.identity,
                  value == item.id else {
                return false
            }
            if let expectedAccountSource {
                return source == expectedAccountSource
            }
            return source.hasPrefix(DownloadMediaIdentity.accountSourcePrefix)
        }
        guard expectedAccountSource != nil || sourceScopedMatches.count == 1 else { return nil }
        return sourceScopedMatches.sorted { $0.identityKey < $1.identityKey }.first
            .flatMap { recordIndex.record(forKey: $0.identityKey) }
    }

    private func fallbackRecords(forSourceID id: String) -> [DownloadedMediaRecord] {
        recordIndex.fallbackKeys(forSourceID: id).compactMap { recordsByKey[$0] }
    }

    @discardableResult
    func enqueue(
        item: MediaItem,
        provider: any MediaProvider,
        quality: DownloadQuality? = nil
    ) async throws -> DownloadedMediaRecord {
        try beginEnqueue()
        let request = try await makeRequest(
            item: item,
            provider: provider,
            groupID: nil,
            requestedQuality: quality
        )
        try ensureEnqueueMayPersist()
        guard let queue else {
            throw PlozziOSDownloadError.unavailable(
                initializationError ?? "Downloads are unavailable."
            )
        }
        let record = try await queue.enqueue(
            request,
            startImmediately: false
        )
        let remainsForeground = try await activateEnqueued(
            [record],
            using: queue
        )
        if remainsForeground, acceptsNewWork, applicationIsActive {
            pinArtworkIfAvailable(for: item, record: record)
        }
        await reload()
        return record
    }

    @discardableResult
    func enqueueSeason(
        season: MediaItem,
        episodes: [MediaItem],
        provider: any MediaProvider,
        batchID: String? = nil,
        batchKind: DownloadBatchKind = .season,
        batchTitle: String? = nil,
        batchExpectedCount: Int? = nil,
        quality: DownloadQuality? = nil
    ) async throws -> [DownloadedMediaRecord] {
        try await enqueueBatch(
            groups: [
                BatchGroup(
                    season: season,
                    episodes: episodes,
                    provider: provider
                )
            ],
            batchID: batchID,
            batchKind: batchKind,
            batchTitle: batchTitle ?? season.title,
            batchExpectedCount: batchExpectedCount ?? episodes.count,
            quality: quality
        )
    }

    /// Builds every request before persisting any record, then commits the whole
    /// season/show batch in one registry transaction.
    @discardableResult
    func enqueueBatch(
        groups: [BatchGroup],
        batchID: String? = nil,
        batchKind: DownloadBatchKind,
        batchTitle: String,
        batchExpectedCount: Int,
        quality: DownloadQuality? = nil
    ) async throws -> [DownloadedMediaRecord] {
        try beginEnqueue()
        guard let queue else {
            throw PlozziOSDownloadError.unavailable(
                initializationError ?? "Downloads are unavailable."
            )
        }
        let episodeCount = groups.reduce(0) { $0 + $1.episodes.count }
        guard episodeCount > 0 else {
            throw PlozziOSDownloadError.unavailable(
                "This selection has no downloadable episodes."
            )
        }
        let explicitBatchID = batchID ?? UUID().uuidString
        var requests: [DownloadRequest] = []
        requests.reserveCapacity(episodeCount)
        var artworkItems: [MediaItem] = []
        artworkItems.reserveCapacity(episodeCount)
        for group in groups {
            let accountID = group.season.sourceAccountID
                ?? group.episodes.first?.sourceAccountID
                ?? "unknown"
            let groupID = "season:\(accountID):\(group.season.id)"
            for episode in group.episodes {
                requests.append(
                    try await makeRequest(
                        item: episode,
                        provider: group.provider,
                        groupID: groupID,
                        batchID: explicitBatchID,
                        batchKind: batchKind,
                        batchTitle: batchTitle,
                        batchExpectedCount: batchExpectedCount,
                        requestedQuality: quality
                    )
                )
                artworkItems.append(episode)
            }
        }
        try ensureEnqueueMayPersist()
        let records = try await queue.enqueueGroup(
            requests,
            startImmediately: false
        )
        let remainsForeground = try await activateEnqueued(
            records,
            using: queue
        )
        if remainsForeground, acceptsNewWork, applicationIsActive {
            for (episode, record) in zip(artworkItems, records) {
                pinArtworkIfAvailable(for: episode, record: record)
            }
        }
        await reload()
        return records
    }

    func artworkURL(for record: DownloadedMediaRecord) -> URL? {
        artworkURL(for: record, role: .landscape)
    }

    func artworkURL(for record: DownloadedMediaRecord, role: PinnedMediaSnapshot.ArtworkRole) -> URL? {
        guard let entry = artworkFiles[record.identityKey], entry.matches(record) else { return nil }
        return switch role {
        case .landscape: entry.url
        case .poster: entry.posterURL
        case .logo: entry.logoURL
        }
    }

    func detailItem(for record: DownloadedMediaRecord) -> MediaItem? {
        let accountID = record.snapshot.sourceAccountID
            ?? record.managedHTTPSource?.accountID
            ?? record.directShareSource?.accountID
        let itemID = record.snapshot.sourceItemID
            ?? record.managedHTTPSource?.itemID
            ?? accountScopedItemID(from: record.identity)
        guard let accountID, let itemID else { return nil }
        var item = MediaItem(
            id: itemID,
            title: record.snapshot.title,
            kind: record.snapshot.kind,
            overview: record.snapshot.overview,
            parentTitle: record.snapshot.seriesTitle,
            seasonNumber: record.snapshot.seasonNumber,
            episodeNumber: record.snapshot.episodeNumber,
            productionYear: record.snapshot.year,
            officialRating: record.snapshot.officialRating,
            genres: record.snapshot.genres ?? [],
            seriesID: record.snapshot.seriesID,
            seasonID: record.snapshot.seasonID,
            runtime: record.snapshot.runtime,
            resumePosition: record.snapshot.resumePosition,
            isPlayed: record.snapshot.isPlayed ?? false,
            posterURL: record.snapshot.kind == .episode
                ? artworkURL(for: record) : artworkURL(for: record, role: .poster) ?? artworkURL(for: record),
            seriesPosterURL: record.snapshot.kind == .episode ? artworkURL(for: record, role: .poster) : nil,
            backdropURL: artworkURL(for: record),
            logoURL: artworkURL(for: record, role: .logo),
            providerIDs: record.snapshot.providerIDs,
            allowsTitleBasedMetadataMatching: !OfflineMode.shared.isEnabled,
            sourceAccountID: accountID,
            libraryID: record.snapshot.libraryID
        )
        if let versionID = record.versionID {
            item.versions = [.init(
                id: versionID, name: record.versionLabel,
                sourceItemID: itemID, sourceAccountID: accountID, providerMediaSourceID: versionID
            )]
            item.selectedVersionID = versionID
        }
        return trackerWatchHistory()?.project(item) ?? item
    }

    /// A playback-ready item reconstructed from a downloaded record, enriched
    /// with the series/season/episode context captured at download time so the
    /// offline player can order episodes and show "S1 · E5"-style metadata. The
    /// reconstructed identity (`id` + account) matches what the offline resolver
    /// keys the pinned file by, so it plays straight from disk.
    func playbackItem(for record: DownloadedMediaRecord) -> MediaItem? {
        guard var item = detailItem(for: record) else { return nil }
        item.parentTitle = record.snapshot.seriesTitle
        item.seriesID = record.snapshot.seriesID
        item.seasonNumber = record.snapshot.seasonNumber
        item.episodeNumber = record.snapshot.episodeNumber
        item.providerIDs = record.snapshot.providerIDs
        return item
    }

    /// Finds the downloaded record that a live/reconstructed item refers to,
    /// matching on the portable source id + account captured in the snapshot.
    func downloadedRecord(matching item: MediaItem) -> DownloadedMediaRecord? {
        let candidates = OfflineMode.shared.isEnabled ? playableRecords : records
        return candidates.first { record in
            guard let sourceItemID = record.snapshot.sourceItemID,
                  sourceItemID == item.id else {
                return false
            }
            guard let account = item.sourceAccountID else { return true }
            return record.snapshot.sourceAccountID == nil
                || record.snapshot.sourceAccountID == account
        }
    }

    /// Previous/next **completed** downloaded episodes of the same show as
    /// `item`, in season/episode order — the basis for fully offline
    /// "watch the whole show" autoplay. Returns `nil` when `item` isn't a
    /// downloaded episode, so online playback keeps its provider-based neighbors.
    func offlineNeighborItems(
        for item: MediaItem
    ) -> (previous: MediaItem?, next: MediaItem?)? {
        guard let record = downloadedRecord(matching: item),
              record.snapshot.kind == .episode else {
            return nil
        }
        let ordered = orderedSeriesEpisodes(containing: record)
        guard ordered.count > 1,
              let index = ordered.firstIndex(where: {
                  $0.identityKey == record.identityKey
              }) else {
            return (nil, nil)
        }
        let previous = index > 0
            ? playbackItem(for: ordered[index - 1])
            : nil
        let next = index < ordered.count - 1
            ? playbackItem(for: ordered[index + 1])
            : nil
        return (previous, next)
    }

    /// The completed, playable episodes of the show that `record` belongs to,
    /// ordered by season then episode (reusing the grouped library ordering).
    private func orderedSeriesEpisodes(
        containing record: DownloadedMediaRecord
    ) -> [DownloadedMediaRecord] {
        let visibleLibrary = OfflineMode.shared.isEnabled ? offlineLibrary : library
        guard let show = visibleLibrary.shows.first(where: { show in
            show.records.contains { $0.identityKey == record.identityKey }
        }) else {
            return []
        }
        return show.records.filter { $0.status == .completed && recordIsAuthorized($0) }
    }

    private func makeRequest(
        item: MediaItem,
        provider: any MediaProvider,
        groupID: String?,
        batchID: String? = nil,
        batchKind: DownloadBatchKind? = nil,
        batchTitle: String? = nil,
        batchExpectedCount: Int? = nil,
        requestedQuality: DownloadQuality? = nil
    ) async throws -> DownloadRequest {
        guard !item.opensExternalSource else {
            throw PlozziOSDownloadError.unavailable("External links cannot be downloaded.")
        }
        guard let identity = DownloadMediaIdentity.requestIdentity(
            for: item, existingRecords: records
        ) else {
            throw PlozziOSDownloadError.unavailable(
                "This item does not have a stable offline identity."
            )
        }
        if let silo = provider as? SiloProvider {
            let quality = requestedQuality ?? policy.quality
            let preset = try SiloOfflineDownload.preset(quality)
            let capability = try await silo.downloadCapability()
            guard capability.quality_presets.contains(preset.name) else {
                throw PlozziOSDownloadError.nativeServer("This Silo account cannot prepare the selected download quality.")
            }
            let detail = try await silo.item(id: item.id)
            let selected = item.selectedVersionID.flatMap { id in detail.versions.first { $0.id == id } }
                ?? detail.versions.first
            guard let selected, item.selectedVersionID == nil || selected.id == item.selectedVersionID else {
                throw AppError.notFound
            }
            return DownloadRequest.managedHTTP(
                identity: identity,
                source: ManagedHTTPDownloadSource(
                    provider: .silo, accountID: silo.accountID, itemID: item.id, mediaSourceID: selected.id,
                    quality: quality,
                    includesAllAudioTracks: quality != .original,
                    preferredAudioLanguages: preferredAudioLanguages(item)),
                snapshot: snapshot(for: detail.taggingSource(item.sourceAccountID ?? silo.accountID)),
                versionID: selected.id, versionLabel: selected.displayLabel,
                groupID: groupID, batchID: batchID, batchKind: batchKind,
                batchTitle: batchTitle, batchExpectedCount: batchExpectedCount,
                expectedBytes: quality == .original ? selected.sizeBytes : nil,
                fileExtension: quality == .original ? selected.container : "mp4", quality: quality)
        }
        let playback = try await provider.playbackInfo(
            for: item.id,
            mediaSourceID: item.selectedVersionID,
            forceTranscode: false
        )
        // Scope the download to the version being downloaded so a title's 4K and
        // 1080p copies are separate records — and so playback can tell which one
        // is actually on disk instead of playing whichever exists.
        let versionID = item.selectedVersionID
        let versionLabel = item.versions
            .first { $0.id == versionID }?
            .displayLabel
        let request: DownloadRequest
        let quality = requestedQuality ?? policy.quality
        switch playback.downloadableOriginalSource {
        case .networkFile(let locator):
            guard quality == .original else {
                throw PlozziOSDownloadError.unavailable(
                    "Network shares support Original quality only."
                )
            }
            request = DownloadRequest.directShare(
                identity: identity,
                locator: locator,
                snapshot: snapshot(for: item),
                versionID: versionID,
                versionLabel: versionLabel,
                groupID: groupID,
                batchID: batchID,
                batchKind: batchKind,
                batchTitle: batchTitle,
                batchExpectedCount: batchExpectedCount,
                expectedBytes: locator.representation.size,
                quality: .original
            )
        case .authenticatedHTTP(let locator):
            guard locator.deliveryMode == .directFile,
                  let accountID = item.sourceAccountID,
                  let kind = providerKind(accountID),
                  kind != .mediaShare else {
                throw PlozziOSDownloadError.unavailable(
                    "This server did not provide a downloadable original file."
                )
            }
            if quality != .original {
                _ = try await confirmReducedQualitySupport(
                    for: item,
                    provider: provider
                )
            }
            let source = ManagedHTTPDownloadSource(
                provider: kind,
                accountID: accountID,
                itemID: item.id,
                mediaSourceID: locator.mediaSourceID ?? item.selectedVersionID,
                quality: quality,
                includesAllAudioTracks: quality != .original
                    && (kind == .plex || (kind == .emby && !playback.audioTracks.isEmpty)),
                preferredAudioLanguages: preferredAudioLanguages(item)
            )
            if policy.maximumBytesPerSecond != nil, source.requiresUncappedRenditionTransfer {
                throw PlozziOSDownloadError.unavailable(
                    "This converted download cannot be speed-limited. Choose Original or set Download Speed to Full Speed."
                )
            }
            let fileExtension = playback.sourceFileName.map {
                ($0 as NSString).pathExtension
            }
            request = DownloadRequest.managedHTTP(
                identity: identity,
                source: source,
                snapshot: snapshot(for: item),
                versionID: versionID,
                versionLabel: versionLabel,
                groupID: groupID,
                batchID: batchID,
                batchKind: batchKind,
                batchTitle: batchTitle,
                batchExpectedCount: batchExpectedCount,
                expectedBytes: quality == .original
                    ? playback.sourceMetadata?.fileSizeBytes
                    : Self.estimatedRenditionBytes(
                        runtime: item.runtime,
                        quality: quality
                    ),
                fileExtension: quality == .original
                    ? fileExtension
                    : (source.requiresUncappedRenditionTransfer ? "movpkg" : "mp4"),
                quality: quality
            )
        case .publicURL, .networkDisc, .dlnaResource, nil:
            throw PlozziOSDownloadError.unavailable(
                "This playback source cannot be downloaded for offline use."
            )
        }
        return request
    }

    private func confirmReducedQualitySupport(
        for item: MediaItem,
        provider: any MediaProvider
    ) async throws -> Bool {
        if let silo = provider as? SiloProvider {
            let capability = try await silo.downloadCapability()
            let supported = capability.quality_presets.contains { $0 != "original" }
            if let id = item.sourceAccountID {
                renditionCapabilities[id] = RenditionCapability(isSupported: supported, checkedAt: Date())
            }
            return supported
        }
        guard let accountID = item.sourceAccountID,
              [.plex, .jellyfin, .emby].contains(provider.kind) else {
            throw PlozziOSDownloadError.unavailable(
                "This source supports Original quality only."
            )
        }
        if let capability = freshRenditionCapability(for: accountID) {
            guard capability.isSupported else {
                throw PlozziOSDownloadError.unavailable(
                    "This account cannot create reduced-quality downloads."
                )
            }
            return true
        }
        if let task = renditionCapabilityTasks[accountID] {
            let isSupported = try await task.value
            guard isSupported else {
                throw PlozziOSDownloadError.unavailable(
                    "This account cannot create reduced-quality downloads."
                )
            }
            return true
        }

        let mediaSourceID = item.selectedVersionID
        let task = Task {
            let playback = try await provider.playbackInfo(
                for: item.id,
                mediaSourceID: mediaSourceID,
                forceTranscode: true
            )
            return playback.isTranscoding
                || playback.deliveryMode == .transcode
        }
        renditionCapabilityTasks[accountID] = task
        defer { renditionCapabilityTasks[accountID] = nil }

        do {
            let isSupported = try await task.value
            storeRenditionCapability(
                isSupported,
                accountID: accountID
            )
            guard isSupported else {
                throw PlozziOSDownloadError.unavailable(
                    "This account cannot create reduced-quality downloads."
                )
            }
            return true
        } catch let error as AppError where !error.isTransportFailure {
            storeRenditionCapability(false, accountID: accountID)
            throw PlozziOSDownloadError.unavailable(
                "This account cannot create reduced-quality downloads."
            )
        }
    }

    private func freshRenditionCapability(
        for accountID: String
    ) -> RenditionCapability? {
        guard let capability = renditionCapabilities[accountID] else {
            return nil
        }
        let lifetime: TimeInterval = capability.isSupported
            ? 24 * 60 * 60
            : 5 * 60
        guard Date().timeIntervalSince(capability.checkedAt) < lifetime else {
            return nil
        }
        return capability
    }

    private func storeRenditionCapability(
        _ isSupported: Bool,
        accountID: String
    ) {
        renditionCapabilities[accountID] = RenditionCapability(
            isSupported: isSupported,
            checkedAt: Date()
        )
        if let data = try? JSONEncoder().encode(renditionCapabilities) {
            defaults?.set(data, forKey: renditionCapabilitiesKey)
        }
    }

    /// Capture another supplied image before giving up on a new download.
    /// This does not change detail-page backdrop selection or existing files.
    static func artworkReferences(
        for item: MediaItem, policy: ArtworkPresentationPolicy
    ) -> [ArtworkReference] {
        PlozziOSDownloadArtwork.references(for: item, policy: policy)
    }

    static func artworkPlacements(for item: MediaItem) -> [ArtworkPlacement] {
        PlozziOSDownloadArtwork.placements(for: item)
    }

    static func artworkLookup(for item: MediaItem, router: ArtworkRouter = .shared) async -> URL? {
        await PlozziOSDownloadArtwork.lookup(for: item, router: router)
    }

    private func pinArtworkIfAvailable(
        for item: MediaItem? = nil,
        record: DownloadedMediaRecord
    ) {
        let needsMetadataRepair = sourceUserID != nil && record.snapshot.sourceUserID == nil
        guard acceptsNewWork, applicationIsActive, !OfflineMode.shared.isEnabled,
              artworkNetworkConditions?.isSatisfied == true,
              artworkTasks[record.identityKey] == nil,
              artworkRetryAfter[record.identityKey, default: .distantPast] <= Date(),
              needsMetadataRepair || (
                artworkNetworkConditions.map(policy.allows) == true
                    && (!verifiedArtwork.contains(record.identityKey)
                        || artworkURL(for: record) == nil || artworkURL(for: record, role: .poster) == nil)
              ) else {
            return
        }
        let artworkPolicy = artworkPolicy()
        let taskID = UUID()
        let task = Task { @MainActor [weak self] in
            _ = await ArtworkSession.warmLimiter.runUnlessCancelled { [weak self] in
                guard let self else { return }
                await self.pinArtwork(initialItem: item, record: record, artworkPolicy: artworkPolicy)
            }
            self?.artworkTaskFinished(
                identityKey: record.identityKey,
                taskID: taskID
            )
        }
        artworkTasks[record.identityKey] = ArtworkTask(id: taskID, task: task)
    }

    private func pinArtwork(
        initialItem: MediaItem?,
        record: DownloadedMediaRecord,
        artworkPolicy: ArtworkPresentationPolicy
    ) async {
        guard let storage, let registry else { return }
        let identityKey = record.identityKey
        do {
            try Task.checkCancellation()
            if record.snapshot.sourceUserID == nil,
               let accountID = record.snapshot.sourceAccountID
                    ?? record.managedHTTPSource?.accountID ?? record.directShareSource?.accountID,
               let userID = sourceUserID?(accountID),
               let refreshed = try await resolveArtworkItem(record) {
                try Task.checkCancellation()
                guard acceptsNewWork, !OfflineMode.shared.isEnabled, sourceUserID?(accountID) == userID else {
                    throw CancellationError()
                }
                var snapshot = PinnedMediaSnapshot(item: refreshed, sourceUserID: userID)
                snapshot.sourceAccountID = accountID
                try await registry.enrichSnapshot(
                    identityKey: identityKey, expectedCreatedAt: record.createdAt, snapshot: snapshot
                )
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled {
                artworkRetryAfter[identityKey] = Date().addingTimeInterval(60)
                PlozzLog.networking.error("Download metadata could not be repaired; artwork repair will retry while active")
            }
            return
        }

        let roles = PinnedMediaSnapshot.ArtworkRole.allCases
        let localURLs = roles.map { artworkURL(for: record, role: $0) }
        var resolvedItem = initialItem
        var complete = true
        for (role, localURL) in zip(roles, localURLs) {
            var unattachedFile: URL?
            do {
                try Task.checkCancellation()
                if let localURL, await PlozziOSDownloadArtwork.isValidFile(at: localURL) { continue }
                guard acceptsNewWork, applicationIsActive, !OfflineMode.shared.isEnabled,
                      artworkNetworkConditions.map(policy.allows) == true,
                      let current = await registry.record(forKey: identityKey),
                      current.createdAt == record.createdAt, recordIsAuthorized(current) else { return }
                let load = switch role {
                case .landscape: loadArtwork
                case .poster: loadPosterArtwork
                case .logo: loadLogoArtwork
                }
                let data: Data
                if let item = resolvedItem {
                    do {
                        data = try await load(item, artworkPolicy)
                    } catch {
                        try Task.checkCancellation()
                        guard let refreshed = try await resolveArtworkItem(current),
                              refreshed != item else { throw error }
                        resolvedItem = refreshed
                        data = try await load(refreshed, artworkPolicy)
                    }
                } else {
                    guard let item = try await resolveArtworkItem(current) else {
                        throw PlozziOSDownloadArtwork.Failure.unavailable
                    }
                    resolvedItem = item
                    data = try await load(item, artworkPolicy)
                }
                try Task.checkCancellation()
                guard acceptsNewWork, applicationIsActive, !OfflineMode.shared.isEnabled,
                      recordIsAuthorized(current), artworkNetworkConditions.map(policy.allows) == true else {
                    throw CancellationError()
                }
                let url = try await artworkIndex.write(data, for: record, role: role, storage: storage)
                unattachedFile = url
                try Task.checkCancellation()
                guard acceptsNewWork, applicationIsActive, !OfflineMode.shared.isEnabled,
                      recordIsAuthorized(current), artworkNetworkConditions.map(policy.allows) == true else {
                    throw CancellationError()
                }
                guard try await registry.setArtworkFileName(
                    identityKey: identityKey, fileName: url.lastPathComponent, role: role,
                    expectedCreatedAt: record.createdAt
                ) else { throw CancellationError() }
                unattachedFile = nil
            } catch is CancellationError {
                if let unattachedFile { await artworkIndex.removeUnattachedFile(at: unattachedFile) }
                return
            } catch PlozziOSDownloadArtwork.Failure.unavailable where role == .logo {
                // A title need not have a wordmark. Recheck on the next active artwork refresh.
                continue
            } catch {
                complete = false
                if let unattachedFile { await artworkIndex.removeUnattachedFile(at: unattachedFile) }
                if !Task.isCancelled {
                    PlozzLog.networking.error("Download artwork could not be pinned; repair will retry while active")
                }
            }
        }
        guard !Task.isCancelled else { return }
        if complete { verifiedArtwork.insert(identityKey) }
        artworkRetryAfter[identityKey] = complete ? nil : Date().addingTimeInterval(60)
        await reload()
    }

    private func cancelArtworkTasks() {
        let tasks = artworkTasks.values.map(\.task)
        artworkTasks.removeAll()
        tasks.forEach { $0.cancel() }
    }

    private func recordIsAuthorized(_ record: DownloadedMediaRecord) -> Bool {
        guard let sourceUserID else { return true }
        guard let accountID = record.snapshot.sourceAccountID
                ?? record.managedHTTPSource?.accountID ?? record.directShareSource?.accountID,
              let userID = sourceUserID(accountID) else { return false }
        return record.snapshot.sourceUserID == userID
    }

    private func snapshot(for item: MediaItem) -> PinnedMediaSnapshot {
        PinnedMediaSnapshot(item: item, sourceUserID: item.sourceAccountID.flatMap { sourceUserID?($0) })
    }

    func applyWatchMutation(_ mutation: WatchMutation) async {
        guard let registry, !mutation.targets.isEmpty else { return }
        guard let scope = mutation.serverScope, scope.profileID == profileID else {
            PlozzLog.app.info("Downloaded progress ignored for an incompatible profile")
            return
        }
        do {
            for target in mutation.effectiveOptimisticTargets {
                guard trackerWatchHistory()?.enabled != true else { return }
                guard let viewer = scope.accounts.first(where: { $0.accountID == target.accountID })?.downloadUserID
                else { continue }
                try await registry.updatePlayback(
                    accountID: target.accountID, itemID: target.itemID,
                    resumePosition: mutation.resumePosition, played: mutation.played,
                    clearResume: mutation.clearResume, sourceUserID: viewer
                )
            }
        } catch {
            PlozzLog.app.error("Could not save downloaded playback progress")
        }
    }

    private func artworkTaskFinished(
        identityKey: String,
        taskID: UUID
    ) {
        guard artworkTasks[identityKey]?.id == taskID else { return }
        artworkTasks[identityKey] = nil
    }

    private func accountScopedItemID(
        from identity: MediaIdentity
    ) -> String? {
        guard case let .external(source, value) = identity,
              source.hasPrefix(DownloadMediaIdentity.accountSourcePrefix) else {
            return nil
        }
        return value
    }

    func pause(_ record: DownloadedMediaRecord) async {
        await queue?.pause(identityKey: record.identityKey)
        await reload()
    }

    func resume(_ record: DownloadedMediaRecord) async {
        await resumeWithoutReload(record)
        await reload()
    }

    func refreshSubtitles(_ record: DownloadedMediaRecord) async {
        guard acceptsNewWork, applicationIsActive, recordIsAuthorized(record),
              record.status == .completed, let queue,
              subtitleState.refreshing.insert(record.identityKey).inserted else { return }
        defer { subtitleState.refreshing.remove(record.identityKey) }
        do {
            guard !OfflineMode.shared.isEnabled else { throw OfflineModeError.networkUnavailable }
            try await queue.retrySubtitles(identityKey: record.identityKey)
            let updated = await registry?.record(forKey: record.identityKey)
            await reload()
            guard acceptsNewWork, applicationIsActive, recordIsAuthorized(record), !Task.isCancelled,
                  let updated,
                  updated.createdAt == record.createdAt else { return }
            if updated.subtitleStatus == .unavailable {
                await presentPendingSubtitleWarning()
            } else {
                statusPresenter?.present(icon: "captions.bubble", text: "Subtitles updated.")
            }
        } catch is CancellationError {
            return
        } catch {
            guard acceptsNewWork, applicationIsActive, recordIsAuthorized(record) else { return }
            statusPresenter?.present(icon: "exclamationmark.triangle", text: "Subtitles couldn't be updated. Check your connection and download settings.")
        }
    }

    private func presentPendingSubtitleWarning() async {
        guard acceptsNewWork, applicationIsActive, !subtitleState.presentingWarning,
              let registry, let presenter = statusPresenter else { return }
        subtitleState.presentingWarning = true
        defer { subtitleState.presentingWarning = false }
        let pending = await registry.all()
        guard acceptsNewWork, applicationIsActive, !Task.isCancelled,
              let record = pending.filter({
                  $0.status == .completed && $0.subtitleStatus == .unavailable
                      && $0.subtitleWarningID != nil && recordIsAuthorized($0)
              }).min(by: { $0.updatedAt < $1.updatedAt }),
              let warningID = record.subtitleWarningID else { return }
        if presenter.message != nil {
            observeSubtitleWarningDismissal(presenter)
            return
        }
        presenter.present(
            icon: "exclamationmark.triangle",
            text: "\(record.snapshot.title): Some subtitles couldn't be saved. You can retry from Downloads."
        )
        observeSubtitleWarningDismissal(presenter)
        do {
            try await registry.acknowledgeSubtitleWarning(identityKey: record.identityKey, warningID: warningID)
        } catch {
            PlozzLog.networking.error("Download subtitle warning acknowledgement could not be saved")
        }
    }

    private func observeSubtitleWarningDismissal(_ presenter: TransientStatusPresenter) {
        guard !subtitleState.observingToast else { return }
        subtitleState.observingToast = true
        withObservationTracking {
            _ = presenter.message
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.subtitleState.observingToast = false
                await self.presentPendingSubtitleWarning()
            }
        }
    }

    private func resumeWithoutReload(_ record: DownloadedMediaRecord) async {
        guard !OfflineMode.shared.isEnabled else { return }
        await downloadActivity?.waitForExpiration()
        guard acceptsNewWork, applicationIsActive else { return }
        downloadActivity?.allowRetry()
        requestDownloadNotificationPermission()
        if mustRemainPausedForSpeedLimit(record) {
            await queue?.pause(
                identityKey: record.identityKey,
                reason: .speedLimitPolicy
            )
            return
        }
        if record.status == .failed,
           requiresFreshRetry(record),
           let request = retryRequest(for: record) {
            do {
                _ = try await queue?.restartFailed(request)
                return
            } catch {
                try? await registry?.setStatus(
                    identityKey: record.identityKey,
                    .failed,
                    failureReason: error.localizedDescription
                )
                return
            }
        }
        await queue?.resume(identityKey: record.identityKey)
    }

    private func requiresFreshRetry(_ record: DownloadedMediaRecord) -> Bool {
        record.quality != .original
            && record.managedHTTPSource?.provider == .plex
    }

    private func retryRequest(
        for record: DownloadedMediaRecord
    ) -> DownloadRequest? {
        var managedSource = record.managedHTTPSource
        if record.sourceKind == .managedHTTP, managedSource == nil {
            guard let accountID = record.snapshot.sourceAccountID,
                  let itemID = record.snapshot.sourceItemID,
                  let kind = providerKind(accountID),
                  kind != .mediaShare else {
                return nil
            }
            managedSource = ManagedHTTPDownloadSource(
                provider: kind,
                accountID: accountID,
                itemID: itemID,
                mediaSourceID: record.versionID,
                quality: record.quality
            )
        }
        if record.quality != .original,
           let source = managedSource,
           source.provider == .plex {
            managedSource = ManagedHTTPDownloadSource(
                provider: source.provider,
                accountID: source.accountID,
                itemID: source.itemID,
                mediaSourceID: source.mediaSourceID,
                quality: source.quality,
                includesAllAudioTracks: source.includesAllAudioTracks,
                includesTextSubtitleTracks: source.includesTextSubtitleTracks,
                preferredAudioLanguages:
                    source.preferredAudioLanguages
            )
        }

        let fileExtension: String?
        if record.quality != .original,
           managedSource?.provider == .plex {
            fileExtension = "mp4"
        } else {
            let pathExtension = (
                record.localFileName as NSString
            ).pathExtension
            fileExtension = pathExtension.isEmpty ? nil : pathExtension
        }
        return DownloadRequest(
            identity: record.identity,
            versionID: record.versionID,
            versionLabel: record.versionLabel,
            groupID: record.groupID,
            batchID: record.batchID,
            batchKind: record.batchKind,
            batchTitle: record.batchTitle,
            batchExpectedCount: record.batchExpectedCount,
            expectedBytes: record.quality == .original
                ? record.totalBytes
                : Self.estimatedRenditionBytes(
                    runtime: record.snapshot.runtime,
                    quality: record.quality
                ),
            sourceKind: record.sourceKind,
            quality: record.quality,
            directShareSource: record.directShareSource,
            managedHTTPSource: managedSource,
            contentType: record.contentType,
            fileExtension: fileExtension,
            snapshot: record.snapshot
        )
    }

    static func estimatedRenditionBytes(
        runtime: TimeInterval?,
        quality: DownloadQuality
    ) -> Int64? {
        guard let runtime, runtime > 0,
              case .constrained(let constraint) = quality else {
            return nil
        }
        let audioAndContainerBitsPerSecond = 256_000.0
        let estimatedBits = runtime
            * (Double(constraint.maximumVideoBitrateBps) + audioAndContainerBitsPerSecond)
        return Int64((estimatedBits / 8).rounded(.up))
    }

    private static func invalidateLegacyPlexRenditions(
        in registry: DownloadedMediaRegistry
    ) async {
        for record in await registry.all()
        where record.status == .completed
            && record.quality != .original
            && record.managedHTTPSource?.provider == .plex
            && record.localFileName.lowercased().hasSuffix(".mkv") {
            try? await registry.setStatus(
                identityKey: record.identityKey,
                .failed,
                failureReason: "This older Plex rendition may be incomplete. Resume to download a verified copy."
            )
        }
    }

    func pause(_ records: [DownloadedMediaRecord]) async {
        for record in records where record.status != .completed {
            await queue?.pause(identityKey: record.identityKey)
        }
        await reload()
    }

    func resume(_ records: [DownloadedMediaRecord]) async {
        for record in records where record.status == .paused || record.status == .failed {
            await resumeWithoutReload(record)
        }
        await reload()
    }

    func pauseBatch(_ batchID: String) async {
        await queue?.pause(batchID: batchID)
        await reload()
    }

    func resumeBatch(_ batchID: String) async {
        for record in records
        where record.batchID == batchID
            && (record.status == .paused || record.status == .failed) {
            await resumeWithoutReload(record)
        }
        await reload()
    }

    func remove(_ record: DownloadedMediaRecord) async {
        try? await queue?.cancelAndRemove(identityKey: record.identityKey)
        await reload()
    }

    /// Total bytes stored across completed and in-flight downloads.
    var totalBytesDownloaded: Int64 {
        records.reduce(0) { $0 + $1.bytesDownloaded }
    }

    /// Records with a transfer still in progress, queued, or paused.
    var activeTransfers: [DownloadedMediaRecord] {
        records.filter {
            $0.status == .downloading
                || $0.status == .queued
                || $0.status == .preparing
                || $0.status == .paused
        }
    }

    var hasActiveTransfers: Bool { !activeTransfers.isEmpty }

    var remainingActiveBytes: Int64? {
        guard activeTransfers.allSatisfy({ $0.status == .downloading }) else {
            return nil
        }
        let known = activeTransfers.compactMap { record -> Int64? in
            guard let total = record.totalBytes, total > 0 else { return nil }
            return max(0, total - record.bytesDownloaded)
        }
        guard known.count == activeTransfers.count else { return nil }
        return known.reduce(0, +)
    }

    var aggregateETA: TimeInterval? {
        guard aggregateBytesPerSecond > 0,
              let remainingActiveBytes else {
            return nil
        }
        return TimeInterval(remainingActiveBytes)
            / TimeInterval(aggregateBytesPerSecond)
    }

    var activeLimitDescription: LocalizedStringResource {
        if let limit = maximumDownloadMegabitsPerSecond {
            return "\(limit.formatted()) Mbps limit"
        }
        return "No speed limit"
    }

    func transferMetrics(
        for record: DownloadedMediaRecord
    ) -> TransferMetrics? {
        transferMetricsByKey[record.identityKey]
    }

    /// Removes many records as a single unit (a whole season, a whole show, or
    /// everything), cancelling any in-flight transfer, then reloads once.
    func remove(_ toRemove: [DownloadedMediaRecord]) async {
        guard let queue, !toRemove.isEmpty else { return }
        for record in toRemove {
            try? await queue.cancelAndRemove(identityKey: record.identityKey)
        }
        await reload()
    }

    /// Cancels and deletes every download for this profile.
    func removeAll() async {
        await remove(records)
    }

    /// Cancels every in-flight/queued/paused transfer, leaving completed
    /// downloads in place.
    func cancelActiveTransfers() async {
        await remove(activeTransfers)
    }

    /// Pauses every actively transferring or queued download.
    func pauseAllActive() async {
        guard let queue else { return }
        for record in records
        where record.status == .downloading
            || record.status == .preparing
            || record.status == .queued {
            await queue.pause(identityKey: record.identityKey)
        }
        await reload()
    }

    /// Resumes every paused or failed download.
    func resumeAllPaused() async {
        guard queue != nil else { return }
        for record in records
        where record.status == .paused || record.status == .failed {
            await resumeWithoutReload(record)
        }
        await reload()
    }

    func setApplicationActive(_ isActive: Bool) async {
        await setApplicationActive(
            isActive,
            revision: applicationActivityRevision &+ 1
        )
    }

    func setApplicationActive(
        _ isActive: Bool,
        revision: UInt64
    ) async {
        guard revision > applicationActivityRevision
                || (revision == applicationActivityRevision
                    && isActive == applicationIsActive) else {
            return
        }
        if revision > applicationActivityRevision {
            applicationActivityRevision = revision
        }
        if isActive, !applicationIsActive { downloadActivity?.allowRetry() }
        applicationIsActive = isActive
        if OfflineMode.shared.isEnabled {
            await suspendForOfflineMode()
            return
        }
        if !isActive {
            cancelArtworkTasks()
        } else {
            verifiedArtwork.removeAll()
            artworkRetryAfter.removeAll()
            artworkNeedsRefresh = true
            artworkRefreshRevision &+= 1
        }
        guard acceptsNewWork else { return }
        guard let queue else { return }
        applicationActivityGeneration += 1
        let generation = applicationActivityGeneration
        applyingActivityPolicy = true
        defer {
            if applicationTransitionIsCurrent(generation) {
                applyingActivityPolicy = false
                downloadActivity?.update(records: records, bytesPerSecond: aggregateBytesPerSecond)
            }
        }
        await queue.setApplicationActive(isActive, revision: revision)
        guard applicationTransitionIsCurrent(generation) else { return }
        if isActive {
            await queue.updatePolicy(policy, applicationRevision: revision)
            guard applicationTransitionIsCurrent(generation) else { return }
        }
        let currentRecords = await registry?.all() ?? records
        guard applicationTransitionIsCurrent(generation) else { return }
        if isActive {
            if currentRecords.contains(where: { $0.status.isActive }) {
                requestDownloadNotificationPermission()
            }
            if isUsingUncappedBackgroundPolicy {
                for record in currentRecords
                where record.sourceKind == .managedHTTP
                    && record.status.isActive {
                    guard applicationTransitionIsCurrent(generation) else {
                        return
                    }
                    await queue.pause(
                        identityKey: record.identityKey,
                        reason: .backgroundPolicy,
                        applicationRevision: revision
                    )
                    await queue.discardPersistentWork(
                        identityKey: record.identityKey
                    )
                }
                guard applicationTransitionIsCurrent(generation) else { return }
                await queue.updatePolicy(policy, applicationRevision: revision)
                guard applicationTransitionIsCurrent(generation) else { return }
                await enforceSpeedLimitPausePolicy()
                guard applicationTransitionIsCurrent(generation) else { return }
                await queue.resumePaused(reason: .backgroundPolicy, applicationRevision: revision)
                guard applicationTransitionIsCurrent(generation) else { return }
                isUsingUncappedBackgroundPolicy = false
                defaults?.set(false, forKey: uncappedBackgroundPolicyKey)
            }
            guard applicationTransitionIsCurrent(generation) else { return }
            await enforceSpeedLimitPausePolicy()
            guard applicationTransitionIsCurrent(generation) else { return }
            await queue.reevaluateNetworkConditions()
            guard applicationTransitionIsCurrent(generation) else { return }
            if policy.maximumBytesPerSecond == nil {
                await queue.resumePaused(reason: .speedLimitPolicy, applicationRevision: revision)
                guard applicationTransitionIsCurrent(generation) else { return }
            }
            await queue.resumeInterrupted(applicationRevision: revision)
            guard applicationTransitionIsCurrent(generation) else { return }
            await queue.resumePaused(reason: .inactiveProfile, applicationRevision: revision)
            guard applicationTransitionIsCurrent(generation) else { return }
            await queue.resumePaused(reason: .directShareBackground, applicationRevision: revision)
            guard applicationTransitionIsCurrent(generation) else { return }
            await queue.resumePaused(reason: .backgroundPolicy, applicationRevision: revision)
            guard applicationTransitionIsCurrent(generation) else { return }
            await reload()
            if acceptsNewWork, applicationIsActive {
                await downloadActivity?.start(records: records)
            }
            return
        }

        if policy.maximumBytesPerSecond != nil,
           policy.cappedBackgroundBehavior == .continueAtFullSpeed {
            isUsingUncappedBackgroundPolicy = true
            defaults?.set(true, forKey: uncappedBackgroundPolicyKey)
            var backgroundPolicy = policy
            backgroundPolicy.maximumBytesPerSecond = nil
            for record in currentRecords
            where record.sourceKind == .managedHTTP
                && record.status.isActive {
                guard applicationTransitionIsCurrent(generation) else {
                    return
                }
                await queue.pause(
                    identityKey: record.identityKey,
                    reason: .backgroundPolicy,
                    applicationRevision: revision
                )
                await queue.discardPersistentWork(
                    identityKey: record.identityKey
                )
            }
            guard applicationTransitionIsCurrent(generation) else { return }
            await queue.updatePolicy(backgroundPolicy, applicationRevision: revision)
            guard applicationTransitionIsCurrent(generation) else { return }
            await queue.resumePaused(reason: .backgroundPolicy, applicationRevision: revision)
            guard applicationTransitionIsCurrent(generation) else { return }
        }

        for record in currentRecords where record.status.isActive {
            guard applicationTransitionIsCurrent(generation) else { return }
            switch record.sourceKind {
            case .directShare:
                if downloadActivity?.hasExecutionLease != true {
                    await queue.pause(
                        identityKey: record.identityKey,
                        reason: .directShareBackground,
                        applicationRevision: revision
                    )
                } else if policy.maximumBytesPerSecond != nil,
                          policy.cappedBackgroundBehavior == .pause {
                    await queue.pause(
                        identityKey: record.identityKey,
                        reason: .backgroundPolicy,
                        applicationRevision: revision
                    )
                }
            case .managedHTTP
                where policy.maximumBytesPerSecond != nil
                    && policy.cappedBackgroundBehavior == .pause:
                await queue.pause(
                    identityKey: record.identityKey,
                    reason: .backgroundPolicy,
                    applicationRevision: revision
                )
            case .managedHTTP:
                break
            }
        }
        guard applicationTransitionIsCurrent(generation) else { return }
        await reload()
    }

    private func applyNetworkConditionsIfActive(
        _ conditions: DownloadNetworkConditions
    ) async {
        artworkNetworkConditions = conditions
        if !policy.allows(conditions) {
            cancelArtworkTasks()
        }
        guard acceptsNewWork, applicationIsActive, !OfflineMode.shared.isEnabled, let queue else { return }
        let generation = applicationActivityGeneration
        await enforceSpeedLimitPausePolicy()
        guard applicationTransitionIsCurrent(generation),
              applicationIsActive else {
            return
        }
        await queue.networkConditionsDidChange(conditions)
        guard applicationTransitionIsCurrent(generation),
              applicationIsActive else {
            return
        }
        if policy.allows(conditions) {
            artworkRetryAfter.removeAll()
        }
        await reload()
    }

    private func applicationTransitionIsCurrent(_ generation: Int) -> Bool {
        !Task.isCancelled && generation == applicationActivityGeneration
    }

    private func mustRemainPausedForSpeedLimit(
        _ record: DownloadedMediaRecord
    ) -> Bool {
        policy.maximumBytesPerSecond != nil
            && record.managedHTTPSource?.requiresUncappedRenditionTransfer == true
    }

    private func enforceSpeedLimitPausePolicy() async {
        guard let queue, policy.maximumBytesPerSecond != nil else { return }
        for record in await registry?.all() ?? []
        where mustRemainPausedForSpeedLimit(record)
            && (record.status.isActive
                || record.pauseReason == .inactiveProfile
                || record.pauseReason == .networkPolicy
                || record.pauseReason == .backgroundPolicy
                || record.pauseReason == .directShareBackground) {
            await queue.pause(
                identityKey: record.identityKey,
                reason: .speedLimitPolicy
            )
        }
    }

    private func beginEnqueue() throws {
        try OfflineMode.shared.requireNetworkAccess()
        guard acceptsNewWork else {
            throw PlozziOSDownloadError.unavailable(
                "The active profile changed. Try the download again."
            )
        }
        guard applicationIsActive else {
            throw PlozziOSDownloadError.unavailable(
                "Plozz moved to the background. Try the download again."
            )
        }
    }

    private func ensureEnqueueMayPersist() throws {
        try OfflineMode.shared.requireNetworkAccess()
        guard acceptsNewWork else {
            throw PlozziOSDownloadError.unavailable(
                "The active profile changed. Try the download again."
            )
        }
        guard applicationIsActive else {
            throw PlozziOSDownloadError.unavailable(
                "Plozz moved to the background. Try the download again."
            )
        }
    }

    /// A lifecycle or profile transition can land while request construction or
    /// queue persistence is awaiting another actor. Records are persisted without
    /// starting transport, then activated only after current state is rechecked.
    private func activateEnqueued(
        _ records: [DownloadedMediaRecord],
        using queue: DownloadQueue
    ) async throws -> Bool {
        await downloadActivity?.waitForExpiration()
        downloadActivity?.allowRetry()
        if records.contains(where: { $0.status != .completed }) {
            requestDownloadNotificationPermission()
        }
        for record in records where record.status != .completed {
            guard acceptsNewWork, applicationIsActive else { break }
            await queue.resume(identityKey: record.identityKey)
        }

        guard acceptsNewWork else {
            for record in records where record.status != .completed {
                await queue.pause(
                    identityKey: record.identityKey,
                    reason: .inactiveProfile
                )
            }
            throw PlozziOSDownloadError.unavailable(
                "The active profile changed. Try the download again."
            )
        }
        guard applicationIsActive else {
            for record in records where record.status != .completed {
                await queue.pause(
                    identityKey: record.identityKey,
                    reason: backgroundPauseReason(for: record)
                )
            }
            return false
        }
        return true
    }

    private func backgroundPauseReason(
        for record: DownloadedMediaRecord
    ) -> DownloadPauseReason {
        record.sourceKind == .directShare && downloadActivity?.hasExecutionLease != true
            ? .directShareBackground
            : .backgroundPolicy
    }

    private func receive(_ event: DownloadProgressEvent) async {
        switch event {
        case .item(let record):
            if let previous = recordsByKey[record.identityKey],
               previous.createdAt == record.createdAt,
               previous.status == record.status,
               record.status == .downloading || record.status == .preparing {
                guard acceptsNewWork, progressReloadTask == nil else { return }
                // Network callbacks may arrive hundreds of times per second.
                // Publish the latest snapshot at most four times per second.
                progressReloadTask = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(for: .milliseconds(250))
                    } catch {
                        return
                    }
                    guard let self, !Task.isCancelled else { return }
                    self.progressReloadTask = nil
                    await self.reload()
                }
            } else {
                await reload()
            }
        case .removed:
            await reload()
        case .group, .global:
            break
        }
    }

    private func reload() async {
        progressReloadTask?.cancel()
        progressReloadTask = nil
        reloadGeneration += 1
        let generation = reloadGeneration
        let refreshed = (await registry?.all() ?? [])
            .sorted { $0.updatedAt > $1.updatedAt }
        guard acceptsNewWork, generation == reloadGeneration, !Task.isCancelled else { return }
        sampleTransferSpeed(refreshed)
        if HandoffDiagnostics.isEnabled {
            for record in refreshed where record.status == .failed {
                let previous = recordsByKey[record.identityKey]
                guard previous?.status != .failed
                    || previous?.failureReason != record.failureReason
                    || previous?.createdAt != record.createdAt else { continue }
                HandoffDiagnostics.emit(
                    "download FAILED key=\(HandoffDiagnostics.correlationID(record.identityKey))"
                        + " provider=\(record.managedHTTPSource?.provider.rawValue ?? "direct")"
                        + " original=\(record.quality == .original) bytes=\(record.bytesDownloaded)"
                        + " total=\(record.totalBytes.map(String.init) ?? "unknown")"
                        + " reason=\(HandoffDiagnostics.redactedDetail(record.failureReason ?? "unavailable"))"
                )
            }
        }
        if records != refreshed { records = refreshed }
        hasLoadedRecords = true
        await presentPendingSubtitleWarning()
        guard generation == reloadGeneration else { return }
        if let storage {
            let artworkRevision = artworkRefreshRevision
            let files: [String: PlozziOSDownloadArtworkIndex.Entry]
            do {
                files = try await artworkIndex.snapshot(
                    records: refreshed, storage: storage, refreshing: artworkNeedsRefresh
                )
            } catch {
                return
            }
            // Identical progress reloads can share a lookup, but a newer visit or record cannot.
            guard acceptsNewWork, !Task.isCancelled,
                  artworkRevision == artworkRefreshRevision, records == refreshed else { return }
            artworkFiles = files
            artworkNeedsRefresh = false
        }
        await downloadNotifications?.deliverPending()
        guard generation == reloadGeneration else { return }
        if !applyingActivityPolicy {
            downloadActivity?.update(records: refreshed, bytesPerSecond: aggregateBytesPerSecond)
            if acceptsNewWork, applicationIsActive, !OfflineMode.shared.isEnabled {
                await downloadActivity?.start(records: refreshed)
            }
        }
        guard generation == reloadGeneration else { return }
        verifiedArtwork.formIntersection(recordsByKey.keys)
        artworkRetryAfter = artworkRetryAfter.filter { recordsByKey[$0.key] != nil }
        for record in refreshed {
            pinArtworkIfAvailable(record: record)
        }
        if acceptsNewWork, !OfflineMode.shared.isEnabled, !drainingManagedRemovals, let registry, let managedRemoval,
           Date().timeIntervalSince(lastManagedRemovalAttempt) >= 60 {
            let pending = await registry.pendingManagedRemovals()
            let completions = await registry.pendingManagedCompletions()
            guard !pending.isEmpty || !completions.isEmpty else { return }
            drainingManagedRemovals = true
            lastManagedRemovalAttempt = Date()
            defer { drainingManagedRemovals = false }
            for source in pending {
                guard acceptsNewWork else { return }
                do {
                    try await managedRemoval(source)
                    try await registry.acknowledgeManagedRemoval(source)
                } catch {
                    PlozzLog.networking.error("Silo download removal remains queued for reconnection")
                }
            }
            if let managedCompletion {
                for record in completions {
                    guard acceptsNewWork else { return }
                    guard let source = record.managedHTTPSource else { continue }
                    do {
                        try await managedCompletion(source, record.updatedAt)
                        try await registry.acknowledgeManagedCompletion(identityKey: record.identityKey, at: record.updatedAt)
                    } catch {
                        PlozzLog.networking.error("Silo download completion remains queued for reconnection")
                    }
                }
            }
        }
    }

    func refreshArtwork() async {
        artworkNeedsRefresh = true
        artworkRefreshRevision &+= 1
        verifiedArtwork.removeAll()
        artworkRetryAfter.removeAll()
        await reload()
        let tasks = artworkTasks.values.map(\.task)
        for task in tasks { await task.value }
        await reload()
    }

    private func persistPolicy(restartActiveManagedDownloads: Bool = false) {
        if artworkNetworkConditions.map(policy.allows) != true {
            cancelArtworkTasks()
        } else if restartActiveManagedDownloads {
            artworkRetryAfter.removeAll()
        }
        guard let queue else { return }
        if let data = try? JSONEncoder().encode(policy) {
            defaults?.set(data, forKey: policyKey)
        }
        let activityGeneration = applicationActivityGeneration
        Task {
            guard acceptsNewWork,
                  applicationIsActive,
                  applicationTransitionIsCurrent(activityGeneration) else {
                return
            }
            let active = restartActiveManagedDownloads
                ? records.filter {
                    $0.sourceKind == .managedHTTP && $0.status.isActive
                }
                : []
            if restartActiveManagedDownloads {
                for record in active {
                    await queue.pause(
                        identityKey: record.identityKey,
                        reason: .backgroundPolicy
                    )
                    await queue.discardPersistentWork(
                        identityKey: record.identityKey
                    )
                }
            }
            guard acceptsNewWork,
                  applicationIsActive,
                  applicationTransitionIsCurrent(activityGeneration) else {
                return
            }
            await queue.updatePolicy(policy)
            guard acceptsNewWork,
                  applicationIsActive,
                  applicationTransitionIsCurrent(activityGeneration) else {
                return
            }
            await enforceSpeedLimitPausePolicy()
            guard acceptsNewWork,
                  applicationIsActive,
                  applicationTransitionIsCurrent(activityGeneration) else {
                return
            }
            if restartActiveManagedDownloads {
                if policy.maximumBytesPerSecond != nil {
                    for record in active where mustRemainPausedForSpeedLimit(record) {
                        await queue.pause(
                            identityKey: record.identityKey,
                            reason: .speedLimitPolicy
                        )
                    }
                } else {
                    await queue.resumePaused(reason: .speedLimitPolicy)
                }
                guard acceptsNewWork,
                      applicationIsActive,
                      applicationTransitionIsCurrent(activityGeneration) else {
                    return
                }
                await queue.resumePaused(reason: .backgroundPolicy)
                guard acceptsNewWork,
                      applicationIsActive,
                      applicationTransitionIsCurrent(activityGeneration) else {
                    return
                }
                await reload()
            }
        }
    }

    private func persistPreferences() {
        guard let defaults else { return }
        let preferences = PlozziOSDownloadPreferences(
            asksBeforeDownloading: asksBeforeDownloading,
            notifiesOnStandaloneCompletion: notifiesOnStandaloneCompletion,
            notifiesOnBatchCompletion: notifiesOnBatchCompletion,
            notifiesOnFailure: notifiesOnFailure
        )
        do {
            let data = try JSONEncoder().encode(preferences)
            defaults.set(data, forKey: preferencesKey)
        } catch {
            PlozzLog.app.error("Download notification preferences could not be saved")
            return
        }
        requestDownloadNotificationPermission()
    }

    private func requestDownloadNotificationPermission() {
        guard acceptsNewWork, applicationIsActive else { return }
        Task { [weak self] in
            guard let self, self.acceptsNewWork, self.applicationIsActive else { return }
            await self.downloadNotifications?.requestPermissionIfNeeded()
        }
    }

    private func sampleTransferSpeed(
        _ refreshed: [DownloadedMediaRecord]
    ) {
        let active = refreshed.filter { $0.status == .downloading }
        guard !active.isEmpty else {
            metricsExpiryTask?.cancel()
            metricsExpiryTask = nil
            speedSample = nil
            speedSamplesByKey = [:]
            transferMetricsByKey = [:]
            aggregateBytesPerSecond = 0
            return
        }
        let now = Date()
        let activeKeys = Set(active.map(\.identityKey))
        speedSamplesByKey = speedSamplesByKey.filter {
            activeKeys.contains($0.key)
        }
        var metrics = transferMetricsByKey.filter {
            activeKeys.contains($0.key)
        }
        for record in active {
            if let sample = speedSamplesByKey[record.identityKey] {
                let interval = now.timeIntervalSince(sample.date)
                if interval >= 0.4 {
                    let speed = max(
                        0,
                        Int64(
                            Double(record.bytesDownloaded - sample.bytes)
                                / interval
                        )
                    )
                    let eta: TimeInterval?
                    if speed > 0,
                       let total = record.totalBytes,
                       total > record.bytesDownloaded {
                        eta = TimeInterval(total - record.bytesDownloaded)
                            / TimeInterval(speed)
                    } else {
                        eta = nil
                    }
                    metrics[record.identityKey] = TransferMetrics(
                        bytesPerSecond: speed,
                        estimatedTimeRemaining: eta
                    )
                    speedSamplesByKey[record.identityKey] = (
                        now,
                        record.bytesDownloaded
                    )
                }
            } else {
                speedSamplesByKey[record.identityKey] = (
                    now,
                    record.bytesDownloaded
                )
            }
        }
        transferMetricsByKey = metrics
        aggregateBytesPerSecond = metrics.values.reduce(0) {
            $0 + $1.bytesPerSecond
        }
        metricsExpiryTask?.cancel()
        metricsExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.transferMetricsByKey = [:]
            self?.aggregateBytesPerSecond = 0
            if let self {
                self.downloadActivity?.update(records: self.records, bytesPerSecond: 0)
            }
        }

        let bytes = active.reduce(0) { $0 + $1.bytesDownloaded }
        if let speedSample {
            let interval = now.timeIntervalSince(speedSample.date)
            if interval >= 0.4 {
                self.speedSample = (now, bytes)
            }
        } else {
            speedSample = (now, bytes)
        }
    }

    private static func loadPolicy(key: String) -> DownloadNetworkPolicy {
        guard let data = UserDefaults.standard.data(forKey: key),
              let policy = try? JSONDecoder().decode(
                  DownloadNetworkPolicy.self,
                  from: data
              ) else {
            return .default
        }
        return policy
    }

    private static func loadRenditionCapabilities(
        key: String
    ) -> [String: RenditionCapability] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let capabilities = try? JSONDecoder().decode(
                  [String: RenditionCapability].self,
                  from: data
              ) else {
            return [:]
        }
        return capabilities
    }
}

enum PlozziOSDownloadError: LocalizedError {
    case unavailable(String)
    case nativeServer(LocalizedStringResource)

    var errorDescription: String? {
        switch self {
        case .unavailable(let message): message
        case .nativeServer(let message): String(localized: message) // l10n:content — LocalizedError requires resolved text.
        }
    }
}
#endif
