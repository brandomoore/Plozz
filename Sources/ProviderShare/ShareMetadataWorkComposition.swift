import Foundation
import CoreModels

protocol ShareLocalMetadataRunning: Sendable {
    func resolvePendingSlice(maxItems: Int, maxDuration: Duration) async -> ShareEnrichmentSliceResult
    func resolveOne(itemID: String) async -> ShareLocalMetadataOutcome
}

protocol ShareLocalArtworkProbing: Sendable {
    func resolvePendingSlice(maxItems: Int, maxDuration: Duration) async -> ShareEnrichmentSliceResult
}

protocol ShareExternalMetadataRunning: Sendable {
    func enrichPendingSlice(
        maxItems: Int,
        maxDuration: Duration,
        concurrency: Int,
        beforeResolve: (@Sendable (String) async -> Bool)?
    ) async -> ShareEnrichmentSliceResult
    func enrichOne(itemID: String) async
}

extension ShareLocalMetadataEnricher: ShareLocalMetadataRunning {}
extension ShareLocalArtworkProbeWorker: ShareLocalArtworkProbing {}
extension ShareEnricher: ShareExternalMetadataRunning {}

enum ShareMetadataWorkComposition {
    static func runSlice(
        accountKey: String,
        budget: ShareMetadataBudget,
        local: some ShareLocalMetadataRunning,
        artwork: some ShareLocalArtworkProbing,
        external: some ShareExternalMetadataRunning,
        sharePermits: @Sendable @escaping () async -> Bool = { true },
        isCancelled: @escaping @Sendable () -> Bool = { Task.isCancelled }
    ) async -> ShareEnrichmentSliceResult {
        ShareBackgroundActivity.enrichStarted()
        defer { ShareBackgroundActivity.enrichFinished() }
        let deadline = ContinuousClock().now.advanced(by: budget.externalSliceDuration)
        async let deviceLane = runDeviceLane(
            accountKey: accountKey,
            budget: budget,
            deadline: deadline,
            local: local,
            artwork: artwork,
            sharePermits: sharePermits,
            isCancelled: isCancelled
        )
        async let externalLane = runExternalLane(
            accountKey: accountKey,
            budget: budget,
            local: local,
            external: external,
            isCancelled: isCancelled
        )
        let (device, remote) = await (deviceLane, externalLane)
        return ShareEnrichmentSliceResult(
            attempted: device.attempted + remote.attempted,
            hasMore: device.hasMore || remote.hasMore,
            retryAfter: device.retryAfter ?? remote.retryAfter,
            capacity: device.capacity
        )
    }

    private static func runDeviceLane(
        accountKey: String,
        budget: ShareMetadataBudget,
        deadline: ContinuousClock.Instant,
        local: some ShareLocalMetadataRunning,
        artwork: some ShareLocalArtworkProbing,
        sharePermits: @Sendable () async -> Bool,
        isCancelled: @Sendable () -> Bool
    ) async -> ShareEnrichmentSliceResult {
        let clock = ContinuousClock()
        var attempted = 0
        var hasMore = false
        var retryAfter: Duration?
        var measured: Duration = .zero
        var saturated = false
        var ranAnyPass = false

        while !isCancelled(), clock.now < deadline {
            guard await sharePermits() else { break }
            let passStart = clock.now
            let localResult = await local.resolvePendingSlice(
                maxItems: budget.itemsPerSlice,
                maxDuration: budget.sliceDuration
            )
            if isCancelled() { hasMore = true; break }
            let elapsed = passStart.duration(to: clock.now)
            let remaining = budget.sliceDuration > elapsed ? budget.sliceDuration - elapsed : .zero
            let remainingItems = max(0, budget.itemsPerSlice - localResult.attempted)
            var artworkResult = ShareEnrichmentSliceResult(attempted: 0, hasMore: false)
            if remaining > .zero, remainingItems > 0 {
                artworkResult = await artwork.resolvePendingSlice(
                    maxItems: remainingItems,
                    maxDuration: remaining
                )
            }
            let passItems = localResult.attempted + artworkResult.attempted
            ranAnyPass = true
            attempted += passItems
            measured = passStart.duration(to: clock.now)
            saturated = passItems >= budget.itemsPerSlice
            retryAfter = artworkResult.retryAfter ?? retryAfter
            hasMore = localResult.hasMore || artworkResult.hasMore
            BrowseDiagnostics.event(
                "device-lane \(accountKey) items=\(passItems) more=\(hasMore)"
            )
            if !hasMore || passItems == 0 { break }
            if isCancelled() { break }
            try? await Task.sleep(for: budget.delayBetweenSlices)
        }

        return ShareEnrichmentSliceResult(
            attempted: attempted,
            hasMore: hasMore || isCancelled(),
            retryAfter: retryAfter,
            capacity: ranAnyPass
                ? ShareMetadataCapacitySample(elapsed: measured, saturated: saturated)
                : nil
        )
    }

    private static func runExternalLane(
        accountKey: String,
        budget: ShareMetadataBudget,
        local: some ShareLocalMetadataRunning,
        external: some ShareExternalMetadataRunning,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> ShareEnrichmentSliceResult {
        guard !isCancelled(),
              budget.externalSliceDuration > .zero,
              budget.externalItemsPerSlice > 0 else {
            return ShareEnrichmentSliceResult(attempted: 0, hasMore: true)
        }
        BrowseDiagnostics.event("enrich-slice+ \(accountKey)")
        let result = await external.enrichPendingSlice(
            maxItems: budget.externalItemsPerSlice,
            maxDuration: budget.externalSliceDuration,
            concurrency: budget.externalConcurrency,
            beforeResolve: { itemID in
                if isCancelled() { return false }
                let outcome = await local.resolveOne(itemID: itemID)
                return outcome != .transientFailure && outcome != .cancelled
            }
        )
        BrowseDiagnostics.event(
            "enrich-slice- \(accountKey) attempted=\(result.attempted) more=\(result.hasMore)"
        )
        return result
    }

    static func runItem(
        accountKey: String,
        itemID: String,
        local: some ShareLocalMetadataRunning,
        external: some ShareExternalMetadataRunning,
        isCancelled: @Sendable () -> Bool = { Task.isCancelled }
    ) async {
        ShareBackgroundActivity.enrichStarted()
        defer { ShareBackgroundActivity.enrichFinished() }
        // The opened item's local IDs must be persisted before external lookup so providers
        // can use exact IDs instead of guessing by title.
        BrowseDiagnostics.event("local-item+ \(accountKey)")
        let localOutcome = await local.resolveOne(itemID: itemID)
        BrowseDiagnostics.event("local-item- \(accountKey)")
        guard localOutcome != .transientFailure,
              localOutcome != .cancelled,
              !isCancelled() else { return }
        BrowseDiagnostics.event("enrich-item+ \(accountKey)")
        await external.enrichOne(itemID: itemID)
        BrowseDiagnostics.event("enrich-item- \(accountKey)")
    }
}
