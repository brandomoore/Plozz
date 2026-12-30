import CoreModels
import Foundation

public protocol DownloadStorageLocating: Sendable {
    func pinnedMediaDirectory() throws -> URL
    func pinnedFileURL(for record: DownloadedMediaRecord) throws -> URL
    func pinnedFolderURL(forKey identityKey: String) throws -> URL
}

public extension DownloadStorageLocating {
    func pinnedFolderURL(forKey identityKey: String) throws -> URL {
        try pinnedMediaDirectory()
            .appendingPathComponent(MediaIdentityKey.folderName(forKey: identityKey), isDirectory: true)
    }

    func pinnedFileURL(for record: DownloadedMediaRecord) throws -> URL {
        try pinnedFolderURL(forKey: record.identityKey)
            .appendingPathComponent(record.localFileName, isDirectory: false)
    }

    func replacementBackupFolderURL(forKey identityKey: String) throws -> URL {
        let suffix = ".replacement-backup"
        let name = MediaIdentityKey.folderName(forKey: identityKey, maximumLength: 255 - suffix.utf8.count)
        return try pinnedMediaDirectory()
            .appendingPathComponent(name + suffix, isDirectory: true)
    }

    func replacementBackupRecordURL(forKey identityKey: String) throws -> URL {
        try replacementBackupFolderURL(forKey: identityKey)
            .appendingPathComponent(".record.json", isDirectory: false)
    }
}

public enum DownloadStoragePlatform: Sendable {
    case backupExcludedPersistent
    case caches

    public static var current: DownloadStoragePlatform {
        #if os(tvOS)
        return .caches
        #else
        return .backupExcludedPersistent
        #endif
    }
}

public struct PlatformDownloadStorageLocator:
    DownloadStorageLocating,
    @unchecked Sendable
{
    private let platform: DownloadStoragePlatform
    private let subdirectory: String
    private let fileManager: FileManager

    public init(
        platform: DownloadStoragePlatform = .current,
        subdirectory: String = "PlozzDownloads",
        fileManager: FileManager = .default
    ) {
        self.platform = platform
        self.subdirectory = subdirectory
        self.fileManager = fileManager
    }

    public func pinnedMediaDirectory() throws -> URL {
        let base = try baseDirectory()
        var directory = base.appendingPathComponent(subdirectory, isDirectory: true)
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        if platform == .backupExcludedPersistent {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
        }
        return directory
    }

    private func baseDirectory() throws -> URL {
        switch platform {
        case .backupExcludedPersistent:
            if let appSupport = try? fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            ) {
                return appSupport
            }
            return try fileManager.url(
                for: .documentDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        case .caches:
            return try fileManager.url(
                for: .cachesDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        }
    }
}
