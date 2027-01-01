import CoreModels
import CoreNetworking
import CryptoKit
import Foundation
import os

struct IPTVStreamDelivery: Sendable {
    struct AlternateOrigin: Sendable, Equatable {
        let portal: URL
        let url: URL
    }

    let url: URL
    let headers: [String: String]
    let formatHint: MediaFormatHint
    let originPortal: URL?
    let alternateOrigins: [AlternateOrigin]
}

private final class IPTVClientBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var client: IPTVClient?

    func set(_ client: IPTVClient) {
        lock.withLock { self.client = client }
    }

    func get() -> IPTVClient? {
        lock.withLock { client }
    }
}

actor IPTVClient: ApplicationStorageParticipant {
    private static let playlistCatalogScope = IPTVCatalogReader.playlistCatalogScope
    static let maximumSavedLiveLineupAge: TimeInterval = 86_400
    static let minimumListingInterval: TimeInterval = 12 * 3_600
    static let emptyGuideAnswerLifetime: TimeInterval = IPTVGuideTransfer.emptyGuideAnswerLifetime
    static let maximumEmptyGuideAnswers = IPTVGuideTransfer.maximumEmptyGuideAnswers
    static let extraGuideRetryDelay: TimeInterval = IPTVGuideTransfer.extraGuideRetryDelay
    static let guideBackoffStateKey = IPTVGuideTransfer.guideBackoffStateKey
    static let firstGuideBackoff: TimeInterval = IPTVGuideTransfer.firstGuideBackoff
    static let maximumGuideBackoff: TimeInterval = IPTVGuideTransfer.maximumGuideBackoff
    static let detailsFormat = "details-2\u{1F}"
    private static let undatedSeriesInterval: TimeInterval = 1_800

    nonisolated let credential: IPTVCredential
    nonisolated let portalPool: IPTVPortalPool
    nonisolated let catalogReader: IPTVCatalogReader
    nonisolated let session: IPTVAccountSession
    nonisolated let guideTransfer: IPTVGuideTransfer
    private nonisolated let http: IPTVHTTP
    private nonisolated let liveFormatPreference: XtreamLiveFormatPreference?
    private nonisolated let guideUpdateInterval: @Sendable () -> TimeInterval?
    private nonisolated let storageLifecycle: ApplicationStorageLifecycle
    private let artworkSecrets: [String]
    private let progress: @Sendable (IPTVImportProgress) -> Void
    let catalog: IPTVCatalog

    private var cachedLineup: (
        stamp: LiveLineupStamp, entries: [IPTVLineupEntry], channels: [ServerLiveTVChannel]?
    )?
    private var cachedGuideLineup: SavedGuideLineup?
    private var refresh: Task<Void, Never>?
    var titleMatching: Task<Void, Never>?
    var titleMatchingStartedAt: Date?
    private var refreshScope: String?
    private var refreshHasBackgroundOwner = false
    private var refreshRetryAfter: [String: Date] = [:]
    private var undatedSeriesCheckedAt: [String: Date] = [:]
    private var refreshWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var awaitsLegacyGuideDiscovery: Bool?
    private var guideDiscoveryResult: Result<Void, Error>?
    private var didReclaimJournal = false
    private nonisolated let reclaimScheduled = OSAllocatedUnfairLock(initialState: false)
    private var isClosed = false

    var cachedGuideByteCount: Int { get async { await guideTransfer.cachedGuideByteCount } }
    var pendingCatalogRequestCount: Int { refreshWaiters.count }
    var pendingRefreshAdmissionCount: Int { get async { await session.pendingRefreshAdmissionCount } }

    #if DEBUG
    private var beforeLiveLineupReadForTesting: (@Sendable () -> Void)?
    private nonisolated let hasBeforeLiveLineupReadHook = OSAllocatedUnfairLock(initialState: false)

    func setBeforeBackgroundAuthFailureCommitForTesting(_ hook: (@Sendable () async -> Void)?) async {
        await session.setBeforeBackgroundAuthFailureCommitForTesting(hook)
    }

    func setBeforeLiveLineupReadForTesting(_ hook: (@Sendable () -> Void)?) {
        beforeLiveLineupReadForTesting = hook
        hasBeforeLiveLineupReadHook.withLock { $0 = hook != nil }
    }

    func simulateIdleSuspensionForTesting() {
        didReclaimJournal = false
        reclaimScheduled.withLock { $0 = false }
        cachedLineup = nil
        cachedGuideLineup = nil
        catalogReader.suspend()
        try? catalog.closeForSuspension()
    }

    var isAuthenticatedForTesting: Bool { get async { await session.isAuthenticatedForTesting } }
    var hasBackgroundAuthRetryAfterForTesting: Bool { get async { await session.hasBackgroundAuthRetryAfterForTesting } }

    func backdateAuthenticationForTesting(by seconds: TimeInterval) async {
        await session.backdateAuthenticationForTesting(by: seconds)
    }

    func awaitBackgroundAuthenticationForTesting() async {
        await session.awaitBackgroundAuthenticationForTesting()
    }
    #endif

    struct LiveLineupStamp: Equatable, Sendable {
        let handleID: UUID
        let revision: String?
        let dataVersion: Int64
    }

    struct SavedGuideLineup: Sendable {
        let stamp: LiveLineupStamp
        let revision: String?
        let ordered: [IPTVProvider.IPTVGuideChannel]
        let byID: [String: IPTVProvider.IPTVGuideChannel]
    }

    struct SavedGuideInputs: Sendable {
        let lineup: SavedGuideLineup
        let providerURLs: [URL]
    }

    enum PublishedGuideInputsLookup: Sendable {
        case hit(SavedGuideInputs)
        case blocked
        case miss
    }

    enum PublishedGuideLineupCheck: Sendable {
        case known(Bool)
        case miss
    }

    init(
        credential: IPTVCredential, directory: URL? = nil, configuration: URLSessionConfiguration? = nil,
        storageLifecycle: ApplicationStorageLifecycle = .shared,
        liveFormatPreference: XtreamLiveFormatPreference? = nil,
        guideUpdateInterval: @escaping @Sendable () -> TimeInterval? = { IPTVClient.minimumListingInterval },
        progress: @escaping @Sendable (IPTVImportProgress) -> Void = { _ in }
    ) throws {
        self.credential = credential
        self.guideUpdateInterval = guideUpdateInterval
        self.liveFormatPreference = liveFormatPreference
        self.storageLifecycle = storageLifecycle
        artworkSecrets = IPTVRedirectPolicy.protectedValues(url: credential.address, headers: credential.headers)
            + [credential.password].filter { !$0.isEmpty }
        let source = credential.identity
        self.progress = { update in
            progress(update)
            ServerCatalogImportActivity.report(source: source, stage: update.stage.activityStage, entries: update.entries)
        }
        let http = IPTVHTTP(configuration: configuration, sensitiveValues: [credential.password])
        self.http = http
        let directory = directory ?? (credential.mode == .file
            ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("IPTVCatalogs", isDirectory: true)
            : IPTVCatalogStorage.cacheDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let catalogURL = directory.appendingPathComponent(credential.identity.uuidString + ".sqlite")
        let catalogKeyData = credential.catalogKey
        let initialXtreamGuideURL = credential.mode == .xtream
            ? try? IPTVAccountSession.makeEndpoint(credential: credential, portal: credential.address, file: "xmltv.php")
            : nil
        let catalogReader = IPTVCatalogReader(
            credential: credential,
            catalogFileURL: catalogURL,
            catalogKeyData: catalogKeyData,
            storageLifecycle: storageLifecycle,
            xtreamGuideURL: initialXtreamGuideURL
        )
        self.catalogReader = catalogReader
        let session = IPTVAccountSession(
            credential: credential,
            http: http,
            storageLifecycle: storageLifecycle,
            onAuthenticated: { catalogReader.setSavedGuideRevoked(false) }
        )
        self.session = session
        self.portalPool = session.portalPool
        let clientBox = IPTVClientBox()
        self.guideTransfer = IPTVGuideTransfer(
            credential: credential,
            http: http,
            session: session,
            catalogReader: catalogReader,
            storageLifecycle: storageLifecycle,
            isBackgroundVODRefresh: {
                await clientBox.get()?.isBackgroundVODRefresh() ?? false
            },
            writePersistedBackoff: { raw in
                await clientBox.get()?.writeGuideBackoffState(raw)
            },
            lookupChannel: { id in
                guard let client = clientBox.get() else { throw CancellationError() }
                return try await client.record(id)
            }
        )
        catalog = try IPTVCatalog(
            url: catalogURL,
            key: catalogKeyData,
            storageLifecycle: storageLifecycle
        )
        clientBox.set(self)
        storageLifecycle.register(self)
    }

    private nonisolated func scheduleReclaimJournalOnce() {
        let shouldSchedule = reclaimScheduled.withLock { flag in
            guard !flag else { return false }
            flag = true
            return true
        }
        guard shouldSchedule else { return }
        Task { try? await self.reclaimJournalOnce() }
    }

    private func reclaimJournalOnce() throws {
        try storageLifecycle.checkAccess()
        guard !isClosed else { return }
        if awaitsLegacyGuideDiscovery == nil {
            awaitsLegacyGuideDiscovery = try credential.mode == .playlist
                && !credential.automaticallyDiscoversGuides && credential.explicitGuideURLs.isEmpty
                && catalog.state(Self.playlistCatalogScope) == nil
        }
        guard !didReclaimJournal else { return }
        didReclaimJournal = catalog.reclaimJournal()
    }

    func prepareForSuspension() async {
        guard !storageLifecycle.isActive else { return }
        refresh?.cancel()
        titleMatching?.cancel()
        didReclaimJournal = false
        reclaimScheduled.withLock { $0 = false }
        cachedLineup = nil
        cachedGuideLineup = nil
        catalogReader.suspend()
        do { try catalog.closeForSuspension() }
        catch { PlozzLog.networking.error("IPTV catalogue suspension close failed") }
        await session.prepareForSuspension()
        await guideTransfer.prepareForSuspension()
    }

    func cancel() async {
        isClosed = true
        catalogReader.close()
        refresh?.cancel()
        titleMatching?.cancel()
        http.cancel()
        await session.cancel()
        await guideTransfer.cancel()
    }

    private func isBackgroundVODRefresh() -> Bool {
        refreshHasBackgroundOwner && (refreshScope == "movies" || refreshScope == "series")
    }

    private func writeGuideBackoffState(_ raw: String?) {
        if let raw {
            try? catalog.setState(Self.guideBackoffStateKey, raw)
        } else {
            try? catalog.removeState(Self.guideBackoffStateKey)
        }
    }

    func authenticate() async throws {
        try reclaimJournalOnce()
        IPTVSetupDiagnostics.current?.advance(to: .authentication)
        if credential.mode == .file {
            guard try catalog.state("playlist") != nil else { throw IPTVError.fileUnavailable }
            catalogReader.setSavedGuideRevoked(false)
            return
        }
        if credential.mode == .playlist {
            try await session.authenticatePlaylist()
            return
        }
        try await session.authenticateAccount()
    }

    nonisolated func warmPortals(using pooledHTTP: IPTVHTTP, timeout: TimeInterval = 3.0) async {
        await session.warmPortals(using: pooledHTTP, timeout: timeout)
    }

    private func scheduleBackgroundRefresh(forItemID id: String) {
        let library = id.hasPrefix("movie:") ? "movies"
            : (id.hasPrefix("series:") || id.hasPrefix("season:") || id.hasPrefix("episode:")) ? "series" : "live"
        scheduleBackgroundRefresh(library: library)
    }

    private func scheduleBackgroundRefresh(library: String) {
        guard !isClosed, storageLifecycle.isActive, credential.mode != .file else { return }
        let scope = credential.mode == .playlist ? Self.playlistCatalogScope : library
        guard refresh == nil, refreshRetryAfter[scope].map({ $0 <= Date() }) != false else { return }
        startRefresh(library, scope: scope, background: true)
    }

    func ensureCatalog(_ library: String, force: Bool = false) async throws {
        try reclaimJournalOnce()
        if credential.mode == .file {
            try await authenticate()
            return
        }
        let scope = credential.mode == .playlist ? Self.playlistCatalogScope : library
        while true {
            try Task.checkCancellation()
            if !force, let committedAt = try IPTVCatalogReader.catalogCommittedAt(scope, using: catalog) {
                let needsGuideDiscovery = try credential.mode == .playlist
                    && !credential.automaticallyDiscoversGuides && credential.explicitGuideURLs.isEmpty
                    && catalog.state(Self.playlistCatalogScope) == nil
                let ceiling = credential.mode == .xtream && scope == "live" ? Self.maximumSavedLiveLineupAge
                    : max(guideUpdateInterval() ?? Self.maximumSavedLiveLineupAge, Self.minimumListingInterval)
                let refreshesWhenRead = Date().timeIntervalSince(committedAt) >= ceiling
                if !isClosed, needsGuideDiscovery || refreshesWhenRead, refresh == nil,
                   refreshRetryAfter[scope].map({ $0 <= Date() }) != false {
                    startRefresh(library, scope: scope, background: true)
                }
                return
            }
            if refresh != nil {
                let sameScope = refreshScope == scope
                try await waitForRefresh()
                if sameScope { return }
            } else {
                startRefresh(library, scope: scope, background: false)
                try await waitForRefresh()
                return
            }
        }
    }

    func refreshSavedLiveLineup(olderThan interval: TimeInterval) async throws -> Date? {
        guard credential.mode == .xtream,
              let committedAt = try IPTVCatalogReader.catalogCommittedAt("live", using: catalog) else { return nil }
        guard Date().timeIntervalSince(committedAt) >= interval else {
            return committedAt.addingTimeInterval(interval)
        }
        while refresh != nil {
            let isLive = refreshScope == "live"
            do { try await waitForRefresh() }
            catch {
                try Task.checkCancellation()
                if isLive { throw error }
            }
            if isLive {
                return (try IPTVCatalogReader.catalogCommittedAt("live", using: catalog) ?? Date())
                    .addingTimeInterval(interval)
            }
        }
        try Task.checkCancellation()
        if let retry = refreshRetryAfter["live"], retry > Date() { return retry }
        startRefresh("live", scope: "live", background: true)
        try await waitForRefresh()
        return (try IPTVCatalogReader.catalogCommittedAt("live", using: catalog) ?? Date())
            .addingTimeInterval(interval)
    }

    private func startRefresh(_ library: String, scope: String, background: Bool) {
        refreshScope = scope
        refreshHasBackgroundOwner = background
        refresh = Task {
            let started = ContinuousClock.now
            let diagnosticIDs: [LiveTVSourceDiagnostics.Identity: String] = [
                .catalog: credential.identity.uuidString, .request: UUID().uuidString
            ]
            LiveTVSourceDiagnostics.shared.record(
                .catalogRefreshStarted, identities: diagnosticIDs, flags: [.background: background]
            )
            let performance = PerformanceDiagnostics.shared.begin(.playlistImport, provider: .iptv)
            let metrics = IPTVPerformanceMetrics()
            HandoffDiagnostics.emit("IPTV catalogRefresh begin background=\(background) library=\(scope == Self.playlistCatalogScope ? "playlist" : library)")
            let result: Result<Void, Error>
            do {
                try await IPTVHTTP.$performanceMetrics.withValue(metrics) {
                    try await self.importCatalog(library)
                }
                self.refreshRetryAfter[scope] = nil
                result = .success(())
                performance?.finish(.succeeded, metrics: metrics.snapshot)
                recordCatalogRefresh(diagnosticIDs, metrics: metrics, started: started, error: nil)
                HandoffDiagnostics.emit("IPTV catalogRefresh complete elapsed=\(started.duration(to: .now))")
            } catch {
                self.refreshRetryAfter[scope] = error is CancellationError ? nil : Date().addingTimeInterval(60)
                performance?.finish(
                    IPTVPerformanceMetrics.outcome(for: error), metrics: metrics.snapshot
                )
                let reason = IPTVSetupDiagnostic.Failure.sanitized(error).reason.rawValue
                recordCatalogRefresh(diagnosticIDs, metrics: metrics, started: started, error: error)
                PlozzLog.networking.error("IPTV catalogue refresh failed reason=\(reason)")
                HandoffDiagnostics.emit("IPTV catalogRefresh failed reason=\(reason) elapsed=\(started.duration(to: .now))")
                result = .failure(error)
            }
            if awaitsLegacyGuideDiscovery == true, scope == Self.playlistCatalogScope {
                guideDiscoveryResult = result
            }
            self.refresh = nil
            self.refreshScope = nil
            self.refreshHasBackgroundOwner = false
            let waiters = self.refreshWaiters.values
            self.refreshWaiters.removeAll()
            for waiter in waiters { waiter.resume(with: result) }
        }
    }

    private func recordCatalogRefresh(
        _ identities: [LiveTVSourceDiagnostics.Identity: String], metrics: IPTVPerformanceMetrics,
        started: ContinuousClock.Instant, error: (any Error)?
    ) {
        let snapshot = metrics.snapshot
        let elapsed = started.duration(to: .now).components
        LiveTVSourceDiagnostics.shared.record(
            .catalogRefreshFinished, identities: identities,
            counts: [
                .entries: snapshot.items ?? 0, .bytes: snapshot.bytes ?? 0, .requests: snapshot.requests ?? 0,
                .elapsedMilliseconds: Int(elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000),
                .waiters: refreshWaiters.count
            ],
            flags: [.failed: error != nil, .cancelled: Task.isCancelled], error: error
        )
    }

    private func waitForRefresh() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                refreshWaiters[id] = continuation
            }
            try Task.checkCancellation()
        } onCancel: {
            Task { await self.cancelRefreshWaiter(id) }
        }
    }

    private func cancelRefreshWaiter(_ id: UUID) {
        refreshWaiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
        if refreshWaiters.isEmpty, !refreshHasBackgroundOwner { refresh?.cancel() }
    }

    private func importCatalog(_ library: String) async throws {
        let admission = try await session.acquireRefreshWork(.catalog)
        do {
            try await performImportCatalog(library)
        } catch {
            await session.releaseRefreshWork(admission)
            throw error
        }
        await session.releaseRefreshWork(admission)
    }

    private func performImportCatalog(_ library: String) async throws {
        defer { ServerCatalogImportActivity.finish(source: credential.identity) }
        let diagnostic = IPTVSetupDiagnostics.current
        if credential.mode == .xtream {
            try await session.ensureCatalogAuthentication()
        }
        diagnostic?.advance(to: credential.mode == .playlist ? .playlist
            : library == "movies" ? .movies : library == "series" ? .series : .channels)
        let importLibrary = credential.mode == .playlist ? nil : library
        let importID = try catalog.beginImport(library: importLibrary)
        var listingFingerprint: String?
        var stagedLiveEntries: [String: IPTVLineupEntry]? = (credential.mode == .playlist || library == "live") ? [:] : nil
        defer {
            catalog.discardImport(importID)
            didReclaimJournal = false
        }
        if credential.mode == .playlist {
            var playlistLive: [String: IPTVLineupEntry] = [:]
            try await importPlaylist(importID: importID, stagedLiveEntries: &playlistLive)
            stagedLiveEntries = playlistLive
        } else {
            let action: String
            switch library {
            case "movies": action = "get_vod_streams"
            case "series": action = "get_series"
            case "live": action = "get_live_streams"
            default: throw IPTVError.unsupported
            }
            let stage: IPTVImportProgress.Stage = library == "movies" ? .movies : library == "series" ? .series : .channels
            progress(IPTVImportProgress(stage: stage, entries: 0))
            let categories = try await categories(library: library)
            var count = 0
            var unnamedCount = 0
            var fingerprint = IPTVListingFingerprint()
            defer {
                diagnostic?.record(entries: count)
                IPTVHTTP.performanceMetrics?.record(items: count)
            }
            var attemptedImport = false
            var copies = IPTVCopySupersession()
            var prefixes = IPTVWordPrefixes()
            let authSnap = session.authSnapshot()
            let decoder = JSONDecoder()
            try await withPortalFailover { portal in
                if attemptedImport {
                    try self.catalog.restartImport()
                    stagedLiveEntries?.removeAll(keepingCapacity: true)
                }
                attemptedImport = true
                count = 0
                unnamedCount = 0
                fingerprint = IPTVListingFingerprint()
                copies = IPTVCopySupersession()
                prefixes = IPTVWordPrefixes()
                var parser = IPTVJSONArrayStream()
                try await self.streamChunks(url: try self.session.endpoint(action: action, portal: portal)) { data in
                    try self.catalog.checkImport(importID)
                    try self.catalog.withStagingBatch {
                        try parser.append(data) { bytes in
                            let value = try decoder.decode(IPTVObject.self, from: bytes)
                            let entry = try IPTVMapping.listEntry(
                                value, library: library, categories: categories,
                                archiveTimeZone: authSnap.archiveTimeZone, outputFormats: authSnap.liveFormats
                            )
                            let sanitized = self.sanitizedArtwork(entry)
                            try self.stageListing(sanitized, library: library)
                            if library == "live" {
                                stagedLiveEntries?[sanitized.item.id] = IPTVLineupEntry(sanitized)
                            }
                            fingerprint.add(entry)
                            if library != "live" {
                                copies.add(entry, isLowGrade: IPTVMapping.isLowGradeCopy(value))
                                prefixes.add(entry)
                            }
                            if value.text("name") == nil { unnamedCount += 1 }
                            count += 1
                            if count.isMultiple(of: 1_000) { self.progress(IPTVImportProgress(stage: stage, entries: count)) }
                        }
                    }
                }
                try parser.finish()
                for entry in prefixes.titled {
                    try self.stageListing(self.sanitizedArtwork(IPTVMapping.keepingWordPrefix(entry)), library: library)
                }
                for id in copies.superseded() {
                    try self.catalog.dropFromImport(id)
                    stagedLiveEntries?.removeValue(forKey: id)
                }
            }
            if unnamedCount > 0 {
                PlozzLog.networking.info("IPTV catalogue contains \(unnamedCount) unnamed entries; using source IDs for display")
            }
            progress(IPTVImportProgress(stage: stage, entries: count))
            listingFingerprint = fingerprint.text
        }
        try catalog.checkImport(importID)
        diagnostic?.advance(to: .catalogCommit)
        let wroteLineup = try catalog.commitImport(
            library: importLibrary,
            scope: credential.mode == .playlist ? Self.playlistCatalogScope : library,
            listingFingerprint: listingFingerprint,
            stagedLiveEntries: stagedLiveEntries
        ) { progress(IPTVImportProgress(stage: .catalogCommit, entries: $0)) }
        if credential.mode == .playlist || library == "live" {
            cachedLineup = nil
            cachedGuideLineup = nil
            catalogReader.clearPublishedSavedGuide(unrevoke: true)
            if !wroteLineup {
                prepareLiveLineup()
            }
        }
    }

    private func stageListing(_ entry: IPTVRecord, library: String) throws {
        try catalog.stage(entry)
        guard library != "live", let stamp = try catalog.detailsStamp(entry.item.id) else { return }
        let current = stamp.hasPrefix(Self.detailsFormat) ? Self.detailsStamp(entry.listingStamp)
            : Self.identityStamp(entry.listingStamp)
        if stamp == current {
            try catalog.keepForImport(entry.item.id)
        } else if IPTVMapping.listingIdentity(stamp) == IPTVMapping.listingIdentity(current) {
            let refreshed = try IPTVMapping.refreshed(catalog.record(entry.item.id), from: entry)
            try catalog.refreshForImport(refreshed, stamp: current)
        }
    }

    private func categories(library: String) async throws -> [String: String] {
        let action = library == "movies" ? "get_vod_categories"
            : library == "series" ? "get_series_categories" : "get_live_categories"
        var result: [String: String] = [:]
        do {
            let decoder = JSONDecoder()
            try await withPortalFailover { portal in
                result.removeAll(keepingCapacity: true)
                var parser = IPTVJSONArrayStream()
                try await self.streamChunks(url: try self.session.endpoint(action: action, portal: portal)) { data in
                    try parser.append(data) { bytes in
                        let value = try decoder.decode(IPTVObject.self, from: bytes)
                        guard let id = value.text("category_id"), let name = value.text("category_name") else {
                            throw IPTVError.malformed
                        }
                        result[id] = name
                    }
                }
                try parser.finish()
            }
        } catch AppError.notFound {
            PlozzLog.networking.info("IPTV provider does not expose category names")
        }
        return result
    }

    func importFile(_ url: URL) async throws {
        guard credential.mode == .file, url.isFileURL else { throw IPTVError.invalidAddress }
        let performance = PerformanceDiagnostics.shared.begin(.playlistImport, provider: .iptv)
        let metrics = performance == nil ? nil : IPTVPerformanceMetrics()
        do {
            try await IPTVHTTP.$performanceMetrics.withValue(metrics) {
                try await importFileContents(url)
            }
            performance?.finish(.succeeded, metrics: metrics?.snapshot ?? .init())
        } catch {
            performance?.finish(IPTVPerformanceMetrics.outcome(for: error), metrics: metrics?.snapshot ?? .init())
            throw error
        }
    }

    private func importFileContents(_ url: URL) async throws {
        IPTVSetupDiagnostics.current?.advance(to: .playlist)
        defer { ServerCatalogImportActivity.finish(source: credential.identity) }
        let importID = try catalog.beginImport(library: nil)
        defer { catalog.discardImport(importID) }
        var stagedLiveEntries: [String: IPTVLineupEntry] = [:]
        try await importPlaylist(fileURL: url, importID: importID, stagedLiveEntries: &stagedLiveEntries)
        try catalog.checkImport(importID)
        IPTVSetupDiagnostics.current?.advance(to: .catalogCommit)
        let wroteLineup = try catalog.commitImport(
            library: nil, scope: "playlist", stagedLiveEntries: stagedLiveEntries
        ) {
            progress(IPTVImportProgress(stage: .catalogCommit, entries: $0))
        }
        cachedLineup = nil
        cachedGuideLineup = nil
        catalogReader.clearPublishedSavedGuide(unrevoke: true)
        if !wroteLineup {
            prepareLiveLineup()
        }
    }

    private func importPlaylist(
        fileURL: URL? = nil, importID: UUID, stagedLiveEntries: inout [String: IPTVLineupEntry]
    ) async throws {
        let diagnostic = IPTVSetupDiagnostics.current
        let origin: URL
        let stream: IPTVHTTPChunkStream?
        if fileURL != nil {
            origin = credential.address
            stream = nil
        } else {
            let url = GoogleDrivePlaylistURL.downloadURL(for: credential.address)
            let response: (IPTVHTTPChunkStream, HTTPURLResponse)
            if IPTVCredential.sameOrigin(credential.primaryServerAddress, url),
               await portalPool.hasAlternates {
                response = try await session.withPortalFailover { portal in
                    let target = IPTVPortalPool.rewriting(url, from: self.credential.primaryServerAddress, to: portal) ?? url
                    return try await self.http.chunks(url: target, headers: self.credential.headers(for: target))
                }
            } else {
                response = try await http.chunks(url: url, headers: credential.headers(for: url))
            }
            stream = response.0
            origin = response.1.url ?? credential.address
        }
        defer { stream?.cancel() }
        var parser = M3UPlaylistParser(
            baseURL: fileURL == nil ? origin : nil, permitsAuthenticationHeaders: true
        ).makeCatalogStream()
        var count = 0
        defer {
            diagnostic?.record(entries: count, playlistBytes: parser.byteCount)
            IPTVHTTP.performanceMetrics?.record(items: count, bytes: parser.byteCount)
        }
        progress(IPTVImportProgress(stage: .playlist, entries: 0))
        var collidedLiveIDs = Set<String>()
        var identitySecrets = Set(artworkSecrets + [credential.username, credential.password])
        if let authorization = credential.headers.first(where: { $0.key.lowercased() == "authorization" })?.value,
           authorization.lowercased().hasPrefix("basic "),
           let bytes = Data(base64Encoded: String(authorization.dropFirst(6))),
           let pair = String(data: bytes, encoding: .utf8), let colon = pair.firstIndex(of: ":") {
            identitySecrets.insert(String(pair[..<colon]))
            identitySecrets.insert(String(pair[pair.index(after: colon)...]))
        }
        func persist(_ entries: [M3UPlaylistParser.CatalogEntry], into liveEntries: inout [String: IPTVLineupEntry]) throws {
            try catalog.checkImport(importID)
            guard !entries.isEmpty else { return }
            try catalog.withStagingBatch {
                for entry in entries {
                    for record in IPTVMapping.playlistEntry(entry) {
                        if record.isLive, entry.hasExplicitName {
                            let sanitized = sanitizedArtwork(record)
                            try catalog.insertPlaylistLive(
                                sanitized, secrets: identitySecrets, collidedIDs: &collidedLiveIDs
                            ) { stored, renamedPrevious in
                                if let renamedPrevious {
                                    liveEntries.removeValue(forKey: renamedPrevious.oldID)
                                    liveEntries[renamedPrevious.record.item.id] = IPTVLineupEntry(renamedPrevious.record)
                                }
                                liveEntries[stored.item.id] = IPTVLineupEntry(stored)
                            }
                        } else {
                            let sanitized = sanitizedArtwork(record)
                            try catalog.insert(
                                sanitized,
                                overwrite: record.item.kind != .series && record.item.kind != .season,
                                into: .incoming
                            )
                            if sanitized.isLive {
                                liveEntries[sanitized.item.id] = IPTVLineupEntry(sanitized)
                            }
                        }
                    }
                    count += 1
                    if count.isMultiple(of: 10_000) {
                        LiveTVSourceDiagnostics.shared.record(
                            .catalogProgress, identities: [.catalog: credential.identity.uuidString],
                            counts: [.entries: count, .bytes: parser.byteCount]
                        )
                    }
                    if count.isMultiple(of: 1_000) { progress(IPTVImportProgress(stage: .playlist, entries: count)) }
                }
            }
        }
        if let fileURL {
            let file = try FileHandle(forReadingFrom: fileURL)
            defer {
                do { try file.close() }
                catch { PlozzLog.networking.error("IPTV playlist file could not be closed") }
            }
            while let data = try file.read(upToCount: 65_536), !data.isEmpty {
                try Task.checkCancellation()
                try parser.append(data)
                try persist(parser.takeCatalogEntries(), into: &stagedLiveEntries)
                await Task.yield()
            }
        } else if let stream {
            while let data = try await stream.nextChunk() {
                try Task.checkCancellation()
                if data.isEmpty { continue }
                try parser.append(data)
                try persist(parser.takeCatalogEntries(), into: &stagedLiveEntries)
                await Task.yield()
            }
        }
        do {
            let result = try parser.finish()
            diagnostic?.record(skippedEntries: result.skippedEntryCount)
            try persist(parser.takeCatalogEntries(), into: &stagedLiveEntries)
            progress(IPTVImportProgress(stage: .playlist, entries: count))
            let guides = credential.explicitGuideURLs.isEmpty
                ? result.declaredGuideURLs : credential.explicitGuideURLs
            for (index, guide) in guides.prefix(32).enumerated() {
                try catalog.insert(IPTVRecord(
                    item: MediaItem(id: String(format: "guide:%02d", index), title: "", kind: .unknown),
                    streamURL: guide
                ), into: .incoming)
            }
            if guides.count > 32 { PlozzLog.networking.error("IPTV playlist declared more than 32 guides") }
            if result.entryCount > 0,
               try catalog.count(where: "kind != ?", values: [MediaItemKind.unknown.rawValue], in: .incoming) == 0 {
                throw IPTVError.empty
            }
        } catch LiveTVSourceImportError.streamManifest {
            guard fileURL == nil, parser.hasPlayableHLSTag else { throw IPTVError.unsupported }
            try catalog.restartImport()
            stagedLiveEntries.removeAll()
            let direct = IPTVRecord(
                item: MediaItem(id: "live:direct", title: origin.host ?? "IPTV", kind: .video, libraryID: "live"),
                streamURL: origin, isLive: true
            )
            try catalog.insert(direct, into: .incoming)
            stagedLiveEntries[direct.item.id] = IPTVLineupEntry(direct)
        }
    }

    private func streamChunks(url: URL, consume: (Data) throws -> Void) async throws {
        let (stream, _) = try await http.chunks(url: url, headers: credential.headers(for: url))
        defer { stream.cancel() }
        var consumedBytes = 0
        defer {
            IPTVHTTP.performanceMetrics?.record(bytes: consumedBytes)
            IPTVGuideDiagnostics.request?.consumed(consumedBytes)
        }
        while let chunk = try await stream.nextChunk() {
            try Task.checkCancellation()
            if chunk.isEmpty { continue }
            consumedBytes += chunk.count
            try consume(chunk)
            await Task.yield()
        }
        try Task.checkCancellation()
    }

    private func withPortalFailover<T>(
        failOverOnNotFound: Bool = false,
        _ operation: (URL) async throws -> T
    ) async throws -> T {
        let candidates = await portalPool.orderedPortals()
        for (offset, portal) in candidates.enumerated() {
            let isLast = offset == candidates.count - 1
            do {
                let result = try await operation(portal)
                await portalPool.recordSuccess(portal)
                return result
            } catch {
                let canFailOver = IPTVPortalPool.shouldFailOver(after: error)
                    || (failOverOnNotFound && error as? AppError == .notFound)
                guard !isLast, !Task.isCancelled, !(error is CancellationError), canFailOver else {
                    throw error
                }
                await portalPool.recordFailure(portal)
                let fromIdx = await portalPool.index(of: portal) ?? offset
                let toIdx = await portalPool.index(of: candidates[offset + 1]) ?? (offset + 1)
                PlozzLog.networking.info("IPTV_PORTAL event=apiFailover from=\(fromIdx) to=\(toIdx)")
            }
        }
        throw IPTVError.invalidAddress
    }

    nonisolated func page(library: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        if let hit = try catalogReader.pageOffActor(
            library: library, kind: kind, page: page, guideUpdateInterval: guideUpdateInterval
        ) {
            scheduleReclaimJournalOnce()
            if hit.needsBackgroundRefresh {
                Task { await self.scheduleBackgroundRefresh(library: library) }
            }
            return hit.value
        }
        return try await pageOnActor(library: library, kind: kind, page: page)
    }

    private func pageOnActor(library: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        try await ensureCatalog(library)
        guard page.filters.isEmpty else { throw IPTVError.unsupported }
        let field: String
        switch page.sort.field {
        case .name: field = "title COLLATE NOCASE"
        case .dateAdded: field = "added"
        case .year: field = "year"
        default: throw IPTVError.unsupported
        }
        let values = [library, kind.rawValue]
        let predicate = "library = ? AND kind = ?"
        let order = field + (page.sort.direction == .descending ? " DESC" : " ASC") + ", id"
        let records = try catalog.records(
            where: predicate, values: values, order: order,
            start: page.startIndex, limit: page.limit
        )
        let items = try records.map { record -> MediaItem in
            var item = record.item
            let detailsFetched = try catalog.detailsFetched(item.id)
            item.catalogIdentityIsComplete = IPTVCatalogReader.hasStrongListingID(item) || detailsFetched
            return item
        }
        return MediaPage(
            items: items, startIndex: page.startIndex,
            totalCount: try catalog.count(where: predicate, values: values)
        )
    }

    nonisolated func search(_ query: String, libraries: [String], limit: Int) async throws -> [MediaItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        if let hit = try catalogReader.searchOffActor(
            trimmed, libraries: libraries, limit: limit, guideUpdateInterval: guideUpdateInterval
        ) {
            scheduleReclaimJournalOnce()
            for staleLibrary in hit.staleLibraries {
                Task { await self.scheduleBackgroundRefresh(library: staleLibrary) }
            }
            return hit.items
        }
        return try await searchOnActor(trimmed, libraries: libraries, limit: limit)
    }

    private func searchOnActor(_ query: String, libraries: [String], limit: Int) async throws -> [MediaItem] {
        for library in libraries {
            try await ensureCatalog(library)
        }
        return try catalog.searchVOD(query, libraries: libraries, limit: limit)
    }

    nonisolated func liveChannelCount() async throws -> Int {
        if let hit = try catalogReader.liveChannelCountOffActor(guideUpdateInterval: guideUpdateInterval) {
            scheduleReclaimJournalOnce()
            if hit.needsBackgroundRefresh {
                Task { await self.scheduleBackgroundRefresh(library: "live") }
            }
            return hit.value
        }
        return try await liveChannelCountOnActor()
    }

    private func liveChannelCountOnActor() async throws -> Int {
        try await ensureCatalog("live")
        return try catalog.count(where: "live = 1")
    }

    nonisolated func hasItems(in library: String, kind: MediaItemKind) async throws -> Bool {
        if let hit = try catalogReader.hasItemsOffActor(
            in: library, kind: kind, guideUpdateInterval: guideUpdateInterval
        ) {
            scheduleReclaimJournalOnce()
            if hit.needsBackgroundRefresh {
                Task { await self.scheduleBackgroundRefresh(library: library) }
            }
            return hit.value
        }
        return try await hasItemsOnActor(in: library, kind: kind)
    }

    private func hasItemsOnActor(in library: String, kind: MediaItemKind) async throws -> Bool {
        try await ensureCatalog(library)
        return try catalog.count(where: "library = ? AND kind = ?", values: [library, kind.rawValue]) > 0
    }

    nonisolated func playedFacts(for items: [MediaItem]) async throws -> [String: PlayedStreamFacts] {
        try catalogReader.playedFactsOffActor(for: items)
    }

    func record(_ id: String, details: Bool = false, episodes: Bool = true) async throws -> IPTVRecord {
        let library = id.hasPrefix("movie:") ? "movies"
            : (id.hasPrefix("series:") || id.hasPrefix("season:") || id.hasPrefix("episode:")) ? "series" : "live"
        try await ensureCatalog(library)
        var record: IPTVRecord
        do { record = try catalog.record(id) }
        catch AppError.notFound {
            let parts = id.split(separator: ":")
            guard credential.mode == .xtream, parts.count == 3,
                  parts[0] == "episode" || parts[0] == "season" else { throw AppError.notFound }
            try await loadSeries(catalog.record("series:" + parts[1]))
            record = try catalog.record(id)
        }
        if details, credential.mode == .xtream, let nativeID = record.streamID {
            if record.item.kind == .movie, try !detailsAreCurrent(id) {
                let data = try await session.withPortalFailover { portal in
                    try await self.session.object(url: try self.session.endpoint(action: "get_vod_info", extra: [
                        URLQueryItem(name: "vod_id", value: nativeID)
                    ], portal: portal))
                }
                record = IPTVMapping.enrich(record, with: data.object("info"))
                if let container = data.object("movie_data").text("container_extension") {
                    record.container = container
                    record.item.mediaInfo?.container = container.lowercased()
                }
                if refreshScope == "movies", let refresh { await refresh.value }
                record = sanitizedArtwork(record)
                try store(record)
                try catalog.markDetailsFetched(id, library: "movies", stamp: Self.detailsStamp(record.listingStamp))
            } else if record.item.kind == .series {
                if episodes { try await loadSeriesIfNeeded(record) }
                else if try !catalog.detailsFetched(id) { try await loadSeries(record, storesEpisodes: false) }
                record = try catalog.record(id)
            }
        }
        return record
    }

    private func loadSeriesIfNeeded(_ series: IPTVRecord) async throws {
        let id = series.item.id
        let isStored = try detailsAreCurrent(id)
        if isStored {
            if IPTVMapping.listsChangeDate(series.listingStamp) { return }
            if let checked = undatedSeriesCheckedAt[id],
               Date().timeIntervalSince(checked) < Self.undatedSeriesInterval { return }
        }
        undatedSeriesCheckedAt[id] = Date()
        do { try await loadSeries(series) } catch {
            guard isStored, !Task.isCancelled else {
                undatedSeriesCheckedAt[id] = nil
                throw error
            }
            PlozzLog.networking.error("IPTV series could not be checked for new episodes")
        }
    }

    private func loadSeries(_ series: IPTVRecord, storesEpisodes: Bool = true) async throws {
        guard let nativeID = series.streamID else { throw AppError.notFound }
        let data = try await session.withPortalFailover { portal in
            try await self.session.object(url: try self.session.endpoint(action: "get_series_info", extra: [
                URLQueryItem(name: "series_id", value: nativeID)
            ], portal: portal))
        }
        let episodes: IPTVObject
        switch data["episodes"] {
        case .object(let values): episodes = values
        case .array(let values) where values.isEmpty: episodes = [:]
        default: throw IPTVError.malformed
        }
        if let refresh { try await refresh.value }
        try catalog.execute("BEGIN IMMEDIATE")
        do {
            let enriched = IPTVMapping.enrich(series, with: data.object("info"))
            try store(enriched)
            try catalog.markDetailsFetched(
                enriched.item.id, library: "series",
                stamp: storesEpisodes ? Self.detailsStamp(enriched.listingStamp)
                    : Self.identityStamp(enriched.listingStamp)
            )
            for (seasonKey, values) in episodes where storesEpisodes {
                guard let seasonNumber = Int(seasonKey), seasonNumber >= 0,
                      seasonNumber <= 10_000, case .array(let entries) = values else { throw IPTVError.malformed }
                let season = IPTVMapping.season(enriched, number: seasonNumber)
                try store(season)
                for entry in entries {
                    try Task.checkCancellation()
                    try store(IPTVMapping.episode(entry.object, series: enriched, season: season))
                }
            }
            try catalog.execute("COMMIT")
        } catch {
            do { try catalog.execute("ROLLBACK") }
            catch { PlozzLog.networking.error("IPTV series rollback failed") }
            throw error
        }
    }

    static func detailsStamp(_ listingStamp: String?) -> String { detailsFormat + (listingStamp ?? "") }

    static func identityStamp(_ listingStamp: String?) -> String { "identity\u{1F}" + (listingStamp ?? "") }

    private func detailsAreCurrent(_ id: String) throws -> Bool {
        try catalog.detailsStamp(id)?.hasPrefix(Self.detailsFormat) == true
    }

    func listingFingerprint() async throws -> String? {
        var parts: [String] = []
        for library in ["movies", "series"] {
            try await ensureCatalog(library)
            let scope = credential.mode == .playlist ? Self.playlistCatalogScope : library
            guard let part = try catalog.state("\(scope)-listing")
                    ?? (credential.mode == .xtream ? nil : catalog.state("\(scope)-revision")) else { return nil }
            parts.append(part)
        }
        return parts.joined(separator: ";")
    }

    func recordPlayedFacts(_ facts: PlayedStreamFacts, itemID: String) async throws {
        let item = try await record(itemID).item
        guard item.kind == .movie || item.kind == .episode else { return }
        let payload = String(decoding: try JSONEncoder().encode(facts), as: UTF8.self)
        try catalog.storePlayedFacts(payload, id: itemID, revision: IPTVCatalogReader.playedRevision(item))
    }

    func forgetFetchedDetails() throws { try catalog.clearDetailsState() }

    func children(_ id: String) async throws -> [MediaItem] {
        var parent = try await record(id)
        if credential.mode == .xtream {
            if parent.item.kind == .season, let seriesID = parent.item.seriesID { parent = try await record(seriesID) }
            if parent.item.kind == .series { try await loadSeriesIfNeeded(parent) }
        }
        var result: [MediaItem] = []
        while true {
            let page = try catalog.records(
                where: "parent = ?", values: [id],
                order: "ordinal, id", start: result.count, limit: 200
            )
            result += page.map(\.item)
            if page.count < 200 { return result }
            try Task.checkCancellation()
        }
    }

    nonisolated func liveChannels() async throws -> [ServerLiveTVChannel] {
        #if DEBUG
        if hasBeforeLiveLineupReadHook.withLock({ $0 }) {
            return try await liveChannelsOnActor()
        }
        #endif
        if let hit = try catalogReader.committedLiveChannelsOffActor(guideUpdateInterval: guideUpdateInterval) {
            scheduleReclaimJournalOnce()
            if hit.needsBackgroundRefresh {
                Task { await self.scheduleBackgroundRefresh(library: "live") }
            }
            return hit.value
        }
        return try await liveChannelsOnActor()
    }

    private func liveChannelsOnActor() async throws -> [ServerLiveTVChannel] {
        try await ensureCatalog("live")
        return try committedLiveChannels()
    }

    func guideLineup() async throws -> SavedGuideLineup {
        try await ensureCatalog("live")
        guard let lineup = try savedGuideLineup() else { throw AppError.notFound }
        return lineup
    }

    func savedGuideChannels() throws -> [IPTVProvider.IPTVGuideChannel]? {
        try savedGuideLineup()?.ordered
    }

    func guideCatalogRevision() throws -> String? {
        if let revision = try catalog.state("live-revision") { return revision }
        return try catalog.state("live").map { "legacy:\($0)" }
    }

    func committedLineupFingerprints() throws -> (revision: String, channels: [String: String])? {
        guard try savedGuideChannels() != nil else { return nil }
        let revision = try guideCatalogRevision() ?? "legacy"
        var channels: [String: String] = [:]
        for entry in try liveLineup() where channels[entry.id] == nil {
            channels[entry.id] = IPTVMapping.digest([
                entry.title, entry.channelNumber.map(String.init) ?? "", entry.posterURL?.absoluteString ?? "",
                entry.tags.joined(separator: "\u{1E}"), entry.guideID ?? "", entry.guideName ?? "",
                entry.guideCountry ?? "", entry.guideLanguage ?? "", entry.isAdult ? "1" : "0"
            ].joined(separator: "\u{1F}"))
        }
        return (revision, channels)
    }

    func committedLineupRevision() throws -> String? {
        try withLiveLineupSnapshot { stamp in stamp.revision.map { "\($0)#\(stamp.dataVersion)" } }
    }

    nonisolated func committedLineupRevisionOffActor() throws -> String? {
        try catalogReader.committedLineupRevisionOffActor()
    }

    func isCurrentGuideLineup(_ lineup: SavedGuideLineup) throws -> Bool {
        try withLiveLineupSnapshot { current in
            if current.handleID == lineup.stamp.handleID {
                return current == lineup.stamp
            }
            guard let revision = lineup.stamp.revision else { return false }
            return current.revision == revision
        }
    }

    func guideLineupStillMatches(_ lineup: SavedGuideLineup) throws -> Bool {
        if try isCurrentGuideLineup(lineup) { return true }
        let matches = try savedGuideLineup()?.ordered == lineup.ordered
        try Task.checkCancellation()
        return matches
    }

    func savedGuideLineup() throws -> SavedGuideLineup? {
        let lineup: SavedGuideLineup? = try withLiveLineupSnapshot { stamp in
            if stamp.revision != nil, let cachedGuideLineup, cachedGuideLineup.stamp == stamp {
                return cachedGuideLineup
            }
            let scope = credential.mode == .xtream ? "live" : Self.playlistCatalogScope
            let committed = credential.mode == .file
                ? try catalog.state("playlist") != nil
                : try IPTVCatalogReader.catalogCommittedAt(scope, using: catalog) != nil
            guard committed else { return nil }
            let entries = try readLiveLineup(stamp: stamp).entries
            return try IPTVCatalogReader.buildSavedGuideLineup(stamp: stamp, entries: entries)
        }
        try Task.checkCancellation()
        cachedGuideLineup = lineup?.revision == nil ? nil : lineup
        if let lineup, lineup.revision != nil {
            let needsPublish: Bool
            switch (try? catalogReader.publishedSavedGuideInputsLookup()) ?? .blocked {
            case .hit(let existing):
                needsPublish = existing.lineup.stamp.revision != lineup.stamp.revision
                    || (existing.lineup.stamp.handleID == lineup.stamp.handleID
                        && existing.lineup.stamp.dataVersion != lineup.stamp.dataVersion)
            case .miss:
                needsPublish = true
            case .blocked:
                needsPublish = false
            }
            if needsPublish {
                let urls = (try? savedGuideURLs()) ?? []
                catalogReader.publishSavedGuideInputs(SavedGuideInputs(lineup: lineup, providerURLs: urls))
            }
        }
        return lineup
    }

    nonisolated func publishedSavedGuideInputsLookup() throws -> PublishedGuideInputsLookup {
        try catalogReader.publishedSavedGuideInputsLookup()
    }

    nonisolated func checkPublishedGuideLineup(_ lineup: SavedGuideLineup) throws -> PublishedGuideLineupCheck {
        try catalogReader.checkPublishedGuideLineup(lineup)
    }

    nonisolated func savedGuideInputsOffActor() async throws -> SavedGuideInputs? {
        try await catalogReader.savedGuideInputsOffActor()
    }

    nonisolated func isCurrentGuideLineupOffActor(_ lineup: SavedGuideLineup) throws -> Bool {
        try catalogReader.isCurrentGuideLineupOffActor(lineup)
    }

    func savedGuideInputs() throws -> SavedGuideInputs? {
        if case .blocked = try catalogReader.publishedSavedGuideInputsLookup() {
            return nil
        }
        guard let lineup = try savedGuideLineup() else { return nil }
        return SavedGuideInputs(lineup: lineup, providerURLs: (try? savedGuideURLs()) ?? [])
    }

    func savedGuideURLs() throws -> [URL] {
        try IPTVCatalogReader.savedGuideURLs(
            credential: credential,
            xtreamGuideURL: try xtreamGuideURL(),
            using: catalog
        )
    }

    nonisolated func cachedLiveTVCatalog() async throws -> ServerLiveTVCatalogSnapshot? {
        #if DEBUG
        if hasBeforeLiveLineupReadHook.withLock({ $0 }) {
            return try await cachedLiveTVCatalogOnActor()
        }
        #endif
        if let hit = try catalogReader.cachedLiveTVCatalogOffActor() {
            LiveTVSourceDiagnostics.shared.record(
                .catalogRead, identities: [.catalog: credential.identity.uuidString],
                flags: [.committed: true], deduplicate: true
            )
            scheduleReclaimJournalOnce()
            if hit.needsBackgroundRefresh {
                Task { await self.scheduleBackgroundRefresh(library: "live") }
            }
            return hit.value
        }
        return try await cachedLiveTVCatalogOnActor()
    }

    private func cachedLiveTVCatalogOnActor() throws -> ServerLiveTVCatalogSnapshot? {
        let scope = credential.mode == .xtream ? "live" : Self.playlistCatalogScope
        let committed = credential.mode == .file
            ? try catalog.state("playlist") != nil
            : try IPTVCatalogReader.catalogCommittedAt(scope, using: catalog) != nil
        LiveTVSourceDiagnostics.shared.record(
            .catalogRead, identities: [.catalog: credential.identity.uuidString],
            flags: [.committed: committed], deduplicate: true
        )
        guard committed else { return nil }
        if !isClosed, credential.mode == .xtream,
           let savedAt = try IPTVCatalogReader.catalogCommittedAt("live", using: catalog),
           Date().timeIntervalSince(savedAt) >= Self.maximumSavedLiveLineupAge, refresh == nil,
           refreshRetryAfter["live"].map({ $0 <= Date() }) != false {
            startRefresh("live", scope: "live", background: true)
        }
        let supportsGuide = try credential.mode == .xtream || !credential.explicitGuideURLs.isEmpty
            || !credential.extraGuideURLs.isEmpty
            || catalog.count(where: "kind = ?", values: [MediaItemKind.unknown.rawValue]) > 0
        return try ServerLiveTVCatalogSnapshot(channels: committedLiveChannels(), supportsGuide: supportsGuide)
    }

    private func committedLiveChannels() throws -> [ServerLiveTVChannel] {
        #if DEBUG
        beforeLiveLineupReadForTesting?()
        #endif
        let entries = try liveLineup()
        if let channels = cachedLineup?.channels { return channels }
        let channels = IPTVCatalogReader.buildLiveChannels(entries)
        cachedLineup?.channels = channels
        return channels
    }

    private func liveLineup() throws -> [IPTVLineupEntry] {
        let (stamp, read) = try withLiveLineupSnapshot { stamp in
            (stamp, try readLiveLineup(stamp: stamp))
        }
        if let token = read.missingToken {
            do {
                try catalog.execute("BEGIN IMMEDIATE")
                do {
                    if try liveLineupStamp() == stamp {
                        try catalog.saveLineup(read.entries, token: token)
                    }
                    try catalog.execute("COMMIT")
                } catch {
                    try? catalog.execute("ROLLBACK")
                    throw error
                }
            } catch { PlozzLog.networking.error("IPTV lineup copy could not be saved") }
        }
        try Task.checkCancellation()
        if stamp.revision == nil {
            cachedLineup = nil
        } else if cachedLineup?.stamp != stamp {
            cachedLineup = (stamp, read.entries, nil)
        }
        return read.entries
    }

    private func withLiveLineupSnapshot<T>(_ read: (LiveLineupStamp) throws -> T) throws -> T {
        try Task.checkCancellation()
        try catalog.execute("BEGIN")
        do {
            let result = try read(liveLineupStamp())
            try Task.checkCancellation()
            try catalog.execute("COMMIT")
            return result
        } catch {
            try? catalog.execute("ROLLBACK")
            throw error
        }
    }

    private func liveLineupStamp() throws -> LiveLineupStamp {
        let revision = try catalog.state("live-revision")
        return LiveLineupStamp(
            handleID: catalog.instanceID,
            revision: revision,
            dataVersion: try catalog.dataVersion()
        )
    }

    private func readLiveLineup(stamp: LiveLineupStamp) throws -> (entries: [IPTVLineupEntry], missingToken: String?) {
        if stamp.revision != nil, let cachedLineup, cachedLineup.stamp == stamp { return (cachedLineup.entries, nil) }
        return try IPTVCatalogReader.readLineupEntries(using: catalog, stamp: stamp)
    }

    private func prepareLiveLineup() {
        do {
            _ = try liveLineup()
            _ = try savedGuideLineup()
        } catch { PlozzLog.networking.info("IPTV lineup copy was not prepared") }
    }

    nonisolated func delivery(_ id: String) async throws -> IPTVStreamDelivery {
        if let hit = try catalogReader.recordOffActor(id, guideUpdateInterval: guideUpdateInterval) {
            scheduleReclaimJournalOnce()
            if hit.needsBackgroundRefresh {
                Task { await self.scheduleBackgroundRefresh(forItemID: id) }
            }
            return try await delivery(for: hit.value)
        }
        return try await delivery(for: try await record(id))
    }

    nonisolated func delivery(for record: IPTVRecord) async throws -> IPTVStreamDelivery {
        if record.streamURL != nil {
            try storageLifecycle.checkAccess()
            let snap = session.authSnapshot()
            guard !snap.isClosed else { throw CancellationError() }
            return try await session.resolveDelivery(
                for: record, liveFormatPreference: liveFormatPreference, snapshot: snap
            )
        } else if record.streamID != nil {
            try storageLifecycle.checkAccess()
            let snap = session.authSnapshot()
            guard !snap.isClosed else { throw CancellationError() }
            if let authAt = snap.authenticatedAt {
                if Date().timeIntervalSince(authAt) <= 300 {
                    return try await session.resolveDelivery(
                        for: record, liveFormatPreference: liveFormatPreference, snapshot: snap
                    )
                } else if record.isLive {
                    if snap.backgroundAuthRetryAfter.map({ $0 <= Date() }) != false {
                        await session.triggerBackgroundAuthenticationIfNeeded()
                    }
                    return try await session.resolveDelivery(
                        for: record, liveFormatPreference: liveFormatPreference, snapshot: snap
                    )
                } else {
                    try await authenticate()
                    return try await session.resolveDelivery(
                        for: record, liveFormatPreference: liveFormatPreference, snapshot: session.authSnapshot()
                    )
                }
            } else {
                try await authenticate()
                return try await session.resolveDelivery(
                    for: record, liveFormatPreference: liveFormatPreference, snapshot: session.authSnapshot()
                )
            }
        } else {
            throw AppError.notFound
        }
    }

    func replayDelivery(id: String, interval: DateInterval) async throws -> IPTVStreamDelivery {
        if credential.mode == .xtream {
            try reclaimJournalOnce()
            try await session.ensureDeliveryAuthentication(isLive: false)
        }
        var record = try await record(id)
        let now = Date()
        guard record.isLive, let source = record.replay,
              source.availability.playableInterval(start: interval.start, end: interval.end, at: now) == interval
        else { throw ServerLiveTVError.noCompatibleStream }
        let archive: URL
        switch source {
        case .playlist(let template):
            guard credential.mode != .xtream, let live = record.streamURL,
                  let url = template.url(liveURL: live, start: interval.start, end: interval.end, at: now)
            else { throw ServerLiveTVError.noCompatibleStream }
            archive = url
        case .xtream(let availability, let hls):
            let suffix = hls ? "m3u8" : "ts"
            let authSnap = session.authSnapshot()
            guard credential.mode == .xtream, let nativeID = record.streamID, !nativeID.isEmpty,
                  nativeID.utf8.allSatisfy({ (48...57).contains($0) }),
                  authSnap.liveFormats.isEmpty || authSnap.liveFormats.contains(suffix),
                  let zoneID = authSnap.archiveTimeZone, zoneID == availability.xtreamTimeZoneID,
                  let zone = TimeZone(identifier: zoneID) else { throw ServerLiveTVError.noCompatibleStream }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = zone
            formatter.dateFormat = "yyyy-MM-dd:HH-mm"
            archive = try IPTVAccountSession.streamURL(
                on: credential.address, segments: ["timeshift", credential.username, credential.password]
            )
            .appendingPathComponent(String(Int(interval.duration / 60)))
            .appendingPathComponent(formatter.string(from: interval.start))
            .appendingPathComponent(nativeID + "." + suffix)
        }
        record.streamURL = archive
        record.isLive = false
        return try await delivery(for: record)
    }

    func guideURLs() async throws -> [URL] {
        if !credential.explicitGuideURLs.isEmpty { return credential.explicitGuideURLs }
        if let url = try xtreamGuideURL() { return [url] }
        try await ensureCatalog("live")
        return try IPTVCatalogReader.committedPlaylistGuideURLs(using: catalog)
    }

    nonisolated func xtreamGuideURL() throws -> URL? {
        try session.xtreamGuideURL()
    }

    func hasGuideSource() async throws -> Bool {
        if credential.mode == .xtream || !credential.explicitGuideURLs.isEmpty
            || !credential.extraGuideURLs.isEmpty { return true }
        try await ensureCatalog("live")
        return try catalog.count(where: "kind = ?", values: [MediaItemKind.unknown.rawValue]) > 0
    }

    func completeGuideDiscovery() async throws -> Bool? {
        try reclaimJournalOnce()
        guard awaitsLegacyGuideDiscovery == true else { return nil }
        if refresh != nil, refreshScope == Self.playlistCatalogScope {
            try await waitForRefresh()
        } else {
            guard let guideDiscoveryResult else { return nil }
            try guideDiscoveryResult.get()
        }
        try Task.checkCancellation()
        return try catalog.count(where: "kind = ?", values: [MediaItemKind.unknown.rawValue]) > 0
    }

    func guideID(for channelID: String) async throws -> String? {
        let id = try await record(channelID).guideID?.trimmingCharacters(in: .whitespacesAndNewlines)
        return id?.isEmpty == false ? id : nil
    }

    static func guideBackoffDelay(
        after error: any Error, failures: Int, retryAfter: TimeInterval? = nil
    ) -> TimeInterval? {
        IPTVGuideTransfer.guideBackoffDelay(after: error, failures: failures, retryAfter: retryAfter)
    }

    static func guideRetryDelay(after error: any Error, attempt: Int, retryAfter: TimeInterval?) -> TimeInterval? {
        IPTVGuideTransfer.guideRetryDelay(after: error, attempt: attempt, retryAfter: retryAfter)
    }

    nonisolated func hasEmptyGuideAnswer(_ channelID: String) async -> Bool {
        await guideTransfer.hasEmptyGuideAnswer(channelID)
    }

    nonisolated func rememberEmptyGuideAnswer(_ channelID: String) async {
        await guideTransfer.rememberEmptyGuideAnswer(channelID)
    }

    nonisolated func guide(
        channelID: String, from: Date, to: Date, fillingSavedGuide: Bool = false
    ) async throws -> [ServerLiveTVProgramme] {
        try await guideTransfer.guide(channelID: channelID, from: from, to: to, fillingSavedGuide: fillingSavedGuide)
    }

    nonisolated func shortEPGProbe(channelID: String, limit: Int) async -> LiveTVEPGProbeResult {
        await guideTransfer.shortEPGProbe(channelID: channelID, limit: limit)
    }

    nonisolated func guideData(from url: URL, isExtra: Bool = false) async throws -> Data {
        try await guideTransfer.guideData(from: url, isExtra: isExtra)
    }

    nonisolated func guideDocument(
        from url: URL, retainsRawResponse: Bool = false, isExtra: Bool = false
    ) async throws -> XMLTVDownloadedDocument {
        try await guideTransfer.guideDocument(from: url, retainsRawResponse: retainsRawResponse, isExtra: isExtra)
    }

    nonisolated func guideResponse(
        from url: URL, previous: XMLTVGuideCacheMetadata? = nil, retainsRawResponse: Bool = false, isExtra: Bool = false
    ) async throws -> XMLTVGuideResponse {
        try await guideTransfer.guideResponse(
            from: url, previous: previous, retainsRawResponse: retainsRawResponse, isExtra: isExtra
        )
    }

    nonisolated func discardInvalidGuideData(from url: URL, failure: LiveTVSourceImportError) async {
        await guideTransfer.discardInvalidGuideData(from: url, failure: failure)
    }

    nonisolated func discardGuideAnswers() async {
        catalogReader.setSavedGuideRevoked(true)
        await guideTransfer.resetGuideAnswers()
    }

    nonisolated func invalidateGuideCache() async {
        await guideTransfer.invalidateGuideCache()
    }

    nonisolated func isBatchGuideUnavailable() async throws -> Bool {
        try await guideTransfer.isBatchGuideUnavailable()
    }

    private func store(_ record: IPTVRecord, overwrite: Bool = true, into table: IPTVCatalog.Table = .entries) throws {
        try catalog.insert(sanitizedArtwork(record), overwrite: overwrite, into: table)
    }

    private func sanitizedArtwork(_ record: IPTVRecord) -> IPTVRecord {
        guard record.item.posterURL != nil || record.item.seriesPosterURL != nil ||
              record.item.backdropURL != nil || record.item.fallbackArtworkURL != nil else {
            return record
        }
        let secrets: [String]
        if record.streamURL == nil && record.headers.isEmpty {
            secrets = artworkSecrets
        } else {
            secrets = artworkSecrets + IPTVRedirectPolicy.protectedValues(
                url: record.streamURL ?? credential.address, headers: record.headers
            )
        }
        func publicURL(_ url: URL?) -> URL? {
            guard let url else { return nil }
            let text = url.absoluteString.removingPercentEncoding ?? url.absoluteString
            return secrets.contains(where: { text.contains($0) }) ? nil : url
        }
        var result = record
        result.item.posterURL = publicURL(result.item.posterURL)
        result.item.seriesPosterURL = publicURL(result.item.seriesPosterURL)
        result.item.backdropURL = publicURL(result.item.backdropURL)
        result.item.fallbackArtworkURL = publicURL(result.item.fallbackArtworkURL)
        return result
    }
}
