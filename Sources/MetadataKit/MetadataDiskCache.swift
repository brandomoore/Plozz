import Foundation

public actor MetadataDiskCache {
    public static let shared = MetadataDiskCache()

    struct Entry: Codable, Sendable {
        let url: String?
        let expires: Date
        var storedRevision = 0

        private enum CodingKeys: String, CodingKey { case url, expires }
    }

    protocol FileIO: Sendable {
        func removeSupersededCaches(
            in directory: URL,
            currentFileName: String,
            filePrefix: String
        )
        func read(from url: URL) -> Data?
        func write(_ data: Data, to url: URL) throws
    }

    protocol Coding: Sendable {
        func decode(_ data: Data) -> [String: Entry]?
        func encode(_ entries: [String: Entry]) -> Data?
    }

    private struct FoundationFileIO: FileIO {
        func removeSupersededCaches(
            in directory: URL,
            currentFileName: String,
            filePrefix: String
        ) {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil
            ) else { return }
            for file in files where file.lastPathComponent != currentFileName
                && file.lastPathComponent.hasPrefix(filePrefix)
                && file.pathExtension == "json" {
                try? FileManager.default.removeItem(at: file)
            }
        }

        func read(from url: URL) -> Data? {
            try? Data(contentsOf: url)
        }

        func write(_ data: Data, to url: URL) throws {
            try data.write(to: url, options: .atomic)
        }
    }

    private struct JSONCoding: Coding {
        func decode(_ data: Data) -> [String: Entry]? {
            try? JSONDecoder().decode([String: Entry].self, from: data)
        }

        func encode(_ entries: [String: Entry]) -> Data? {
            try? JSONEncoder().encode(entries)
        }
    }

    private var entries: [String: Entry] = [:]
    private let directory: URL?
    private let fileURL: URL?
    private let positiveTTL: TimeInterval
    private let negativeTTL: TimeInterval
    private(set) var maxBytes: Int
    private let io: MetadataCacheFileIO
    private var loaded = false
    private var loadTask: Task<MetadataCacheFileIO.LoadResult, Never>?
    private var revision = 0
    private var writer: Task<Int, Never>?
    private var scheduledWrite: Task<Void, Never>?
    private var persistedRevision = 0

    /// Bump the file version when providers or their order change. Cache keys omit the provider
    /// chain, so cached misses can hide new artwork for days.
    public static let cacheFileName = "plozz-metadata-cache-v5.json"
    private static let cacheFilePrefix = "plozz-metadata-cache"

    public init(
        directory: URL? = MetadataDiskCache.defaultDirectory(),
        positiveTTL: TimeInterval = 60 * 60 * 24 * 30,
        negativeTTL: TimeInterval = 60 * 60 * 24 * 3,
        maxBytes: Int = 16 * 1024 * 1024
    ) {
        self.directory = directory
        self.fileURL = directory?.appendingPathComponent(Self.cacheFileName)
        self.positiveTTL = positiveTTL
        self.negativeTTL = negativeTTL
        self.maxBytes = max(0, maxBytes)
        self.io = MetadataCacheFileIO(fileIO: FoundationFileIO(), coding: JSONCoding())
    }

    init(
        directory: URL?,
        positiveTTL: TimeInterval = 60 * 60 * 24 * 30,
        negativeTTL: TimeInterval = 60 * 60 * 24 * 3,
        maxBytes: Int = 16 * 1024 * 1024,
        fileIO: any FileIO,
        coding: any Coding
    ) {
        self.directory = directory
        self.fileURL = directory?.appendingPathComponent(Self.cacheFileName)
        self.positiveTTL = positiveTTL
        self.negativeTTL = negativeTTL
        self.maxBytes = max(0, maxBytes)
        self.io = MetadataCacheFileIO(fileIO: fileIO, coding: coding)
    }

    public func cached(_ key: String) async -> URL?? {
        await loadIfNeeded()
        guard let entry = entries[key], entry.expires > Date() else { return nil }
        guard let raw = entry.url else { return .some(nil) }
        return .some(URL(string: raw))
    }

    public func store(_ url: URL?, for key: String) async {
        await storeForLookup(url, for: key)
        await flush()
    }

    func storeForLookup(_ url: URL?, for key: String) async {
        await loadIfNeeded()
        // Providers can return nil on cancellation, which says nothing about whether
        // artwork exists.
        guard url != nil || !Task.isCancelled else { return }
        let ttl = url == nil ? negativeTTL : positiveTTL
        revision += 1
        entries[key] = Entry(url: url?.absoluteString, expires: Date().addingTimeInterval(ttl), storedRevision: revision)
        scheduleLookupWrite()
    }

    public func currentByteSize() async -> Int {
        await loadIfNeeded()
        return await io.byteSize(of: entries)
    }

    public func setMaxBytes(_ bytes: Int) async {
        await loadIfNeeded()
        maxBytes = max(0, bytes)
        revision += 1
        await flush()
    }

    public func clear() async {
        await loadIfNeeded()
        entries = [:]
        revision += 1
        await flush()
    }

    private func loadIfNeeded() async {
        if loaded { return }
        let task: Task<MetadataCacheFileIO.LoadResult, Never>
        if let existing = loadTask {
            task = existing
        } else {
            let io = self.io
            let directory = self.directory
            let fileURL = self.fileURL
            let maxBytes = self.maxBytes
            let name = Self.cacheFileName
            let prefix = Self.cacheFilePrefix
            task = Task {
                await io.firstLoad(
                    directory: directory,
                    fileURL: fileURL,
                    currentFileName: name,
                    filePrefix: prefix,
                    maxBytes: maxBytes
                )
            }
            loadTask = task
        }
        let result = await task.value
        guard !loaded else { return }
        loaded = true
        loadTask = nil
        entries = result.entries
        if result.wasOversized {
            revision += 1
            await flush()
        }
    }

    private func scheduleLookupWrite() {
        guard fileURL != nil, writer == nil, scheduledWrite == nil else { return }
        scheduledWrite = Task(priority: .utility) {
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return }
            guard !Task.isCancelled else { return }
            scheduledWrite = nil
            startWriterIfNeeded()
        }
    }

    private func startWriterIfNeeded() {
        guard let fileURL, writer == nil, persistedRevision < revision else { return }
        writer = Task(priority: .utility) { await writeLatest(to: fileURL) }
    }

    func flush() async {
        let target = revision
        while persistedRevision < target {
            scheduledWrite?.cancel()
            scheduledWrite = nil
            startWriterIfNeeded()
            guard let writer else { return }
            if await writer.value >= target { return }
        }
    }

    private func writeLatest(to fileURL: URL) async -> Int {
        let rev = revision
        let budget = maxBytes
        let result = await io.write(
            snapshot: entries,
            revision: rev,
            fileURL: fileURL,
            maxBytes: budget
        )
        if maxBytes == budget {
            for key in result.evicted {
                guard let entry = entries[key], entry.storedRevision <= rev else { continue }
                entries.removeValue(forKey: key)
            }
        }
        if result.didWrite { persistedRevision = rev }
        writer = nil
        if revision > rev { scheduleLookupWrite() }
        return rev
    }

    public static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    }
}
