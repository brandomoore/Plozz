import CoreModels
import Foundation

public struct DownloadedMediaRecord: Codable, Sendable, Hashable, Identifiable {
    public var identityKey: String
    public var identity: MediaIdentity
    public var versionID: String?
    public var versionLabel: String?
    public var groupID: String?
    public var batchID: String?
    public var batchKind: DownloadBatchKind?
    public var batchTitle: String?
    public var batchExpectedCount: Int?

    public var sourceKind: DownloadSourceKind
    public var quality: DownloadQuality
    public var status: DownloadStatus

    public var menuState: MediaItemDownloadState {
        switch status {
        case .queued, .preparing, .downloading: return .inFlight
        case .paused, .failed: return .interrupted
        case .completed: return .downloaded
        }
    }

    public var directShareSource: DirectShareDownloadSource?
    public var managedHTTPSource: ManagedHTTPDownloadSource?

    public var localFileName: String
    public var bytesDownloaded: Int64
    public var totalBytes: Int64?
    public var preparationFraction: Double?
    public var contentType: String?
    public var failureReason: String?
    public var pauseReason: DownloadPauseReason?
    public var subtitleStatus: DownloadSubtitleStatus?
    public var subtitleWarningID: UUID?

    public var snapshot: PinnedMediaSnapshot

    public var createdAt: Date
    public var updatedAt: Date

    public var id: String { identityKey }

    public init(
        identity: MediaIdentity,
        versionID: String? = nil,
        versionLabel: String? = nil,
        groupID: String? = nil,
        batchID: String? = nil,
        batchKind: DownloadBatchKind? = nil,
        batchTitle: String? = nil,
        batchExpectedCount: Int? = nil,
        sourceKind: DownloadSourceKind,
        quality: DownloadQuality = .original,
        status: DownloadStatus = .queued,
        directShareSource: DirectShareDownloadSource? = nil,
        managedHTTPSource: ManagedHTTPDownloadSource? = nil,
        localFileName: String,
        bytesDownloaded: Int64 = 0,
        totalBytes: Int64? = nil,
        preparationFraction: Double? = nil,
        contentType: String? = nil,
        failureReason: String? = nil,
        pauseReason: DownloadPauseReason? = nil,
        subtitleStatus: DownloadSubtitleStatus? = nil,
        snapshot: PinnedMediaSnapshot,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.identityKey = MediaIdentityKey.string(for: identity, versionID: versionID)
        self.identity = identity
        self.versionID = versionID
        self.versionLabel = versionLabel
        self.groupID = groupID
        self.batchID = batchID
        self.batchKind = batchKind
        self.batchTitle = batchTitle
        self.batchExpectedCount = batchExpectedCount
        self.sourceKind = sourceKind
        self.quality = quality
        self.status = status
        self.directShareSource = directShareSource
        self.managedHTTPSource = managedHTTPSource
        self.localFileName = localFileName
        self.bytesDownloaded = bytesDownloaded
        self.totalBytes = totalBytes
        self.preparationFraction = preparationFraction
        self.contentType = contentType
        self.failureReason = failureReason
        self.pauseReason = pauseReason
        self.subtitleStatus = subtitleStatus
        self.snapshot = snapshot
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var fractionCompleted: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, Double(bytesDownloaded) / Double(totalBytes))
    }
}

public struct DownloadedMediaRegistryState: Codable, Sendable, Equatable {
    public var records: [String: DownloadedMediaRecord]
    public var pendingManagedRemovals: [ManagedHTTPDownloadSource]
    public var managedCompletionAcknowledgements: [String: Date]
    public var pendingNotifications: [DownloadNotification]

    public init(records: [String: DownloadedMediaRecord] = [:], pendingManagedRemovals: [ManagedHTTPDownloadSource] = []) {
        self.records = records
        self.pendingManagedRemovals = pendingManagedRemovals
        self.managedCompletionAcknowledgements = [:]
        self.pendingNotifications = []
    }

    private enum CodingKeys: String, CodingKey {
        case records, pendingManagedRemovals, managedCompletionAcknowledgements, pendingNotifications
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        records = try container.decode([String: DownloadedMediaRecord].self, forKey: .records)
        pendingManagedRemovals = try container.decodeIfPresent(
            [ManagedHTTPDownloadSource].self, forKey: .pendingManagedRemovals) ?? []
        managedCompletionAcknowledgements = try container.decodeIfPresent(
            [String: Date].self, forKey: .managedCompletionAcknowledgements) ?? [:]
        pendingNotifications = try container.decodeIfPresent(
            [DownloadNotification].self, forKey: .pendingNotifications) ?? []
    }

    public static let empty = DownloadedMediaRegistryState()
}

extension DownloadedMediaRegistryState: DurableLocalStateValue {
    public static let durableLocalStateSchemaID = "com.plozz.media-downloads.v1"
}
