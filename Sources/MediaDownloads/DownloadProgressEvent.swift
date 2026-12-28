import CoreModels
import Foundation

/// Queue summary for the Downloads page, including transfers the user can resume.
public struct DownloadTransferSummary {
    public let transfers: [DownloadedMediaRecord]
    public let isRunning: Bool
    public let bytesPerSecond: Int64
    public let remaining: TimeInterval?

    public static func includes(_ record: DownloadedMediaRecord) -> Bool {
        record.status.isActive || record.status == .paused
    }

    public init(records: [DownloadedMediaRecord], metrics: [String: DownloadTransferSampler.Metrics]) {
        transfers = records.filter(Self.includes)
        isRunning = transfers.contains(where: \.status.isActive)
        bytesPerSecond = transfers.lazy.filter { $0.status == .downloading }
            .compactMap { metrics[$0.identityKey]?.bytesPerSecond }.reduce(0, +)
        // A partial estimate would imply that paused or unsized work finishes with the running transfers.
        guard bytesPerSecond > 0 else { remaining = nil; return }
        var outstanding = 0.0
        for record in transfers {
            guard record.status == .downloading, let total = record.totalBytes, total > 0 else {
                remaining = nil
                return
            }
            outstanding += max(0, Double(total) - Double(record.bytesDownloaded))
        }
        remaining = outstanding / Double(bytesPerSecond)
    }
}

public struct DownloadTransferSampler: Sendable {
    public struct Metrics: Equatable, Sendable {
        public let bytesPerSecond: Int64
        public let estimatedTimeRemaining: TimeInterval?
    }

    private var samples: [String: (at: Date, bytes: Int64, created: Date)] = [:]
    public private(set) var metrics: [String: Metrics] = [:]

    public init() {}

    public mutating func update(_ records: [DownloadedMediaRecord], now: Date = Date()) {
        let active = records.filter { $0.status == .downloading }
        let keys = Set(active.map(\.identityKey))
        samples = samples.filter { keys.contains($0.key) }
        metrics = metrics.filter { keys.contains($0.key) }
        for record in active {
            let key = record.identityKey
            let bytes = record.bytesDownloaded
            guard let previous = samples[key], previous.created == record.createdAt, bytes >= previous.bytes else {
                samples[key] = (now, bytes, record.createdAt)
                metrics[key] = nil
                continue
            }
            let interval = now.timeIntervalSince(previous.at)
            guard interval >= 0.4 else { continue }
            guard let speed = Int64(exactly: ((Double(bytes) - Double(previous.bytes)) / interval).rounded(.down)) else {
                samples[key] = nil
                metrics[key] = nil
                continue
            }
            let remaining = record.totalBytes.flatMap { total in
                speed > 0 && total > bytes ? Double(total - bytes) / Double(speed) : nil
            }
            metrics[key] = Metrics(bytesPerSecond: speed, estimatedTimeRemaining: remaining)
            samples[key] = (now, bytes, record.createdAt)
        }
    }
}

/// A live update emitted by the registry as downloads change. Future UI binds a
/// per-item progress bar, a per-group aggregate, and a global indicator to this
/// one stream.
public enum DownloadProgressEvent: Sendable, Equatable {
    /// A single record changed (progress tick or status transition).
    case item(DownloadedMediaRecord)
    /// A record was removed from the catalog.
    case removed(identityKey: String)
    /// Aggregate progress for a group (season) — Σ bytes over Σ totals.
    case group(GroupProgress)
    /// Global aggregate across all active downloads.
    case global(GlobalProgress)

    public struct GroupProgress: Sendable, Equatable {
        public var groupID: String
        public var totalItems: Int
        public var completedItems: Int
        public var bytesDownloaded: Int64
        public var totalBytes: Int64?

        public init(
            groupID: String,
            totalItems: Int,
            completedItems: Int,
            bytesDownloaded: Int64,
            totalBytes: Int64?
        ) {
            self.groupID = groupID
            self.totalItems = totalItems
            self.completedItems = completedItems
            self.bytesDownloaded = bytesDownloaded
            self.totalBytes = totalBytes
        }

        public var fractionCompleted: Double? {
            guard let totalBytes, totalBytes > 0 else { return nil }
            return min(1, Double(bytesDownloaded) / Double(totalBytes))
        }
    }

    public struct GlobalProgress: Sendable, Equatable {
        public var activeItems: Int
        public var bytesDownloaded: Int64
        public var totalBytes: Int64?

        public init(activeItems: Int, bytesDownloaded: Int64, totalBytes: Int64?) {
            self.activeItems = activeItems
            self.bytesDownloaded = bytesDownloaded
            self.totalBytes = totalBytes
        }

        public var fractionCompleted: Double? {
            guard let totalBytes, totalBytes > 0 else { return nil }
            return min(1, Double(bytesDownloaded) / Double(totalBytes))
        }
    }
}
