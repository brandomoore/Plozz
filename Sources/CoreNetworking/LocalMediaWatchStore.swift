import Foundation
import CoreModels

public actor LocalMediaWatchStore {
    public struct Record: Codable, Sendable, Equatable {
        public var position: TimeInterval
        public var played: Bool
        public var updatedAt: Date
        public var duration: TimeInterval?
        /// Without a file revision, duration is for display only and cannot establish a
        /// measurement for the current file.
        public var measuredFileRevision: String?
        public var dismissedAt: Date?

        public var isDismissedFromContinueWatching: Bool {
            guard let dismissedAt else { return false }
            return dismissedAt >= updatedAt
        }

        public init(
            position: TimeInterval,
            played: Bool,
            updatedAt: Date,
            duration: TimeInterval? = nil,
            dismissedAt: Date? = nil,
            measuredFileRevision: String? = nil
        ) {
            self.position = position
            self.played = played
            self.updatedAt = updatedAt
            self.duration = duration
            self.dismissedAt = dismissedAt
            self.measuredFileRevision = measuredFileRevision
        }
    }

    private struct PersistedState: DurableLocalStateValue {
        static let durableLocalStateSchemaID =
            "com.plozz.local-media-watch.v1"

        var records: [String: Record]
    }

    private static let maximumRecordCount = 2_000
    private static let persistenceLock = NSLock()
    private let durableStore: DurableLocalStateStore?
    private let durableKey: DurableLocalStateKey?
    private let refreshOnAccess: Bool
    private var records: [String: Record]?
    private var loadFailed = false
    private var saveFailed = false

    public init(
        localMediaContext: LocalMediaContext,
        durableStore: DurableLocalStateStore? = nil,
        recordID: String = "state",
        refreshOnAccess: Bool = false
    ) {
        self.durableStore = durableStore
        self.refreshOnAccess = refreshOnAccess
        do {
            self.durableKey = try DurableLocalStateKey(
                collection: .localMediaWatch,
                scope: .source(
                    profileID: localMediaContext.profileID,
                    sourceID: localMediaContext.accountID
                ),
                recordID: recordID
            )
        } catch {
            self.durableKey = nil
            PlozzLog.playback.error(
                "Durable share watch address invalid; using memory only"
            )
        }

    }

    @available(
        *,
        deprecated,
        message: "Inject DurableLocalStateStore; file-backed watch state is retired"
    )
    public init(accountKey: String, directory: URL? = nil) {
        self.init(
            localMediaContext: LocalMediaContext(
                accountID: accountKey,
                profileID: ProfileStore.defaultProfileID,
                profileNamespace: nil
            ),
            durableStore: nil
        )
    }

    public init(
        accountKey: String,
        durableStore: DurableLocalStateStore,
        profileID: String = ProfileStore.defaultProfileID
    ) {
        self.init(
            localMediaContext: LocalMediaContext(
                accountID: accountKey,
                profileID: profileID,
                profileNamespace: nil
            ),
            durableStore: durableStore
        )
    }

    // MARK: - Reads

    public func record(for itemID: String) -> Record? {
        loaded()[itemID]
    }

    public func recordsSnapshot() -> [String: Record] {
        loaded()
    }

    package func confirmedRecordsSnapshot() throws -> [String: Record] {
        let snapshot = loaded()
        guard !loadFailed, !saveFailed, durableStore != nil, durableKey != nil else {
            throw DurableLocalStateError.storageUnavailable
        }
        return snapshot
    }

    public func records<S: Sequence>(for itemIDs: S) -> [String: Record] where S.Element == String {
        let all = loaded()
        var result: [String: Record] = [:]
        for id in itemIDs {
            if let record = all[id] { result[id] = record }
        }
        return result
    }

    public func resumable(limit: Int) -> [(itemID: String, record: Record)] {
        guard limit > 0 else { return [] }
        let entries = loaded()
            .filter { !$0.value.played && $0.value.position > 1 }
            .sorted { $0.value.updatedAt > $1.value.updatedAt }
            .prefix(limit)
        return entries.map { (itemID: $0.key, record: $0.value) }
    }

    // MARK: - Writes

    public func setResume(
        _ seconds: TimeInterval, itemID: String, capturedAt: Date, duration: TimeInterval? = nil,
        measuredFileRevision: String? = nil
    ) {
        Self.persistenceLock.withLock {
            var all = loaded()
            if let existing = all[itemID], capturedAt < existing.updatedAt { return }
            let position = max(0, seconds)
            let played = position > 1 ? false : (all[itemID]?.played ?? false)
            let newDuration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            all[itemID] = Record(
                position: position,
                played: played,
                updatedAt: capturedAt,
                duration: newDuration ?? all[itemID]?.duration,
                dismissedAt: all[itemID]?.dismissedAt,
                measuredFileRevision: newDuration == nil ? all[itemID]?.measuredFileRevision : measuredFileRevision
            )
            persist(all)
        }
    }

    public func dismissFromContinueWatching(itemID: String, at date: Date = Date()) {
        Self.persistenceLock.withLock {
            var all = loaded()
            var record = all[itemID] ?? Record(position: 0, played: false, updatedAt: .distantPast)
            record.dismissedAt = date
            all[itemID] = record
            persist(all)
        }
    }

    public func setPlayed(_ played: Bool, itemID: String, capturedAt: Date) {
        setPlayed(played, itemIDs: [itemID], capturedAt: capturedAt)
    }

    public func setPlayed(_ played: Bool, itemIDs: [String], capturedAt: Date) {
        Self.persistenceLock.withLock {
            var all = loaded()
            var changed = false
            for itemID in itemIDs {
                if let existing = all[itemID], capturedAt < existing.updatedAt { continue }
                all[itemID] = Record(
                    position: 0, played: played, updatedAt: capturedAt, duration: all[itemID]?.duration,
                    measuredFileRevision: all[itemID]?.measuredFileRevision
                )
                changed = true
            }
            guard changed else { return }
            persist(all)
        }
    }

    // MARK: - Persistence

    private func loaded() -> [String: Record] {
        if let records, !refreshOnAccess || durableStore == nil || loadFailed { return records }
        guard let durableStore, let durableKey else {
            records = [:]
            return [:]
        }
        do {
            var loaded = try durableStore.load(
                PersistedState.self,
                for: durableKey
            )?.records ?? [:]
            // Credential refresh can leave two providers alive. Merge their cached and
            // persisted records before writing so newer playback survives.
            if refreshOnAccess, let records {
                for (id, cached) in records where loaded[id].map({ $0.updatedAt < cached.updatedAt }) ?? true {
                    loaded[id] = cached
                }
            }
            records = loaded
            return loaded
        } catch {
            loadFailed = true
            records = [:]
            PlozzLog.playback.error(
                "Durable share watch state unavailable; refusing to overwrite it"
            )
            return [:]
        }
    }

    private func persist(_ all: [String: Record]) {
        let bounded = Self.boundedRecords(
            all,
            maximumPayloadBytes: durableStore?.maximumPayloadBytes
        )
        records = bounded
        guard !loadFailed else {
            PlozzLog.playback.error(
                "Durable share watch write blocked after load failure"
            )
            return
        }
        guard let durableStore, let durableKey else { return }
        do {
            try durableStore.save(
                PersistedState(records: bounded),
                for: durableKey
            )
            saveFailed = false
            PlozzLog.playback.info(
                "Durable share watch state wrote \(bounded.count) record(s)"
            )
        } catch {
            saveFailed = true
            PlozzLog.playback.error(
                "Durable share watch state write failed"
            )
        }
    }

    private static func boundedRecords(
        _ all: [String: Record],
        maximumPayloadBytes: Int?
    ) -> [String: Record] {
        let ordered = all.sorted {
            $0.value.updatedAt > $1.value.updatedAt
        }
        let countLimit = min(maximumRecordCount, ordered.count)
        guard let maximumPayloadBytes else {
            return Dictionary(
                uniqueKeysWithValues: ordered.prefix(countLimit).map {
                    ($0.key, $0.value)
                }
            )
        }

        let byteBudget = max(1, maximumPayloadBytes - 1_024)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var lower = 0
        var upper = countLimit
        var best: [String: Record] = [:]
        while lower <= upper {
            let midpoint = lower + (upper - lower) / 2
            let candidate = Dictionary(
                uniqueKeysWithValues: ordered.prefix(midpoint).map {
                    ($0.key, $0.value)
                }
            )
            let size = (try? encoder.encode(
                PersistedState(records: candidate)
            ).count) ?? Int.max
            if size <= byteBudget {
                best = candidate
                lower = midpoint + 1
            } else {
                upper = midpoint - 1
            }
        }
        return best
    }
}
