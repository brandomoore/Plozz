import CoreModels
import CoreNetworking
import CryptoKit
import Foundation

public struct LiveTVGuideIndexState: Codable, Equatable, Sendable {
    let generation: UUID
    let projection: String
    var lineupKey: String? = nil
    let digest: String
    let lowerBound: Date
    let upperBound: Date
    var expiresAt: Date
    var cacheMetadata: XMLTVGuideCacheMetadata? = nil
    var emptyFeedRetryAt: Date? = nil

    private enum CodingKeys: String, CodingKey {
        case generation, projection, lineupKey, digest, lowerBound, upperBound, expiresAt, cacheMetadata
    }

    func contains(_ range: DateInterval) -> Bool {
        range.start >= lowerBound && range.end <= upperBound
    }

    func isReusable(at now: Date) -> Bool {
        emptyFeedRetryAt.map { now < $0 } ?? true
    }

    func updateDue(interval: TimeInterval) -> Date {
        cacheMetadata?.checkedAt.addingTimeInterval(interval) ?? expiresAt
    }
}

enum LiveTVGuideIndexError: Error { case generationChanged }

public actor LiveTVGuideIndex {
    public typealias PinnedCatalog = @Sendable () throws -> [LiveTVChannel]
    public typealias Download = @Sendable () async throws -> XMLTVDownloadedDocument
    public typealias Revalidate = @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    private let cache: LiveTVIndexedCache
    private let language: String?
    private let clock: @Sendable () -> Date
    private let updateInterval: @Sendable () -> TimeInterval?
    private var epoch = UUID()
    private var revalidationEpoch = UUID()
    private var closed = false
    private var invalidating = false
    private var validated: [URL: UUID] = [:]
    private var requiresValidation = false
    private var revalidated: [URL: UUID] = [:]
    private var requiresRevalidation = false
    private var cachedProjection: (revision: String, value: String)?
    private struct CachedIconsKey: Equatable {
        let url: URL
        let generation: UUID
        let trustsGuideIDs: Bool
        let catalogRevision: String
    }
    private var cachedChannelIconsEntries: [(key: CachedIconsKey, icons: [String: URL])] = []
    private static let maximumCachedChannelIconEntries = 4
    private struct ProjectionBuild {
        let id: UUID
        let epoch: UUID
        let task: Task<Void, Never>
        var cancelling = false
        var waiters: [UUID: CheckedContinuation<String, any Error>] = [:]
    }
    private var projectionBuilds: [String: ProjectionBuild] = [:]
    private var flight: Flight?
    private var unreportedChanges: [URL: SavedGuideSourceChange] = [:]
    private var transientTasks: [UUID: Task<[LiveTVProgram], any Error>] = [:]
    private var admissionWaiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
    private var reindexTasks: [URL: Task<Void, Never>] = [:]

    private enum Resolution: Sendable {
        case indexed(LiveTVGuideIndexState)
        case imported(LiveTVGuideIndexState, change: SavedGuideSourceChange)
        case transient(Data)
    }

    private struct Flight {
        let id: UUID
        let url: URL
        let projection: String
        let epoch: UUID
        let revalidationEpoch: UUID
        let forced: Bool
        let task: Task<Void, Never>
        let progress: GuideProgressRelay
        var cancelling = false
        var waiters: [UUID: CheckedContinuation<Resolution, any Error>] = [:]
    }

    public init(
        cache: LiveTVIndexedCache, preferredLanguage: String? = LanguageMatch.deviceLanguageCode,
        clock: @escaping @Sendable () -> Date = Date.init,
        updateInterval: @escaping @Sendable () -> TimeInterval? = { nil }
    ) {
        self.cache = cache
        language = preferredLanguage
        self.clock = clock
        self.updateInterval = updateInterval
    }

    #if DEBUG
    func waitForWaitersForTesting(_ count: Int) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while (flight?.waiters.count ?? 0) < count, ContinuousClock.now < deadline {
            await Task.yield()
        }
    }
    func waitForReindexForTesting() async {
        while let task = reindexTasks.values.first { await task.value }
    }
    func waitForAdmissionForTesting() async {
        let deadline = ContinuousClock.now + .seconds(2)
        while admissionWaiters.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
    }
    #endif

    public func programs(
        from url: URL, catalog: [LiveTVChannel], channels: [LiveTVChannel],
        range: DateInterval, download: @escaping Download
    ) async throws -> [LiveTVProgram] {
        try await programs(from: url, catalog: catalog, channels: channels, range: range) { _ in
            .document(try await download())
        }
    }

    public func programs(
        from url: URL, catalog: [LiveTVChannel], channels: [LiveTVChannel],
        range: DateInterval, trustsGuideIDs: Bool = false, revalidate: @escaping Revalidate
    ) async throws -> [LiveTVProgram] {
        try await programs(from: url, channels: channels, range: range, trustsGuideIDs: trustsGuideIDs,
                           catalogRevision: nil, pinnedCatalog: { catalog }, revalidate: revalidate)
    }

    func programs(
        from url: URL, catalog: [LiveTVChannel], channels: [LiveTVChannel],
        range: DateInterval, trustsGuideIDs: Bool, forcing: Bool, answersFromOlderIndex: Bool = true,
        revalidate: @escaping Revalidate
    ) async throws -> [LiveTVProgram] {
        try await programs(from: url, channels: channels, range: range, trustsGuideIDs: trustsGuideIDs,
                           catalogRevision: nil, pinnedCatalog: { catalog }, forcing: forcing,
                           answersFromOlderIndex: answersFromOlderIndex, revalidate: revalidate)
    }

    public func programs(
        from url: URL, channels: [LiveTVChannel], range: DateInterval,
        trustsGuideIDs: Bool = false, catalogRevision: String?,
        pinnedCatalog: @escaping PinnedCatalog, forcing: Bool = false, answersFromOlderIndex: Bool = true,
        revalidate: @escaping Revalidate
    ) async throws -> [LiveTVProgram] {
        guard range.duration > 0, range.duration <= 172_800,
              range.start.timeIntervalSince1970.isFinite, range.end.timeIntervalSince1970.isFinite,
              channels.count <= 2_000 else { throw LiveTVCacheError.invalidRange }
        let (projection, catalog) = try await prepareProjection(revision: catalogRevision, catalog: pinnedCatalog)
        let loadCatalog: PinnedCatalog
        if let catalog { loadCatalog = { catalog } } else { loadCatalog = pinnedCatalog }
        let sourceID = Self.sourceID(url)
        let requestEpoch = epoch
        for _ in 0..<2 {
            try checkRequest(requestEpoch)
            if answersFromOlderIndex, !forcing,
               let older = try await olderIndexAnswer(
                url: url, projection: projection, catalog: loadCatalog, range: range, channels: channels,
                trustsGuideIDs: trustsGuideIDs, requestEpoch: requestEpoch
               ) {
                reindexInBackground(url: url, catalog: loadCatalog, range: range, revalidate: revalidate)
                return older
            }
            let resolution = try await resolution(
                url: url, catalog: loadCatalog, projection: projection, range: range, forcing: forcing,
                download: revalidate
            )
            try Task.checkCancellation()
            guard epoch == requestEpoch, !closed, !invalidating else { throw CancellationError() }
            switch resolution {
            case .indexed(let state), .imported(let state, _):
                guard state.contains(range) else { continue }
                do {
                    let result = try await cache.indexedAccountPrograms(
                        sourceID: sourceID, sourceURL: url, generation: state.generation,
                        channels: channels, range: range, trustsGuideIDs: trustsGuideIDs, expectedState: state
                    )
                    try Task.checkCancellation()
                    guard epoch == requestEpoch, !closed, !invalidating else { throw CancellationError() }
                    #if DEBUG
                    if !result.isEmpty { IPTVLineupProbe.record?(.nonemptySourceQueries) }
                    #endif
                    return result
                } catch LiveTVGuideIndexError.generationChanged { continue }
            case .transient(let data):
                let language = language
                let transientID = UUID()
                let progress = ServerLiveTVGuideProgress.report
                let task = Task.detached(priority: .utility) {
                    try ServerLiveTVGuideProgress.$report.withValue(progress) {
                        let parser = LiveTVXMLTVParser(
                            provider: LiveTVGuideSource.provider(for: url), preferredLanguage: language
                        )
                        return try parser.accountPrograms(
                            data: data, channels: channels, range: range, trustsGuideIDs: trustsGuideIDs
                        )
                    }
                }
                transientTasks[transientID] = task
                defer { transientTasks.removeValue(forKey: transientID) }
                let result = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: { task.cancel() }
                try Task.checkCancellation()
                guard epoch == requestEpoch, !closed, !invalidating else { throw CancellationError() }
                return result
            }
        }
        throw LiveTVGuideIndexError.generationChanged
    }

    private func olderIndexAnswer(
        url: URL, projection: String, catalog: PinnedCatalog, range: DateInterval,
        channels: [LiveTVChannel], trustsGuideIDs: Bool, requestEpoch: UUID
    ) async throws -> [LiveTVProgram]? {
        guard !requiresValidation || validated[url] == epoch, !LiveTVGuideSnapshotWriter.stationDumpOwed() else { return nil }
        let sourceID = Self.sourceID(url)
        guard let saved = try await cache.guideIndexState(sourceID: sourceID, sourceURL: url),
              saved.projection != projection, saved.contains(range), saved.isReusable(at: clock()),
              let savedLineup = saved.lineupKey else { return nil }
        let lineup = try catalog()
        try checkRequest(requestEpoch)
        let language = language
        let computedLineup = try await Self.offActor {
            try Self.lineupKey(lineup, language: language)
        }
        try checkRequest(requestEpoch)
        guard savedLineup == computedLineup else { return nil }
        do {
            let result = try await cache.indexedAccountPrograms(
                sourceID: sourceID, sourceURL: url, generation: saved.generation,
                channels: channels, range: range, trustsGuideIDs: trustsGuideIDs
            )
            try Task.checkCancellation()
            guard epoch == requestEpoch, !closed, !invalidating else { throw CancellationError() }
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    private func reindexInBackground(
        url: URL, catalog: @escaping PinnedCatalog, range: DateInterval, revalidate: @escaping Revalidate
    ) {
        guard reindexTasks[url] == nil, !closed, !invalidating else { return }
        reindexTasks[url] = Task(priority: .utility) {
            _ = try? await self.programs(
                from: url, channels: [], range: range, trustsGuideIDs: false, catalogRevision: nil,
                pinnedCatalog: catalog, forcing: false, answersFromOlderIndex: false, revalidate: revalidate
            )
            self.reindexTasks[url] = nil
        }
    }

    public func cachedPrograms(
        from url: URL, channels: [LiveTVChannel], range: DateInterval,
        trustsGuideIDs: Bool = false, catalogRevision: String? = nil,
        catalog: @Sendable () async throws -> [LiveTVChannel]
    ) async throws -> [LiveTVProgram]? {
        try await cachedPrograms(from: url, channels: channels, range: range, trustsGuideIDs: trustsGuideIDs,
                                 catalogRevision: catalogRevision, pinnedCatalog: nil, catalog: catalog)
    }

    public func cachedPrograms(
        from url: URL, channels: [LiveTVChannel], range: DateInterval,
        trustsGuideIDs: Bool = false, catalogRevision: String?, pinnedCatalog: @escaping PinnedCatalog,
        allowingOlderProjection: Bool = false
    ) async throws -> [LiveTVProgram]? {
        try await cachedPrograms(from: url, channels: channels, range: range, trustsGuideIDs: trustsGuideIDs,
                                 catalogRevision: catalogRevision, pinnedCatalog: pinnedCatalog,
                                 allowingOlderProjection: allowingOlderProjection, catalog: pinnedCatalog)
    }

    public func cachedChannelIcons(
        from url: URL, trustsGuideIDs: Bool,
        lineup: @escaping @Sendable () throws -> [LiveTVChannel]
    ) async throws -> [String: URL] {
        try await cachedChannelIcons(from: url, trustsGuideIDs: trustsGuideIDs, catalogRevision: nil, lineup: lineup)
    }

    public func cachedChannelIcons(
        from url: URL, trustsGuideIDs: Bool, catalogRevision: String?,
        lineup: @escaping @Sendable () throws -> [LiveTVChannel]
    ) async throws -> [String: URL] {
        let requestEpoch = epoch
        try checkRequest(requestEpoch)
        guard !requiresValidation || validated[url] == requestEpoch else { return [:] }
        let sourceID = Self.sourceID(url)
        guard let state = try await cache.guideIndexState(sourceID: sourceID, sourceURL: url),
              state.isReusable(at: clock()),
              let guide = try await cache.savedGuideStations(sourceID: sourceID, sourceURL: url),
              !guide.guideIcons.isEmpty else { return [:] }
        try checkRequest(requestEpoch)
        if let catalogRevision {
            let key = CachedIconsKey(
                url: url, generation: state.generation, trustsGuideIDs: trustsGuideIDs, catalogRevision: catalogRevision
            )
            if let hit = cachedChannelIconsEntries.first(where: { $0.key == key }) {
                return hit.icons
            }
        }
        let provider = LiveTVGuideSource.provider(for: url)
        let knownEntries = cachedChannelIconsEntries
        let generation = state.generation
        let computed = try await Self.offActor { () -> (revision: String, icons: [String: URL], hit: Bool) in
            let channels = try lineup()
            let revision = catalogRevision ?? Self.iconLineupRevision(channels)
            let key = CachedIconsKey(
                url: url, generation: generation, trustsGuideIDs: trustsGuideIDs, catalogRevision: revision
            )
            if let hit = knownEntries.first(where: { $0.key == key }) {
                return (revision, hit.icons, true)
            }
            let icons = try LiveTVGuideMatcher(provider: provider).channelIcons(
                channels: channels, names: guide.guideChannels, icons: guide.guideIcons, trustsGuideIDs: trustsGuideIDs
            )
            return (revision, icons, false)
        }
        try checkRequest(requestEpoch)
        let current = try await cache.guideIndexState(sourceID: sourceID, sourceURL: url)
        try checkRequest(requestEpoch)
        guard current?.generation == state.generation, current?.isReusable(at: clock()) == true else { return [:] }
        if !computed.hit {
            let key = CachedIconsKey(
                url: url, generation: state.generation, trustsGuideIDs: trustsGuideIDs, catalogRevision: computed.revision
            )
            cachedChannelIconsEntries.removeAll { $0.key == key || $0.key.url == url }
            cachedChannelIconsEntries.append((key, computed.icons))
            if cachedChannelIconsEntries.count > Self.maximumCachedChannelIconEntries {
                cachedChannelIconsEntries.removeFirst(cachedChannelIconsEntries.count - Self.maximumCachedChannelIconEntries)
            }
        }
        return computed.icons
    }

    private static func iconLineupRevision(_ channels: [LiveTVChannel]) -> String {
        var hasher = LiveTVStableHash()
        hasher.add(String(channels.count))
        for channel in channels {
            hasher.add(channel.id)
            hasher.add(channel.name)
            hasher.add(channel.guideID ?? "")
            hasher.add(channel.guideName ?? "")
            hasher.add(channel.country ?? "")
            hasher.add(channel.symbol)
            hasher.add(channel.eventSlot == nil ? "0" : "1")
            for group in channel.categories { hasher.add(group) }
        }
        return "auto-" + String(hasher.value, radix: 16)
    }

    public func savedIconRevision(from url: URL) async throws -> String? {
        let requestEpoch = epoch
        try checkRequest(requestEpoch)
        guard !requiresValidation || validated[url] == requestEpoch else { return nil }
        let state = try await cache.guideIndexState(sourceID: Self.sourceID(url), sourceURL: url)
        try checkRequest(requestEpoch)
        return state.flatMap { $0.isReusable(at: clock()) ? $0.generation.uuidString : nil }
    }

    private static func offActor<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: Task.currentPriority) { try work() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    public func cachedDiscontinuedChannelIDs(
        from url: URL, trustsGuideIDs: Bool,
        lineup: @escaping @Sendable () throws -> [LiveTVChannel]
    ) async throws -> Set<String> {
        let requestEpoch = epoch
        try checkRequest(requestEpoch)
        guard !requiresValidation || validated[url] == requestEpoch else { return [] }
        let sourceID = Self.sourceID(url)
        guard let state = try await cache.guideIndexState(sourceID: sourceID, sourceURL: url),
              state.isReusable(at: clock()),
              let guide = try await cache.savedGuideStations(sourceID: sourceID, sourceURL: url),
              !guide.discontinuedGuideChannelIDs.isEmpty else { return [] }
        try checkRequest(requestEpoch)
        let provider = LiveTVGuideSource.provider(for: url)
        let ids = try await Self.offActor {
            let matches = LiveTVGuideMatcher(provider: provider).match(
                channels: try lineup(), guideChannels: guide.guideChannels, trustsGuideIDs: trustsGuideIDs
            )
            return Set(guide.discontinuedGuideChannelIDs.flatMap { matches[$0] ?? [] }.map(\.id))
        }
        try checkRequest(requestEpoch)
        let current = try await cache.guideIndexState(sourceID: sourceID, sourceURL: url)
        try checkRequest(requestEpoch)
        guard current?.generation == state.generation, current?.isReusable(at: clock()) == true else { return [] }
        return ids
    }

    public func cachedAiringChannelIDs(
        from url: URL, trustsGuideIDs: Bool, channels: [LiveTVChannel]
    ) async throws -> Set<String>? {
        let requestEpoch = epoch
        try checkRequest(requestEpoch)
        guard !requiresValidation || validated[url] == epoch else { return nil }
        let sourceID = Self.sourceID(url)
        guard let state = try await cache.guideIndexState(sourceID: sourceID, sourceURL: url),
              state.isReusable(at: clock()),
              let guide = try await cache.savedGuideStations(sourceID: sourceID, sourceURL: url) else { return nil }
        let airing: Set<String>
        if let recorded = guide.airingGuideChannelIDs {
            airing = recorded
        } else {
            airing = try await cache.programmeStationIDs(sourceID: sourceID)
                .subtracting(guide.discontinuedGuideChannelIDs)
        }
        try checkRequest(requestEpoch)
        let provider = LiveTVGuideSource.provider(for: url)
        let result = try await Self.offActor {
            LiveTVGuideMatcher(provider: provider).channelIDs(
                airingOnAnyFeed: channels, guideChannels: guide.guideChannels, airing: airing, trustsGuideIDs: trustsGuideIDs
            )
        }
        try checkRequest(requestEpoch)
        let current = try await cache.guideIndexState(sourceID: sourceID, sourceURL: url)
        try checkRequest(requestEpoch)
        return current?.generation == state.generation && current?.isReusable(at: clock()) == true ? result : nil
    }

    private func cachedPrograms(
        from url: URL, channels: [LiveTVChannel], range: DateInterval,
        trustsGuideIDs: Bool, catalogRevision: String?, pinnedCatalog: PinnedCatalog?,
        allowingOlderProjection: Bool = false,
        catalog: @Sendable () async throws -> [LiveTVChannel]
    ) async throws -> [LiveTVProgram]? {
        guard range.duration > 0, range.duration <= 172_800,
              range.start.timeIntervalSince1970.isFinite, range.end.timeIntervalSince1970.isFinite,
              channels.count <= 2_000 else { throw LiveTVCacheError.invalidRange }
        try Task.checkCancellation()
        guard !closed, !invalidating else { throw CancellationError() }
        guard !requiresValidation || validated[url] == epoch else { return nil }
        if !allowingOlderProjection {
            guard !requiresRevalidation || revalidated[url] == revalidationEpoch else { return nil }
        }
        guard !LiveTVGuideSnapshotWriter.stationDumpOwed() else { return nil }
        let requestEpoch = epoch
        let sourceID = Self.sourceID(url)
        let now = clock()
        let saved = try await cache.guideIndexState(sourceID: sourceID, sourceURL: url)
        var result: [LiveTVProgram]?
        if let state = saved, state.contains(range), state.isReusable(at: now) {
            try checkRequest(requestEpoch)
            if allowingOlderProjection {
                do {
                    result = try await cache.indexedAccountPrograms(
                        sourceID: sourceID, sourceURL: url, generation: state.generation,
                        channels: channels, range: range, trustsGuideIDs: trustsGuideIDs,
                        isEligible: { [clock] current in current.isReusable(at: clock()) }
                    )
                } catch LiveTVGuideIndexError.generationChanged { result = nil }
            } else {
                let projection: String
                if let pinnedCatalog {
                    (projection, _) = try await prepareProjection(revision: catalogRevision, catalog: pinnedCatalog)
                } else if let catalogRevision, cachedProjection?.revision == catalogRevision,
                          let value = cachedProjection?.value {
                    projection = value
                } else {
                    let lineup = try await catalog()
                    try checkRequest(requestEpoch)
                    (projection, _) = try await prepareProjection(revision: catalogRevision, catalog: { lineup })
                }
                if state.projection == projection {
                    do {
                        result = try await cache.indexedAccountPrograms(
                            sourceID: sourceID, sourceURL: url, generation: state.generation,
                            channels: channels, range: range, trustsGuideIDs: trustsGuideIDs,
                            isEligible: { [clock] current in
                                current.projection == projection && current.isReusable(at: clock())
                            }
                        )
                    } catch LiveTVGuideIndexError.generationChanged { result = nil }
                }
            }
        }
        try Task.checkCancellation()
        guard epoch == requestEpoch, !closed, !invalidating else { throw CancellationError() }
        return result
    }

    public func searchPrograms(
        from url: URL, channels: [LiveTVChannel], query: String, range: DateInterval, limit: Int = 100,
        trustsGuideIDs: Bool = false, catalogRevision: String?, pinnedCatalog: @escaping PinnedCatalog
    ) async throws -> [LiveTVProgram]? {
        guard range.duration > 0, range.duration <= 32 * 86_400,
              range.start.timeIntervalSince1970.isFinite, range.end.timeIntervalSince1970.isFinite,
              channels.count <= 100_000 else { throw LiveTVCacheError.invalidRange }
        try Task.checkCancellation()
        guard !closed, !invalidating else { throw CancellationError() }
        guard !requiresValidation || validated[url] == epoch else { return nil }
        guard !LiveTVGuideSnapshotWriter.stationDumpOwed() else { return nil }
        let requestEpoch = epoch
        let sourceID = Self.sourceID(url)
        guard let state = try await cache.guideIndexState(sourceID: sourceID, sourceURL: url),
              state.isReusable(at: clock()) else { return nil }
        try checkRequest(requestEpoch)
        let (projection, _) = try await prepareProjection(revision: catalogRevision, catalog: pinnedCatalog)
        guard state.projection == projection else { return nil }
        var result: [LiveTVProgram]?
        do {
            result = try await cache.searchAccountPrograms(
                sourceID: sourceID, sourceURL: url, generation: state.generation, channels: channels,
                query: query, range: range, limit: limit, trustsGuideIDs: trustsGuideIDs,
                isEligible: { [clock] current in current.projection == projection && current.isReusable(at: clock()) }
            )
        } catch LiveTVGuideIndexError.generationChanged { result = nil }
        try checkRequest(requestEpoch)
        return result
    }

    private func prepareProjection(
        revision: String?, catalog: PinnedCatalog
    ) async throws -> (String, [LiveTVChannel]?) {
        let requestEpoch = epoch
        try checkRequest(requestEpoch)
        if let revision, let cachedProjection, cachedProjection.revision == revision {
            return (cachedProjection.value, nil)
        }
        if let revision, projectionBuilds[revision]?.epoch == requestEpoch,
           projectionBuilds[revision]?.cancelling == false {
            let value = try await joinProjectionBuild(revision: revision, epoch: requestEpoch)
            try checkRequest(requestEpoch)
            return (value, nil)
        }
        let lineup = try catalog()
        guard lineup.count <= 100_000 else { throw LiveTVCacheError.invalidRange }
        try checkRequest(requestEpoch)
        let language = language
        #if DEBUG
        let probe = IPTVLineupProbe.record
        #endif
        guard let revision else {
            let projection = try await Self.offActor {
                #if DEBUG
                try IPTVLineupProbe.$record.withValue(probe) {
                    try Self.projection(lineup, language: language)
                }
                #else
                try Self.projection(lineup, language: language)
                #endif
            }
            try checkRequest(requestEpoch)
            return (projection, lineup)
        }
        let value = try await joinOrStartProjectionBuild(
            revision: revision, epoch: requestEpoch, lineup: lineup, language: language
        )
        try checkRequest(requestEpoch)
        return (value, lineup)
    }

    private func joinProjectionBuild(revision: String, epoch requestEpoch: UUID) async throws -> String {
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let cachedProjection, cachedProjection.revision == revision,
                   self.epoch == requestEpoch, !closed, !invalidating {
                    continuation.resume(returning: cachedProjection.value)
                    return
                }
                guard projectionBuilds[revision]?.epoch == requestEpoch,
                      projectionBuilds[revision]?.cancelling == false else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                projectionBuilds[revision]?.waiters[waiterID] = continuation
            }
        } onCancel: {
            Task { await self.cancelProjectionWaiter(revision: revision, waiterID: waiterID) }
        }
    }

    private func joinOrStartProjectionBuild(
        revision: String, epoch requestEpoch: UUID, lineup: [LiveTVChannel], language: String?
    ) async throws -> String {
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let cachedProjection, cachedProjection.revision == revision,
                   self.epoch == requestEpoch, !closed, !invalidating {
                    continuation.resume(returning: cachedProjection.value)
                    return
                }
                guard self.epoch == requestEpoch, !closed, !invalidating else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if projectionBuilds[revision] == nil || projectionBuilds[revision]?.epoch != requestEpoch
                    || projectionBuilds[revision]?.cancelling == true {
                    let buildID = UUID()
                    #if DEBUG
                    let probe = IPTVLineupProbe.record
                    #endif
                    let task = Task.detached(priority: Task.currentPriority) {
                        let result = Result {
                            #if DEBUG
                            try IPTVLineupProbe.$record.withValue(probe) {
                                try Self.projection(lineup, language: language)
                            }
                            #else
                            try Self.projection(lineup, language: language)
                            #endif
                        }
                        await self.finishProjectionBuild(
                            revision: revision, id: buildID, epoch: requestEpoch, result: result
                        )
                    }
                    projectionBuilds[revision] = ProjectionBuild(
                        id: buildID, epoch: requestEpoch, task: task
                    )
                }
                projectionBuilds[revision]?.waiters[waiterID] = continuation
            }
        } onCancel: {
            Task { await self.cancelProjectionWaiter(revision: revision, waiterID: waiterID) }
        }
    }

    private func cancelProjectionWaiter(revision: String, waiterID: UUID) {
        guard let continuation = projectionBuilds[revision]?.waiters.removeValue(forKey: waiterID) else { return }
        continuation.resume(throwing: CancellationError())
        if projectionBuilds[revision]?.waiters.isEmpty == true {
            projectionBuilds[revision]?.cancelling = true
            projectionBuilds[revision]?.task.cancel()
        }
    }

    private func finishProjectionBuild(
        revision: String, id: UUID, epoch requestEpoch: UUID, result: Result<String, any Error>
    ) {
        guard let current = projectionBuilds[revision], current.id == id else { return }
        projectionBuilds.removeValue(forKey: revision)
        let admitted = !closed && !invalidating && epoch == requestEpoch && !current.cancelling
        if admitted, case .success(let value) = result {
            cachedProjection = (revision, value)
        }
        for continuation in current.waiters.values {
            if admitted { continuation.resume(with: result) }
            else { continuation.resume(throwing: CancellationError()) }
        }
    }

    private func checkRequest(_ requestEpoch: UUID) throws {
        try Task.checkCancellation()
        guard epoch == requestEpoch, !closed, !invalidating else { throw CancellationError() }
    }

    public func updateSaved(
        from url: URL, catalog: @Sendable () async throws -> [LiveTVChannel],
        revalidate: @escaping Revalidate
    ) async throws -> Date? {
        try await refreshSaved(from: url, catalog: catalog, trigger: .scheduled, revalidate: revalidate).nextDue
    }

    public func refreshSaved(
        from url: URL, catalog: @Sendable () async throws -> [LiveTVChannel],
        trigger: SavedGuideRefreshTrigger, revalidate: @escaping Revalidate
    ) async throws -> SavedGuideRefreshReport {
        let interval = updateInterval()
        guard !closed, trigger == .manual || interval != nil else {
            return SavedGuideRefreshReport(nextDue: nil, transferredGuides: 0, committedInputs: takeUnreportedChanges(url))
        }
        let requestEpoch = epoch
        let sourceID = Self.sourceID(url)
        let state = try await cache.guideIndexState(sourceID: sourceID, sourceURL: url)
        try checkRequest(requestEpoch)
        guard let saved = state else {
            return SavedGuideRefreshReport(nextDue: nil, transferredGuides: 0, committedInputs: takeUnreportedChanges(url))
        }
        let now = clock()
        if trigger == .scheduled, let interval {
            let due = saved.updateDue(interval: interval)
            if now < due {
                return SavedGuideRefreshReport(nextDue: due, transferredGuides: 0, committedInputs: takeUnreportedChanges(url))
            }
        }
        let lineup = try await catalog()
        try checkRequest(requestEpoch)
        _ = try await programs(
            from: url, channels: [], range: DateInterval(start: now, duration: 6 * 3_600), trustsGuideIDs: false,
            catalogRevision: nil, pinnedCatalog: { lineup }, forcing: true, revalidate: revalidate
        )
        var next: Date?
        if let interval {
            next = try await cache.guideIndexState(sourceID: sourceID, sourceURL: url)?.updateDue(interval: interval)
        }
        try checkRequest(requestEpoch)
        return SavedGuideRefreshReport(nextDue: next, transferredGuides: 1, committedInputs: takeUnreportedChanges(url))
    }

    private func takeUnreportedChanges(_ url: URL) -> SavedGuideCommittedInputs {
        guard let change = unreportedChanges.removeValue(forKey: url) else { return SavedGuideCommittedInputs() }
        return SavedGuideCommittedInputs(guideChanges: [change])
    }

    public func snapshotRecords(from url: URL, range: DateInterval) async throws -> [LiveTVGuideSnapshot.GuideRecord]? {
        guard !closed else { return nil }
        return try await cache.guideSnapshotRecords(sourceID: Self.sourceID(url), sourceURL: url, range: range)
    }

    public func markNeedsRevalidation() {
        revalidationEpoch = UUID()
        requiresRevalidation = true
        revalidated.removeAll()
    }

    public func invalidate() async {
        epoch = UUID()
        cachedProjection = nil
        cachedChannelIconsEntries.removeAll()
        unreportedChanges.removeAll()
        requiresValidation = true
        validated.removeAll()
        requiresRevalidation = false
        revalidated.removeAll()
        invalidating = true
        let task = flight?.task
        let transient = Array(transientTasks.values)
        let reindexing = Array(reindexTasks.values)
        let projections = Array(projectionBuilds.values)
        for key in projectionBuilds.keys { projectionBuilds[key]?.cancelling = true }
        for build in projections { build.task.cancel() }
        flight?.cancelling = true
        task?.cancel()
        for task in transient { task.cancel() }
        for task in reindexing { task.cancel() }
        await task?.value
        for task in transient { _ = await task.result }
        for task in reindexing { await task.value }
        for build in projections { await build.task.value }
        invalidating = false
    }

    public func cancel() async {
        closed = true
        await invalidate()
    }

    private func resolution(
        url: URL, catalog: @escaping PinnedCatalog, projection: String,
        range: DateInterval, forcing: Bool, download: @escaping Revalidate
    ) async throws -> Resolution {
        while let existing = flight,
              existing.url != url || existing.projection != projection || existing.cancelling
                || (forcing && !existing.forced) {
            try await waitForAdmission()
            try Task.checkCancellation()
            guard !closed, !invalidating else { throw CancellationError() }
        }
        try Task.checkCancellation()
        guard !closed, !invalidating else { throw CancellationError() }
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if flight == nil {
                    let id = UUID()
                    let requestEpoch = epoch
                    let requestRevalidationEpoch = revalidationEpoch
                    let force = forcing || (requiresValidation && validated[url] != epoch)
                        || (requiresRevalidation && revalidated[url] != revalidationEpoch)
                    let cache = cache
                    let language = language
                    let progress = GuideProgressRelay()
                    let task = Task(priority: .utility) {
                        let result: Result<Resolution, any Error>
                        do {
                            result = .success(try await ServerLiveTVGuideProgress.$report.withValue(progress.send) {
                                try await Self.resolve(
                                    url: url, catalog: catalog, projection: projection, range: range,
                                    cache: cache, language: language, force: force, now: self.clock(),
                                    download: download
                                )
                            })
                        } catch { result = .failure(error) }
                        self.finish(id: id, epoch: requestEpoch, result: result)
                    }
                    flight = Flight(
                        id: id, url: url, projection: projection, epoch: requestEpoch,
                        revalidationEpoch: requestRevalidationEpoch, forced: force, task: task,
                        progress: progress
                    )
                }
                flight?.waiters[waiterID] = continuation
                if let report = ServerLiveTVGuideProgress.report {
                    flight?.progress.add(waiterID, report)
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiterID) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let continuation = flight?.waiters.removeValue(forKey: id) else { return }
        flight?.progress.remove(id)
        continuation.resume(throwing: CancellationError())
        if flight?.waiters.isEmpty == true {
            flight?.cancelling = true
            flight?.task.cancel()
        }
    }

    private func waitForAdmission() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                admissionWaiters[id] = continuation
            }
        } onCancel: { Task { await self.cancelAdmission(id) } }
    }

    private func cancelAdmission(_ id: UUID) {
        admissionWaiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    private func finish(id: UUID, epoch requestEpoch: UUID, result: Result<Resolution, any Error>) {
        guard let current = flight, current.id == id else { return }
        flight = nil
        let admissions = admissionWaiters.values
        admissionWaiters.removeAll()
        for continuation in admissions { continuation.resume() }
        let admitted = !closed && !invalidating && epoch == requestEpoch && !current.cancelling
        if admitted, case .success = result {
            validated[current.url] = epoch
            if current.revalidationEpoch == revalidationEpoch {
                revalidated[current.url] = current.revalidationEpoch
            }
        }
        if !closed, !invalidating, epoch == requestEpoch, case .success(.imported(_, let change)) = result {
            cachedChannelIconsEntries.removeAll { $0.key.url == current.url }
            let stations = Set(unreportedChanges[current.url]?.changedStationIDs ?? []).union(change.changedStationIDs)
            unreportedChanges[current.url] = SavedGuideSourceChange(
                sourceKey: change.sourceKey, contentRevision: change.contentRevision, changedStationIDs: stations.sorted()
            )
        }
        for continuation in current.waiters.values {
            if admitted { continuation.resume(with: result) }
            else { continuation.resume(throwing: CancellationError()) }
        }
    }

    private static func resolve(
        url: URL, catalog: @escaping PinnedCatalog, projection: String, range: DateInterval,
        cache: LiveTVIndexedCache, language: String?, force: Bool, now: Date,
        download: Revalidate
    ) async throws -> Resolution {
        let sourceID = sourceID(url)
        let saved = try await cache.guideIndexState(sourceID: sourceID, sourceURL: url)
        var eligible = saved.flatMap { $0.projection == projection && $0.contains(range) ? $0 : nil }
        let dumpOwed = LiveTVGuideSnapshotWriter.stationDumpOwed()
        if !force, !dumpOwed, let eligible, eligible.isReusable(at: now) {
            PlozzLog.networking.info("IPTV_INDEX outcome=reused")
            return .indexed(eligible)
        }
        let reason = saved == nil ? "none" : saved?.projection != projection ? "lineupChanged"
            : saved?.contains(range) != true ? "window" : force ? "forced" : "emptyFeed"
        PlozzLog.networking.info("IPTV_INDEX outcome=download reason=\(reason)")
        let previous = dumpOwed ? nil : eligible?.cacheMetadata.flatMap { $0.hasValidator ? $0 : nil }
        #if DEBUG
        IPTVLineupProbe.record?(.guideDownloads)
        #endif
        var downloaded = try await download(previous)
        if case .notModified(let metadata) = downloaded {
            guard let saved = eligible, let previous, metadata.responseURL == previous.responseURL else {
                throw LiveTVSourceImportError.invalidResponse
            }
            if metadata.permitsPersistence {
                try Task.checkCancellation()
                var validated = saved
                validated.expiresAt = metadata.expiresAt
                validated.cacheMetadata = metadata
                try await cache.revalidateGuideIndex(sourceID: sourceID, sourceURL: url, previous: saved, state: validated)
                PlozzLog.networking.info("IPTV_INDEX outcome=notModified")
                return .indexed(validated)
            }
            let revoke = Task.detached(priority: .utility) {
                try await cache.removeDownloadedGuide(sourceID: sourceID, sourceURL: url)
            }
            try await revoke.value
            try Task.checkCancellation()
            eligible = nil
            #if DEBUG
            IPTVLineupProbe.record?(.guideDownloads)
            #endif
            downloaded = try await download(nil)
        }
        guard case .document(let response) = downloaded else {
            throw LiveTVSourceImportError.invalidResponse
        }
        ServerLiveTVGuideProgress.report?(.init(stage: .readingGuide))
        if !response.permitsPersistence {
            let revoke = Task.detached(priority: .utility) {
                try await cache.removeDownloadedGuide(sourceID: sourceID, sourceURL: url)
            }
            try await revoke.value
            try Task.checkCancellation()
            return .transient(response.data)
        }
        try Task.checkCancellation()
        var hasher = SHA256()
        for offset in stride(from: 0, to: response.data.count, by: 65_536) {
            try Task.checkCancellation()
            hasher.update(data: response.data.subdata(in: offset..<min(response.data.count, offset + 65_536)))
        }
        let digest = LiveTVIdentityDigest.hex(hasher.finalize())
        if !dumpOwed, let eligible, eligible.digest == digest {
            var validated = eligible
            validated.expiresAt = response.expiresAt
            validated.cacheMetadata = response.cacheMetadata
            try await cache.revalidateGuideIndex(sourceID: sourceID, sourceURL: url, previous: eligible, state: validated)
            PlozzLog.networking.info("IPTV_INDEX outcome=unchanged")
            return .indexed(validated)
        }
        let lineup = try catalog()
        try Task.checkCancellation()
        let state = LiveTVGuideIndexState(
            generation: UUID(), projection: projection, lineupKey: try Self.lineupKey(lineup, language: language),
            digest: digest,
            lowerBound: range.start.addingTimeInterval(-86_400),
            upperBound: range.start.addingTimeInterval(7 * 86_400), expiresAt: response.expiresAt,
            cacheMetadata: response.cacheMetadata
        )
        let before = try await cache.savedGuideStations(sourceID: sourceID, sourceURL: url)
        try Task.checkCancellation()
        let imported = try await cache.importGuideWhileReading(
            data: response.data, sourceID: sourceID, channels: lineup,
            provider: LiveTVGuideSource.provider(for: url), now: range.start,
            sourceURL: url, preferredLanguage: language, indexState: state
        )
        #if DEBUG
        IPTVLineupProbe.record?(.guideImports)
        #endif
        PlozzLog.networking.info("IPTV_INDEX outcome=imported channels=\(lineup.count)")
        let previousStations = before.map(stationFingerprints) ?? [:]
        let currentStations = stationFingerprints(imported)
        let changed = Set(previousStations.keys).union(currentStations.keys)
            .filter { previousStations[$0] != currentStations[$0] }.sorted()
        return .imported(state, change: SavedGuideSourceChange(
            sourceKey: sourceID, contentRevision: digest, changedStationIDs: changed
        ))
    }

    private static func stationFingerprints(_ guide: LiveTVGuideImport) -> [String: String] {
        guide.guideChannels.reduce(into: [:]) { result, station in
            let icon = guide.guideIcons[station.key]?.absoluteString ?? ""
            result[station.key] = LiveTVIdentityDigest.hex(SHA256.hash(
                data: Data((station.value + [icon]).joined(separator: "\u{1F}").utf8)
            ))
        }
    }

    static func sourceID(_ url: URL) -> String {
        LiveTVIdentityDigest.hex(SHA256.hash(data: Data(url.absoluteString.utf8)))
    }

    static func lineupKey(_ catalog: [LiveTVChannel], language: String?) throws -> String {
        var hasher = SHA256()
        hasher.update(data: try JSONEncoder().encode(["account-xmltv-lineup-v1", language]))
        for channel in catalog.filter({ $0.guideID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false })
            .sorted(by: { $0.id < $1.id }) {
            try Task.checkCancellation()
            hasher.update(data: try JSONEncoder().encode(
                [channel.id, channel.name, channel.guideID, channel.guideName, channel.country]
            ))
        }
        return LiveTVIdentityDigest.hex(hasher.finalize())
    }

    private static func projection(_ catalog: [LiveTVChannel], language: String?) throws -> String {
        #if DEBUG
        IPTVLineupProbe.record?(.projectionBuilds)
        #endif
        var hasher = SHA256()
        hasher.update(data: try JSONEncoder().encode([
            "account-xmltv-stations-v3", String(LiveTVXMLTVParser.cacheVersion), LiveTVGuideStationIndex.rulesFingerprint, language
        ]))
        let guided = catalog.filter {
            $0.guideID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
        for channel in guided.sorted(by: { $0.id < $1.id }) {
            try Task.checkCancellation()
            hasher.update(data: try JSONEncoder().encode(
                [channel.id, channel.name, channel.guideID, channel.guideName, channel.country]
            ))
        }
        return LiveTVIdentityDigest.hex(hasher.finalize())
    }
}

private final class GuideProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: ServerLiveTVGuideProgress?
    private var handlers: [UUID: ServerLiveTVGuideProgress.Handler] = [:]

    func add(_ id: UUID, _ handler: @escaping ServerLiveTVGuideProgress.Handler) {
        lock.lock()
        defer { lock.unlock() }
        handlers[id] = handler
        if let latest { handler(latest) }
    }

    func remove(_ id: UUID) {
        lock.lock()
        handlers[id] = nil
        lock.unlock()
    }

    func send(_ progress: ServerLiveTVGuideProgress) {
        lock.lock()
        defer { lock.unlock() }
        latest = progress
        for callback in handlers.values { callback(progress) }
    }
}
