import Foundation

/// Only a thrown error schedules a retry. Return normally for a confirmed write, including a
/// duplicate Trakt scrobble reported as 409.
public protocol WatchMutationApplying: Sendable {
    var trackerPlaybackAdmissions: [String: String]? { get }
    func reportTrackerPlayback(_ delivery: TrackerPlaybackDelivery) async throws
    func applyTrackerHistoryEdit(_ edit: TrackerHistoryEdit) async throws
    func requireServerScope(_ scope: WatchMutationServerScope) async throws
    /// A newer server play can supersede a queued reset. Read failures must throw rather than
    /// authorize the stale write.
    func serverPlaybackSupersedes(_ mutation: WatchMutation, on target: WatchMutationTarget) async throws -> Bool
    func setPlayed(_ played: Bool, on target: WatchMutationTarget) async throws
    /// Local shares order writes by timestamp. Use the original play time, not the time an
    /// offline queue drains.
    func setPlayed(_ played: Bool, on target: WatchMutationTarget, capturedAt: Date) async throws
    func setPlayed(_ played: Bool, on target: WatchMutationTarget, kind: MediaItemKind?, capturedAt: Date) async throws
    /// Resume position is in seconds. Use capturedAt for recency so delayed delivery cannot
    /// promote an old play.
    func setResumePosition(_ seconds: TimeInterval, on target: WatchMutationTarget, capturedAt: Date) async throws
    func removeFromContinueWatching(on target: WatchMutationTarget, capturedAt: Date) async throws
    func scrobbleTrakt(_ intent: TraktScrobbleIntent) async throws
    func scrobbleTrakt(_ intent: TraktScrobbleIntent, source: WatchMutationTarget?) async throws
    func scrobbleSimkl(_ intent: TraktScrobbleIntent) async throws
    var wetrakrAccountIdentity: String? { get }
    func scrobbleWetrakr(
        _ intent: TraktScrobbleIntent, capturedAt: Date,
        idempotencyKey: String, expectedAccountIdentity: String
    ) async throws
    func scrobbleAniList(_ intent: TraktScrobbleIntent) async throws
    func scrobbleMAL(_ intent: TraktScrobbleIntent) async throws

    func expandTargets(for mutation: WatchMutation) async -> WatchTargetExpansion
}

public extension WatchMutationApplying {
    var trackerPlaybackAdmissions: [String: String]? { nil }
    func applyTrackerHistoryEdit(_ edit: TrackerHistoryEdit) async throws {
        throw TrackerPlaybackDeliveryError.unsupportedIdentity
    }
    func reportTrackerPlayback(_ delivery: TrackerPlaybackDelivery) async throws {
        throw TrackerPlaybackDeliveryError.unsupportedIdentity
    }
    func serverPlaybackSupersedes(_ mutation: WatchMutation, on target: WatchMutationTarget) async throws -> Bool { false }
    func requireServerScope(_ scope: WatchMutationServerScope) async throws {
        throw WatchMutationServerScopeError.unsupportedApplier
    }
    func removeFromContinueWatching(on target: WatchMutationTarget, capturedAt: Date) async throws {
        try await setResumePosition(0, on: target, capturedAt: capturedAt)
    }

    func setPlayed(_ played: Bool, on target: WatchMutationTarget, capturedAt: Date) async throws {
        try await setPlayed(played, on: target)
    }
    func setPlayed(_ played: Bool, on target: WatchMutationTarget, kind: MediaItemKind?, capturedAt: Date) async throws {
        try await setPlayed(played, on: target, capturedAt: capturedAt)
    }
    func expandTargets(for mutation: WatchMutation) async -> WatchTargetExpansion { .none }
    func scrobbleTrakt(_ intent: TraktScrobbleIntent, source: WatchMutationTarget?) async throws {
        try await scrobbleTrakt(intent)
    }
    func scrobbleSimkl(_ intent: TraktScrobbleIntent) async throws {}
    var wetrakrAccountIdentity: String? { nil }
    func scrobbleWetrakr(
        _ intent: TraktScrobbleIntent, capturedAt: Date,
        idempotencyKey: String, expectedAccountIdentity: String
    ) async throws {
        throw AppError.invalidResponse
    }
    func scrobbleAniList(_ intent: TraktScrobbleIntent) async throws {}
    func scrobbleMAL(_ intent: TraktScrobbleIntent) async throws {}
}

public actor WatchStateReconciler {
    private let store: any WatchMutationStoring
    private let applier: any WatchMutationApplying
    private let permitsSourceHistory: @Sendable () -> Bool
    private let now: @Sendable () -> Date
    /// Retain deduplication records for at least the roughly 24-hour Trakt scrobble cooldown.
    private let traktTTL: TimeInterval
    private let clockTTL: TimeInterval
    /// Measure freshness from delivery on the device clock, not the original play. Keep it
    /// short to avoid overriding later plays elsewhere.
    private let resumeRecencyTTL: TimeInterval
    private let expansionRetryWindow: TimeInterval
    private let onPersistenceFailure: @Sendable () -> Void
    private let onServerStateApplied: @Sendable (WatchMutation) -> Void
    private let onTrackerHistoryChanged: @Sendable (Set<String>) -> Void
    private var changedTrackers = Set<String>()
    private let onAuthorizationRejection: @Sendable (UUID, WatchMutationAuthorizationError) -> Void
    private let automaticRetryAllowed: (@Sendable () async -> Bool)?
    private let retrySleeper: @Sendable (TimeInterval) async throws -> Void
    private var retryTask: Task<Void, Never>?
    private var retryDate: Date?
    private var retryGeneration: UInt64 = 0

    private var state: WatchOutboxState
    private var isDraining = false
    private var drainRequestedWhileDraining = false
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []

    /// Scope the live guard to the server viewer as well as the item so a delayed stop cannot
    /// release another user's session. The guard must not survive relaunch.
    private struct LiveSession: Hashable {
        let targetID: String
        let profileID: String?
        let accountIdentity: WatchMutationServerScope.AccountIdentity?

        init(target: WatchMutationTarget, serverScope: WatchMutationServerScope?) {
            targetID = target.id
            profileID = serverScope?.profileID
            accountIdentity = serverScope?.accounts.first { $0.accountID == target.accountID }
        }
    }
    private var liveSessions: Set<LiveSession> = []
    private struct WetrakrWatch {
        let identity: String
        let capturedAt: Date
        let key: String
    }
    private var liveWetrakrWatches: [LiveSession: WetrakrWatch] = [:]

    public init(
        store: any WatchMutationStoring,
        applier: any WatchMutationApplying,
        permitsSourceHistory: @escaping @Sendable () -> Bool = { true },
        now: @escaping @Sendable () -> Date = Date.init,
        traktTTL: TimeInterval = 48 * 3600,
        clockTTL: TimeInterval = 30 * 24 * 3600,
        resumeRecencyTTL: TimeInterval = 30 * 60,
        expansionRetryWindow: TimeInterval = 7 * 24 * 3600,
        onPersistenceFailure: @escaping @Sendable () -> Void = {},
        onServerStateApplied: @escaping @Sendable (WatchMutation) -> Void = { _ in },
        onTrackerHistoryChanged: @escaping @Sendable (Set<String>) -> Void = { _ in },
        onAuthorizationRejection: @escaping @Sendable (UUID, WatchMutationAuthorizationError) -> Void = { _, _ in },
        automaticRetryAllowed: (@Sendable () async -> Bool)? = nil,
        retrySleeper: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    ) {
        self.store = store
        self.applier = applier
        self.permitsSourceHistory = permitsSourceHistory
        self.now = now
        self.traktTTL = traktTTL
        self.clockTTL = clockTTL
        self.resumeRecencyTTL = resumeRecencyTTL
        self.expansionRetryWindow = expansionRetryWindow
        self.onPersistenceFailure = onPersistenceFailure
        self.onServerStateApplied = onServerStateApplied
        self.onTrackerHistoryChanged = onTrackerHistoryChanged
        self.onAuthorizationRejection = onAuthorizationRejection
        self.automaticRetryAllowed = automaticRetryAllowed
        self.retrySleeper = retrySleeper
        self.state = store.load()
        for mutation in state.pending {
            for target in mutation.optimisticTargets {
                guard let key = mutation.sourceClockKey(for: target) else { continue }
                state.sourceClocks[key] = max(state.sourceClocks[key] ?? .distantPast, mutation.capturedAt)
            }
        }
    }

    deinit {
        retryTask?.cancel()
    }

    public var pendingCount: Int { state.pending.count + state.trackerPlayback.filter { !$0.delivered }.count }

    public func snapshot() -> WatchOutboxState { state }

    // MARK: - Live playback guard

    public func beginLiveSession(accountID: String, itemID: String, serverScope: WatchMutationServerScope? = nil) {
        liveSessions.insert(LiveSession(
            target: WatchMutationTarget(accountID: accountID, itemID: itemID), serverScope: serverScope
        ))
    }

    public func endLiveSession(accountID: String, itemID: String, serverScope: WatchMutationServerScope? = nil) async {
        let session = LiveSession(
            target: WatchMutationTarget(accountID: accountID, itemID: itemID), serverScope: serverScope
        )
        liveSessions.remove(session)
        liveWetrakrWatches[session] = nil
        await drain()
    }

    public func finishLiveSession(
        accountID: String?, itemID: String, mutation: WatchMutation?,
        serverScope: WatchMutationServerScope? = nil,
        trackerAdmissions: [String: String]? = nil,
        onPersisted: @Sendable () -> Void = {}
    ) async {
        if let mutation { await enqueue(mutation, trackerAdmissions: trackerAdmissions, onPersisted: onPersisted) }
        if let accountID {
            let session = LiveSession(
                target: WatchMutationTarget(accountID: accountID, itemID: itemID),
                serverScope: serverScope ?? mutation?.serverScope
            )
            liveSessions.remove(session)
            liveWetrakrWatches[session] = nil
        }
        await drain()
    }

    public func isLiveSession(accountID: String, itemID: String, serverScope: WatchMutationServerScope? = nil) -> Bool {
        let target = WatchMutationTarget(accountID: accountID, itemID: itemID)
        if let serverScope {
            return liveSessions.contains(LiveSession(target: target, serverScope: serverScope))
        }
        return liveSessions.contains { $0.targetID == target.id }
    }

    // MARK: - Enqueue

    @discardableResult
    public func enqueueTrackerPlayback(_ delivery: TrackerPlaybackDelivery, completionIsTerminal: Bool = false) -> Bool {
        do { try delivery.sample.validate() }
        catch {
            FanoutDiagnostics.emit("tracker.playback invalid clock evidence")
            onPersistenceFailure()
            return false
        }
        let previous = state
        state.trackerPlayback.removeAll {
            $0.delivered && now().timeIntervalSince($0.sample.capturedAt) > clockTTL
        }
        if let index = state.trackerPlayback.firstIndex(where: {
            $0.id == delivery.id && $0.connectionID == delivery.connectionID && $0.trackerID == delivery.trackerID
        }) {
            let old = state.trackerPlayback[index]
            guard old.serverScope == delivery.serverScope, old.sample.capturedAt < delivery.sample.capturedAt,
                  !old.sample.isFinal, !(completionIsTerminal && old.completedAt != nil)
            else { return false }
            var next = delivery
            next.completedAt = old.completedAt ?? delivery.completedAt
            next.blocked = old.blocked
            next.attempts = old.attempts
            next.nextAttemptAt = old.nextAttemptAt
            state.trackerPlayback[index] = next
        } else {
            guard state.trackerPlayback.count < 1_000 else {
                FanoutDiagnostics.emit("tracker.playback queue capacity reached")
                onPersistenceFailure()
                return false
            }
            state.trackerPlayback.append(delivery)
        }
        guard persist() else { state = previous; return false }
        return true
    }

    private func drainTrackerPlayback() async {
        for original in state.trackerPlayback where !original.delivered && !original.blocked {
            guard original.nextAttemptAt.map({ $0 <= now() }) ?? true else { continue }
            do {
                try original.sample.validate()
                guard applier is any WatchMutationAuthorizationEnforcing else {
                    throw WatchMutationServerScopeError.unsupportedApplier
                }
                let permission = WatchMutationDeliveryAuthorization(serverScope: original.serverScope) { [weak self, applier] in
                    try await applier.requireServerScope(original.serverScope)
                    guard let self, await self.containsTrackerPlayback(original) else {
                        throw WatchMutationAuthorizationError.superseded
                    }
                }
                try await WatchMutationDeliveryAuthorization.$current.withValue(permission) {
                    try await WatchMutationDeliveryAuthorization.check()
                    try await applier.reportTrackerPlayback(original)
                }
                guard let index = state.trackerPlayback.firstIndex(of: original) else { continue }
                if original.sample.isFinal || original.completedAt != nil {
                    changedTrackers.insert(original.trackerID)
                }
                if original.sample.isFinal {
                    state.trackerPlayback.remove(at: index)
                }
                else { state.trackerPlayback[index].delivered = true }
            } catch {
                let failure = error as? TrackerPlaybackDeliveryError
                guard let index = state.trackerPlayback.firstIndex(where: {
                    $0.id == original.id && $0.connectionID == original.connectionID
                        && $0.trackerID == original.trackerID && $0.serverScope == original.serverScope
                }), failure != nil || state.trackerPlayback[index] == original else { continue }
                var next = state.trackerPlayback[index]
                next.attempts += 1
                switch failure {
                case .connectionChanged, .unsupportedIdentity, .accessDenied, .remoteConflict, .unconfirmed:
                    next.blocked = true
                case .retryAfter(let delay):
                    next.nextAttemptAt = now().addingTimeInterval(max(1, delay ?? 60))
                case nil:
                    next.nextAttemptAt = now().addingTimeInterval(min(3_600, 30 * pow(2, Double(min(next.attempts, 7)))))
                }
                state.trackerPlayback[index] = next
                FanoutDiagnostics.emit("tracker.playback delivery failed blocked=\(next.blocked)")
            }
            guard persist() else { return }
        }
    }

    private func containsTrackerPlayback(_ delivery: TrackerPlaybackDelivery) -> Bool {
        state.trackerPlayback.contains(delivery)
    }

    /// Capture tracker-only policy before asynchronous enqueue. A later settings change cannot
    /// authorize sending earlier events to servers.
    public nonisolated func preparingSourceDelivery(_ mutation: WatchMutation, trackerOnly: Bool = false) -> WatchMutation {
        guard trackerOnly || WatchMutation.trackerOnlyAtCapture || !permitsSourceHistory() else { return mutation }
        var result = mutation
        result.discardSourceDelivery()
        return result
    }

    /// False can indicate stale or unauthorized work or a failed guarded save. onPersisted
    /// acknowledges only this enqueue's successful save, never a retry.
    @discardableResult
    public func enqueue(
        _ mutation: WatchMutation,
        trackerAdmissions: [String: String]? = nil,
        onPersisted: @Sendable () -> Void = {}
    ) async -> Bool {
        defer { scheduleAutomaticRetry() }
        var mutation = preparingSourceDelivery(mutation)
        if mutation.authorization != nil || mutation.serverScope == nil { mutation.trackerEdits = [] }
        if let authorization = mutation.authorization {
            do {
                try await authorization.require()
                guard applier is any WatchMutationAuthorizationEnforcing else {
                    throw WatchMutationAuthorizationError.unsupportedApplier
                }
            } catch let error as WatchMutationAuthorizationError {
                rejectAuthorization(mutation, error: error)
                retireIfUnreferenced(mutation)
                return false
            } catch is CancellationError {
                retireIfUnreferenced(mutation)
                return false
            } catch {
                rejectAuthorization(mutation, error: .denied)
                retireIfUnreferenced(mutation)
                return false
            }
        }
        let key = mutation.coalesceKey
        let previous = state

        if mutation.capturedAt < acceptedClock(for: mutation, key: key) {
            retireIfUnreferenced(mutation)
            return false
        }
        // Guarded writes respect the manual action clock but must not advance it.
        if mutation.authorization != nil,
           mutation.capturedAt < acceptedClock(for: mutation, key: mutation.serverTitleCoalesceKey) {
            retireIfUnreferenced(mutation)
            return false
        }
        if mutation.authorization != nil, state.pending.contains(where: {
            $0.authorization == nil && $0.capturedAt > mutation.capturedAt && Self.sameTitle($0, mutation)
        }) {
            retireIfUnreferenced(mutation)
            return false
        }

        if mutation.trakt != nil || mutation.traktProgress != nil {
            // A delayed playback report can only narrow this event's tracker grants.
            // Applying its permissions to the whole drain would affect unrelated
            // watches.
            let current = TrackerActivationStore.$eventDate.withValue(mutation.capturedAt) {
                applier.trackerPlaybackAdmissions
            }
            let admissions = current?.filter { trackerAdmissions == nil || trackerAdmissions?[$0.key] == $0.value }
            mutation.trakt?.trackerAdmissions = admissions
            mutation.traktProgress?.trackerAdmissions = admissions
            captureWetrakrWatch(&mutation)
            Self.filterTrackerDestinations(&mutation, current: admissions)
        }
        var acceptedMutation: WatchMutation
        if let index = state.pending.firstIndex(where: {
            $0.coalesceKey == key && $0.authorization == mutation.authorization
                && !Self.conflictingEvidence($0, mutation)
        })
            ?? Self.evidenceMatchIndex(for: mutation, in: state.pending) {
            let existing = state.pending[index]
            if mutation.capturedAt < existing.capturedAt {
                retireIfUnreferenced(mutation)
                return false
            }
            acceptedMutation = Self.coalesce(existing: existing, incoming: mutation)
            if mutation.targets.isEmpty && !mutation.expansionPending {
                acceptedMutation.discardSourceDelivery()
            }
            state.pending[index] = acceptedMutation
        } else {
            acceptedMutation = mutation
            state.pending.append(mutation)
        }

        var superseded: [WatchMutation] = []
        if mutation.authorization == nil {
            if !mutation.trackerEdits.isEmpty {
                state.trackerPlayback.removeAll { delivery in
                    delivery.serverScope == mutation.serverScope && !delivery.delivered &&
                        mutation.trackerEdits.contains { $0.supersedes(delivery) }
                }
            }
            // A manual action may supersede guarded work but must never inherit its
            // targets or tracker grants.
            superseded = state.pending.filter {
                $0.authorization != nil && $0.capturedAt <= mutation.capturedAt
                    && Self.sameTitle($0, acceptedMutation)
            }
            let ids = Set(superseded.map(\.id))
            state.pending.removeAll { $0.authorization != nil && ids.contains($0.id) }
        }
        recordClock(for: acceptedMutation, key: key)
        for retired in superseded { retireIfUnreferenced(retired) }
        let saved = persist()
        if !saved, mutation.authorization != nil || !mutation.trackerEdits.isEmpty {
            state = previous
            retireIfUnreferenced(mutation)
            return false
        }
        if saved { onPersisted() }
        return true
    }

    /// Servers can expose different ID sets for one title. Match additional evidence without
    /// changing canonical keys used by persisted clocks and scrobble deduplication.
    static func evidenceMatchIndex(
        for mutation: WatchMutation,
        in pending: [WatchMutation]
    ) -> Int? {
        guard !mutation.identities.isEmpty else { return nil }
        let incoming = Set(mutation.identities)
        return pending.firstIndex { candidate in
            guard candidate.authorization == mutation.authorization,
                  candidate.serverScope == mutation.serverScope,
                  candidate.kind == mutation.kind,
                  candidate.seasonNumber == mutation.seasonNumber,
                  candidate.episodeNumber == mutation.episodeNumber,
                  !Self.conflictingEvidence(candidate, mutation),
                  !candidate.identities.isEmpty,
                  !Set(candidate.identities).isDisjoint(with: incoming)
            else { return false }
            return !MediaItemIdentity.titlesPlausiblyContradict(
                titleA: candidate.anchorTitle ?? "",
                yearA: candidate.anchorYear,
                kindA: candidate.kind ?? .unknown,
                titleB: mutation.anchorTitle ?? "",
                yearB: mutation.anchorYear,
                kindB: mutation.kind ?? .unknown
            )
        }
    }

    private static func sameTitle(_ lhs: WatchMutation, _ rhs: WatchMutation) -> Bool {
        guard lhs.serverScope == rhs.serverScope, !conflictingEvidence(lhs, rhs) else { return false }
        if lhs.titleCoalesceKey == rhs.titleCoalesceKey { return true }
        guard lhs.kind == rhs.kind, lhs.seasonNumber == rhs.seasonNumber,
              lhs.episodeNumber == rhs.episodeNumber,
              !lhs.identities.isEmpty, !rhs.identities.isEmpty,
              !Set(lhs.identities).isDisjoint(with: rhs.identities) else { return false }
        return !MediaItemIdentity.titlesPlausiblyContradict(
            titleA: lhs.anchorTitle ?? "", yearA: lhs.anchorYear, kindA: lhs.kind ?? .unknown,
            titleB: rhs.anchorTitle ?? "", yearB: rhs.anchorYear, kindB: rhs.kind ?? .unknown
        )
    }

    private static func conflictingEvidence(_ lhs: WatchMutation, _ rhs: WatchMutation) -> Bool {
        MediaItemIdentity.externalIdentitiesConflict(lhs.identities, rhs.identities)
            || MediaItemIdentity.titlesPlausiblyContradict(
                titleA: lhs.anchorTitle ?? "", yearA: lhs.anchorYear, kindA: lhs.kind ?? .unknown,
                titleB: rhs.anchorTitle ?? "", yearB: rhs.anchorYear, kindB: rhs.kind ?? .unknown
            )
            || rhs.optimisticTargets.first.map { lhs.rejectedSourceIDs.contains($0.id) } == true
            || lhs.optimisticTargets.first.map { rhs.rejectedSourceIDs.contains($0.id) } == true
    }

    private func acceptedClock(for mutation: WatchMutation, key: String) -> Date {
        let sourceKey = mutation.sourceClockKey(includeAuthorization: key != mutation.serverTitleCoalesceKey)
        let sourceClock = sourceKey.flatMap { state.sourceClocks[$0] } ?? .distantPast
        let titleClock = state.ownershipClocks[key].map { clocks in
            clocks.filter { !$0.conflicts(with: mutation) }.map(\.capturedAt).max() ?? .distantPast
        } ?? state.clock[key] ?? .distantPast
        return max(sourceClock, titleClock)
    }

    private func recordClock(for mutation: WatchMutation, key: String) {
        var clocks = state.ownershipClocks[key] ?? state.clock[key].map {
            [WatchOwnershipClock(capturedAt: $0, identities: [], originID: nil, rejectedSourceIDs: [],
                                 kind: nil, title: nil, year: nil)]
        } ?? []
        let clock = WatchOwnershipClock(
            capturedAt: mutation.capturedAt, identities: mutation.identities,
            originID: mutation.optimisticTargets.first?.id, rejectedSourceIDs: mutation.rejectedSourceIDs,
            kind: mutation.kind, title: mutation.anchorTitle, year: mutation.anchorYear
        )
        clocks.removeAll {
            $0.identities == clock.identities && $0.originID == clock.originID
                && $0.rejectedSourceIDs == clock.rejectedSourceIDs && $0.capturedAt <= clock.capturedAt
                && $0.kind == clock.kind && $0.title == clock.title && $0.year == clock.year
        }
        clocks.append(clock)
        state.ownershipClocks[key] = clocks
        state.clock[key] = max(state.clock[key] ?? .distantPast, mutation.capturedAt)
        recordSourceClocks(for: mutation)
    }

    private func recordSourceClocks(for mutation: WatchMutation) {
        for target in mutation.optimisticTargets {
            if let key = mutation.sourceClockKey(for: target) {
                state.sourceClocks[key] = max(state.sourceClocks[key] ?? .distantPast, mutation.capturedAt)
            }
        }
    }

    private func sourceIsSuperseded(_ target: WatchMutationTarget, for mutation: WatchMutation) -> Bool {
        let keys = [mutation.sourceClockKey(for: target),
                    mutation.sourceClockKey(for: target, includeAuthorization: false)]
        let latest = keys.compactMap { $0.flatMap { state.sourceClocks[$0] } }.max() ?? .distantPast
        return mutation.capturedAt < latest
    }

    private struct SupersededSource: Error {}
    private struct SourceHistoryDisabled: Error {}

    private func withSourceAuthorization<Result: Sendable>(
        _ mutation: WatchMutation,
        target: WatchMutationTarget,
        operation: @Sendable () async throws -> Result
    ) async throws -> Result {
        let parent = WatchMutationDeliveryAuthorization.current
        let permission = WatchMutationDeliveryAuthorization(
            serverScope: mutation.serverScope, sourceRequirement: mutation.authorization
        ) { [weak self] in
            try await WatchMutationDeliveryAuthorization.$current.withValue(parent) {
                try await WatchMutationDeliveryAuthorization.check()
            }
            guard let self, !(await self.sourceIsSuperseded(target, for: mutation)) else {
                throw SupersededSource()
            }
            guard self.permitsSourceHistory() else { throw SourceHistoryDisabled() }
        }
        return try await WatchMutationDeliveryAuthorization.$current.withValue(permission) {
            try await WatchMutationDeliveryAuthorization.check()
            return try await operation()
        }
    }

    private func retireIfUnreferenced(_ mutation: WatchMutation) {
        guard let authorization = mutation.authorization else { return }
        if !state.pending.contains(where: { $0.coalesceKey == mutation.coalesceKey }) {
            state.clock[mutation.coalesceKey] = nil
            state.ownershipClocks[mutation.coalesceKey] = nil
        }
        for target in mutation.optimisticTargets {
            if let key = mutation.sourceClockKey(for: target),
               !state.pending.contains(where: { pending in
                   pending.optimisticTargets.contains { pending.sourceClockKey(for: $0) == key }
               }) {
                state.sourceClocks[key] = nil
            }
        }
        if !state.pending.contains(where: { $0.authorization == authorization }) {
            authorization.retire()
        }
    }

    private func rejectAuthorization(_ mutation: WatchMutation, error: WatchMutationAuthorizationError) {
        FanoutDiagnostics.emit("drain.authorization mutation=\(mutation.id) -> rejected(\(error))")
        onAuthorizationRejection(mutation.id, error)
    }

    private func isPending(_ original: WatchMutation) -> Bool {
        state.pending.contains { $0 == original }
    }

    static func coalesce(existing: WatchMutation, incoming: WatchMutation) -> WatchMutation {
        var merged = incoming
        merged.id = existing.id
        if incoming.played == nil, incoming.trackerEdits.isEmpty { merged.trackerEdits = existing.trackerEdits }
        merged.rejectedSourceIDs.formUnion(existing.rejectedSourceIDs)
        if let origin = incoming.optimisticTargets.first {
            merged.rejectedSourceIDs.remove(origin.id)
        }
        var seen = Set<String>()
        merged.targets = (incoming.targets + existing.targets).filter {
            !merged.rejectedSourceIDs.contains($0.id) && seen.insert($0.id).inserted
        }
        merged.targetRetries = existing.targetRetries.merging(incoming.targetRetries) {
            $0.notBefore >= $1.notBefore ? $0 : $1
        }.filter { seen.contains($0.key) }
        seen.removeAll(keepingCapacity: true)
        merged.optimisticTargets = (incoming.optimisticTargets + existing.optimisticTargets)
            .filter { !merged.rejectedSourceIDs.contains($0.id) && seen.insert($0.id).inserted }
        if incoming.played == false {
            // An explicit unwatch cancels queued completion mirrors. A later
            // progress-only update must not discard an owed watch.
            merged.trakt = nil
            merged.traktProgress = nil
            merged.traktPending = false
            merged.simklPending = false
            merged.wetrakrPending = false
            merged.anilistPending = false
            merged.malPending = false
        } else {
            if incoming.trakt == nil, let carried = existing.trakt {
                merged.trakt = carried
                merged.traktPending = existing.traktPending
            }
            if incoming.trakt == nil {
                merged.simklPending = incoming.simklPending || existing.simklPending
                merged.anilistPending = incoming.anilistPending || existing.anilistPending
                merged.malPending = incoming.malPending || existing.malPending
            }
            if !incoming.wetrakrPending, existing.wetrakrPending, incoming.trakt == nil {
                merged.wetrakrPending = true
                merged.wetrakrAccountIdentity = existing.wetrakrAccountIdentity
                merged.wetrakrCapturedAt = existing.wetrakrCapturedAt
                merged.wetrakrIdempotencyKey = existing.wetrakrIdempotencyKey
            }
        }
        merged.expansionPending = incoming.expansionPending || existing.expansionPending
        // Copies that received the prior state still need the new one, with a fresh retry
        // window.
        merged.appliedTargetIDs = []
        merged.supersededTargetIDs = []
        merged.expansionStartedAt = nil
        if merged.episodeOrigin == nil { merged.episodeOrigin = existing.episodeOrigin }
        merged.attempts = existing.attempts
        return merged
    }

    private func captureWetrakrWatch(_ mutation: inout WatchMutation) {
        guard mutation.trakt != nil, mutation.wetrakrAccountIdentity == nil,
              let identity = applier.wetrakrAccountIdentity else { return }
        let session = mutation.optimisticTargets.first.map {
            LiveSession(target: $0, serverScope: mutation.serverScope)
        }

        let watch: WetrakrWatch
        if let session, liveSessions.contains(session),
           let existing = liveWetrakrWatches[session], existing.identity == identity {
            watch = existing
        } else {
            watch = WetrakrWatch(
                identity: identity, capturedAt: mutation.capturedAt,
                key: WatchlistReconciliationIdentity.credential(
                    "\(mutation.id)|\(mutation.capturedAt.timeIntervalSince1970)|\(identity)"
                )
            )
            if let session, liveSessions.contains(session) {
                liveWetrakrWatches[session] = watch
            }
        }
        mutation.wetrakrAccountIdentity = watch.identity
        mutation.wetrakrCapturedAt = watch.capturedAt
        mutation.wetrakrIdempotencyKey = watch.key
        mutation.wetrakrPending = state.appliedWetrakr[watch.key] == nil
    }

    private static func filterTrackerDestinations(_ mutation: inout WatchMutation, current: [String: String]?) {
        guard let current else { return }
        func admits(_ tracker: String, _ captured: [String: String]?) -> Bool {
            guard let active = current[tracker] else { return false }
            // A pre-activation entry cannot prove its tracker grant. Retire only the
            // tracker mirrors, not server delivery.
            return captured?[tracker] == active
        }
        let captured = mutation.trakt?.trackerAdmissions
        if !admits("trakt", captured) { mutation.traktPending = false }
        if !admits("simkl", captured) { mutation.simklPending = false }
        if !admits("wetrakr", captured) { mutation.wetrakrPending = false }
        if !admits("anilist", captured) { mutation.anilistPending = false }
        if !admits("myanimelist", captured) { mutation.malPending = false }
        if !admits("trakt", mutation.traktProgress?.trackerAdmissions) { mutation.traktProgress = nil }
    }

    // MARK: - Drain

    /// An import must retain approval until any drain already delivering its writes finishes.
    public func drainAndWait() async {
        guard isDraining else { await drain(); return }
        drainRequestedWhileDraining = true
        await withCheckedContinuation { drainWaiters.append($0) }
    }

    public func drain() async {
        if isDraining {
            drainRequestedWhileDraining = true
            return
        }
        isDraining = true
        defer {
            isDraining = false
            if !changedTrackers.isEmpty {
                onTrackerHistoryChanged(changedTrackers)
                changedTrackers.removeAll()
            }
            let waiters = drainWaiters
            drainWaiters = []
            for waiter in waiters { waiter.resume() }
            scheduleAutomaticRetry()
        }

        repeat {
            drainRequestedWhileDraining = false
            pruneExpired()
            if !permitsSourceHistory(), state.pending.contains(where: { !$0.targets.isEmpty || $0.expansionPending }) {
                for index in state.pending.indices { state.pending[index].discardSourceDelivery() }
                persist()
            }
            await drainTrackerPlayback()
            for mutationID in state.pending.map(\.id) {
                guard let index = state.pending.firstIndex(where: { $0.id == mutationID }) else { continue }
                var mutation = state.pending[index]

                let accepted = acceptedClock(for: mutation, key: mutation.coalesceKey)
                let manual = mutation.authorization == nil
                    ? Date.distantPast : acceptedClock(for: mutation, key: mutation.serverTitleCoalesceKey)
                if mutation.capturedAt < max(accepted, manual) {
                    state.pending.removeAll { $0.id == mutationID }
                    retireIfUnreferenced(mutation)
                    persist()
                    continue
                }

                let original = mutation
                do {
                    let permission: WatchMutationDeliveryAuthorization?
                    if original.authorization != nil || original.serverScope != nil {
                        if let authorization = original.authorization { try await authorization.require() }
                        guard applier is any WatchMutationAuthorizationEnforcing else {
                            if original.authorization != nil {
                                throw WatchMutationAuthorizationError.unsupportedApplier
                            }
                            throw WatchMutationServerScopeError.unsupportedApplier
                        }
                        permission = WatchMutationDeliveryAuthorization(serverScope: original.serverScope) { [weak self, applier] in
                            guard let self, await self.isPending(original) else {
                                throw WatchMutationAuthorizationError.superseded
                            }
                            if let authorization = original.authorization { try await authorization.require() }
                            if let scope = original.serverScope { try await applier.requireServerScope(scope) }
                            guard await self.isPending(original) else {
                                throw WatchMutationAuthorizationError.superseded
                            }
                        }
                    } else {
                        permission = nil
                    }
                    try await WatchMutationDeliveryAuthorization.$current.withValue(permission) {
                        try await apply(&mutation)
                    }
                } catch let error as WatchMutationAuthorizationError {
                    if isPending(original) {
                        state.pending.removeAll { $0.id == original.id }
                        rejectAuthorization(original, error: error)
                    } else {
                        drainRequestedWhileDraining = true
                    }
                    retireIfUnreferenced(original)
                    persist()
                    continue
                } catch {
                    FanoutDiagnostics.emit("drain.interrupted mutation=\(mutationID) -> still pending")
                    persist()
                    continue
                }
                mutation.attempts += 1

                if let idx = state.pending.firstIndex(where: { $0.id == mutationID }) {
                    if state.pending[idx].capturedAt > mutation.capturedAt {
                        drainRequestedWhileDraining = true
                    } else if mutation.isFullyApplied {
                        state.pending.remove(at: idx)
                        retireIfUnreferenced(mutation)
                    } else {
                        state.pending[idx] = mutation
                    }
                }
                persist()
            }
        } while drainRequestedWhileDraining
    }

    private func scheduleAutomaticRetry() {
        guard automaticRetryAllowed != nil, !isDraining else { return }
        let currentDate = now()
        var dates: [Date] = state.trackerPlayback.compactMap { delivery in
            delivery.delivered || delivery.blocked ? nil : (delivery.nextAttemptAt ?? currentDate)
        }
        for mutation in state.pending {
            dates.append(contentsOf: mutation.trackerEdits.map { $0.retryAt ?? currentDate })
            for target in mutation.targets where !liveSessions.contains(
                LiveSession(target: target, serverScope: mutation.serverScope)
            ) {
                dates.append(mutation.targetRetries[target.id]?.notBefore ?? currentDate)
            }
            if mutation.expansionPending || mutation.traktPending || mutation.traktProgress != nil
                || mutation.simklPending || mutation.wetrakrPending
                || mutation.anilistPending || mutation.malPending {
                dates.append(currentDate)
            }
        }
        guard let earliest = dates.min() else {
            retryGeneration &+= 1
            retryTask?.cancel()
            retryTask = nil
            retryDate = nil
            return
        }
        // Tracker failures and blocked identities lack target deadlines. Frequent playback
        // checkpoints must not postpone an earlier retry.
        let date = max(earliest, currentDate.addingTimeInterval(30))
        if let retryDate, retryDate <= date { return }
        retryGeneration &+= 1
        let generation = retryGeneration
        retryTask?.cancel()
        retryDate = date
        let sleeper = retrySleeper
        retryTask = Task { [weak self] in
            do {
                try await sleeper(date.timeIntervalSince(currentDate))
                try Task.checkCancellation()
            } catch is CancellationError {
                return
            } catch {
                FanoutDiagnostics.emit("watch retry wake failed: \(error)")
                return
            }
            await self?.retryAutomatically(generation: generation)
        }
    }

    private func retryAutomatically(generation: UInt64) async {
        guard generation == retryGeneration, !Task.isCancelled else { return }
        retryTask = nil
        retryDate = nil
        guard let automaticRetryAllowed,
              await automaticRetryAllowed(),
              generation == retryGeneration,
              !Task.isCancelled else { return }
        await drain()
    }

    private func apply(_ mutation: inout WatchMutation) async throws {
        try await WatchMutationDeliveryAuthorization.check()
        if !permitsSourceHistory() { mutation.discardSourceDelivery() }
        // An unreachable server leaves episode matching inconclusive. Retry discovery
        // separately while still writing the origin and verified copies.
        if mutation.expansionPending {
            let started = mutation.expansionStartedAt ?? now()
            mutation.expansionStartedAt = started
            if now().timeIntervalSince(started) > expansionRetryWindow {
                mutation.expansionPending = false
                FanoutDiagnostics.emit(
                    "drain.expand canonical=\(mutation.canonicalMediaID) -> retired(inconclusive past retry window)")
            }
        }
        if mutation.expansionPending {
            let expansion = await applier.expandTargets(for: mutation)
            try await WatchMutationDeliveryAuthorization.check()
            let expandedTargets = expansion.targets.filter { target in
                !mutation.rejectedSourceIDs.contains(target.id)
                    && (mutation.serverScope?.accounts.contains { $0.accountID == target.accountID } ?? true)
            }
            var seen = Set(mutation.targets.map(\.id)).union(mutation.appliedTargetIDs)
            var added = 0
            for target in expandedTargets where seen.insert(target.id).inserted {
                mutation.targets.append(target)
                added += 1
            }
            var optimisticSeen = Set(mutation.optimisticTargets.map(\.id))
            for target in expandedTargets where optimisticSeen.insert(target.id).inserted {
                mutation.optimisticTargets.append(target)
            }
            recordSourceClocks(for: mutation)
            persist()
            if expansion.isConclusive {
                mutation.expansionPending = false
            }
            FanoutDiagnostics.emit(
                "drain.expand canonical=\(mutation.canonicalMediaID) "
                + "addedTwins=\(added) skipped=\(expansion.targets.count - added) "
                + "conclusive=\(expansion.isConclusive) "
                + "inconclusiveAccts=\(expansion.inconclusiveAccountIDs)")
        }

        FanoutDiagnostics.emit(FanoutDiagnostics.drainHeaderLine(
            canonicalMediaID: mutation.canonicalMediaID,
            played: mutation.played,
            resumePosition: mutation.resumePosition,
            clearResume: mutation.clearResume,
            targets: mutation.targets,
            expansionPending: mutation.expansionPending
        ))

        var remaining: [WatchMutationTarget] = []
        var applied: [WatchMutationTarget] = []
        for target in mutation.targets {
            try await WatchMutationDeliveryAuthorization.check()
            guard permitsSourceHistory() else {
                mutation.expansionPending = false
                remaining.removeAll()
                break
            }
            if sourceIsSuperseded(target, for: mutation) {
                mutation.appliedTargetIDs.insert(target.id)
                FanoutDiagnostics.emit(FanoutDiagnostics.drainTargetLine(target, outcome: "skip(superseded)"))
                continue
            }
            // Even a sessionless write can disturb the active player's now-playing
            // state. Defer that target without dropping it.
            if liveSessions.contains(LiveSession(target: target, serverScope: mutation.serverScope)) {
                remaining.append(target)
                FanoutDiagnostics.emit(FanoutDiagnostics.drainTargetLine(target, outcome: "deferred(live session)"))
                continue
            }
            if let retry = mutation.targetRetries[target.id], now() < retry.notBefore {
                remaining.append(target)
                continue
            }
            var outcome = ""
            let capturedAt = mutation.capturedAt
            do {
                let candidate = mutation
                let superseded = try await withSourceAuthorization(candidate, target: target) { [applier] in
                    try await applier.serverPlaybackSupersedes(candidate, on: target)
                }
                try await WatchMutationDeliveryAuthorization.check()
                if superseded {
                    mutation.appliedTargetIDs.insert(target.id)
                    mutation.supersededTargetIDs.insert(target.id)
                    if state.appliedRecency[target.id]?.serverScope == mutation.serverScope {
                        state.appliedRecency[target.id] = nil
                    }
                    FanoutDiagnostics.emit(FanoutDiagnostics.drainTargetLine(target, outcome: "skip(newer server playback)"))
                    continue
                }
                if let played = mutation.played {
                    let kind = mutation.kind
                    try await withSourceAuthorization(mutation, target: target) { [applier] in
                        try await applier.setPlayed(played, on: target, kind: kind, capturedAt: capturedAt)
                    }
                    outcome += "setPlayed(\(played))=OK "
                    try await WatchMutationDeliveryAuthorization.check()
                    if sourceIsSuperseded(target, for: mutation) {
                        mutation.appliedTargetIDs.insert(target.id)
                        continue
                    }
                    if played {
                        state.appliedRecency[target.id] = nil
                    }
                }
                if let resume = mutation.resumePosition {
                    try await withSourceAuthorization(mutation, target: target) { [applier] in
                        try await applier.setResumePosition(resume, on: target, capturedAt: capturedAt)
                    }
                    outcome += "setResume(\(Int(resume)))=OK"
                    try await WatchMutationDeliveryAuthorization.check()
                    // Plex timestamps a queued resume at delivery. Preserve the
                    // actual play time so Home can correct inflated recency.
                    if resume > 0, mutation.played != true {
                        let record = state.appliedRecency[target.id]
                        let prior = record?.serverScope == mutation.serverScope
                            ? record?.capturedAt ?? .distantPast : .distantPast
                        if mutation.capturedAt >= prior {
                            state.appliedRecency[target.id] = AppliedResumeRecord(
                                capturedAt: mutation.capturedAt,
                                appliedAt: now(),
                                serverScope: mutation.serverScope
                            )
                        }
                    }
                } else if mutation.clearResume {
                    if mutation.played == nil {
                        try await withSourceAuthorization(mutation, target: target) { [applier] in
                            try await applier.removeFromContinueWatching(on: target, capturedAt: capturedAt)
                        }
                    } else {
                        try await withSourceAuthorization(mutation, target: target) { [applier] in
                            try await applier.setResumePosition(0, on: target, capturedAt: capturedAt)
                        }
                    }
                    outcome += "clearResume=OK"
                    try await WatchMutationDeliveryAuthorization.check()
                    state.appliedRecency[target.id] = nil
                }
                FanoutDiagnostics.emit(FanoutDiagnostics.drainTargetLine(
                    target,
                    outcome: outcome.isEmpty ? "noop(no state to write)" : outcome.trimmingCharacters(in: .whitespaces)))
                mutation.appliedTargetIDs.insert(target.id)
                if mutation.played != nil || mutation.resumePosition != nil || mutation.clearResume {
                    applied.append(target)
                }
            } catch is SourceHistoryDisabled {
                mutation.expansionPending = false
                remaining.removeAll()
                break
            } catch is SupersededSource {
                mutation.appliedTargetIDs.insert(target.id)
                FanoutDiagnostics.emit(FanoutDiagnostics.drainTargetLine(target, outcome: "skip(superseded)"))
            } catch {
                try await WatchMutationDeliveryAuthorization.check()
                remaining.append(target)
                if !(error is CancellationError), error as? AppError != .cancelled {
                    let failures = min(max(mutation.targetRetries[target.id]?.failures ?? 0, 0), 5) + 1
                    var delay = min(15 * 60, 30 * pow(2, Double(failures - 1)))
                    if case .rateLimited(let retryAfter) = error as? AppError,
                       let retryAfter, retryAfter.isFinite, retryAfter > delay {
                        delay = retryAfter
                    }
                    mutation.targetRetries[target.id] = .init(
                        failures: failures, notBefore: now().addingTimeInterval(delay)
                    )
                }
                FanoutDiagnostics.emit(FanoutDiagnostics.drainTargetLine(
                    target,
                    outcome: outcome + "THROW(\(error)) -> requeued"))
            }
        }
        mutation.targets = remaining
        let remainingIDs = Set(remaining.map(\.id))
        mutation.targetRetries = mutation.targetRetries.filter { remainingIDs.contains($0.key) }

        try await WatchMutationDeliveryAuthorization.check()
        // The optimistic stop predates server confirmation. Notify Home before slow tracker
        // writes, but never replay a superseded update.
        let manualClock = mutation.authorization == nil
            ? Date.distantPast : acceptedClock(for: mutation, key: mutation.serverTitleCoalesceKey)
        if !applied.isEmpty,
           mutation.capturedAt >= max(acceptedClock(for: mutation, key: mutation.coalesceKey), manualClock) {
            var confirmed = mutation
            confirmed.targets = applied
            confirmed.optimisticTargets = applied
            onServerStateApplied(confirmed)
        }

        for edit in mutation.trackerEdits {
            if let retryAt = edit.retryAt, retryAt > now() { continue }
            try await WatchMutationDeliveryAuthorization.check()
            do {
                guard mutation.serverScope != nil, mutation.authorization == nil else {
                    throw TrackerPlaybackDeliveryError.connectionChanged
                }
                try await applier.applyTrackerHistoryEdit(edit)
                changedTrackers.insert(edit.trackerID)
            } catch TrackerPlaybackDeliveryError.connectionChanged {
                FanoutDiagnostics.emit("tracker.edit grant changed")
            } catch TrackerPlaybackDeliveryError.unsupportedIdentity {
                FanoutDiagnostics.emit("tracker.edit unsupported identity")
            } catch TrackerPlaybackDeliveryError.remoteConflict {
                FanoutDiagnostics.emit("tracker.edit superseded by newer playback")
            } catch {
                try await WatchMutationDeliveryAuthorization.check()
                var delay: TimeInterval = 60
                if case .rateLimited(let retryAfter) = error as? AppError, let retryAfter, retryAfter.isFinite {
                    delay = max(delay, retryAfter)
                }
                if let index = mutation.trackerEdits.firstIndex(of: edit) {
                    mutation.trackerEdits[index].retryAt = now().addingTimeInterval(delay)
                }
                FanoutDiagnostics.emit("tracker.edit failed; still pending")
                continue
            }
            mutation.trackerEdits.removeAll { $0 == edit }
        }
        if mutation.traktPending || mutation.traktProgress != nil || mutation.simklPending || mutation.wetrakrPending
            || mutation.anilistPending || mutation.malPending {
            Self.filterTrackerDestinations(&mutation, current: applier.trackerPlaybackAdmissions)
        }
        if mutation.traktPending, let intent = mutation.trakt {
            let key = mutation.traktIdempotencyKey(dayBucket: WatchMutation.dayBucket(for: mutation.capturedAt))
            if state.appliedTrakt[key] != nil {
                mutation.traktPending = false
                if mutation.isExplicitReset && mutation.played == true && !permitsSourceHistory() {
                    changedTrackers.insert("trakt")
                }
                FanoutDiagnostics.emit("drain.trakt canonical=\(mutation.canonicalMediaID) -> skip(already applied this day)")
            } else {
                do {
                    try await applier.scrobbleTrakt(intent, source: mutation.optimisticTargets.first)
                    state.appliedTrakt[key] = now()
                    changedTrackers.insert("trakt")
                    mutation.traktPending = false
                    FanoutDiagnostics.emit("drain.trakt canonical=\(mutation.canonicalMediaID) -> applied")
                } catch {
                    try await WatchMutationDeliveryAuthorization.check()
                    FanoutDiagnostics.emit("drain.trakt canonical=\(mutation.canonicalMediaID) -> THROW(\(error)) -> still pending")
                }
            }
        }

        try await WatchMutationDeliveryAuthorization.check()
        if let progress = mutation.traktProgress {
            do {
                try await applier.scrobbleTrakt(progress, source: mutation.optimisticTargets.first)
                mutation.traktProgress = nil
                changedTrackers.insert("trakt")
                FanoutDiagnostics.emit("drain.traktProgress -> applied")
            } catch {
                try await WatchMutationDeliveryAuthorization.check()
                FanoutDiagnostics.emit("drain.traktProgress -> failed; still pending")
            }
        }

        try await WatchMutationDeliveryAuthorization.check()
        if mutation.simklPending, let intent = mutation.trakt {
            let key = mutation.traktIdempotencyKey(dayBucket: WatchMutation.dayBucket(for: mutation.capturedAt))
            if state.appliedSimkl[key] != nil {
                mutation.simklPending = false
                FanoutDiagnostics.emit("drain.simkl canonical=\(mutation.canonicalMediaID) -> skip(already applied this day)")
            } else {
                do {
                    try await applier.scrobbleSimkl(intent)
                    state.appliedSimkl[key] = now()
                    changedTrackers.insert("simkl")
                    mutation.simklPending = false
                    FanoutDiagnostics.emit("drain.simkl canonical=\(mutation.canonicalMediaID) -> applied")
                } catch {
                    try await WatchMutationDeliveryAuthorization.check()
                    FanoutDiagnostics.emit("drain.simkl canonical=\(mutation.canonicalMediaID) -> THROW(\(error)) -> still pending")
                }
            }
        }

        try await WatchMutationDeliveryAuthorization.check()
        if mutation.wetrakrPending, let intent = mutation.trakt {
            do {
                guard let identity = mutation.wetrakrAccountIdentity,
                      let capturedAt = mutation.wetrakrCapturedAt else { throw AppError.invalidResponse }
                let key = mutation.wetrakrIdempotencyKey ?? WatchlistReconciliationIdentity.credential(
                    "\(mutation.id)|\(capturedAt.timeIntervalSince1970)"
                )
                if state.appliedWetrakr[key] == nil {
                    try await applier.scrobbleWetrakr(
                        intent, capturedAt: capturedAt, idempotencyKey: key, expectedAccountIdentity: identity
                    )
                    state.appliedWetrakr[key] = now()
                    changedTrackers.insert("wetrakr")
                }
                mutation.wetrakrPending = false
            } catch {
                try await WatchMutationDeliveryAuthorization.check()
                FanoutDiagnostics.emit("drain.wetrakr -> failed; still pending")
            }
        }

        try await WatchMutationDeliveryAuthorization.check()
        if mutation.anilistPending, let intent = mutation.trakt {
            let key = mutation.traktIdempotencyKey(dayBucket: WatchMutation.dayBucket(for: mutation.capturedAt))
            if state.appliedAniList[key] != nil {
                mutation.anilistPending = false
                FanoutDiagnostics.emit("drain.anilist canonical=\(mutation.canonicalMediaID) -> skip(already applied this day)")
            } else {
                do {
                    try await applier.scrobbleAniList(intent)
                    state.appliedAniList[key] = now()
                    changedTrackers.insert("anilist")
                    mutation.anilistPending = false
                    FanoutDiagnostics.emit("drain.anilist canonical=\(mutation.canonicalMediaID) -> applied")
                } catch {
                    try await WatchMutationDeliveryAuthorization.check()
                    FanoutDiagnostics.emit("drain.anilist canonical=\(mutation.canonicalMediaID) -> THROW(\(error)) -> still pending")
                }
            }
        }

        try await WatchMutationDeliveryAuthorization.check()
        if mutation.malPending, let intent = mutation.trakt {
            let key = mutation.traktIdempotencyKey(dayBucket: WatchMutation.dayBucket(for: mutation.capturedAt))
            if state.appliedMAL[key] != nil {
                mutation.malPending = false
                FanoutDiagnostics.emit("drain.mal canonical=\(mutation.canonicalMediaID) -> skip(already applied this day)")
            } else {
                do {
                    try await applier.scrobbleMAL(intent)
                    state.appliedMAL[key] = now()
                    changedTrackers.insert("myanimelist")
                    mutation.malPending = false
                    FanoutDiagnostics.emit("drain.mal canonical=\(mutation.canonicalMediaID) -> applied")
                } catch {
                    try await WatchMutationDeliveryAuthorization.check()
                    FanoutDiagnostics.emit("drain.mal canonical=\(mutation.canonicalMediaID) -> THROW(\(error)) -> still pending")
                }
            }
        }

        try await WatchMutationDeliveryAuthorization.check()
        FanoutDiagnostics.emit(FanoutDiagnostics.drainDoneLine(
            canonicalMediaID: mutation.canonicalMediaID,
            remainingTargets: mutation.targets.count,
            fullyApplied: mutation.isFullyApplied,
            traktPending: mutation.traktPending,
            simklPending: mutation.simklPending,
            anilistPending: mutation.anilistPending,
            malPending: mutation.malPending))
    }

    // MARK: - Housekeeping

    private func pruneExpired() {
        let cutoffTrakt = now().addingTimeInterval(-traktTTL)
        state.appliedTrakt = state.appliedTrakt.filter { $0.value >= cutoffTrakt }
        state.appliedSimkl = state.appliedSimkl.filter { $0.value >= cutoffTrakt }
        let activeWetrakrKeys = Set(liveWetrakrWatches.values.map(\.key))
            .union(state.pending.compactMap(\.wetrakrIdempotencyKey))
        state.appliedWetrakr = state.appliedWetrakr.filter {
            $0.value >= cutoffTrakt || activeWetrakrKeys.contains($0.key)
        }
        state.appliedAniList = state.appliedAniList.filter { $0.value >= cutoffTrakt }
        state.appliedMAL = state.appliedMAL.filter { $0.value >= cutoffTrakt }
        let cutoffClock = now().addingTimeInterval(-clockTTL)
        let activeKeys = Set(state.pending.map(\.coalesceKey))
        state.clock = state.clock.filter { $0.value >= cutoffClock || activeKeys.contains($0.key) }
        state.ownershipClocks = state.ownershipClocks.compactMapValues { clocks in
            let retained = clocks.filter { $0.capturedAt >= cutoffClock }
            return retained.isEmpty ? nil : retained
        }.merging(state.ownershipClocks.filter { activeKeys.contains($0.key) }) { _, active in active }
        let activeSourceKeys = Set(state.pending.flatMap {
            mutation in mutation.optimisticTargets.flatMap {
                [mutation.sourceClockKey(for: $0),
                 mutation.sourceClockKey(for: $0, includeAuthorization: false)].compactMap { $0 }
            }
        })
        state.sourceClocks = state.sourceClocks.filter {
            $0.value >= cutoffClock || activeSourceKeys.contains($0.key)
        }
        let cutoffRecency = now().addingTimeInterval(-resumeRecencyTTL)
        state.appliedRecency = state.appliedRecency.filter { $0.value.appliedAt >= cutoffRecency }
    }

    @discardableResult
    private func persist() -> Bool {
        do {
            try store.save(state)
            return true
        } catch {
            onPersistenceFailure()
            return false
        }
    }
}
