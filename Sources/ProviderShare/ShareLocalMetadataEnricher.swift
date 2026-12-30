import Foundation
import CoreModels
import MediaTransportCore

enum ShareLocalMetadataOutcome: Sendable, Equatable {
    case noPendingWork
    case resolved
    case terminal
    case transientFailure
    /// Cancellation must preserve the sidecar's fingerprint, status and retry budget and must
    /// not start external enrichment.
    case cancelled
}

actor ShareLocalMetadataEnricher {
    static let version = 1

    private let store: ShareCatalogStore
    private let browser: ShareTransportBrowser
    private var isRunning = false

    init(store: ShareCatalogStore, sessionFactory: @escaping ShareTransportSessionFactory) {
        self.store = store
        self.browser = ShareTransportBrowser(role: .metadata, sessionFactory: sessionFactory)
    }

    init(store: ShareCatalogStore, browser: ShareTransportBrowser) {
        self.store = store
        self.browser = browser
    }

    func close() async {
        await browser.close()
    }

    func resolvePendingSlice(
        maxItems: Int,
        maxDuration: Duration
    ) async -> ShareEnrichmentSliceResult {
        if isRunning { return ShareEnrichmentSliceResult(attempted: 0, hasMore: true) }
        isRunning = true
        defer { isRunning = false }

        let boundedMaxItems = max(1, maxItems)
        let rematerialized = await store.rematerializeOutdatedLocalMetadata(
            version: Self.version,
            limit: boundedMaxItems
        )
        let remaining = boundedMaxItems - rematerialized
        guard remaining > 0 else {
            return ShareEnrichmentSliceResult(attempted: rematerialized, hasMore: true)
        }
        let pending = await store.pendingLocalMetadataFiles(limit: remaining)
        guard !pending.isEmpty else {
            return ShareEnrichmentSliceResult(attempted: rematerialized, hasMore: false)
        }

        let clock = ContinuousClock()
        let started = clock.now
        var attempted = rematerialized
        for file in pending {
            if Task.isCancelled { break }
            let outcome = await process(file)
            if outcome == .cancelled { break }
            attempted += 1
            if started.duration(to: clock.now) >= maxDuration { break }
        }
        let processedSidecars = attempted - rematerialized
        let hasMore = Task.isCancelled
            || processedSidecars < pending.count
            || pending.count == remaining
        return ShareEnrichmentSliceResult(attempted: attempted, hasMore: hasMore)
    }

    func resolveOne(itemID: String) async -> ShareLocalMetadataOutcome {
        if Task.isCancelled { return .cancelled }
        if await store.rematerializeLocalMetadataIfNeeded(
            itemID: itemID,
            version: Self.version
        ) {
            return .resolved
        }
        guard let file = await store.pendingLocalMetadataFile(forItemID: itemID) else {
            return .noPendingWork
        }
        return await process(file)
    }

    // MARK: - Per-sidecar processing

    @discardableResult
    private func process(_ file: PendingLocalMetadataFile) async -> ShareLocalMetadataOutcome {
        if Task.isCancelled { return .cancelled }
        let facts = await store.localMetadataAssociationFacts(for: file)
        guard let itemID = ShareLocalMetadataAssociationPolicy.itemID(
            for: file.kind,
            associatedVideoRelPath: file.associatedVideoRelPath,
            facts: facts
        ) else {
            await store.markSidecarProcessed(
                relPath: file.relPath, status: "ambiguous",
                fingerprint: file.fingerprint, associatedItemID: nil
            )
            if let priorItemID = file.processedItemID {
                await store.materializeCachedLocalMetadata(itemID: priorItemID)
            }
            return .terminal
        }
        let affectedItemIDs = Set([itemID, file.processedItemID].compactMap { $0 })

        if file.size > Int64(ShareNFOParser.maxBytes) {
            await store.clearSidecarValueCache(relPath: file.relPath)
            await store.markSidecarProcessed(
                relPath: file.relPath, status: "oversized",
                fingerprint: file.fingerprint, associatedItemID: itemID
            )
            for itemID in affectedItemIDs {
                await store.materializeCachedLocalMetadata(itemID: itemID)
            }
            await store.writeLocalEnrichmentState(
                itemID: itemID, version: Self.version, attempts: 0
            )
            return .terminal
        }

        let data: Data
        do {
            if Task.isCancelled { return .cancelled }
            ShareBackgroundActivity.listStarted()
            defer { ShareBackgroundActivity.listFinished() }
            data = try await browser.readFile(
                file.relPath, maximumBytes: ShareNFOParser.maxBytes
            )
        } catch {
            if error is CancellationError
                || (error as? MediaTransportError) == .cancelled
                || Task.isCancelled {
                return .cancelled
            }
            await store.markSidecarTransientFailure(relPath: file.relPath)
            return .transientFailure
        }

        if Task.isCancelled { return .cancelled }

        let outcome: ShareLocalMetadataOutcome
        switch ShareNFOParser.parse(data) {
        case .oversized:
            await store.clearSidecarValueCache(relPath: file.relPath)
            await store.markSidecarProcessed(
                relPath: file.relPath, status: "oversized",
                fingerprint: file.fingerprint, associatedItemID: itemID
            )
            outcome = .terminal
        case .malformed:
            await store.clearSidecarValueCache(relPath: file.relPath)
            await store.markSidecarProcessed(
                relPath: file.relPath, status: "malformed",
                fingerprint: file.fingerprint, associatedItemID: itemID
            )
            outcome = .terminal
        case .parsed(let parsed):
            guard await store.writeSidecarValueCache(
                relPath: file.relPath,
                fields: Self.encodeCache(parsed)
            ) else {
                await store.markSidecarTransientFailure(relPath: file.relPath)
                return .transientFailure
            }
            await store.markSidecarProcessed(
                relPath: file.relPath, status: "parsed",
                fingerprint: file.fingerprint, associatedItemID: itemID
            )
            outcome = .resolved
        }
        for itemID in affectedItemIDs {
            await store.materializeCachedLocalMetadata(itemID: itemID)
        }
        await store.writeLocalEnrichmentState(
            itemID: itemID, version: Self.version, attempts: 0
        )
        return outcome
    }

    private static func encodeCache(_ parsed: ParsedNFO) -> [MetadataField: String] {
        var out: [MetadataField: String] = [:]
        func put(_ field: MetadataField, _ value: some Encodable) {
            guard let data = try? JSONEncoder().encode(value),
                  let json = String(data: data, encoding: .utf8) else { return }
            out[field] = json
        }
        if let title = parsed.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            put(.title, title)
        }
        if let value = parsed.originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            put(.originalTitle, value)
        }
        if let value = parsed.sortTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            put(.sortTitle, value)
        }
        if let year = parsed.year { put(.productionYear, year) }
        if !parsed.taglines.isEmpty { put(.taglines, parsed.taglines) }
        if let overview = parsed.overview, !overview.isEmpty { put(.overview, overview) }
        if !parsed.genres.isEmpty { put(.genres, parsed.genres) }
        if !parsed.studios.isEmpty { put(.studios, parsed.studios) }
        if !parsed.tags.isEmpty { put(.tags, parsed.tags) }
        if let runtime = parsed.runtimeSeconds, runtime > 0 { put(.runtime, runtime) }
        if let premiered = parsed.premiered { put(.premiereDate, premiered) }
        if parsed.root == .episodedetails {
            if let aired = parsed.aired { put(.airDate, aired) }
            if let season = parsed.season { put(.seasonNumber, season) }
            if let episode = parsed.episode { put(.episodeNumber, episode) }
        }
        if !parsed.ratings.isEmpty { put(.ratings, parsed.ratings) }

        // An NFO's default flag breaks ties within one ID namespace, not across providers.
        var byNamespace: [String: (value: String, isDefault: Bool)] = [:]
        for id in parsed.ids {
            guard let canonical = ShareMediaParser.canonicalExplicitID(
                namespace: id.rawNamespace, value: id.rawValue
            ) else { continue }
            if let existing = byNamespace[canonical.namespace] {
                if id.isDefault, !existing.isDefault {
                    byNamespace[canonical.namespace] = (canonical.value, true)
                }
            } else {
                byNamespace[canonical.namespace] = (canonical.value, id.isDefault)
            }
        }
        for (namespace, entry) in byNamespace {
            put(.providerID(namespace), entry.value)
        }
        return out
    }
}
