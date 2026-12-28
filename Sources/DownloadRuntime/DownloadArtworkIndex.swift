#if os(iOS) || os(macOS)
import CoreModels
import CoreNetworking
import Foundation
import ImageIO
import MediaDownloads

/// One index per download catalog. Views read only the published snapshot.
package actor DownloadArtworkIndex {
    package struct Entry: Sendable, Equatable {
        let createdAt: Date
        let fileName: String?
        let posterFileName: String?
        let logoFileName: String?
        package let url: URL?
        package let posterURL: URL?
        package let logoURL: URL?

        package func matches(_ record: DownloadedMediaRecord) -> Bool {
            createdAt == record.createdAt && fileName == record.snapshot.artworkFileName
                && posterFileName == record.snapshot.posterArtworkFileName
                && logoFileName == record.snapshot.logoArtworkFileName
        }

        package func url(for role: PinnedMediaSnapshot.ArtworkRole) -> URL? {
            switch role {
            case .landscape: url
            case .poster: posterURL
            case .logo: logoURL
            }
        }
    }

    private var entries: [String: Entry] = [:]
    private static let maximumBytes = 15_000_000

    package init() {}

    package func snapshot(
        records: [DownloadedMediaRecord],
        storage: any DownloadStorageLocating,
        refreshing: Bool
    ) throws(CancellationError) -> [String: Entry] {
        var next: [String: Entry] = [:]
        for record in records {
            guard !Task.isCancelled else { throw CancellationError() }
            let fileName = record.snapshot.artworkFileName
            let posterFileName = record.snapshot.posterArtworkFileName
            let logoFileName = record.snapshot.logoArtworkFileName
            guard fileName != nil || posterFileName != nil || logoFileName != nil else { continue }
            if !refreshing, let cached = entries[record.identityKey], cached.matches(record) {
                next[record.identityKey] = cached
            } else {
                next[record.identityKey] = Entry(
                    createdAt: record.createdAt, fileName: fileName,
                    posterFileName: posterFileName, logoFileName: logoFileName,
                    url: existingURL(fileName, record: record, storage: storage),
                    posterURL: existingURL(posterFileName, record: record, storage: storage),
                    logoURL: existingURL(logoFileName, record: record, storage: storage)
                )
            }
        }
        entries = next
        return next
    }

    package func write(
        _ data: Data, for record: DownloadedMediaRecord, role: PinnedMediaSnapshot.ArtworkRole,
        storage: any DownloadStorageLocating
    ) throws -> URL {
        try Task.checkCancellation()
        guard Self.isValid(data) else { throw AppError.invalidResponse }
        let folder = try storage.pinnedFolderURL(forKey: record.identityKey)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("artwork-\(UUID().uuidString)")
            .appendingPathExtension(role == .logo ? "png" : "jpg")
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
        return url
    }

    package func removeUnattachedFile(at url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            PlozzLog.networking.error("An unattached download artwork file could not be removed")
        }
    }

    private func existingURL(
        _ fileName: String?, record: DownloadedMediaRecord, storage: any DownloadStorageLocating
    ) -> URL? {
        guard let fileName, !Task.isCancelled else { return nil }
        guard !fileName.isEmpty, fileName != record.localFileName,
              fileName == URL(fileURLWithPath: fileName, isDirectory: false).lastPathComponent,
              fileName != ".", fileName != ".." else {
            PlozzLog.networking.error("A pinned download artwork filename is invalid")
            return nil
        }
        do {
            let folder = try storage.pinnedFolderURL(forKey: record.identityKey)
            let url = folder.appendingPathComponent(fileName, isDirectory: false)
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let size = values.fileSize, size > 0, size <= Self.maximumBytes,
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe), Self.isValid(data) else { return nil }
            return url
        } catch {
            PlozzLog.networking.error("Download artwork storage could not be resolved")
            return nil
        }
    }

    private static func isValid(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= maximumBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return false }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) != nil
    }
}
#endif
