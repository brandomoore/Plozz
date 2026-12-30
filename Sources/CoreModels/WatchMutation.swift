import Foundation

/// One server's copy that a watch-state mutation must converge — the minimal,
/// **persistable** addressing a ``WatchStateReconciler`` needs to write to a
/// server long after the originating screen/player is gone. A flattened subset of
/// ``MediaSourceRef`` (no versions / display fields) so the outbox file stays small
/// and stable across app versions.
public struct WatchMutationTarget: Codable, Hashable, Sendable {
    /// The owning `Account.id`.
    public var accountID: String
    /// This server's local id for the title (Jellyfin item id / Plex ratingKey).
    public var itemID: String
    /// The backend kind, for diagnostics / future per-backend routing. Optional
    /// because not every enqueue site knows it.
    public var providerKind: ProviderKind?

    public init(accountID: String, itemID: String, providerKind: ProviderKind? = nil) {
        self.accountID = accountID
        self.itemID = itemID
        self.providerKind = providerKind
    }

    /// Stable identity for de-duplicating targets within a mutation.
    public var id: String { "\(accountID):\(itemID)" }
}

/// The origin server's address for an episode mutation — the seed a
/// ``WatchStateReconciler`` uses to (re)discover the episode's series identity and
/// fan the watch out to the **same** episode on every other server hosting the
/// series. Persisted independently of ``WatchMutation/targets`` so a retry can
/// still resolve twins *after* the origin target has already been written and
/// removed from the queue.
public struct EpisodeOrigin: Codable, Hashable, Sendable {
    /// The origin `Account.id` the episode played from.
    public var accountID: String
    /// That server's own id for the played episode.
    public var itemID: String

    public init(accountID: String, itemID: String) {
        self.accountID = accountID
        self.itemID = itemID
    }
}

/// A durable, self-contained description of a Trakt scrobble to perform — kept
/// neutral (no `TraktService` types) so it can live in the outbox file and be
/// replayed at launch by whatever scrobbler the app wires in.
public struct TraktScrobbleIntent: Codable, Hashable, Sendable {
    /// nil only for pre-activation outboxes/legacy adapters. An empty map
    /// explicitly admits no destinations, including after restart or re-enable.
    package var trackerAdmissions: [String: String]?
    public var kind: MediaItemKind
    public var title: String?  // l10n:content — media title
    /// Series title for display and adapters that accept title metadata.
    public var seriesTitle: String?  // l10n:content — media title
    public var year: Int?
    public var seasonNumber: Int?
    public var episodeNumber: Int?
    public var episodeNumberEnd: Int?
    public var episodeOrdering: EpisodeOrdering?
    /// External ids (imdb/tmdb/tvdb/trakt, mixed casing tolerated downstream).
    public var providerIDs: [String: String]
    /// Watched percent at the scrobble (0...100).
    public var progress: Double

    public init(
        kind: MediaItemKind,
        title: String?,  // l10n:content — media title
        seriesTitle: String? = nil,
        year: Int?,
        seasonNumber: Int?,
        episodeNumber: Int?,
        episodeNumberEnd: Int? = nil,
        episodeOrdering: EpisodeOrdering? = nil,
        providerIDs: [String: String],
        progress: Double
    ) {
        self.kind = kind
        self.title = title
        self.seriesTitle = seriesTitle
        self.year = year
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.episodeNumberEnd = episodeNumberEnd
        self.episodeOrdering = episodeOrdering
        self.providerIDs = providerIDs
        self.progress = progress
    }

    package func withCapturedAdmissions<T>(_ deliver: () async throws -> T) async rethrows -> T {
        try await TrackerActivationStore.$capturedAdmissions.withValue(trackerAdmissions, operation: deliver)
    }
}

/// An explicit edit is not a playback sample. Only user actions may carry it;
/// server history imports and ordinary playback convergence never create one.
public struct TrackerHistoryEdit: Codable, Hashable, Sendable {
    public let receiptID: UUID?
    public let trackerID: String
    public let admission: String
    public let watched: Bool
    public let capturedAt: Date
    public let item: TraktScrobbleIntent
    var retryAt: Date?

    public init(trackerID: String, admission: String, watched: Bool, capturedAt: Date, item: TraktScrobbleIntent,
                receiptID: UUID? = nil) {
        self.receiptID = receiptID
        self.trackerID = trackerID
        self.admission = admission
        self.watched = watched
        self.capturedAt = capturedAt
        self.item = item
    }

    func supersedes(_ delivery: TrackerPlaybackDelivery) -> Bool {
        let sample = delivery.sample
        guard delivery.trackerID == trackerID, delivery.connectionID == admission,
              sample.capturedAt <= capturedAt, sample.kind == item.kind else { return false }
        if sample.kind == .episode {
            guard sample.season == item.seasonNumber, sample.episode == item.episodeNumber else { return false }
        }
        let keys: [ProviderIDNamespace] = sample.kind == .movie
            ? [.tmdb, .imdb, .tvdb] : [.seriesTmdb, .seriesImdb, .seriesTvdb, .tmdb, .tvdb]
        var matched = false
        for key in keys {
            guard let lhs = sample.providerIDs.providerID(key), let rhs = item.providerIDs.providerID(key) else { continue }
            guard lhs == rhs else { return false }
            matched = true
        }
        return matched
    }
}

/// A single watch-state INTENT, persisted to disk **before** the network call so a
/// watch is never silently lost when a server is asleep / the app is offline / the
/// app is killed mid-write.
///
/// One mutation expresses the desired convergent state for *one title* across the
/// servers that hold it (`targets`): an optional resume position to write and/or an
/// optional played flag, plus an optional one-shot Trakt mirror. The reconciler
/// drains it best-effort and idempotently — applying it twice is harmless.
public struct WatchMutation: Codable, Hashable, Sendable, Identifiable {
    /// Broadcast completion crosses asynchronous authorization before the shell
    /// can create its durable mutation. Do not lose the event's capture policy.
    @TaskLocal package static var trackerOnlyAtCapture = false
    public var id: UUID
    public private(set) var authorization: WatchMutationAuthorization?
    public private(set) var serverScope: WatchMutationServerScope?
    /// When the user's action actually happened (NOT when it is sent). The basis
    /// for stale-write suppression: a queued write older than what has already been
    /// accepted for this title is dropped so a late offline write can't rewind state.
    public var capturedAt: Date
    /// Cross-server canonical id (`trakt:`/`imdb:`/`tmdb:`/`tvdb:` …) used to coalesce
    /// and order mutations for the same title across servers and relaunches.
    public var canonicalMediaID: String
    public var seasonNumber: Int?
    public var episodeNumber: Int?

    /// Desired resume position (seconds) to converge on every target, or `nil` to
    /// leave resume untouched.
    public var resumePosition: TimeInterval?
    /// Desired played flag to converge on every target, or `nil` to leave it.
    public var played: Bool?
    /// When `true`, clear the resume point everywhere, including when explicitly
    /// marking a title unwatched to reset it to unstarted.
    /// With no `played` flag or `resumePosition`, this instead represents the
    /// user's explicit "Remove from Continue Watching" action.
    public var clearResume: Bool
    /// A menu reset, rather than a normal player completion. Persisted so a
    /// deferred first delivery can check for newer playback without adding a
    /// metadata read to every successful playback stop.
    public var isExplicitReset: Bool
    /// Server playback timestamps already visible when the user requested a reset,
    /// keyed by target id. Server clocks can run ahead of `capturedAt`.
    public var observedLastPlayedAt: [String: Date]

    public struct PlaybackObservation: Equatable, Sendable {
        let capturedAt: Date
        let lastPlayedByTarget: [String: Date]

        /// A server clock can be ahead of the device. Only playback beyond what
        /// the user had already seen when choosing the action supersedes it.
        public func includes(_ item: MediaItem) -> Bool {
            let lastPlayed = item.lastPlayedAt ?? .distantPast
            if lastPlayed <= capturedAt { return true }
            if item.sources.isEmpty {
                guard let account = item.sourceAccountID else { return false }
                return lastPlayed <= (lastPlayedByTarget["\(account):\(item.id)"] ?? .distantPast)
            }
            var latest = capturedAt
            for source in item.sources {
                guard let date = source.lastPlayedAt else { continue }
                guard date <= max(capturedAt, lastPlayedByTarget[source.id] ?? .distantPast) else { return false }
                latest = max(latest, date)
            }
            return lastPlayed <= latest
        }
    }

    public var playbackObservation: PlaybackObservation {
        .init(capturedAt: capturedAt, lastPlayedByTarget: observedLastPlayedAt)
    }

    /// Servers still needing this write. The reconciler removes a target as it
    /// succeeds, so a partial fan-out resumes exactly where it left off.
    public var targets: [WatchMutationTarget]

    /// Keep source identity for tracker matching, but never expand or deliver
    /// this intent to a media server (including a share's local watch store).
    package mutating func discardSourceDelivery() {
        targets.removeAll()
        expansionPending = false
        targetRetries.removeAll()
    }

    struct TargetRetry: Codable, Hashable, Sendable {
        var failures: Int
        var notBefore: Date
    }
    /// A failed destination stays queued without retrying on every index publication.
    var targetRetries: [String: TargetRetry] = [:]
    /// Every server copy this intent has targeted, retained after successful writes
    /// are removed from ``targets``. UI replay uses this immutable history so a
    /// partially drained offline mutation still matches already-written copies.
    public var optimisticTargets: [WatchMutationTarget]
    /// Keep target history for identity/tracker recovery while excluding copies
    /// whose newer server playback has superseded this intent from UI replay.
    public var supersededTargetIDs: Set<String> = []
    public var effectiveOptimisticTargets: [WatchMutationTarget] {
        guard !supersededTargetIDs.isEmpty else { return optimisticTargets }
        return optimisticTargets.filter { !supersededTargetIDs.contains($0.id) }
    }
    /// Optional durable Trakt mirror, drained once (idempotency-keyed).
    public var trakt: TraktScrobbleIntent?
    /// Pending partial playback for Trakt only; separate from completed-watch
    /// mirrors so it cannot mark an episode watched on another tracker.
    public var traktProgress: TraktScrobbleIntent?
    public var trackerEdits: [TrackerHistoryEdit] = []
    /// Whether the Trakt mirror still needs writing (cleared on success).
    public var traktPending: Bool
    /// Whether the Simkl mirror still needs writing (cleared on success).
    public var simklPending: Bool
    public var wetrakrPending: Bool
    public var wetrakrAccountIdentity: String?
    public var wetrakrCapturedAt: Date?
    /// Shared by completion checkpoints and the final stop of one viewing session.
    public var wetrakrIdempotencyKey: String?
    /// Pending AniList playback report; current list state may make it a no-op.
    public var anilistPending: Bool
    /// Pending MAL playback report; current list state may make it a no-op.
    public var malPending: Bool
    /// Retry counter for backoff / give-up diagnostics.
    public var attempts: Int

    /// For an **episode** mutation, the origin server's episode address, used to
    /// resolve the series identity and expand ``targets`` to the same episode on
    /// every other server hosting the series. `nil` for movies and for episode
    /// mutations enqueued before this capability existed.
    public var episodeOrigin: EpisodeOrigin?
    /// Whether cross-server **twin targets** still need resolving for this episode.
    /// Set when an episode mutation is created; cleared once a drain conclusively
    /// expands the targets (every other server probed, none left inconclusive), or
    /// once the reconciler's retry window runs out from ``expansionStartedAt``.
    /// While `true` the mutation is never considered fully applied, so a drain that
    /// couldn't reach an asleep twin server retries later. Always `false` for
    /// non-episode mutations, so movie / single-target convergence is unaffected.
    public var expansionPending: Bool
    /// Ids of the targets this intent has already been written to.
    ///
    /// While expansion is inconclusive it re-runs on every drain, and it returns
    /// the twins it already found alongside any new ones. Without this record each
    /// retry wrote them again, which is not the harmless no-op it looks like: Plex
    /// stamps "last viewed" on every progress write, so a replayed write floated a
    /// long-paused title to the front of Continue Watching, and a replayed "mark
    /// unwatched" un-watched its episode again. Coalescing clears it, because a
    /// newer desired state has to reach every copy.
    public var appliedTargetIDs: Set<String>
    /// When a drain first tried to expand this intent. The retry window runs from
    /// here rather than from ``capturedAt``, so a watch that sat offline for days
    /// still gets its full chance to reach the household's other servers.
    public var expansionStartedAt: Date?

    /// The played title's cross-server ``MediaIdentity`` set, persisted so a drain
    /// can re-resolve the **identity index**'s full server set for the title — even
    /// after relaunch — and fan a movie / series watch out to every server as the
    /// eager index warms (the index is built progressively at launch, so a title
    /// stopped before it finished must pick up the rest later). Empty for items
    /// with no strong identity (they can't index-match) and for mutations enqueued
    /// before this field existed. Reuses ``expansionPending`` as its keep-alive
    /// gate; the applier branches on `episodeOrigin != nil` (episode twins) vs
    /// these identities (movie / series index union).
    public var identities: [MediaIdentity]

    /// The played title's media **kind** (movie / series), persisted so the
    /// identity fan-out at drain time can scope the eager index lookup to the same
    /// kind. TMDb/TVDb reuse one integer id space across movies and series
    /// (movie 550 ≠ tv 550), so an unscoped union could fan a movie's watched-write
    /// out to a *series* on another server that merely shares the id. `nil` for
    /// mutations enqueued before this field existed — treated as "don't scope" so a
    /// legacy queued write keeps its prior (unscoped) behaviour rather than
    /// silently fanning out to nothing.
    public var kind: MediaItemKind?

    /// The played title's ``MediaItemIdentity/normalizedTitle(_:)`` + production
    /// year, persisted so the drain-time identity fan-out can split a bad shared
    /// external id apart (one server tagging two different movies with the same
    /// TMDb/IMDb id). Without an anchor the index union would fan a Scream 7 watch
    /// out to a mis-tagged Scream 6 on another server. `nil` for episodes, for
    /// titleless items, and for mutations enqueued before these fields existed —
    /// treated as "no title signal" so the union stays unguarded (prior behaviour)
    /// rather than dropping a queued write.
    public var anchorTitle: String?
    public var anchorYear: Int?
    public var rejectedSourceIDs: Set<String>

    public init(
        id: UUID = UUID(),
        capturedAt: Date,
        canonicalMediaID: String,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        resumePosition: TimeInterval? = nil,
        played: Bool? = nil,
        clearResume: Bool = false,
        targets: [WatchMutationTarget],
        trakt: TraktScrobbleIntent? = nil,
        traktProgress: TraktScrobbleIntent? = nil,
        attempts: Int = 0,
        episodeOrigin: EpisodeOrigin? = nil,
        expansionPending: Bool = false,
        identities: [MediaIdentity] = [],
        kind: MediaItemKind? = nil,
        anchorTitle: String? = nil,
        anchorYear: Int? = nil,
        simklPending: Bool? = nil,
        wetrakrPending: Bool? = nil,
        anilistPending: Bool? = nil,
        malPending: Bool? = nil,
        rejectedSourceIDs: Set<String> = [],
        observedLastPlayedAt: [String: Date] = [:],
        isExplicitReset: Bool = false
    ) {
        self.id = id
        self.authorization = nil
        self.serverScope = nil
        self.capturedAt = capturedAt
        self.canonicalMediaID = canonicalMediaID
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.resumePosition = resumePosition
        self.played = played
        self.clearResume = clearResume
        self.isExplicitReset = isExplicitReset
        self.observedLastPlayedAt = observedLastPlayedAt
        self.targets = targets
        self.optimisticTargets = targets
        self.trakt = trakt
        self.traktProgress = traktProgress
        self.traktPending = trakt != nil
        self.simklPending = simklPending ?? (trakt != nil)
        self.wetrakrPending = wetrakrPending ?? false
        self.wetrakrAccountIdentity = nil
        self.wetrakrCapturedAt = nil
        self.wetrakrIdempotencyKey = nil
        self.anilistPending = anilistPending ?? (trakt != nil)
        self.malPending = malPending ?? (trakt != nil)
        self.attempts = attempts
        self.episodeOrigin = episodeOrigin
        self.expansionPending = expansionPending
        self.appliedTargetIDs = []
        self.identities = identities
        self.kind = kind
        self.anchorTitle = anchorTitle
        self.anchorYear = anchorYear
        self.rejectedSourceIDs = rejectedSourceIDs
    }

    // MARK: - Codable (back-compatible)

    private enum CodingKeys: String, CodingKey {
        case id, capturedAt, canonicalMediaID, seasonNumber, episodeNumber
        case resumePosition, played, clearResume, targets, optimisticTargets, trakt, traktProgress, traktPending
        case simklPending, anilistPending, malPending, trackerEdit, trackerEdits
        case wetrakrPending, wetrakrAccountIdentity, wetrakrCapturedAt, wetrakrIdempotencyKey
        case attempts, targetRetries, episodeOrigin, expansionPending, appliedTargetIDs, expansionStartedAt, identities, kind
        case anchorTitle, anchorYear, authorization, serverScope, rejectedSourceIDs
        case observedLastPlayedAt, isExplicitReset, supersededTargetIDs
    }

    private struct AuthorizedIdentity: Codable {
        let version: Int
        let value: UUID
        let requirement: UUID
    }

    private struct ServerScopedIdentity: Codable {
        let version: Int
        let value: UUID
        let serverScope: String
        let requirement: UUID?
    }

    private struct SourceGuardedIdentity: Codable {
        let version: Int
        let value: UUID
        let serverScope: String?
        let requirement: UUID?
        let rejectedSourceIDs: Set<String>
    }

    /// Decodes tolerating outbox files written before `episodeOrigin` /
    /// `expansionPending` / `identities` / `kind` / `anchorTitle` / `anchorYear` /
    /// tracker pending flags existed (they decode to `nil` / `false` / `[]`), so an
    /// in-app upgrade never drops an ordinary queued watch. Guarded identities
    /// use a versioned envelope so older readers cannot discard their requirement.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Explicit null/malformed requirements must not downgrade a guarded intent.
        authorization = container.contains(.authorization)
            ? try container.decode(WatchMutationAuthorization.self, forKey: .authorization) : nil
        serverScope = container.contains(.serverScope)
            ? try container.decode(WatchMutationServerScope.self, forKey: .serverScope) : nil
        rejectedSourceIDs = try container.decodeIfPresent(Set<String>.self, forKey: .rejectedSourceIDs) ?? []
        if !rejectedSourceIDs.isEmpty {
            let identity = try container.decode(SourceGuardedIdentity.self, forKey: .id)
            guard identity.version == 3,
                  identity.serverScope == serverScope?.persistenceKey,
                  identity.requirement == authorization?.id,
                  identity.rejectedSourceIDs == rejectedSourceIDs else {
                throw DecodingError.dataCorruptedError(
                    forKey: .id, in: container, debugDescription: "Mismatched source rejection requirement"
                )
            }
            id = identity.value
        } else if let serverScope {
            let identity = try container.decode(ServerScopedIdentity.self, forKey: .id)
            guard identity.version == 2,
                  identity.serverScope == serverScope.persistenceKey,
                  identity.requirement == authorization?.id else {
                throw DecodingError.dataCorruptedError(
                    forKey: .id, in: container, debugDescription: "Mismatched server-user requirement"
                )
            }
            id = identity.value
        } else if let authorization {
            let identity = try container.decode(AuthorizedIdentity.self, forKey: .id)
            guard identity.version == 1, identity.requirement == authorization.id else {
                throw DecodingError.dataCorruptedError(
                    forKey: .id, in: container, debugDescription: "Mismatched authorization requirement"
                )
            }
            id = identity.value
        } else {
            id = try container.decode(UUID.self, forKey: .id)
        }
        capturedAt = try container.decode(Date.self, forKey: .capturedAt)
        canonicalMediaID = try container.decode(String.self, forKey: .canonicalMediaID)
        seasonNumber = try container.decodeIfPresent(Int.self, forKey: .seasonNumber)
        episodeNumber = try container.decodeIfPresent(Int.self, forKey: .episodeNumber)
        resumePosition = try container.decodeIfPresent(TimeInterval.self, forKey: .resumePosition)
        played = try container.decodeIfPresent(Bool.self, forKey: .played)
        clearResume = try container.decodeIfPresent(Bool.self, forKey: .clearResume) ?? false
        isExplicitReset = try container.decodeIfPresent(Bool.self, forKey: .isExplicitReset) ?? false
        supersededTargetIDs = try container.decodeIfPresent(Set<String>.self, forKey: .supersededTargetIDs) ?? []
        observedLastPlayedAt = try container.decodeIfPresent([String: Date].self, forKey: .observedLastPlayedAt) ?? [:]
        targets = try container.decodeIfPresent([WatchMutationTarget].self, forKey: .targets) ?? []
        optimisticTargets = try container.decodeIfPresent(
            [WatchMutationTarget].self,
            forKey: .optimisticTargets
        ) ?? targets
        trakt = try container.decodeIfPresent(TraktScrobbleIntent.self, forKey: .trakt)
        traktProgress = try container.decodeIfPresent(TraktScrobbleIntent.self, forKey: .traktProgress)
        if let edits = try container.decodeIfPresent([TrackerHistoryEdit].self, forKey: .trackerEdits) {
            trackerEdits = edits
        } else if let legacy = try container.decodeIfPresent(TrackerHistoryEdit.self, forKey: .trackerEdit) {
            trackerEdits = [legacy]
        }
        traktPending = try container.decodeIfPresent(Bool.self, forKey: .traktPending) ?? (trakt != nil)
        simklPending = try container.decodeIfPresent(Bool.self, forKey: .simklPending) ?? false
        wetrakrPending = try container.decodeIfPresent(Bool.self, forKey: .wetrakrPending) ?? false
        wetrakrAccountIdentity = try container.decodeIfPresent(String.self, forKey: .wetrakrAccountIdentity)
        wetrakrCapturedAt = try container.decodeIfPresent(Date.self, forKey: .wetrakrCapturedAt)
        wetrakrIdempotencyKey = try container.decodeIfPresent(String.self, forKey: .wetrakrIdempotencyKey)
        anilistPending = try container.decodeIfPresent(Bool.self, forKey: .anilistPending) ?? false
        malPending = try container.decodeIfPresent(Bool.self, forKey: .malPending) ?? false
        attempts = try container.decodeIfPresent(Int.self, forKey: .attempts) ?? 0
        targetRetries = try container.decodeIfPresent([String: TargetRetry].self, forKey: .targetRetries) ?? [:]
        episodeOrigin = try container.decodeIfPresent(EpisodeOrigin.self, forKey: .episodeOrigin)
        expansionPending = try container.decodeIfPresent(Bool.self, forKey: .expansionPending) ?? false
        // Queued before this record existed. Until then every drain re-expanded and
        // rewrote each twin it found, so the copies already reached hold this state;
        // treating them as unreached would make the upgrade replay them once more.
        appliedTargetIDs = try container.decodeIfPresent(Set<String>.self, forKey: .appliedTargetIDs)
            ?? Set(optimisticTargets.map(\.id)).subtracting(targets.map(\.id))
        expansionStartedAt = try container.decodeIfPresent(Date.self, forKey: .expansionStartedAt)
        identities = try container.decodeIfPresent([MediaIdentity].self, forKey: .identities) ?? []
        kind = try container.decodeIfPresent(MediaItemKind.self, forKey: .kind)
        anchorTitle = try container.decodeIfPresent(String.self, forKey: .anchorTitle)
        anchorYear = try container.decodeIfPresent(Int.self, forKey: .anchorYear)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if !rejectedSourceIDs.isEmpty {
            // Older readers must not replay this intent without its exclusions.
            try container.encode(
                SourceGuardedIdentity(
                    version: 3, value: id, serverScope: serverScope?.persistenceKey,
                    requirement: authorization?.id, rejectedSourceIDs: rejectedSourceIDs
                ), forKey: .id
            )
            try container.encodeIfPresent(serverScope, forKey: .serverScope)
            try container.encodeIfPresent(authorization, forKey: .authorization)
        } else if let serverScope {
            // Both legacy scalar IDs and the v1 authorization reader reject this
            // envelope rather than silently dropping its server-user requirement.
            try container.encode(
                ServerScopedIdentity(
                    version: 2, value: id, serverScope: serverScope.persistenceKey,
                    requirement: authorization?.id
                ), forKey: .id
            )
            try container.encode(serverScope, forKey: .serverScope)
            try container.encodeIfPresent(authorization, forKey: .authorization)
        } else if let authorization {
            // Older readers require a scalar UUID here. They must reject, not
            // replay a protected intent after ignoring an unknown optional key.
            try container.encode(
                AuthorizedIdentity(version: 1, value: id, requirement: authorization.id), forKey: .id
            )
            try container.encode(authorization, forKey: .authorization)
        } else {
            try container.encode(id, forKey: .id)
        }
        try container.encode(capturedAt, forKey: .capturedAt)
        try container.encode(canonicalMediaID, forKey: .canonicalMediaID)
        try container.encodeIfPresent(seasonNumber, forKey: .seasonNumber)
        try container.encodeIfPresent(episodeNumber, forKey: .episodeNumber)
        try container.encodeIfPresent(resumePosition, forKey: .resumePosition)
        try container.encodeIfPresent(played, forKey: .played)
        try container.encode(clearResume, forKey: .clearResume)
        try container.encode(isExplicitReset, forKey: .isExplicitReset)
        if !supersededTargetIDs.isEmpty {
            try container.encode(supersededTargetIDs, forKey: .supersededTargetIDs)
        }
        if !observedLastPlayedAt.isEmpty {
            try container.encode(observedLastPlayedAt, forKey: .observedLastPlayedAt)
        }
        try container.encode(targets, forKey: .targets)
        try container.encode(optimisticTargets, forKey: .optimisticTargets)
        try container.encodeIfPresent(trakt, forKey: .trakt)
        try container.encodeIfPresent(traktProgress, forKey: .traktProgress)
        if !trackerEdits.isEmpty { try container.encode(trackerEdits, forKey: .trackerEdits) }
        try container.encode(traktPending, forKey: .traktPending)
        try container.encode(simklPending, forKey: .simklPending)
        try container.encode(wetrakrPending, forKey: .wetrakrPending)
        try container.encodeIfPresent(wetrakrAccountIdentity, forKey: .wetrakrAccountIdentity)
        try container.encodeIfPresent(wetrakrCapturedAt, forKey: .wetrakrCapturedAt)
        try container.encodeIfPresent(wetrakrIdempotencyKey, forKey: .wetrakrIdempotencyKey)
        try container.encode(anilistPending, forKey: .anilistPending)
        try container.encode(malPending, forKey: .malPending)
        try container.encode(attempts, forKey: .attempts)
        if !targetRetries.isEmpty {
            try container.encode(targetRetries, forKey: .targetRetries)
        }
        try container.encodeIfPresent(episodeOrigin, forKey: .episodeOrigin)
        try container.encode(expansionPending, forKey: .expansionPending)
        try container.encode(appliedTargetIDs, forKey: .appliedTargetIDs)
        try container.encodeIfPresent(expansionStartedAt, forKey: .expansionStartedAt)
        try container.encode(identities, forKey: .identities)
        try container.encodeIfPresent(kind, forKey: .kind)
        try container.encodeIfPresent(anchorTitle, forKey: .anchorTitle)
        try container.encodeIfPresent(anchorYear, forKey: .anchorYear)
        if !rejectedSourceIDs.isEmpty {
            try container.encode(rejectedSourceIDs, forKey: .rejectedSourceIDs)
        }
    }

    /// Title-level key used to COALESCE queued mutations (latest wins, targets
    /// unioned) and to key the stale-write clock within the originating server-user
    /// scope. Different Home users must not supersede one another. Legacy unscoped
    /// keys are unchanged; consent-guarded intents add their own requirement domain.
    ///
    /// Scoped by media **kind**: TMDb/TVDb reuse one integer id space across movies
    /// and series (movie 550 ≠ tv 550), so an unscoped key would collapse a movie's
    /// and a series' write into one entry and cross-apply watched state — the same
    /// kind scoping the merger applies (``KindScopedIdentity``). A legacy mutation
    /// with no persisted `kind` uses a stable `?` token so it keeps coalescing with
    /// its own kind rather than silently splitting mid-flight.
    public var coalesceKey: String {
        guard let authorization else { return serverTitleCoalesceKey }
        return "@authorized:\(authorization.id.uuidString)|\(serverTitleCoalesceKey)"
    }

    var serverTitleCoalesceKey: String {
        guard let serverScope else { return titleCoalesceKey }
        return "@server:\(serverScope.persistenceKey)|\(titleCoalesceKey)"
    }

    var titleCoalesceKey: String {
        "\(kind?.rawValue ?? "?")|\(canonicalMediaID)|s\(seasonNumber.map(String.init) ?? "-")|e\(episodeNumber.map(String.init) ?? "-")"
    }

    func sourceClockKey(for target: WatchMutationTarget? = nil, includeAuthorization: Bool = true) -> String? {
        guard let origin = target ?? optimisticTargets.first else { return nil }
        let fields = [
            serverScope?.persistenceKey ?? "",
            includeAuthorization ? authorization?.id.uuidString ?? "" : "",
            origin.accountID, origin.itemID, kind?.rawValue ?? "?",
            seasonNumber.map(String.init) ?? "-", episodeNumber.map(String.init) ?? "-"
        ]
        return fields.map { "\($0.utf8.count):\($0)" }.joined()
    }

    /// Capture at intent/session creation. Later enqueue paths cannot replace an
    /// existing viewer with whichever one happens to be visible now.
    public func bindingServerScope(_ scope: WatchMutationServerScope) -> WatchMutation {
        guard serverScope == nil else { return self }
        var result = self
        result.serverScope = scope
        return result
    }

    /// Tag before handing the value to any asynchronous enqueue path. No global
    /// registry is needed; the pending value owns the validator until retirement.
    /// Capture profile/account owners weakly to avoid retaining their outbox.
    public func requiringAuthorization(
        _ validator: @escaping @Sendable () async -> Bool
    ) -> WatchMutation {
        var result = self
        let previous = authorization
        result.authorization = WatchMutationAuthorization(
            validator: {
                if let previous, !(await previous.allows()) { return false }
                return await validator()
            },
            sourcePrecondition: { provider, target in
                try await previous?.requireSourcePrecondition(provider: provider, target: target)
            }
        )
        return result
    }

    public func requiringAuthorization<Owner: AnyObject & Sendable>(
        owner: Owner,
        sourcePrecondition: @escaping @Sendable (Owner, any MediaProvider, WatchMutationTarget) async throws -> Void,
        validator: @escaping @Sendable (Owner) async -> Bool
    ) -> WatchMutation {
        var result = self
        let previous = authorization
        result.authorization = WatchMutationAuthorization(
            validator: { [weak owner] in
                guard let owner else { return false }
                if let previous, !(await previous.allows()) { return false }
                return await validator(owner)
            },
            sourcePrecondition: { [weak owner] provider, target in
                guard let owner else { throw WatchMutationAuthorizationError.denied }
                try await previous?.requireSourcePrecondition(provider: provider, target: target)
                try await sourcePrecondition(owner, provider, target)
            }
        )
        return result
    }

    /// Keeps an application/reconciler owner weakly, avoiding an outbox → grant
    /// → owner → outbox cycle. Read that owner through the closure argument.
    public func requiringAuthorization<Owner: AnyObject & Sendable>(
        owner: Owner,
        _ validator: @escaping @Sendable (Owner) async -> Bool
    ) -> WatchMutation {
        requiringAuthorization { [weak owner] in
            guard let owner else { return false }
            return await validator(owner)
        }
    }

    /// Durable Trakt idempotency key (`profile | canonicalMediaId | episode |
    /// day_bucket`) so our own replays across relaunch don't double-write history.
    /// `profile` is folded in by the reconciler (its store is profile-scoped) so it
    /// is omitted here.
    public func traktIdempotencyKey(dayBucket: String) -> String {
        // Tracker ownership remains per Plozz profile, not per server Home user.
        "\(titleCoalesceKey)|\(dayBucket)"
    }

    /// Whether every server target AND all tracker mirrors are done **and** no
    /// cross-server twin expansion is still owed — safe to prune.
    public var isFullyApplied: Bool {
        targets.isEmpty && !traktPending && traktProgress == nil && trackerEdits.isEmpty
            && !simklPending && !wetrakrPending && !anilistPending && !malPending && !expansionPending
    }

    // MARK: - Canonical id

    /// Derives a stable cross-server canonical id from a provider id map, preferring
    /// the most authoritative namespace. After Trakt (the watch-sync authority, which
    /// is not a merge namespace) this mirrors ``MediaItemIdentity/strongExternalNamespaces``
    /// **exactly** — same order, same alias resolution, same canonical tokens — so the
    /// outbox's notion of "same title across servers" matches the identity index. If
    /// they diverged, a mutation could fail to coalesce or fan out across servers the
    /// merger treats as one title (r6-canonical-weak).
    ///
    /// The **title fallback is kind-scoped** so it never coalesces two titles the
    /// merger would not have united (r8-canonicalid):
    ///  - `.movie` falls back to `title:slug:year` **only when a year is present**,
    ///    mirroring ``MediaItemIdentity/titleIdentity(for:)`` exactly (movies-only,
    ///    year-required). A year-less movie has no title identity in the merger, so a
    ///    bare `title:slug` here would collapse two *different* same-named movies that
    ///    were never merged, cross-applying watched state.
    ///  - `.episode` falls back to a `title:slug(:year)` keyed on the **series (parent)
    ///    title** the caller supplies. This is a deliberate outbox-coalescing behavior
    ///    (NOT a merge-identity mirror): the season/episode numbers on ``coalesceKey``
    ///    disambiguate within the series and the parent title disambiguates across
    ///    series, so the *same* episode reached through two servers with no external
    ///    ids still collapses into one write.
    ///  - Everything else (whole `.series`, `.season`, unknown/`nil` kind) gets **no**
    ///    title fallback — the merger has no title identity for these, so we must not
    ///    invent one. They use the per-item fallback (never coalesces across servers,
    ///    which is correct because they could not have merged across them either).
    public static func canonicalMediaID(
        providerIDs: [String: String],
        title: String? = nil,  // l10n:content — media title used only for identity hashing
        year: Int? = nil,
        kind: MediaItemKind? = nil,
        fallback: String
    ) -> String {
        // Trakt is the watch-sync authority and is NOT one of the merge identity's
        // external namespaces, so it stays the highest-priority canonical key.
        for (key, value) in providerIDs where key.lowercased() == "trakt" {
            let v = value.trimmingCharacters(in: .whitespaces)
            if !v.isEmpty { return "trakt:\(v.lowercased())" }
        }
        // Then mirror the merge identity's strong external namespaces via the same
        // alias-insensitive resolution (`providerID(_:)`), so `TheTvdb`, `TMDb ID`,
        // `myanimelist`, an AniList/MAL/AniDB/TVmaze-only anime series, etc. all
        // produce the same canonical id the merger keys on.
        for entry in MediaItemIdentity.strongExternalNamespaces {
            if let value = providerIDs.providerID(entry.namespace)?.trimmingCharacters(in: .whitespaces),
               !value.isEmpty {
                return "\(entry.canonical):\(value.lowercased())"
            }
        }
        // Kind-scoped title fallback (see doc above). Uses the SAME normalization as
        // the merge identity (accent-fold + punctuation-strip + whitespace-collapse)
        // so "Spider-Man" and "spider man" canonicalise identically.
        if let title {
            let slug = MediaItemIdentity.normalizedTitle(title)
            if !slug.isEmpty {
                switch kind {
                case .movie:
                    if let year { return "title:\(slug):\(year)" }
                case .episode:
                    return year.map { "title:\(slug):\($0)" } ?? "title:\(slug)"
                default:
                    break
                }
            }
        }
        return "local:\(fallback)"
    }

    /// Day bucket (UTC `yyyy-MM-dd`) for the Trakt idempotency key / TTL pruning.
    public static func dayBucket(for date: Date, calendar: Calendar = .iso8601UTC) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

public extension Calendar {
    /// ISO-8601 calendar pinned to UTC — deterministic day bucketing regardless of
    /// device timezone, so a watch near midnight buckets consistently.
    static var iso8601UTC: Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }
}
