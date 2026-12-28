import CoreModels
import CoreNetworking
import Foundation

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

    public init(
        context: ProviderResolutionContext, durableStore: DurableLocalStateStore? = nil,
        cacheDirectory: URL? = nil, configuration: URLSessionConfiguration? = nil,
        guideLoader: IPTVGuideLoader? = nil, guideIndex: (any IPTVGuideIndexLoading)? = nil
    ) throws {
        guard context.session.server.provider == .iptv, let local = context.localMediaContext,
              local.accountID == context.accountID else { throw ProviderResolutionError.localMediaContextRequired(.iptv) }
        let credential = try IPTVCredential.decode(context.session.accessToken)
        usesPerChannelLiveTVGuide = credential.mode == .xtream && credential.explicitGuideURLs.isEmpty
        self.context = context
        self.guideLoader = guideLoader
        self.guideIndex = guideIndex
        session = context.session
        client = try IPTVClient(
            credential: credential, directory: cacheDirectory, configuration: configuration,
            liveFormatPreference: credential.mode == .xtream
                ? .init(accountID: local.accountID, profileID: local.profileID) : nil
        )
        watch = LocalMediaWatchStore(localMediaContext: local, durableStore: durableStore)
        playback = IPTVPlaybackSessions(client: client, configuration: configuration)
        LiveTVSourceDiagnostics.shared.record(
            .providerCreated,
            identities: [.account: context.accountID, .catalog: credential.identity.uuidString],
            flags: [.xtream: credential.mode == .xtream, .localFile: credential.mode == .file]
        )
    }

    public var capabilities: ProviderCapability { [.video] }
    public var catalogIdentityRequiresEnrichment: Bool { true }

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
        // A playlist import validates the response itself. Probing it first
        // makes slow providers generate the same large playlist twice.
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
        return MediaPage(items: await applyingWatch(result.items), startIndex: result.startIndex, totalCount: result.totalCount)
    }

    public func item(id: String) async throws -> MediaItem {
        let item = try await client.record(id, details: true).item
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
        try await client.cachedLiveTVCatalog()
    }

    public func refreshLiveTVAvailability() async throws -> ServerLiveTVAvailability {
        await invalidateLiveTVGuideCache()
        try await client.ensureCatalog("live", force: true)
        return try await liveTVAvailability()
    }

    public func invalidateLiveTVGuideCache() async {
        await guideIndex?.invalidate()
        await client.invalidateGuideCache()
    }

    public func updateSavedLiveTVGuide() async throws -> Date? {
        guard let guideIndex else { return nil }
        var next: Date?
        // The lineup first, so the guide is matched against current channels.
        if let interval = guideIndex.updateInterval {
            next = try await client.refreshSavedLiveLineup(olderThan: interval)
        }
        for url in try await client.savedGuideURLs() {
            try Task.checkCancellation()
            let due = try await guideIndex.updateSaved(
                url: url,
                catalog: { [client] in
                    guard let channels = try await client.savedGuideChannels() else { throw AppError.notFound }
                    return channels
                },
                download: { [client] previous in try await client.guideResponse(from: url, previous: previous) }
            )
            if let due { next = min(next ?? due, due) }
        }
        return next
    }

    public func completeLiveTVGuideDiscovery() async throws -> Bool? {
        try await client.completeGuideDiscovery()
    }

    public func liveTVChannels() async throws -> [ServerLiveTVChannel] {
        try await client.liveChannels()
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
                try await retrieveGuide(channelIDs: channelIDs, from: from, to: to, diagnostics: diagnostics, onPreview: onPreview)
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
                // A fresh saved index must not immediately resurrect listings after denial.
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
        guard credential.mode == .xtream, credential.explicitGuideURLs.isEmpty else {
            return try await xmlTVGuide(channelIDs: channelIDs, from: from, to: to, diagnostics: diagnostics)
        }
        try await client.ensureCatalog("live")
        guard let lineup = try await client.savedGuideLineup() else { return [] }
        var seen = Set<String>()
        let requestedIDs = channelIDs.filter { seen.insert($0).inserted }
        let guided = requestedIDs.compactMap { lineup.byID[$0] }.filter(\.hasGuideID)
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
        // Native listings use stream IDs, even when the channel has no XMLTV guide ID.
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
                    try await client.guide(channelID: id, from: from, to: to)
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

    /// Some native tables begin at "now" even when XMLTV still contains earlier airings.
    /// Prefer the native airing on overlaps, without discarding the other source's history.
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
                catalogRevision: lineup.revision, pinnedCatalog: { lineup.ordered.filter(\.hasGuideID) }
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
                    guideName: record.guideName, country: record.guideCountry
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
                    // Use one whole-guide endpoint, never a per-channel recovery fan-out.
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
        // Neither a complete nor a partial XMLTV answer may publish rows from a superseded lineup.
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
        loader: IPTVGuideLoader?, catalog: IPTVClient.SavedGuideLineup?, diagnostics: IPTVGuideDiagnostics
    ) async throws -> [ServerLiveTVProgramme] {
        try Task.checkCancellation()
        let request = IPTVGuideDiagnostics.Request()
        do {
            let programmes = try await IPTVGuideDiagnostics.$request.withValue(request) {
                if let guideIndex, let catalog {
                    return try await guideIndex.programmes(
                        url: url, channels: channels, from: from, to: to,
                        trustsGuideIDs: usesPerChannelLiveTVGuide, catalogRevision: catalog.revision,
                        pinnedCatalog: { catalog.ordered },
                        download: { [client] previous in
                            let response = try await client.guideResponse(from: url, previous: previous)
                            request.parsing()
                            return response
                        }
                    )
                }
                let data = try await client.guideData(from: url)
                guard let loader else { throw ServerLiveTVError.unsupportedAPI }
                request.parsing()
                return try await loader(data, url, channels, from, to)
            }
            try Task.checkCancellation()
            diagnostics.record(request, endpoint: .xmltv, rows: programmes.count)
            return programmes
        } catch {
            if let failure = error as? LiveTVSourceImportError,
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

        fileprivate var hasGuideID: Bool {
            guideID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }

        public init(id: String, name: String, guideID: String?, guideName: String? = nil, country: String? = nil) {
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

    #if DEBUG
    var hasSharedPlaybackHTTPForTesting: Bool {
        get async { await playback.hasSharedPlaybackHTTPForTesting }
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
        if let trackerWatchHistory, trackerWatchHistory.enabled {
            return items.map { trackerWatchHistory.project($0.taggingSource(context.accountID)) }
        }
        let records = await watch.records(for: items.map(\.id))
        return items.map { original in
            var item = original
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
        // App-link APIs do not carry arbitrary HTTP headers. Never silently drop
        // authentication, referer or user-agent requirements, or export the proxy.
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
    /// Per-account pooled playback HTTP client so channel switches reuse DNS, TCP sockets,
    /// and TLS session tickets on the same IPTV origin without sharing state across accounts.
    private var sharedPlaybackHTTP: IPTVHTTP?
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

    /// Probes configured IPTV server origins in parallel (0 stream slots) on bare origins without
    /// credentials or redirects to rank by RTT, keep the fastest healthy server's TCP/TLS
    /// connection warm, and pre-authenticate account-based providers before the first channel tune.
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
            task = Task { [client, pooledHTTP, cachedRecord, isLive = entry.isLive, replay = entry.replay] in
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
        for id in Array(entries.keys) { await close(id) }
        sharedPlaybackHTTP?.cancel()
        sharedPlaybackHTTP = nil
    }
}
