import Foundation
import os
import zlib

/// A packed journal record must save at least half its payload. Charging that
/// half even when the file is smaller also bounds the work to reopen the journal.
enum LiveTVJournalPayload {
    static let journalLimit = 128 * 1_024 * 1_024
    static let unpackedLimit = journalLimit * 2

    static func packedBudget(_ count: Int) -> Int { (count + 1) / 2 }

    static func pack(_ bytes: Data) throws -> Data? {
        guard bytes.count >= 8 * 1_024 else { return nil }
        var length = UInt(packedBudget(bytes.count) - 4)
        var result = Data(count: Int(length) + 4)
        let status = result.withUnsafeMutableBytes { output in
            output.storeBytes(of: UInt32(bytes.count).bigEndian, as: UInt32.self)
            return bytes.withUnsafeBytes { input in
                compress2(output.bindMemory(to: UInt8.self).baseAddress?.advanced(by: 4), &length,
                          input.bindMemory(to: UInt8.self).baseAddress, UInt(bytes.count), Z_BEST_SPEED)
            }
        }
        if status == Z_BUF_ERROR { return nil }
        guard status == Z_OK else { throw CocoaError(.fileWriteUnknown) }
        result.count = Int(length) + 4
        return result
    }

    static func unpack(_ bytes: Data) throws -> Data {
        guard bytes.count > 4 else { throw LiveTVPortableStateError.invalidRecord }
        let expected = bytes.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...LiveTVPortableRecord.maximumBytes).contains(expected),
              bytes.count <= packedBudget(expected) else { throw LiveTVPortableStateError.invalidRecord }
        var length = UInt(expected)
        var consumed = UInt(bytes.count - 4)
        var output = Data(count: expected)
        let status = output.withUnsafeMutableBytes { destination in
            bytes.withUnsafeBytes { source in
                uncompress2(destination.bindMemory(to: UInt8.self).baseAddress, &length,
                            source.bindMemory(to: UInt8.self).baseAddress?.advanced(by: 4), &consumed)
            }
        }
        guard status == Z_OK, consumed == bytes.count - 4, length == expected else {
            throw LiveTVPortableStateError.invalidRecord
        }
        return output
    }
}

/// Worker-written backing, immutable after publication; never an authoritative sync store.
final class LiveTVPortableRecordStorage: @unchecked Sendable {
    static let maximumResidentBytes = 4 * 1_024 * 1_024
    static let maximumStoredBytes = LiveTVJournalPayload.unpackedLimit
    private static let logger = Logger(subsystem: "com.plozz.app", category: "live-tv-sync")
    private(set) var residentBytes = 0
    private(set) var storedBytes = 0
    private let temporaryDirectory: URL

    init(temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        self.temporaryDirectory = temporaryDirectory
    }

    func store(_ bytes: Data) throws -> Data {
        try Task.checkCancellation()
        guard bytes.count <= Self.maximumStoredBytes - storedBytes else {
            throw LiveTVPortableStateError.tooLarge
        }
        if bytes.count <= Self.maximumResidentBytes - residentBytes {
            storedBytes += bytes.count
            residentBytes += bytes.count
            return bytes
        }
        let mapped = try TemporaryMappedData.store(bytes, in: temporaryDirectory)
        storedBytes += bytes.count
        return mapped
    }

    static func reclaimLegacyFiles(in root: URL) throws {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        for folder in try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) {
            let prefix = "plozz-live-tv-records-"
            guard folder.lastPathComponent.hasPrefix(prefix),
                  UUID(uuidString: String(folder.lastPathComponent.dropFirst(prefix.count))) != nil else { continue }
            let attributes = try folder.resourceValues(forKeys: keys)
            guard attributes.isDirectory == true, attributes.isSymbolicLink != true else { continue }
            let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
            guard try files.allSatisfy({ file in
                let values = try file.resourceValues(forKeys: keys)
                return values.isRegularFile == true && values.isSymbolicLink != true
                    && file.pathExtension == "record"
                    && Int(file.deletingPathExtension().lastPathComponent).map { $0 >= 0 } == true
            }) else { continue }
            for file in files { try manager.removeItem(at: file) }
            try manager.removeItem(at: folder)
        }
    }

    static let reclaimLegacyFilesOnce: Void = {
        do { try reclaimLegacyFiles(in: FileManager.default.temporaryDirectory) }
        catch { logger.error("Unable to reclaim obsolete Live TV staging: \(error.localizedDescription, privacy: .private)") }
    }()
}
