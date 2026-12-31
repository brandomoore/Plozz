import Foundation
import CoreModels
import TraktService

extension WatchStateReconciler {
    func enqueuePlaybackSample(
        _ sample: TrackerPlaybackSample, serverScope: WatchMutationServerScope,
        publicMetaDB: String?, mdbList: String?
    ) -> Bool {
        var accepted = false
        if let publicMetaDB {
            accepted = enqueueTrackerPlayback(.init(sample: sample, trackerID: "publicmetadb",
                                                    connectionID: publicMetaDB, serverScope: serverScope))
        }
        if let mdbList, sample.isPersonalVideo != true, sample.isFinal || sample.isComplete {
            let queued = enqueueTrackerPlayback(.init(sample: sample, trackerID: "mdblist",
                                                       connectionID: mdbList, serverScope: serverScope),
                                                completionIsTerminal: true)
            accepted = accepted || queued
        }
        return accepted
    }
}

public struct AppShellWatchMutationApplier: WatchMutationAuthorizationEnforcing {
    private let isActive: @Sendable () async -> Bool
    private let validateServerScope: @Sendable (WatchMutationServerScope) async throws -> Void
    /// Validate the task-local server scope and resolve its provider in the same main-actor
    /// turn so credentials cannot change between checks.
    private let resolveProvider: @Sendable (String) async -> (any MediaProvider)?
    private let applyTrakt: @Sendable (TraktScrobbleIntent) async throws -> Void
    private let applySimkl: @Sendable (TraktScrobbleIntent) async throws -> Void
    private let currentWetrakrAccountIdentity: @Sendable () -> String?
    private let capturedTrackerAdmissions: @Sendable () -> [String: String]?
    public var trackerPlaybackAdmissions: [String: String]? { capturedTrackerAdmissions() }
    private let applyWetrakr: @Sendable (TraktScrobbleIntent, Date, String, String) async throws -> Void
    private let applyAniList: @Sendable (TraktScrobbleIntent) async throws -> Void
    private let applyMAL: @Sendable (TraktScrobbleIntent) async throws -> Void
    private let applyTrackerPlayback: @Sendable (TrackerPlaybackDelivery) async throws -> Void
    private let applyTrackerEdit: @Sendable (TrackerHistoryEdit) async throws -> Void
    /// Include only active accounts because inactive servers never finish indexing and must not
    /// receive this profile’s episode probes.
    private let allAccountIDs: @Sendable () async -> [String]
    private let indexedSeriesSources: @Sendable (MediaItem) -> [IndexedSource]
    private let indexedSources: @Sendable ([MediaIdentity], MediaItemKind?, String?, Int?, Set<String>) -> [IndexedSource]
    private let indexedAccountIDs: @Sendable () -> Set<String>
    private let maxIdentityExpansionAttempts: Int
    private let searchDeadline: TimeInterval
    private let now: @Sendable () -> Date
    private static let delayedProgressAge: TimeInterval = 60

    public init(
        isActive: @escaping @Sendable () async -> Bool = { true },
        validateServerScope: @escaping @Sendable (WatchMutationServerScope) async throws -> Void = { _ in
            throw WatchMutationServerScopeError.unavailable
        },
        resolveProvider: @escaping @Sendable (String) async -> (any MediaProvider)?,
        applyTrakt: @escaping @Sendable (TraktScrobbleIntent) async throws -> Void,
        applySimkl: @escaping @Sendable (TraktScrobbleIntent) async throws -> Void,
        applyAniList: @escaping @Sendable (TraktScrobbleIntent) async throws -> Void,
        applyMAL: @escaping @Sendable (TraktScrobbleIntent) async throws -> Void,
        trackerPlaybackAdmissions: @escaping @Sendable () -> [String: String]? = { nil },
        wetrakrAccountIdentity: @escaping @Sendable () -> String? = { nil },
        applyWetrakr: @escaping @Sendable (TraktScrobbleIntent, Date, String, String) async throws -> Void = { _, _, _, _ in
            throw AppError.invalidResponse
        },
        applyTrackerPlayback: @escaping @Sendable (TrackerPlaybackDelivery) async throws -> Void = { _ in
            throw TrackerPlaybackDeliveryError.unsupportedIdentity
        },
        applyTrackerEdit: @escaping @Sendable (TrackerHistoryEdit) async throws -> Void = { _ in
            throw TrackerPlaybackDeliveryError.unsupportedIdentity
        },
        allAccountIDs: @escaping @Sendable () async -> [String] = { [] },
        indexedSeriesSources: @escaping @Sendable (MediaItem) -> [IndexedSource] = { _ in [] },
        indexedSources: @escaping @Sendable ([MediaIdentity], MediaItemKind?, String?, Int?, Set<String>) -> [IndexedSource] = { _, _, _, _, _ in [] },
        indexedAccountIDs: @escaping @Sendable () -> Set<String> = { [] },
        maxIdentityExpansionAttempts: Int = 12,
        searchDeadline: TimeInterval = 4,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.isActive = isActive
        self.validateServerScope = validateServerScope
        self.resolveProvider = resolveProvider
        self.applyTrakt = applyTrakt
        self.applySimkl = applySimkl
        self.currentWetrakrAccountIdentity = wetrakrAccountIdentity
        self.capturedTrackerAdmissions = trackerPlaybackAdmissions
        self.applyWetrakr = applyWetrakr
        self.applyAniList = applyAniList
        self.applyMAL = applyMAL
        self.applyTrackerPlayback = applyTrackerPlayback
        self.applyTrackerEdit = applyTrackerEdit
        self.allAccountIDs = allAccountIDs
        self.indexedSeriesSources = indexedSeriesSources
        self.indexedSources = indexedSources
        self.indexedAccountIDs = indexedAccountIDs
        self.maxIdentityExpansionAttempts = maxIdentityExpansionAttempts
        self.searchDeadline = searchDeadline
        self.now = now
    }

    public func requireServerScope(_ scope: WatchMutationServerScope) async throws {
        try await validateServerScope(scope)
    }

    public func applyTrackerHistoryEdit(_ edit: TrackerHistoryEdit) async throws {
        guard await isActive(), let scope = WatchMutationDeliveryAuthorization.current?.serverScope else {
            throw WatchMutationServerScopeError.unavailable
        }
        try await validateServerScope(scope)
        try await WatchMutationDeliveryAuthorization.check()
        try await applyTrackerEdit(edit)
    }

    public func reportTrackerPlayback(_ delivery: TrackerPlaybackDelivery) async throws {
        guard await isActive() else { throw WatchMutationServerScopeError.unavailable }
        try await validateServerScope(delivery.serverScope)
        try await WatchMutationDeliveryAuthorization.check()
        try await applyTrackerPlayback(delivery)
    }

    public func serverPlaybackSupersedes(_ mutation: WatchMutation, on target: WatchMutationTarget) async throws -> Bool {
        let isReset = mutation.clearResume && mutation.resumePosition == nil
            && (mutation.isExplicitReset || mutation.played != true || mutation.attempts > 0)
        let isDelayedProgress = mutation.resumePosition != nil && mutation.played == nil
            && now().timeIntervalSince(mutation.capturedAt) >= Self.delayedProgressAge
        guard isReset || isDelayedProgress,
              mutation.kind == .movie || mutation.kind == .episode || mutation.kind == .video else { return false }
        guard await isActive() else { throw AppError.serverUnreachable }
        try await WatchMutationDeliveryAuthorization.check()
        guard let provider = await scopedProvider(for: target.accountID) else { throw AppError.serverUnreachable }
        guard await isActive() else { throw AppError.serverUnreachable }
        try await WatchMutationDeliveryAuthorization.check()
        // A provider may support timestamped writes for only some items, so only a fully
        // local watch store can skip the server freshness check.
        guard provider is any ResumeStateWriting else { return false }
        if let local = provider as? any PlayedStateWriting, local.usesLocalWatchStateOnly { return false }
        let current = try await provider.item(id: target.itemID)
        guard await isActive() else { throw AppError.serverUnreachable }
        try await WatchMutationDeliveryAuthorization.check()
        guard current.id == target.itemID,
              current.sourceAccountID == nil || current.sourceAccountID == target.accountID else {
            throw AppError.invalidResponse
        }
        let observed = mutation.observedLastPlayedAt[target.id] ?? .distantPast
        let allowance = isDelayedProgress ? Self.delayedProgressAge : 0
        return (current.lastPlayedAt ?? .distantPast) > max(mutation.capturedAt.addingTimeInterval(allowance), observed)
    }

    private func scopedProvider(for accountID: String) async -> (any MediaProvider)? {
        if let scope = WatchMutationDeliveryAuthorization.current?.serverScope,
           !scope.accounts.contains(where: { $0.accountID == accountID }) {
            return nil
        }
        return await resolveProvider(accountID)
    }

    public func setPlayed(_ played: Bool, on target: WatchMutationTarget) async throws {
        try await setPlayed(played, on: target, capturedAt: Date())
    }

    public func setPlayed(_ played: Bool, on target: WatchMutationTarget, capturedAt: Date) async throws {
        try await setPlayed(played, on: target, kind: nil, capturedAt: capturedAt)
    }

    public func setPlayed(_ played: Bool, on target: WatchMutationTarget, kind: MediaItemKind?, capturedAt: Date) async throws {
        guard await isActive() else { throw AppError.serverUnreachable }
        try await WatchMutationDeliveryAuthorization.check()
        guard let provider = await scopedProvider(for: target.accountID) else {
            FanoutDiagnostics.emit("write.setPlayed acct=\(target.accountID) item=\(target.itemID) -> provider=nil (unreachable/unresolved, will retry)")
            throw AppError.serverUnreachable
        }
        guard await isActive() else { throw AppError.serverUnreachable }
        try await WatchMutationDeliveryAuthorization.check()
        guard let watch = provider as? WatchStateProviding else {
            FanoutDiagnostics.emit("write.setPlayed acct=\(target.accountID) item=\(target.itemID) -> provider=\(provider.kind.rawValue) NOT WatchStateProviding (no write, treated success)")
            return
        }
        try await WatchMutationDeliveryAuthorization.checkSourcePrecondition(provider: provider, target: target)
        try await watch.setPlayed(played, itemID: target.itemID, kind: kind, capturedAt: capturedAt)
    }

    public func setResumePosition(_ seconds: TimeInterval, on target: WatchMutationTarget, capturedAt: Date) async throws {
        try await writeResumePosition(seconds, on: target, capturedAt: capturedAt, dismiss: false)
    }

    public func removeFromContinueWatching(on target: WatchMutationTarget, capturedAt: Date) async throws {
        try await writeResumePosition(0, on: target, capturedAt: capturedAt, dismiss: true)
    }

    private func writeResumePosition(
        _ seconds: TimeInterval,
        on target: WatchMutationTarget,
        capturedAt: Date,
        dismiss: Bool
    ) async throws {
        guard await isActive() else { throw AppError.serverUnreachable }
        try await WatchMutationDeliveryAuthorization.check()
        guard let provider = await scopedProvider(for: target.accountID) else {
            FanoutDiagnostics.emit("write.setResume acct=\(target.accountID) item=\(target.itemID) -> provider=nil (unreachable/unresolved, will retry)")
            throw AppError.serverUnreachable
        }
        guard await isActive() else { throw AppError.serverUnreachable }
        try await WatchMutationDeliveryAuthorization.check()
        try await WatchMutationDeliveryAuthorization.checkSourcePrecondition(provider: provider, target: target)
        // Retry failed dismissals rather than writing zero, which destroys saved progress
        // and cannot dismiss an unstarted episode.
        if dismiss, let dismisser = provider as? ContinueWatchingRemovable {
            try await dismisser.removeFromContinueWatching(itemID: target.itemID)
            return
        }
        guard let resumeWriter = provider as? ResumeStateWriting else {
            if dismiss { throw AppError.invalidResponse }
            FanoutDiagnostics.emit("write.setResume acct=\(target.accountID) item=\(target.itemID) -> provider=\(provider.kind.rawValue) NOT ResumeStateWriting (no write, treated success)")
            return
        }
        try await resumeWriter.setResumePosition(seconds, itemID: target.itemID, capturedAt: capturedAt)
    }

    public func scrobbleTrakt(_ intent: TraktScrobbleIntent) async throws {
        guard await isActive() else { throw AppError.serverUnreachable }
        try await WatchMutationDeliveryAuthorization.check()
        try await intent.withCapturedAdmissions { try await applyTrakt(intent) }
    }

    public func scrobbleTrakt(_ intent: TraktScrobbleIntent, source: WatchMutationTarget?) async throws {
        do {
            try await scrobbleTrakt(intent)
        } catch TraktScrobbleError.unidentifiableItem {
            guard let source else { throw TraktScrobbleError.unidentifiableItem }
            guard await isActive() else { throw AppError.serverUnreachable }
            try await WatchMutationDeliveryAuthorization.check()
            guard let provider = await scopedProvider(for: source.accountID) else {
                throw AppError.serverUnreachable
            }
            guard await isActive() else { throw AppError.serverUnreachable }
            try await WatchMutationDeliveryAuthorization.check()
            let item = try await provider.item(id: source.itemID)
            guard await isActive() else { throw AppError.serverUnreachable }
            try await WatchMutationDeliveryAuthorization.check()
            guard item.id == source.itemID, item.kind == intent.kind,
                  item.sourceAccountID == nil || item.sourceAccountID == source.accountID,
                  intent.seasonNumber == nil || intent.seasonNumber == item.seasonNumber,
                  intent.episodeNumber == nil || intent.episodeNumber == item.episodeNumber else {
                throw TraktScrobbleError.unidentifiableItem
            }
            var recovered = intent
            recovered.seasonNumber = item.seasonNumber
            recovered.episodeNumber = item.episodeNumber
            let refreshedKeys = Set(item.providerIDs.keys.map { $0.lowercased() })
            recovered.providerIDs = intent.providerIDs.filter { !refreshedKeys.contains($0.key.lowercased()) }
                .merging(item.providerIDs) { _, refreshed in refreshed }
            if !TraktScrobbler.canIdentify(recovered.makeScrobbleItem()),
               item.kind == .episode, let seriesID = item.seriesID {
                let series = try await provider.item(id: seriesID)
                guard await isActive() else { throw AppError.serverUnreachable }
                try await WatchMutationDeliveryAuthorization.check()
                guard series.id == seriesID, series.kind == .series,
                      series.sourceAccountID == nil || series.sourceAccountID == source.accountID else {
                    throw TraktScrobbleError.unidentifiableItem
                }
                recovered.providerIDs.mergeSeriesProviderIDs(from: series.providerIDs)
            }
            try await scrobbleTrakt(recovered)
        }
    }

    public func scrobbleSimkl(_ intent: TraktScrobbleIntent) async throws {
        guard await isActive() else { throw AppError.serverUnreachable }
        try await WatchMutationDeliveryAuthorization.check()
        try await intent.withCapturedAdmissions { try await applySimkl(intent) }
    }

    public var wetrakrAccountIdentity: String? { currentWetrakrAccountIdentity() }

    public func scrobbleWetrakr(
        _ intent: TraktScrobbleIntent, capturedAt: Date,
        idempotencyKey: String, expectedAccountIdentity: String
    ) async throws {
        guard await isActive() else { throw AppError.serverUnreachable }
        try await WatchMutationDeliveryAuthorization.check()
        try await intent.withCapturedAdmissions { try await applyWetrakr(intent, capturedAt, idempotencyKey, expectedAccountIdentity) }
    }

    public func scrobbleAniList(_ intent: TraktScrobbleIntent) async throws {
        guard await isActive() else { throw AppError.serverUnreachable }
        try await WatchMutationDeliveryAuthorization.check()
        try await intent.withCapturedAdmissions { try await applyAniList(intent) }
    }

    public func scrobbleMAL(_ intent: TraktScrobbleIntent) async throws {
        guard await isActive() else { throw AppError.serverUnreachable }
        try await WatchMutationDeliveryAuthorization.check()
        try await intent.withCapturedAdmissions { try await applyMAL(intent) }
    }

    public func expandTargets(for mutation: WatchMutation) async -> WatchTargetExpansion {
        guard await isActive(), await WatchMutationDeliveryAuthorization.allowsExpansion() else {
            return WatchTargetExpansion(
                targets: [],
                inconclusiveAccountIDs: ["inactive-profile"]
            )
        }
        let expansion: WatchTargetExpansion
        if mutation.episodeOrigin != nil {
            expansion = await expandEpisodeTargets(for: mutation)
        } else {
            expansion = await expandIdentityTargets(for: mutation)
        }
        guard await isActive(), await WatchMutationDeliveryAuthorization.allowsExpansion() else {
            return WatchTargetExpansion(
                targets: [],
                inconclusiveAccountIDs: ["inactive-profile"]
            )
        }
        return expansion
    }

    private func expandIdentityTargets(for mutation: WatchMutation) async -> WatchTargetExpansion {
        guard !mutation.identities.isEmpty else { return .none }
        // A movie and a series can share the same numeric TMDb or TVDB ID, so an unscoped
        // match can mark the wrong title watched.
        let scopedSources = indexedSources(
            mutation.identities, mutation.kind, mutation.anchorTitle, mutation.anchorYear, mutation.rejectedSourceIDs
        )
        let targets = scopedSources.filter { !mutation.rejectedSourceIDs.contains($0.id) }.map(\.target)
        let everyAccount = Set(await allAccountIDs())
        guard await WatchMutationDeliveryAuthorization.allowsExpansion() else {
            return WatchTargetExpansion(inconclusiveAccountIDs: ["authorization"])
        }
        let indexed = indexedAccountIDs()
        let notYetIndexed = everyAccount.subtracting(indexed)
        let exhausted = mutation.attempts >= maxIdentityExpansionAttempts
        let inconclusive = exhausted ? [] : Array(notYetIndexed)
        return WatchTargetExpansion(targets: targets, inconclusiveAccountIDs: inconclusive)
    }

    private func expandEpisodeTargets(for mutation: WatchMutation) async -> WatchTargetExpansion {
        guard let season = mutation.seasonNumber,
              let episode = mutation.episodeNumber,
              let origin = mutation.episodeOrigin
        else { return .none }

        let everyAccount = await allAccountIDs()
        guard await WatchMutationDeliveryAuthorization.allowsExpansion() else {
            return WatchTargetExpansion(inconclusiveAccountIDs: ["authorization"])
        }
        let otherAccountIDs = everyAccount.filter { $0 != origin.accountID }
        guard !otherAccountIDs.isEmpty else { return .none }

        guard let originProvider = await scopedProvider(for: origin.accountID) else {
            return WatchTargetExpansion(inconclusiveAccountIDs: [origin.accountID])
        }
        let originSeries: MediaItem
        do {
            try await WatchMutationDeliveryAuthorization.check()
            let episodeItem = try await originProvider.item(id: origin.itemID)
            try await WatchMutationDeliveryAuthorization.check()
            guard let seriesID = episodeItem.seriesID else { return .none }
            originSeries = try await originProvider.item(id: seriesID)
            try await WatchMutationDeliveryAuthorization.check()
        } catch {
            return WatchTargetExpansion(inconclusiveAccountIDs: [origin.accountID])
        }

        var providers: [String: any MediaProvider] = [:]
        for accountID in otherAccountIDs {
            guard await WatchMutationDeliveryAuthorization.allowsExpansion() else {
                return WatchTargetExpansion(inconclusiveAccountIDs: ["authorization"])
            }
            if let provider = await scopedProvider(for: accountID) {
                providers[accountID] = provider
            }
        }
        guard await WatchMutationDeliveryAuthorization.allowsExpansion() else {
            return WatchTargetExpansion(inconclusiveAccountIDs: ["authorization"])
        }
        let unresolved = otherAccountIDs.filter { providers[$0] == nil }
        let resolvableAccountIDs = otherAccountIDs.filter { providers[$0] != nil }
        guard !resolvableAccountIDs.isEmpty else {
            return WatchTargetExpansion(inconclusiveAccountIDs: unresolved)
        }

        let deadline = searchDeadline
        let knownSeriesByAccount: [String: String] = {
            var map: [String: String] = [:]
            for source in indexedSeriesSources(originSeries) where source.kind == .series {
                map[source.accountID] = source.itemID
            }
            return map
        }()
        let resolvedProviders = providers
        let originSeriesForSynthesis = originSeries
        let expansion = await EpisodeTwinResolver.resolve(
            originSeries: originSeries,
            seasonNumber: season,
            episodeNumber: episode,
            otherAccountIDs: resolvableAccountIDs,
            searchSeries: { accountID, query in
                guard await WatchMutationDeliveryAuthorization.allowsExpansion() else { return nil }
                if let knownID = knownSeriesByAccount[accountID] {
                    var synthetic = originSeriesForSynthesis
                    synthetic.id = knownID
                    synthetic.sourceAccountID = accountID
                    return [synthetic]
                }
                guard let provider = resolvedProviders[accountID] else { return nil }
                return await Self.searchSeries(provider, query: query, seconds: deadline)
            },
            children: { accountID, containerID in
                guard await WatchMutationDeliveryAuthorization.allowsExpansion() else { return nil }
                guard let provider = resolvedProviders[accountID] else { return nil }
                return try? await provider.children(of: containerID)
            },
            providerKind: { resolvedProviders[$0]?.kind }
        )

        return WatchTargetExpansion(
            targets: expansion.targets,
            inconclusiveAccountIDs: expansion.inconclusiveAccountIDs + unresolved
        )
    }

    private static func searchSeries(_ provider: any MediaProvider, query: String, seconds: TimeInterval) async -> [MediaItem]? {
        let searchTask = Task {
            try await WatchMutationDeliveryAuthorization.check()
            return try await provider.search(query: query, limit: 25)
        }
        let timeout = DispatchWorkItem { searchTask.cancel() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: timeout)
        defer { timeout.cancel() }
        return try? await searchTask.value
    }
}

extension TraktScrobbleIntent {
    public var playbackEvent: PlaybackEvent { progress < 100 ? .pause : .stop }

    public func makeScrobbleItem() -> MediaItem {
        MediaItem(
            id: "trakt-intent",
            title: title ?? "",
            kind: kind,
            parentTitle: seriesTitle,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            episodeNumberEnd: episodeNumberEnd,
            episodeOrdering: episodeOrdering,
            productionYear: year,
            providerIDs: providerIDs
        )
    }
}
