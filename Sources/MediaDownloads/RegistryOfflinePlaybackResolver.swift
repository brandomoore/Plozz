import CoreModels
import Foundation

/// Bridges the download registry to the playback layer's ``OfflinePlaybackResolving``
/// seam: answers "play this from disk?" for a `MediaItem`, returning the pinned
/// `file://` URL only for a **completed** download whose file still exists.
public struct RegistryOfflinePlaybackResolver:
    OfflinePlaybackResolving,
    @unchecked Sendable
{
    private let registry: DownloadedMediaRegistry
    private let storage: any DownloadStorageLocating
    private let fileManager: FileManager
    private let authorizesRecord: @Sendable (DownloadedMediaRecord) async -> Bool

    public init(
        registry: DownloadedMediaRegistry,
        storage: any DownloadStorageLocating,
        fileManager: FileManager = .default,
        authorizesRecord: @escaping @Sendable (DownloadedMediaRecord) async -> Bool = { _ in true }
    ) {
        self.registry = registry
        self.storage = storage
        self.fileManager = fileManager
        self.authorizesRecord = authorizesRecord
    }

    public func localSubtitleTracks(for item: MediaItem, versionID: String?) async -> [MediaTrack] {
        guard let mediaURL = await localPlaybackURL(for: item, versionID: versionID) else { return [] }
        return subtitleTracks(at: mediaURL)
    }

    func subtitleTracks(at mediaURL: URL) -> [MediaTrack] {
        let files: [OfflineSubtitleFile]
        do { files = try OfflineSubtitleStore.files(beside: mediaURL) }
        catch {
            NSLog("Offline subtitle index unavailable")
            return []
        }
        return files.enumerated().compactMap { index, file in
            guard let url = OfflineSubtitleStore.localURL(for: file, beside: mediaURL) else { return nil }
            return MediaTrack(id: 100_000 + index, kind: .subtitle,
                              displayTitle: file.displayTitle ?? file.language ?? file.codec, language: file.language, codec: file.codec,
                              isForced: file.forced, isHearingImpaired: file.hearingImpaired,
                              deliverySource: .localFile(url), isExternal: true)
        }
    }

    public func localPlaybackMetadata(for item: MediaItem, versionID: String?) async -> MediaSourceMetadata? {
        guard let url = await localPlaybackURL(for: item, versionID: versionID) else { return nil }
        return metadata(at: url)
    }

    func metadata(at url: URL) -> MediaSourceMetadata? {
        guard let data = try? Data(contentsOf: url.appendingPathExtension("metadata.json")),
              data.count <= 1_048_576 else { return nil }
        return try? JSONDecoder().decode(MediaSourceMetadata.self, from: data)
    }

    public func localPlaybackAsset(for item: MediaItem, versionID: String?) async -> OfflinePlaybackAsset? {
        guard let (url, saved) = await localFile(for: item, versionID: versionID) else { return nil }
        return OfflinePlaybackAsset(
            fileURL: url, subtitleTracks: subtitleTracks(at: url), metadata: metadata(at: url), duration: saved.snapshot.runtime
        )
    }

    public func localPlaybackURL(for item: MediaItem, versionID: String?) async -> URL? {
        await localFile(for: item, versionID: versionID)?.0
    }

    private func localFile(for item: MediaItem, versionID: String?) async -> (URL, DownloadedMediaRecord)? {
        func accepts(_ saved: DownloadedMediaRecord) -> Bool {
            let offline = OfflineMode.shared.isEnabled
            if offline, let versionID, !versionID.isEmpty, saved.versionID != versionID { return false }
            guard item.explicitVersionSelection else { return true }
            let account = saved.snapshot.sourceAccountID ?? saved.managedHTTPSource?.accountID ?? saved.directShareSource?.accountID
            let itemID = saved.snapshot.sourceItemID ?? saved.managedHTTPSource?.itemID
            guard let account, account == item.sourceAccountID, itemID == item.id else { return false }
            guard let selected = versionID ?? item.selectedVersionID else {
                return saved.versionID == nil && (offline || saved.quality == .original)
            }
            if offline { return saved.versionID == selected }
            return saved.quality == .original && (saved.managedHTTPSource?.mediaSourceID ?? saved.versionID) == selected
        }
        for record in await registry.playbackRecords(for: item, preferring: versionID) {
            guard await authorizesRecord(record), !Task.isCancelled else { continue }
            if let file = localFile(for: record, accepting: accepts) {
                return file
            }
        }
        return nil
    }

    public func localPlaybackURL(for record: DownloadedMediaRecord) -> URL? {
        localFile(for: record, accepting: { _ in true })?.0
    }

    private func localFile(
        for record: DownloadedMediaRecord, accepting: (DownloadedMediaRecord) -> Bool
    ) -> (URL, DownloadedMediaRecord)? {
        if record.status == .completed,
           let url = try? storage.pinnedFileURL(for: record),
           fileManager.fileExists(atPath: url.path) {
            return accepting(record) ? (url, record) : nil
        }
        guard let recordURL = try? storage.replacementBackupRecordURL(
            forKey: record.identityKey
        ),
              let data = try? Data(contentsOf: recordURL),
              let backupRecord = try? JSONDecoder().decode(
                  DownloadedMediaRecord.self,
                  from: data
              ),
              backupRecord.identityKey == record.identityKey,
              backupRecord.snapshot.sourceUserID == record.snapshot.sourceUserID,
              backupRecord.snapshot.sourceAccountID == record.snapshot.sourceAccountID,
              backupRecord.status == .completed,
              accepting(backupRecord),
              let backupFolder = try? storage.replacementBackupFolderURL(
                  forKey: record.identityKey
              ) else {
            return nil
        }
        let backupURL = backupFolder.appendingPathComponent(
            backupRecord.localFileName
        )
        return fileManager.fileExists(atPath: backupURL.path)
            ? (backupURL, backupRecord)
            : nil
    }
}
