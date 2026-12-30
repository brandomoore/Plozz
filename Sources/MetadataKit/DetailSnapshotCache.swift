import Foundation
import CoreModels

public final class DetailSnapshotCache: Sendable {
    public static let shared = DetailSnapshotCache()

    public static let ephemeral = DetailSnapshotCache(directory: nil)

    public struct Snapshot: Codable, Sendable {
        public var item: MediaItem
        public var children: [MediaItem]
        public var seasonEpisodes: [String: [MediaItem]]
        public var sources: [MediaSourceRef]
        public var upcomingSchedule: SeriesScheduleRecord?
        public var savedAt: Date

        public init(
            item: MediaItem,
            children: [MediaItem],
            seasonEpisodes: [String: [MediaItem]] = [:],
            sources: [MediaSourceRef] = [],
            upcomingSchedule: SeriesScheduleRecord? = nil,
            savedAt: Date = Date()
        ) {
            self.item = item
            self.children = children
            self.seasonEpisodes = seasonEpisodes
            self.sources = sources
            self.upcomingSchedule = upcomingSchedule
            self.savedAt = savedAt
        }
    }

    static let schemaDirName = "plozz-detail-cache-v8"
    private static let schemaDirPrefix = "plozz-detail-cache"
    private static let defaultScopeComponent = "default"

    private let directory: URL?
    private let maxEntries: Int
    private let maxBytes: Int
    private let maxAge: TimeInterval
    typealias DirectoryContents = @Sendable (URL, [URLResourceKey]) -> [URL]?
    private let directoryContents: DirectoryContents

    private static func resolvedDirectory(base: URL?, scope: String?) -> URL? {
        base.map {
            $0.appendingPathComponent(schemaDirName, isDirectory: true)
                .appendingPathComponent(scope ?? defaultScopeComponent, isDirectory: true)
        }
    }

    private let ioQueue = DispatchQueue(
        label: "com.thatcube.Plozz.DetailSnapshotCache.io",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let pruneCoordinator: DetailSnapshotPruneCoordinator

    public static let budget: (entries: Int, bytes: Int) = {
        let physical = ProcessInfo.processInfo.physicalMemory
        if physical >= 2_560 << 20 {
            return (800, 48 << 20)
        }
        return (300, 16 << 20)
    }()

    public init(
        directory: URL? = DetailSnapshotCache.defaultDirectory(),
        scope: String? = nil,
        maxEntries: Int = DetailSnapshotCache.budget.entries,
        maxBytes: Int = DetailSnapshotCache.budget.bytes,
        maxAge: TimeInterval = 60 * 60 * 24 * 30
    ) {
        let resolved = Self.resolvedDirectory(base: directory, scope: scope)
        let contents: DirectoryContents = { directory, keys in
            try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: keys
            )
        }
        self.directory = resolved
        self.maxEntries = maxEntries
        self.maxBytes = max(0, maxBytes)
        self.maxAge = maxAge
        self.directoryContents = contents
        self.pruneCoordinator = Self.makeCoordinator(
            directory: resolved,
            maxEntries: maxEntries,
            maxBytes: max(0, maxBytes),
            directoryContents: contents,
            debounce: .milliseconds(500)
        )
        if let directory { Self.removeSupersededCaches(in: directory) }
        if resolved != nil { pruneCoordinator.schedule() }
    }

    init(
        directory: URL?,
        scope: String? = nil,
        maxEntries: Int = 800,
        maxBytes: Int = 48 * 1024 * 1024,
        maxAge: TimeInterval = 60 * 60 * 24 * 30,
        debounce: DispatchTimeInterval = .milliseconds(500),
        directoryContents: @escaping DirectoryContents
    ) {
        let resolved = Self.resolvedDirectory(base: directory, scope: scope)
        self.directory = resolved
        self.maxEntries = maxEntries
        self.maxBytes = max(0, maxBytes)
        self.maxAge = maxAge
        self.directoryContents = directoryContents
        self.pruneCoordinator = Self.makeCoordinator(
            directory: resolved,
            maxEntries: maxEntries,
            maxBytes: max(0, maxBytes),
            directoryContents: directoryContents,
            debounce: debounce
        )
        if let directory { Self.removeSupersededCaches(in: directory) }
        if resolved != nil { pruneCoordinator.schedule() }
    }

    private static func makeCoordinator(
        directory: URL?,
        maxEntries: Int,
        maxBytes: Int,
        directoryContents: @escaping DirectoryContents,
        debounce: DispatchTimeInterval
    ) -> DetailSnapshotPruneCoordinator {
        DetailSnapshotPruneCoordinator(debounce: debounce) {
            Self.pruneIfNeeded(
                directory: directory,
                maxEntries: maxEntries,
                maxBytes: maxBytes,
                directoryContents: directoryContents
            )
        }
    }

    public func snapshot(for key: String) async -> Snapshot? {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                continuation.resume(returning: self.readSnapshot(for: key))
            }
        }
    }

    public func artworkItem(for key: String) async -> MediaItem? {
        struct Header: Decodable {
            let item: MediaItem
            let savedAt: Date
        }
        return await withCheckedContinuation { continuation in
            ioQueue.async {
                guard let url = self.fileURL(for: key),
                      let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                      let header = try? JSONDecoder().decode(Header.self, from: data),
                      Date().timeIntervalSince(header.savedAt) < self.maxAge else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: header.item)
            }
        }
    }

    private func readSnapshot(for key: String) -> Snapshot? {
        guard let url = fileURL(for: key),
              let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else {
            return nil
        }
        guard Date().timeIntervalSince(snapshot.savedAt) < maxAge else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return snapshot
    }

    public func store(_ snapshot: Snapshot, for key: String) async {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                self.writeSnapshot(snapshot, for: key)
                continuation.resume()
            }
        }
    }

    private func writeSnapshot(_ snapshot: Snapshot, for key: String) {
        guard let directory, let url = fileURL(for: key),
              let data = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        pruneCoordinator.schedule()
    }

    public func remove(for key: String) async {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                if let url = self.fileURL(for: key) {
                    try? FileManager.default.removeItem(at: url)
                }
                continuation.resume()
            }
        }
    }

    private func fileURL(for key: String) -> URL? {
        guard let directory else { return nil }
        let safe = Data(key.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return directory.appendingPathComponent(safe).appendingPathExtension("json")
    }

#if DEBUG
    func awaitPendingPrune() async {
        await pruneCoordinator.settleForTesting()
    }
#endif

    private static func pruneIfNeeded(
        directory: URL?,
        maxEntries: Int,
        maxBytes: Int,
        directoryContents: DirectoryContents
    ) {
        guard let directory else { return }
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = directoryContents(directory, keys) else { return }
        var entries = files.map { url -> (url: URL, date: Date, bytes: Int) in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return (
                url,
                values?.contentModificationDate ?? .distantPast,
                values?.fileSize ?? 0
            )
        }
        var totalBytes = entries.reduce(0) { $0 + $1.bytes }
        guard entries.count > maxEntries || totalBytes > maxBytes else { return }
        entries.sort { $0.date < $1.date }
        var remainingCount = entries.count
        for entry in entries where remainingCount > maxEntries || totalBytes > maxBytes {
            try? FileManager.default.removeItem(at: entry.url)
            remainingCount -= 1
            totalBytes = max(0, totalBytes - entry.bytes)
        }
    }

    private static func removeSupersededCaches(in parent: URL) {
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: nil
        ) else { return }
        for dir in dirs where dir.lastPathComponent != schemaDirName
            && dir.lastPathComponent.hasPrefix(schemaDirPrefix) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    public static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    }
}
