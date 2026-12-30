import Foundation
import Observation

public struct ShareScanState: Sendable, Equatable, Identifiable {
    public var shareID: String
    public var name: String
    public var isScanning: Bool
    public var isEnriching: Bool
    public var itemsFound: Int
    public var directoriesScanned: Int
    public var directoriesPending: Int
    public var scanFractionCeiling: Double
    public var enrichDone: Int
    public var enrichTotal: Int
    public var lastScanAt: Date?
    public var lastChangeAt: Date?

    public init(name: String, isScanning: Bool = false, isEnriching: Bool = false,
                itemsFound: Int = 0, directoriesScanned: Int = 0,
                directoriesPending: Int = 0, enrichDone: Int = 0, enrichTotal: Int = 0,
                lastScanAt: Date? = nil, shareID: String = "",
                scanFractionCeiling: Double = 0) {
        self.shareID = shareID
        self.name = name
        self.isScanning = isScanning
        self.isEnriching = isEnriching
        self.itemsFound = itemsFound
        self.directoriesScanned = directoriesScanned
        self.directoriesPending = directoriesPending
        self.enrichDone = enrichDone
        self.enrichTotal = enrichTotal
        self.lastScanAt = lastScanAt
        self.scanFractionCeiling = scanFractionCeiling
    }

    public var id: String { shareID.isEmpty ? name : shareID }

    public var isBusy: Bool { isScanning || isEnriching }

    public var phase: LocalizedStringResource? {
        guard isBusy else { return nil }
        return LocalizedStringResource(
            "shareScan.phase.updating",
            defaultValue: "Updating library",
            comment: "Status label shown while a media share is being scanned and/or having its metadata fetched. Deliberately covers both passes, which overlap."
        )
    }

    private var reportedPass: ReportedPass? {
        if isEnriching, enrichTotal > 0 { return .enriching }
        if isScanning { return .scanning }
        return nil
    }

    private enum ReportedPass { case scanning, enriching }

    public var progressDetail: ScanProgressDetail? {
        switch reportedPass {
        case .scanning:
            if directoriesScanned > 0, itemsFound > 0 {
                return .foldersAndItems(folders: directoriesScanned, items: itemsFound)
            }
            if directoriesScanned > 0 { return .folders(directoriesScanned) }
            return itemsFound > 0 ? .items(itemsFound) : nil
        case .enriching:
            let totalStr = String(enrichTotal)
            let doneStr = String(min(enrichDone, enrichTotal))
            let pad = String(repeating: "\u{2007}", count: max(0, totalStr.count - doneStr.count))
            return .enriching(done: "\(pad)\(doneStr)", total: enrichTotal)
        case nil:
            return nil
        }
    }

    public var enrichFraction: Double? {
        guard isEnriching, enrichTotal > 0 else { return nil }
        return min(1, Double(enrichDone) / Double(enrichTotal))
    }

    public var scanFraction: Double? {
        guard isScanning else { return nil }
        let known = directoriesScanned + directoriesPending
        guard known > 0, directoriesScanned > 0 else { return nil }
        let raw = Double(directoriesScanned) / Double(known)
        return min(0.99, max(raw, scanFractionCeiling))
    }

    public var fraction: Double? {
        switch reportedPass {
        case .scanning: return scanFraction
        case .enriching: return enrichFraction
        case nil: return nil
        }
    }
}

public enum ScanProgressDetail: Equatable, Sendable {
    case foldersAndItems(folders: Int, items: Int)
    case folders(Int)
    case items(Int)
    /// Grouping separators lack tabular width under monospacedDigit. Keep both counts ungrouped
    /// and preserve the figure spaces in done to prevent width changes.
    case enriching(done: String, total: Int)
}

@MainActor
@Observable
public final class ShareScanStatusModel {
    public typealias ProgressSleep = @Sendable (Duration) async throws -> Void

    public private(set) var byShare: [String: ShareScanState] = [:]
    public private(set) var offlineShareIDs: Set<String> = []
    @ObservationIgnored public private(set) var statePublicationCount = 0

    public init(
        progressPublicationInterval: Duration = .milliseconds(250),
        progressSleep: @escaping ProgressSleep = { duration in
            try await Task.sleep(for: duration)
        }
    ) {
        let (stream, continuation) = AsyncStream.makeStream(of: Event.self)
        inbox = EventInbox(
            continuation: continuation,
            interval: progressPublicationInterval,
            sleep: progressSleep
        )
        // Independent tasks can deliver progress after the finish event and reopen a
        // completed scan.
        self.pump = Task { [weak self] in
            for await event in stream { self?.apply(event) }
        }
    }

    deinit { inbox.finish() }

    @ObservationIgnored private nonisolated let inbox: EventInbox
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var removedShareIDs: Set<String> = []

    enum Event: Sendable {
        case shareRegistered(id: String)
        case scanStarted(id: String, name: String)
        case scanProgress(id: String, directories: Int, pending: Int, items: Int)
        case scanFinished(id: String)
        case scanPaused(id: String)
        case scanChangedCatalog(id: String)
        case enrichStarted(id: String, total: Int)
        case enrichProgress(id: String, done: Int)
        case enrichFinished(id: String)
        case shareRemoved(id: String)
        case reachability(id: String, offline: Bool)
    }

    private final class EventInbox: @unchecked Sendable {
        private enum ProgressKey: Hashable {
            case scan(String)
            case enrich(String)
        }

        private let lock = NSLock()
        private let continuation: AsyncStream<Event>.Continuation
        private let interval: Duration
        private let sleep: ProgressSleep
        private var pendingProgress: [ProgressKey: Event] = [:]
        private var flushTask: Task<Void, Never>?
        private var isFinished = false

        init(
            continuation: AsyncStream<Event>.Continuation,
            interval: Duration,
            sleep: @escaping ProgressSleep
        ) {
            self.continuation = continuation
            self.interval = interval
            self.sleep = sleep
        }

        func submitLifecycle(_ event: Event) {
            let pending = takePendingProgress(cancelScheduledFlush: true)
            for event in pending {
                continuation.yield(event)
            }
            continuation.yield(event)
        }

        func submitProgress(_ event: Event) {
            let key: ProgressKey
            switch event {
            case let .scanProgress(id, _, _, _):
                key = .scan(id)
            case let .enrichProgress(id, _):
                key = .enrich(id)
            default:
                submitLifecycle(event)
                return
            }

            lock.lock()
            guard !isFinished else {
                lock.unlock()
                return
            }
            pendingProgress[key] = event
            guard flushTask == nil else {
                lock.unlock()
                return
            }
            let interval = interval
            let sleep = sleep
            flushTask = Task { [weak self] in
                do {
                    try await sleep(interval)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self?.flushProgress()
            }
            lock.unlock()
        }

        func finish() {
            let pending = takePendingProgress(
                cancelScheduledFlush: true,
                markFinished: true
            )
            for event in pending {
                continuation.yield(event)
            }
            continuation.finish()
        }

        private func flushProgress() {
            let pending = takePendingProgress(cancelScheduledFlush: false)
            for event in pending {
                continuation.yield(event)
            }
        }

        private func takePendingProgress(
            cancelScheduledFlush: Bool,
            markFinished: Bool = false
        ) -> [Event] {
            lock.lock()
            if markFinished {
                isFinished = true
            }
            if cancelScheduledFlush {
                flushTask?.cancel()
            }
            flushTask = nil
            let events = pendingProgress
                .sorted { String(describing: $0.key) < String(describing: $1.key) }
                .map(\.value)
            pendingProgress.removeAll(keepingCapacity: true)
            lock.unlock()
            return events
        }
    }

    private func apply(_ event: Event) {
        switch event {
        case let .shareRegistered(id): registerShare(shareID: id)
        case let .scanStarted(id, name): scanStarted(shareID: id, name: name)
        case let .scanProgress(id, directories, pending, items):
            scanProgress(
                shareID: id,
                directoriesScanned: directories,
                directoriesPending: pending,
                itemsFound: items
            )
        case let .scanFinished(id): scanFinished(shareID: id)
        case let .scanPaused(id): scanPaused(shareID: id)
        case let .scanChangedCatalog(id): catalogChanged(shareID: id)
        case let .enrichStarted(id, total): enrichStarted(shareID: id, total: total)
        case let .enrichProgress(id, done): enrichProgress(shareID: id, done: done)
        case let .enrichFinished(id): enrichFinished(shareID: id)
        case let .shareRemoved(id): removeShare(shareID: id)
        case let .reachability(id, offline): reportReachability(shareID: id, offline: offline)
        }
    }

    public var isAnyBusy: Bool { byShare.values.contains(where: { $0.isBusy }) }

    public var busyShareNames: [String] {
        byShare.values.filter(\.isBusy).map(\.name).filter { !$0.isEmpty }.sorted()
    }

    public var busyStates: [ShareScanState] {
        byShare.values.filter(\.isBusy).sorted { $0.name < $1.name }
    }

    public func busyStates(forShareIDs shareIDs: Set<String>) -> [ShareScanState] {
        byShare
            .filter { shareIDs.contains($0.key) && $0.value.isBusy }
            .map(\.value)
            .sorted { $0.name < $1.name }
    }

    public func state(forShareID shareID: String) -> ShareScanState? { byShare[shareID] }

    public func isBusy(shareNamed name: String) -> Bool {
        guard !name.isEmpty else { return false }
        return byShare.values.contains { $0.isBusy && $0.name == name }
    }

    // MARK: - Mutations (called on the main actor via the reporter)

    public func registerShare(shareID: String) {
        removedShareIDs.remove(shareID)
    }

    public func reportReachability(shareID: String, offline: Bool) {
        guard !removedShareIDs.contains(shareID),
              offlineShareIDs.contains(shareID) != offline else { return }
        if offline {
            offlineShareIDs.insert(shareID)
        } else {
            offlineShareIDs.remove(shareID)
        }
    }

    public func scanStarted(shareID: String, name: String) {
        guard !removedShareIDs.contains(shareID) else { return }
        var state = byShare[shareID] ?? ShareScanState(name: name, shareID: shareID)
        state.shareID = shareID
        state.name = name
        state.isScanning = true
        state.itemsFound = 0
        state.directoriesScanned = 0
        state.directoriesPending = 0
        state.scanFractionCeiling = 0
        publish(state, for: shareID)
    }

    public func scanProgress(
        shareID: String,
        directoriesScanned: Int,
        directoriesPending: Int,
        itemsFound: Int
    ) {
        guard var state = byShare[shareID], state.isScanning else { return }
        state.directoriesScanned = directoriesScanned
        state.directoriesPending = directoriesPending
        state.itemsFound = itemsFound
        if let fraction = state.scanFraction {
            state.scanFractionCeiling = fraction
        }
        publish(state, for: shareID)
    }

    public func scanProgress(shareID: String, directoriesScanned: Int, itemsFound: Int) {
        scanProgress(
            shareID: shareID,
            directoriesScanned: directoriesScanned,
            directoriesPending: byShare[shareID]?.directoriesPending ?? 0,
            itemsFound: itemsFound
        )
    }

    public func scanProgress(shareID: String, itemsFound: Int) {
        scanProgress(
            shareID: shareID,
            directoriesScanned: byShare[shareID]?.directoriesScanned ?? 0,
            directoriesPending: byShare[shareID]?.directoriesPending ?? 0,
            itemsFound: itemsFound
        )
    }

    public func catalogChanged(shareID: String) {
        guard var state = byShare[shareID] else { return }
        state.lastChangeAt = Date()
        publish(state, for: shareID)
    }

    public func scanFinished(shareID: String) {
        guard var state = byShare[shareID] else { return }
        state.isScanning = false
        state.directoriesPending = 0
        state.scanFractionCeiling = 0
        state.lastScanAt = Date()
        publish(state, for: shareID)
    }

    public func scanPaused(shareID: String) {
        guard var state = byShare[shareID] else { return }
        state.isScanning = false
        publish(state, for: shareID)
    }

    public func enrichStarted(shareID: String, total: Int) {
        guard !removedShareIDs.contains(shareID) else { return }
        var state = byShare[shareID] ?? ShareScanState(name: "", shareID: shareID)
        state.shareID = shareID
        state.isEnriching = true
        state.enrichTotal = total
        state.enrichDone = 0
        publish(state, for: shareID)
    }

    public func enrichProgress(shareID: String, done: Int) {
        guard var state = byShare[shareID], state.isEnriching else { return }
        state.enrichDone = done
        publish(state, for: shareID)
    }

    public func enrichFinished(shareID: String) {
        guard var state = byShare[shareID] else { return }
        state.isEnriching = false
        state.enrichDone = 0
        state.enrichTotal = 0
        publish(state, for: shareID)
    }

    public func removeShare(shareID: String) {
        removedShareIDs.insert(shareID)
        offlineShareIDs.remove(shareID)
        publish(nil, for: shareID)
    }

    private func publish(_ state: ShareScanState?, for shareID: String) {
        guard byShare[shareID] != state else { return }
        byShare[shareID] = state
        statePublicationCount += 1
    }

    public nonisolated func reporter() -> ShareScanReporter {
        let inbox = inbox
        return ShareScanReporter(
            shareRegistered: { id in
                inbox.submitLifecycle(.shareRegistered(id: id))
            },
            scanStarted: { id, name in
                inbox.submitLifecycle(.scanStarted(id: id, name: name))
            },
            scanProgress: { id, items in
                inbox.submitProgress(
                    .scanProgress(
                        id: id,
                        directories: 0,
                        pending: 0,
                        items: items
                    )
                )
            },
            scanDetailedProgress: { id, directories, items in
                inbox.submitProgress(
                    .scanProgress(
                        id: id,
                        directories: directories,
                        pending: 0,
                        items: items
                    )
                )
            },
            scanFrontierProgress: { id, directories, pending, items in
                inbox.submitProgress(
                    .scanProgress(
                        id: id,
                        directories: directories,
                        pending: pending,
                        items: items
                    )
                )
            },
            scanFinished: { id in
                inbox.submitLifecycle(.scanFinished(id: id))
            },
            scanPaused: { id in
                inbox.submitLifecycle(.scanPaused(id: id))
            },
            scanChangedCatalog: { id in
                inbox.submitLifecycle(.scanChangedCatalog(id: id))
            },
            enrichStarted: { id, total in
                inbox.submitLifecycle(.enrichStarted(id: id, total: total))
            },
            enrichProgress: { id, done in
                inbox.submitProgress(.enrichProgress(id: id, done: done))
            },
            enrichFinished: { id in
                inbox.submitLifecycle(.enrichFinished(id: id))
            },
            shareRemoved: { id in
                inbox.submitLifecycle(.shareRemoved(id: id))
            },
            reachability: { id, offline in
                inbox.submitLifecycle(.reachability(id: id, offline: offline))
            }
        )
    }
}

public struct ShareScanReporter: Sendable {
    public var shareRegistered: @Sendable (_ shareID: String) -> Void
    public var scanStarted: @Sendable (_ shareID: String, _ name: String) -> Void
    public var scanProgress: @Sendable (_ shareID: String, _ itemsFound: Int) -> Void
    public var scanDetailedProgress: @Sendable (_ shareID: String, _ directoriesScanned: Int, _ itemsFound: Int) -> Void
    public var scanFrontierProgress: @Sendable (
        _ shareID: String,
        _ directoriesScanned: Int,
        _ directoriesPending: Int,
        _ itemsFound: Int
    ) -> Void
    public var scanFinished: @Sendable (_ shareID: String) -> Void
    public var scanPaused: @Sendable (_ shareID: String) -> Void
    public var scanChangedCatalog: @Sendable (_ shareID: String) -> Void
    public var enrichStarted: @Sendable (_ shareID: String, _ total: Int) -> Void
    public var enrichProgress: @Sendable (_ shareID: String, _ done: Int) -> Void
    public var enrichFinished: @Sendable (_ shareID: String) -> Void
    public var shareRemoved: @Sendable (_ shareID: String) -> Void
    public var reachability: @Sendable (_ shareID: String, _ offline: Bool) -> Void

    public init(
        shareRegistered: @escaping @Sendable (String) -> Void = { _ in },
        scanStarted: @escaping @Sendable (String, String) -> Void,
        scanProgress: @escaping @Sendable (String, Int) -> Void,
        scanDetailedProgress: (@Sendable (String, Int, Int) -> Void)? = nil,
        scanFrontierProgress: (@Sendable (String, Int, Int, Int) -> Void)? = nil,
        scanFinished: @escaping @Sendable (String) -> Void,
        scanPaused: @escaping @Sendable (String) -> Void = { _ in },
        scanChangedCatalog: (@Sendable (String) -> Void)? = nil,
        enrichStarted: @escaping @Sendable (String, Int) -> Void,
        enrichProgress: @escaping @Sendable (String, Int) -> Void,
        enrichFinished: @escaping @Sendable (String) -> Void,
        shareRemoved: @escaping @Sendable (String) -> Void = { _ in },
        reachability: @escaping @Sendable (String, Bool) -> Void = { _, _ in }
    ) {
        self.shareRegistered = shareRegistered
        self.scanStarted = scanStarted
        self.scanProgress = scanProgress
        self.scanChangedCatalog = scanChangedCatalog ?? { _ in }
        let resolvedDetailed = scanDetailedProgress ?? { id, _, items in
            scanProgress(id, items)
        }
        self.scanDetailedProgress = resolvedDetailed
        self.scanFrontierProgress = scanFrontierProgress ?? { id, directories, _, items in
            resolvedDetailed(id, directories, items)
        }
        self.scanFinished = scanFinished
        self.scanPaused = scanPaused
        self.enrichStarted = enrichStarted
        self.enrichProgress = enrichProgress
        self.enrichFinished = enrichFinished
        self.shareRemoved = shareRemoved
        self.reachability = reachability
    }

    public static let noop = ShareScanReporter(
        shareRegistered: { _ in },
        scanStarted: { _, _ in }, scanProgress: { _, _ in },
        scanDetailedProgress: { _, _, _ in },
        scanFrontierProgress: { _, _, _, _ in },
        scanFinished: { _ in },
        enrichStarted: { _, _ in }, enrichProgress: { _, _ in },
        enrichFinished: { _ in }, shareRemoved: { _ in }
    )
}
