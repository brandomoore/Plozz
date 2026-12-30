import Foundation
import Observation

public struct DroppedShowIdentity: Codable, Hashable, Sendable, Comparable {
    public let namespace: String
    public let value: String

    public init?(namespace: String, value: String) {
        let namespace = namespace.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !namespace.isEmpty, !value.isEmpty else { return nil }
        self.namespace = namespace
        self.value = value
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.namespace, lhs.value) < (rhs.namespace, rhs.value)
    }

    public var isSourceScoped: Bool { namespace.hasPrefix("source:") }

    static func source(accountID: String?, itemID: String?) -> Self? {
        guard let accountID, let itemID else { return nil }
        return Self(namespace: "source:\(accountID)", value: itemID)
    }

    static let keyPriority = [
        "tvdb", "tmdb", "imdb", "anilist", "myanimelist", "anidb", "tvmaze", "trakt", "simkl", "plex"
    ]

    public static func show(for item: MediaItem) -> [Self] {
        var result: [Self] = []
        switch item.kind {
        case .series:
            guard !item.isPersonalVideo else { return [] }
            for entry in MediaItemIdentity.strongExternalNamespaces {
                if let value = item.providerIDs.providerID(entry.namespace),
                   let identity = Self(namespace: entry.canonical, value: value) {
                    result.append(identity)
                }
            }
            if let guid = item.providerIDs["PlexGuid"], guid.lowercased().hasPrefix("plex://show/"),
               let identity = Self(namespace: "plex", value: guid) {
                result.append(identity)
            }
            result += item.sources.compactMap { source(accountID: $0.accountID, itemID: $0.itemID) }
            if let primary = source(accountID: item.sourceAccountID, itemID: item.id) { result.append(primary) }
        case .episode:
            for case let .external(namespace, value) in MediaItemIdentity.seriesIdentities(for: item) {
                if let identity = Self(namespace: namespace, value: value) { result.append(identity) }
            }
            if let primary = source(accountID: item.sourceAccountID, itemID: item.seriesID) { result.append(primary) }
        case .season:
            if let primary = source(accountID: item.sourceAccountID, itemID: item.seriesID) { result.append(primary) }
        default:
            return []
        }
        return Array(Set(result)).sorted()
    }

    static func key(for identities: [Self]) -> String? {
        let sorted = identities.sorted()
        for namespace in keyPriority {
            if let match = sorted.first(where: { $0.namespace == namespace }) {
                return "\(match.namespace):\(match.value)"
            }
        }
        return sorted.first.map { "\($0.namespace):\($0.value)" }
    }

    public static func sameShow(_ lhs: [Self], _ rhs: [Self]) -> Bool {
        !Set(lhs).isDisjoint(with: rhs) && !conflict(lhs, rhs)
    }

    static func conflict(_ lhs: [Self], _ rhs: [Self]) -> Bool {
        let left = Dictionary(grouping: lhs, by: \.namespace).mapValues { Set($0.map(\.value)) }
        let right = Dictionary(grouping: rhs, by: \.namespace).mapValues { Set($0.map(\.value)) }
        return left.contains { namespace, values in
            guard let other = right[namespace] else { return false }
            return values.isDisjoint(with: other)
        }
    }
}

/// Keep undrops as dated records so an older drop from another device or tracker cannot undo them.
public struct DroppedShowRecord: Codable, Hashable, Sendable, Identifiable {
    public var id: String { key }
    public let key: String
    public var identities: [DroppedShowIdentity]
    public var title: String  // l10n:content — media title (server/provider content)
    public var year: Int?
    public var isDropped: Bool
    public var changedAt: Date

    public init?(
        identities: [DroppedShowIdentity], title: String, year: Int?, isDropped: Bool, changedAt: Date
    ) {
        let identities = Array(Set(identities)).sorted()
        guard let key = DroppedShowIdentity.key(for: identities) else { return nil }
        self.key = key
        self.identities = identities
        self.title = title
        self.year = year
        self.isDropped = isDropped
        self.changedAt = changedAt
    }

    public func supersedes(_ other: Self) -> Bool {
        if changedAt != other.changedAt { return changedAt > other.changedAt }
        return !isDropped && other.isDropped
    }

    func merged(with other: Self) -> Self {
        var winner = supersedes(other) ? self : other
        winner.identities = Array(Set(identities + other.identities)).sorted()
        return winner
    }

    var isWellFormed: Bool {
        identities.contains { "\($0.namespace):\($0.value)" == key }
    }

    public func matches(_ identities: [DroppedShowIdentity]) -> Bool {
        DroppedShowIdentity.sameShow(self.identities, identities)
    }
}

/// Keep dropped shows in a separate sync zone because older clients treat unknown names in the
/// alias and watchlist zones as deletions.
public struct DroppedShowRecordKey: Hashable, Sendable {
    public let profileID: String
    public let showKey: String

    public init(profileID: String, showKey: String) {
        self.profileID = profileID
        self.showKey = showKey
    }

    public var recordName: String { "dropped:\(profileID):\(showKey)" }

    public static func parse(_ recordName: String) -> Self? {
        let prefix = "dropped:"
        guard recordName.hasPrefix(prefix) else { return nil }
        let remainder = recordName.dropFirst(prefix.count)
        guard let separator = remainder.firstIndex(of: ":") else { return nil }
        let profileID = String(remainder[..<separator])
        let showKey = String(remainder[remainder.index(after: separator)...])
        guard !profileID.isEmpty, !showKey.isEmpty else { return nil }
        return Self(profileID: profileID, showKey: showKey)
    }
}

public struct DroppedShowEntry: Hashable, Sendable {
    public var identities: [DroppedShowIdentity]
    public var title: String?  // l10n:content — media title (server/provider content)
    public var year: Int?
    public var droppedAt: Date?

    public init(identities: [DroppedShowIdentity], title: String? = nil, year: Int? = nil, droppedAt: Date? = nil) {
        self.identities = Array(Set(identities)).sorted()
        self.title = title
        self.year = year
        self.droppedAt = droppedAt
    }

    public init(externalIDs: [WatchlistExternalID], title: String? = nil, year: Int? = nil, droppedAt: Date? = nil) {
        self.init(
            identities: externalIDs.compactMap { DroppedShowIdentity(watchlistID: $0) },
            title: title, year: year, droppedAt: droppedAt
        )
    }
}

public extension DroppedShowIdentity {
    init?(watchlistID: WatchlistExternalID) {
        let namespace: String = switch watchlistID.namespace {
        case .aniList: "anilist"
        case .myAnimeList: "myanimelist"
        case .aniDB: "anidb"
        default: watchlistID.namespace.rawValue
        }
        self.init(namespace: namespace, value: watchlistID.value)
    }

    var watchlistID: WatchlistExternalID? {
        let namespace: WatchlistExternalID.Namespace? = switch namespace {
        case "anilist": .aniList
        case "myanimelist": .myAnimeList
        case "anidb": .aniDB
        default: WatchlistExternalID.Namespace(rawValue: namespace)
        }
        return namespace.flatMap { WatchlistExternalID(namespace: $0, value: value) }
    }
}

public protocol DroppedShowDestination: Sendable {
    var id: WatchlistDestinationID { get }
    var reconciliationScope: String { get }
    var cacheIdentityScope: String { get }
    func resolve(_ target: WatchlistMutationTarget) async throws -> WatchlistDestinationBinding?
    func fetchDroppedShows() async throws -> [DroppedShowEntry]
    func applyDropped(
        _ dropped: Bool, to binding: WatchlistDestinationBinding, expectedReconciliationScope: String
    ) async throws
}

public extension Notification.Name {
    static let droppedShowsDidChange = Notification.Name("PlozzDroppedShowsDidChange")
}

public enum DroppedShowChangeOrigin: String, Sendable {
    case viewer, watch, tracker, sync
}

@MainActor
@Observable
public final class DroppedShowsModel {
    public static let shared = DroppedShowsModel()

    public static let serverWatchTolerance: TimeInterval = 10 * 60

    static let storageKey = "com.plozz.droppedShows"

    public private(set) var revision: UInt64 = 0

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var namespaceProvider: @MainActor () -> String? = { nil }
    @ObservationIgnored private var recordsByNamespace: [String: [String: DroppedShowRecord]] = [:]
    @ObservationIgnored private var indexByNamespace: [String: [DroppedShowIdentity: [String]]] = [:]
    @ObservationIgnored private var droppedCountByNamespace: [String: Int] = [:]
    @ObservationIgnored private var watchObserver: NSObjectProtocol?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func bind(profiles: ProfilesModel) {
        bind { [weak profiles] in profiles?.activeNamespace }
    }

    public func bind(namespace: @escaping @MainActor () -> String?) {
        namespaceProvider = namespace
        revision &+= 1
        observeFinishedEpisodes()
    }

    private func observeFinishedEpisodes() {
        guard watchObserver == nil else { return }
        watchObserver = NotificationCenter.default.addObserver(
            forName: .mediaItemDidMutate, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let mutation = MediaItemMutation.from(note), mutation.played == true,
                      let item = mutation.item else { return }
                self.noteEpisodeWatched(item)
            }
        }
    }

    public func noteEpisodeWatched(_ item: MediaItem, at date: Date = Date()) {
        guard item.kind == .episode, hasDroppedShows else { return }
        noteWatched(item, at: date)
    }

    /// Server clocks can differ by minutes, so a watch close to the drop time cannot reliably
    /// establish that the viewer resumed the show.
    public func noteServerWatches(_ items: [MediaItem]) {
        guard hasDroppedShows else { return }
        for item in items {
            guard let played = item.lastPlayedAt else { continue }
            noteWatched(item, at: played, tolerance: Self.serverWatchTolerance)
        }
    }

    public var activeNamespace: String? { namespaceProvider() }

    // MARK: Reading

    public func records(namespace: String?) -> [DroppedShowRecord] {
        _ = revision
        return load(namespace).values.sorted { $0.key < $1.key }
    }

    public func droppedRecords(namespace: String?) -> [DroppedShowRecord] {
        records(namespace: namespace).filter(\.isDropped)
    }

    public func record(for item: MediaItem, namespace: String? = nil) -> DroppedShowRecord? {
        _ = revision
        let namespace = namespace ?? activeNamespace
        let records = load(namespace)
        guard !records.isEmpty else { return nil }
        return record(matching: DroppedShowIdentity.show(for: item), in: namespace)
    }

    public func record(identities: [DroppedShowIdentity], namespace: String?) -> DroppedShowRecord? {
        _ = revision
        return record(matching: identities, in: namespace)
    }

    public var hasDroppedShows: Bool {
        _ = revision
        let namespace = activeNamespace
        _ = load(namespace)
        return droppedCountByNamespace[Self.bucket(namespace), default: 0] > 0
    }

    public func isDropped(_ item: MediaItem) -> Bool {
        guard hasDroppedShows else { return false }
        return record(for: item)?.isDropped == true
    }

    public nonisolated static func canDrop(_ item: MediaItem) -> Bool {
        !DroppedShowIdentity.show(for: item).isEmpty
    }

    // MARK: Deciding

    @discardableResult
    public func setDropped(_ dropped: Bool, for item: MediaItem, at date: Date = Date()) -> DroppedShowRecord? {
        let identities = DroppedShowIdentity.show(for: item)
        let title = item.kind == .series ? item.title : (item.parentTitle ?? item.title)
        let year = item.kind == .series ? item.productionYear : nil
        return decide(
            dropped, identities: identities, title: title, year: year, at: date,
            namespace: activeNamespace, origin: .viewer
        )
    }

    @discardableResult
    public func noteWatched(_ item: MediaItem, at date: Date, tolerance: TimeInterval = 0) -> Bool {
        let namespace = activeNamespace
        let identities = DroppedShowIdentity.show(for: item)
        guard let current = record(matching: identities, in: namespace), current.isDropped,
              date > current.changedAt.addingTimeInterval(tolerance) else { return false }
        return decide(
            false, identities: identities, title: current.title, year: current.year, at: date,
            namespace: namespace, origin: .watch
        ) != nil
    }

    @discardableResult
    public func applyTrackerDecision(
        _ dropped: Bool, identities: [DroppedShowIdentity], title: String?, year: Int?, at date: Date,
        namespace: String?
    ) -> Bool {
        let existing = record(matching: identities, in: namespace)
        if existing == nil, !dropped { return false }
        return decide(
            dropped, identities: identities, title: title ?? existing?.title ?? "", year: year ?? existing?.year,
            at: date, namespace: namespace, origin: .tracker
        ) != nil
    }

    // MARK: Sync

    public func captureSyncRecords(
        profileID: String, namespace: String?, fallback: [SyncRecordID: Data]
    ) -> [SyncRecordID: Data] {
        var result: [SyncRecordID: Data] = [:]
        for record in load(namespace).values {
            let name = DroppedShowRecordKey(profileID: profileID, showKey: record.key).recordName
            if let existing = fallback[name], CanonicalJSON.decode(DroppedShowRecord.self, from: existing) == record {
                result[name] = existing
            } else if let bytes = CanonicalJSON.encode(record) {
                result[name] = bytes
            }
        }
        return result
    }

    @discardableResult
    public func applySyncRecords(_ records: [DroppedShowRecord], namespace: String?) -> Bool {
        var stored = load(namespace)
        var changed = false
        for remote in records where remote.isWellFormed {
            let next = stored[remote.key].map { $0.merged(with: remote) } ?? remote
            if stored[remote.key] != next {
                stored[remote.key] = next
                changed = true
            }
        }
        guard changed else { return false }
        save(stored, namespace: namespace)
        post(namespace: namespace, origin: .sync)
        return true
    }

    public func removeAll(namespace: String?) {
        save([:], namespace: namespace)
    }

    // MARK: Storage

    private func decide(
        _ dropped: Bool, identities: [DroppedShowIdentity], title: String, year: Int?, at date: Date,
        namespace: String?, origin: DroppedShowChangeOrigin
    ) -> DroppedShowRecord? {
        let force = origin == .viewer
        guard !identities.isEmpty else { return nil }
        var stored = load(namespace)
        let matched = stored.values.filter { $0.matches(identities) }
        var date = date
        if let newest = matched.max(by: { $1.supersedes($0) }) {
            if force {
                date = max(date, newest.changedAt.addingTimeInterval(0.001))
            } else {
                guard date > newest.changedAt, newest.isDropped != dropped else { return nil }
            }
        }
        guard !matched.isEmpty else {
            guard let decided = DroppedShowRecord(
                identities: identities, title: title, year: year, isDropped: dropped, changedAt: date
            ) else { return nil }
            stored[decided.key] = decided
            save(stored, namespace: namespace)
            post(namespace: namespace, origin: origin)
            return decided
        }
        let known = Array(Set(identities + matched.flatMap(\.identities))).sorted()
        var result: DroppedShowRecord?
        for record in matched.sorted(by: { $0.key < $1.key }) {
            var updated = record
            updated.isDropped = dropped
            updated.changedAt = date
            updated.identities = known
            if !title.isEmpty { updated.title = title }
            if let year { updated.year = year }
            stored[record.key] = updated
            result = result ?? updated
        }
        save(stored, namespace: namespace)
        post(namespace: namespace, origin: origin)
        return result
    }

    private func record(matching identities: [DroppedShowIdentity], in namespace: String?) -> DroppedShowRecord? {
        guard !identities.isEmpty else { return nil }
        let records = load(namespace)
        let index = indexByNamespace[Self.bucket(namespace)] ?? [:]
        var keys = Set<String>()
        for identity in identities { keys.formUnion(index[identity] ?? []) }
        return keys.compactMap { records[$0] }
            .filter { $0.matches(identities) }
            .max { $1.supersedes($0) }
    }

    private static func bucket(_ namespace: String?) -> String { namespace ?? "" }

    private func load(_ namespace: String?) -> [String: DroppedShowRecord] {
        let bucket = Self.bucket(namespace)
        if let cached = recordsByNamespace[bucket] { return cached }
        var records: [String: DroppedShowRecord] = [:]
        if let data = defaults.data(forKey: SettingsKey.scoped(Self.storageKey, namespace: namespace)),
           let decoded = try? JSONDecoder().decode([DroppedShowRecord].self, from: data) {
            for record in decoded { records[record.key] = record }
        }
        cache(records, bucket: bucket)
        return records
    }

    private func save(_ records: [String: DroppedShowRecord], namespace: String?) {
        cache(records, bucket: Self.bucket(namespace))
        let key = SettingsKey.scoped(Self.storageKey, namespace: namespace)
        if records.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = CanonicalJSON.encode(records.values.sorted { $0.key < $1.key }) {
            defaults.set(data, forKey: key)
        }
        revision &+= 1
    }

    private func cache(_ records: [String: DroppedShowRecord], bucket: String) {
        recordsByNamespace[bucket] = records
        var index: [DroppedShowIdentity: [String]] = [:]
        for record in records.values {
            for identity in record.identities { index[identity, default: []].append(record.key) }
        }
        indexByNamespace[bucket] = index
        droppedCountByNamespace[bucket] = records.values.count(where: \.isDropped)
    }

    private func post(namespace: String?, origin: DroppedShowChangeOrigin) {
        var userInfo: [String: Any] = ["origin": origin.rawValue]
        if let namespace { userInfo["namespace"] = namespace }
        NotificationCenter.default.post(name: .droppedShowsDidChange, object: self, userInfo: userInfo)
    }
}
