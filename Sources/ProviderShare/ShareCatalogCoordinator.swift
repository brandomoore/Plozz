import Foundation
import CoreModels
import CoreNetworking
import MediaTransportCore
import MetadataKit

public protocol ShareCatalogCoordinating: Sendable {
    func catalogReader(
        accountKey: String,
        displayName: String,
        credentialRevision: CredentialRevision,
        libraryConfiguration: MediaShareLibraryConfiguration?,
        scheduleScan: Bool,
        sessionFactory: @escaping ShareTransportSessionFactory
    ) async -> any ShareCatalogReading
    func rescan(accountKey: String) async
    func enrichItem(accountKey: String, itemID: String) async
    func noteInteractiveActivity(accountKey: String) async
}

public actor ShareCatalogCoordinator: ShareCatalogCoordinating {
    public typealias ArbiterFactory = @Sendable (String) -> MediaIOArbiter

    private var runtimes: [String: ShareCatalogRuntime] = [:]
    private let metadataScheduler: ShareMetadataWorkScheduler
    private let scanCapacity = ConcurrencyLimiter(limit: 2)
    private let scanPacer = ShareScanPacer()
    private var automaticWorkScope: MediaShareWorkScope?
    private var automaticScopeRevision: UInt64 = 0
    private var preferredAccountRevision: UInt64 = 0
    private let arbiterFactory: ArbiterFactory
    private let pipelineFactory: any ShareMetadataPipelineFactory
    private let artworkCacheLifecycle: any ShareLocalArtworkCacheLifecycle
    private let metadataConfig: @Sendable () -> MetadataEnrichmentConfig
    private static let backgroundScanCoalesceInterval: TimeInterval = 180
    private var reporter: ShareScanReporter = .noop
    private let diagnostics: ShareScanDiagnostics
    private var backgroundWorkAllowed = true
    private var backgroundWorkRevision: UInt64 = 0
    private var scansPendingForeground: [String: Bool] = [:]
    private struct ScanRequest {
        let force: Bool
        let generation: UUID
    }
    private var scanRequestsByTaskID: [UUID: ScanRequest] = [:]
    private struct SuspensionDrainEntry: Sendable {
        let accountKey: String
        let store: ShareCatalogStore
        let taskIDs: Set<UUID>
        let tasks: [Task<Void, Never>]
        let listers: [ShareScanner.ScanLister]
        let checkpoint: ShareScanResumeCheckpoint?
    }
    private struct SuspensionDrain {
        let accountKey: String
        let store: ShareCatalogStore
        let task: Task<Void, Never>
    }
    private struct PendingStoreResume {
        let revision: UInt64
        let store: ShareCatalogStore
    }
    private var suspensionDrains: [UUID: SuspensionDrain] = [:]
    private var storesAwaitingForegroundResume: [String: PendingStoreResume] = [:]
    private var storeResumeRetryRevisions: [String: UInt64] = [:]
    private var reportedBlockedResumeRevisions: [String: UInt64] = [:]

    public init(
        arbiterFactory: @escaping ArbiterFactory = { MediaIOArbiter(accountID: $0) },
        initialWorkScope: MediaShareWorkScope? = nil
    ) {
        self.automaticWorkScope = initialWorkScope
        self.metadataScheduler = ShareMetadataWorkScheduler(automaticAccountKeys: initialWorkScope?.accountKeys)
        self.arbiterFactory = arbiterFactory
        self.diagnostics = DefaultShareScanDiagnostics()
        self.pipelineFactory = DefaultShareMetadataPipelineFactory(clients: .production)
        self.artworkCacheLifecycle = NoopShareLocalArtworkCacheLifecycle()
        self.metadataConfig = { MetadataEnrichmentConfig() }
    }

    public init(
        arbiterFactory: @escaping ArbiterFactory = { MediaIOArbiter(accountID: $0) },
        artworkCacheLifecycle: any ShareLocalArtworkCacheLifecycle,
        initialWorkScope: MediaShareWorkScope? = nil
    ) {
        self.automaticWorkScope = initialWorkScope
        self.metadataScheduler = ShareMetadataWorkScheduler(automaticAccountKeys: initialWorkScope?.accountKeys)
        self.arbiterFactory = arbiterFactory
        self.diagnostics = DefaultShareScanDiagnostics()
        self.pipelineFactory = DefaultShareMetadataPipelineFactory(clients: .production)
        self.artworkCacheLifecycle = artworkCacheLifecycle
        self.metadataConfig = { MetadataEnrichmentConfig() }
    }

    public init(
        arbiterFactory: @escaping ArbiterFactory = { MediaIOArbiter(accountID: $0) },
        artworkCacheLifecycle: any ShareLocalArtworkCacheLifecycle,
        metadataComposition: ShareMetadataComposition,
        initialWorkScope: MediaShareWorkScope? = nil
    ) {
        self.automaticWorkScope = initialWorkScope
        self.metadataScheduler = ShareMetadataWorkScheduler(automaticAccountKeys: initialWorkScope?.accountKeys)
        self.arbiterFactory = arbiterFactory
        self.diagnostics = DefaultShareScanDiagnostics()
        self.pipelineFactory = DefaultShareMetadataPipelineFactory(
            clients: .production(
                enrichmentConfig: metadataComposition.enrichmentConfig,
                providerConfig: metadataComposition.providerConfig,
                providerRuntime: metadataComposition.providerRuntime
            )
        )
        self.artworkCacheLifecycle = artworkCacheLifecycle
        self.metadataConfig = metadataComposition.enrichmentConfig
    }

    init(
        arbiterFactory: @escaping ArbiterFactory = { MediaIOArbiter(accountID: $0) },
        diagnostics: ShareScanDiagnostics = DefaultShareScanDiagnostics(),
        pipelineFactory: any ShareMetadataPipelineFactory,
        artworkCacheLifecycle: any ShareLocalArtworkCacheLifecycle =
            NoopShareLocalArtworkCacheLifecycle(),
        initialWorkScope: MediaShareWorkScope? = nil
    ) {
        self.automaticWorkScope = initialWorkScope
        self.metadataScheduler = ShareMetadataWorkScheduler(automaticAccountKeys: initialWorkScope?.accountKeys)
        self.arbiterFactory = arbiterFactory
        self.diagnostics = diagnostics
        self.pipelineFactory = pipelineFactory
        self.artworkCacheLifecycle = artworkCacheLifecycle
        self.metadataConfig = { MetadataEnrichmentConfig() }
    }

    public func configure(reporter: ShareScanReporter) async {
        self.reporter = reporter
        for runtime in runtimes.values {
            if let scanner = runtime.scanner { await scanner.setReporter(reporter) }
            if let enricher = runtime.enricher { await enricher.setReporter(reporter) }
        }
    }

    public func setPreferredAccountKeys(
        _ accountKeys: Set<String>,
        revision: UInt64
    ) async {
        guard revision >= preferredAccountRevision else { return }
        preferredAccountRevision = revision
        await metadataScheduler.setPreferredAccountKeys(accountKeys)
        await artworkCacheLifecycle.setPreferredAccountKeys(accountKeys, revision: revision)
    }

    public func setAutomaticWorkScope(_ scope: MediaShareWorkScope, revision: UInt64) async {
        guard revision > automaticScopeRevision
                || (revision == automaticScopeRevision && automaticWorkScope == scope) else { return }
        automaticScopeRevision = revision
        automaticWorkScope = scope
        var pausedScans = 0
        for (accountKey, runtime) in Array(runtimes) where !scope.accountKeys.contains(accountKey) {
            let tasks = runtime.scanTasks.filter { scanRequestsByTaskID[$0.key]?.force == false }
            guard !tasks.isEmpty else { continue }
            pausedScans += tasks.count
            runtime.stampCancellationReasons(taskIDs: tasks.keys, owner: .profileScopeChanged)
            tasks.values.forEach { $0.cancel() }
            markScanPendingForeground(accountKey, force: false)
            reporter.scanPaused(accountKey)
            drainProfileScan(accountKey: accountKey, runtime: runtime, tasks: tasks)
        }
        await metadataScheduler.setAutomaticAccountKeys(scope.accountKeys, revision: revision)
        guard revision == automaticScopeRevision else { return }
        HandoffDiagnostics.emit("share-work SCOPE revision=\(revision) enabled=\(scope.accountKeys.count) pausedScans=\(pausedScans)")
        for accountKey in Array(runtimes.keys) where scope.accountKeys.contains(accountKey) {
            await resumePendingForegroundScan(accountKey)
            guard revision == automaticScopeRevision else { return }
            await ensureScanning(accountKey)
            guard revision == automaticScopeRevision else { return }
        }
    }

    private func permitsAutomaticWork(_ accountKey: String) -> Bool {
        automaticWorkScope?.accountKeys.contains(accountKey) != false
    }

    private func drainProfileScan(
        accountKey: String,
        runtime: ShareCatalogRuntime,
        tasks: [UUID: Task<Void, Never>]
    ) {
        let id = UUID()
        let store = runtime.store
        let scanner = runtime.scanner
        let generations = tasks.keys.compactMap { scanRequestsByTaskID[$0]?.generation }
        let task = Task(priority: .utility) { [weak self] in
            for generation in generations {
                await scanner?.forceCloseActiveListers(scanGeneration: generation)
            }
            for task in tasks.values { await task.value }
            await self?.suspensionDrainFinished(
                id: id, accountKey: accountKey, store: store, taskIDs: Set(tasks.keys)
            )
        }
        // Register the drain before suspending so a quick re-enable waits for this
        // generation instead of opening a second transport.
        suspensionDrains[id] = SuspensionDrain(accountKey: accountKey, store: store, task: task)
    }

    public func setBackgroundWorkAllowed(_ allowed: Bool) async {
        await setBackgroundWorkAllowed(allowed, revision: backgroundWorkRevision &+ 1)
    }

    public func setBackgroundWorkAllowed(_ allowed: Bool, revision: UInt64) async {
        guard revision > backgroundWorkRevision
                || (revision == backgroundWorkRevision
                    && allowed == backgroundWorkAllowed) else {
            return
        }
        if revision > backgroundWorkRevision {
            backgroundWorkRevision = revision
        }
        backgroundWorkAllowed = allowed

        if allowed {
            let runtimeEntries = Array(runtimes)
            for (accountKey, runtime) in runtimeEntries {
                storesAwaitingForegroundResume[accountKey] = PendingStoreResume(
                    revision: revision,
                    store: runtime.store
                )
                if let scanner = runtime.scanner {
                    _ = await scanner.setBackgroundWorkAllowed(
                        true,
                        revision: revision
                    )
                    guard revision == backgroundWorkRevision,
                          backgroundWorkAllowed else {
                        return
                    }
                }
            }
            await metadataScheduler.setBackgroundWorkAllowed(true, revision: revision)
            guard revision == backgroundWorkRevision, backgroundWorkAllowed else {
                return
            }
            await artworkCacheLifecycle.setBackgroundWorkAllowed(true, revision: revision)
            guard revision == backgroundWorkRevision, backgroundWorkAllowed else {
                return
            }
            for (accountKey, runtime) in runtimeEntries {
                await resumeStoreForForeground(
                    accountKey: accountKey,
                    store: runtime.store,
                    revision: revision
                )
                guard revision == backgroundWorkRevision, backgroundWorkAllowed else {
                    return
                }
            }
            return
        }

        storesAwaitingForegroundResume.removeAll()
        storeResumeRetryRevisions.removeAll()
        reportedBlockedResumeRevisions.removeAll()

        await metadataScheduler.setBackgroundWorkAllowed(
            false,
            revision: revision
        )
        guard revision == backgroundWorkRevision, !backgroundWorkAllowed else {
            return
        }

        let runtimeEntries = Array(runtimes)
        var drainEntries: [SuspensionDrainEntry] = []
        for (accountKey, runtime) in runtimeEntries {
            let force = runtime.scanTasks.keys.contains {
                scanRequestsByTaskID[$0]?.force == true
            }
            if runtime.hasActiveScanTasks {
                markScanPendingForeground(accountKey, force: force)
            }
            let taskEntries = runtime.scanTasks.merging(
                runtime.drainingScanTasks,
                uniquingKeysWith: { current, _ in current }
            )
            runtime.stampCancellationReasons(
                taskIDs: taskEntries.keys,
                owner: .applicationInactive
            )
            let accountTasks = Array(taskEntries.values)
            accountTasks.forEach { $0.cancel() }
            let handoff: ShareScanner.SuspensionHandoff
            if let scanner = runtime.scanner {
                handoff = await scanner.setBackgroundWorkAllowed(
                    false,
                    revision: revision
                )
            } else {
                handoff = ShareScanner.SuspensionHandoff(
                    listers: [],
                    checkpoint: nil
                )
            }
            guard !taskEntries.isEmpty || !handoff.listers.isEmpty else { continue }
            drainEntries.append(SuspensionDrainEntry(
                accountKey: accountKey,
                store: runtime.store,
                taskIDs: Set(taskEntries.keys),
                tasks: accountTasks,
                listers: handoff.listers,
                checkpoint: handoff.checkpoint
            ))
        }

        async let artworkSuspension: Void =
            artworkCacheLifecycle.setBackgroundWorkAllowed(
                false,
                revision: revision
            )
        var pendingStores: [ShareCatalogStore] = []
        for (accountKey, runtime) in runtimeEntries {
            let checkpoint = drainEntries.first {
                $0.accountKey == accountKey && $0.store === runtime.store
            }?.checkpoint
            if !(await runtime.store.prepareForSuspension(
                revision: revision,
                checkpoint: checkpoint
            )) {
                pendingStores.append(runtime.store)
            }
        }

        await startSuspensionDrains(entries: drainEntries)
        let storesPrepared = await finishPreparingStoresForSuspension(
            pendingStores,
            revision: revision
        )
        _ = await artworkSuspension
        guard storesPrepared else {
            return
        }
        guard revision == backgroundWorkRevision, !backgroundWorkAllowed else {
            return
        }
    }

    private func startSuspensionDrains(entries: [SuspensionDrainEntry]) async {
        for entry in entries {
            let drainID = UUID()
            let startGate = ShareScanStartGate()
            let drainTask = Task(priority: .utility) { [weak self] in
                await startGate.wait()
                await withTaskGroup(of: Void.self) { group in
                    for lister in entry.listers {
                        group.addTask {
                            await lister.close()
                        }
                    }
                }
                for task in entry.tasks {
                    await task.value
                }
                await self?.suspensionDrainFinished(
                    id: drainID,
                    accountKey: entry.accountKey,
                    store: entry.store,
                    taskIDs: entry.taskIDs
                )
            }
            suspensionDrains[drainID] = SuspensionDrain(
                accountKey: entry.accountKey,
                store: entry.store,
                task: drainTask
            )
            await startGate.open()
        }
    }

    private func finishPreparingStoresForSuspension(
        _ stores: [ShareCatalogStore],
        revision: UInt64
    ) async -> Bool {
        var pending = stores
        var reportedBlockedClose = false
        while !pending.isEmpty {
            guard revision == backgroundWorkRevision,
                  !backgroundWorkAllowed,
                  !Task.isCancelled else {
                return false
            }
            var stillPending: [ShareCatalogStore] = []
            for store in pending {
                if !(await store.prepareForSuspension(revision: revision)) {
                    stillPending.append(store)
                }
            }
            pending = stillPending
            if !pending.isEmpty {
                if !reportedBlockedClose {
                    reportedBlockedClose = true
                    PlozzLog.boot(
                        "share.catalog suspension waiting for \(pending.count) local handle(s)"
                    )
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        return true
    }

    private func suspensionDrainFinished(
        id: UUID,
        accountKey: String,
        store: ShareCatalogStore,
        taskIDs: Set<UUID>
    ) async {
        suspensionDrains[id] = nil
        if let runtime = runtimes[accountKey], runtime.store === store {
            runtime.clearDrainingScanTasks(taskIDs)
        }
        guard backgroundWorkAllowed else { return }
        if let pending = storesAwaitingForegroundResume[accountKey],
           pending.store === store {
            await resumeStoreForForeground(
                accountKey: accountKey,
                store: store,
                revision: pending.revision
            )
        }
        await resumePendingForegroundScan(accountKey)
    }

    private func hasSuspensionDrain(
        accountKey: String,
        store: ShareCatalogStore
    ) -> Bool {
        suspensionDrains.values.contains {
            $0.accountKey == accountKey && $0.store === store
        }
    }

    private func resumeStoreForForeground(
        accountKey: String,
        store: ShareCatalogStore,
        revision: UInt64
    ) async {
        guard revision == backgroundWorkRevision,
              backgroundWorkAllowed,
              let pending = storesAwaitingForegroundResume[accountKey],
              pending.revision == revision,
              pending.store === store,
              let runtime = runtimes[accountKey],
              runtime.store === store else {
            return
        }

        var resumed = await store.resumeAfterSuspension(revision: revision)
        guard revision == backgroundWorkRevision, backgroundWorkAllowed else {
            return
        }
        if !resumed {
            let prepared = await store.prepareForSuspension(revision: revision)
            guard revision == backgroundWorkRevision, backgroundWorkAllowed else {
                return
            }
            if prepared {
                resumed = await store.resumeAfterSuspension(revision: revision)
                guard revision == backgroundWorkRevision, backgroundWorkAllowed else {
                    return
                }
            }
        }
        guard resumed else {
            if reportedBlockedResumeRevisions[accountKey] != revision {
                reportedBlockedResumeRevisions[accountKey] = revision
                PlozzLog.boot(
                    "share.catalog foreground waiting for local handle"
                )
            }
            scheduleStoreResumeRetry(
                accountKey: accountKey,
                store: store,
                revision: revision
            )
            return
        }

        if runtime.needsCredentialMaintenance {
            await store.resetPendingLocalMetadataAttempts()
            guard revision == backgroundWorkRevision, backgroundWorkAllowed else {
                return
            }
            await store.resetArtworkProbeTransientFailures()
            guard revision == backgroundWorkRevision,
                  backgroundWorkAllowed,
                  runtimes[accountKey] === runtime else {
                return
            }
            runtime.needsCredentialMaintenance = false
        }
        if let credentialRevision = runtime.scannerRevision {
            await store.configureArtworkReferenceContext(
                accountID: accountKey,
                credentialRevision: credentialRevision
            )
            guard revision == backgroundWorkRevision, backgroundWorkAllowed else {
                return
            }
        }
        guard let currentPending = storesAwaitingForegroundResume[accountKey],
              currentPending.revision == revision,
              currentPending.store === store else {
            return
        }
        storesAwaitingForegroundResume[accountKey] = nil
        storeResumeRetryRevisions[accountKey] = nil
        reportedBlockedResumeRevisions[accountKey] = nil
        await resumePendingForegroundScan(accountKey)
    }

    private func scheduleStoreResumeRetry(
        accountKey: String,
        store: ShareCatalogStore,
        revision: UInt64
    ) {
        guard storeResumeRetryRevisions[accountKey] != revision else { return }
        storeResumeRetryRevisions[accountKey] = revision
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(5))
            await self?.runStoreResumeRetry(
                accountKey: accountKey,
                store: store,
                revision: revision
            )
        }
    }

    private func runStoreResumeRetry(
        accountKey: String,
        store: ShareCatalogStore,
        revision: UInt64
    ) async {
        guard storeResumeRetryRevisions[accountKey] == revision else { return }
        storeResumeRetryRevisions[accountKey] = nil
        await resumeStoreForForeground(
            accountKey: accountKey,
            store: store,
            revision: revision
        )
    }

    private func resumePendingForegroundScan(_ accountKey: String) async {
        guard backgroundWorkAllowed,
              storesAwaitingForegroundResume[accountKey] == nil,
              let runtime = runtimes[accountKey],
              !runtime.hasActiveScanTasks,
              !runtime.hasDrainingScanTasks,
              !hasSuspensionDrain(
                  accountKey: accountKey,
                  store: runtime.store
              ),
              let force = scansPendingForeground[accountKey] else {
            return
        }
        scansPendingForeground[accountKey] = nil
        if force {
            await rescan(accountKey: accountKey)
        } else {
            await ensureScanning(accountKey)
        }
    }

    public func rejectArtwork(
        accountKey: String,
        reference: NetworkArtworkReference
    ) async {
        guard reference.accountID == accountKey,
              let store = runtimes[accountKey]?.store else { return }
        await store.rejectArtworkReference(reference)
    }

    public nonisolated func prepareArtwork(for reference: NetworkArtworkReference) async {
        guard reference.isFolderCover else { return }
        await folderCovers(for: reference)?.prepare(reference)
    }

    package func folderCoverRevision(for reference: NetworkArtworkReference) async -> String? {
        await folderCovers(for: reference)?.cacheRevision(for: reference)
    }

    package func rejectFolderCover(
        _ locator: NetworkFileLocator, for reference: NetworkArtworkReference, permanent: Bool = true
    ) async {
        await folderCovers(for: reference)?.reject(locator, for: reference, permanent: permanent)
    }

    private func folderCovers(for reference: NetworkArtworkReference) -> ShareFolderCoverResolver? {
        activeRuntime(for: reference)?.folderCovers
    }

    private func activeRuntime(for reference: NetworkArtworkReference) -> ShareCatalogRuntime? {
        guard let runtime = runtimes[reference.accountID],
              runtime.isActive,
              runtime.invalidationTask == nil else { return nil }
        return runtime
    }

    package func permitsVideoPreview(_ reference: NetworkArtworkReference) async -> Bool {
        guard backgroundWorkAllowed, let runtime = activeRuntime(for: reference),
              runtime.scannerRevision == reference.credentialRevision,
              runtime.scanner?.libraryConfiguration?.contentType == .personalVideos else { return false }
        return await runtime.arbiter.permitsBackgroundWork()
    }

    public func artworkLocator(
        for reference: NetworkArtworkReference
    ) async -> NetworkFileLocator? {
        guard let runtime = activeRuntime(for: reference) else { return nil }
        let folderCovers = runtime.folderCovers
        if let locator = await runtime.store.artworkLocator(for: reference) { return locator }
        return await folderCovers?.locator(for: reference)
    }

    public func catalogReader(
        accountKey: String,
        displayName: String,
        credentialRevision: CredentialRevision,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil,
        scheduleScan: Bool = true,
        sessionFactory: @escaping ShareTransportSessionFactory
    ) async -> any ShareCatalogReading {
        await store(
            accountKey: accountKey,
            displayName: displayName,
            credentialRevision: credentialRevision,
            libraryConfiguration: libraryConfiguration,
            scheduleScan: scheduleScan,
            sessionFactory: sessionFactory
        )
    }

    func store(
        accountKey: String,
        displayName: String,
        credentialRevision: CredentialRevision,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil,
        scheduleScan: Bool = true,
        sessionFactory: @escaping ShareTransportSessionFactory
    ) async -> ShareCatalogStore {
        while true {
            if let invalidationTask = runtimes[accountKey]?.invalidationTask {
                await invalidationTask.value
                continue
            }
            let runtime = runtimes[accountKey] ?? {
                let created = ShareCatalogRuntime(
                    store: ShareCatalogStore(
                        accountKey: accountKey,
                        metadataConfig: metadataConfig
                    ),
                    pacer: scanPacer,
                    arbiter: arbiterFactory(accountKey)
                )
                runtimes[accountKey] = created
                return created
            }()
            let store = runtime.store
            let lifecycleRevision = backgroundWorkRevision
            var storeReadyForForeground = false
            if backgroundWorkAllowed {
                if let pending = storesAwaitingForegroundResume[accountKey],
                          pending.revision == lifecycleRevision,
                          pending.store === store {
                } else {
                    let resumed = await store.resumeAfterSuspension(
                        revision: lifecycleRevision
                    )
                    guard backgroundWorkAllowed,
                          lifecycleRevision == backgroundWorkRevision else {
                        continue
                    }
                    if !resumed {
                        storesAwaitingForegroundResume[accountKey] = PendingStoreResume(
                            revision: lifecycleRevision,
                            store: store
                        )
                        scheduleStoreResumeRetry(
                            accountKey: accountKey,
                            store: store,
                            revision: lifecycleRevision
                        )
                    } else {
                        storeReadyForForeground = true
                    }
                }
            } else {
                let prepared = await store.prepareForSuspension(
                    revision: lifecycleRevision
                )
                guard !backgroundWorkAllowed,
                      lifecycleRevision == backgroundWorkRevision else {
                    continue
                }
                if !prepared {
                    let eventuallyPrepared = await finishPreparingStoresForSuspension(
                        [store],
                        revision: lifecycleRevision
                    )
                    guard eventuallyPrepared else { continue }
                }
            }
            await store.configureArtworkReferenceContext(
                accountID: accountKey,
                credentialRevision: credentialRevision
            )
            await runtime.scanner?.setName(displayName)

            if let scanner = runtime.scanner,
               (
                   scanner.libraryConfiguration?.contentType
                       != libraryConfiguration?.contentType
                       || scanner.libraryConfiguration?.usesAnimeMetadata
                       != libraryConfiguration?.usesAnimeMetadata
               ) {
                if libraryConfiguration?.contentType == .personalVideos {
                    let staleLocalEnricher = runtime.localEnricher
                    let staleArtworkProbeWorker = runtime.artworkProbeWorker
                    runtime.localEnricher = nil
                    runtime.artworkProbeWorker = nil
                    runtime.enricher = nil
                    await metadataScheduler.remove(accountKey: accountKey)
                    await staleLocalEnricher?.close()
                    await staleArtworkProbeWorker?.close()
                }
                await invalidateScanner(
                    accountKey: accountKey,
                    runtime: runtime,
                    releaseRuntimeState: false
                )
                continue
            }

            if let activeRevision = runtime.scannerRevision,
               activeRevision != credentialRevision {
                let staleLocalEnricher = runtime.localEnricher
                let staleArtworkProbeWorker = runtime.artworkProbeWorker
                runtime.localEnricher = nil
                runtime.artworkProbeWorker = nil
                runtime.enricher = nil
                await metadataScheduler.remove(accountKey: accountKey)
                await staleLocalEnricher?.close()
                await staleArtworkProbeWorker?.close()
                runtime.needsCredentialMaintenance = true
                if storeReadyForForeground {
                    await store.resetPendingLocalMetadataAttempts()
                    await store.resetArtworkProbeTransientFailures()
                    guard backgroundWorkAllowed,
                          lifecycleRevision == backgroundWorkRevision else {
                        continue
                    }
                    runtime.needsCredentialMaintenance = false
                }
                await invalidateScanner(
                    accountKey: accountKey,
                    runtime: runtime,
                    releaseRuntimeState: false
                )
                continue
            }

            if runtime.scanner == nil {
                reporter.shareRegistered(accountKey)
                // SMB serializes work per connection, so concurrent scans need
                // independent sessions to avoid blocking interactive browsing.
                let makeLister: @Sendable () -> ShareScanner.ScanLister = {
                    let browser = ShareTransportBrowser(
                        role: .scanner,
                        sessionFactory: sessionFactory
                    )
                    return ShareScanner.ScanLister(
                        list: { try await browser.listDirectory($0) },
                        close: { await browser.close() }
                    )
                }
                runtime.scanner = ShareScanner(
                    store: store, shareID: accountKey, name: displayName,
                    reporter: reporter, pacer: runtime.pacer,
                    libraryConfiguration: libraryConfiguration,
                    makeLister: makeLister
                )
                runtime.scannerID = UUID()
                runtime.scannerRevision = credentialRevision
                runtime.folderCovers = ShareFolderCoverResolver(
                    accountID: accountKey, credentialRevision: credentialRevision,
                    store: store, sessionFactory: sessionFactory
                )
                _ = await runtime.scanner?.setBackgroundWorkAllowed(
                    backgroundWorkAllowed,
                    revision: backgroundWorkRevision
                )
            }
            if runtime.enricher == nil,
               libraryConfiguration?.contentType != .personalVideos {
                let pipeline = pipelineFactory.makePipeline(
                    store: store,
                    accountKey: accountKey,
                    credentialRevision: credentialRevision,
                    reporter: reporter,
                    sessionFactory: sessionFactory
                )
                let enricher = pipeline.external
                runtime.enricher = enricher
                let localEnricher = pipeline.local
                runtime.localEnricher = localEnricher
                let artworkProbeWorker = pipeline.artwork
                runtime.artworkProbeWorker = artworkProbeWorker
                let arbiter = runtime.arbiter
                await metadataScheduler.register(
                    accountKey: accountKey,
                    // External metadata requests do not use the share. Gating
                    // the entire slice on share idleness blocks those requests
                    // throughout a scan.
                    mayRun: { true },
                    runSlice: { budget in
                        await ShareMetadataWorkComposition.runSlice(
                            accountKey: accountKey,
                            budget: budget,
                            local: localEnricher,
                            artwork: artworkProbeWorker,
                            external: enricher,
                            sharePermits: { await arbiter.permitsBackgroundWork() }
                        )
                    },
                    runItem: { itemID in
                        await ShareMetadataWorkComposition.runItem(
                            accountKey: accountKey,
                            itemID: itemID,
                            local: localEnricher,
                            external: enricher
                        )
                    },
                    pausePass: {
                        await enricher.pauseScheduledPass()
                    },
                    pauseForScope: {
                        await enricher.pauseForProfileScope()
                    },
                    finishPass: {
                        await enricher.finishLogicalPass()
                    }
                )
            }
            if scheduleScan { await ensureScanning(accountKey) }
            return store
        }
    }

    public func pollForChanges() async {
        await resumePendingForegroundScans()
        for (accountKey, _) in runtimes {
            await ensureScanning(accountKey)
        }
    }

    public func rescan(accountKey: String) async {
        guard backgroundWorkAllowed else {
            markScanPendingForeground(accountKey, force: true)
            return
        }
        while true {
            if let invalidationTask = runtimes[accountKey]?.invalidationTask {
                await invalidationTask.value
            } else if let admission = runtimes[accountKey]?.scanAdmission {
                await admission.wait()
            } else {
                break
            }
        }
        guard let runtime = runtimes[accountKey],
              let scanner = runtime.scanner,
              let scannerID = runtime.scannerID else {
            return
        }
        guard storesAwaitingForegroundResume[accountKey] == nil,
              !hasSuspensionDrain(
                accountKey: accountKey,
                store: runtime.store
              ) else {
            markScanPendingForeground(accountKey, force: true)
            return
        }
        runtime.restarting = true
        let existingTaskEntries = runtime.moveActiveScanTasksToDraining()
        let existingTasks = Array(existingTaskEntries.values)
        runtime.stampCancellationReasons(
            taskIDs: existingTaskEntries.keys,
            owner: .rescanSuperseded
        )
        existingTasks.forEach { $0.cancel() }
        _ = await runtime.store.invalidateScanGeneration(
            revision: backgroundWorkRevision
        )
        for task in existingTasks {
            await task.value
        }
        runtime.clearDrainingScanTasks(Set(existingTaskEntries.keys))
        guard runtime.scannerID == scannerID else {
            runtime.restarting = false
            return
        }
        runtime.restarting = false
        await startScan(accountKey: accountKey, runtime: runtime, scanner: scanner, force: true)
    }

    public func invalidate(accountKey: String) async {
        while true {
            if let invalidationTask = runtimes[accountKey]?.invalidationTask {
                await invalidationTask.value
                continue
            }
            guard let runtime = runtimes[accountKey] else {
                reporter.shareRemoved(accountKey)
                return
            }
            await invalidateScanner(
                accountKey: accountKey,
                runtime: runtime,
                releaseRuntimeState: true
            )
            return
        }
    }

    public func acquirePlayback(accountKey: String) async throws -> MediaIOPlaybackLease {
        guard let runtime = runtimes[accountKey], runtime.isActive else {
            throw MediaTransportError.resourceBusy
        }
        let arbiter = runtime.arbiter
        runtime.stampCancellationReasons(
            taskIDs: runtime.scanTasks.keys,
            owner: .playbackAdmission
        )
        runtime.stampCancellationReasons(
            taskIDs: runtime.drainingScanTasks.keys,
            owner: .playbackAdmission
        )
        await metadataScheduler.suspend(accountKey: accountKey)
        do {
            let lease = try await arbiter.acquirePlayback()
            await metadataScheduler.resume(accountKey: accountKey)
            return lease
        } catch {
            await metadataScheduler.resume(accountKey: accountKey)
            throw error
        }
    }

    // MARK: - Test introspection

    func arbiterCount() -> Int {
        runtimes.count
    }

    func backgroundScanCompletedAt(_ accountKey: String) -> Date? {
        runtimes[accountKey]?.lastBackgroundScanCompletedAt
    }

    func pendingCancellationReasonCount(_ accountKey: String) -> Int {
        runtimes[accountKey]?.pendingCancellationReasonCount ?? 0
    }

    func scanTaskCountForTesting(_ accountKey: String) -> Int {
        guard let runtime = runtimes[accountKey] else { return 0 }
        return runtime.scanTasks.count + runtime.drainingScanTasks.count
    }

    func scanPacerForTesting(_ accountKey: String) -> ShareScanPacer? {
        runtimes[accountKey]?.pacer
    }

    func stampCancellationReasonForTesting(
        _ accountKey: String,
        taskID: UUID,
        owner: ShareScanCancellationOwner
    ) {
        let runtime = runtimes[accountKey] ?? {
            let created = ShareCatalogRuntime(
                store: ShareCatalogStore(
                    accountKey: accountKey,
                    metadataConfig: metadataConfig
                ),
                pacer: ShareScanPacer(),
                arbiter: arbiterFactory(accountKey)
            )
            runtimes[accountKey] = created
            return created
        }()
        let entry: [UUID: Task<Void, Never>] = [taskID: Task {}]
        runtime.stampCancellationReasons(taskIDs: entry.keys, owner: owner)
    }

    @discardableResult
    func takeCancellationReasonForTesting(
        _ accountKey: String,
        taskID: UUID
    ) -> ShareScanCancellationOwner? {
        runtimes[accountKey]?.takeCancellationReason(taskID)
    }

    func clearScanTaskForTesting(_ accountKey: String, taskID: UUID) {
        clearScanTask(accountKey, taskID: taskID)
    }

    public func enrichItem(accountKey: String, itemID: String) async {
        await enrichItem(accountKey: accountKey, itemID: itemID, userRequested: false)
    }

    private func enrichItem(accountKey: String, itemID: String, userRequested: Bool) async {
        guard let runtime = runtimes[accountKey], runtime.enricher != nil else { return }
        if !userRequested {
            let store = runtime.store
            let cooling = await store.fastTrackEnrichmentIsCoolingDown(
                itemID: itemID,
                version: ShareEnricher.version
            )
            if cooling { return }
        }
        await metadataScheduler.enqueueItem(accountKey: accountKey, itemID: itemID, userRequested: userRequested)
    }

    public func requestRefresh(accountKey: String, itemID: String) async {
        await enrichItem(accountKey: accountKey, itemID: itemID, userRequested: true)
    }

    public func metadataCountPerSource() async -> [MetadataSource: Int] {
        var totals: [MetadataSource: Int] = [:]
        for runtime in runtimes.values {
            for (source, count) in await runtime.store.metadataCountPerSource() {
                totals[source, default: 0] += count
            }
        }
        return totals
    }

    public func metadataWorkStatus() async -> MetadataEnrichmentDiagnosticsSnapshot.WorkStatus {
        let snapshot = await metadataScheduler.snapshot()
        return MetadataEnrichmentDiagnosticsSnapshot.WorkStatus(
            queuedBacklogs: snapshot.queuedBacklogs,
            queuedItems: snapshot.queuedItems,
            isRunning: snapshot.runningAccountKey != nil
        )
    }

    public func noteInteractiveActivity(accountKey: String) async {
        await scanPacer.noteInteractiveActivity()
        await metadataScheduler.noteInteractiveActivity(accountKey: accountKey)
    }

    private func ensureScanning(_ accountKey: String) async {
        guard permitsAutomaticWork(accountKey) else { return }
        guard backgroundWorkAllowed else {
            markScanPendingForeground(accountKey, force: false)
            return
        }
        guard let runtime = runtimes[accountKey] else { return }
        guard storesAwaitingForegroundResume[accountKey] == nil,
              !hasSuspensionDrain(accountKey: accountKey, store: runtime.store) else {
            markScanPendingForeground(accountKey, force: false)
            return
        }
        guard
              !runtime.hasActiveScanTasks,
              runtime.scanAdmission == nil,
              runtime.isActive,
              !runtime.restarting,
              let scanner = runtime.scanner else { return }
        let coalesce = ShareScanDebug.scanInterval ?? Self.backgroundScanCoalesceInterval
        if let completedAt = runtime.lastBackgroundScanCompletedAt,
           Date().timeIntervalSince(completedAt) < coalesce {
            return
        }
        await startScan(accountKey: accountKey, runtime: runtime, scanner: scanner, force: false)
    }

    private func resumePendingForegroundScans() async {
        guard backgroundWorkAllowed else { return }
        for (accountKey, force) in Array(scansPendingForeground) {
            guard let runtime = runtimes[accountKey],
                  storesAwaitingForegroundResume[accountKey] == nil,
                  !hasSuspensionDrain(
                    accountKey: accountKey,
                    store: runtime.store
                  ),
                  !runtime.hasActiveScanTasks else {
                continue
            }
            scansPendingForeground[accountKey] = nil
            if force {
                await rescan(accountKey: accountKey)
            } else {
                await ensureScanning(accountKey)
            }
        }
    }

    private func markScanPendingForeground(_ accountKey: String, force: Bool) {
        scansPendingForeground[accountKey] = force || scansPendingForeground[accountKey] == true
    }

    private func startScan(
        accountKey: String,
        runtime: ShareCatalogRuntime,
        scanner: ShareScanner,
        force: Bool
    ) async {
        guard force || permitsAutomaticWork(accountKey) else { return }
        guard backgroundWorkAllowed else {
            markScanPendingForeground(accountKey, force: force)
            return
        }
        guard runtime.isActive, runtime.scanner === scanner,
              runtime.scanAdmission == nil else { return }
        let admission = ShareScanStartGate()
        runtime.scanAdmission = admission
        defer {
            runtime.scanAdmission = nil
            Task { await admission.open() }
        }
        let store = runtime.store
        let shouldEnrich = runtime.enricher != nil
        let scannerID = runtime.scannerID
        let credentialRevision = runtime.scannerRevision
        let lifecycleRevision = backgroundWorkRevision
        let scanGeneration = UUID()
        if shouldEnrich { await metadataScheduler.suspend(accountKey: accountKey) }
        guard backgroundWorkAllowed,
              force || permitsAutomaticWork(accountKey),
              lifecycleRevision == backgroundWorkRevision,
              runtime.isActive,
              runtime.scanner === scanner,
              runtime.scannerID == scannerID,
              runtime.scannerRevision == credentialRevision else {
            if shouldEnrich { await metadataScheduler.resume(accountKey: accountKey) }
            if !backgroundWorkAllowed || lifecycleRevision != backgroundWorkRevision {
                markScanPendingForeground(accountKey, force: force)
            }
            return
        }
        let resource = ShareScannerResource(
            scanner: scanner,
            store: store,
            lifecycleRevision: lifecycleRevision,
            scanGeneration: scanGeneration
        )
        let scannerLease: MediaIOScannerLease
        do {
            scannerLease = try await runtime.arbiter.acquireScanner(resource: resource)
        } catch {
            if shouldEnrich { await metadataScheduler.resume(accountKey: accountKey) }
            if force { markScanPendingForeground(accountKey, force: true) }
            return
        }
        if shouldEnrich { await metadataScheduler.resume(accountKey: accountKey) }
        guard backgroundWorkAllowed,
              force || permitsAutomaticWork(accountKey),
              lifecycleRevision == backgroundWorkRevision,
              runtime.isActive,
              runtime.scanner === scanner,
              runtime.scannerID == scannerID,
              runtime.scannerRevision == credentialRevision else {
            if !backgroundWorkAllowed || lifecycleRevision != backgroundWorkRevision {
                markScanPendingForeground(accountKey, force: force)
            }
            resource.markDrained()
            await scannerLease.finishAndWait()
            if backgroundWorkAllowed {
                Task { [weak self] in
                    await self?.resumePendingForegroundScans()
                }
            }
            return
        }
        let taskID = UUID()
        let startGate = ShareScanStartGate()
        let scanCapacity = scanCapacity
        let task = Task(priority: .utility) { [weak self] in
            await startGate.wait()
            guard !Task.isCancelled else {
                resource.markDrained()
                await scannerLease.finishAndWait()
                await self?.recordScanOutcome(
                    accountKey,
                    taskID: taskID,
                    scannerID: scannerID,
                    credentialRevision: credentialRevision,
                    outcome: .cancelled(scanGeneration: nil),
                    taskCancelled: true
                )
                await self?.clearScanTask(accountKey, taskID: taskID)
                return
            }
            let outcome: ShareScanOutcome
            do {
                outcome = try await scanCapacity.runUnlessCancelled {
                    ShareBackgroundActivity.scanStarted()
                    BrowseDiagnostics.event("scan+ \(accountKey) force=\(force)")
                    HandoffDiagnostics.emit("share-work SCAN account=\(HandoffDiagnostics.correlationID(accountKey)) explicit=\(force)")
                    defer {
                        ShareBackgroundActivity.scanFinished()
                        BrowseDiagnostics.event("scan- \(accountKey)")
                    }
                    if force {
                        return await scanner.scan(scanGeneration: scanGeneration)
                    }
                    return await scanner.scanIfStale(scanGeneration: scanGeneration)
                }
            } catch is CancellationError {
                outcome = .cancelled(scanGeneration: nil)
            } catch {
                PlozzLog.app.error("Share scan admission failed")
                outcome = .failedToStart
            }
            resource.markDrained()
            await scannerLease.finishAndWait()
            if shouldEnrich, !Task.isCancelled {
                await self?.metadataScheduler.enqueueBacklog(accountKey: accountKey, userRequested: force)
            }
            let completedAt: Date?
            if outcome.earnsCompletionStamp,
               let stamp = await store.meta("last_full_scan_at"),
               let seconds = TimeInterval(stamp) {
                completedAt = Date(timeIntervalSince1970: seconds)
            } else {
                completedAt = nil
            }
            await self?.recordScanOutcome(
                accountKey,
                taskID: taskID,
                scannerID: scannerID,
                credentialRevision: credentialRevision,
                outcome: outcome,
                taskCancelled: Task.isCancelled,
                completedAt: completedAt
            )
            await self?.clearScanTask(accountKey, taskID: taskID)
        }
        resource.attach(task)
        scanRequestsByTaskID[taskID] = ScanRequest(force: force, generation: scanGeneration)
        scansPendingForeground[accountKey] = nil
        runtime.addScanTask(taskID, task)
        await startGate.open()
    }

    private func clearScanTask(_ accountKey: String, taskID: UUID) {
        scanRequestsByTaskID[taskID] = nil
        runtimes[accountKey]?.clearScanTask(taskID)
    }

    private func recordScanOutcome(
        _ accountKey: String,
        taskID: UUID,
        scannerID: UUID?,
        credentialRevision: CredentialRevision?,
        outcome: ShareScanOutcome,
        taskCancelled: Bool,
        completedAt: Date? = nil
    ) {
        guard let runtime = runtimes[accountKey] else { return }
        let reason = runtime.takeCancellationReason(taskID)
        let generationCurrent = runtime.isGenerationCurrent(
            scannerID: scannerID,
            credentialRevision: credentialRevision
        )
        if taskCancelled, scanRequestsByTaskID[taskID]?.force == true,
           generationCurrent, runtime.isActive, !runtime.restarting {
            markScanPendingForeground(accountKey, force: true)
        }
        if outcome.earnsCompletionStamp && !taskCancelled && generationCurrent {
            runtime.lastBackgroundScanCompletedAt = completedAt
            return
        }
        let owner = cancellationOwner(
            reason: reason,
            outcome: outcome,
            generationCurrent: generationCurrent
        )
        diagnostics.recordCancellation(
            ShareScanCancellationRecord(
                accountKey: accountKey,
                owner: owner,
                scannerGeneration: scannerID,
                credentialRevision: credentialRevision?.rawValue,
                outcome: outcome.diagnosticLabel
            )
        )
    }

    private func cancellationOwner(
        reason: ShareScanCancellationOwner?,
        outcome: ShareScanOutcome,
        generationCurrent: Bool
    ) -> ShareScanCancellationOwner {
        if let reason { return reason }
        switch outcome {
        case .invalidated, .failedToStart:
            return .scannerGenerationReplaced
        case .completedClean, .completedPartial, .freshNoOp:
            return .supersededCompletion
        case .cancelled:
            return generationCurrent ? .unattributed : .scannerGenerationReplaced
        }
    }

    private func invalidateScanner(
        accountKey: String,
        runtime: ShareCatalogRuntime,
        releaseRuntimeState: Bool
    ) async {
        // Mark the runtime invalidating before cancellation can suspend, or a racing
        // playback request can revive the retiring account’s arbiter.
        if releaseRuntimeState { runtime.beginInvalidating() }
        let scanner = runtime.scanner
        let folderCovers = runtime.folderCovers
        runtime.resetGeneration()
        let activeTasks = runtime.takeActiveScanTasks()
        let drainingTasks = runtime.takeDrainingScanTasks()
        let taskEntries = activeTasks.merging(
            drainingTasks,
            uniquingKeysWith: { current, _ in current }
        )
        runtime.stampCancellationReasons(
            taskIDs: taskEntries.keys,
            owner: releaseRuntimeState ? .accountInvalidation : .credentialChange
        )
        let tasks = Array(taskEntries.values)
        tasks.forEach { $0.cancel() }
        let store = runtime.store
        let lifecycleRevision = backgroundWorkRevision
        let invalidationID = UUID()
        let invalidationTask = Task { [weak self] in
            await scanner?.invalidate()
            await folderCovers?.close()
            _ = await store.invalidateScanGeneration(
                revision: lifecycleRevision
            )
            for task in tasks {
                await task.value
            }
            await self?.finishInvalidation(
                accountKey: accountKey,
                invalidationID: invalidationID,
                releaseRuntimeState: releaseRuntimeState
            )
        }
        runtime.invalidationTask = invalidationTask
        runtime.invalidationID = invalidationID
        await invalidationTask.value
    }

    private func finishInvalidation(
        accountKey: String,
        invalidationID: UUID,
        releaseRuntimeState: Bool
    ) async {
        guard let runtime = runtimes[accountKey],
              runtime.invalidationID == invalidationID else { return }
        if releaseRuntimeState {
            let lateScanner = runtime.scanner
            runtime.resetGeneration()
            let lateActiveTasks = runtime.takeActiveScanTasks()
            let lateDrainingTasks = runtime.takeDrainingScanTasks()
            let lateTasks = Array(lateActiveTasks.merging(
                lateDrainingTasks,
                uniquingKeysWith: { current, _ in current }
            ).values)
            lateTasks.forEach { $0.cancel() }
            await lateScanner?.invalidate()
            _ = await runtime.store.invalidateScanGeneration(
                revision: backgroundWorkRevision
            )
            for task in lateTasks {
                await task.value
            }
            runtime.enricher = nil
            let removedLocalEnricher = runtime.localEnricher
            let removedArtworkProbeWorker = runtime.artworkProbeWorker
            runtime.localEnricher = nil
            runtime.artworkProbeWorker = nil
            await metadataScheduler.remove(accountKey: accountKey)
            await removedLocalEnricher?.close()
            await removedArtworkProbeWorker?.close()
            reporter.shareRemoved(accountKey)
            await runtime.arbiter.shutdownAndDrain()
            if runtimes[accountKey] === runtime {
                runtimes[accountKey] = nil
            }
            scansPendingForeground[accountKey] = nil
            storesAwaitingForegroundResume[accountKey] = nil
            storeResumeRetryRevisions[accountKey] = nil
            reportedBlockedResumeRevisions[accountKey] = nil
            return
        }
        runtime.restarting = false
        runtime.invalidationTask = nil
        runtime.invalidationID = nil
    }
}


actor ShareScanStartGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}

protocol ScanGenerationInvalidating: Sendable {
    @discardableResult
    func invalidateScanGeneration(revision: UInt64, scanGeneration: UUID?) async -> Bool
}

protocol ScanListerForceClosing: Sendable {
    func forceCloseActiveListers(scanGeneration: UUID) async
}

extension ShareCatalogStore: ScanGenerationInvalidating {}
extension ShareScanner: ScanListerForceClosing {}

final class ShareScannerResource: MediaIOScannerResource, @unchecked Sendable {
    private let listerCloser: ScanListerForceClosing
    private let generationInvalidator: ScanGenerationInvalidating
    private let lifecycleRevision: UInt64
    private let scanGeneration: UUID
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var cancelled = false
    private var drained = false

    init(
        scanner: ScanListerForceClosing,
        store: ScanGenerationInvalidating,
        lifecycleRevision: UInt64,
        scanGeneration: UUID
    ) {
        self.listerCloser = scanner
        self.generationInvalidator = store
        self.lifecycleRevision = lifecycleRevision
        self.scanGeneration = scanGeneration
    }

    var isDrained: Bool {
        lock.withLock { drained }
    }

    func attach(_ task: Task<Void, Never>) {
        let shouldCancel = lock.withLock {
            self.task = task
            return cancelled
        }
        if shouldCancel {
            task.cancel()
        }
    }

    func markDrained() {
        lock.withLock {
            drained = true
            task = nil
        }
    }

    private func cancelTaskSynchronously() {
        let task = lock.withLock {
            cancelled = true
            return self.task
        }
        task?.cancel()
    }

    func cancel() async {
        cancelTaskSynchronously()
        _ = await generationInvalidator.invalidateScanGeneration(
            revision: lifecycleRevision,
            scanGeneration: scanGeneration
        )
    }

    func forceClose() async throws {
        // Graceful cancellation can block on generation invalidation. Close active listers
        // first or force-close can hang on the same dependency.
        cancelTaskSynchronously()
        await listerCloser.forceCloseActiveListers(scanGeneration: scanGeneration)
        lock.withLock { drained = true }
        _ = await generationInvalidator.invalidateScanGeneration(
            revision: lifecycleRevision,
            scanGeneration: scanGeneration
        )
    }
}
