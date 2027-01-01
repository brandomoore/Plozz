#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import Foundation

public actor LiveTVSyncArtworkWriter {
    public struct Summary: Equatable, Sendable {
        public var built = 0
        public var restored = 0
        public var unavailable = 0
        public var submitted: Int { built + restored + unavailable }
        public init() {}
    }

    public struct Scope: Sendable {
        public let accountIDs: [String]
        public let resolver: LiveTVServerProviderResolver
        public let sources: @Sendable () -> [LiveTVServerSource]
        public let isCurrent: @MainActor @Sendable () -> Bool

        public init(
            accountIDs: [String], resolver: @escaping LiveTVServerProviderResolver,
            sources: @escaping @Sendable () -> [LiveTVServerSource], isCurrent: @escaping @MainActor @Sendable () -> Bool
        ) {
            self.accountIDs = accountIDs
            self.resolver = resolver
            self.sources = sources
            self.isCurrent = isCurrent
        }
    }

    private let cache: ThemedChannelLogoArtworkCache
    private let logoService: LiveTVChannelLogoService
    private let logoData: @Sendable (URL) async -> Data?
    private let stationMarks: LiveTVGuideStationMarkIndex
    private var bootstrapped: [String: Int] = [:]
    private var failed = Set<ThemedChannelLogoIdentity>()

    public init(
        cache: ThemedChannelLogoArtworkCache = .shared, logoService: LiveTVChannelLogoService = .shared,
        logoData: @escaping @Sendable (URL) async -> Data? = { await LiveTVLogoImageStore.shared.data(for: $0) },
        stationMarks: LiveTVGuideStationMarkIndex = .shared
    ) {
        self.stationMarks = stationMarks
        self.cache = cache
        self.logoService = logoService
        self.logoData = logoData
    }

    public func reset() { bootstrapped.removeAll() }

    @discardableResult
    public func publish(_ result: LiveTVGuideRefreshResult, scope: Scope, retriesFailedLogos: Bool = false) async -> Summary {
        var summary = Summary()
        let revision = stationMarks.currentRevision
        for accountID in scope.accountIDs.sorted() {
            guard !Task.isCancelled, await scope.isCurrent() else { return summary }
            let committed = result.committedInputs[accountID].flatMap { $0.isEmpty ? nil : $0 }
            guard let context = await scope.resolver(accountID), context.kind != .plozz else { continue }
            let bootstrapKey = accountID + "\u{1F}" + context.authorizationID
            let artworkRevision = logoService.store.artworkChoicesRevision
            let needsBootstrap = bootstrapped[bootstrapKey] != artworkRevision || !stationMarks.hasCommitted(accountID: accountID)
            let retriesFailed = retriesFailedLogos && !failed.isEmpty && !needsBootstrap && committed == nil
            guard committed != nil || needsBootstrap || retriesFailed else { continue }
            guard let snapshot = try? await context.provider.cachedLiveTVCatalog() else { continue }
            let sources = scope.sources()
            let plans = LiveTVSyncArtworkPlanner.channelPlans(
                channels: snapshot.channels, sources: sources, accountID: accountID, kind: context.kind, logoService: logoService)
            var lineup: [LiveTVSyncArtworkCandidate] = []
            if needsBootstrap || committed != nil {
                lineup = LiveTVSyncArtworkPlanner.candidates(
                    channels: snapshot.channels, onlyChannelIDs: nil, sources: sources, accountID: accountID,
                    kind: context.kind, logoService: logoService, limit: Int.max)
                cache.require(lineup.map { .init(identity: Self.identity($0), variants: $0.variants) })
            }
            if needsBootstrap {
                let all = lineup
                guard await commitStationMarks(plans, accountID: accountID, sources: sources, revision: revision,
                                               artworkRevision: artworkRevision, scope: scope) else { return summary }
                guard let unprepared = await restore(all, scope: scope, into: &summary) else { return summary }
                guard await download(unprepared, skipFailed: true, scope: scope, into: &summary) else { return summary }
                if artworkRevision == logoService.store.artworkChoicesRevision && stationMarks.currentRevision == revision {
                    bootstrapped[bootstrapKey] = artworkRevision
                }
            }
            if let committed {
                let affected = LiveTVSyncArtworkPlanner.affectedChannelIDs(in: snapshot.channels, committed: committed)
                let changed = LiveTVSyncArtworkPlanner.candidates(
                    channels: snapshot.channels, onlyChannelIDs: affected, sources: sources, accountID: accountID,
                    kind: context.kind, logoService: logoService, limit: Int.max)
                guard await submit(changed, downloads: true, skipFailed: needsBootstrap, scope: scope, into: &summary) else { return summary }
                guard await commitStationMarks(plans, accountID: accountID, sources: sources, revision: revision,
                                               artworkRevision: artworkRevision, scope: scope) else {
                    return summary
                }
            } else if retriesFailed {
                let retry = LiveTVSyncArtworkPlanner.candidates(
                    channels: snapshot.channels, onlyChannelIDs: nil, sources: sources, accountID: accountID,
                    kind: context.kind, logoService: logoService, limit: Int.max
                ).filter { failed.contains(Self.identity($0)) }
                guard await submit(retry, downloads: true, scope: scope, into: &summary) else { return summary }
            }
        }
        return summary
    }

    public func publishLoadedChannels(
        _ channels: [LiveTVChannel], ownerKey: String, isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async {
        let revision = stationMarks.currentRevision
        guard !Task.isCancelled, await isCurrent() else { return }
        let eligible = channels.filter { channel in
            guard channel.source != .plozz, !channel.isSectionMarker else { return false }
            guard let sourceID = channel.configuredSourceID ?? channel.playlistSourceID else { return false }
            return !stationMarks.covers(sourceID: sourceID) || stationMarks.hasCommitted(accountID: ownerKey)
        }
        guard !eligible.isEmpty else { return }
        let enabled = logoService.isTMDbEnabled
        var drafts: [(channel: LiveTVChannel, url: URL?, candidate: LiveTVSyncArtworkCandidate?, region: String?, glyph: String?)] = []
        var regionalCounts: [URL: Int] = [:]
        var sourceIDs = Set<String>()
        var seen = Set<LiveTVSyncArtworkCandidate>()
        var lineup: [LiveTVSyncArtworkCandidate] = []
        for (index, channel) in eligible.enumerated() {
            if index.isMultiple(of: 500), Task.isCancelled { return }
            guard let sourceID = channel.configuredSourceID ?? channel.playlistSourceID else { continue }
            sourceIDs.insert(sourceID)
            let url = logoService.displayedLogoURL(for: channel, tmdbEnabled: enabled)
            let candidate = url.map {
                LiveTVSyncArtworkCandidate(
                    url: $0, providerRequestsDarkBackground: channel.logoNeedsDarkBackground,
                    variants: LiveTVNetworkLogoRegistry.shared.variants(for: $0))
            }
            if let candidate, seen.insert(candidate).inserted { lineup.append(candidate) }
            let region = LiveTVChannelRegion.region(for: channel)
            if let url, region != nil { regionalCounts[url, default: 0] += 1 }
            let glyph = Self.sportsGlyph(for: channel, hasLogo: url != nil, logoService: logoService)
            drafts.append((channel, url, candidate, region, glyph))
        }
        guard !Task.isCancelled, await isCurrent() else { return }
        var presentations: [String: LiveTVGuideStationMarkPresentation] = [:]
        for draft in drafts {
            let label = draft.url.flatMap { (regionalCounts[$0] ?? 0) >= 2 ? draft.region : nil }
            presentations[draft.channel.id] = LiveTVGuideStationMarkPresentation(
                identity: draft.candidate.map {
                    ThemedChannelLogoIdentity(url: $0.url, providerRequestsDarkBackground: $0.providerRequestsDarkBackground)
                },
                regionLabel: label, sportsGlyphSymbol: draft.glyph)
        }
        cache.require(lineup.map { .init(identity: Self.identity($0), variants: $0.variants) })
        stationMarks.commit(accountID: ownerKey, sourceIDs: sourceIDs, presentations: presentations, revision: revision)
        let scope = Scope(accountIDs: [], resolver: { _ in nil }, sources: { [] }, isCurrent: isCurrent)
        var summary = Summary()
        guard let unprepared = await restore(lineup, scope: scope, into: &summary) else { return }
        _ = await download(unprepared, skipFailed: true, scope: scope, into: &summary)
    }

    private static func sportsGlyph(
        for channel: LiveTVChannel, hasLogo: Bool, logoService: LiveTVChannelLogoService
    ) -> String? {
        let groups = channel.groups ?? []
        guard !logoService.store.hasOverride(LiveTVChannelLogoKey(channel: channel)),
              LiveTVChannelKind.isEvent(name: channel.name, groups: groups) else { return nil }
        switch LiveTVSportsComposition.compose(name: channel.name, groups: groups) {
        case .glyph(let glyph): return glyph.symbolName
        case .leagueBadge(let league) where !hasLogo: return league.glyphSymbolName
        default: return nil
        }
    }

    private func commitStationMarks(
        _ plans: [LiveTVSyncArtworkChannelPlan], accountID: String, sources: [LiveTVServerSource], revision: Int,
        artworkRevision: Int, scope: Scope
    ) async -> Bool {
        guard !Task.isCancelled, await scope.isCurrent(), !Task.isCancelled,
              artworkRevision == logoService.store.artworkChoicesRevision else { return false }
        var presentations: [String: LiveTVGuideStationMarkPresentation] = [:]
        for plan in plans {
            presentations[plan.channelID] = LiveTVGuideStationMarkPresentation(
                identity: plan.candidate.map {
                    ThemedChannelLogoIdentity(url: $0.url, providerRequestsDarkBackground: $0.providerRequestsDarkBackground)
                },
                regionLabel: plan.regionLabel, sportsGlyphSymbol: plan.sportsGlyphSymbol)
        }
        let sourceIDs = Set(sources.filter { $0.accountID == accountID && $0.isEnabled }.map(\.id))
        stationMarks.commit(accountID: accountID, sourceIDs: sourceIDs, presentations: presentations, revision: revision)
        return true
    }

    static let batchSize = 24
    static let concurrentDownloads = 6

    private func submit(
        _ candidates: [LiveTVSyncArtworkCandidate], downloads: Bool, skipFailed: Bool = false, scope: Scope,
        into summary: inout Summary
    ) async -> Bool {
        guard let unprepared = await restore(candidates, scope: scope, into: &summary) else { return false }
        return downloads ? await download(unprepared, skipFailed: skipFailed, scope: scope, into: &summary) : true
    }

    static let restoreChunkSize = 128

    private func restore(
        _ candidates: [LiveTVSyncArtworkCandidate], scope: Scope, into summary: inout Summary
    ) async -> [LiveTVSyncArtworkCandidate]? {
        let cache = cache
        var uncached: [(identity: ThemedChannelLogoIdentity, candidate: LiveTVSyncArtworkCandidate)] = []
        uncached.reserveCapacity(candidates.count)
        for candidate in candidates {
            let identity = Self.identity(candidate)
            if !cache.contains(identity) { uncached.append((identity, candidate)) }
        }
        var unprepared: [LiveTVSyncArtworkCandidate] = []
        var restoredAny = false
        var start = 0
        while start < uncached.count {
            guard !Task.isCancelled, await scope.isCurrent() else { return nil }
            let end = min(start + Self.restoreChunkSize, uncached.count)
            let chunk = Array(uncached[start..<end])
            start = end
            let chunkResult = await Task.detached(priority: .utility) { () -> (restoredCount: Int, missing: [LiveTVSyncArtworkCandidate]) in
                var restoredCount = 0
                var missing: [LiveTVSyncArtworkCandidate] = []
                for item in chunk {
                    if Task.isCancelled { break }
                    if cache.restoreFromStore(identity: item.identity, variants: item.candidate.variants) {
                        restoredCount += 1
                    } else {
                        missing.append(item.candidate)
                    }
                }
                return (restoredCount, missing)
            }.value
            guard !Task.isCancelled else { return nil }
            if chunkResult.restoredCount > 0 {
                summary.restored += chunkResult.restoredCount
                restoredAny = true
            }
            unprepared.append(contentsOf: chunkResult.missing)
        }
        if restoredAny { stationMarks.artworkDidChange() }
        return unprepared
    }

    private func download(
        _ candidates: [LiveTVSyncArtworkCandidate], skipFailed: Bool, scope: Scope, into summary: inout Summary
    ) async -> Bool {
        let pending = skipFailed ? candidates.filter { !failed.contains(Self.identity($0)) } : candidates
        var start = 0
        while start < pending.count {
            guard !Task.isCancelled, await scope.isCurrent() else { return false }
            let batch = Array(pending[start..<min(start + Self.batchSize, pending.count)])
            start += batch.count
            let outcomes = await prepare(batch)
            guard !Task.isCancelled, await scope.isCurrent() else { return false }
            for (candidate, outcome) in outcomes {
                switch outcome {
                case .built: summary.built += 1; failed.remove(Self.identity(candidate))
                case .restoredFromStore: summary.restored += 1
                case .unavailable: summary.unavailable += 1; failed.insert(Self.identity(candidate))
                }
            }
            stationMarks.artworkDidChange()
        }
        return true
    }

    private static func identity(_ candidate: LiveTVSyncArtworkCandidate) -> ThemedChannelLogoIdentity {
        ThemedChannelLogoIdentity(url: candidate.url, providerRequestsDarkBackground: candidate.providerRequestsDarkBackground)
    }

    private func prepare(
        _ batch: [LiveTVSyncArtworkCandidate]
    ) async -> [(LiveTVSyncArtworkCandidate, ThemedChannelLogoArtworkCache.WriteOutcome)] {
        let cache = cache, logoData = logoData
        return await withTaskGroup(of: (LiveTVSyncArtworkCandidate, ThemedChannelLogoArtworkCache.WriteOutcome).self) { group in
            var results: [(LiveTVSyncArtworkCandidate, ThemedChannelLogoArtworkCache.WriteOutcome)] = []
            var next = 0
            func addNext() {
                guard next < batch.count else { return }
                let candidate = batch[next]
                next += 1
                group.addTask {
                    let identity = Self.identity(candidate)
                    let urls = candidate.variants.map { Array($0.prefix(5)) } ?? [candidate.url]
                    var data: [URL: Data] = [:]
                    for url in urls {
                        if Task.isCancelled { return (candidate, .unavailable) }
                        if let bytes = await logoData(url) { data[url] = bytes }
                    }
                    let fetched = data
                    return await Task.detached(priority: .utility) { () -> (LiveTVSyncArtworkCandidate, ThemedChannelLogoArtworkCache.WriteOutcome) in
                        if let variants = candidate.variants {
                            return (candidate, cache.storeNetworkLogo(identity: identity, variants: variants, knownUnprepared: true, variantData: { fetched[$0] }))
                        }
                        return (candidate, cache.store(identity: identity, knownUnprepared: true, logoData: { fetched[candidate.url] }))
                    }.value
                }
            }
            for _ in 0..<Self.concurrentDownloads { addNext() }
            while let result = await group.next() {
                results.append(result)
                addNext()
            }
            return results
        }
    }
}
#endif
