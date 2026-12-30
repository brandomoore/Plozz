#if os(iOS)
import CoreModels
import CoreUI
import MediaDownloads
import Foundation

extension DownloadedMediaRecord {
    var badgeState: MediaDownloadBadgeState? {
        switch status {
        case .completed: return .completed
        case .preparing:
            return .inProgress(fraction: preparationFraction)
        case .downloading, .queued:
            return .inProgress(fraction: fractionCompleted)
        case .paused: return .paused(fraction: fractionCompleted)
        case .failed: return .failed
        }
    }
}

extension PlozziOSAppModel {
    func removeConfirmedDownload(_ record: DownloadedMediaRecord, profileID: String) async {
        guard isActiveProfileAuthorized, profiles.activeProfileID == profileID,
              let current = downloads.records.first(where: { $0.identityKey == record.identityKey }),
              current.status == .completed else { return }
        await downloads.remove(current)
    }

    func performDownloadMenuAction(_ action: MediaItemAction, on item: MediaItem) async {
        switch action {
        case .startDownload:
            guard isActiveProfileAuthorized, pendingDownloadSelection == nil else { return }
            pendingDownloadSelection = item
        case .pauseDownload:
            guard let record = downloads.cachedRecord(forSelectedVersionOf: item) else { return }
            await downloads.pause(record)
        case .resumeDownload:
            guard let record = downloads.cachedRecord(forSelectedVersionOf: item) else { return }
            await downloads.resume(record)
        case .removeDownload:
            guard let record = downloads.cachedRecord(forSelectedVersionOf: item) else { return }
            await downloads.remove(record)
        default:
            break
        }
    }
}
#endif
