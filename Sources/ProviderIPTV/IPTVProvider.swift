import CoreModels
import CoreNetworking
import Foundation
import Synchronization

public final class IPTVProvider: MediaProvider, CapabilityReporting, MediaSortFieldProviding,
    ServerLiveTVProviding, ProviderHTTPResourceResolving, PlayedStateWriting,
    ResumeStateWriting, ContinueWatchingRemovable, ProviderTeardown, VideoPlaybackSessionReleasing, Sendable {
    public let kind: ProviderKind = .iptv
    public var usesLocalWatchStateOnly: Bool { true }
    public let session: UserSession
    public var trackerWatchHistory: TrackerWatchHistory? { context.trackerWatchHistory }
    public let usesPerChannelLiveTVGuide: Bool
    private let context: ProviderResolutionContext
    private let client: IPTVClient
    private let watch: LocalMediaWatchStore
    private let playback: IPTVPlaybackSessions
    private let guideLoader: IPTVGuideLoader?
    private let guideIndex: (any IPTVGuideIndexLoading)?
    private let titleMatcher: (any CatalogTitleMatching)?
    private let lineupReceipt = Mutex(LineupReceipt())

    private struct LineupReceipt {
        var reported: (revision: String, channels: [String: String])?
        var pending = SavedGuideCommittedInputs()
    }

    public init(
        context: ProviderResolutionContext, durableStore: DurableLocalStateStore? = nil,
        cacheDirectory: URL? = nil, configuration: URLSessionConfiguration? = nil,
        guideLoader: IPTVGuideLoader? = nil, guideIndex: (any IPTVGuideIndexLoading)? = nil,
        titleMatcher: (any CatalogTitleMatching)? = nil
    ) throws {
        guard context.session.server.provider == .iptv, let local = context.localMediaContext,
              local.accountID == context.accountID else { throw ProviderResolutionError.localMediaContextRequired(.iptv) }
        let credential = try IPTVCredential.decode(context.session.accessToken)
        usesPerChannelLiveTVGuide = credential.mode == .xtream && credential.explicitGuideURLs.isEmpty
        self.context = context
        self.guideLoader = guideLoader
        self.guideIndex = guideIndex
        self.titleMatcher = titleMatcher
        session = context.session
        client = try IPTVClient(
            credential: credential, directory: cacheDirectory, configuration: configuration,
            liveFormatPreference: credential.mode == .xtream
                ? .init(accountID: local.accountID, profileID: local.profileID) : nil,
            guideUpdateInterval: { guideIndex.map(\.updateInterval) ?? IPTVClient.minimumListingInterval }
        )
        watch = LocalMediaWatchStore(localMediaContext: local, durableStore: durableStore)
        let sessions = IPTVPlaybackSessions(client: client, configuration: configuration)
        playback = sessions
        LiveTVSourceDiagnostics.shared.record(
            .providerCreated,
            identities: [.account: context.accountID, .catalog: credential.identity.uuidString],
            flags: [.xtream: credential.mode == .xtream, .localFile: credential.mode == .file]
        )
    }

    func waitForTitleMatching() async { await client.waitForTitleMatching() }
    var clientForTesting: IPTVClient { client }

    public var capabilities: ProviderCapability { [.video] }
    public var catalogIdentityRequiresEnrichment: Bool { true }

    public func catalogListingFingerprint() async -> String? {
        try? await client.listingFingerprint()
    }

    public func resetCatalogIdentityDetails() async {
        do { try await client.forgetFetchedDetails() }
        catch { PlozzLog.networking.error("IPTV details markers could not be cleared") }
    }

    public var hasActiveLiveStream: Bool { get async { await playback.hasLiveSession } }

    public static func signIn(
        credential: IPTVCredential, name: String, deviceID: String,
        cacheDirectory: URL? = nil, configuration: URLSessionConfiguration? = nil,
        progress: @escaping @Sendable (IPTVImportProgress) -> Void = { _ in }
    ) async throws -> UserSession {
        let detected = try IPTVXtreamDetection.candidate(for: credential)
        if let detected, IPTVXtreamDetection.isAPIEndpoint(credential.address) {
            PlozzLog.auth.info("IPTV setup recognized an Xtream API address")
            return try await signIn(
                credential: detected, name: name, deviceID: deviceID,
                cacheDirectory: cacheDirectory, configuration: configuration, progress: progress
            )
        }
        IPTVSetupDiagnostics.current?.advance(to: .catalogOpen)
        let client = try IPTVClient(
            credential: credential, directory: cacheDirectory, configuration: configuration, progress: progress
        )
        do {
            if credential.mode != .playlist { try await client.authenticate() }
            for library in credential.mode == .xtream ? ["live", "movies", "series"] : ["live"] {
                try await client.ensureCatalog(library, force: credential.mode == .playlist)
            }
        } catch {
            guard let detected, IPTVXtreamDetection.permitsFallback(after: error) else { throw error }
            await client.cancel()
            try Task.checkCancellation()
            PlozzLog.auth.info("IPTV address is not a playlist; trying Xtream with the supplied login")
            progress(IPTVImportProgress(stage: .connecting))
            return try await signIn(
                credential: detected, name: name, deviceID: deviceID,
                cacheDirectory: cacheDirectory, configuration: configuration, progress: progress
            )
        }
        try Task.checkCancellation()
        IPTVSetupDiagnostics.current?.advance(to: .sessionCreation)
        return try makeSession(credential: credential, name: name, deviceID: deviceID)
    }

    public static func importFile(
        _ url: URL, credential: IPTVCredential, name: String, deviceID: String,
        cacheDirectory: URL? = nil, progress: @escaping @Sendable (IPTVImportProgress) -> Void = { _ in }
    ) async throws -> UserSession {
        IPTVSetupDiagnostics.current?.advance(to: .catalogOpen)
        let client = try IPTVClient(credential: credential, directory: cacheDirectory, progress: progress)
        try await client.importFile(url)
        IPTVSetupDiagnostics.current?.advance(to: .sessionCreation)
        return try makeSession(credential: credential, name: name, deviceID: deviceID)
    }

    private static func makeSession(credential: IPTVCredential, name: String, deviceID: String) throws -> UserSession {
        guard var origin = URLComponents(url: credential.address, resolvingAgainstBaseURL: false) else {
            throw IPTVError.invalidAddress
        }
        origin.path = ""
        origin.query = nil
        origin.user = nil
        origin.password = nil
        guard let baseURL = origin.url else { throw IPTVError.invalidAddress }
        let serverID = credential.mode == .xtream
            ? "iptv:" + IPTVMapping.digest(baseURL.absoluteString + credential.address.path)
            : credential.identity.uuidString
        let server = MediaServer(
            id: serverID, name: name.isEmpty ? (baseURL.host ?? "IPTV") : name,
            baseURL: baseURL, provider: .iptv
        )
        return UserSession(
            server: server, userID: credential.mode == .xtream ? credential.username : credential.identity.uuidString,
            userName: credential.mode == .xtream ? credential.username : "IPTV",
            deviceID: deviceID, accessToken: try credential.encoded()
        )
    }

    public func libraries() async throws -> [MediaLibrary] {
        let candidates = [
            MediaLibrary(id: "movies", title: "Movies", kind: .movie, synthesizedName: .movies),
            MediaLibrary(id: "series", title: "TV Shows", kind: .series, synthesizedName: .tvShows)
        ]
        var result: [MediaLibrary] = []
        for library in candidates where try await client.hasItems(in: library.id, kind: library.kind) {
            result.append(library)
        }
        return result
    }

    public func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        let result = try await client.page(library: containerID, kind: kind, page: page)
        if let titleMatcher, kind == .movie || kind == .series { await client.startTitleMatching(titleMatcher) }
        return MediaPage(items: await applyingWatch(result.items), startIndex: result.startIndex, totalCount: result.totalCount)
    }

    public func item(id: String) async throws -> MediaItem {
        let item = try await client.record(id, details: true, episodes: false).item
        return await applyingWatch([item])[0]
    }

    public func children(of itemID: String) async throws -> [MediaItem] {
        await applyingWatch(try await client.children(itemID))
    }

    public func latest(limit: Int) async throws -> [MediaItem] {
        try await latest(limit: limit, inLibraries: nil)
    }

    public func latest(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem] {
        guard limit > 0 else { return [] }
        var result: [MediaItem] = []
        for library in try await libraries() where libraryIDs?.contains(library.id) != false {
            var start = 0
            while start < limit {
                let page = try await items(in: library.id, kind: library.kind,
                    page: PageRequest(startIndex: start, limit: min(200, limit - start),
                                      sort: SortDescriptor(field: .dateAdded, direction: .descending)))
                result += page.items
                if !page.hasMore { break }
                guard !page.items.isEmpty else { throw IPTVError.malformed }
                start += page.items.count
            }
        }
        result.sort { ($0.librarySortValues?.dateAdded ?? .distantPast) > ($1.librarySortValues?.dateAdded ?? .distantPast) }
        return Array(result.prefix(limit))
    }

    public func continueWatching(limit: Int) async throws -> [MediaItem] {
        try await continueWatching(limit: limit, inLibraries: nil)
    }

    public func continueWatching(limit: Int, inLibraries libraryIDs: [String]?) async throws -> [MediaItem] {
        guard limit > 0 else { return [] }
        var result: [MediaItem] = []
        for entry in await watch.resumable(limit: Int.max) where !entry.record.isDismissedFromContinueWatching {
            do {
                let record = try await client.record(entry.itemID)
                guard libraryIDs == nil || record.item.libraryID.map({ libraryIDs!.contains($0) }) == true else { continue }
                result += await applyingWatch([record.item])
                if result.count == limit { break }
            } catch AppError.notFound {
                PlozzLog.playback.info("IPTV resume title is no longer in the provider catalogue")
            }
        }
        return result
    }

    public func search(query: String, limit: Int) async throws -> [MediaItem] {
        try await search(query: query, limit: limit, excludingLibraries: [])
    }

    public func search(query: String, limit: Int, excludingLibraries disabled: [String]) async throws -> [MediaItem] {
        let items = try await client.search(query, libraries: ["movies", "series"].filter { !disabled.contains($0) }, limit: limit)
        return await applyingWatch(items)
    }

    public func playbackInfo(for itemID: String) async throws -> PlaybackRequest {
        let record = try await client.record(itemID, details: true)
        guard record.item.kind == .movie || record.item.kind == .episode || record.item.kind == .video else {
            throw AppError.notFound
        }
        let locator = try await open(itemID, record: record)
        let item = await applyingWatch([record.item])[0]
        return PlaybackRequest(
            item: item, playbackSource: .authenticatedHTTP(locator),
            playSessionID: locator.playSessionID, startPosition: item.resumePosition ?? 0,
            sourceProvider: .iptv, serverName: session.server.name
        )
    }

    public func resolveHTTPResource(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL {
        guard locator.provider == .iptv, locator.accountID == context.accountID,
              locator.credentialRevision == context.credentialRevision else { throw AppError.unauthorized }
        return try await playback.resolve(locator)
    }

    public func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {
        guard progress.positionSeconds.isFinite else { throw AppError.invalidResponse }
        if let id = progress.playSessionID {
            let wasStarted = try await playback.recordEvent(event, sessionID: id, itemID: progress.itemID)
            if event == .stop, !wasStarted { await playback.close(id); return }
        }
        if event == .progress || event == .pause || event == .stop {
            await watch.setResume(progress.positionSeconds, itemID: progress.itemID,
                                  capturedAt: Date(), duration: progress.durationSeconds)
        }
        if event == .stop, let session = progress.playSessionID { await playback.close(session) }
    }

    public func releaseVideoPlaybackSession(itemID: String, sessionID: String) async throws {
        _ = try await playback.recordEvent(.stop, sessionID: sessionID, itemID: itemID)
        await playback.close(sessionID)
    }

    public func setPlayed(_ played: Bool, itemID: String) async throws {
        try await setPlayed(played, itemID: itemID, capturedAt: Date())
    }

    public func setPlayed(_ played: Bool, itemID: String, capturedAt: Date) async throws {
        let record = try await client.record(itemID)
        try await WatchMutationDeliveryAuthorization.check()
        if record.item.kind == .series || record.item.kind == .season {
            for child in try await children(of: itemID) {
                try await setPlayed(played, itemID: child.id, capturedAt: capturedAt)
            }
        } else { await watch.setPlayed(played, itemID: itemID, capturedAt: capturedAt) }
    }

    public func setResumePosition(_ seconds: TimeInterval, itemID: String, capturedAt: Date) async throws {
        guard seconds.isFinite else { throw AppError.invalidResponse }
        await watch.setResume(seconds, itemID: itemID, capturedAt: capturedAt)
    }

    public func removeFromContinueWatching(itemID: String) async throws {
        await watch.dismissFromContinueWatching(itemID: itemID)
    }

    public func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }

    public func supportedSortFields(in containerID: String, kind: MediaItemKind) -> [SortField] {
        [.name, .dateAdded, .year]
    }

    public func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        let count = try await client.liveChannelCount()
        let supportsGuide = try await client.hasGuideSource()
        return ServerLiveTVAvailability(
            status: count > 0 ? .available : .noChannels, channelCount: count, supportsGuide: supportsGuide
        )
    }

    public func cachedLiveTVCatalog() async throws -> ServerLiveTVCatalogSnapshot? {
        guard let saved = try await client.cachedLiveTVCatalog() else { return nil }
        return ServerLiveTVCatalogSnapshot(
            channels: try await applyingExtraGuideIcons(to: saved.channels), supportsGuide: saved.supportsGuide
        )
    }

    public func refreshLiveTVAvailability() async throws -> ServerLiveTVAvailability {
        await guideIndex?.markNeedsRevalidation()
        await client.invalidateGuideCache()
        try await client.ensureCatalog("live", force: true)
        return try await liveTVAvailability()
    }

    public func invalidateLiveTVGuideCache() async {
        await guideIndex?.invalidate()
        await client.invalidateGuideCache()
    }

    public func updateSavedLiveTVGuide() async throws -> Date? {
        try await refreshSavedLiveTVGuide(trigger: .scheduled)?.nextDue
    }

    public func refreshSavedLiveTVGuide(trigger: SavedGuideRefreshTrigger) async throws -> SavedGuideRefreshReport? {
        guard let guideIndex else { return nil }
        var next: Date?
        var transferred = 0
        var committed = SavedGuideCommittedInputs()
        var providerFailure: (any Error)?
        do {
            if let interval = guideIndex.updateInterval {
                if lineupReceipt.withLock({ $0.reported == nil }) {
                    let baseline = try await client.committedLineupFingerprints()
                    lineupReceipt.withLock { $0.reported = $0.reported ?? baseline }
                }
                next = try await client.refreshSavedLiveLineup(olderThan: interval)
                try Task.checkCancellation()
                try await recordLineupChanges()
            }
            for url in try await client.savedGuideURLs() {
                try Task.checkCancellation()
                guard let report = try await guideIndex.refreshSaved(
                    url: url,
                    catalog: { [client] in
                        guard let channels = try await client.savedGuideChannels() else { throw AppError.notFound }
                        return channels
                    },
                    download: { [client] previous in try await client.guideResponse(from: url, previous: previous) },
                    trigger: trigger
                ) else { return nil }
                transferred += report.transferredGuides
                committed = committed.merged(with: report.committedInputs)
                if let due = report.nextDue { next = min(next ?? due, due) }
            }
        } catch {
            try Task.checkCancellation()
            providerFailure = error
        }
        let credential = client.credential
        for url in credential.extraGuideURLs {
            try Task.checkCancellation()
            do {
                guard let report = try await guideIndex.refreshSaved(
                    url: url,
                    catalog: { [client] in
                        guard let channels = try await client.savedGuideChannels() else { throw AppError.notFound }
                        return channels
                    },
                    download: { [client] previous in
                        try await client.guideResponse(from: url, previous: previous, isExtra: true)
                    },
                    trigger: trigger
                ) else { return nil }
                transferred += report.transferredGuides
                committed = committed.merged(with: report.committedInputs)
                if let due = report.nextDue { next = min(next ?? due, due) }
                if report.nextDue != nil || report.transferredGuides > 0 {
                    IPTVExtraGuideStatusStore.shared.recordLoaded(url, source: credential.identity, channels: nil)
                }
            } catch {
                try Task.checkCancellation()
                IPTVExtraGuideStatusStore.shared.recordFailure(url, source: credential.identity)
                PlozzLog.networking.info("IPTV_GUIDE event=extraGuideUpdateFailed")
            }
        }
        try Task.checkCancellation()
        if let providerFailure {
            lineupReceipt.withLock { $0.pending = $0.pending.merged(with: committed) }
            throw providerFailure
        }
        let lineup = lineupReceipt.withLock { receipt in
            defer { receipt.pending = SavedGuideCommittedInputs() }
            return receipt.pending
        }
        return SavedGuideRefreshReport(
            nextDue: next, transferredGuides: transferred, committedInputs: lineup.merged(with: committed)
        )
    }

    private func recordLineupChanges() async throws {
        let revision = try await client.guideCatalogRevision()
        if let revision, lineupReceipt.withLock({ $0.reported?.revision == revision }) { return }
        guard let current = try await client.committedLineupFingerprints() else { return }
        lineupReceipt.withLock { receipt in
            guard let reported = receipt.reported else { receipt.reported = current; return }
            guard reported.revision != current.revision else { return }
            let changed = Set(reported.channels.keys).union(current.channels.keys)
                .filter { reported.channels[$0] != current.channels[$0] }
            receipt.reported = current
            guard !changed.isEmpty else { return }
            receipt.pending = receipt.pending.merged(with: SavedGuideCommittedInputs(
                lineupRevision: current.revision, changedLineupChannelIDs: changed.sorted()
            ))
        }
    }

    public func liveTVExtraGuideSnapshotRecords(from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]? {
        guard let guideIndex else { return nil }
        let urls = client.credential.extraGuideURLs
        var records: [LiveTVGuideSnapshot.GuideRecord] = []
        for url in urls {
            try Task.checkCancellation()
            if let saved = try await guideIndex.snapshotRecords(url: url, from: from, to: to) { records += saved }
        }
        return urls.isEmpty ? nil : records
    }

    public func liveTVGuideSnapshotRecords(from: Date, to: Date) async throws -> [LiveTVGuideSnapshot.GuideRecord]? {
        guard let guideIndex, let url = try await client.savedGuideURLs().first else { return nil }
        return try await guideIndex.snapshotRecords(url: url, from: from, to: to)
    }

    public func liveTVEPGProbe(channelID: String, limit: Int) async -> LiveTVEPGProbeResult {
        await client.shortEPGProbe(channelID: channelID, limit: limit)
    }

    public func completeLiveTVGuideDiscovery() async throws -> Bool? {
        try await client.completeGuideDiscovery()
    }

    public func liveTVChannels() async throws -> [ServerLiveTVChannel] {
        let channels = try await client.liveChannels()
        try Task.checkCancellation()
        return try await applyingExtraGuideIcons(to: channels)
    }

    public func liveTVLineupRevision() async throws -> String? {
        let task = Task.detached(priority: Task.currentPriority) { [client] in
            try client.committedLineupRevisionOffActor()
        }
        guard let lineup = try await withTaskCancellationHandler(operation: {
            try await task.value
        }, onCancel: {
            task.cancel()
        }) else { return nil }
        var parts = [lineup]
        for url in client.credential.extraGuideURLs {
            parts += [url.absoluteString, try await guideIndex?.savedIconRevision(url: url) ?? ""]
        }
        return IPTVMapping.digest(parts.joined(separator: "\u{1F}"))
    }

    private func applyingExtraGuideIcons(to channels: [ServerLiveTVChannel]) async throws -> [ServerLiveTVChannel] {
        let extraURLs = client.credential.extraGuideURLs
        guard let guideIndex, !extraURLs.isEmpty, !channels.isEmpty else { return channels }
        var icons: [String: URL] = [:]
        for url in extraURLs {
            if icons.count == channels.count { break }
            try Task.checkCancellation()
            do {
                let found = try await guideIndex.cachedGuideIcons(
                    url: url, channels: channels, trustsGuideIDs: true
                )
                try Task.checkCancellation()
                for (id, icon) in found where icons[id] == nil {
                    icons[id] = icon
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                PlozzLog.networking.info("IPTV_GUIDE event=extraGuideIconsUnavailable")
            }
        }
        try Task.checkCancellation()
        guard !icons.isEmpty else { return channels }
        return channels.map { channel in
            guard channel.guideLogoURL == nil, let icon = icons[channel.id] else { return channel }
            return ServerLiveTVChannel(
                id: channel.id,
                name: channel.name,
                number: channel.number,
                imageURL: channel.imageURL,
                isRadio: channel.isRadio,
                isAdult: channel.isAdult,
                groups: channel.groups,
                currentProgramme: channel.currentProgramme,
                replayAvailability: channel.replayAvailability,
                guideID: channel.guideID,
                guideName: channel.guideName,
                guideCountry: channel.guideCountry,
                guideLanguage: channel.guideLanguage,
                guideLogoURL: icon
            )
        }
    }

    public func cachedLiveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme]? {
        guard from < to, to.timeIntervalSince(from) <= 172_800, channelIDs.count <= 2_000 else {
            throw ServerLiveTVError.invalidGuideWindow
        }
        guard guideIndex != nil, !channelIDs.isEmpty,
              let inputs = try await readSavedGuideInputsOffActor() else { return nil }
        guard let result = try await cachedLiveTVGuide(channelIDs: channelIDs, from: from, to: to, inputs: inputs) else { return nil }
        try Task.checkCancellation()
        guard try await isCurrentGuideLineupOffActor(inputs.lineup) else { return nil }
        return result
    }

    private func readSavedGuideInputsOffActor() async throws -> IPTVClient.SavedGuideInputs? {
        if case .blocked = try client.publishedSavedGuideInputsLookup() {
            return nil
        }
        if let inputs = try await client.savedGuideInputsOffActor(),
           inputs.lineup.stamp.revision != nil {
            return inputs
        }
        if case .blocked = try client.publishedSavedGuideInputsLookup() {
            return nil
        }
        return try await client.savedGuideInputs()
    }

    private func isCurrentGuideLineupOffActor(_ lineup: IPTVClient.SavedGuideLineup) async throws -> Bool {
        guard lineup.stamp.revision != nil else {
            return try await client.isCurrentGuideLineup(lineup)
        }
        switch try client.checkPublishedGuideLineup(lineup) {
        case .known(let isCurrent):
            return isCurrent
        case .miss:
            break
        }
        let task = Task.detached(priority: Task.currentPriority) { [client] in
            try client.isCurrentGuideLineupOffActor(lineup)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    public func cachedDiscontinuedLiveTVChannelIDs(at now: Date) async throws -> Set<String> {
        try await cachedLiveTVChannelClosures(at: now).closed
    }

    public func cachedLiveTVChannelClosures(at now: Date) async throws -> LiveTVChannelClosures {
        guard let guideIndex, let inputs = try await readSavedGuideInputsOffActor() else { return .init() }
        let lineup = inputs.lineup
        guard !lineup.ordered.isEmpty else { return .init() }
        let trustsProviderGuideIDs = client.credential.mode == .xtream && client.credential.explicitGuideURLs.isEmpty
        let sources: [(url: URL, trustsGuideIDs: Bool)] =
            client.credential.extraGuideURLs.map { ($0, true) }
            + inputs.providerURLs.map { ($0, trustsProviderGuideIDs) }
        guard !sources.isEmpty else { return .init() }
        var candidates = Set<String>()
        for source in sources {
            try Task.checkCancellation()
            if let found = try? await guideIndex.cachedDiscontinuedChannelIDs(
                url: source.url, channels: lineup.ordered, trustsGuideIDs: source.trustsGuideIDs
            ) {
                candidates.formUnion(found)
            }
        }
        guard !candidates.isEmpty else { return .init() }
        var open = Set<String>()
        var unreadable = false
        for source in sources {
            try Task.checkCancellation()
            let rows = candidates.subtracting(open).compactMap { lineup.byID[$0] }
            if rows.isEmpty { break }
            if let airing = try? await guideIndex.cachedAiringChannelIDs(
                url: source.url, channels: rows, trustsGuideIDs: source.trustsGuideIDs
            ) {
                open.formUnion(airing)
            } else {
                unreadable = true
            }
        }
        try Task.checkCancellation()
        guard try await isCurrentGuideLineupOffActor(lineup) else { return .init() }
        if unreadable { open = candidates }
        return .init(closed: candidates.subtracting(open), open: open)
    }

    private func cachedLiveTVGuide(
        channelIDs: [String], from: Date, to: Date, inputs: IPTVClient.SavedGuideInputs
    ) async throws -> [ServerLiveTVProgramme]? {
        guard let guideIndex else { return nil }
        let lineup = inputs.lineup
        var seen = Set<String>()
        let requestedIDs = channelIDs.filter { seen.insert($0).inserted }
        let channels = requestedIDs.compactMap { lineup.byID[$0] }
        guard !channels.isEmpty else { return nil }
        var result: [ServerLiveTVProgramme] = []
        var covered = Set<String>()
        var hitAnyIndex = false

        for url in client.credential.extraGuideURLs {
            let remaining = channels.filter { !covered.contains($0.id) }
            if remaining.isEmpty { break }
            try Task.checkCancellation()
            if let rows = try? await guideIndex.cachedProgrammes(
                url: url, channels: remaining, from: from, to: to,
                trustsGuideIDs: true, catalogRevision: lineup.revision,
                pinnedCatalog: { lineup.ordered },
                allowingOlderProjection: true
            ) {
                hitAnyIndex = true
                result += rows
                covered.formUnion(rows.map(\.channelID))
            }
        }
        let providerURLs = inputs.providerURLs
        let trustsProviderGuideIDs = client.credential.mode == .xtream && client.credential.explicitGuideURLs.isEmpty
        let gapIDs = Set(Self.channelsWithGaps(requestedIDs, in: result, from: from, to: to))
        var fill: [ServerLiveTVProgramme] = []
        var filled = Set<String>()
        for url in providerURLs {
            let remaining = channels.filter { gapIDs.contains($0.id) && !filled.contains($0.id) }
            if remaining.isEmpty { break }
            try Task.checkCancellation()
            if let rows = try? await guideIndex.cachedProgrammes(
                url: url, channels: remaining, from: from, to: to,
                trustsGuideIDs: trustsProviderGuideIDs, catalogRevision: lineup.revision,
                pinnedCatalog: { lineup.ordered },
                allowingOlderProjection: true
            ) {
                hitAnyIndex = true
                fill += rows
                filled.formUnion(rows.map(\.channelID))
            }
        }
        result = Self.filling(result, with: fill)
        try Task.checkCancellation()
        return hitAnyIndex ? result : nil
    }

    public func searchSavedLiveTVGuide(
        query: String, channelIDs: [String]?, from: Date, to: Date, limit: Int
    ) async throws -> [ServerLiveTVProgramme] {
        guard from < to, to.timeIntervalSince(from) <= 32 * 86_400, limit > 0 else { return [] }
        guard let guideIndex, let inputs = try await readSavedGuideInputsOffActor() else { return [] }
        let lineup = inputs.lineup
        let channels: [IPTVGuideChannel]
        if let channelIDs {
            var seen = Set<String>()
            channels = channelIDs.filter { seen.insert($0).inserted }.compactMap { lineup.byID[$0] }
        } else {
            channels = lineup.ordered
        }
        guard !channels.isEmpty else { return [] }
        let providerURLs = inputs.providerURLs
        let trustsProviderGuideIDs = client.credential.mode == .xtream && client.credential.explicitGuideURLs.isEmpty
        let guides = client.credential.extraGuideURLs.map { ($0, true) } + providerURLs.map { ($0, trustsProviderGuideIDs) }
        var result: [ServerLiveTVProgramme] = []
        var fromProvider: [ServerLiveTVProgramme] = []
        var seen = Set<String>()
        let extraCount = client.credential.extraGuideURLs.count
        for (index, (url, trustsGuideIDs)) in guides.enumerated() {
            try Task.checkCancellation()
            guard let rows = try? await guideIndex.searchProgrammes(
                url: url, channels: channels, query: query, from: from, to: to, limit: limit,
                trustsGuideIDs: trustsGuideIDs, catalogRevision: lineup.revision, pinnedCatalog: { lineup.ordered }
            ) else { continue }
            for row in rows {
                let key = [row.channelID, String(row.startDate.timeIntervalSince1970), row.title].joined(separator: "\u{1F}")
                guard seen.insert(key).inserted else { continue }
                if index < extraCount { result.append(row) } else { fromProvider.append(row) }
            }
        }
        result = try await matchesShown(result + fromProvider, from: from, to: to, inputs: inputs)
        try Task.checkCancellation()
        guard try await isCurrentGuideLineupOffActor(lineup) else { return [] }
        return result
    }

    private func matchesShown(
        _ matches: [ServerLiveTVProgramme], from: Date, to: Date, inputs: IPTVClient.SavedGuideInputs
    ) async throws -> [ServerLiveTVProgramme] {
        guard let earliest = matches.map(\.startDate).min(), let latest = matches.map(\.endDate).max() else { return matches }
        var order: [String] = []
        var listed = Set<String>()
        for match in matches where listed.insert(match.channelID).inserted { order.append(match.channelID) }
        var shown: [String: [ServerLiveTVProgramme]] = [:]
        var answered = false
        var start = max(from, earliest)
        let end = min(to, latest)
        while start < end {
            let stop = min(end, start.addingTimeInterval(172_800))
            for offset in stride(from: 0, to: order.count, by: 2_000) {
                try Task.checkCancellation()
                guard let rows = try await cachedLiveTVGuide(
                    channelIDs: Array(order[offset..<min(order.count, offset + 2_000)]), from: start, to: stop, inputs: inputs
                ) else { continue }
                answered = true
                for row in rows { shown[row.channelID, default: []].append(row) }
            }
            start = stop
        }
        guard answered else { return matches }
        var seen = Set<String>()
        return matches.compactMap { match in
            guard let airing = shown[match.channelID]?.first(where: {
                $0.startDate == match.startDate && $0.title == match.title
            }), seen.insert(airing.id).inserted else { return nil }
            return airing
        }
    }

    public func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] {
        try await liveTVGuide(channelIDs: channelIDs, from: from, to: to, onPreview: nil)
    }

    public func liveTVGuide(
        channelIDs: [String], from: Date, to: Date, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme] {
        guard from < to, to.timeIntervalSince(from) <= 172_800, channelIDs.count <= 2_000 else {
            throw ServerLiveTVError.invalidGuideWindow
        }
        let performance = PerformanceDiagnostics.shared.begin(
            .guideFetch, provider: .iptv, metrics: .init(items: channelIDs.count)
        )
        let metrics = performance == nil ? nil : IPTVPerformanceMetrics()
        let diagnostics = IPTVGuideDiagnostics(credential: client.credential, channels: channelIDs.count)
        do {
            let programmes = try await IPTVHTTP.$performanceMetrics.withValue(metrics) {
                try await retrieveGuide(
                    channelIDs: channelIDs, from: from, to: to, diagnostics: diagnostics, onPreview: onPreview
                )
            }
            try Task.checkCancellation()
            diagnostics.finish(rows: programmes.count)
            let counts = metrics?.snapshot
            performance?.finish(
                .succeeded,
                metrics: .init(bytes: counts?.bytes, rows: programmes.count, requests: counts?.requests)
            )
            return programmes
        } catch {
            let partial = error as? ServerLiveTVPartialGuideError
            diagnostics.finish(rows: partial?.programmes.count, error: partial?.failure ?? error)
            let counts = metrics?.snapshot
            performance?.finish(
                IPTVPerformanceMetrics.outcome(for: error),
                metrics: .init(bytes: counts?.bytes, rows: partial?.programmes.count, requests: counts?.requests)
            )
            if let refusal = error as? IPTVError, refusal == .authentication || refusal == .expired {
                await client.discardGuideAnswers()
                await guideIndex?.invalidate()
                throw refusal == .authentication ? ServerLiveTVError.permissionDenied : .subscriptionRequired
            }
            throw error
        }
    }

    private func retrieveGuide(
        channelIDs: [String], from: Date, to: Date, diagnostics: IPTVGuideDiagnostics, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme] {
        let credential = client.credential
        guard !credential.extraGuideURLs.isEmpty, !channelIDs.isEmpty else {
            return try await retrieveProviderGuide(
                channelIDs: channelIDs, from: from, to: to, diagnostics: diagnostics, onPreview: onPreview
            )
        }
        var seen = Set<String>()
        let requestedIDs = channelIDs.filter { seen.insert($0).inserted }
        var programmes = try await extraGuideProgrammes(
            channelIDs: requestedIDs, credential: credential, from: from, to: to, diagnostics: diagnostics
        )
        let gapIDs = Self.channelsWithGaps(requestedIDs, in: programmes, from: from, to: to)
        guard !gapIDs.isEmpty else { return programmes }
        var providerFailure: (any Error)?
        do {
            let extra = programmes
            let preview: ServerLiveTVGuidePreview? = onPreview.map { publish in
                { rows in try await publish(Self.filling(extra, with: rows)) }
            }
            let provider = try await retrieveProviderGuide(
                channelIDs: gapIDs, from: from, to: to, diagnostics: diagnostics, onPreview: preview
            )
            programmes = Self.filling(programmes, with: provider)
        } catch let partial as ServerLiveTVPartialGuideError {
            programmes = Self.filling(programmes, with: partial.programmes)
            providerFailure = partial.failure
        } catch {
            try Task.checkCancellation()
            guard Self.canIsolateGuideFailure(error) else { throw error }
            providerFailure = error
        }
        if let providerFailure {
            guard !programmes.isEmpty else { throw providerFailure }
            throw ServerLiveTVPartialGuideError(programmes: programmes, failure: providerFailure)
        }
        return programmes
    }

    static func channelsWithGaps(
        _ channelIDs: [String], in programmes: [ServerLiveTVProgramme], from: Date, to: Date
    ) -> [String] {
        let slack: TimeInterval = 60
        let byChannel = Dictionary(grouping: programmes, by: \.channelID)
        return channelIDs.filter { id in
            guard let listed = byChannel[id] else { return true }
            var reached = from
            for programme in listed.sorted(by: { $0.startDate < $1.startDate }) {
                if programme.startDate > reached.addingTimeInterval(slack) { return true }
                reached = max(reached, programme.endDate)
                if reached >= to { return false }
            }
            return reached.addingTimeInterval(slack) < to
        }
    }

    static func filling(
        _ preferred: [ServerLiveTVProgramme], with fill: [ServerLiveTVProgramme]
    ) -> [ServerLiveTVProgramme] {
        let byChannel = Dictionary(grouping: preferred, by: \.channelID)
        let added = fill.filter { candidate in
            guard let listed = byChannel[candidate.channelID] else { return true }
            return !listed.contains { $0.startDate < candidate.endDate && candidate.startDate < $0.endDate }
        }
        return preferred + added
    }

    private func extraGuideProgrammes(
        channelIDs: [String], credential: IPTVCredential, from: Date, to: Date, diagnostics: IPTVGuideDiagnostics
    ) async throws -> [ServerLiveTVProgramme] {
        guard !channelIDs.isEmpty else { return [] }
        let catalog = guideIndex == nil ? nil : try await client.guideLineup()
        var channels: [IPTVGuideChannel] = []
        if let catalog {
            channels = channelIDs.compactMap { catalog.byID[$0] }
        } else {
            for id in channelIDs {
                let record = try await client.record(id)
                channels.append(IPTVGuideChannel(
                    id: id, name: record.item.title, guideID: record.guideID,
                    guideName: record.guideName, country: record.guideCountry, groups: record.item.tags
                ))
            }
        }
        var result: [ServerLiveTVProgramme] = []
        var covered = Set<String>()
        for url in credential.extraGuideURLs {
            let remaining = channels.filter { !covered.contains($0.id) }
            if remaining.isEmpty { break }
            try Task.checkCancellation()
            do {
                let programmes = try await loadXMLTVGuide(
                    url: url, channels: remaining, from: from, to: to, loader: guideLoader,
                    catalog: catalog, diagnostics: diagnostics, isExtra: true
                )
                let filled = Set(programmes.map(\.channelID))
                result += programmes
                covered.formUnion(filled)
                IPTVExtraGuideStatusStore.shared.recordLoaded(url, source: credential.identity, channels: filled.count)
            } catch {
                try Task.checkCancellation()
                IPTVExtraGuideStatusStore.shared.recordFailure(url, source: credential.identity)
                PlozzLog.networking.info("IPTV_GUIDE event=extraGuideFailed")
            }
        }
        diagnostics.extraGuide(channels: covered.count)
        return result
    }

    private func retrieveProviderGuide(
        channelIDs: [String], from: Date, to: Date, diagnostics: IPTVGuideDiagnostics, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme] {
        let credential = client.credential
        guard credential.mode == .xtream, credential.explicitGuideURLs.isEmpty else {
            return try await xmlTVGuide(channelIDs: channelIDs, from: from, to: to, diagnostics: diagnostics)
        }
        try await client.ensureCatalog("live")
        guard let lineup = try await client.savedGuideLineup() else { return [] }
        var seen = Set<String>()
        let requestedIDs = channelIDs.filter { seen.insert($0).inserted }
        let guided = requestedIDs.compactMap { lineup.byID[$0] }
        let saved = try await indexedGuide(channels: guided, lineup: lineup, from: from, to: to, diagnostics: diagnostics)
        var batch = saved ?? []
        if saved == nil, !(try await client.isBatchGuideUnavailable()) {
            do {
                batch = try await xmlTVGuide(channelIDs: guided.map(\.id), from: from, to: to, diagnostics: diagnostics)
            } catch {
                try Task.checkCancellation()
                guard try await client.isBatchGuideUnavailable() else { throw error }
            }
        }
        var byChannel = Dictionary(grouping: batch, by: \.channelID)
        let covered = Set(byChannel.compactMap { id, rows in
            Self.listings(rows, cover: from, to: to) ? id : nil
        })
        if saved != nil { diagnostics.indexed(channels: covered.count) }
        func result() -> [ServerLiveTVProgramme] {
            requestedIDs.flatMap { byChannel[$0] ?? [] }
        }
        var preview = onPreview
        for id in requestedIDs where !covered.contains(id) {
            try Task.checkCancellation()
            if await client.hasEmptyGuideAnswer(id) { continue }
            if let publish = preview, !batch.isEmpty {
                guard try await client.guideLineupStillMatches(lineup) else { throw CancellationError() }
                try await publish(batch)
                try Task.checkCancellation()
                preview = nil
            }
            let request = IPTVGuideDiagnostics.Request()
            do {
                let rows = try await IPTVGuideDiagnostics.$request.withValue(request) {
                    try await client.guide(
                        channelID: id, from: from, to: to, fillingSavedGuide: saved?.isEmpty == false
                    )
                }
                diagnostics.record(request, endpoint: .xtream, rows: rows.count)
                if !rows.isEmpty {
                    byChannel[id] = Self.fillingGuideGaps(in: rows, with: byChannel[id] ?? [])
                }
            } catch {
                diagnostics.record(request, endpoint: .xtream, error: error)
                try Task.checkCancellation()
                switch error {
                case IPTVError.malformed:
                    continue
                case AppError.notFound, IPTVError.unsupported:
                    return result()
                default:
                    break
                }
                let partial = result()
                guard !partial.isEmpty, Self.canIsolateGuideFailure(error) else { throw error }
                throw ServerLiveTVPartialGuideError(programmes: partial, failure: error)
            }
        }
        return result()
    }

    private static func listings(_ programmes: [ServerLiveTVProgramme], cover from: Date, to: Date) -> Bool {
        var answered = from
        for programme in programmes.sorted(by: { $0.startDate < $1.startDate }) {
            guard programme.startDate <= answered else { return false }
            answered = max(answered, programme.endDate)
            if answered >= to { return true }
        }
        return answered >= to
    }

    private static func fillingGuideGaps(
        in native: [ServerLiveTVProgramme], with other: [ServerLiveTVProgramme]
    ) -> [ServerLiveTVProgramme] {
        guard !other.isEmpty else { return native }
        let ordered = native.sorted { $0.startDate < $1.startDate }
        var ids = Set(ordered.map(\.id))
        var result = ordered
        var index = 0
        for programme in other.sorted(by: { $0.startDate < $1.startDate }) {
            while index < ordered.count, ordered[index].endDate <= programme.startDate { index += 1 }
            if (index == ordered.count || ordered[index].startDate >= programme.endDate),
               ids.insert(programme.id).inserted { result.append(programme) }
        }
        return result.sorted { $0.startDate < $1.startDate }
    }

    private func indexedGuide(
        channels: [IPTVGuideChannel], lineup: IPTVClient.SavedGuideLineup,
        from: Date, to: Date, diagnostics: IPTVGuideDiagnostics
    ) async throws -> [ServerLiveTVProgramme]? {
        guard let guideIndex, let url = try await client.xtreamGuideURL() else { return nil }
        do {
            guard let rows = try await guideIndex.cachedProgrammes(
                url: url, channels: channels, from: from, to: to, trustsGuideIDs: true,
                catalogRevision: lineup.revision, pinnedCatalog: { lineup.ordered }
            ) else { return nil }
            try Task.checkCancellation()
            guard try await client.isCurrentGuideLineup(lineup) else { return nil }
            let request = IPTVGuideDiagnostics.Request()
            request.reusedIndex()
            diagnostics.record(request, endpoint: .xmltv, rows: rows.count)
            return rows
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            PlozzLog.networking.info("IPTV_GUIDE event=indexUnavailable")
            return nil
        }
    }

    private func xmlTVGuide(
        channelIDs: [String], from: Date, to: Date, diagnostics: IPTVGuideDiagnostics
    ) async throws -> [ServerLiveTVProgramme] {
        guard !channelIDs.isEmpty || usesPerChannelLiveTVGuide else { return [] }
        let urls = try await client.guideURLs()
        guard !urls.isEmpty else { return [] }
        let indexedCatalog = guideIndex == nil ? nil : try await client.guideLineup()
        var channels: [IPTVGuideChannel] = []
        if let indexedCatalog {
            channels = try channelIDs.map {
                guard let channel = indexedCatalog.byID[$0] else { throw AppError.notFound }
                return channel
            }
        } else {
            for id in channelIDs {
                let record = try await client.record(id)
                channels.append(IPTVGuideChannel(
                    id: id, name: record.item.title, guideID: record.guideID,
                    guideName: record.guideName, country: record.guideCountry, groups: record.item.tags
                ))
            }
        }
        var result: [ServerLiveTVProgramme] = []
        var covered = Set<String>()
        var successfulURLs = Set<URL>()
        let credential = client.credential
        let canRecoverMissingGuide = credential.mode == .xtream && !credential.explicitGuideURLs.isEmpty
        var missingGuide = false
        var firstFailure: (any Error)?
        for url in urls {
            let remaining = channels.filter { !covered.contains($0.id) }
            if remaining.isEmpty && !channels.isEmpty { break }
            do {
                let programmes = try await loadXMLTVGuide(
                    url: url, channels: remaining, from: from, to: to, loader: guideLoader,
                    catalog: indexedCatalog, diagnostics: diagnostics
                )
                result += programmes
                covered.formUnion(programmes.map(\.channelID))
                successfulURLs.insert(url)
            } catch AppError.notFound where canRecoverMissingGuide {
                missingGuide = true
            } catch {
                try Task.checkCancellation()
                guard Self.canIsolateGuideFailure(error) else { throw error }
                if firstFailure == nil { firstFailure = error }
            }
        }
        let remaining = channels.filter { !covered.contains($0.id) }
        if missingGuide, !remaining.isEmpty {
            try Task.checkCancellation()
            let fallback = try await client.xtreamGuideURL()
            if let fallback, !successfulURLs.contains(fallback) {
                if urls.contains(fallback) {
                    if firstFailure == nil { firstFailure = AppError.notFound }
                } else {
                    diagnostics.fallback(.unavailable, channels: remaining.count)
                    do {
                        result += try await loadXMLTVGuide(
                            url: fallback, channels: remaining, from: from, to: to,
                            loader: guideLoader, catalog: indexedCatalog, diagnostics: diagnostics
                        )
                    } catch {
                        try Task.checkCancellation()
                        guard Self.canIsolateGuideFailure(error) else { throw error }
                        if firstFailure == nil { firstFailure = error }
                    }
                }
            } else if fallback == nil, firstFailure == nil {
                firstFailure = AppError.notFound
            }
        }
        if !usesPerChannelLiveTVGuide, !result.isEmpty, let indexedCatalog,
           !(try await client.guideLineupStillMatches(indexedCatalog)) {
            throw CancellationError()
        }
        if let firstFailure {
            guard !result.isEmpty else { throw firstFailure }
            throw ServerLiveTVPartialGuideError(programmes: result, failure: firstFailure)
        }
        return result
    }

    private static func canIsolateGuideFailure(_ error: any Error) -> Bool {
        switch error {
        case AppError.notFound, AppError.rateLimited, AppError.serverUnreachable,
             IPTVError.malformed, IPTVError.unsupported:
            return true
        case IPTVError.httpStatus(let status):
            return status == 408 || (500...599).contains(status)
        case let error as LiveTVSourceImportError:
            return [.invalidGuide, .guideTooLarge, .redirectBlocked, .downloadFailed,
                    .invalidResponse, .temporarilyUnavailable, .tooManyRequests].contains(error)
        default:
            let error = error as NSError
            return error.domain == NSURLErrorDomain && [
                NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
                NSURLErrorDNSLookupFailed, NSURLErrorNetworkConnectionLost,
                NSURLErrorNotConnectedToInternet, NSURLErrorSecureConnectionFailed,
                NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
                NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid
            ].contains(error.code)
        }
    }

    private func loadXMLTVGuide(
        url: URL, channels: [IPTVGuideChannel], from: Date, to: Date,
        loader: IPTVGuideLoader?, catalog: IPTVClient.SavedGuideLineup?, diagnostics: IPTVGuideDiagnostics,
        isExtra: Bool = false
    ) async throws -> [ServerLiveTVProgramme] {
        try Task.checkCancellation()
        let request = IPTVGuideDiagnostics.Request()
        do {
            let programmes = try await IPTVGuideDiagnostics.$request.withValue(request) {
                if let guideIndex, let catalog {
                    return try await guideIndex.programmes(
                        url: url, channels: channels, from: from, to: to,
                        trustsGuideIDs: isExtra || usesPerChannelLiveTVGuide, catalogRevision: catalog.revision,
                        pinnedCatalog: { catalog.ordered },
                        download: { [client] previous in
                            let response = try await client.guideResponse(from: url, previous: previous, isExtra: isExtra)
                            request.parsing()
                            return response
                        }
                    )
                }
                let data = try await client.guideData(from: url, isExtra: isExtra)
                guard let loader else { throw ServerLiveTVError.unsupportedAPI }
                request.parsing()
                return try await loader(data, url, channels, from, to)
            }
            try Task.checkCancellation()
            diagnostics.record(request, endpoint: .xmltv, rows: programmes.count)
            return programmes
        } catch {
            if !isExtra, let failure = error as? LiveTVSourceImportError,
               failure == .invalidGuide || failure == .guideTooLarge {
                await client.discardInvalidGuideData(from: url, failure: failure)
            }
            diagnostics.record(request, endpoint: .xmltv, error: error)
            throw error
        }
    }

    public struct IPTVGuideChannel: Equatable, Sendable {
        public let id: String
        public let name: String
        public let guideID: String?
        public let guideName: String?
        public let country: String?
        public let groups: [String]

        fileprivate var hasGuideID: Bool {
            guideID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }

        public init(
            id: String, name: String, guideID: String?, guideName: String? = nil, country: String? = nil, groups: [String] = []
        ) {
            self.groups = groups
            self.id = id
            self.name = name
            self.guideID = guideID
            self.guideName = guideName
            self.country = country
        }
    }

    public typealias IPTVGuideLoader = @Sendable (
        Data, URL, [IPTVGuideChannel], Date, Date
    ) async throws -> [ServerLiveTVProgramme]

    public func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        let record = try await client.record(id)
        guard record.isLive else { throw ServerLiveTVError.invalidChannel }
        let locator = try await open(id, record: record)
        return IPTVLiveLease(locator: locator, sessions: playback)
    }

    public func openLiveTVReplay(id: String, start: Date, end: Date) async throws -> any LiveTVStreamLease {
        let record = try await client.record(id)
        guard record.isLive, let interval = record.replay?.availability.playableInterval(start: start, end: end, at: Date())
        else { throw ServerLiveTVError.noCompatibleStream }
        let locator = try await open(id, record: record, replay: interval)
        return IPTVLiveLease(locator: locator, sessions: playback)
    }

    public func warmLiveTVConnection() async {
        await playback.warmConnection()
    }

    public var supportsLiveTVChannelScanning: Bool {
        client.credential.mode != .file
    }

    public var maxConcurrentLiveTVChannelProbes: Int { 1 }

    public func probeLiveTVChannel(id: String) async throws -> ServerLiveTVChannelProbeResult {
        try await playback.probeLiveChannel(id: id)
    }

    #if DEBUG
    var hasSharedPlaybackHTTPForTesting: Bool {
        get async { await playback.hasSharedPlaybackHTTPForTesting }
    }

    func setBeforeLiveLineupReadForTesting(_ hook: (@Sendable () -> Void)?) async {
        await client.setBeforeLiveLineupReadForTesting(hook)
    }

    func simulateIdleSuspensionForTesting() async {
        await client.simulateIdleSuspensionForTesting()
    }
    #endif

    public func teardown() async {
        await guideIndex?.cancel()
        await client.cancel()
        await playback.closeAll()
    }

    private func open(_ id: String, record: IPTVRecord, replay: DateInterval? = nil) async throws -> AuthenticatedHTTPPlaybackLocator {
        let session = UUID().uuidString
        let hls: Bool
        if let replay {
            if case .playlist(let template) = record.replay, let liveURL = record.streamURL {
                guard let url = template.url(liveURL: liveURL, start: replay.start, end: replay.end, at: Date())
                else { throw ServerLiveTVError.noCompatibleStream }
                hls = url.pathExtension.lowercased() == "m3u8"
            } else if case .xtream(_, let usesHLS) = record.replay {
                hls = usesHLS
            } else { throw ServerLiveTVError.noCompatibleStream }
        } else { hls = record.streamURL?.pathExtension.lowercased() == "m3u8" }
        let locator = try AuthenticatedHTTPPlaybackLocator(
            provider: .iptv, accountID: context.accountID, credentialRevision: context.credentialRevision,
            itemID: id, deliveryMode: hls ? .hls : .directFile,
            resource: AuthenticatedHTTPResource(pathBase: .configuredBaseURL, path: "iptv/" + session),
            playSessionID: session
        )
        try await playback.register(locator, isLive: record.isLive && replay == nil, record: record, replay: replay)
        return locator
    }

    private func applyingWatch(_ items: [MediaItem]) async -> [MediaItem] {
        let history = trackerWatchHistory.flatMap { $0.enabled ? $0 : nil }
        let records = await history == nil ? watch.records(for: items.map(\.id)) : [:]
        let played: [String: PlayedStreamFacts]
        do { played = try await client.playedFacts(for: items) } catch {
            PlozzLog.playback.error("IPTV played stream facts could not be read")
            played = [:]
        }
        let matched: [String: String]
        do { matched = try await client.matchedTMDBIDs(for: items) } catch {
            PlozzLog.networking.error("IPTV title matches could not be read")
            matched = [:]
        }
        return items.map { original in
            var item = original
            if let tmdb = matched[original.id] { item.providerIDs["tmdb"] = tmdb }
            if let facts = played[item.id] { item = item.applyingPlayedStreamFacts(facts) }
            if let history { return history.project(item.taggingSource(context.accountID)) }
            item.sourceAccountID = context.accountID
            if let record = records[item.id] {
                item.resumePosition = record.position
                item.isPlayed = record.played
                item.lastPlayedAt = record.updatedAt
                item.runtime = record.duration ?? item.runtime
            }
            return projectingWatchHistory(item)
        }
    }
}

extension IPTVProvider: PlayedStreamFactsRecording {
    public func recordPlayedStreamFacts(_ facts: PlayedStreamFacts, itemID: String) async {
        do { try await client.recordPlayedFacts(facts, itemID: itemID) } catch {
            PlozzLog.playback.error("IPTV played stream facts could not be kept")
        }
    }
}

extension IPTVProvider: ExternalPlaybackProviding {
    public func externalPlaybackInfo(
        for itemID: String, mediaSourceID: String?, player: ExternalPlayer,
        streaming: StreamingPlaybackOptions?
    ) async throws -> PlaybackRequest {
        guard streaming?.requiresConversionPolicy != true else { throw ExternalPlayerError.unsupportedSource }
        let record = try await client.record(itemID, details: true)
        guard !record.isLive, record.item.kind == .movie || record.item.kind == .episode,
              mediaSourceID == nil else {
            throw ExternalPlayerError.unsupportedSource
        }
        let delivery = try await client.delivery(itemID)
        guard delivery.headers.isEmpty, ExternalPlayerURL.isSupportedMediaURL(delivery.url, player: player) else {
            throw ExternalPlayerError.unsupportedSource
        }
        let item = await applyingWatch([record.item])[0]
        try Task.checkCancellation()
        return PlaybackRequest(
            item: item, streamURL: delivery.url, startPosition: item.resumePosition ?? 0,
            sourceProvider: .iptv, serverName: session.server.name
        )
    }
}

private struct IPTVLiveLease: LiveTVStreamLease {
    let locator: AuthenticatedHTTPPlaybackLocator
    let sessions: IPTVPlaybackSessions
    var playbackSource: PlaybackSource { .authenticatedHTTP(locator) }
    func report(_ update: LiveTVPlaybackUpdate) async {}
    func preconnectIfSupported() async {
        if let id = locator.playSessionID { await sessions.preconnect(id) }
    }
    func close() async {
        if let id = locator.playSessionID { await sessions.close(id) }
    }
}

private actor IPTVPlaybackSessions {
    private struct Delivery: Sendable {
        let url: URL
        let proxy: IPTVPlaybackProxy?
    }
    private struct Entry {
        let locator: AuthenticatedHTTPPlaybackLocator
        let isLive: Bool
        let replay: DateInterval?
        var record: IPTVRecord?
        var pending: Task<Delivery, Error>?
        var delivery: Delivery?
        var started = false
    }
    private let client: IPTVClient
    private let configuration: URLSessionConfiguration?
    private var sharedPlaybackHTTP: IPTVHTTP?
    private var activeProbeTask: Task<Void, Never>?
    private var lastWarmedAt: TimeInterval?
    private var warmupTask: Task<Void, Never>?
    private var warmupID: UUID?
    private var warmupWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var isClosed = false
    private var entries: [String: Entry] = [:]

    #if DEBUG
    var hasSharedPlaybackHTTPForTesting: Bool { sharedPlaybackHTTP != nil }
    #endif

    init(client: IPTVClient, configuration: URLSessionConfiguration?) {
        self.client = client
        self.configuration = configuration
    }

    private func playbackHTTP(sensitiveValues: [String]) -> IPTVHTTP {
        if let sharedPlaybackHTTP { return sharedPlaybackHTTP }
        let http = IPTVHTTP(
            configuration: configuration, resourceTimeout: 86_400,
            sensitiveValues: sensitiveValues, redirectScope: .playback
        )
        sharedPlaybackHTTP = http
        return http
    }

    func warmConnection() async {
        guard !isClosed, !Task.isCancelled else { return }
        if warmupTask == nil {
            guard !entries.values.contains(where: { $0.isLive }) else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if let lastWarmedAt, now - lastWarmedAt < 30 { return }
            let credential = client.credential
            let hasAlternates = !credential.alternateAddresses.isEmpty
            guard credential.mode == .xtream || (credential.mode == .playlist && hasAlternates) else { return }
            let pooledHTTP = playbackHTTP(sensitiveValues: [credential.password])
            let id = UUID()
            warmupID = id
            warmupTask = Task { [client, pooledHTTP, credential] in
                let recordTimestamp: Bool
                do {
                    if hasAlternates {
                        await client.warmPortals(using: pooledHTTP)
                    }
                    try Task.checkCancellation()
                    if credential.mode == .xtream {
                        try await client.authenticate()
                    }
                    if !hasAlternates, !Task.isCancelled {
                        await pooledHTTP.warmOrigin(credential.address)
                    }
                    recordTimestamp = !Task.isCancelled
                } catch {
                    recordTimestamp = !Task.isCancelled && !(error is CancellationError)
                }
                await self.finishWarmup(id: id, recordTimestamp: recordTimestamp)
            }
        }
        await waitForWarmup()
    }

    private func finishWarmup(id: UUID, recordTimestamp: Bool) {
        guard warmupID == id else { return }
        warmupID = nil
        warmupTask = nil
        if !isClosed, recordTimestamp {
            lastWarmedAt = ProcessInfo.processInfo.systemUptime
        }
        let waiters = warmupWaiters.values
        warmupWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func waitForWarmup() async {
        guard warmupTask != nil, !isClosed else { return }
        let waiterID = UUID()
        await withTaskCancellationHandler {
            if Task.isCancelled {
                cancelWarmupWaiter(waiterID)
                return
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                warmupWaiters[waiterID] = continuation
            }
        } onCancel: {
            Task { await self.cancelWarmupWaiter(waiterID) }
        }
    }

    private func cancelWarmupWaiter(_ waiterID: UUID) {
        warmupWaiters.removeValue(forKey: waiterID)?.resume()
        if warmupWaiters.isEmpty {
            warmupID = nil
            warmupTask?.cancel()
            warmupTask = nil
        }
    }

    var hasLiveSession: Bool { entries.values.contains { $0.isLive || $0.replay != nil } }

    private var isPlaying: Bool {
        hasLiveSession || entries.values.contains { $0.pending != nil || $0.delivery != nil }
    }

    func register(_ locator: AuthenticatedHTTPPlaybackLocator, isLive: Bool, record: IPTVRecord, replay: DateInterval?) throws {
        guard !isClosed else { throw CancellationError() }
        guard let id = locator.playSessionID, entries.count < 32 else { throw AppError.invalidResponse }
        entries[id] = Entry(locator: locator, isLive: isLive, replay: replay, record: replay == nil ? record : nil)
    }

    func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL {
        guard !isClosed else { throw CancellationError() }
        guard let id = locator.playSessionID, let entry = entries[id], entry.locator == locator else {
            throw AppError.unauthorized
        }
        if let delivery = entry.delivery { return delivery.url }
        let task: Task<Delivery, Error>
        if let pending = entry.pending { task = pending }
        else {
            let cachedRecord = entry.record
            entries[id]?.record = nil
            let credential = client.credential
            let pooledHTTP = playbackHTTP(sensitiveValues: [credential.password])
            let cancelledProbe = activeProbeTask
            cancelledProbe?.cancel()
            task = Task { [client, pooledHTTP, cachedRecord, isLive = entry.isLive, replay = entry.replay] in
                await cancelledProbe?.value
                try Task.checkCancellation()
                let delivery: IPTVStreamDelivery
                if let replay {
                    delivery = try await client.replayDelivery(id: locator.itemID, interval: replay)
                } else if let cachedRecord {
                    delivery = try await client.delivery(for: cachedRecord)
                } else {
                    delivery = try await client.delivery(locator.itemID)
                }
                let proxy = try IPTVPlaybackProxy(
                    origin: delivery.url, headers: delivery.headers, formatHint: delivery.formatHint,
                    sharedHTTP: pooledHTTP,
                    originPortal: delivery.originPortal,
                    alternateOrigins: delivery.alternateOrigins,
                    portalPool: client.portalPool,
                    sensitiveValues: [credential.password], content: isLive ? .live : .onDemand
                )
                do { return try await Delivery(url: proxy.start(), proxy: proxy) }
                catch { await proxy.stop(); throw error }
            }
            entries[id]?.pending = task
        }
        let delivery: Delivery
        do {
            delivery = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
        } catch {
            await close(id)
            throw error
        }
        guard !isClosed, entries[id] != nil, !Task.isCancelled else {
            await delivery.proxy?.stop()
            await close(id)
            throw CancellationError()
        }
        entries[id]?.delivery = delivery
        entries[id]?.pending = nil
        return delivery.url
    }

    func recordEvent(_ event: PlaybackEvent, sessionID: String, itemID: String) throws -> Bool {
        guard var entry = entries[sessionID] else {
            if event == .stop { return false }
            throw AppError.unauthorized
        }
        guard entry.locator.itemID == itemID else { throw AppError.unauthorized }
        if event == .start { entry.started = true; entries[sessionID] = entry }
        return entry.started
    }

    func preconnect(_ id: String) async {
        guard let entry = entries[id], entry.isLive, let proxy = entry.delivery?.proxy else { return }
        await proxy.preconnectDirectLive()
    }

    func close(_ id: String) async {
        guard let entry = entries.removeValue(forKey: id) else { return }
        entry.pending?.cancel()
        await entry.delivery?.proxy?.stop()
        if let pending = entry.pending, case .success(let delivery) = await pending.result {
            await delivery.proxy?.stop()
        }
    }

    func probeLiveChannel(id: String) async throws -> ServerLiveTVChannelProbeResult {
        guard !isClosed else { throw CancellationError() }
        guard !isPlaying else {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .rateLimited)
        }
        let record: IPTVRecord
        do {
            record = try await client.record(id)
        } catch {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
        }
        guard record.isLive else {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
        }
        let delivery: IPTVStreamDelivery
        do {
            delivery = try await client.delivery(for: record)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return Self.probeResult(for: error)
        }
        while let previous = activeProbeTask {
            await previous.value
            if activeProbeTask == previous { activeProbeTask = nil }
            try Task.checkCancellation()
        }
        guard !isClosed else { throw CancellationError() }
        guard !isPlaying else {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .rateLimited)
        }
        let pooledHTTP = playbackHTTP(sensitiveValues: [client.credential.password])
        let probeTask = Task<ServerLiveTVChannelProbeResult, Error> {
            try await Self.executeLiveChannelProbe(delivery: delivery, http: pooledHTTP)
        }
        let waiter = Task<Void, Never> {
            await withTaskCancellationHandler {
                _ = await probeTask.result
            } onCancel: {
                probeTask.cancel()
            }
        }
        activeProbeTask = waiter
        defer {
            if activeProbeTask == waiter { activeProbeTask = nil }
        }
        let result = await withTaskCancellationHandler {
            await probeTask.result
        } onCancel: {
            probeTask.cancel()
        }
        try Task.checkCancellation()
        guard !isClosed else { throw CancellationError() }
        if probeTask.isCancelled {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .rateLimited)
        }
        return try result.get()
    }

    private static let probeMaxBinaryBytes = 2_097_152
    private static let probeMaxManifestBytes = 262_144
    private static let probeRequestTimeout: TimeInterval = 8
    private static let probeReadBudgetSeconds: TimeInterval = 3
    private static let probeRetryMissingDelayNanoseconds: UInt64 = 300_000_000

    private static func executeLiveChannelProbe(
        delivery: IPTVStreamDelivery,
        http: IPTVHTTP
    ) async throws -> ServerLiveTVChannelProbeResult {
        let first = try await probeURLOnce(
            requestURL: delivery.url,
            headers: delivery.headers,
            timeout: probeRequestTimeout,
            http: http
        )
        if first.reason == .repeatedlyMissing {
            try await LiveTVTimer.sleep(nanoseconds: probeRetryMissingDelayNanoseconds)
            let second = try await probeURLOnce(
                requestURL: delivery.url,
                headers: delivery.headers,
                timeout: probeRequestTimeout,
                http: http
            )
            if second.reason == .repeatedlyMissing {
                return ServerLiveTVChannelProbeResult(status: .unavailable, reason: .repeatedlyMissing)
            }
            return second
        }
        return first
    }

    private static func probeURLOnce(
        requestURL: URL,
        headers: [String: String],
        timeout: TimeInterval,
        http: IPTVHTTP
    ) async throws -> ServerLiveTVChannelProbeResult {
        let opened: (IPTVHTTPChunkStream, HTTPURLResponse)
        do {
            opened = try await http.chunks(url: requestURL, headers: headers, timeout: timeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return probeResult(for: error)
        }
        let (stream, response) = opened
        defer { stream.cancel() }
        let finalURL = response.url ?? requestURL

        var buffer = Data()
        buffer.reserveCapacity(65_536)
        let readStart = ProcessInfo.processInfo.systemUptime
        let deadline = readStart + probeReadBudgetSeconds
        var hitEOF = false

        do {
            while buffer.count < 16 {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else {
                    return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .timedOut)
                }
                try Task.checkCancellation()
                switch try await nextChunkBefore(stream: stream, timeout: remaining) {
                case .chunk(let chunk):
                    buffer.append(chunk)
                case .eof:
                    hitEOF = true
                case .timedOut:
                    return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .timedOut)
                }
                if hitEOF { break }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return probeResult(for: error)
        }

        if let _ = IPTVPlaybackProxy.nonVideoBodyFormat(buffer) {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
        }

        if IPTVPlaybackProxy.isManifest(response, prefix: buffer) {
            var manifestEOF = hitEOF
            var timedOut = false
            do {
                while !manifestEOF, buffer.count < probeMaxManifestBytes {
                    let remaining = deadline - ProcessInfo.processInfo.systemUptime
                    guard remaining > 0 else { timedOut = true; break }
                    try Task.checkCancellation()
                    switch try await nextChunkBefore(stream: stream, timeout: remaining) {
                    case .chunk(let chunk):
                        buffer.append(chunk)
                    case .eof:
                        manifestEOF = true
                    case .timedOut:
                        timedOut = true
                    }
                    if timedOut { break }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return probeResult(for: error)
            }
            stream.cancel()
            if timedOut {
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .timedOut)
            }
            guard let text = String(data: buffer, encoding: .utf8),
                  let facts = IPTVStreamResolutionParser.parseHLSPlaylist(text, baseURL: finalURL) else {
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .invalidManifest)
            }
            if facts.hasEndList {
                return ServerLiveTVChannelProbeResult(status: .unavailable, reason: .offlinePlaceholder)
            }
            var dimensions = facts.declaredResolution
            var bitrateKbps = facts.declaredBitrateKbps
            var segmentURL: URL? = facts.isMaster ? nil : facts.targetURL
            if facts.isMaster, let variantURL = facts.targetURL {
                let variantHeaders = IPTVCredential.sameOrigin(requestURL, variantURL) ? headers : [:]
                if let variantFacts = try await fetchHLSPlaylist(url: variantURL, headers: variantHeaders, http: http) {
                    if variantFacts.hasEndList {
                        return ServerLiveTVChannelProbeResult(status: .unavailable, reason: .offlinePlaceholder)
                    }
                    segmentURL = variantFacts.targetURL
                }
            }
            if (dimensions == nil || bitrateKbps == nil), let segmentURL {
                let segmentHeaders = IPTVCredential.sameOrigin(requestURL, segmentURL) ? headers : [:]
                let seg = try await probeSegmentMedia(url: segmentURL, headers: segmentHeaders, http: http)
                if dimensions == nil { dimensions = seg.dimensions }
                if bitrateKbps == nil { bitrateKbps = seg.bitrateKbps }
            }
            return ServerLiveTVChannelProbeResult(
                status: .reachable,
                reason: .mediaObserved,
                measuredWidth: dimensions?.width,
                measuredHeight: dimensions?.height,
                measuredBitrateKbps: bitrateKbps
            )
        }

        if isPlainText(buffer) {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
        }

        if IPTVPlaybackProxy.isFiniteLiveMediaResponse(response, prefix: buffer) {
            return ServerLiveTVChannelProbeResult(status: .unavailable, reason: .offlinePlaceholder)
        }

        var dimensions = IPTVStreamResolutionParser.parseTransportStream(buffer)
        var bitrateKbps = IPTVStreamResolutionParser.parseTransportStreamBitrateKbps(buffer)
        let bitrateDeadline = min(deadline, readStart + 0.6)
        var nextDimensionParseBytes = 16_384
        var nextBitrateParseBytes = 32_768
        if !hitEOF {
            do {
                while buffer.count < probeMaxBinaryBytes,
                      ProcessInfo.processInfo.systemUptime < deadline {
                    let hasCore = dimensions != nil && IPTVPlaybackProxy.hasTransportStreamSync(buffer)
                    let activeDeadline = hasCore ? bitrateDeadline : deadline
                    let remaining = activeDeadline - ProcessInfo.processInfo.systemUptime
                    if hasCore && (bitrateKbps != nil || remaining <= 0) {
                        break
                    }
                    guard remaining > 0 else { break }
                    try Task.checkCancellation()
                    switch try await nextChunkBefore(stream: stream, timeout: remaining) {
                    case .chunk(let chunk):
                        buffer.append(chunk)
                        if dimensions == nil, buffer.count >= nextDimensionParseBytes {
                            dimensions = IPTVStreamResolutionParser.parseTransportStream(buffer)
                            nextDimensionParseBytes = min(probeMaxBinaryBytes, nextDimensionParseBytes * 2)
                        }
                        if bitrateKbps == nil, buffer.count >= nextBitrateParseBytes {
                            bitrateKbps = IPTVStreamResolutionParser.parseTransportStreamBitrateKbps(buffer)
                            nextBitrateParseBytes = min(probeMaxBinaryBytes, nextBitrateParseBytes * 2)
                        }
                    case .eof:
                        hitEOF = true
                    case .timedOut:
                        break
                    }
                    if hitEOF || (hasCore && bitrateKbps == nil && ProcessInfo.processInfo.systemUptime >= bitrateDeadline) {
                        break
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if dimensions == nil { return probeResult(for: error) }
            }
        }
        stream.cancel()

        if hitEOF {
            return ServerLiveTVChannelProbeResult(status: .unavailable, reason: .offlinePlaceholder)
        }

        if dimensions == nil {
            dimensions = IPTVStreamResolutionParser.parseTransportStream(buffer)
        }
        if bitrateKbps == nil {
            bitrateKbps = IPTVStreamResolutionParser.parseTransportStreamBitrateKbps(buffer)
        }
        let hasMedia = IPTVPlaybackProxy.hasTransportStreamSync(buffer) || dimensions != nil
            || hasAudioOrMP4Magic(buffer)
        guard hasMedia else {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
        }
        return ServerLiveTVChannelProbeResult(
            status: .reachable,
            reason: .mediaObserved,
            measuredWidth: dimensions?.width,
            measuredHeight: dimensions?.height,
            measuredBitrateKbps: bitrateKbps
        )
    }

    private static func fetchHLSPlaylist(
        url: URL, headers: [String: String], http: IPTVHTTP
    ) async throws -> IPTVStreamResolutionParser.HLSPlaylistFacts? {
        let opened: (IPTVHTTPChunkStream, HTTPURLResponse)
        do { opened = try await http.chunks(url: url, headers: headers, timeout: 5) }
        catch is CancellationError { throw CancellationError() }
        catch { return nil }
        let (stream, response) = opened
        defer { stream.cancel() }
        let deadline = ProcessInfo.processInfo.systemUptime + probeReadBudgetSeconds
        var data = Data()
        var hitEOF = false
        var timedOut = false
        do {
            while !hitEOF, data.count < probeMaxManifestBytes {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else { timedOut = true; break }
                try Task.checkCancellation()
                switch try await nextChunkBefore(stream: stream, timeout: remaining) {
                case .chunk(let chunk):
                    data.append(chunk)
                case .eof:
                    hitEOF = true
                case .timedOut:
                    timedOut = true
                }
                if timedOut { break }
            }
        } catch is CancellationError { throw CancellationError() }
        catch { return nil }
        if timedOut { return nil }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return IPTVStreamResolutionParser.parseHLSPlaylist(text, baseURL: response.url ?? url)
    }

    private static func probeSegmentMedia(
        url: URL, headers: [String: String], http: IPTVHTTP
    ) async throws -> (dimensions: IPTVStreamDimensions?, bitrateKbps: Int?) {
        let opened: (IPTVHTTPChunkStream, HTTPURLResponse)
        do { opened = try await http.chunks(url: url, headers: headers, timeout: 5) }
        catch is CancellationError { throw CancellationError() }
        catch { return (nil, nil) }
        let (stream, _) = opened
        defer { stream.cancel() }
        let deadline = ProcessInfo.processInfo.systemUptime + probeReadBudgetSeconds
        var data = Data()
        data.reserveCapacity(65_536)
        var dimensions: IPTVStreamDimensions?
        var bitrateKbps: Int?
        var skipTransportParsing = false
        var nextDimensionParseBytes = 16_384
        var nextBitrateParseBytes = 32_768
        var hitEOF = false
        do {
            while !hitEOF, data.count < probeMaxBinaryBytes {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else { break }
                try Task.checkCancellation()
                switch try await nextChunkBefore(stream: stream, timeout: remaining) {
                case .chunk(let chunk):
                    data.append(chunk)
                    if !skipTransportParsing, data.count >= 4_096,
                       !IPTVPlaybackProxy.hasTransportStreamSync(data),
                       hasAudioOrMP4Magic(data) {
                        skipTransportParsing = true
                        break
                    }
                    if !skipTransportParsing {
                        if dimensions == nil, data.count >= nextDimensionParseBytes {
                            dimensions = IPTVStreamResolutionParser.parseTransportStream(data)
                            nextDimensionParseBytes = min(probeMaxBinaryBytes, nextDimensionParseBytes * 2)
                        }
                        if bitrateKbps == nil, data.count >= nextBitrateParseBytes {
                            bitrateKbps = IPTVStreamResolutionParser.parseTransportStreamBitrateKbps(data)
                            nextBitrateParseBytes = min(probeMaxBinaryBytes, nextBitrateParseBytes * 2)
                        }
                    }
                case .eof, .timedOut:
                    hitEOF = true
                }
                if skipTransportParsing || (dimensions != nil && bitrateKbps != nil) { break }
            }
        } catch is CancellationError { throw CancellationError() }
        catch { /* fall through to parse what arrived */ }
        if !skipTransportParsing {
            if dimensions == nil { dimensions = IPTVStreamResolutionParser.parseTransportStream(data) }
            if bitrateKbps == nil { bitrateKbps = IPTVStreamResolutionParser.parseTransportStreamBitrateKbps(data) }
        }
        return (dimensions, bitrateKbps)
    }

    private enum ProbeChunkOutcome: Sendable {
        case chunk(Data)
        case eof
        case timedOut
    }

    private static func nextChunkBefore(
        stream: IPTVHTTPChunkStream,
        timeout: TimeInterval
    ) async throws -> ProbeChunkOutcome {
        let nanos = UInt64(max(10_000_000, timeout * 1_000_000_000))
        return try await withThrowingTaskGroup(of: ProbeChunkOutcome.self) { group in
            group.addTask {
                if let chunk = try await stream.nextChunk() {
                    return .chunk(chunk)
                }
                return .eof
            }
            group.addTask {
                try await LiveTVTimer.sleep(nanoseconds: nanos)
                return .timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { return .timedOut }
            if case .timedOut = first {
                stream.cancel()
            }
            return first
        }
    }

    private static func isPlainText(_ data: Data) -> Bool {
        data.prefix(512).allSatisfy { $0 >= 32 && $0 != 127 || [9, 10, 13].contains($0) }
    }

    private static func hasAudioOrMP4Magic(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(8))
        if bytes.count >= 8 {
            let box = String(bytes: bytes[4..<8], encoding: .ascii)
            if box == "ftyp" || box == "styp" || box == "moof" || box == "mdat" { return true }
        }
        return bytes.count >= 2 && bytes[0] == 0xFF && (bytes[1] & 0xF6) == 0xF0
    }

    private static func probeResult(for error: Error) -> ServerLiveTVChannelProbeResult {
        if let iptvError = error as? IPTVError {
            switch iptvError {
            case .authentication, .expired, .httpStatus(401), .httpStatus(403), .httpStatus(407):
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .authorizationRequired)
            case .httpStatus(404), .httpStatus(410):
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .repeatedlyMissing)
            case .httpStatus(451):
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .restricted)
            case .httpStatus(429):
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .rateLimited)
            case .httpStatus:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .serverFailure)
            case .unsupported:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
            case .malformed:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .invalidManifest)
            case .invalidAddress:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsafeOrigin)
            default:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .serverFailure)
            }
        }
        if error is LiveTVSourceImportError {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsafeOrigin)
        }
        if let appError = error as? AppError {
            switch appError {
            case .notFound:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .repeatedlyMissing)
            case .unauthorized, .invalidCredentials:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .authorizationRequired)
            case .accessRestricted:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .restricted)
            case .rateLimited, .conflict:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .rateLimited)
            case .serverUnreachable:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .networkUnavailable)
            case .invalidResponse:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .serverFailure)
            default:
                return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .unsupportedMedia)
            }
        }
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .timedOut)
        }
        return ServerLiveTVChannelProbeResult(status: .uncertain, reason: .networkUnavailable)
    }

    func closeAll() async {
        isClosed = true
        let pendingWarmup = warmupTask
        warmupID = nil
        warmupTask = nil
        lastWarmedAt = nil
        let waiters = warmupWaiters.values
        warmupWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        pendingWarmup?.cancel()
        await pendingWarmup?.value
        activeProbeTask?.cancel()
        await activeProbeTask?.value
        activeProbeTask = nil
        for id in Array(entries.keys) { await close(id) }
        sharedPlaybackHTTP?.cancel()
        sharedPlaybackHTTP = nil
    }
}
