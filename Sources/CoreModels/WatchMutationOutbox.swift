import Foundation

/// Plex stamps progress with server time and cannot backdate it. Keep both times so a late offline
/// write does not make an old play look recent.
public struct AppliedResumeRecord: Codable, Sendable, Equatable {
    public var capturedAt: Date
    public var appliedAt: Date
    public var serverScope: WatchMutationServerScope?

    public init(capturedAt: Date, appliedAt: Date, serverScope: WatchMutationServerScope? = nil) {
        self.capturedAt = capturedAt
        self.appliedAt = appliedAt
        self.serverScope = serverScope
    }
}

struct WatchOwnershipClock: Codable, Sendable, Equatable {
    var capturedAt: Date
    var identities: [MediaIdentity]
    var originID: String?
    var rejectedSourceIDs: Set<String>
    var kind: MediaItemKind?
    var title: String?
    var year: Int?

    func conflicts(with mutation: WatchMutation) -> Bool {
        if let originID, originID == mutation.optimisticTargets.first?.id { return false }
        return MediaItemIdentity.externalIdentitiesConflict(identities, mutation.identities)
            || MediaItemIdentity.titlesPlausiblyContradict(
                titleA: title ?? "", yearA: year, kindA: kind ?? .unknown,
                titleB: mutation.anchorTitle ?? "", yearB: mutation.anchorYear, kindB: mutation.kind ?? .unknown
            )
            || originID.map { mutation.rejectedSourceIDs.contains($0) } == true
            || mutation.optimisticTargets.first.map { rejectedSourceIDs.contains($0.id) } == true
    }
}

public struct WatchOutboxState: Codable, Sendable, Equatable {
    public var pending: [WatchMutation]
    public var trackerPlayback: [TrackerPlaybackDelivery]
    public var clock: [String: Date]
    var ownershipClocks: [String: [WatchOwnershipClock]]
    var sourceClocks: [String: Date]
    public var appliedTrakt: [String: Date]
    public var appliedSimkl: [String: Date]
    public var appliedWetrakr: [String: Date]
    public var appliedAniList: [String: Date]
    public var appliedMAL: [String: Date]
    public var appliedRecency: [String: AppliedResumeRecord]

    public init(
        pending: [WatchMutation] = [],
        trackerPlayback: [TrackerPlaybackDelivery] = [],
        clock: [String: Date] = [:],
        appliedTrakt: [String: Date] = [:],
        appliedSimkl: [String: Date] = [:],
        appliedWetrakr: [String: Date] = [:],
        appliedAniList: [String: Date] = [:],
        appliedMAL: [String: Date] = [:],
        appliedRecency: [String: AppliedResumeRecord] = [:]
    ) {
        self.pending = pending
        self.trackerPlayback = trackerPlayback
        self.clock = clock
        self.ownershipClocks = [:]
        self.sourceClocks = [:]
        self.appliedTrakt = appliedTrakt
        self.appliedSimkl = appliedSimkl
        self.appliedWetrakr = appliedWetrakr
        self.appliedAniList = appliedAniList
        self.appliedMAL = appliedMAL
        self.appliedRecency = appliedRecency
    }

    public static let empty = WatchOutboxState()

    // MARK: - Codable (back-compatible)

    private enum CodingKeys: String, CodingKey {
        case pending, clock, ownershipClocks, sourceClocks, appliedTrakt, appliedSimkl, appliedAniList, appliedMAL, appliedRecency
        case appliedWetrakr, trackerPlayback
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pending = try container.decodeIfPresent(
            [WatchMutation].self,
            forKey: .pending
        ) ?? []
        trackerPlayback = try container.decodeIfPresent([TrackerPlaybackDelivery].self, forKey: .trackerPlayback) ?? []
        clock = try container.decodeIfPresent(
            [String: Date].self,
            forKey: .clock
        ) ?? [:]
        ownershipClocks = try container.decodeIfPresent(
            [String: [WatchOwnershipClock]].self, forKey: .ownershipClocks
        ) ?? [:]
        sourceClocks = try container.decodeIfPresent([String: Date].self, forKey: .sourceClocks) ?? [:]
        appliedTrakt = try container.decodeIfPresent(
            [String: Date].self,
            forKey: .appliedTrakt
        ) ?? [:]
        appliedSimkl = try container.decodeIfPresent(
            [String: Date].self,
            forKey: .appliedSimkl
        ) ?? [:]
        appliedWetrakr = try container.decodeIfPresent([String: Date].self, forKey: .appliedWetrakr) ?? [:]
        appliedAniList = try container.decodeIfPresent(
            [String: Date].self,
            forKey: .appliedAniList
        ) ?? [:]
        appliedMAL = try container.decodeIfPresent(
            [String: Date].self,
            forKey: .appliedMAL
        ) ?? [:]
        appliedRecency = try container.decodeIfPresent(
            [String: AppliedResumeRecord].self,
            forKey: .appliedRecency
        ) ?? [:]
    }
}

extension WatchOutboxState: DurableLocalStateValue {
    public static let durableLocalStateSchemaID =
        "com.plozz.watch-outbox.v1"
}

/// A missing store starts empty, but a decode failure must block writes or the next save can erase
/// the existing queue.
public protocol WatchMutationStoring: Sendable {
    func load() -> WatchOutboxState
    func save(_ state: WatchOutboxState) throws
}

public final class InMemoryWatchMutationStore: WatchMutationStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var state: WatchOutboxState

    public init(_ state: WatchOutboxState = .empty) {
        self.state = state
    }

    public func load() -> WatchOutboxState {
        lock.lock(); defer { lock.unlock() }
        return state
    }

    public func save(_ state: WatchOutboxState) throws {
        lock.lock(); defer { lock.unlock() }
        self.state = state
    }
}

public final class DurableWatchMutationStore:
    WatchMutationStoring,
    @unchecked Sendable
{
    private struct Manifest: DurableLocalStateValue {
        static let durableLocalStateSchemaID =
            "com.plozz.watch-outbox-manifest.v1"

        let generation: String
        let chunkCount: Int
        let revision: UInt64
    }

    private struct Chunk: DurableLocalStateValue {
        static let durableLocalStateSchemaID =
            "com.plozz.watch-outbox-chunk.v1"

        let data: Data
    }

    private static let maximumChunkCount = 32
    private let store: DurableLocalStateStore
    private let scope: DurableLocalStateScope
    private let manifestKey: DurableLocalStateKey
    private let onLoadFailure: @Sendable () -> Void
    private let operationLock: NSLock
    private var loadFailed = false
    private var loadedRevision: UInt64?

    public init(
        store: DurableLocalStateStore,
        profileID: String,
        onLoadFailure: @escaping @Sendable () -> Void = {}
    ) throws {
        self.store = store
        self.onLoadFailure = onLoadFailure
        self.scope = .profile(profileID: profileID)
        self.operationLock = DurableWatchOutboxCoordination.shared.lock(
            for: profileID
        )
        self.manifestKey = try DurableLocalStateKey(
            collection: .watchOutbox,
            scope: self.scope,
            recordID: "manifest"
        )
    }

    public func load() -> WatchOutboxState {
        operationLock.lock()
        do {
            guard let manifest = try store.load(
                Manifest.self,
                for: manifestKey
            ) else {
                loadedRevision = nil
                operationLock.unlock()
                return .empty
            }
            guard (1...Self.maximumChunkCount).contains(
                manifest.chunkCount
            ), manifest.generation == "slot0"
                || manifest.generation == "slot1" else {
                throw DurableLocalStateError.malformedPayload
            }
            var encoded = Data()
            for index in 0..<manifest.chunkCount {
                guard let chunk = try store.load(
                    Chunk.self,
                    for: try chunkKey(
                        generation: manifest.generation,
                        index: index
                    )
                ) else {
                    throw DurableLocalStateError.malformedPayload
                }
                encoded.append(chunk.data)
            }
            do {
                let state = try JSONDecoder().decode(
                    WatchOutboxState.self,
                    from: encoded
                )
                loadedRevision = manifest.revision
                operationLock.unlock()
                return state
            } catch {
                throw DurableLocalStateError.malformedPayload
            }
        } catch {
            loadFailed = true
            operationLock.unlock()
            onLoadFailure()
            return .empty
        }
    }

    public func save(_ state: WatchOutboxState) throws {
        operationLock.lock()
        defer { operationLock.unlock() }
        guard !loadFailed else {
            throw DurableLocalStateError.malformedPayload
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(state)
        let chunkByteCount = max(
            1,
            min(128 * 1_024, store.maximumPayloadBytes * 45 / 100)
        )
        let chunks = stride(
            from: 0,
            to: max(1, encoded.count),
            by: chunkByteCount
        ).map { offset -> Data in
            guard !encoded.isEmpty else { return Data() }
            return encoded.subdata(
                in: offset..<min(offset + chunkByteCount, encoded.count)
            )
        }
        guard chunks.count <= Self.maximumChunkCount else {
            throw DurableLocalStateError.payloadTooLarge
        }

        let previous = try store.load(Manifest.self, for: manifestKey)
        guard previous?.revision == loadedRevision else {
            throw DurableLocalStateError.writeConflict
        }
        let generation = previous?.generation == "slot0"
            ? "slot1"
            : "slot0"
        let revision = (previous?.revision ?? 0) &+ 1
        for (index, data) in chunks.enumerated() {
            let key = try chunkKey(
                generation: generation,
                index: index
            )
            try store.save(Chunk(data: data), for: key)
        }
        try store.save(
            Manifest(
                generation: generation,
                chunkCount: chunks.count,
                revision: revision
            ),
            for: manifestKey
        )
        loadedRevision = revision
    }

    private func chunkKey(
        generation: String,
        index: Int
    ) throws -> DurableLocalStateKey {
        try DurableLocalStateKey(
            collection: .watchOutbox,
            scope: scope,
            recordID: "chunk.\(generation).\(index)"
        )
    }
}

private final class DurableWatchOutboxCoordination: @unchecked Sendable {
    static let shared = DurableWatchOutboxCoordination()

    private let lock = NSLock()
    private var profileLocks: [String: NSLock] = [:]

    func lock(for profileID: String) -> NSLock {
        lock.lock()
        defer { lock.unlock() }
        if let existing = profileLocks[profileID] {
            return existing
        }
        let created = NSLock()
        profileLocks[profileID] = created
        return created
    }
}
