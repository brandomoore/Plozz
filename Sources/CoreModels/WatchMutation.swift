import Foundation

public struct WatchMutationTarget: Codable, Hashable, Sendable {
    public var accountID: String
    public var itemID: String
    public var providerKind: ProviderKind?

    public init(accountID: String, itemID: String, providerKind: ProviderKind? = nil) {
        self.accountID = accountID
        self.itemID = itemID
        self.providerKind = providerKind
    }

    public var id: String { "\(accountID):\(itemID)" }
}

/// Keep the origin outside the target list because retries still need its series identity after the
/// origin write succeeds.
public struct EpisodeOrigin: Codable, Hashable, Sendable {
    public var accountID: String
    public var itemID: String

    public init(accountID: String, itemID: String) {
        self.accountID = accountID
        self.itemID = itemID
    }
}

public struct TraktScrobbleIntent: Codable, Hashable, Sendable {
    /// Nil denotes a legacy outbox or adapter. An empty map authorizes no destinations, even
    /// after a restart or re-enable.
    package var trackerAdmissions: [String: String]?
    public var kind: MediaItemKind
    public var title: String?  // l10n:content — media title
    public var seriesTitle: String?  // l10n:content — media title
    public var year: Int?
    public var seasonNumber: Int?
    public var episodeNumber: Int?
    public var episodeNumberEnd: Int?
    public var episodeOrdering: EpisodeOrdering?
    public var providerIDs: [String: String]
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

public struct WatchMutation: Codable, Hashable, Sendable, Identifiable {
    @TaskLocal package static var trackerOnlyAtCapture = false
    public var id: UUID
    public private(set) var authorization: WatchMutationAuthorization?
    public private(set) var serverScope: WatchMutationServerScope?
    public var capturedAt: Date
    public var canonicalMediaID: String
    public var seasonNumber: Int?
    public var episodeNumber: Int?

    public var resumePosition: TimeInterval?
    public var played: Bool?
    public var clearResume: Bool
    public var isExplicitReset: Bool
    public var observedLastPlayedAt: [String: Date]

    public struct PlaybackObservation: Equatable, Sendable {
        let capturedAt: Date
        let lastPlayedByTarget: [String: Date]

        /// A server clock can run ahead of the device. Only playback newer than what the
        /// viewer saw when choosing the action supersedes it.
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

    public var targets: [WatchMutationTarget]

    package mutating func discardSourceDelivery() {
        targets.removeAll()
        expansionPending = false
        targetRetries.removeAll()
    }

    struct TargetRetry: Codable, Hashable, Sendable {
        var failures: Int
        var notBefore: Date
    }
    var targetRetries: [String: TargetRetry] = [:]
    public var optimisticTargets: [WatchMutationTarget]
    public var supersededTargetIDs: Set<String> = []
    public var effectiveOptimisticTargets: [WatchMutationTarget] {
        guard !supersededTargetIDs.isEmpty else { return optimisticTargets }
        return optimisticTargets.filter { !supersededTargetIDs.contains($0.id) }
    }
    public var trakt: TraktScrobbleIntent?
    public var traktProgress: TraktScrobbleIntent?
    public var trackerEdits: [TrackerHistoryEdit] = []
    public var traktPending: Bool
    public var simklPending: Bool
    public var wetrakrPending: Bool
    public var wetrakrAccountIdentity: String?
    public var wetrakrCapturedAt: Date?
    public var wetrakrIdempotencyKey: String?
    public var anilistPending: Bool
    public var malPending: Bool
    public var attempts: Int

    public var episodeOrigin: EpisodeOrigin?
    public var expansionPending: Bool
    /// Plex updates last viewed on every progress write. Skip already applied targets when
    /// retrying expansion or old titles move to the front of Continue Watching.
    public var appliedTargetIDs: Set<String>
    public var expansionStartedAt: Date?

    public var identities: [MediaIdentity]

    /// TMDb and TVDb can assign the same number to a movie and a series. Scope lookups by kind
    /// to avoid marking the wrong title watched.
    public var kind: MediaItemKind?

    /// Servers can tag different movies with the same external ID. Retain the title and year to
    /// catch those collisions when the queue drains.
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

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Only a missing key denotes an unguarded intent. Treating an explicit null as
        // missing would bypass authorization.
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
            try container.encode(
                SourceGuardedIdentity(
                    version: 3, value: id, serverScope: serverScope?.persistenceKey,
                    requirement: authorization?.id, rejectedSourceIDs: rejectedSourceIDs
                ), forKey: .id
            )
            try container.encodeIfPresent(serverScope, forKey: .serverScope)
            try container.encodeIfPresent(authorization, forKey: .authorization)
        } else if let serverScope {
            // Older readers ignore unknown optional fields. The ID envelope must fail
            // decoding for both scalar and v1 readers so neither can bypass the
            // server-user restriction.
            try container.encode(
                ServerScopedIdentity(
                    version: 2, value: id, serverScope: serverScope.persistenceKey,
                    requirement: authorization?.id
                ), forKey: .id
            )
            try container.encode(serverScope, forKey: .serverScope)
            try container.encodeIfPresent(authorization, forKey: .authorization)
        } else if let authorization {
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

    public func bindingServerScope(_ scope: WatchMutationServerScope) -> WatchMutation {
        guard serverScope == nil else { return self }
        var result = self
        result.serverScope = scope
        return result
    }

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

    public func requiringAuthorization<Owner: AnyObject & Sendable>(
        owner: Owner,
        _ validator: @escaping @Sendable (Owner) async -> Bool
    ) -> WatchMutation {
        requiringAuthorization { [weak owner] in
            guard let owner else { return false }
            return await validator(owner)
        }
    }

    public func traktIdempotencyKey(dayBucket: String) -> String {
        "\(titleCoalesceKey)|\(dayBucket)"
    }

    public var isFullyApplied: Bool {
        targets.isEmpty && !traktPending && traktProgress == nil && trackerEdits.isEmpty
            && !simklPending && !wetrakrPending && !anilistPending && !malPending && !expansionPending
    }

    // MARK: - Canonical id

    /// For episodes, supply the series title, not the episode title. The coalescing key adds
    /// season and episode numbers, which can repeat across shows.
    public static func canonicalMediaID(
        providerIDs: [String: String],
        title: String? = nil,  // l10n:content — media title used only for identity hashing
        year: Int? = nil,
        kind: MediaItemKind? = nil,
        fallback: String
    ) -> String {
        for (key, value) in providerIDs where key.lowercased() == "trakt" {
            let v = value.trimmingCharacters(in: .whitespaces)
            if !v.isEmpty { return "trakt:\(v.lowercased())" }
        }
        for entry in MediaItemIdentity.strongExternalNamespaces {
            if let value = providerIDs.providerID(entry.namespace)?.trimmingCharacters(in: .whitespaces),
               !value.isEmpty {
                return "\(entry.canonical):\(value.lowercased())"
            }
        }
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

    public static func dayBucket(for date: Date, calendar: Calendar = .iso8601UTC) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

public extension Calendar {
    static var iso8601UTC: Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }
}
