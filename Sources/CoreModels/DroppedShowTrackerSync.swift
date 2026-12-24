import Foundation

/// Two-way sync of one profile's dropped shows with one tracker account.
///
/// Each pass reads the tracker's Dropped list, takes in what changed there since
/// the last pass, then makes the tracker match Plozz. The newest decision wins:
/// tracker changes carry the tracker's own date when it gives one, and otherwise
/// the time of the last pass, the latest moment the change can be proven to
/// predate. A tracker that has never been synced and gives no dates loses to any
/// decision Plozz already holds.
///
/// The baseline (what the tracker held at the last pass) is per device, profile
/// and account. It is only ever built from what the tracker reported, so a show
/// the tracker files under different ids can't look like it was undropped there.
@MainActor
public struct DroppedShowTrackerSync {
    public struct Report: Equatable, Sendable {
        public var imported: Int
        public var pushed: Int
        public var failed: Int

        public init(imported: Int = 0, pushed: Int = 0, failed: Int = 0) {
            self.imported = imported
            self.pushed = pushed
            self.failed = failed
        }
    }

    struct Baseline: Codable, Equatable {
        var scope: String
        var syncedAt: Date
        var shows: [[DroppedShowIdentity]]
        /// Decisions the tracker refused for good, by record key and decision
        /// date, so they aren't retried until the viewer decides again.
        var refused: [String: Date] = [:]
    }

    static let baselineKey = "com.plozz.droppedShows.trackerBaseline"

    private let model: DroppedShowsModel
    private let defaults: UserDefaults
    private let now: () -> Date

    public init(model: DroppedShowsModel, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.model = model
        self.defaults = defaults
        self.now = now
    }

    /// One pass. Throws when the tracker can't be read, when it rejects the
    /// account or asks to slow down, and with `CancellationError` once
    /// `isCurrent` turns false; nothing is recorded after that.
    public func sync(
        _ destination: any DroppedShowDestination, namespace: String?, bridge: AnimeIDBridge? = nil,
        isCurrent: @MainActor () -> Bool
    ) async throws -> Report {
        let scope = destination.reconciliationScope
        let accountScope = destination.cacheIdentityScope
        func requireCurrent() throws {
            try Task.checkCancellation()
            guard isCurrent(), destination.reconciliationScope == scope else { throw CancellationError() }
        }
        let started = now()
        let fetched = try await destination.fetchDroppedShows()
        try requireCurrent()
        let entries = fetched.compactMap { entry -> DroppedShowEntry? in
            var entry = entry
            entry.identities = Self.widen(entry.identities, bridge: bridge)
            return entry.identities.isEmpty ? nil : entry
        }
        let key = Self.storageKey(destination.id, namespace: namespace)
        var baseline = loadBaseline(key).flatMap { $0.scope == accountScope ? $0 : nil }
        var report = Report()

        let changedSince = baseline.map { $0.syncedAt.addingTimeInterval(0.001) }
        let known = baseline?.shows ?? []
        for entry in entries where !known.contains(where: { DroppedShowIdentity.sameShow($0, entry.identities) }) {
            if model.applyTrackerDecision(
                true, identities: entry.identities, title: entry.title, year: entry.year,
                at: entry.droppedAt ?? changedSince ?? .distantPast, namespace: namespace
            ) { report.imported += 1 }
        }
        if let baseline, let changedSince {
            for show in baseline.shows where !entries.contains(where: { DroppedShowIdentity.sameShow($0.identities, show) }) {
                if model.applyTrackerDecision(
                    false, identities: show, title: nil, year: nil, at: changedSince, namespace: namespace
                ) { report.imported += 1 }
            }
        }

        var trackerShows = entries.map(\.identities)
        var refused = baseline?.refused ?? [:]
        let records = model.records(namespace: namespace)
        refused = refused.filter { key, date in records.contains { $0.key == key && $0.changedAt == date } }
        for record in records {
            let onTracker = entries.contains { record.matches($0.identities) }
            guard record.isDropped != onTracker, refused[record.key] != record.changedAt else { continue }
            let externalIDs = Array(Set(record.identities.compactMap(\.watchlistID))).sorted()
            guard !externalIDs.isEmpty,
                  let target = WatchlistMutationTarget(
                      aliasID: MediaAliasID(), kind: .series, externalIDs: externalIDs
                  ) else { continue }
            do {
                guard let binding = try await destination.resolve(target) else { continue }
                try requireCurrent()
                try await destination.applyDropped(record.isDropped, to: binding, expectedReconciliationScope: scope)
                try requireCurrent()
                report.pushed += 1
                // Only what the tracker reports joins the baseline; a show it now
                // holds as dropped turns up in the next read.
                if !record.isDropped { trackerShows.removeAll { record.matches($0) } }
            } catch let error as WatchlistDestinationError {
                switch error {
                case .authenticationRequired, .rateLimited: throw error
                case .permanent, .unsupportedIdentity: refused[record.key] = record.changedAt
                default: break
                }
                report.failed += 1
            }
        }
        try requireCurrent()
        baseline = Baseline(scope: accountScope, syncedAt: started, shows: trackerShows, refused: refused)
        saveBaseline(baseline, key: key)
        return report
    }

    /// Forgets every tracker baseline for a deleted profile on this device.
    public func removeBaselines(destinationIDs: [WatchlistDestinationID], namespace: String?) {
        for id in destinationIDs { defaults.removeObject(forKey: Self.storageKey(id, namespace: namespace)) }
    }

    /// Adds the TVDb, TMDb, IMDb and other-catalogue ids an anime tracker's
    /// entry doesn't carry, so it matches the show in a media library.
    static func widen(_ identities: [DroppedShowIdentity], bridge: AnimeIDBridge?) -> [DroppedShowIdentity] {
        guard let bridge, !bridge.isEmpty else { return identities }
        let known: [(namespace: ProviderIDNamespace, value: String)] = identities.compactMap { identity in
            MediaItemIdentity.strongExternalNamespaces.first { $0.canonical == identity.namespace }
                .map { ($0.namespace, identity.value) }
        }
        let bridged = bridge.bridgedIdentities(for: known).compactMap { bridged -> DroppedShowIdentity? in
            MediaItemIdentity.strongExternalNamespaces.first { $0.namespace == bridged.namespace }
                .flatMap { DroppedShowIdentity(namespace: $0.canonical, value: bridged.value) }
        }
        let widened = Array(Set(identities + bridged)).sorted()
        // A mapping that contradicts the tracker's own ids isn't the same show.
        return DroppedShowIdentity.conflict(identities, bridged) ? identities : widened
    }

    static func storageKey(_ id: WatchlistDestinationID, namespace: String?) -> String {
        SettingsKey.scoped("\(baselineKey).\(id.rawValue)", namespace: namespace)
    }

    private func loadBaseline(_ key: String) -> Baseline? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Baseline.self, from: $0) }
    }

    private func saveBaseline(_ baseline: Baseline?, key: String) {
        guard let baseline, let data = try? JSONEncoder().encode(baseline) else { return }
        defaults.set(data, forKey: key)
    }
}
