import Foundation
import CoreModels
import CoreNetworking
import CoreUI
import FeatureAuthCore
import MediaTransportCore
import MetadataKit
import ProviderShare
import ShareRuntimeCore

final class MetadataEnrichmentConfigCache: @unchecked Sendable {
    private let baseline: MetadataEnrichmentConfig
    private let settingsStore: any MetadataProviderSettingsStoring
    private let center: NotificationCenter
    private let lock = NSLock()
    private var cached: MetadataEnrichmentConfig
    private var observer: NSObjectProtocol?

    init(
        baseline: MetadataEnrichmentConfig,
        settingsStore: any MetadataProviderSettingsStoring,
        center: NotificationCenter = .default
    ) {
        self.baseline = baseline
        self.settingsStore = settingsStore
        self.center = center
        self.cached = baseline.merged(withUserOverrides: settingsStore.load())
        self.observer = center.addObserver(
            forName: .metadataProviderSettingsDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.reload()
        }
    }

    deinit {
        if let observer {
            center.removeObserver(observer)
        }
    }

    func value() -> MetadataEnrichmentConfig {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    private func reload() {
        let updated = baseline.merged(withUserOverrides: settingsStore.load())
        lock.lock()
        cached = updated
        lock.unlock()
    }
}

public protocol MediaShareRuntime: Sendable {
    var networkFileResolver: any MediaTransportNetworkFileResolving { get }

    func registerProvider(
        into registry: ProviderRegistry,
        durableLocalStateStore: DurableLocalStateStore?
    )

    func configure(reporter: ShareScanReporter) async

    func invalidate(accountKey: String) async

    func pollForChanges() async

    func setBackgroundWorkAllowed(_ allowed: Bool, revision: UInt64) async

    func retire(accountID: String, credentialRevision: CredentialRevision) async

    func setPreferredAccountKeys(_ accountKeys: Set<String>, revision: UInt64) async

    func setAutomaticWorkScope(_ scope: MediaShareWorkScope, revision: UInt64) async

    func metadataDiagnosticsSnapshot() async -> MetadataEnrichmentDiagnosticsSnapshot

    func applyCacheBudgets(_ settings: CacheBudgetSettings) async

    func clearMetadataCaches() async

    func validateTMDBUserKey(_ token: String) async -> TMDBKeyValidationResult

    func invalidateTMDBCredential(forToken token: String) async
}

public extension MediaShareRuntime {
    func metadataDiagnosticsSnapshot() async -> MetadataEnrichmentDiagnosticsSnapshot {
        MetadataEnrichmentDiagnosticsSnapshot()
    }
    func applyCacheBudgets(_ settings: CacheBudgetSettings) async {}
    func clearMetadataCaches() async {}
    func validateTMDBUserKey(_ token: String) async -> TMDBKeyValidationResult { .unreachable }
    func invalidateTMDBCredential(forToken token: String) async {}

    func pollForChanges() async {}
    func setBackgroundWorkAllowed(_ allowed: Bool, revision: UInt64) async {}
    func setAutomaticWorkScope(_ scope: MediaShareWorkScope, revision: UInt64) async {}
}

public final class DefaultMediaShareRuntime: MediaShareRuntime {
    private let coordinator: ShareCatalogCoordinator
    private let composition: MediaShareTransportComposition
    private let artworkCacheLifecycle: any ShareLocalArtworkCacheLifecycle
    private let artworkLoader: MediaShareArtworkLoader
    public let networkFileResolver: any MediaTransportNetworkFileResolving
    private let streamProber: (any NetworkFileStreamProbing)?
    private let providerRuntime: MetadataProviderRuntime
    private let providerConfig: @Sendable () -> MetadataProviderConfig

    private init(
        coordinator: ShareCatalogCoordinator,
        composition: MediaShareTransportComposition,
        artworkCacheLifecycle: any ShareLocalArtworkCacheLifecycle,
        networkFileResolver: any MediaTransportNetworkFileResolving,
        streamProber: (any NetworkFileStreamProbing)?,
        providerRuntime: MetadataProviderRuntime,
        providerConfig: @escaping @Sendable () -> MetadataProviderConfig
    ) {
        self.coordinator = coordinator
        self.composition = composition
        self.artworkCacheLifecycle = artworkCacheLifecycle
        self.artworkLoader = MediaShareArtworkLoader(resolver: networkFileResolver, catalogCoordinator: coordinator)
        self.providerRuntime = providerRuntime
        self.providerConfig = providerConfig
        self.networkFileResolver = networkFileResolver
        self.streamProber = streamProber
    }

    public static func make(
        accountStore: any AccountPersisting,
        artworkCacheLifecycle: any ShareLocalArtworkCacheLifecycle =
            NoopShareLocalArtworkCacheLifecycle(),
        sourcePreparer: (@Sendable (
            NetworkFileLocator, Double, any MediaTransportByteSource
        ) async throws -> Void)? = nil,
        streamProberFactory: @Sendable (
            any MediaTransportNetworkFileResolving
        ) -> (any NetworkFileStreamProbing)? = { _ in nil }
    ) -> DefaultMediaShareRuntime {
        let providerRuntime = MetadataProviderRuntime.makeDefault()
        let providerSettingsStore = MetadataProviderSettingsStore()
        let enrichmentConfigCache = MetadataEnrichmentConfigCache(
            baseline: MetadataEnrichmentConfig.resolved(),
            settingsStore: providerSettingsStore
        )
        let enrichmentConfig: @Sendable () -> MetadataEnrichmentConfig = {
            enrichmentConfigCache.value()
        }
        let tmdbKeyStore = TMDBUserKeyStore(
            secureStore: KeychainStore(service: "com.plozz.app.household")
        )
        let providerConfig: @Sendable () -> MetadataProviderConfig = {
            MetadataProviderConfig.resolved().withUserToken(tmdbKeyStore.load())
        }
        let coordinator = ShareCatalogCoordinator(
            artworkCacheLifecycle: artworkCacheLifecycle,
            metadataComposition: ShareMetadataComposition(
                enrichmentConfig: enrichmentConfig,
                providerConfig: providerConfig,
                providerRuntime: providerRuntime
            ),
            initialWorkScope: .paused
        )
        let cacheBudgets = CacheBudgetSettingsStore().load()
        Task {
            await MetadataDiskCache.shared.setMaxBytes(cacheBudgets.metadataCacheBytes)
            await ArtworkImageCache.shared.setDerivedArtworkCacheByteCap(cacheBudgets.artworkCacheBytes)
        }
        let composition = MediaShareTransportComposition.make(accountStore: accountStore)
        let resolver = composition.makeResolver(coordinator: coordinator, sourcePreparer: sourcePreparer)
        return DefaultMediaShareRuntime(
            coordinator: coordinator,
            composition: composition,
            artworkCacheLifecycle: artworkCacheLifecycle,
            networkFileResolver: resolver,
            streamProber: streamProberFactory(resolver),
            providerRuntime: providerRuntime,
            providerConfig: providerConfig
        )
    }

    public var artworkNetworkFileService: ArtworkNetworkFileService {
        ArtworkNetworkFileService(loader: artworkLoader, failureReporter: self)
    }

    public func registerProvider(
        into registry: ProviderRegistry,
        durableLocalStateStore: DurableLocalStateStore?
    ) {
        let composition = self.composition
        let coordinator = self.coordinator
        let streamProber = self.streamProber
        registry.register(.mediaShare) { context in
            guard let localMediaContext = context.localMediaContext else {
                throw ProviderResolutionError.localMediaContextRequired(.mediaShare)
            }
            let sessionFactory = try composition.makeSessionFactory(
                server: context.session.server,
                accountID: context.accountID,
                credentialRevision: context.credentialRevision
            )
            return ShareProvider(
                session: context.session,
                localMediaContext: localMediaContext,
                trackerWatchHistory: context.trackerWatchHistory,
                credentialRevision: context.credentialRevision,
                sessionFactory: sessionFactory,
                catalogCoordinator: coordinator,
                durableLocalStateStore: durableLocalStateStore,
                streamProber: streamProber
            )
        }
    }

    public func configure(reporter: ShareScanReporter) async {
        await coordinator.configure(reporter: reporter)
    }

    public func invalidate(accountKey: String) async {
        await coordinator.invalidate(accountKey: accountKey)
        await artworkCacheLifecycle.purge(accountID: accountKey)
    }

    public func pollForChanges() async {
        await coordinator.pollForChanges()
    }

    public func setBackgroundWorkAllowed(_ allowed: Bool, revision: UInt64) async {
        await coordinator.setBackgroundWorkAllowed(allowed, revision: revision)
    }

    public func retire(accountID: String, credentialRevision: CredentialRevision) async {
        await composition.resolverRegistry.retire(
            accountID: accountID,
            credentialRevision: credentialRevision
        )
        await artworkCacheLifecycle.purge(
            accountID: accountID,
            credentialRevision: credentialRevision
        )
    }

    public func setPreferredAccountKeys(_ accountKeys: Set<String>, revision: UInt64) async {
        await coordinator.setPreferredAccountKeys(accountKeys, revision: revision)
    }

    public func setAutomaticWorkScope(_ scope: MediaShareWorkScope, revision: UInt64) async {
        await coordinator.setAutomaticWorkScope(scope, revision: revision)
    }

    public func metadataDiagnosticsSnapshot() async -> MetadataEnrichmentDiagnosticsSnapshot {
        let capturedAt = Date()
        let counts = await coordinator.metadataCountPerSource()
        let work = await coordinator.metadataWorkStatus()
        let artworkBytes = await ArtworkImageCache.shared.derivedArtworkCacheByteSize()
        let metadataBytes = await MetadataDiskCache.shared.currentByteSize()
        let breakers = await providerRuntime.breakerStates(
            tmdbCredentialID: providerConfig().tmdb.credentialID
        )
        let resultCount = await providerRuntime.resultCacheEntryCount()
        return MetadataEnrichmentDiagnosticsSnapshot(
            capturedAt: capturedAt,
            metadataCountPerSource: counts,
            artworkCacheBytes: artworkBytes,
            metadataCacheBytes: metadataBytes,
            resultCacheEntryCount: resultCount,
            providerBreakers: breakers,
            work: work
        )
    }

    public func applyCacheBudgets(_ settings: CacheBudgetSettings) async {
        await MetadataDiskCache.shared.setMaxBytes(settings.metadataCacheBytes)
        await ArtworkImageCache.shared.setDerivedArtworkCacheByteCap(settings.artworkCacheBytes)
    }

    public func clearMetadataCaches() async {
        await MetadataDiskCache.shared.clear()
        await ArtworkImageCache.shared.clearDerivedArtworkCache()
    }

    public func validateTMDBUserKey(_ token: String) async -> TMDBKeyValidationResult {
        await TMDBKeyValidator().validate(token)
    }

    public func invalidateTMDBCredential(forToken token: String) async {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let credentialID = TMDbAccess.userToken(trimmed).credentialID else { return }
        await providerRuntime.invalidateCredential(credentialID)
    }
}

extension DefaultMediaShareRuntime: ArtworkNetworkFileFailureReporting {
    public func reportArtworkFailure(
        _ failure: ArtworkNetworkFileFailure,
        for reference: NetworkArtworkReference
    ) async {
        await artworkLoader.reportArtworkFailure(failure, for: reference)
    }
}
