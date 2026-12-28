import Foundation
import CoreModels
import CoreNetworking

/// Owns all device-local watch-state policy for a share: overlaying saved
/// resume/played state onto freshly-built items (stamping), folding several
/// legacy version records onto one canonical id, and persisting progress/played
/// writes. `ShareProvider` delegates here so the facade keeps only browse/
/// playback orchestration and this type has one reason to change.
///
/// A value type over a `ShareWatchStore` actor + the catalog reader; holds no
/// mutable state of its own.
struct ShareWatchStateService: Sendable {
    private let watchStore: ShareWatchStore
    private let trackerWatchHistory: TrackerWatchHistory?
    private let catalog: @Sendable () async -> any ShareCatalogReading
    private let accountID: String
    private let usesCatalogClassification: Bool

    init(
        watchStore: ShareWatchStore,
        trackerWatchHistory: TrackerWatchHistory? = nil,
        accountID: String,
        usesCatalogClassification: Bool = true,
        catalog: @escaping @Sendable () async -> any ShareCatalogReading
    ) {
        self.watchStore = watchStore
        self.trackerWatchHistory = trackerWatchHistory
        self.accountID = accountID
        self.usesCatalogClassification = usesCatalogClassification
        self.catalog = catalog
    }

    // MARK: Stamping

    /// Overlay saved resume/played state onto a freshly-built item so the detail
    /// Play button shows "Resume" and cards show a checkmark / progress.
    func stamp(_ item: MediaItem) async -> MediaItem {
        if let trackerWatchHistory, trackerWatchHistory.enabled { return trackerWatchHistory.project(item) }
        switch item.kind {
        case .folder, .collection:
            return item
        case .series, .season:
            let result = await stampContainers([item])[0]
            return trackerWatchHistory?.project(result) ?? result
        default:
            break
        }
        let result = Self.stamped(item, with: await record(for: item.id))
        return trackerWatchHistory?.project(result) ?? result
    }

    /// Tracker resume decisions use a fresh transport revision, never the UI's
    /// duration fallback or the default member of a group of cuts.
    func stampForTracker(
        _ item: MediaItem, currentRevision: @Sendable (String) async throws -> String?
    ) async throws -> MediaItem {
        guard item.kind == .movie || item.kind == .episode else { return await stamp(item) }
        let record = await self.record(for: item.id)
        var result = Self.stamped(item, with: record)
        result.runtime = nil
        guard let path = Self.trackerFilePath(item),
              let measured = record?.duration, measured.isFinite, measured > 0,
              let revision = record?.measuredFileRevision, !revision.isEmpty else { return trackerWatchHistory?.project(result) ?? result }
        if try await currentRevision(path) == revision { result.runtime = measured }
        return trackerWatchHistory?.project(result) ?? result
    }

    static func trackerFilePath(_ item: MediaItem) -> String? {
        let exact = ShareCatalogID.relPath(forFileID: item.id)
        let version = item.versions.first?.playbackMediaSourceID
        guard item.kind == .movie || item.kind == .episode, !item.hasMultipleVersions,
              item.versions.isEmpty || (version != nil && (exact == nil || version == exact)),
              let path = exact ?? version, !ShareBluRayFolder.isIndex(path),
              !ShareMediaParser.isExternalLinkFile(path) else { return nil }
        return path
    }

    private func record(for itemID: String) async -> ShareWatchStore.Record? {
        let records = await records(for: [itemID])
        let canonicalID = await watchItemID(for: itemID)
        return records[canonicalID]
    }

    func stamp(_ items: [MediaItem]) async -> [MediaItem] {
        if let trackerWatchHistory, trackerWatchHistory.enabled { return items.map(trackerWatchHistory.project) }
        let playableIDs = items.compactMap { item -> String? in
            switch item.kind {
            case .folder, .collection, .series, .season: return nil
            default: return item.id
            }
        }
        let records = await records(for: playableIDs)
        let catalog: (any ShareCatalogReading)?
        if usesCatalogClassification {
            catalog = await self.catalog()
        } else {
            catalog = nil
        }
        var stamped: [MediaItem] = []
        stamped.reserveCapacity(items.count)
        for item in items {
            switch item.kind {
            case .folder, .collection, .series, .season:
                stamped.append(item)
            default:
                let canonical: String
                if let catalog {
                    canonical = await watchItemID(for: item.id, catalog: catalog)
                } else {
                    canonical = item.id
                }
                stamped.append(Self.stamped(item, with: records[canonical]))
            }
        }
        let result = await stampContainers(stamped)
        if let trackerWatchHistory, trackerWatchHistory.enabled { return result.map(trackerWatchHistory.project) }
        return result
    }

    /// Containers derive their state from indexed episode files, never a
    /// synthetic container record. One identity query and record batch per show,
    /// even when the page includes all its seasons. Evicted records conservatively
    /// count as unwatched under the store's existing bounded-history policy.
    private func stampContainers(
        _ items: [MediaItem], keepingActiveRewatches: Bool = false
    ) async -> [MediaItem] {
        guard usesCatalogClassification else { return items }
        var indicesBySeries: [String: [Int]] = [:]
        for index in items.indices {
            let item = items[index]
            let key: String?
            switch item.kind {
            case .series:
                key = ShareCatalogID.seriesKey(forSeriesID: item.id)
            case .season:
                key = ShareCatalogID.seasonComponents(forSeasonID: item.id)?.seriesKey
            default:
                key = nil
            }
            if let key { indicesBySeries[key, default: []].append(index) }
        }
        guard !indicesBySeries.isEmpty else { return items }
        let catalog = await self.catalog()
        var result = items
        for (key, indices) in indicesBySeries {
            let identities = await catalog.episodeWatchIdentities(seriesKey: key)
            let records = await watchStore.records(for: Set(identities.map(\.fileID)))
            var bySeason: [Int: [String: [ShareWatchStore.Record]]] = [:]
            for identity in identities {
                bySeason[identity.season, default: [:]][identity.logicalKey, default: []]
                    += records[identity.fileID].map { [$0] } ?? []
            }
            for index in indices {
                let item = items[index]
                let episodes: [[ShareWatchStore.Record]]
                if item.kind == .season,
                   let scope = ShareCatalogID.seasonComponents(forSeasonID: item.id) {
                    episodes = bySeason[scope.season].map { Array($0.values) } ?? []
                } else {
                    episodes = bySeason.flatMap { season, records in
                        season == 0 && bySeason.count > 1 ? [] : Array(records.values)
                    }
                }
                result[index] = Self.stampedContainer(
                    item, episodes: episodes, keepingActiveRewatches: keepingActiveRewatches
                )
            }
        }
        return result
    }

    /// Indexed local reads only, for the bounded Home candidate window. All
    /// share transports use the same profile/account-scoped watch store.
    func stampRecentlyAdded(_ items: [MediaItem]) async throws -> [MediaItem] {
        if let trackerWatchHistory, trackerWatchHistory.enabled { return items.map(trackerWatchHistory.project) }
        var result = items
        for index in result.indices {
            try Task.checkCancellation()
            guard result[index].kind == .series else { continue }
            result[index] = await stampContainers([result[index]], keepingActiveRewatches: true)[0]
        }
        try Task.checkCancellation()
        if let trackerWatchHistory, trackerWatchHistory.enabled { return result.map(trackerWatchHistory.project) }
        return result
    }

    private static func stampedContainer(
        _ item: MediaItem, episodes: [[ShareWatchStore.Record]], keepingActiveRewatches: Bool = false
    ) -> MediaItem {
        guard !episodes.isEmpty else { return item }
        // A completed alternate copy must not hide an active Recently Added rewatch.
        let played = episodes.filter { records in
            records.contains(where: \.played)
                && (!keepingActiveRewatches || !records.contains { !$0.played && $0.position > 1 })
        }.count
        let inProgress = episodes.contains { $0.contains { !$0.played && $0.position > 1 } }
        var copy = item
        copy.unwatchedEpisodeCount = episodes.count - played
        copy.isPlayed = played == episodes.count
        copy.playedPercentage = played > 0 ? Double(played) / Double(episodes.count) : nil
        copy.hasBeenPlayed = played > 0 || inProgress
        if copy.librarySortValues == nil { copy.librarySortValues = .init() }
        copy.librarySortValues?.episodeWatchRollup = true
        copy.lastPlayedAt = episodes.flatMap { $0 }.map(\.updatedAt).max()
        return copy
    }

    /// Apply a resolved record onto an item (pure). Exposed so Continue Watching,
    /// which already folds all records itself, can stamp its rebuilt items.
    static func stamped(_ item: MediaItem, with record: ShareWatchStore.Record?) -> MediaItem {
        guard let record else { return item }
        var copy = item
        copy.isPlayed = record.played
        copy.hasBeenPlayed = record.played || item.hasBeenPlayed
        copy.resumePosition = (!record.played && record.position > 1) ? record.position : nil
        copy.lastPlayedAt = record.updatedAt
        if let duration = record.duration, duration.isFinite, duration > 0 {
            // A canonical watch record can outlive the file. Keep catalog
            // runtime when present and retain the UI fallback for untimed cards.
            if copy.runtime == nil { copy.runtime = duration }
            if !record.played, record.position > 1 {
                copy.playedPercentage = min(max(record.position / duration, 0), 1)
            }
        }
        return copy
    }

    // MARK: Record lookup

    /// Only hydrate the proposed successor, not every watched episode's art and metadata.
    func nextUp(from records: [String: ShareWatchStore.Record], ignoringBriefResumes: Bool = true) async throws -> [MediaItem] {
        guard usesCatalogClassification else { return [] }
        let completed = records.compactMap { $0.value.played ? $0.key : nil }
        guard !completed.isEmpty else { return [] }
        let catalog = await catalog()
        var suggestions: [MediaItem] = []
        for key in await catalog.seriesKeys(containingFiles: completed) {
            try Task.checkCancellation()
            let files = await catalog.episodeWatchIdentities(seriesKey: key)
            // Resume the active file instead, including when the viewer has hidden it.
            var hasResume = false
            for file in files {
                guard let record = records[file.fileID], !record.played, record.position > 1 else { continue }
                if !ignoringBriefResumes {
                    hasResume = true
                    break
                }
                // Only an offset between the policy's floor and ceiling depends
                // on runtime. Use the same catalog-first duration as the resume card.
                var duration = record.duration
                let bounds = ContinueWatchingPolicy.resumeThresholdBounds
                if (bounds.lowerBound..<bounds.upperBound).contains(record.position) {
                    duration = await catalog.item(id: file.fileID)?.runtime ?? duration
                }
                if !ContinueWatchingPolicy.isBriefResume(record.position, duration: duration) {
                    hasResume = true
                    break
                }
            }
            guard !hasResume else { continue }
            let numbered = files.compactMap { file -> (season: Int, episode: Int, id: String)? in
                guard file.season > 0, let episode = Int(file.logicalKey), episode > 0 else { return nil }
                return (file.season, episode, file.fileID)
            }.sorted { ($0.season, $0.episode, $0.id) < ($1.season, $1.episode, $1.id) }
            let watched = numbered.compactMap { file -> (Int, Int, Date)? in
                guard let record = records[file.id], record.played else { return nil }
                return (file.season, file.episode, record.updatedAt)
            }
            guard let last = watched.max(by: { ($0.2, $0.0, $0.1) < ($1.2, $1.0, $1.1) }) else { continue }
            let played = Set(watched.map { "\($0.0):\($0.1)" })
            guard let next = numbered.first(where: {
                ($0.season, $0.episode) > (last.0, last.1) && !played.contains("\($0.season):\($0.episode)")
            }), !numbered.contains(where: {
                $0.season == next.season && $0.episode == next.episode
                    && records[$0.id]?.isDismissedFromContinueWatching == true
            }), var item = await catalog.item(id: next.id) else { continue }
            item.lastPlayedAt = last.2
            suggestions.append(item)
        }
        return suggestions
    }

    /// Full-history fold used only by Continue Watching, which inherently needs all
    /// resumable state before sorting/limiting.
    func allCanonicalRecords() async -> [String: ShareWatchStore.Record] {
        await canonicalRecords(await watchStore.recordsSnapshot())
    }

    func confirmedCanonicalRecords() async throws -> [String: ShareWatchStore.Record] {
        let records = try await watchStore.confirmedRecordsSnapshot()
        // A partially indexed share can't prove that a watched episode has no successor.
        if usesCatalogClassification, records.contains(where: { $0.value.played && ShareCatalogID.relPath(forFileID: $0.key) != nil }),
           !(await catalog().hasCompletePlayableInventory()) { throw AppError.invalidResponse }
        return await canonicalRecords(records)
    }

    private func canonicalRecords(_ snapshot: [String: ShareWatchStore.Record]) async -> [String: ShareWatchStore.Record] {
        let catalog = await self.catalog()
        var result: [String: ShareWatchStore.Record] = [:]
        for (id, record) in snapshot {
            if usesCatalogClassification,
               ShareExtraDiscoveryPolicy.isRecognizedExtraItemID(id) {
                continue
            }
            let canonical: String
            if usesCatalogClassification {
                canonical = await catalog.canonicalItemID(id)
            } else if let key = ShareCatalogID.movieKey(forMovieID: id),
                      let relPath = await catalog.defaultMovieRelPath(forKey: key) {
                // Reclassifying an existing indexed share as Personal Videos must
                // not strand its movie-level progress. The retained catalog path
                // alias carries that state onto the raw file identity; new writes
                // then stay raw.
                canonical = ShareCatalogID.file(relPath)
            } else {
                canonical = id
            }
            if let existing = result[canonical], existing.updatedAt >= record.updatedAt {
                continue
            }
            result[canonical] = record
        }
        return result
    }

    /// Bounded watch lookup for normal item/page operations. The catalog returns
    /// only aliases relevant to requested ids; the watch store then performs direct
    /// dictionary lookups for that small set.
    func records(for itemIDs: [String]) async -> [String: ShareWatchStore.Record] {
        guard usesCatalogClassification else {
            let catalog = await self.catalog()
            let aliases = await catalog.watchStateAliases(for: itemIDs)
            let stored = await watchStore.records(
                for: Set(itemIDs).union(aliases.keys).union(aliases.values)
            )
            var result: [String: ShareWatchStore.Record] = [:]
            for id in itemIDs {
                let candidates = [stored[id], aliases[id].flatMap { stored[$0] }]
                    .compactMap { $0 }
                if let newest = candidates.max(by: { $0.updatedAt < $1.updatedAt }) {
                    result[id] = newest
                }
            }
            return result
        }
        let catalog = await self.catalog()
        var aliases = await catalog.watchStateAliases(for: itemIDs)
        for id in itemIDs {
            if ShareExtraDiscoveryPolicy.isRecognizedExtraItemID(id) {
                aliases[id] = id
            }
        }
        let stored = await watchStore.records(for: aliases.keys)
        var result: [String: ShareWatchStore.Record] = [:]
        for (storedID, canonicalID) in aliases {
            guard let record = stored[storedID] else { continue }
            if let existing = result[canonicalID], existing.updatedAt >= record.updatedAt { continue }
            result[canonicalID] = record
        }
        return result
    }

    // MARK: Writes

    /// Persist live playback progress locally (a share has no server to report to).
    func recordPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async {
        // A share reports `.stop` with the final position too (the outbox — which
        // owns the played-vs-resume decision that needs duration — may not even
        // target a local share), so `.stop` persists the resume directly here. A
        // later `setPlayed(true)` drained from the outbox (newer `capturedAt`) still
        // supersedes it and clears the resume, so a fully-watched title doesn't
        // linger in Continue Watching.
        PlozzLog.playback.info("share.reportPlayback event=\(String(describing: event)) item=\(progress.itemID) pos=\(Int(progress.positionSeconds)) account=\(accountID)")
        guard await mayPersistWatchState(for: progress.itemID) else { return }
        switch event {
        case .progress, .pause, .stop:
            let id = await watchItemID(for: progress.itemID)
            guard trackerWatchHistory?.enabled != true else { return }
            await watchStore.setResume(
                progress.positionSeconds, itemID: id, capturedAt: Date(),
                duration: progress.durationSeconds, measuredFileRevision: progress.measuredFileRevision
            )
        case .start, .unpause:
            break
        }
    }

    func setPlayed(_ played: Bool, itemID: String, capturedAt: Date) async {
        guard await mayPersistWatchState(for: itemID) else { return }
        if usesCatalogClassification {
            let season = ShareCatalogID.seasonComponents(forSeasonID: itemID)
            if let key = ShareCatalogID.seriesKey(forSeriesID: itemID) ?? season?.seriesKey {
                let identities = await catalog().episodeWatchIdentities(seriesKey: key)
                let files = identities.filter { season == nil || $0.season == season?.season }.map(\.fileID)
                guard trackerWatchHistory?.enabled != true else { return }
                await watchStore.setPlayed(played, itemIDs: files, capturedAt: capturedAt)
                return
            }
        }
        let id = await watchItemID(for: itemID)
        guard trackerWatchHistory?.enabled != true else { return }
        await watchStore.setPlayed(played, itemID: id, capturedAt: capturedAt)
    }

    func setResumePosition(_ seconds: TimeInterval, itemID: String, capturedAt: Date) async {
        guard await mayPersistWatchState(for: itemID) else { return }
        if seconds == 0, usesCatalogClassification,
           ShareCatalogID.seriesKey(forSeriesID: itemID) != nil
            || ShareCatalogID.seasonComponents(forSeasonID: itemID) != nil {
            // The outbox follows a played write with a resume clear. The episode
            // batch already cleared progress; containers have no independent resume.
            PlozzLog.playback.debug("share.clearResume container already handled by episode watch state")
            return
        }
        let id = await watchItemID(for: itemID)
        guard trackerWatchHistory?.enabled != true else { return }
        await watchStore.setResume(seconds, itemID: id, capturedAt: capturedAt)
    }

    func dismissFromContinueWatching(itemID: String, at date: Date = Date()) async {
        guard await mayPersistWatchState(for: itemID) else { return }
        let id = await watchItemID(for: itemID)
        guard trackerWatchHistory?.enabled != true else { return }
        await watchStore.dismissFromContinueWatching(itemID: id, at: date)
    }

    private func mayPersistWatchState(for itemID: String) async -> Bool {
        guard trackerWatchHistory?.enabled != true else { return false }
        guard usesCatalogClassification else { return true }
        let stored = await catalog().extraResumeBehavior(fileID: itemID)
        return stored
            ?? ShareExtraDiscoveryPolicy.resumeBehavior(forItemID: itemID)
            ?? true
    }

    private func watchItemID(for itemID: String) async -> String {
        guard usesCatalogClassification else { return itemID }
        let catalog = await self.catalog()
        return await watchItemID(for: itemID, catalog: catalog)
    }

    private func watchItemID(
        for itemID: String,
        catalog: any ShareCatalogReading
    ) async -> String {
        if ShareExtraDiscoveryPolicy.isRecognizedExtraItemID(itemID) { return itemID }
        return await catalog.canonicalItemID(itemID)
    }
}
