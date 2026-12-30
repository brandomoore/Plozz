import Foundation
import CoreModels
import MediaTransportCore

final class ShareCatalogRuntime {
    enum Phase {
        case active
        case invalidating
    }

    // MARK: Stable identity (created once; survives credential rotation)

    let store: ShareCatalogStore
    let pacer: ShareScanPacer
    let arbiter: MediaIOArbiter

    // MARK: Scanner/enricher generation (reset on credential rotation / replacement)

    var scanner: ShareScanner?
    var scannerID: UUID?
    var scannerRevision: CredentialRevision?
    var enricher: ShareEnricher?
    var localEnricher: ShareLocalMetadataEnricher?
    var artworkProbeWorker: ShareLocalArtworkProbeWorker?
    var folderCovers: ShareFolderCoverResolver?
    var needsCredentialMaintenance = false

    // MARK: Scan-task bookkeeping

    private(set) var scanTasks: [UUID: Task<Void, Never>] = [:]
    private(set) var drainingScanTasks: [UUID: Task<Void, Never>] = [:]
    var restarting = false
    /// Admission can suspend before a scan task exists. During that gap, a concurrent catalog
    /// read must not acquire another lease.
    var scanAdmission: ShareScanStartGate?

    // MARK: Invalidation

    var invalidationTask: Task<Void, Never>?
    var invalidationID: UUID?

    // MARK: Diagnostics / coalescing

    private var pendingCancellationReasons: [UUID: ShareScanCancellationOwner] = [:]
    var lastBackgroundScanCompletedAt: Date?

    // MARK: Phase

    private(set) var phase: Phase = .active
    var isActive: Bool { phase == .active }

    init(store: ShareCatalogStore, pacer: ShareScanPacer, arbiter: MediaIOArbiter) {
        self.store = store
        self.pacer = pacer
        self.arbiter = arbiter
    }

    // MARK: - Lifecycle transitions

    func beginInvalidating() { phase = .invalidating }

    func resetGeneration() {
        scanner = nil
        scannerID = nil
        scannerRevision = nil
        folderCovers = nil
        lastBackgroundScanCompletedAt = nil
    }

    // MARK: - Scan-task bookkeeping (invariant: empty maps are dropped by the store table)

    func addScanTask(_ taskID: UUID, _ task: Task<Void, Never>) {
        scanTasks[taskID] = task
    }

    var hasActiveScanTasks: Bool { !scanTasks.isEmpty }
    var hasDrainingScanTasks: Bool { !drainingScanTasks.isEmpty }

    func clearScanTask(_ taskID: UUID) {
        scanTasks[taskID] = nil
        _ = takeCancellationReason(taskID)
    }

    func takeActiveScanTasks() -> [UUID: Task<Void, Never>] {
        let taken = scanTasks
        scanTasks = [:]
        return taken
    }

    func moveActiveScanTasksToDraining() -> [UUID: Task<Void, Never>] {
        let taken = scanTasks
        scanTasks = [:]
        if !taken.isEmpty {
            drainingScanTasks.merge(taken, uniquingKeysWith: { current, _ in current })
        }
        return taken
    }

    func takeDrainingScanTasks() -> [UUID: Task<Void, Never>] {
        let taken = drainingScanTasks
        drainingScanTasks = [:]
        return taken
    }

    func clearDrainingScanTasks(_ taskIDs: Set<UUID>) {
        for taskID in taskIDs { drainingScanTasks[taskID] = nil }
    }

    // MARK: - Cancellation-reason ledger (no-overwrite; first decider owns it)

    func stampCancellationReasons<Keys: Sequence>(
        taskIDs: Keys?,
        owner: ShareScanCancellationOwner
    ) where Keys.Element == UUID {
        guard let taskIDs else { return }
        for taskID in taskIDs where pendingCancellationReasons[taskID] == nil {
            pendingCancellationReasons[taskID] = owner
        }
    }

    func takeCancellationReason(_ taskID: UUID) -> ShareScanCancellationOwner? {
        pendingCancellationReasons.removeValue(forKey: taskID)
    }

    var pendingCancellationReasonCount: Int { pendingCancellationReasons.count }

    // MARK: - Generation currency

    func isGenerationCurrent(scannerID: UUID?, credentialRevision: CredentialRevision?) -> Bool {
        scannerID != nil
            && self.scannerID == scannerID
            && self.scannerRevision == credentialRevision
    }
}
