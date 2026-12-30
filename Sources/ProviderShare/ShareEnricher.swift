import Foundation
import CoreModels
import CoreNetworking
import MetadataKit

actor ShareEnricher {
    /// Bump this when resolver changes warrant another pass. Items that exhaust their retries
    /// stay out of the backlog at the same version.
    static let version = 19

    private let store: ShareCatalogStore
    private let resolver: ShareMetadataResolving
    private let shareID: String
    private var reporter: ShareScanReporter
    private let maxPerRun: Int
    private var isRunning = false
    private var isPassActive = false
    private var isAdvertisingEnrich = false
    private var enrichTotal = 0
    private var enrichDone = 0
    private var advertisedAttemptedItemIDs: Set<String> = []
    private var passStartedAt: Date?

    init(store: ShareCatalogStore, resolver: ShareMetadataResolving, shareID: String = "",
         reporter: ShareScanReporter = .noop, concurrency _: Int = 1, maxPerRun: Int = .max) {
        self.store = store
        self.resolver = resolver
        self.shareID = shareID
        self.reporter = reporter
        self.maxPerRun = maxPerRun
    }

    func setReporter(_ reporter: ShareScanReporter) {
        self.reporter = reporter
        if isAdvertisingEnrich {
            reporter.enrichStarted(shareID, enrichTotal)
            if enrichDone > 0 { reporter.enrichProgress(shareID, enrichDone) }
        }
    }

    func enrichPending() async {
        let result = await runSlice(
            maxItems: maxPerRun,
            maxDuration: nil
        )
        if result.hasMore {
            finishLogicalPass()
        }
    }

    func enrichPendingSlice(
        maxItems: Int,
        maxDuration: Duration,
        concurrency: Int = 1,
        beforeResolve: (@Sendable (String) async -> Bool)? = nil
    ) async -> ShareEnrichmentSliceResult {
        await runSlice(
            maxItems: maxItems,
            maxDuration: maxDuration,
            concurrency: concurrency,
            beforeResolve: beforeResolve
        )
    }

    private func runSlice(
        maxItems: Int,
        maxDuration: Duration?,
        concurrency: Int = 1,
        beforeResolve: (@Sendable (String) async -> Bool)? = nil
    ) async -> ShareEnrichmentSliceResult {
        guard !Task.isCancelled else {
            return ShareEnrichmentSliceResult(attempted: 0, hasMore: true)
        }
        if isRunning {
            return ShareEnrichmentSliceResult(attempted: 0, hasMore: true)
        }
        isRunning = true
        defer { isRunning = false }

        if !isPassActive {
            let startedAt = Date()
            enrichTotal = await store.pendingEnrichmentCount(
                version: Self.version,
                discoveredBefore: startedAt
            )
            guard enrichTotal > 0 else {
                return ShareEnrichmentSliceResult(attempted: 0, hasMore: false)
            }
            enrichDone = 0
            passStartedAt = startedAt
            isPassActive = true
        }
        guard !Task.isCancelled else {
            return ShareEnrichmentSliceResult(attempted: 0, hasMore: true)
        }
        if !isAdvertisingEnrich {
            isAdvertisingEnrich = true
            reporter.enrichStarted(shareID, enrichTotal)
            if enrichDone > 0 {
                reporter.enrichProgress(shareID, enrichDone)
            }
        }

        let limit = min(max(1, maxItems), maxPerRun)
        let snapshot = await store.pendingEnrichment(
            version: Self.version,
            limit: limit,
            passStartedAt: passStartedAt
        )
        if snapshot.isEmpty {
            finishLogicalPass()
            return ShareEnrichmentSliceResult(attempted: 0, hasMore: false)
        }

        let clock = ContinuousClock()
        let started = clock.now
        var processed = 0
        var attempted = 0
        var deferred = 0
        var writeFailures = 0
        let width = max(1, concurrency)
        let resolver = self.resolver
        var index = snapshot.startIndex
        batches: while index < snapshot.endIndex {
            if Task.isCancelled { break }
            if let maxDuration, started.duration(to: clock.now) >= maxDuration { break }
            let end = snapshot.index(index, offsetBy: width, limitedBy: snapshot.endIndex)
                ?? snapshot.endIndex
            var batch: [(pending: PendingEnrichment, request: ShareEnrichRequest)] = []
            for pending in snapshot[index..<end] {
                if Task.isCancelled { break batches }
                if let beforeResolve, !(await beforeResolve(pending.itemID)) {
                    deferred += 1
                    continue
                }
                batch.append((pending, await store.enrichmentRequest(for: pending)))
            }
            index = end
            if batch.isEmpty { continue }

            var records: [Int: EnrichmentRecord] = [:]
            await withTaskGroup(of: (Int, EnrichmentRecord).self) { group in
                for (offset, entry) in batch.enumerated() {
                    let request = entry.request
                    group.addTask { (offset, await resolver.resolve(request)) }
                }
                for await (offset, record) in group {
                    records[offset] = record
                }
            }
            if Task.isCancelled { break }

            for (offset, entry) in batch.enumerated() {
                guard let record = records[offset] else { continue }
                let ok = await store.saveEnrichment(
                    itemID: entry.pending.itemID,
                    record,
                    version: Self.version,
                    matching: entry
                )
                if ok {
                    processed += 1
                } else {
                    writeFailures += 1
                }
                attempted += 1
                if advertisedAttemptedItemIDs.insert(entry.pending.itemID).inserted {
                    enrichDone += 1
                    reporter.enrichProgress(shareID, enrichDone)
                }
            }
        }

        let madeDurableProgress = processed > 0
        let hasMore = Task.isCancelled
            || deferred > 0
            || writeFailures > 0
            || (
                madeDurableProgress
                && (attempted < snapshot.count || snapshot.count == limit)
            )
        let retryAfter: Duration? = if deferred > 0 {
            .seconds(5)
        } else if writeFailures == 0 {
            nil
        } else if madeDurableProgress {
            .seconds(5)
        } else {
            .seconds(30)
        }
        if Task.isCancelled {
            pauseScheduledPass()
        } else if !hasMore {
            finishLogicalPass()
        }
        PlozzLog.boot(
            "share.enrich slice done processed=\(processed)/\(snapshot.count) "
                + "attempted=\(attempted) more=\(hasMore) cancelled=\(Task.isCancelled)"
        )
        return ShareEnrichmentSliceResult(
            attempted: attempted,
            hasMore: hasMore,
            retryAfter: retryAfter
        )
    }

    func enrichOne(itemID: String) async {
        if Task.isCancelled { return }
        guard let pending = await store.pendingEnrichment(forItemID: itemID, version: Self.version) else { return }
        guard !Task.isCancelled else { return }
        let request = await store.enrichmentRequest(for: pending)
        let record = await resolver.resolve(request)
        guard !Task.isCancelled else { return }
        let saved = await store.saveEnrichment(
            itemID: pending.itemID,
            record,
            version: Self.version,
            countsTowardRetryBudget: false,
            matching: (pending, request)
        )
        if saved,
           isPassActive,
           pending.discoveredAt <= (passStartedAt ?? .distantPast),
           advertisedAttemptedItemIDs.insert(pending.itemID).inserted {
            enrichDone += 1
            if isAdvertisingEnrich {
                reporter.enrichProgress(shareID, enrichDone)
            }
        }
    }

    func pauseScheduledPass() {
    }

    func pauseForProfileScope() {
        guard isAdvertisingEnrich else { return }
        isAdvertisingEnrich = false
        reporter.enrichFinished(shareID)
    }

    func finishLogicalPass() {
        guard isPassActive else { return }
        if isAdvertisingEnrich {
            reporter.enrichFinished(shareID)
        }
        isAdvertisingEnrich = false
        isPassActive = false
        enrichTotal = 0
        enrichDone = 0
        advertisedAttemptedItemIDs.removeAll(keepingCapacity: true)
        passStartedAt = nil
    }

}

extension ShareCatalogStore {
    func enrichmentRequest(for pending: PendingEnrichment) -> ShareEnrichRequest {
        var hints: [SeriesEpisodeHint] = []
        var alternates: [String] = []
        var knownTVDBID: String?
        if !pending.isMovie, let key = ShareCatalogID.seriesKey(forSeriesID: pending.itemID) {
            hints = episodeTitleHints(seriesKey: key).map {
                SeriesEpisodeHint(season: $0.season, episode: $0.episode, title: $0.title)
            }
            alternates = seriesSearchTitleAlternates(seriesKey: key, storedTitle: pending.title)
            knownTVDBID = seriesEmbeddedTVDBID(seriesKey: key)
        }
        let knownProviderIDs = localProviderIDs(forItemID: pending.itemID)
        let configuredAnime = currentLibraryAnimeContext()
        return ShareEnrichRequest(
            itemID: pending.itemID, title: pending.title, year: pending.year,
            isMovie: pending.isMovie,
            isAnime: pending.isAnime || configuredAnime,
            episodeHints: hints,
            titleAlternates: alternates, knownTVDBID: knownTVDBID,
            knownProviderIDs: knownProviderIDs
        )
    }
}
